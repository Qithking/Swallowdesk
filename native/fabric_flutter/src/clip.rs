//! clip 绑定包（批次④）：`/peercap/clip/1.0.0` FFI 泵模式会话 + Rust→Dart 剪贴板文本流。
//!
//! 协议（PF v2.0 §8.7.6）：DATA payload = `[len u32 LE][JSON {"ts","text"}]`（无 msgId，
//! 与 chat 三字段信封不同），双端对称；非法信封违规计数（累计 3 次断连 FR-SESS-04，
//! 仅入站治理面，CLIP-001）；CLOSE/EOM 帧或对端 EOF（close_fn）= 会话结束。
//! Gate target 恒为 `*`（Gate target 表）；clip_send 复用既有会话（含对端拨入的），
//! 否则反查地址拨号（CLIP-002）。会话承载复用 chat.rs 的 SessionQueue 泵模式共享态。
//!
//! FFI 数据面：入站 = ConverterCbs 注册（data_fn 泵模式，基座逐帧转发回调）；
//! 出站 = ffi_open_tunnel（SessionDataCbs 蹦床）。回调线程 push / 读循环任务 pop
//! （notify 双检防漏）。图片（base64 分片）不进本轮，PF v2.0 登记 follow-up。

use std::collections::HashMap;
use std::ffi::{c_char, c_void};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::api::{cstr, node, peer_addr_of, short_id_of};
use crate::bus::Bus;
use crate::chat::{SessionQueue, FLAG_EOM, KIND_CLOSE, KIND_DATA};
use crate::ffi::{self, ConverterCbs, SessionDataCbs};
use crate::frb_generated::StreamSink;

/// 协议名（上层 clip Converter 注册名；Gate target 表 clip='*'）
pub const CLIP_PROTO: &str = "/peercap/clip/1.0.0";

/// 出站拨号/会话建立超时
const DIAL_TIMEOUT: Duration = Duration::from_secs(15);

/// 一条剪贴板同步事件（CLIP_BUS 承载；from = 发送方设备代码）
#[derive(Debug, Clone)]
pub struct ClipMsgEvent {
    /// 发送方设备代码（short id）
    pub from: String,
    /// 剪贴板文本（不转义不加工）
    pub text: String,
    /// 发送方时间戳（Unix 毫秒）
    pub ts: i64,
}

/// 剪贴板事件总线（进程级：本端 api 与对端拨入转换器共用，from 字段区分来源）
static CLIP_BUS: OnceLock<Bus<ClipMsgEvent>> = OnceLock::new();
/// 全局 clip 状态（init 注册时存入；clip_send 会话复用/拨号路径使用）
static CLIP_STATE: OnceLock<Arc<ClipState>> = OnceLock::new();

/// clip 全局状态：会话表 + 拨号串行化（FRB 忽略：Dart 走顶层函数）
#[flutter_rust_bridge::frb(ignore)]
pub struct ClipState {
    /// 会话表（key = 对端设备代码；发送/拨入两个方向共用一张表）
    sessions: Mutex<HashMap<String, Arc<SessionQueue>>>,
    /// 拨号串行化（防并发 clip_send 双拨对端产生双会话）
    dial_guard: tokio::sync::Mutex<()>,
}

impl ClipState {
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
fn clip_state() -> anyhow::Result<Arc<ClipState>> {
    CLIP_STATE
        .get()
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))
}

// ---------- 出站蹦床（ud = Arc<SessionQueue>，open_tunnel 先行装配） ----------

unsafe extern "C" fn clip_out_data(
    ud: *mut c_void, _session: u64, kind: u8, flags: u8, data: *const u8, len: u32,
) {
    let q = unsafe { &*(ud as *const SessionQueue) };
    let payload = if data.is_null() || len == 0 {
        &[][..]
    } else {
        unsafe { std::slice::from_raw_parts(data, len as usize) }
    };
    q.push(kind, flags, payload);
}

unsafe extern "C" fn clip_out_close(ud: *mut c_void, _session: u64, _err: *const c_char) {
    let q = unsafe { &*(ud as *const SessionQueue) };
    // 首次关闭才释放托管引用（close_fn 可能多次触达时防双 from_raw）
    if q.mark_closed() {
        drop(unsafe { Arc::from_raw(ud as *const SessionQueue) });
    }
}

// ---------- 入站蹦床（ud = ClipState 静态指针，converter 永驻进程） ----------

unsafe extern "C" fn clip_in_open(ud: *mut c_void, session: u64, ctx_json: *const c_char) {
    let state = unsafe { &*(ud as *const ClipState) };
    let Ok(ctx) = (unsafe { std::ffi::CStr::from_ptr(ctx_json) })
        .to_str()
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
        // 捕获 &'static ClipState 引用（裸指针作 upvar 恒存活跨 await，非 Send）
        pump_loop(&peer, &q, true).await;
        state.sessions.lock().unwrap().remove(&peer);
    });
}

