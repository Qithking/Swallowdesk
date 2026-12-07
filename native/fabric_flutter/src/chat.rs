//! chat 绑定包（批次③）：`/peercap/chat/1.0.0` FFI 泵模式会话 + Rust→Dart 消息流。
//!
//! 协议（PF v1.6 §8.7.1）：DATA payload = `[len u32 LE][JSON {"msgId","ts","text"}]`，
//! 双端对称；非法信封违规计数（累计 3 次断连 FR-SESS-04，仅入站治理面）；
//! CLOSE/EOM 帧或对端 EOF（close_fn）= 会话结束。Gate target 恒为 `*`（Gate target 表）；
//! chat_send 复用既有会话（含对端拨入的），否则反查地址拨号建会话。
//!
//! FFI 数据面（批次③）：入站 = ConverterCbs 注册（data_fn 泵模式，基座逐帧转发回调）；
//! 出站 = ffi_open_tunnel（SessionDataCbs 蹦床）。共享态 SessionQueue：入站帧队列 +
//! 会话句柄 + 关闭标记，回调线程 push / 读循环任务 pop（notify 双检防漏）。

use std::collections::{HashMap, VecDeque};
use std::ffi::{c_char, c_void};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::api::{cstr, node, peer_addr_of, short_id_of};
use crate::bus::Bus;
use crate::ffi::{self, ConverterCbs, SessionDataCbs};
use crate::frb_generated::StreamSink;

/// 协议名（上层 chat Converter 注册名；Gate target 表 chat='*'）
pub const CHAT_PROTO: &str = "/peercap/chat/1.0.0";

/// 帧类型（ffi/mod.rs SessionDataCbs 注释口径）
pub(crate) const KIND_DATA: u8 = 0x01;
pub(crate) const KIND_CLOSE: u8 = 0x02;
/// EOM 标志位（基座 FLAG_EOM）
pub(crate) const FLAG_EOM: u8 = 0x01;

/// 出站拨号/会话建立超时
const DIAL_TIMEOUT: Duration = Duration::from_secs(15);

/// 一条聊天消息事件（CHAT_BUS 承载；from = 发送方设备代码）
#[derive(Debug, Clone)]
pub struct ChatMsgEvent {
    /// 发送方设备代码（short id）
    pub from: String,
    /// 原文（语音 = "[语音]" 兜底文案，供旧版对端/降级显示）
    pub text: String,
    /// 发送方时间戳（Unix 毫秒）
    pub ts: i64,
    /// 消息种类（ticket 06）："text" / "voice"
    pub kind: String,
    /// 语音时长（秒；文本恒 0）
    pub dur_secs: u32,
    /// 语音落盘绝对路径（接收端按传输目录口径落盘；文本恒空串）
    pub voice_path: String,
    /// 语音波形振幅 0-9（发送端录音采集，随元帧透传；文本空集）
    pub wave: Vec<u8>,
}

/// 语音消息元数据（信封 voice 字段；ticket 06）
#[derive(Debug, Clone)]
pub(crate) struct VoiceMeta {
    /// 时长（秒）
    pub dur: u32,
    /// 音频总字节数（分片收流边界）
    pub bytes: u64,
    /// 落盘文件名（voice-<nanos:x>-<seq>.wav，msgId 唯一段防冲突）
    pub name: String,
    /// 波形振幅 0-9（≤32 项）
    pub wave: Vec<u8>,
}

/// 语音单条上限（60s 上限下 wav 16k mono ≈ 2MB，留余量防异常超长录音）
const VOICE_MAX_BYTES: u64 = 8 * 1024 * 1024;
/// 音频分片帧大小（单帧 ≤ 64KB，远低于基座 1MiB 帧上限）
const VOICE_CHUNK: usize = 64 * 1024;

/// 消息事件总线（进程级：本端 api 与对端拨入转换器共用，from 字段区分来源）
static CHAT_BUS: OnceLock<Bus<ChatMsgEvent>> = OnceLock::new();
/// 全局 chat 状态（init 注册时存入；chat_send 会话复用/拨号路径使用）
static CHAT_STATE: OnceLock<Arc<ChatState>> = OnceLock::new();

