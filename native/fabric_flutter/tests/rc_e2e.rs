//! 批次② rc 绑定包 e2e 测试（FFI 承载；批次③收尾从 FRB 真节点适配）。
//!
//! 拓扑：A = api::init_with_ports 全局节点（rc_control/rc_send_event/rc_disconnect
//! 完整路径；A 注入器为真实 enigo/Fail 降级——全部 body 不向 A 注入事件，无 TCC
//! 辅助功能权限依赖）；B = FFI 直建外部节点（registry builtin=0 + 测试自注册
//! rc 转换器，ud = 'static 观测态泄漏指针）。
//!
//! 断言语义与旧 FRB 版本对齐，适配差异（报告口径）：
//! - MockInjector 动作断言降级为 JSON 序列断言（测试 converter 不注入，记帧）；
//! - ①「控制方已结束控制」文案断言降级为 CLOSE 帧抵达 + closes 非空；
//! - ① B 侧 ControlledStart/Stop 断言迁移 B 观测态（opens/controlled_count），
//!   ② A 侧 ControlledStart/Stop（真绑定 RC_BUS 事件）保留；
//! - ② B 侧 FrameKind::Close 断言改为出站子流观测 CLOSE 帧（kind=0x02）。
//!
//! NODE 单例 runtime 约束：单 #[tokio::test] 顺序执行全部 body，禁止并发测试。

use std::ffi::{c_char, c_void, CString};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU16, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use fabric_flutter::{api, ffi, rc};

const KIND_DATA: u8 = 0x01; // rc v1 事件帧 kind
const KIND_CLOSE: u8 = 0x02; // rc v1 关闭帧 kind（KIND_CLOSE）
const DIAL_MS: u64 = 15_000; // 拨号超时（rc_control 同值）

/// 端口分配：48000 起，按 pid 分段 + 顺序递增（各 body 间隔 24 避残留）
static PORT_SEQ: AtomicU16 = AtomicU16::new(0);
fn next_port() -> u16 {
    let seq = PORT_SEQ.fetch_add(1, Ordering::Relaxed) as u32;
    (48000 + (std::process::id() % 300) * 24 + seq) as u16
}

/// A 实例 quic 端口（suite init 后登记；a_addr 构造用）
static A_PORT: OnceLock<u16> = OnceLock::new();

fn temp_dir(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("ff-rce2e-{}-{tag}", std::process::id()));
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

/// 两段式 JSON 查询（先探容量再取全文；返回去尾 NUL 的 Value）
/// 两段式 JSON 查询（先探容量再取全文；返回去尾 NUL 的 Value）。
/// -3 重试：查询 payload 可能在两次调用间增长（如启动期 listen_addrs 落位），
/// 按新 need 重探再取；本 helper 亦被动作型调用复用，重试仅发生在 -3 罕见路径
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

/// 轮询 B 监听就绪（ac4 wait_listen 口径）→ 返回含 peer_id 的 status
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

/// rc 转换器观测：被控登记/帧流水/关闭/被控会话号（controlled_count = opens - closes）
struct RcObs {
    opens: Mutex<Vec<String>>,
    frames: Mutex<Vec<(u8, Vec<u8>)>>,
    closes: Mutex<Vec<String>>,
    /// 被控会话号（body⑤ 主动发 CLOSE 帧用；open_fn 回调记录）
    sids: Mutex<Vec<u64>>,
}

impl RcObs {
    fn new() -> Self {
        Self {
            opens: Mutex::new(Vec::new()),
            frames: Mutex::new(Vec::new()),
            closes: Mutex::new(Vec::new()),
            sids: Mutex::new(Vec::new()),
        }
    }
    /// 在控会话数（rc_state.controlled_count 同口径）
    fn controlled_count(&self) -> usize {
        self.opens.lock().unwrap().len() - self.closes.lock().unwrap().len()
    }
}