unsafe extern "C" fn clip_in_data(
    ud: *mut c_void, session: u64, kind: u8, flags: u8, data: *const u8, len: u32,
) {
    let state = unsafe { &*(ud as *const ClipState) };
    let payload = if data.is_null() || len == 0 {
        &[][..]
    } else {
        unsafe { std::slice::from_raw_parts(data, len as usize) }
    };
    if let Some(q) = state.queue_of_session(session) {
        q.push(kind, flags, payload);
    }
}

unsafe extern "C" fn clip_in_close(ud: *mut c_void, session: u64, _err: *const c_char) {
    let state = unsafe { &*(ud as *const ClipState) };
    if let Some(q) = state.queue_of_session(session) {
        q.mark_closed();
    }
}

/// 读循环：DATA→信封→剪贴板总线；CLOSE/EOM/EOF 结束会话；非法信封违规计数
/// （累计 3 次断连 FR-SESS-04，CLIP-001）。governance=false（拨号方向，无治理面）
/// 解析失败直接结束会话；true（拨入方向）超限经 report_violation 断连。
async fn pump_loop(peer: &str, q: &SessionQueue, governance: bool) {
    loop {
        let Some((kind, flags, payload)) = q.pop().await else {
            return; // EOF（close_fn 已触发）= 会话结束
        };
        match kind {
            KIND_DATA => {
                match parse_clip(&payload) {
                    Ok((text, ts)) => {
                        clip_bus().publish(ClipMsgEvent { from: peer.to_string(), text, ts });
                    }
                    Err(()) => {
                        if governance {
                            let reason = cstr("clip 信封非法（CLIP-001）").expect("固定文案无 NUL");
                            if unsafe {
                                ffi::ffi_session_report_violation(q.session_raw(), reason.as_ptr())
                            } == 1 {
                                // 违规累计 3 次：必须再 session_close（FABRIC_H 口径）
                                q.shutdown("clip 违规累计 3 次断连（FR-SESS-04，CLIP-001）").await;
                                return;
                            }
                        } else {
                            return; // 拨号方向（无 ctx）：解码失败直接结束
                        }
                    }
                }
                if flags & FLAG_EOM != 0 {
                    return; // EOM = 会话结束
                }
            }
            KIND_CLOSE => return, // 对端 CLOSE = 会话结束
            _ => {}               // Ack/Ping/Meta clip v1 不处理，忽略
        }
    }
}

/// 进程级剪贴板总线句柄（pub(crate)：api.rs subscribe 转发与本模块共用）
pub(crate) fn clip_bus() -> &'static Bus<ClipMsgEvent> {
    CLIP_BUS.get_or_init(|| Bus::new(256))
}

/// init 注册入口（api.rs init_with_ports 装配时调用）：应用转换器注册进
/// 非内建注册表（ud = ClipState 泄漏指针，converter 进程级永驻无需回收）
pub(crate) fn init_state(registry: u64) -> anyhow::Result<()> {
    let state = Arc::new(ClipState {
        sessions: Mutex::new(HashMap::new()),
        dial_guard: tokio::sync::Mutex::new(()),
    });
    let ud = Arc::into_raw(state.clone()) as *mut ClipState as *mut c_void;
    let cbs = ConverterCbs {
        open_fn: Some(clip_in_open),
        data_fn: Some(clip_in_data),
        close_fn: Some(clip_in_close),
    };
    ffi::check(
        unsafe {
            ffi::ffi_registry_register_converter(registry, cstr(CLIP_PROTO)?.as_ptr(), cbs, ud)
        },
        "clip 转换器注册",
    )?;
    let _ = CLIP_STATE.set(state);
    Ok(())
}

/// 测试与 Rust 侧消费钩子（Dart 走 subscribe_clip_events 流）
#[flutter_rust_bridge::frb(ignore)]
pub fn subscribe_clip_bus() -> anyhow::Result<tokio::sync::broadcast::Receiver<ClipMsgEvent>> {
    Ok(clip_bus().subscribe())
}