/// FFI 泵模式会话共享态（chat/rc 出入站共用）：入站帧队列 + 会话句柄 + 关闭标记。
/// 基座泵线程（data_fn 回调）push，上层读循环任务 pop；notify 双检防漏；
/// 出站会话 close_fn 首次触发时经 Arc::from_raw 释放托管引用（mark_closed 幂等）。
pub(crate) struct SessionQueue {
    /// 基座会话句柄（写方向 ffi_session_write；0 = 未登记/已拆除；rc 拨号路径同用）
    pub(crate) session: AtomicU64,
    /// 入站帧队列（kind, flags, payload）
    rx: Mutex<VecDeque<(u8, u8, Vec<u8>)>>,
    /// 会话已关闭（对端 EOF close_fn 或本地拆除；置位后 pop 返回 None）
    closed: AtomicBool,
    /// 生产者通知
    notify: tokio::sync::Notify,
    /// 发送互斥（ticket 06）：语音 = 元帧 + 多分片帧序列，须与文本帧串行，
    /// 防文本帧插入分片间破坏接收端收流状态机
    pub(crate) tx_lock: tokio::sync::Mutex<()>,
}

impl SessionQueue {
    pub(crate) fn new() -> Self {
        Self {
            session: AtomicU64::new(0),
            rx: Mutex::new(VecDeque::new()),
            closed: AtomicBool::new(false),
            notify: tokio::sync::Notify::new(),
            tx_lock: tokio::sync::Mutex::new(()),
        }
    }

    /// 帧入队（基座泵回调线程执行，须快速返回）
    pub(crate) fn push(&self, kind: u8, flags: u8, payload: &[u8]) {
        self.rx.lock().unwrap().push_back((kind, flags, payload.to_vec()));
        self.notify.notify_one();
    }

    /// 关闭置位（幂等）；返回 true = 首次置位（出站 Arc 托管释放判据）
    pub(crate) fn mark_closed(&self) -> bool {
        let first = !self.closed.swap(true, Ordering::SeqCst);
        self.notify.notify_one();
        first
    }

    /// 会话句柄（违规上报/本地拆除用；0 = 未就绪）
    pub(crate) fn session_raw(&self) -> u64 {
        self.session.load(Ordering::SeqCst)
    }

    /// 出队：队列优先，关闭次之，notify 等待（注册前后双检防漏）。
    /// 返回 None = 队列空且会话已关闭（EOF）。
    pub(crate) async fn pop(&self) -> Option<(u8, u8, Vec<u8>)> {
        loop {
            if let Some(f) = self.rx.lock().unwrap().pop_front() {
                return Some(f);
            }
            if self.closed.load(Ordering::SeqCst) {
                return None;
            }
            let n = self.notify.notified();
            tokio::pin!(n);
            if let Some(f) = self.rx.lock().unwrap().pop_front() {
                return Some(f);
            }
            if self.closed.load(Ordering::SeqCst) {
                return None;
            }
            n.await;
        }
    }

    /// 写一帧（ffi_session_write 内部 block_on → spawn_blocking）
    pub(crate) async fn write(&self, kind: u8, flags: u8, payload: &[u8]) -> anyhow::Result<()> {
        let session = self.session_raw();
        anyhow::ensure!(session != 0, "会话尚未就绪");
        let payload = payload.to_vec();
        let rc = tokio::task::spawn_blocking(move || unsafe {
            ffi::ffi_session_write(session, kind, flags, payload.as_ptr(), payload.len() as u32)
        })
        .await
        .map_err(|e| anyhow::anyhow!("会话写任务失败: {e}"))?;
        ffi::check(rc, "ffi_session_write")
    }

    /// 本地主动拆除：ffi_session_close（发 CLOSE + 停泵）+ 置位关闭标记。
    /// EOF 后句柄已清（BAD_HANDLE 静默）；swap 防重复 close。
    pub(crate) async fn shutdown(&self, reason: &str) {
        let session = self.session.swap(0, Ordering::SeqCst);
        if session != 0 {
            if let Ok(r) = cstr(reason) {
                let _ = tokio::task::spawn_blocking(move || unsafe {
                    ffi::ffi_session_close(session, r.as_ptr())
                })
                .await;
            }
        }
        self.mark_closed();
    }
}

