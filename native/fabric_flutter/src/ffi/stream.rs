//! FfiStream —— 基座会话的双向适配流（批次 2：AsyncRead + AsyncWrite）
//!
//! 读方向：基座会话读泵（SessionDataCbs.data_fn 逐帧回调）→ 用 ffi_frame_encode **重建完整
//! 帧字节**入读缓冲 + wake → poll_read 弹出。上层 FramedRead<LocalCodec>（chat/rc 现状）从
//! 本流读出的字节流与旧直连 RawStream 完全一致——协议知识零复制。
//!
//! 写方向：poll_write 仅将上层编码的完整帧字节入本地 mpsc（tokio poll_reserve + Permit），
//! 专用写泵线程收块后经**专属 ffi_decoder 拆帧**调 ffi_session_write（kind/flags 透传）。
//! 不在 FRB worker / 宿主 async 上下文内调 FFI（内部 block_on 会 panic，FABRIC_H 约定）。
//!
//! 回调 ud 生命周期：Arc<StreamShared> into_raw 后注册，**不注销**（基座会话关闭后回调不再
//! 触发，指针不再解引用；与 FRB 单例"注册后不注销"同一口径，规避 UAF）。
use std::collections::VecDeque;
use std::ffi::c_void;
use std::io;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::task::{Context, Poll, Waker};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::sync::mpsc;

use super::{ffi_decoder_feed, ffi_decoder_next, ffi_decoder_new, ffi_frame_encode, ffi_handle_free, ffi_session_write};

/// 写泵 mpsc 为 unbounded（容量无界；泵退出即断管，无需容量常量）
const _WRITE_CHAN_NOTE: () = ();

// ---------- 共享读侧状态 ----------

struct RxInner {
    /// 重建的完整帧字节（FFI 读泵逐帧产出；上层 codec 直接可拆）
    queue: VecDeque<Vec<u8>>,
    /// 会话关闭标记（close_fn 已触发；队列清空后 poll_read 报 EOF）
    eof: bool,
    /// 关闭文本（空串 = 正常，非空 = 协议违规；由上层经 into_close_error 取用）
    err: Option<String>,
    waker: Option<Waker>,
}

struct StreamShared(Mutex<RxInner>);

impl StreamShared {
    /// data_fn 回调入口：重建完整帧字节入队 + wake（回调线程执行，须快速返回）
    fn push_frame(&self, kind: u8, flags: u8, payload: &[u8]) {
        // 帧长协商（out=NULL 返回所需字节数）；协商失败（基座层错误）静默丢弃该帧
        let mut need = 0u32;
        let n = unsafe {
            ffi_frame_encode(kind, flags, payload.as_ptr(), payload.len() as u32, std::ptr::null_mut(), 0, &mut need)
        };
        if n <= 0 {
            return;
        }
        let mut buf = vec![0u8; need as usize];
        let mut written = 0u32;
        let ok = unsafe { ffi_frame_encode(kind, flags, payload.as_ptr(), payload.len() as u32, buf.as_mut_ptr(), buf.len(), &mut written) };
        if ok != 0 {
            return;
        }
        buf.truncate(written as usize);
        let mut g = self.0.lock().expect("读锁 poisoned");
        g.queue.push_back(buf);
        if let Some(w) = g.waker.take() {
            w.wake();
        }
    }

    /// close_fn 回调入口：标记关闭 + wake
    fn mark_closed(&self, err: &str) {
        let mut g = self.0.lock().expect("读锁 poisoned");
        g.eof = true;
        g.err = Some(err.to_string());
        if let Some(w) = g.waker.take() {
            w.wake();
        }
    }
}

// ---------- 回调蹦床（catch_unwind 拦截单条 panic，不阻断基座读泵） ----------

/// ud 包装读取（Arc into_raw 的指针直接指向内层数据；外层 Arc 计数由托管的克隆持有）
fn shared_of<'a>(ud: *mut c_void) -> &'a StreamShared {
    unsafe { &*(ud.cast::<StreamShared>()) }
}

unsafe extern "C" fn trampoline_data(ud: *mut c_void, _session: u64, kind: u8, flags: u8, data: *const u8, len: u32) {
    let payload = if data.is_null() || len == 0 { &[][..] } else { std::slice::from_raw_parts(data, len as usize) };
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| shared_of(ud).push_frame(kind, flags, payload)));
}

