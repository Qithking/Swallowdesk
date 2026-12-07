//! fs 绑定包（批次③）：`/peercap/fs/1.0.0` 文件传输（FFI 块流承载）。
//!
//! 接收（流模式）：ConverterCbs 只注册 open_fn（data_fn 未注册 = 流模式，io 由基座
//! ffi_blockstream_recv_file 消化）。流模式硬约束：BEGIN（job_id/total_len）传输中
//! 不可得（基座 job_info 仅任务完成后可查），进度以已写字节上报、完成后补真实值；
//! 512MiB 软限按已收字节数判定，超限删半写文件 + job_abort → 发送端 reader EOF
//! 确定性失败（等价旧「不发 CLOSE」决议）。失败路径静默（半写文件保留作续传水位），
//! 与旧 converter 语义一致。
//! 发送（fs_send）：ffi_blockstream_send + 专职线程 send_chunk 从头喂满 total_len
//! （BEGIN 重放/续传跳过由基座消化）→ send_end → job_wait 循环收尾。进度上层自算
//! （progress_fn=None：规避基座进度泵停机与 job_wait 返回间的 ud 异步竞态，
//! 喂入字节经 64KiB duplex 管道背压即实际发送速率）。

use std::collections::HashSet;
use std::ffi::c_void;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::json;

use crate::api::{cjson, cstr, node, peer_addr_of, short_id_of};
use crate::bus::Bus;
use crate::ffi::{self, ConverterCbs, handle::LightHandle};
use crate::frb_generated::StreamSink;

/// 协议名（上层 fs Converter 注册名；Gate target = 规范化相对路径）
pub const FS_PROTO: &str = "/peercap/fs/1.0.0";

/// 接收端软限（决议 2：512MiB；plan Risk 表「blockstream 大文件内存/1TiB 上限」）
pub const SOFT_LIMIT_BYTES: u64 = 512 * 1024 * 1024;

/// 出站拨号/传输超时
const SEND_TIMEOUT: Duration = Duration::from_secs(15);

/// job_wait 超时轮询周期（0 = 基座缺省 30s，同值显式传入）
const WAIT_SLICE_MS: u64 = 30_000;

/// 基座 FFI_ERR_TIMEOUT（fabric-ffi/src/error.rs；任务仍在后台，可继续 wait/abort）
const FFI_ERR_TIMEOUT: i32 = -4;

/// 读写块缓冲（基座块上限 256KiB）
const CHUNK: usize = 256 * 1024;

/// 进度节流周期（旧 spawn_progress 100ms 轮询口径）
const PROGRESS_INTERVAL: Duration = Duration::from_millis(100);

/// 传输事件（TRANSFER_BUS 承载；job_id 关联双端，Dart 按 job_id 去重）
/// peer = 对端设备代码（发送/接收视角均指对方；气泡/会话定位用）
#[derive(Debug, Clone)]
pub enum TransferEvent {
    /// 进度（发送=已喂入字节 / 接收=已写盘字节；接收端 total 传输中不可得填 0，
    /// 完成时补发真实 total；接收端 job_id 同理完成后才可得，传输中为空串）
    Progress { job_id: String, peer: String, name: String, bytes: u64, total: u64 },
    /// 完成（sha256 全块校验通过；双端各发一条，同 job_id）
    Done { job_id: String, peer: String, name: String, bytes: u64 },
    /// 失败（传输中断/校验失败/会话异常）
    Failed { job_id: String, peer: String, name: String, reason: String },
    /// 接收端软限拒绝（512MiB；流模式按已收字节数判定，不落盘，发送端确定性失败）
    Rejected { job_id: String, peer: String, name: String, reason: String },
}

/// 传输事件总线（进程级：发送端 fs_send 与接收端 open_fn 任务共用）
static TRANSFER_BUS: OnceLock<Bus<TransferEvent>> = OnceLock::new();

