//! 批次④ clip 绑定包 e2e 测试（FFI 承载；拓扑对齐 rc_e2e.rs）。
//!
//! A = api::init_with_ports 全局节点（clip.rs 真转换器经 init_state 注册 + CLIP_BUS
//! 事件流）；B = FFI 直建外部节点（registry builtin=0 + 测试自注册 clip 转换器，
//! ud = 'static 观测态泄漏指针）。
//! body①：A clip_send → B 测试转换器收 DATA 帧（两字段信封无 msgId 断言）；
//! body②：B 直拨 clip 子流写帧 → A 真转换器收 → subscribe_clip_bus 事件（from/text/ts）；
//! body③：非法信封×3 → 入站违规计数累计 3 次断连（FR-SESS-04）→ B 出站会话收
//! CLOSE 帧（CLIP-001 文案；对端 CLOSE 走 data 回调口径）。
//!
//! NODE 单例 runtime 约束：单 #[tokio::test] 顺序执行全部 body，禁止并发测试。

use std::ffi::{c_char, c_void, CString};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU16, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use fabric_flutter::{api, clip, ffi};

const KIND_DATA: u8 = 0x01; // clip v1 数据帧 kind
const KIND_CLOSE: u8 = 0x02; // clip v1 关闭帧 kind
const DIAL_MS: u64 = 15_000; // 拨号超时（clip_send 同值）

/// 端口分配：48000 起，按 pid 分段 + 顺序递增（各 body 间隔 24 避残留）
static PORT_SEQ: AtomicU16 = AtomicU16::new(0);
fn next_port() -> u16 {
    let seq = PORT_SEQ.fetch_add(1, Ordering::Relaxed) as u32;
    (48000 + (std::process::id() % 300) * 24 + seq) as u16
}

/// A 实例 quic 端口（suite init 后登记；a_addr 构造用）
static A_PORT: OnceLock<u16> = OnceLock::new();

fn temp_dir(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("ff-clipe2e-{}-{tag}", std::process::id()));
    let _ = std::fs::create_dir_all(&d);
    d
}

/// A 的直拨地址（B cfg peers / B 出站拨号用）
fn a_addr() -> String {
    format!(
        "/ip4/127.0.0.1/udp/{}/quic-v1/p2p/{}",
        A_PORT.get().unwrap(),
        api::peer_id()
    )
}

fn cstr(s: &str) -> CString {
    CString::new(s).expect("测试字符串无 NUL")
}

// ---------- B 节点 JSON 查询 helper（api::json_call 同口径） ----------

/// 两段式 JSON 查询（先探容量再取全文；返回去尾 NUL 的 Value）。
/// -3 重试：查询 payload 可能在两次调用间增长（如启动期 listen_addrs 落位），
/// 按新 need 重探再取；动作型调用复用同款，重试仅发生在 -3 罕见路径
fn b_json(what: &str, f: impl Fn(*mut c_char, usize) -> i32) -> serde_json::Value {
    let mut need = f(std::ptr::null_mut(), 0);
    for _ in 0..3 {
        assert!(need > 0, "{what} 缓冲协商失败: rc={need}");
        let mut buf = vec![0u8; need as usize];
        let rc = f(buf.as_mut_ptr().cast(), buf.len());
        if rc == ffi::FFI_ERR_BUF_TOO_SMALL {
            need = f(std::ptr::null_mut(), 0);
            continue;
        }
        ffi::check(rc, what).unwrap();
        buf.truncate(buf.len() - 1); // 去 NUL
        return serde_json::from_slice(&buf).unwrap_or_else(|e| panic!("{what} JSON 解析失败: {e}"));
    }
    panic!("{what} 缓冲协商连续 3 次超限（payload 持续增长）");
}