/// chat 全局状态：会话表 + 拨号串行化（FRB 忽略：Dart 走顶层函数）
#[flutter_rust_bridge::frb(ignore)]
pub struct ChatState {
    /// 会话表（key = 对端设备代码；发送/拨入两个方向共用一张表）
    sessions: Mutex<HashMap<String, Arc<SessionQueue>>>,
    /// 拨号串行化（防并发 chat_send 双拨对端产生双会话）
    dial_guard: tokio::sync::Mutex<()>,
}

impl ChatState {
    /// 会话表查询（chat_has_session 断言复用语义）
    pub fn has_session(&self, peer_short: &str) -> bool {
        self.sessions.lock().unwrap().contains_key(peer_short)
    }

    /// 按 session 句柄反查队列（入站泵回调只有句柄，无 key）
    fn queue_of_session(&self, session: u64) -> Option<Arc<SessionQueue>> {
        self.sessions
            .lock()
            .unwrap()
            .values()
            .find(|q| q.session_raw() == session)
            .cloned()
    }
}

/// 全局状态句柄（init 注册；未 init 报错）
fn chat_state() -> anyhow::Result<Arc<ChatState>> {
    CHAT_STATE
        .get()
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))
}

// ---------- 出站蹦床（ud = Arc<SessionQueue>，open_tunnel 先行装配） ----------

unsafe extern "C" fn chat_out_data(
    ud: *mut c_void, _session: u64, kind: u8, flags: u8, data: *const u8, len: u32,
) {
    let q = unsafe { &*(ud as *const SessionQueue) };
    let payload =
        if data.is_null() || len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(data, len as usize) } };
    q.push(kind, flags, payload);
}

unsafe extern "C" fn chat_out_close(ud: *mut c_void, _session: u64, _err: *const c_char) {
    let q = unsafe { &*(ud as *const SessionQueue) };
    // 首次关闭才释放托管引用（close_fn 可能多次触达时防双 from_raw）
    if q.mark_closed() {
        drop(unsafe { Arc::from_raw(ud as *const SessionQueue) });
    }
}

// ---------- 入站蹦床（ud = ChatState 静态指针，converter 永驻进程） ----------

unsafe extern "C" fn chat_in_open(ud: *mut c_void, session: u64, ctx_json: *const c_char) {
    let state = unsafe { &*(ud as *const ChatState) };
    let Ok(ctx) = (unsafe { std::ffi::CStr::from_ptr(ctx_json) }).to_str()
        .map(|s| serde_json::from_str::<serde_json::Value>(s))
        .unwrap_or_else(|_| Ok(serde_json::Value::Null))
    else {
        return;
    };
    let peer_full = ctx.get("peer").and_then(|v| v.as_str()).unwrap_or("");
    if peer_full.is_empty() {
        return; // 无 peer 无法归属会话，放弃消费（会话随基座泵自行收尾）
    }
    // from = 对端设备代码（解析失败回退原文，测试 duplex 用例依赖该 fallback）
    let from = short_id_of(peer_full).unwrap_or_else(|| peer_full.to_string());
    let q = Arc::new(SessionQueue::new());
    q.session.store(session, Ordering::SeqCst);
    state.sessions.lock().unwrap().insert(from.clone(), q.clone());
    // 读循环接管（回调线程不在宿主 reactor 上下文 → 经 init 存入的 Handle spawn）；
    // 退出（CLOSE/EOM/EOF/违规断连）清会话表
    let peer = from.clone();
    crate::api::spawn_task(async move {
        // 捕获 &'static ChatState 引用（裸指针作 upvar 恒存活跨 await，非 Send）
        pump_loop(&peer, &q, true).await;
        state.sessions.lock().unwrap().remove(&peer);
    });
}