unsafe extern "C" fn trampoline_close(ud: *mut c_void, _session: u64, err: *const std::ffi::c_char) {
    let text = if err.is_null() {
        String::new()
    } else {
        std::ffi::CStr::from_ptr(err).to_string_lossy().into_owned()
    };
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| shared_of(ud).mark_closed(&text)));
}

// ---------- 流本体 ----------

/// 会话适配流（chat/rc 套 FramedRead/FramedWrite<LocalCodec> 用）
pub struct FfiStream {
    /// FFI 会话句柄（写泵转发用）
    session: u64,
    shared: Arc<StreamShared>,
    tx: mpsc::UnboundedSender<Vec<u8>>,
}

impl FfiStream {
    /// 装配一对（流 + 回调集）：cbs/ud 必须原样传给 ffi_open_tunnel。
    /// ud 所有权 = Arc 托管至进程退出（注册后不注销，见模块注释）
    pub fn channel(session: u64) -> (Self, super::SessionDataCbs, *mut c_void) {
        let shared = Arc::new(StreamShared(Mutex::new(RxInner {
            queue: VecDeque::new(),
            eof: false,
            err: None,
            waker: None,
        })));
        // 写侧 unbounded：poll_write 入队即成（泵退出 = rx drop → send Err → BrokenPipe），
        // 背压由上层会话语义承载（chat 每帧小、块流走独立 job 通道不走本流）
        let (tx, rx) = mpsc::unbounded_channel();
        spawn_write_pump(session, rx);
        let ud = Arc::into_raw(shared.clone()).cast_mut().cast::<c_void>();
        (
            Self { session, shared, tx },
            super::SessionDataCbs { data_fn: Some(trampoline_data), close_fn: Some(trampoline_close) },
            ud,
        )
    }

    /// FFI 会话句柄（上层显式 ffi_session_close 用）
    pub fn session(&self) -> u64 {
        self.session
    }

    /// 取关闭文本（EOF 后调用：空串 = 正常，非空 = 协议违规）
    pub fn close_error(&self) -> Option<String> {
        self.shared.0.lock().expect("读锁 poisoned").err.clone()
    }
}

/// 写泵线程：收上层完整帧字节 → 专属 decoder 拆帧 → ffi_session_write 透传。
/// 写失败（BAD_HANDLE / 会话关闭 / 拆帧错误）即退出；rx 关闭（全部 FfiStream drop）自然退出。
fn spawn_write_pump(session: u64, mut rx: mpsc::UnboundedReceiver<Vec<u8>>) {
    std::thread::Builder::new().name("fabric-ffi-write-pump".into()).spawn(move || {
        let mut dec = 0u64;
        if unsafe { ffi_decoder_new(&mut dec) } != 0 {
            return; // decoder 创建失败 = 基座异常，泵直接退出
        }
        struct DecGuard(u64);
        impl Drop for DecGuard {
            fn drop(&mut self) {
                let _ = unsafe { ffi_handle_free(self.0) }; // 轻句柄统一释放
            }
        }
        let _dec = DecGuard(dec);
        let (mut kind, mut flags) = (0u8, 0u8);
        let mut out = vec![0u8; 256 * 1024 + 1024]; // 单帧 payload 上限（块流 256KiB + 帧头余量）
        let mut out_len = 0u32;
        while let Some(chunk) = rx.blocking_recv() {
            if unsafe { ffi_decoder_feed(dec, chunk.as_ptr(), chunk.len() as u32) } != 0 {
                return; // feed 失败 = 基座异常
            }
            loop {
                let rc = unsafe { ffi_decoder_next(dec, &mut kind, &mut flags, out.as_mut_ptr(), out.len(), &mut out_len) };
                if rc == -9 {
                    break; // NO_FRAME：不足一帧，等下一块
                }
                if rc != 0 {
                    return; // 拆帧错误 = 上层写入了非法字节流，泵退出
                }
                let payload = if out_len == 0 { std::ptr::null() } else { out.as_ptr() };
                if unsafe { ffi_session_write(session, kind, flags, payload, out_len) } != 0 {
                    return; // 会话写失败（关闭/坏句柄）= 断管
                }
            }
        }
    }).expect("写泵线程创建失败");
}

// ---------- AsyncRead ----------

impl AsyncRead for FfiStream {
    fn poll_read(self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &mut ReadBuf<'_>) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        let mut g = this.shared.0.lock().expect("读锁 poisoned");
        if let Some(frame) = g.queue.pop_front() {
            let n = frame.len().min(buf.remaining());
            buf.put_slice(&frame[..n]);
            if n < frame.len() {
                // 半消费回队（读缓冲小于单帧时拆分续读，内容不丢）
                g.queue.push_front(frame[n..].to_vec());
            }
            return Poll::Ready(Ok(()));
        }
        if g.eof {
            return Poll::Ready(Ok(())); // 未填充 = EOF
        }
        g.waker = Some(cx.waker().clone());
        Poll::Pending
    }
}