/// B 自签临时口令（A→B 出站 AUTH 凭据，api::connect 用）
fn b_token_create(node: u64) -> String {
    let args = cstr(r#"{"name":"test","ttl_secs":600}"#);
    let created = b_json("ffi_token_create", |o, c| unsafe {
        ffi::ffi_token_create(node, args.as_ptr(), o, c)
    });
    created["plaintext"].as_str().expect("token plaintext").to_string()
}

/// 轮询 B 监听就绪（rc_e2e 口径）→ 返回含 peer_id 的 status
fn poll_listen_ready(node: u64) -> serde_json::Value {
    for _ in 0..150 {
        let st = b_json("ffi_status", |o, c| unsafe { ffi::ffi_status(node, o, c) });
        let ready = st["listen_addrs"].as_array().is_some_and(|a| {
            a.iter().any(|x| x.as_str().is_some_and(|s| s.contains("/quic-v1")))
        });
        if ready {
            return st;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    panic!("B 节点监听未就绪（3s 超时）");
}

// ---------- B 端测试转换器观测态（'static 泄漏指针） ----------

/// clip 转换器观测：拨入登记 / 帧流水 / 关闭
struct ClipObs {
    opens: Mutex<Vec<String>>,
    frames: Mutex<Vec<(u8, Vec<u8>)>>,
    closes: Mutex<Vec<String>>,
}

impl ClipObs {
    fn new() -> Self {
        Self { opens: Mutex::new(Vec::new()), frames: Mutex::new(Vec::new()), closes: Mutex::new(Vec::new()) }
    }
}

/// B 出站子流观测（body②③）：A 回帧 kind / 关闭记录
struct ClipOutObs {
    frames: Mutex<Vec<(u8, Vec<u8>)>>,
}

impl ClipOutObs {
    fn new() -> Self {
        Self { frames: Mutex::new(Vec::new()) }
    }
}

/// ctx_json 字段提取（open_fn 回调期内指针有效，立即拷贝）
unsafe fn ctx_field(ctx_json: *const c_char, key: &str) -> String {
    if ctx_json.is_null() {
        return String::new();
    }
    let Ok(s) = unsafe { std::ffi::CStr::from_ptr(ctx_json) }.to_str() else { return String::new() };
    serde_json::from_str::<serde_json::Value>(s)
        .ok()
        .and_then(|v| v.get(key).and_then(|x| x.as_str()).map(str::to_string))
        .unwrap_or_default()
}

unsafe extern "C" fn b_clip_open(ud: *mut c_void, _session: u64, ctx_json: *const c_char) {
    let obs = unsafe { &*(ud as *const ClipObs) };
    let peer = unsafe { ctx_field(ctx_json, "peer") };
    if peer.is_empty() {
        return;
    }
    let short = api::short_id_of(&peer).unwrap_or(peer.clone());
    obs.opens.lock().unwrap().push(short);
}

unsafe extern "C" fn b_clip_data(ud: *mut c_void, _session: u64, kind: u8, _flags: u8, data: *const u8, len: u32) {
    let obs = unsafe { &*(ud as *const ClipObs) };
    let payload = if data.is_null() {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(data, len as usize) }.to_vec()
    };
    obs.frames.lock().unwrap().push((kind, payload));
}

unsafe extern "C" fn b_clip_close(ud: *mut c_void, _session: u64, err: *const c_char) {
    let obs = unsafe { &*(ud as *const ClipObs) };
    let msg = if err.is_null() {
        String::new()
    } else {
        unsafe { std::ffi::CStr::from_ptr(err) }.to_string_lossy().into_owned()
    };
    obs.closes.lock().unwrap().push(msg);
}

unsafe extern "C" fn out_data(ud: *mut c_void, _session: u64, kind: u8, _flags: u8, data: *const u8, len: u32) {
    let obs = unsafe { &*(ud as *const ClipOutObs) };
    let payload = if data.is_null() {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(data, len as usize) }.to_vec()
    };
    obs.frames.lock().unwrap().push((kind, payload));
}

// ---------- B 实例装配与链路打通 ----------

struct PeerB {
    short: String,
    token: String,
    node: u64,
    _node: ffi::handle::NodeHandle,
}

/// 外部 B 实例：测试 clip 转换器注册 + cfg peers 预置 A 出站凭据 + 自签口令 + 监听就绪
fn spawn_b(tag: &str, a_token: &str, clip_obs: &'static ClipObs) -> PeerB {
    let dir = temp_dir(tag);
    let port = next_port();
    // allow.toml 无条件收口 B 临时目录（缺省落 ~/.fabric，沙箱不可写）
    // → 自动登记落盘失败，运行态重读以文件覆盖内存视图 → deny flaky
    let allow_path = dir.join("allow.toml");
    std::fs::write(&allow_path, "").unwrap();

    // 测试 clip 转换器（builtin=0 注册表；泵模式三回调）
    let mut reg = 0u64;
    ffi::check(unsafe { ffi::ffi_registry_new(0, &mut reg) }, "ffi_registry_new").unwrap();
    let cbs = ffi::ConverterCbs {
        open_fn: Some(b_clip_open),
        data_fn: Some(b_clip_data),
        close_fn: Some(b_clip_close),
    };
    ffi::check(
        unsafe {
            ffi::ffi_registry_register_converter(
                reg,
                cstr(clip::CLIP_PROTO).as_ptr(),
                cbs,
                clip_obs as *const ClipObs as *mut c_void,
            )
        },
        "clip 转换器注册",
    )
    .unwrap();

    let cfg = serde_json::json!({
        "quic_port": port,
        "tcp_port": port,
        "mdns": false,
        "dht": false,
        "key_file": dir.join("ed25519.key").display().to_string(),
        "ipc_sock": dir.join("ipc.sock").display().to_string(),
        "auth": { "tokens_file": dir.join("tokens.toml").display().to_string() },
        // 显式收口 B 临时目录（缺省落 ~/.fabric，沙箱不可写）
        "group": { "enabled": true, "pool_file": dir.join("group_pool.toml").display().to_string() },
        "peers": [ { "id": api::short_id(), "addr": a_addr(), "token": a_token, "name": format!("app-{tag}") } ],
        "allow_file": allow_path.display().to_string(),
    });
    let cfg_c = cstr(&cfg.to_string());
    let mut node = 0u64;
    ffi::check(
        unsafe {
            ffi::ffi_node_new(
                cfg_c.as_ptr(),
                reg,
                ffi::NodeCbs { event_fn: None },
                std::ptr::null_mut(),
                &mut node,
            )
        },
        "ffi_node_new",
    )
    .unwrap();
    let reg_h = ffi::handle::RegistryHandle::wrap(reg);
    let node_h = ffi::handle::NodeHandle::wrap(node);
    drop(reg_h); // 成功 = 注册表已被基座消费（Drop 兜底 BAD_HANDLE 静默）

    let token = b_token_create(node);
    let st = poll_listen_ready(node);
    let peer_id = st["peer_id"].as_str().expect("peer_id").to_string();
    let short = api::short_id_of(&peer_id).unwrap_or_else(|| panic!("B 短码解析失败: {peer_id}"));
    PeerB { short, token, node, _node: node_h }
}

/// 打通 A↔B（双向 AUTH；rc_e2e link_ab 同款）：
/// ① A rotate 签发临时口令 → B 装配（cfg peers 预置 A 凭据）→ B dial A 发起 AUTH
/// → api::connect 收口 → 轮询 A 侧 grants 登记 B 即放行就绪；再等 B 端 allow
/// 登记 A（AUTH 反向补发落盘完成信号）。
async fn link_ab(tag: &str, clip_obs: &'static ClipObs) -> PeerB {
    let issued = api::temp_token_rotate(format!("b-{tag}"), 600).unwrap();
    let b = spawn_b(tag, &issued.plaintext, clip_obs);
    let addr = a_addr();
    let node = b.node;
    tokio::task::spawn_blocking(move || {
        let a = CString::new(addr).unwrap();
        ffi::check(unsafe { ffi::ffi_dial(node, a.as_ptr(), DIAL_MS) }, "ffi_dial").unwrap();
    })
    .await
    .unwrap();
    api::connect(b.short.clone(), b.token.clone(), 15).await.unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
    loop {
        let ready = api::peers()
            .unwrap()
            .iter()
            .any(|p| p.short_id == b.short && p.grant.is_some());
        if ready || tokio::time::Instant::now() >= deadline {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    let me = api::peer_id();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    loop {
        let ents = b_json("ffi_allow_entries", |o, c| unsafe {
            ffi::ffi_allow_entries(b.node, o, c)
        });
        let ready = ents.as_array().is_some_and(|a| {
            a.iter().any(|e| e.get("peer").and_then(|p| p.as_str()) == Some(me.as_str()))
        });
        if ready || tokio::time::Instant::now() >= deadline {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    b
}

// ---------- 通用 helper ----------

/// B 出站拨 A 的 clip 子流（ud = 'static 泄漏指针经 usize 跨线程）
async fn b_dial_clip(b: &PeerB, out_obs: &'static ClipOutObs) -> u64 {
    let node = b.node;
    let addr = cstr(&a_addr());
    let proto = cstr(clip::CLIP_PROTO);
    let target = cstr("*");
    let cbs = ffi::SessionDataCbs { data_fn: Some(out_data), close_fn: None };
    let ud_addr = out_obs as *const ClipOutObs as usize;
    tokio::task::spawn_blocking(move || {
        let mut s = 0u64;
        ffi::check(
            unsafe {
                ffi::ffi_open_tunnel(node, addr.as_ptr(), proto.as_ptr(), target.as_ptr(), DIAL_MS, cbs, ud_addr as *mut c_void, &mut s)
            },
            "ffi_open_tunnel",
        )
        .unwrap();
        s
    })
    .await
    .unwrap()
}

/// 出站会话写一帧（ffi_session_write spawn_blocking；rc_e2e session_write 同款）
async fn session_write(sess: u64, kind: u8, flags: u8, payload: Vec<u8>) {
    tokio::task::spawn_blocking(move || {
        ffi::check(
            unsafe { ffi::ffi_session_write(sess, kind, flags, payload.as_ptr(), payload.len() as u32) },
            "ffi_session_write",
        )
        .unwrap();
    })
    .await
    .unwrap();
}

/// 轮询出站观测态出现指定 kind 帧（回调线程异步落）
async fn wait_out_kind(obs: &ClipOutObs, kind: u8, dur: Duration) -> (u8, Vec<u8>) {
    let deadline = tokio::time::Instant::now() + dur;
    loop {
        if let Some(f) = obs.frames.lock().unwrap().iter().find(|(k, _)| *k == kind) {
            return (f.0, f.1.clone());
        }
        assert!(tokio::time::Instant::now() < deadline, "等待 kind={kind} 帧超时");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

// ---------- suite 与 body ----------

#[tokio::test(flavor = "multi_thread")]
async fn clip_e2e_suite() {
    // A = api 全局单节点（测试进程内 init 一次；clip 真转换器随 init 装配）
    let a_dir = temp_dir("a");
    let pa = next_port();
    let info = api::init_with_ports(Some(a_dir.display().to_string()), pa, pa, None, true)
        .await
        .unwrap();
    let _ = A_PORT.set(info.quic_port);

    body_a_push_b_recv().await;
    body_b_push_a_recv().await;
    body_violation_disconnect().await;
}

/// ① A push → B 收：clip_send（首条走拨号建会话）→ B 测试转换器收 DATA 帧两字段
/// 信封（ts/text 无 msgId）+ opens 含 A 短码
async fn body_a_push_b_recv() {
    let clip_obs: &'static ClipObs = Box::leak(Box::new(ClipObs::new()));
    let b = link_ab("clip-a2b", clip_obs).await;
    let a_short = api::short_id();

    clip::clip_send(b.short.clone(), "hello-from-a 剪贴板".to_string())
        .await
        .unwrap();

    // B 收 1 个 DATA 帧：[len u32 LE][json] 两字段信封
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    let frames = loop {
        let f = clip_obs.frames.lock().unwrap().clone();
        if f.iter().any(|(k, _)| *k == KIND_DATA) || tokio::time::Instant::now() >= deadline {
            break f;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    let data: Vec<&Vec<u8>> = frames
        .iter()
        .filter(|(k, _)| *k == KIND_DATA)
        .map(|(_, p)| p)
        .collect();
    assert_eq!(data.len(), 1, "应收 1 帧 DATA，实际 {}", data.len());
    let p = data[0];
    assert!(p.len() >= 4, "信封应含 4B len 头: {p:?}");
    let l = u32::from_le_bytes([p[0], p[1], p[2], p[3]]) as usize;
    assert_eq!(l, p.len() - 4, "信封长度自洽: {p:?}");
    let v: serde_json::Value = serde_json::from_slice(&p[4..]).unwrap();
    assert_eq!(v["text"], "hello-from-a 剪贴板");
    assert!(v.get("ts").is_some(), "信封应含 ts");
    assert!(v.get("msgId").is_none(), "clip 信封无 msgId 字段（与 chat 三字段不同）");
    // 拨入登记（opens 含 A 短码）
    assert!(
        clip_obs.opens.lock().unwrap().iter().any(|s| s == &a_short),
        "B opens 应含 A 短码"
    );
}

/// ② B push → A 收：B 直拨 clip 子流写帧 → A 真转换器 pump（governance 拨入方向）
/// → CLIP_BUS 事件 from/text/ts 全对
async fn body_b_push_a_recv() {
    let clip_obs: &'static ClipObs = Box::leak(Box::new(ClipObs::new()));
    let b = link_ab("clip-b2a", clip_obs).await;

    // 订阅先行（broadcast 无历史）
    let mut rx = clip::subscribe_clip_bus().unwrap();
    let out_obs: &'static ClipOutObs = Box::leak(Box::new(ClipOutObs::new()));
    let sess = b_dial_clip(&b, out_obs).await;
    session_write(sess, KIND_DATA, 0, clip::encode_clip(777, "clipboard-from-b")).await;

    // A 侧事件：from = B 短码，text/ts 透传
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    let ev = loop {
        match rx.try_recv() {
            Ok(ev) => break ev,
            Err(tokio::sync::broadcast::error::TryRecvError::Empty) => {
                assert!(tokio::time::Instant::now() < deadline, "A 侧未收到剪贴板事件");
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
            Err(e) => panic!("事件接收失败: {e}"),
        }
    };
    assert_eq!(ev.from, b.short, "事件 from 应为 B 短码");
    assert_eq!(ev.text, "clipboard-from-b");
    assert_eq!(ev.ts, 777, "ts 应原样透传");
}

/// ③ 非法信封×3 → 入站违规计数累计 3 次断连（FR-SESS-04）→ B 出站会话收
/// CLOSE 帧（对端 CLOSE 走 data 回调口径，payload 含 CLIP-001）
async fn body_violation_disconnect() {
    let clip_obs: &'static ClipObs = Box::leak(Box::new(ClipObs::new()));
    let b = link_ab("clip-viol", clip_obs).await;

    let out_obs: &'static ClipOutObs = Box::leak(Box::new(ClipOutObs::new()));
    let sess = b_dial_clip(&b, out_obs).await;
    // 3 条非法信封（非 JSON 正文）
    for _ in 0..3 {
        session_write(sess, KIND_DATA, 0, b"junk-payload".to_vec()).await;
    }
    // B 侧收 CLOSE 帧：payload = 断连文案（含 CLIP-001 段位）
    let (_, close_payload) = wait_out_kind(out_obs, KIND_CLOSE, Duration::from_secs(5)).await;
    let reason = String::from_utf8_lossy(&close_payload);
    assert!(reason.contains("CLIP-001"), "CLOSE 文案应含 CLIP-001: {reason}");
}