unsafe extern "C" fn chat_in_data(
    ud: *mut c_void, session: u64, kind: u8, flags: u8, data: *const u8, len: u32,
) {
    let state = unsafe { &*(ud as *const ChatState) };
    let payload =
        if data.is_null() || len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(data, len as usize) } };
    if let Some(q) = state.queue_of_session(session) {
        q.push(kind, flags, payload);
    }
}

unsafe extern "C" fn chat_in_close(ud: *mut c_void, session: u64, _err: *const c_char) {
    let state = unsafe { &*(ud as *const ChatState) };
    if let Some(q) = state.queue_of_session(session) {
        q.mark_closed();
    }
}

/// 读循环：DATA→信封→消息总线；语音消息 = 元帧 + 分片帧序列（ticket 06），
/// 元帧声明字节数，收满即落盘发布；CLOSE/EOM/EOF 结束会话；非法信封违规计数
/// （累计 3 次断连 FR-SESS-04）。governance=false（拨号方向，无治理面）解析失败
/// 直接结束会话；true（拨入方向）超限经 report_violation 断连。
async fn pump_loop(peer: &str, q: &SessionQueue, governance: bool) {
    // 语音收流中（元帧已至，等待后续分片帧收满 bytes；元帧 ts 一并保存）
    let mut voice_rx: Option<(VoiceMeta, Vec<u8>, i64)> = None;
    loop {
        let Some((kind, flags, payload)) = q.pop().await else {
            return; // EOF（close_fn 已触发）= 会话结束
        };
        match kind {
            KIND_DATA => {
                // 语音收流态：所有 DATA 帧都是音频分片（发送互斥保证帧序）
                if let Some((meta, buf, _ts)) = voice_rx.as_mut() {
                    buf.extend_from_slice(&payload);
                    if buf.len() as u64 > meta.bytes {
                        // 超声明字节数 = 协议破坏，按违规处理
                        voice_rx = None;
                        let ok = if governance {
                            let reason = cstr("chat 语音分片超长").expect("固定文案无 NUL");
                            let rc =
                                unsafe { ffi::ffi_session_report_violation(q.session_raw(), reason.as_ptr()) };
                            rc == 1
                        } else {
                            false
                        };
                        if ok {
                            q.shutdown("chat 语音分片超长断连（FR-SESS-04）").await;
                        }
                        if !governance {
                            return; // 拨号方向直接结束
                        }
                        continue;
                    }
                    if buf.len() as u64 == meta.bytes {
                        let (meta, buf, ts) = voice_rx.take().unwrap();
                        let path = save_voice(&meta.name, &buf);
                        chat_bus().publish(ChatMsgEvent {
                            from: peer.to_string(),
                            text: "[语音]".into(),
                            ts,
                            kind: "voice".into(),
                            dur_secs: meta.dur,
                            voice_path: path,
                            wave: meta.wave,
                        });
                    }
                    if flags & FLAG_EOM != 0 {
                        return; // EOM = 会话结束（PF v1.6 §8.7.1）
                    }
                    continue;
                }
                // 消息送达（EOM 帧的 payload 也是最后一条消息，先送达再结束）
                match parse_msg(&payload) {
                    Ok((text, ts, voice)) => {
                        if let Some(meta) = voice {
                            // 语音元帧：转入收流态，等待后续分片帧（bytes=0 视为空语音直接发布）
                            if meta.bytes == 0 {
                                let path = save_voice(&meta.name, &[]);
                                chat_bus().publish(ChatMsgEvent {
                                    from: peer.to_string(),
                                    text: "[语音]".into(),
                                    ts,
                                    kind: "voice".into(),
                                    dur_secs: meta.dur,
                                    voice_path: path,
                                    wave: meta.wave,
                                });
                            } else {
                                // 先取容量再移交所有权（避免 clone）
                                let cap = meta.bytes as usize;
                                voice_rx = Some((meta, Vec::with_capacity(cap), ts));
                            }
                        } else {
                            chat_bus().publish(ChatMsgEvent {
                                from: peer.to_string(),
                                text,
                                ts,
                                kind: "text".into(),
                                dur_secs: 0,
                                voice_path: String::new(),
                                wave: Vec::new(),
                            });
                        }
                    }
                    Err(()) => {
                        if governance {
                            let reason = cstr("chat 信封非法").expect("固定文案无 NUL");
                            if unsafe {
                                ffi::ffi_session_report_violation(q.session_raw(), reason.as_ptr())
                            } == 1 {
                                // 违规累计 3 次：必须再 session_close（FABRIC_H 口径）
                                q.shutdown("chat 违规累计 3 次断连（FR-SESS-04）").await;
                                return;
                            }
                        } else {
                            return; // 拨号方向（无 ctx）：解码失败直接结束
                        }
                    }
                }
                if flags & FLAG_EOM != 0 {
                    return; // EOM = 会话结束（PF v1.6 §8.7.1）
                }
            }
            KIND_CLOSE => return, // 对端 CLOSE = 会话结束
            _ => {}               // Ack/Ping/Meta chat v1 不处理，忽略
        }
    }
}