/// B 出站观看子流观测（body②）：A 回帧 kind / 关闭记录
struct WatchObs {
    kinds: Mutex<Vec<u8>>,
    closes: Mutex<Vec<String>>,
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

unsafe extern "C" fn b_rc_open(ud: *mut c_void, session: u64, ctx_json: *const c_char) {
    let obs = unsafe { &*(ud as *const RcObs) };
    let peer = unsafe { ctx_field(ctx_json, "peer") };
    if peer.is_empty() {
        return;
    }
    let short = api::short_id_of(&peer).unwrap_or(peer.clone());
    obs.opens.lock().unwrap().push(short);
    obs.sids.lock().unwrap().push(session);
}

unsafe extern "C" fn b_rc_data(ud: *mut c_void, _session: u64, kind: u8, _flags: u8, data: *const u8, len: u32) {
    let obs = unsafe { &*(ud as *const RcObs) };
    let payload = if data.is_null() {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(data, len as usize) }.to_vec()
    };
    obs.frames.lock().unwrap().push((kind, payload));
}

unsafe extern "C" fn b_rc_close(ud: *mut c_void, _session: u64, err: *const c_char) {
    let obs = unsafe { &*(ud as *const RcObs) };
    let msg = if err.is_null() {
        String::new()
    } else {
        unsafe { std::ffi::CStr::from_ptr(err) }.to_string_lossy().into_owned()
    };
    obs.closes.lock().unwrap().push(msg);
}

unsafe extern "C" fn watch_data(ud: *mut c_void, _session: u64, kind: u8, _flags: u8, _data: *const u8, _len: u32) {
    let obs = unsafe { &*(ud as *const WatchObs) };
    obs.kinds.lock().unwrap().push(kind);
}

unsafe extern "C" fn watch_close(ud: *mut c_void, _session: u64, err: *const c_char) {
    let obs = unsafe { &*(ud as *const WatchObs) };
    let msg = if err.is_null() {
        String::new()
    } else {
        unsafe { std::ffi::CStr::from_ptr(err) }.to_string_lossy().into_owned()
    };
    obs.closes.lock().unwrap().push(msg);
}

/// body④ 专属蹦床：出站会话帧全量记录（kind + payload，CLOSE 帧文案断言用）
struct B4Obs {
    frames: Mutex<Vec<(u8, Vec<u8>)>>,
}

unsafe extern "C" fn b4_data(ud: *mut c_void, _session: u64, kind: u8, _flags: u8, data: *const u8, len: u32) {
    let obs = unsafe { &*(ud as *const B4Obs) };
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
    rc_obs: &'static RcObs,
    _node: ffi::handle::NodeHandle,
}

/// 外部 B 实例：测试 rc 转换器注册 + 可选预置 allow.toml（deny 用例只放行指定
/// 协议）+ cfg peers 预置 A 出站凭据 + 自签口令 + 监听就绪（chat_fs.rs 装配口径）
fn spawn_b(
    tag: &str,
    allow_proto: Option<&str>,
    a_token: &str,
    rc_obs: &'static RcObs,
) -> PeerB {
    let dir = temp_dir(tag);
    let port = next_port();
    // deny 用例才预置 allow.toml（激活文件模式 Gate）；正常用例缺省 AuthAllowGate
    let allow_file = allow_proto.map(|proto| {
        let path = dir.join("allow.toml");
        std::fs::write(
            &path,
            format!("[[allow]]\npeer = \"{}\"\nproto = \"{proto}\"\ntarget = \"*\"\n", api::peer_id()),
        )
        .unwrap();
        path
    });

    // 测试 rc 转换器（builtin=0 注册表；泵模式三回调）
    let mut reg = 0u64;
    ffi::check(unsafe { ffi::ffi_registry_new(0, &mut reg) }, "ffi_registry_new").unwrap();
    let cbs = ffi::ConverterCbs {
        open_fn: Some(b_rc_open),
        data_fn: Some(b_rc_data),
        close_fn: Some(b_rc_close),
    };
    ffi::check(
        unsafe {
            ffi::ffi_registry_register_converter(
                reg,
                cstr(rc::RC_PROTO).as_ptr(),
                cbs,
                rc_obs as *const RcObs as *mut c_void,
            )
        },
        "rc 转换器注册",
    )
    .unwrap();

    let mut cfg = serde_json::json!({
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
    });
    // allow.toml 无条件收口 B 临时目录（None = 写空文件）：缺省落 ~/.fabric
    // （沙箱不可写）→ 自动登记落盘失败，运行态重读以文件覆盖内存视图 → deny flaky；
    // AUTH 自动登记对本目录落盘成功，Gate 语义不变
    let allow_path = match allow_file {
        Some(p) => p,
        None => {
            let p = dir.join("allow.toml");
            std::fs::write(&p, "").unwrap();
            p
        }
    };
    cfg["allow_file"] = serde_json::json!(allow_path.display().to_string());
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
    PeerB { short, token, node, rc_obs, _node: node_h }
}