/// 接收目录（决议 2：默认 ~/Downloads/Swallowdesk；设置页运行期可改经 set_recv_dir）
static RECV_DIR: OnceLock<Mutex<PathBuf>> = OnceLock::new();

/// 断点续传存储（进程级 FFI 句柄；v1 resume key 恒新（job_id 纳秒唯一），水位查询
/// 实际恒 0——续传机制保留、同 job 重试路径未启用，跨进程恢复属 follow-up）
static RESUME_STORE: OnceLock<u64> = OnceLock::new();

/// 活动接收会话登记（session → ()；open_fn 登记、任务收尾移除，重复会话防线）
static ACTIVE_RECV: OnceLock<Mutex<HashSet<u64>>> = OnceLock::new();

/// init 装配入口（api.rs init_with_ports 调用；幂等——外部已设置则保留，
/// 测试/设置页可先于 init 显式注入；frb ignore：非 Dart 面）
#[flutter_rust_bridge::frb(ignore)]
pub fn init_recv_dir(dir: PathBuf) {
    let _ = RECV_DIR.set(Mutex::new(dir));
}

/// 默认接收目录（决议 2：HOME/Downloads/Swallowdesk；无 HOME 回退系统临时目录；frb ignore）
#[flutter_rust_bridge::frb(ignore)]
pub fn default_recv_dir() -> PathBuf {
    let home = std::env::var("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|_| std::env::temp_dir());
    home.join("Downloads").join("Swallowdesk")
}

/// 当前接收目录快照（chat 语音落盘同用，ticket 06）
pub(crate) fn recv_dir_now() -> PathBuf {
    RECV_DIR
        .get()
        .map(|l| l.lock().unwrap().clone())
        .unwrap_or_else(default_recv_dir)
}

/// 更改接收目录（设置页调用；未 init 报错）
pub fn set_recv_dir(dir: String) -> anyhow::Result<()> {
    RECV_DIR
        .get()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))?
        .lock()
        .unwrap()
        .clone_from(&PathBuf::from(dir));
    Ok(())
}

/// 查询接收目录（设置页展示用）
pub fn get_recv_dir() -> anyhow::Result<String> {
    Ok(recv_dir_now().to_string_lossy().to_string())
}

/// 进程级传输总线句柄
pub(crate) fn transfer_bus() -> &'static Bus<TransferEvent> {
    TRANSFER_BUS.get_or_init(|| Bus::new(256))
}

/// init 注册入口（api.rs init_with_ports 装配时调用）：流模式转换器 + 全局 resume store。
/// 无共享会话态（open_fn 自足），ud 传 null；close_fn 未注册（任务线程是事件权威，
/// 基座任务结束自动触发 converter 收尾，无需清理动作）。
pub(crate) fn init_state(registry: u64) -> anyhow::Result<()> {
    let mut store = 0u64;
    ffi::check(
        unsafe { ffi::ffi_resume_store_new(&mut store) },
        "ffi_resume_store_new",
    )?;
    let _ = RESUME_STORE.set(store); // 进程级永驻（同节点生命周期），不接 RAII

    let _ = ACTIVE_RECV.set(Mutex::new(HashSet::new()));
    let cbs = ConverterCbs { open_fn: Some(fs_open), data_fn: None, close_fn: None };
    ffi::check(
        unsafe {
            ffi::ffi_registry_register_converter(
                registry,
                cstr(FS_PROTO)?.as_ptr(),
                cbs,
                std::ptr::null_mut(),
            )
        },
        "ffi_registry_register_converter",
    )?;
    Ok(())
}

/// 测试与 Rust 侧消费钩子（Dart 走 subscribe_transfer_events 流）
#[flutter_rust_bridge::frb(ignore)]
pub fn subscribe_transfer_bus(
) -> anyhow::Result<tokio::sync::broadcast::Receiver<TransferEvent>> {
    Ok(transfer_bus().subscribe())
}