/// 语音落盘（接收端，按传输目录口径）：recv_dir/<name>；目录未创建先建；
/// 失败返回空串（事件照发，path 空 = 播放不可用，气泡降级显示时长）
fn save_voice(name: &str, data: &[u8]) -> String {
    let dst = crate::files::recv_dir_now().join(name);
    if let Some(p) = dst.parent() {
        let _ = std::fs::create_dir_all(p);
    }
    match std::fs::write(&dst, data) {
        Ok(()) => dst.to_string_lossy().to_string(),
        Err(_) => String::new(),
    }
}

/// 进程级消息总线句柄（pub(crate)：api.rs subscribe 转发与本模块共用）
pub(crate) fn chat_bus() -> &'static Bus<ChatMsgEvent> {
    CHAT_BUS.get_or_init(|| Bus::new(256))
}

/// init 注册入口（api.rs init_with_ports 装配时调用）：应用转换器注册进
/// 非内建注册表（ud = ChatState 泄漏指针，converter 进程级永驻无需回收）
pub(crate) fn init_state(registry: u64) -> anyhow::Result<()> {
    let state = Arc::new(ChatState {
        sessions: Mutex::new(HashMap::new()),
        dial_guard: tokio::sync::Mutex::new(()),
    });
    let ud = Arc::into_raw(state.clone()) as *mut ChatState as *mut c_void;
    let cbs = ConverterCbs {
        open_fn: Some(chat_in_open),
        data_fn: Some(chat_in_data),
        close_fn: Some(chat_in_close),
    };
    ffi::check(
        unsafe { ffi::ffi_registry_register_converter(registry, cstr(CHAT_PROTO)?.as_ptr(), cbs, ud) },
        "chat 转换器注册",
    )?;
    let _ = CHAT_STATE.set(state);
    Ok(())
}

/// 测试与 Rust 侧消费钩子（Dart 走 subscribe_chat_events 流）
#[flutter_rust_bridge::frb(ignore)]
pub fn subscribe_chat_bus() -> anyhow::Result<tokio::sync::broadcast::Receiver<ChatMsgEvent>> {
    Ok(chat_bus().subscribe())
}