/// Dart 侧剪贴板事件流（OS 线程阻塞转发，api.rs subscribe_events 同款模式）
pub fn subscribe_clip_events(sink: StreamSink<ClipMsgEvent>) -> anyhow::Result<()> {
    let mut rx = subscribe_clip_bus()?;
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

/// 发送一条剪贴板文本（复用既有会话，含对端拨入的；否则反查地址拨号建会话）
pub async fn clip_send(short_id: String, text: String) -> anyhow::Result<()> {
    let state = clip_state()?;
    // 快路径：会话已在（对端拨入或此前拨出的）；guard 先释放（跨 await 非 Send）
    let existing = state.sessions.lock().unwrap().get(&short_id).cloned();
    if let Some(q) = existing {
        return send_via(&q, &text).await;
    }
    // 拨号路径（串行化防并发双拨产生双会话）；双检防等待期间另一请求已建会话
    let _guard = state.dial_guard.lock().await;
    let existing = state.sessions.lock().unwrap().get(&short_id).cloned();
    if let Some(q) = existing {
        return send_via(&q, &text).await;
    }
    let node = node()?;
    let addr = peer_addr_of(node, &short_id, DIAL_TIMEOUT).await?;
    let q = Arc::new(SessionQueue::new());
    // Pumped：帧可在 open_tunnel 返回前到达 → 回调 ud 先行装配
    // （ud = Arc 托管引用 +1，close_fn 首次触发时释放；进程级兜底不注销）
    let ud = Arc::into_raw(q.clone()) as *mut SessionQueue as *mut c_void as usize;
    let cbs = SessionDataCbs { data_fn: Some(clip_out_data), close_fn: Some(clip_out_close) };
    let (a, p, t) = (cstr(&addr)?, cstr(CLIP_PROTO)?, cstr("*")?);
    // last_error 是线程局部：须在产生 rc 的同线程取回（spawn_blocking 跨线程读恒为空）；
    // 句柄在闭包内声明并返回带出（u64 是 Copy，外层变量经 move 捕获的是副本，写不回去）
    let (rc, last, sess) = tokio::task::spawn_blocking(move || unsafe {
        let mut sess = 0u64;
        let rc = ffi::ffi_open_tunnel(
            node, a.as_ptr(), p.as_ptr(), t.as_ptr(),
            DIAL_TIMEOUT.as_millis() as u64, cbs, ud as *mut c_void, &mut sess,
        );
        (rc, ffi::last_error(), sess)
    })
    .await
    .map_err(|e| anyhow::anyhow!("clip 拨号任务失败: {e}"))?;
    anyhow::ensure!(rc == 0, "clip 拨号失败（CLIP-002）: rc={rc}（{last}）");
    q.session.store(sess, Ordering::SeqCst);
    state.sessions.lock().unwrap().insert(short_id.clone(), q.clone());
    // 出站读循环：退出（CLOSE/EOM/EOF）清会话表；无治理面
    let st = state.clone();
    let peer = short_id.clone();
    let pump_q = q.clone();
    crate::api::spawn_task(async move {
        pump_loop(&peer, &pump_q, false).await;
        st.sessions.lock().unwrap().remove(&peer);
    });
    send_via(&q, &text).await
}

/// 经既有会话发一条剪贴板文本（每条独立 DATA 帧不带 EOM，长会话语义）
async fn send_via(q: &SessionQueue, text: &str) -> anyhow::Result<()> {
    let payload = encode_clip(now_millis(), text);
    q.write(KIND_DATA, 0, &payload).await
}

// ---------- 信封工具（PF v2.0 §8.7.6，两字段无 msgId） ----------

/// 当前 Unix 毫秒（信封 ts 字段）
fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

/// 编码 clip 信封 payload：`[len u32 LE][JSON {"ts","text"}]`（测试构造信封复用）
pub fn encode_clip(ts: i64, text: &str) -> Vec<u8> {
    let body = serde_json::json!({"ts": ts, "text": text}).to_string();
    let mut payload = Vec::with_capacity(4 + body.len());
    payload.extend_from_slice(&(body.len() as u32).to_le_bytes());
    payload.extend_from_slice(body.as_bytes());
    payload
}

/// 解码 clip 信封；len 严格匹配（信封自校验），失败由调用方按违规处理
pub(crate) fn parse_clip(payload: &[u8]) -> Result<(String, i64), ()> {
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
    Ok((text, ts))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 构造完整信封 `[len u32 LE][body]`（parse_clip 输入口径）
    fn env(body: &[u8]) -> Vec<u8> {
        let mut p = (body.len() as u32).to_le_bytes().to_vec();
        p.extend_from_slice(body);
        p
    }

    #[test]
    fn clip_envelope_roundtrip() {
        let payload = encode_clip(1234567890, "hello 剪贴板 文本");
        let (text, ts) = parse_clip(&payload).unwrap();
        assert_eq!(text, "hello 剪贴板 文本");
        assert_eq!(ts, 1234567890);
    }

    #[test]
    fn clip_envelope_two_fields_no_msgid() {
        // 信封仅 {"ts","text"} 两字段（PF v2.0 §8.7.6，与 chat 三字段不同）
        let payload = encode_clip(1, "x");
        let v: serde_json::Value = serde_json::from_slice(&payload[4..]).unwrap();
        assert!(v.get("ts").is_some());
        assert!(v.get("text").is_some());
        assert!(v.get("msgId").is_none());
    }

    #[test]
    fn clip_parse_rejects_bad_envelopes() {
        // 短于 4B 头
        assert!(parse_clip(&[0u8; 3]).is_err());
        // len 头与实际不符
        let mut bad = 5u32.to_le_bytes().to_vec();
        bad.extend_from_slice(b"x");
        assert!(parse_clip(&bad).is_err());
        // 非法 JSON
        assert!(parse_clip(&env(b"not json")).is_err());
        // 缺 text / 缺 ts / ts 非 i64
        assert!(parse_clip(&env(br#"{"ts":1}"#)).is_err());
        assert!(parse_clip(&env(br#"{"text":"x"}"#)).is_err());
        assert!(parse_clip(&env(br#"{"ts":"1","text":"x"}"#)).is_err());
    }
}