// ---------- AsyncWrite ----------

impl AsyncWrite for FfiStream {
    fn poll_write(self: Pin<&mut Self>, _cx: &mut Context<'_>, buf: &[u8]) -> Poll<io::Result<usize>> {
        // 入队即成；泵退出（rx drop）后 send 报错 → BrokenPipe
        match self.tx.send(buf.to_vec()) {
            Ok(()) => Poll::Ready(Ok(buf.len())),
            Err(_) => Poll::Ready(Err(io::Error::new(io::ErrorKind::BrokenPipe, "FFI 写泵已退出"))),
        }
    }

    fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(())) // 写泵逐块即时转发，无缓冲层
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        self.poll_flush(cx) // 会话关闭由上层显式 ffi_session_close
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ffi::check;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    /// 手动触发 data_fn 读回环：payload 重建为完整帧字节，FramedRead 兼容读出
    #[tokio::test]
    async fn read_rebuilds_frames_then_eof() {
        const PAYLOAD: &[u8] = b"stream-payload-01";
        const KIND_DATA: u8 = 0x01;
        const KIND_CLOSE: u8 = 0x02;
        let (mut stream, cbs, ud) = FfiStream::channel(0); // 假会话：只测读方向
        // 期望帧字节 = 同参数 ffi_frame_encode 直出（重建一致性基准）
        let mut want = vec![0u8; 4 + 2 + PAYLOAD.len()];
        let mut wl = 0u32;
        check(unsafe { ffi_frame_encode(KIND_DATA, 0, PAYLOAD.as_ptr(), PAYLOAD.len() as u32, want.as_mut_ptr(), want.len(), &mut wl) }, "encode 基准")
            .expect("encode 基准失败");
        want.truncate(wl as usize);

        // 触发回调（模拟基座读泵）：数据帧 + Close 帧
        unsafe { (cbs.data_fn.expect("data_fn"))(ud, 0, KIND_DATA, 0, PAYLOAD.as_ptr(), PAYLOAD.len() as u32) };
        unsafe { (cbs.data_fn.expect("data_fn"))(ud, 0, KIND_CLOSE, 0, std::ptr::null(), 0) };
        unsafe { (cbs.close_fn.expect("close_fn"))(ud, 0, std::ptr::null()) };

        // 读出重建帧 == 基准；Close 帧重建（空 payload 帧 = 6 字节头）；清空后 EOF
        let mut got = vec![0u8; want.len()];
        stream.read_exact(&mut got).await.expect("读数据帧");
        assert_eq!(got, want, "重建帧字节应与 ffi_frame_encode 直出一致");
        let mut close_frame = vec![0u8; 6];
        stream.read_exact(&mut close_frame).await.expect("读 Close 帧");
        assert_eq!(close_frame[4], KIND_CLOSE, "Close 帧 kind 字节");
        let mut eof = vec![0u8; 1];
        assert_eq!(stream.read(&mut eof).await.expect("EOF 读"), 0, "队列空 + 关闭 = EOF");
        assert_eq!(stream.close_error(), Some(String::new()), "正常关闭文本 = 空串");
    }

    /// 写方向：poll_write 入队 Ok；泵对坏句柄写失败退出后，后续 poll_write 报 BrokenPipe
    #[tokio::test]
    async fn write_then_broken_pipe_after_pump_exit() {
        let (mut stream, _cbs, _ud) = FfiStream::channel(0); // 假会话句柄 0 = BAD_HANDLE
        let n = stream.write(b"frame-bytes").await.expect("首次 poll_write 应 Ok（入队即成）");
        assert_eq!(n, 11);
        // 泵处理首块失败（BAD_HANDLE）退出 → rx drop → 信道满前 poll_reserve 返回 SendError
        for _ in 0..400 {
            match stream.write(b"x").await {
                Ok(_) => tokio::time::sleep(std::time::Duration::from_millis(25)).await,
                Err(e) => {
                    assert_eq!(e.kind(), io::ErrorKind::BrokenPipe, "泵退出后应 BrokenPipe: {e}");
                    return;
                }
            }
        }
        panic!("10s 内未观察到 BrokenPipe（写泵未按预期退出）");
    }
}