/// Dart 侧消息流（OS 线程阻塞转发，api.rs subscribe_events 同款模式）
pub fn subscribe_chat_events(sink: StreamSink<ChatMsgEvent>) -> anyhow::Result<()> {
    let mut rx = subscribe_chat_bus()?;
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

/// 会话表查询（未 init 报错）
pub fn chat_has_session(short_id: String) -> anyhow::Result<bool> {
    Ok(chat_state()?.has_session(&short_id))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 语音元帧信封 roundtrip：编码 → 解码全字段还原（ticket 06 验收④协议层）
    #[test]
    fn voice_envelope_roundtrip() {
        let meta = VoiceMeta {
            dur: 12,
            bytes: 384_000,
            name: "voice-19a2b3c-7.wav".into(),
            wave: vec![0, 3, 7, 9, 5, 1],
        };
        let payload = encode_voice_envelope("msg:abc-1", 1733500000000, &meta);
        let (text, ts, voice) = parse_msg(&payload).expect("合法信封");
        assert_eq!(text, "[语音]"); // 兜底文案随信封保留
        assert_eq!(ts, 1733500000000);
        let v = voice.expect("voice 字段识别");
        assert_eq!(v.dur, 12);
        assert_eq!(v.bytes, 384_000);
        assert_eq!(v.name, "voice-19a2b3c-7.wav");
        assert_eq!(v.wave, vec![0, 3, 7, 9, 5, 1]);
    }

    /// 文本信封无 voice 字段 → None（旧消息形状不受影响）
    #[test]
    fn plain_text_envelope_has_no_voice() {
        let payload = encode_payload("msg:t-1", 42, "hello");
        let (text, ts, voice) = parse_msg(&payload).expect("合法信封");
        assert_eq!((text.as_str(), ts), ("hello", 42));
        assert!(voice.is_none());
    }

    /// 分片收流状态机：元帧 → 2 分片 → 收满落盘发布 voice 事件（path 文件内容 = 分片拼接）
    #[tokio::test]
    async fn voice_rx_state_machine_saves_file() {
        // 与 files.rs 接收目录测试共用临时目录（OnceLock 单向注入，先到先定；
        // 文件名含纳秒唯一，双方互不冲突且不污染用户 Downloads）
        crate::files::init_recv_dir(std::path::PathBuf::from("/tmp/fabric-ffi-test-recv"));
        let mut rx = subscribe_chat_bus().expect("总线订阅");
        let q = SessionQueue::new();
        let audio: Vec<u8> = (0..100_000u32).map(|i| (i % 251) as u8).collect();
        let meta = VoiceMeta {
            dur: 3,
            bytes: audio.len() as u64,
            name: format!("voice-test-{}.wav", std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()),
            wave: vec![9, 4],
        };
        q.push(KIND_DATA, 0, &encode_voice_envelope("msg:rx-1", 1733500000001, &meta));
        let (a, b) = audio.split_at(60_000);
        q.push(KIND_DATA, 0, a);
        q.push(KIND_DATA, 0, b);
        q.push(KIND_DATA, 0, &encode_payload("msg:rx-2", 1733500000002, "hi")); // 收满后的后续文本
        q.push(KIND_CLOSE, 0, b"");
        // 测试进程无 init 装配的 RT Handle，直接用测试自身的 tokio runtime
        tokio::spawn(async move { pump_loop("P_A", &q, false).await; });
        let mut voice_ev = None;
        let mut text_ev = None;
        for _ in 0..2 {
            let ev = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv())
                .await
                .expect("事件超时")
                .expect("总线未关闭");
            if ev.kind == "voice" && voice_ev.is_none() {
                voice_ev = Some(ev);
            } else if ev.kind == "text" {
                text_ev = Some(ev);
            }
        }
        let ev = voice_ev.expect("voice 事件未发布");
        assert_eq!(ev.from, "P_A");
        assert_eq!(ev.dur_secs, 3);
        assert_eq!(ev.wave, vec![9, 4]);
        assert_eq!(ev.ts, 1733500000001);
        assert!(!ev.voice_path.is_empty(), "落盘失败 path 为空");
        let saved = std::fs::read(&ev.voice_path).expect("落盘文件可读");
        assert_eq!(saved, audio, "落盘内容 = 分片拼接");
        assert!(text_ev.is_some(), "收满后的文本帧正常解析发布");
    }
}

/// 发送一条聊天文本（复用既有会话，含对端拨入的；否则反查地址拨号建会话）
pub async fn chat_send(short_id: String, text: String) -> anyhow::Result<String> {
    let state = chat_state()?;
    let q = ensure_session(&state, &short_id).await?;
    let _tx = q.tx_lock.lock().await;
    send_via(&q, &text).await
}