/// 打通 A↔B（双向 AUTH；chat_fs.rs link_ab 同款）：
/// ① A rotate 签发临时口令 → B 装配（cfg peers 预置 A 凭据）→ B dial A 发起 AUTH
/// → api::connect 收口 → 轮询 A 侧 grants 登记 B 即放行就绪。deny 用例：B 预置
/// allow.toml 已有 A 条目 → register_allow「已有条目不重复登记」保持窄授权。
async fn link_ab(tag: &str, allow_proto: Option<&str>, rc_obs: &'static RcObs) -> PeerB {
    let issued = api::temp_token_rotate(format!("b-{tag}"), 600).unwrap();
    let b = spawn_b(tag, allow_proto, &issued.plaintext, rc_obs);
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
    // 等 B 端 allow 登记 A（connect 收口语义不含反向 AUTH 竞态：A 为 Listener
    // 侧时 A→B 方向 AUTH 由基座 add_credential 补发（异步），B 端 register_allow(A)
    // 落地前其 Gate 空视图会拒 A 发起的业务子流；B 临时目录可写 → 落盘成功即
    // 补发完成的可靠信号）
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

/// 按时间窗收集事件（broadcast 无历史；Lagged 跳过错失消息）
async fn recv_some<T: Clone>(
    rx: &mut tokio::sync::broadcast::Receiver<T>,
    want: usize,
    timeout: Duration,
) -> Vec<T> {
    let mut got = Vec::new();
    let deadline = tokio::time::Instant::now() + timeout;
    while got.len() < want {
        let t = deadline.saturating_duration_since(tokio::time::Instant::now());
        if t.is_zero() {
            break;
        }
        match tokio::time::timeout(t, rx.recv()).await {
            Ok(Ok(ev)) => got.push(ev),
            Ok(Err(tokio::sync::broadcast::error::RecvError::Lagged(_))) => continue,
            _ => break,
        }
    }
    got
}

/// 收集 n 个指定对端的事件（RC_BUS 进程级共享：A/B 同进程，按 peer 过滤隔离噪声）
async fn recv_peer(
    rx: &mut tokio::sync::broadcast::Receiver<rc::RcEventDto>,
    peer_tag: &str,
    want: usize,
    dur: Duration,
) -> Vec<rc::RcEventDto> {
    let deadline = tokio::time::Instant::now() + dur;
    let mut evs = Vec::new();
    while evs.len() < want {
        match rx.try_recv() {
            Ok(ev) => {
                if matches!(&ev,
                    rc::RcEventDto::ControlledStart { peer } | rc::RcEventDto::ControlledStop { peer, .. }
                    if peer == peer_tag)
                {
                    evs.push(ev);
                }
            }
            Err(tokio::sync::broadcast::error::TryRecvError::Empty) => {
                assert!(
                    tokio::time::Instant::now() < deadline,
                    "事件不足（要 {want}，得 {}）",
                    evs.len()
                );
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
            Err(e) => panic!("事件接收失败: {e}"),
        }
    }
    evs
}

/// 收集指定对端的 ControlledLost 事件（ticket 02 断连感知专用过滤；
/// 窗口时长即"1 秒内收口"验收口径的计时体现）
async fn recv_lost(
    rx: &mut tokio::sync::broadcast::Receiver<rc::RcEventDto>,
    peer_tag: &str,
    dur: Duration,
) -> rc::RcEventDto {
    let deadline = tokio::time::Instant::now() + dur;
    loop {
        match rx.try_recv() {
            Ok(ref ev @ rc::RcEventDto::ControlledLost { ref peer }) if peer == peer_tag => {
                return ev.clone()
            }
            Ok(_) => continue,
            Err(tokio::sync::broadcast::error::TryRecvError::Empty) => {
                assert!(tokio::time::Instant::now() < deadline, "未在窗口内收 ControlledLost");
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
            Err(e) => panic!("事件接收失败: {e}"),
        }
    }
}

/// 轮询等待观测态出现指定 kind 帧（回调线程异步落）
async fn wait_kind(obs: &WatchObs, kind: u8, dur: Duration) {
    let deadline = tokio::time::Instant::now() + dur;
    loop {
        if obs.kinds.lock().unwrap().contains(&kind) {
            return;
        }
        assert!(tokio::time::Instant::now() < deadline, "等待 kind={kind} 帧超时");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

/// B 出站拨 A 的 rc 子流（控制方向反转用；ud = 'static 泄漏指针经 usize 跨线程）
async fn b_control_a(b: &PeerB, watch_obs: &'static WatchObs) -> u64 {
    let node = b.node;
    let addr = cstr(&a_addr());
    let proto = cstr(rc::RC_PROTO);
    let target = cstr("*");
    let cbs = ffi::SessionDataCbs { data_fn: Some(watch_data), close_fn: Some(watch_close) };
    let ud_addr = watch_obs as *const WatchObs as usize;
    tokio::task::spawn_blocking(move || {
        let mut s = 0u64;
        ffi::check(
            unsafe { ffi::ffi_open_tunnel(node, addr.as_ptr(), proto.as_ptr(), target.as_ptr(), DIAL_MS, cbs, ud_addr as *mut c_void, &mut s) },
            "ffi_open_tunnel",
        )
        .unwrap();
        s
    })
    .await
    .unwrap()
}

// ---------- suite 与 body ----------

#[tokio::test(flavor = "multi_thread")]
async fn rc_e2e_suite() {
    // A = api 全局单节点（测试进程内 init 一次）
    let a_dir = temp_dir("a");
    let pa = next_port();
    let info = api::init_with_ports(Some(a_dir.display().to_string()), pa, pa, None, true)
        .await
        .unwrap();
    let _ = A_PORT.set(info.quic_port);

    body_full_control_round().await;
    body_reverse_disconnect().await;
    body_gate_deny().await;
    body_v2_invalid_envelopes().await;
    body_controlled_lost().await;
}

/// ① 全链路：A rc_control(B)（×2 幂等）→ 14 类事件发送 → B 收 14 帧 JSON 逐条
/// 比对 → B opens 含 A 短码（ControlledStart 迁移观测态）→ rc_stop_control →
/// B 收 CLOSE 帧 + controlled_count 归零
async fn body_full_control_round() {
    let rc_obs: &'static RcObs = Box::leak(Box::new(RcObs::new()));
    let b = link_ab("rc-ok", None, rc_obs).await;
    let a_short = api::short_id();

    rc::rc_control(b.short.clone()).await.unwrap();
    // 幂等复用：已有会话时二次拨号直通
    rc::rc_control(b.short.clone()).await.unwrap();

    // 14 类事件（既有 8 类 + PF v2.0 §8.7.5 新五类：触摸三件套/捏合/媒体键；
    // A 为控制端仅打包信封发送，注入映射在绑定包 rc 单测覆盖）
    let seq = [
        r#"{"t":"mm","x":0.5,"y":0.25}"#,
        r#"{"t":"md","x":0.5,"y":0.25,"b":0}"#,
        r#"{"t":"kd","ch":"x"}"#,
        r#"{"t":"kd","hid":225}"#, // 0xE1 Shift
        r#"{"t":"ku","hid":225}"#,
        r#"{"t":"mw","dy":3}"#,
        r#"{"t":"ku","ch":"x"}"#,
        r#"{"t":"mu","x":0.5,"y":0.25,"b":0}"#,
        r#"{"t":"td","x":0.2,"y":0.3}"#,
        r#"{"t":"tm","x":0.4,"y":0.6}"#,
        r#"{"t":"tu","x":0.4,"y":0.6}"#,
        r#"{"t":"pz","s":2.0}"#,
        r#"{"t":"pz","s":0.5}"#,
        r#"{"t":"mk","code":4}"#,
    ];
    for json in seq {
        rc::rc_send_event(b.short.clone(), json.to_string()).await.unwrap();
    }

    // B 收 8 个 DATA 帧：[len u32 LE][json] 逐条比对（旧 MockInjector 动作断言
    // 降级为 JSON 序列断言：注入解析在绑定包单测覆盖）
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    let frames = loop {
        let f: Vec<(u8, Vec<u8>)> = b.rc_obs.frames.lock().unwrap().clone();
        if f.iter().filter(|(k, _)| *k == KIND_DATA).count() >= seq.len()
            || tokio::time::Instant::now() >= deadline
        {
            break f;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    let payloads: Vec<String> = frames
        .iter()
        .filter(|(k, _)| *k == KIND_DATA)
        .map(|(_, p)| {
            assert!(p.len() >= 4, "信封应含 4B len 头: {p:?}");
            let l = u32::from_le_bytes([p[0], p[1], p[2], p[3]]) as usize;
            assert_eq!(l, p.len() - 4, "信封长度自洽: {p:?}");
            String::from_utf8(p[4..].to_vec()).unwrap()
        })
        .collect();
    assert_eq!(payloads.len(), seq.len(), "应收 {seq_len} 帧，实际 {payloads:?}", seq_len = seq.len());
    for (i, want) in seq.iter().enumerate() {
        assert_eq!(payloads[i], *want, "第 {i} 帧不匹配");
    }

    // B 被控登记：opens 含 A 设备代码（ControlledStart 断言迁移 B 观测态）
    assert!(
        b.rc_obs.opens.lock().unwrap().iter().any(|p| p == &a_short),
        "实际 {:?}",
        b.rc_obs.opens.lock().unwrap()
    );

    // 控制端停止 → CLOSE → B 收 CLOSE 帧 + 关闭登记 + 在控归零
    rc::rc_stop_control(b.short.clone()).await.unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    loop {
        let has_close = b.rc_obs.frames.lock().unwrap().iter().any(|(k, _)| *k == KIND_CLOSE);
        if has_close || tokio::time::Instant::now() >= deadline {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(
        b.rc_obs.frames.lock().unwrap().iter().any(|(k, _)| *k == KIND_CLOSE),
        "停止后 B 应收 CLOSE 帧（旧「控制方已结束控制」文案降级为帧抵达）"
    );
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while b.rc_obs.closes.lock().unwrap().is_empty() {
        assert!(tokio::time::Instant::now() < deadline, "CLOSE 后 close_fn 未触达");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert_eq!(b.rc_obs.controlled_count(), 0, "被控会话应双清");
}

/// ② 拓扑反转（B 控 A）：B 直拨 A 的 rc 子流 → A 被控登记（ControlledStart{peer=B}
/// 真绑定 RC_BUS 事件保留）→ rc_disconnect 一键断开 → B 收 CLOSE 帧 +
/// A ControlledStop{reason=一键断开} → 二次 disconnect 报 RC-002。
/// 不发事件：A 注入器为真实 enigo，避免 TCC 依赖。
async fn body_reverse_disconnect() {
    let rc_obs: &'static RcObs = Box::leak(Box::new(RcObs::new()));
    let b = link_ab("rc-rev", None, rc_obs).await;
    let mut rx = rc::subscribe_rc_bus().unwrap();
    let watch_obs: &'static WatchObs =
        Box::leak(Box::new(WatchObs { kinds: Mutex::new(Vec::new()), closes: Mutex::new(Vec::new()) }));

    let _sess = b_control_a(&b, watch_obs).await;

    // A 侧被控登记事件（peer = B 设备代码）
    let evs = recv_peer(&mut rx, &b.short, 1, Duration::from_secs(5)).await;
    assert!(matches!(&evs[0], rc::RcEventDto::ControlledStart { peer } if peer == &b.short));

    // 一键断开 → A ControlledStop{reason=一键断开}（真绑定事件保留）
    rc::rc_disconnect().await.unwrap();
    let evs = recv_peer(&mut rx, &b.short, 1, Duration::from_secs(5)).await;
    let rc::RcEventDto::ControlledStop { peer, reason } = &evs[0] else {
        panic!("应收到 ControlledStop: {evs:?}");
    };
    assert_eq!(peer, &b.short);
    assert_eq!(reason, "一键断开");

    // B 收 CLOSE 帧（等价旧 FrameKind::Close 断言）
    wait_kind(watch_obs, KIND_CLOSE, Duration::from_secs(5)).await;

    // 二次断开：无被控会话 → RC-002
    let err = rc::rc_disconnect().await.unwrap_err();
    assert!(err.to_string().contains("RC-002"), "实际 {err}");
}

/// ③ Gate deny：B 预置仅放行 tcp → rc 拨号被 B Gate 拒（RC-001，无会话登记）→
/// 无会话发事件报 RC-002（AC-3）
async fn body_gate_deny() {
    let rc_obs: &'static RcObs = Box::leak(Box::new(RcObs::new()));
    let b = link_ab("rc-deny", Some("/peercap/tcp/1.0.0"), rc_obs).await;
    let mut rx = rc::subscribe_rc_bus().unwrap();

    let err = rc::rc_control(b.short.clone()).await.unwrap_err();
    assert!(err.to_string().contains("RC-001"), "应报拨号失败: {err}");
    assert!(b.rc_obs.opens.lock().unwrap().is_empty(), "deny 不应有会话登记");
    assert_eq!(b.rc_obs.controlled_count(), 0);

    let err = rc::rc_send_event(b.short.clone(), r#"{"t":"mm","x":0.5,"y":0.25}"#.to_string())
        .await
        .unwrap_err();
    assert!(err.to_string().contains("RC-002"), "无会话应报 RC-002: {err}");
    let got = recv_some(&mut rx, 1, Duration::from_secs(2)).await;
    assert!(got.is_empty(), "deny 不应产生事件: {got:?}");
}

/// 出站会话写一帧（FFI 同步调用独立线程，chat_fs 同款口径）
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

/// ④ v2.0 非法信封（PF v2.0 §8.7.5 新类型校验口径）：B 控 A 后连发 3 条非法事件
/// （pz s≤0 / mk code 越界 / 坐标越界）→ A parse 失败违规计数（FFI 治理面）累计
/// 3 次主动拆除 → B 收 CLOSE 帧（err 含 RC-005）+ A ControlledStop{reason 含 RC-005}。
/// 非法信封在 parse 阶段即拒，不触碰注入层（无 TCC 依赖）。
async fn body_v2_invalid_envelopes() {
    let rc_obs: &'static RcObs = Box::leak(Box::new(RcObs::new()));
    let b = link_ab("rc-bad", None, rc_obs).await;
    let mut rx = rc::subscribe_rc_bus().unwrap();
    // 专属蹦床：对端 CLOSE 帧走 data 回调（kind=CLOSE，payload=reason 文案），
    // 会话级 close_fn 只在本地拆除/EOF 触发——B 侧文案断言须读帧 payload（body② 同口径）
    let b4: &'static B4Obs = Box::leak(Box::new(B4Obs { frames: Mutex::new(Vec::new()) }));

    // B 出站拨 A 的 rc 子流（B4Obs 蹦床直拨）
    let sess = {
        let node = b.node;
        let addr = cstr(&a_addr());
        let proto = cstr(rc::RC_PROTO);
        let target = cstr("*");
        let cbs = ffi::SessionDataCbs { data_fn: Some(b4_data), close_fn: None };
        let ud_addr = b4 as *const B4Obs as usize;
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
    };

    // A 侧被控登记就绪
    let evs = recv_peer(&mut rx, &b.short, 1, Duration::from_secs(5)).await;
    assert!(matches!(&evs[0], rc::RcEventDto::ControlledStart { peer } if peer == &b.short));

    // B 连发 3 条非法信封（[len u32 LE][json]；三类新事件校验各一条）
    let bad = [
        r#"{"t":"pz","s":0}"#,           // 捏合系数 s ≤ 0
        r#"{"t":"mk","code":9}"#,        // 媒体键 code 出白名单 1-8
        r#"{"t":"tm","x":1.5,"y":0.5}"#, // 触摸坐标越界
    ];
    for json in bad {
        let mut p = (json.len() as u32).to_le_bytes().to_vec();
        p.extend_from_slice(json.as_bytes());
        session_write(sess, KIND_DATA, 0, p).await;
    }

    // B 收 CLOSE 帧（kind=CLOSE，payload = 拆除文案）含 RC-005
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    let close_payload = loop {
        let hit = b4
            .frames
            .lock()
            .unwrap()
            .iter()
            .find(|(k, _)| *k == KIND_CLOSE)
            .map(|(_, p)| p.clone());
        if let Some(p) = hit {
            break p;
        }
        assert!(tokio::time::Instant::now() < deadline, "B 应收 CLOSE 帧");
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    let close_reason = String::from_utf8_lossy(&close_payload).into_owned();
    assert!(
        close_reason.contains("RC-005"),
        "CLOSE 文案应含 RC-005，实际 {close_reason}"
    );

    // A 侧 ControlledStop{reason 含 RC-005}
    let evs = recv_peer(&mut rx, &b.short, 1, Duration::from_secs(5)).await;
    let rc::RcEventDto::ControlledStop { peer, reason } = &evs[0] else {
        panic!("应收到 ControlledStop: {evs:?}");
    };
    assert_eq!(peer, &b.short);
    assert!(reason.contains("RC-005"), "实际 {reason}");
}

/// ⑤ 断连感知（ticket 02）：控制端 drain 感知会话结束上抛 ControlledLost{peer}。
/// B（被控端）本地拆除被控会话（ffi_session_close：发 CLOSE 帧 + 关流，对齐
/// rc_disconnect/q.shutdown 口径）→ A 收 CLOSE 帧立即 break 收口（不等 close_fn，
/// 基座异步处理实测可晚于 1s）→ 1s 窗口收 ControlledLost。收口验证：会话表已清，
/// rc_send_event 报 RC-002（观看窗后续输入静默停发）。EOF/mark_closed 路径与本地
/// stop 防误报路径由 rc.rs 单测覆盖（e2e 无法模拟进程死的 OS 级断 fd：node_shutdown
/// 后 swarm 停 poll、连接悬空等 idle timeout，窗口内无 EOF 传播）。
async fn body_controlled_lost() {
    let rc_obs: &'static RcObs = Box::leak(Box::new(RcObs::new()));
    let b = link_ab("rc-lost", None, rc_obs).await;
    let mut rx = rc::subscribe_rc_bus().unwrap();

    rc::rc_control(b.short.clone()).await.unwrap();

    // B 侧被控会话本地拆除（被控端"点断开"通知路径）
    let sid = {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        loop {
            if let Some(s) = rc_obs.sids.lock().unwrap().first().copied() {
                break s;
            }
            assert!(tokio::time::Instant::now() < deadline, "B 被控会话未登记");
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    };
    tokio::task::spawn_blocking(move || {
        let reason = std::ffi::CString::new("一键断开").unwrap();
        ffi::check(unsafe { ffi::ffi_session_close(sid, reason.as_ptr()) }, "ffi_session_close")
            .unwrap();
    })
    .await
    .unwrap();

    // 1s 窗口收 ControlledLost{peer=B}（验收口径）
    let lost = recv_lost(&mut rx, &b.short, Duration::from_secs(1)).await;
    assert!(matches!(&lost, rc::RcEventDto::ControlledLost { peer } if peer == &b.short));

    // 收口验证：会话表已清 → 后续发事件 RC-002
    let err = rc::rc_send_event(b.short.clone(), r#"{"t":"mm","x":0.5,"y":0.25}"#.to_string())
        .await
        .unwrap_err();
    assert!(err.to_string().contains("RC-002"), "实际 {err}");
}