/// Dart 侧传输事件流（OS 线程阻塞转发，api.rs subscribe_events 同款模式）
pub fn subscribe_transfer_events(sink: StreamSink<TransferEvent>) -> anyhow::Result<()> {
    let mut rx = subscribe_transfer_bus()?;
    std::thread::spawn(move || loop {
        match rx.blocking_recv() {
            Ok(ev) => {
                let _ = sink.add(ev);
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
        }
    });
    Ok(())
}

// ---------- 接收端（流模式） ----------

/// 拨入会话打开（基座泵线程回调，须快速返回）：解析 ctx → 登记防重 → 后台任务
/// 接管（recv_file 消费会话 io + recv_read 循环落盘）。回调无返回值，任何放弃
/// （无 peer / 无文件名 / 重复会话）都会话闲置至对端 EOF 自行收尾。
unsafe extern "C" fn fs_open(ud: *mut c_void, session: u64, ctx_json: *const std::ffi::c_char) {
    let _ = ud; // 未注册共享态（open_fn 自足）
    let Ok(s) = (unsafe { std::ffi::CStr::from_ptr(ctx_json) }).to_str() else { return };
    let Ok(ctx) = serde_json::from_str::<serde_json::Value>(s) else { return };
    let peer_full = ctx.get("peer").and_then(|v| v.as_str()).unwrap_or("");
    let params = ctx.get("params").and_then(|v| v.as_str()).unwrap_or("");
    if peer_full.is_empty() || params.is_empty() {
        return; // 无法归属/无法落盘，放弃消费（会话随基座泵自行收尾）
    }
    // 对端设备代码（事件气泡定位；fallback 原串与 chat 事件同口径）
    let peer = short_id_of(peer_full).unwrap_or_else(|| peer_full.to_string());
    // 文件名归一（basename 防对端路径穿越；正常 target 恒纯文件名，行为不变）
    let Some(name) = Path::new(params).file_name().map(|n| n.to_string_lossy().to_string())
    else {
        return;
    };
    let Some(set) = ACTIVE_RECV.get() else { return };
    if !set.lock().unwrap().insert(session) {
        return; // 重复 open（异常防线）
    }
    crate::api::spawn_task(async move {
        // 回调线程不在宿主 reactor 上下文 → 全同步 FFI 序列放 spawn_blocking；
        // set 为 &'static 引用（Send），可安全跨 await
        let _ = tokio::task::spawn_blocking(move || run_recv(session, peer, name)).await;
        set.lock().unwrap().remove(&session);
    });
}

/// 接收任务：recv_file（消费会话 io）→ recv_read 循环弹块写盘（软限/进度）→
/// job_wait 收尾 → job_info 取真实 BEGIN → Done；失败静默（半写文件保留）。
fn run_recv(session: u64, peer: String, name: String) {
    // 1. 承接推送（会话句柄随即失效，io 由基座任务消费；resume store = 全局句柄）
    let mut job = 0u64;
    let rc = unsafe {
        ffi::ffi_blockstream_recv_file(
            session,
            RESUME_STORE.get().copied().unwrap_or(0),
            None,
            std::ptr::null_mut(),
            &mut job,
        )
    };
    if ffi::check(rc, "ffi_blockstream_recv_file").is_err() {
        return; // 会话已失效（close_fn/闲置收尾），静默
    }
    let job = LightHandle::wrap(job);

    // 2. 弹块写盘循环（recv_read 阻塞至有数据；0 长 = EOF）
    let dst = recv_dir_now().join(&name);
    if let Some(p) = dst.parent() {
        let _ = std::fs::create_dir_all(p);
    }
    let mut rejected: Option<String> = None;
    let mut file_err = false;
    let mut written = 0u64;
    let mut last_pub = Instant::now();
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(&dst)
        .ok();
    if file.is_none() {
        // 打不开落盘文件：中止基座任务（发送端确定性失败），静默
        file_err = true;
        unsafe { ffi::ffi_blockstream_job_abort(job.raw()) };
    }
    if let Some(f) = file.as_mut() {
        let mut buf = vec![0u8; CHUNK];
        loop {
            let mut n = 0u32;
            let rc = unsafe {
                ffi::ffi_blockstream_recv_read(job.raw(), buf.as_mut_ptr(), buf.len() as u32, &mut n)
            };
            if rc != 0 || n == 0 {
                break; // EOF（0 长）或读半部耗尽：弹块结束，结果以 job_wait 为准
            }
            if rejected.is_some() {
                continue; // 已拒收：排空管道防发送端卡死（abort 生效后 EOF 退出），不写盘
            }
            // 软限判定（决议 2；流模式按已收字节）：删半写文件 + abort → 发送端确定性失败
            if written + n as u64 > SOFT_LIMIT_BYTES {
                let _ = std::fs::remove_file(&dst);
                rejected = Some(format!("超出接收上限 {SOFT_LIMIT_BYTES} 字节"));
                unsafe { ffi::ffi_blockstream_job_abort(job.raw()) };
                continue;
            }
            if f.write_all(&buf[..n as usize]).is_err() {
                // 磁盘故障：中止接收（abort），静默失败（半写文件保留，等价旧 sink 错误路径）
                file_err = true;
                unsafe { ffi::ffi_blockstream_job_abort(job.raw()) };
                break;
            }
            written += n as u64;
            if last_pub.elapsed() >= PROGRESS_INTERVAL {
                last_pub = Instant::now();
                transfer_bus().publish(TransferEvent::Progress {
                    job_id: String::new(), // 传输中不可得（job_info 仅完成态）
                    peer: peer.clone(),
                    name: name.clone(),
                    bytes: written,
                    total: 0,
                });
            }
        }
    }

    // 3. 收尾：任务必须 join（abort 非即时）；TIMEOUT 分片轮询直至任务终态
    let wait = wait_job(job.raw());

    // 4. 事件结算
    if let Some(reason) = rejected {
        transfer_bus().publish(TransferEvent::Rejected {
            job_id: String::new(),
            peer,
            name,
            reason,
        });
        return;
    }
    if file_err {
        return; // 静默（旧 converter sink 错误路径同口径）
    }
    // 校验通过（EOF + Ok）：BEGIN 此刻可得 → 补真实 job_id/total 并结算 Done
    if wait.is_ok() {
        // 落盘收尾：flush + sync_all，确保发送端 fs_send 返回后文件完整可读（旧口径）；
        // 收尾失败按传输失败静默
        let synced = file
            .as_mut()
            .map(|f| f.flush().and_then(|_| f.sync_all()).is_ok())
            .unwrap_or(false);
        if synced {
            if let Ok(info) = json_call_begin(job.raw()) {
                if info.total_len > written {
                    // 补终值进度（节流错过尾部或 0 进度场景；以 BEGIN 为准）
                    transfer_bus().publish(TransferEvent::Progress {
                        job_id: info.job_id.clone(),
                        peer: peer.clone(),
                        name: name.clone(),
                        bytes: info.total_len,
                        total: info.total_len,
                    });
                }
                transfer_bus().publish(TransferEvent::Done {
                    job_id: info.job_id,
                    peer,
                    name,
                    bytes: info.total_len,
                });
                return;
            }
            // info 异常（理论不可达）：按失败静默
        }
    }
    // wait Err = 传输中断/校验失败：静默，半写文件保留（旧续传语义）
}

/// job_info 两段式查询（完成态 Begin JSON → fdto::Begin）
fn json_call_begin(job: u64) -> anyhow::Result<crate::ffi::dto::Begin> {
    let need = unsafe { ffi::ffi_blockstream_job_info(job, std::ptr::null_mut(), 0) };
    anyhow::ensure!(need > 0, "ffi_blockstream_job_info 协商失败: rc={need}");
    let mut buf = vec![0u8; need as usize];
    ffi::check(
        unsafe { ffi::ffi_blockstream_job_info(job, buf.as_mut_ptr().cast(), buf.len()) },
        "ffi_blockstream_job_info",
    )?;
    buf.truncate(buf.len() - 1); // 去 NUL
    Ok(serde_json::from_slice(&buf)?)
}

/// 任务收尾等待：TIMEOUT 分片轮询直至终态（大文件单次 30s 不够，任务后台持续）
fn wait_job(job: u64) -> anyhow::Result<()> {
    loop {
        let rc = unsafe { ffi::ffi_blockstream_job_wait(job, WAIT_SLICE_MS) };
        if rc == FFI_ERR_TIMEOUT {
            continue;
        }
        return ffi::check(rc, "ffi_blockstream_job_wait");
    }
}

// ---------- 发送端 ----------

/// 发送本地文件到对端（单文件；落盘位置 = 对端设置页「默认接受文件目录」）
pub async fn fs_send(short_id: String, local_path: String) -> anyhow::Result<String> {
    // 元数据先于拨号：本地文件不可读时快速失败（无事件）
    let src = PathBuf::from(&local_path);
    let meta =
        std::fs::metadata(&src).map_err(|e| anyhow::anyhow!("文件不可读 {local_path}: {e}"))?;
    let name = src
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .ok_or_else(|| anyhow::anyhow!("路径缺少文件名: {local_path}"))?;
    let total = meta.len();
    let job_id = next_id("job");

    // 反查地址 + 出站块流发送（open_tunnel 在基座内完成；离线/Gate 拒绝在此
    // 确定性失败，不产生事件——旧拨号失败口径）
    let node = node()?;
    let addr = peer_addr_of(node, &short_id, SEND_TIMEOUT).await?;
    let begin = cjson(&json!({"job_id": job_id, "path": name, "total_len": total}))?;
    let addr_c = cstr(&addr)?;
    let proto_c = cstr(FS_PROTO)?;
    let target_c = cstr(&name)?;
    let job = tokio::task::spawn_blocking(move || -> anyhow::Result<u64> {
        let mut job = 0u64;
        let rc = unsafe {
            ffi::ffi_blockstream_send(
                node,
                addr_c.as_ptr(),
                proto_c.as_ptr(),
                target_c.as_ptr(),
                SEND_TIMEOUT.as_millis() as u64,
                begin.as_ptr(),
                None, // 进度上层自算（规避基座进度泵 ud 竞态）
                std::ptr::null_mut(),
                &mut job,
            )
        };
        ffi::check(rc, "ffi_blockstream_send")?;
        Ok(job)
    })
    .await
    .map_err(|e| anyhow::anyhow!("发送任务失败: {e}"))??;
    let job = LightHandle::wrap(job);

    // 喂数线程：从 offset 0 顺序喂满 total_len（续传重放由基座消化）→ send_end →
    // job_wait 收尾；失败收敛 Failed 事件 + Err（旧 send_file 失败口径）
    let peer = short_id.clone();
    let job_id2 = job_id.clone();
    let name2 = name.clone();
    let res = tokio::task::spawn_blocking(move || send_loop(job.raw(), &peer, &name2, &src, total, job_id2))
        .await
        .map_err(|e| anyhow::anyhow!("发送任务失败: {e}"));
    match res {
        Ok(Ok(())) => Ok(job_id),
        Ok(Err(e)) => Err(anyhow::anyhow!("发送失败: {e}")),
        Err(e) => Err(e),
    }
}

/// 发送任务体（专职 blocking 线程）：读文件分块喂入 + 100ms 节流进度 + 收尾结算。
/// 任何失败先确保 job_wait join（句柄释放前置条件），再发 Failed。
fn send_loop(
    job: u64,
    peer: &str,
    name: &str,
    src: &Path,
    total: u64,
    job_id: String,
) -> anyhow::Result<()> {
    let mut file = std::fs::File::open(src)?;
    let mut buf = vec![0u8; CHUNK];
    let mut fed = 0u64;
    let mut last_sent = 0u64;
    let mut last_pub = Instant::now();
    let mut feed_err: Option<anyhow::Error> = None;
    loop {
        let n = match file.read(&mut buf) {
            Ok(n) => n,
            Err(e) => {
                feed_err = Some(anyhow::anyhow!("文件读取失败: {e}"));
                break;
            }
        };
        if n == 0 {
            break; // 全量喂毕
        }
        let rc = unsafe { ffi::ffi_blockstream_send_chunk(job, buf.as_ptr(), n as u32) };
        if let Err(e) = ffi::check(rc, "ffi_blockstream_send_chunk") {
            // 对端关闭（软限拒收/断连）：send_file 任务随即失败，停喂收尾
            feed_err = Some(e);
            break;
        }
        fed += n as u64;
        if last_pub.elapsed() >= PROGRESS_INTERVAL {
            last_pub = Instant::now();
            last_sent = fed;
            transfer_bus().publish(TransferEvent::Progress {
                job_id: job_id.clone(),
                peer: peer.to_string(),
                name: name.to_string(),
                bytes: fed,
                total,
            });
        }
    }
    // 喂满才调 send_end（提前 = UnexpectedEof 任务报错）；喂失败路径不再喂数
    let mut end_err = None;
    if feed_err.is_none() {
        if let Err(e) =
            ffi::check(unsafe { ffi::ffi_blockstream_send_end(job) }, "ffi_blockstream_send_end")
        {
            end_err = Some(e);
        }
    }
    // 任务必须 join（无论成败）：TIMEOUT 分片轮询直至终态
    let wait = wait_job(job);
    // 终值进度补发（节流可能错过尾部；与旧 emit_final_progress 口径一致）
    if fed > last_sent {
        transfer_bus().publish(TransferEvent::Progress {
            job_id: job_id.clone(),
            peer: peer.to_string(),
            name: name.to_string(),
            bytes: fed,
            total,
        });
    }
    if let Some(e) = feed_err.or(end_err) {
        transfer_bus().publish(TransferEvent::Failed {
            job_id,
            peer: peer.to_string(),
            name: name.to_string(),
            reason: e.to_string(),
        });
        return Err(e);
    }
    match wait {
        Ok(()) => {
            transfer_bus().publish(TransferEvent::Done {
                job_id,
                peer: peer.to_string(),
                name: name.to_string(),
                bytes: total,
            });
            Ok(())
        }
        Err(e) => {
            transfer_bus().publish(TransferEvent::Failed {
                job_id,
                peer: peer.to_string(),
                name: name.to_string(),
                reason: e.to_string(),
            });
            Err(e)
        }
    }
}

// ---------- id 工具 ----------

static ID_SEQ: AtomicU64 = AtomicU64::new(0);

/// uuid 形态 job id（时间纳秒 + 进程内序号；不引入 uuid 依赖）
fn next_id(prefix: &str) -> String {
    let n = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    format!("{prefix}:{n:x}-{}", ID_SEQ.fetch_add(1, Ordering::Relaxed))
}

// ---------- 接收目录（ticket 04 默认值链路测试） ----------

#[cfg(test)]
mod tests {
    use super::*;

    /// RECV_DIR 为 OnceLock 单向注入，合并串行单测避免并行测试相互污染：
    /// 默认值 = HOME 绝对路径展开（非 ~ 字面量，与 UI 占位对齐口径）+ set→get 即时生效
    #[test]
    fn recv_dir_default_and_set_get() {
        let d = default_recv_dir();
        assert!(d.is_absolute(), "默认目录须为绝对路径: {d:?}");
        if let Ok(home) = std::env::var("HOME") {
            assert_eq!(d, PathBuf::from(home).join("Downloads").join("Swallowdesk"));
        }
        if RECV_DIR.get().is_none() {
            assert_eq!(get_recv_dir().unwrap(), d.to_string_lossy());
        }
        init_recv_dir(PathBuf::from("/tmp/fabric-ffi-test-recv"));
        assert_eq!(get_recv_dir().unwrap(), "/tmp/fabric-ffi-test-recv");
    }
}