/// 发送一条语音消息（ticket 06）：本地 wav 文件读入 → 元帧（时长/字节数/文件名/
/// 波形）+ 64KB 分片帧序列。tx_lock 与文本发送互斥，保证元帧+分片原子不被文本插队。
/// 返回 msgId（UI 侧本地回显气泡用，同 chat_send 不经事件流）
pub async fn chat_send_voice(
    short_id: String,
    wav_path: String,
    dur_secs: u32,
    wave: Vec<u8>,
) -> anyhow::Result<String> {
    // 本地文件读入（上限校验防异常超长录音挤占会话）
    let audio = tokio::fs::read(&wav_path)
        .await
        .map_err(|e| anyhow::anyhow!("语音文件读取失败: {e}"))?;
    anyhow::ensure!(
        !audio.is_empty() && audio.len() as u64 <= VOICE_MAX_BYTES,
        "语音文件为空或超出上限 {VOICE_MAX_BYTES} 字节"
    );
    anyhow::ensure!(wave.len() <= 32, "波形数据超出 32 项上限");

    let state = chat_state()?;
    let q = ensure_session(&state, &short_id).await?;
    let _tx = q.tx_lock.lock().await;
    let msg_id = next_id("msg");
    // 文件名 = voice-<msgId 唯一段>.wav（msgId 含纳秒+序号全局唯一，落盘零冲突）
    let name = format!("voice-{}.wav", msg_id.trim_start_matches("msg:"));
    let meta = VoiceMeta { dur: dur_secs, bytes: audio.len() as u64, name, wave };
    q.write(KIND_DATA, 0, &encode_voice_envelope(&msg_id, now_millis(), &meta)).await?;
    for chunk in audio.chunks(VOICE_CHUNK) {
        q.write(KIND_DATA, 0, chunk).await?;
    }
    Ok(msg_id)
}

/// 会话就绪（快路径 → dial_guard 串行拨号 → 双检；chat_send/chat_send_voice 共用）
async fn ensure_session(state: &Arc<ChatState>, short_id: &str) -> anyhow::Result<Arc<SessionQueue>> {
        let existing = state.sessions.lock().unwrap().get(short_id).cloned();
        if let Some(q) = existing {
            return Ok(q);
        }
        let _guard = state.dial_guard.lock().await;
        let existing = state.sessions.lock().unwrap().get(short_id).cloned();
        if let Some(q) = existing {
            return Ok(q);
        }
        let node = node()?;
        let addr = peer_addr_of(node, short_id, DIAL_TIMEOUT).await?;
        let q = Arc::new(SessionQueue::new());
        // Pumped：帧可在 open_tunnel 返回前到达 → 回调 ud 先行装配
        // （ud = Arc 托管引用 +1，close_fn 首次触发时释放；进程级兜底不注销）
        let ud = Arc::into_raw(q.clone()) as *mut SessionQueue as *mut c_void as usize;
        let cbs = SessionDataCbs { data_fn: Some(chat_out_data), close_fn: Some(chat_out_close) };
        let (a, p, t) = (cstr(&addr)?, cstr(CHAT_PROTO)?, cstr("*")?);
        // last_error 是线程局部：须在产生 rc 的同线程取回（spawn_blocking 跨线程读恒为空）；
        // 句柄在闭包内声明并返回带出（u64 是 Copy，外层变量经 move 捕获的是副本，写不回去）
        let short = short_id.to_string();
        let (rc, last, sess) = tokio::task::spawn_blocking(move || unsafe {
            let mut sess = 0u64;
            let rc = ffi::ffi_open_tunnel(
                node, a.as_ptr(), p.as_ptr(), t.as_ptr(),
                DIAL_TIMEOUT.as_millis() as u64, cbs, ud as *mut c_void, &mut sess,
            );
            (rc, ffi::last_error(), sess)
        })
        .await
        .map_err(|e| anyhow::anyhow!("chat 拨号任务失败: {e}"))?;
        anyhow::ensure!(rc == 0, "chat 拨号失败: rc={rc}（{last}）");
        q.session.store(sess, Ordering::SeqCst);
        state.sessions.lock().unwrap().insert(short.clone(), q.clone());
        // 出站读循环：退出（CLOSE/EOM/EOF）清会话表；无治理面
        let st = state.clone();
        let peer = short.clone();
        let pump_q = q.clone();
        crate::api::spawn_task(async move {
            pump_loop(&peer, &pump_q, false).await;
            st.sessions.lock().unwrap().remove(&peer);
        });
        Ok(q)
}

/// 经既有会话发一条文本消息（每条独立 DATA 帧不带 EOM，长会话语义；
/// 发送锁由调用方持有——chat_send/chat_send_voice 共用同一把防插队）
async fn send_via(q: &SessionQueue, text: &str) -> anyhow::Result<String> {
    let msg_id = next_id("msg");
    let payload = encode_payload(&msg_id, now_millis(), text);
    q.write(KIND_DATA, 0, &payload).await?;
    Ok(msg_id)
}

// ---------- 信封与 id 工具 ----------

static ID_SEQ: AtomicU64 = AtomicU64::new(0);

/// 当前 Unix 毫秒（信封 ts 字段）
fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

/// uuid 形态 id（时间纳秒 + 进程内序号；不引入 uuid 依赖）
fn next_id(prefix: &str) -> String {
    let n = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    format!("{prefix}:{n:x}-{}", ID_SEQ.fetch_add(1, Ordering::Relaxed))
}

/// 编码 chat 信封 payload：`[len u32 LE][JSON {"msgId","ts","text"}]`（PF v1.6 §8.7.1）
pub(crate) fn encode_payload(msg_id: &str, ts: i64, text: &str) -> Vec<u8> {
    let body = serde_json::json!({"msgId": msg_id, "ts": ts, "text": text}).to_string();
    let mut payload = Vec::with_capacity(4 + body.len());
    payload.extend_from_slice(&(body.len() as u32).to_le_bytes());
    payload.extend_from_slice(body.as_bytes());
    payload
}

/// 编码语音元帧 payload：信封 voice 字段携带时长/字节数/文件名/波形（ticket 06）。
/// text 保留 "[语音]" 兜底文案（无 voice 字段的消费方可降级显示）
pub(crate) fn encode_voice_envelope(msg_id: &str, ts: i64, meta: &VoiceMeta) -> Vec<u8> {
    let body = serde_json::json!({
        "msgId": msg_id, "ts": ts, "text": "[语音]",
        "voice": {"dur": meta.dur, "bytes": meta.bytes, "name": meta.name, "wave": meta.wave},
    })
    .to_string();
    let mut payload = Vec::with_capacity(4 + body.len());
    payload.extend_from_slice(&(body.len() as u32).to_le_bytes());
    payload.extend_from_slice(body.as_bytes());
    payload
}

/// 语音元数据解码（信封 voice 字段；缺失/形状不符 = None 走文本路径）
fn parse_voice(v: &serde_json::Value) -> Option<VoiceMeta> {
    let v = v.get("voice")?;
    Some(VoiceMeta {
        dur: v.get("dur")?.as_u64()? as u32,
        bytes: v.get("bytes")?.as_u64()?,
        name: v.get("name")?.as_str()?.to_string(),
        wave: v
            .get("wave")
            .and_then(|w| w.as_array())
            .map(|a| a.iter().filter_map(|x| x.as_u64().map(|n| n as u8)).collect())
            .unwrap_or_default(),
    })
}

/// 解码 chat 信封；len 严格匹配（信封自校验），失败由调用方按违规处理。
/// 返回 (text, ts, voice)；voice = Some 即语音元帧（ticket 06）
pub(crate) fn parse_msg(payload: &[u8]) -> Result<(String, i64, Option<VoiceMeta>), ()> {
    if payload.len() < 4 {
        return Err(());
    }
    let len = u32::from_le_bytes([payload[0], payload[1], payload[2], payload[3]]) as usize;
    if len != payload.len() - 4 {
        return Err(());
    }
    let v: serde_json::Value = serde_json::from_slice(&payload[4..]).map_err(|_| ())?;
    let text = v.get("text").ok_or(())?.as_str().ok_or(())?.to_string();
    let ts = v.get("ts").ok_or(())?.as_i64().ok_or(())?;
    Ok((text, ts, parse_voice(&v)))
}
