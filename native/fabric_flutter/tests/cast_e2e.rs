//! 批次③ cast 绑定包 e2e 测试（FFI 承载；批次③收尾从 FRB 真节点适配）。
//!
//! 拓扑（api 单节点约束）：A = api::init_with_ports 全局节点（cast_provide_inner/
//! cast_watch/cast_stop/cast_stop_watch 完整路径）；B = FFI 直建外部节点（registry
//! builtin=0 + ffi_cast_hub_new/ffi_registry_register_cast 注册 cast hub）。
//!
//! 断言语义与旧 FRB 版本对齐，适配差异（报告口径）：
//! - B 端 provide 改 ffi_cast_provide 注册 channel（旧 B hub.provide），观众接入/
//!   离开断言经 viewer_fn 观测态承接（旧 ProviderEvent 流）；
//! - B 端观看改 ffi_open_tunnel + META 信封手写链路（旧 open_tunnel_stream），
//!   B 收帧断言经 ffi_cast_parse_header 剥 12B 头承接；
//! - t2 观众断开改 B 主动 ffi_session_close（旧写端 drop → EOF）；t4 会话结束
//!   信号改 close_fn 触达或 CLOSE 帧抵达（旧 reader.next() 收敛）等价迁移。
//!
//! NODE 单例 runtime 约束：单 #[tokio::test] 顺序执行全部 body，禁止并发测试。

use std::ffi::{c_char, c_void, CString};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU16, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use fabric_flutter::{api, cast, ffi};

const CAST_PROTO: &str = "/peercap/cast/1.0.0"; // 共享协议（cast::CAST_PROTO 同值）
const KIND_DATA: u8 = 0x01; // 视频帧 kind
const KIND_CLOSE: u8 = 0x02; // 会话关闭帧（SessionDataCbs data_fn 亦可能触达）
const KIND_META: u8 = 0x05; // 角色信封（cast::KIND_META 同值）
const CAST_HEADER_LEN: usize = 12; // 12B 帧头（stream+seq+ts u32 LE，基座口径）
const DIAL_MS: u64 = 15_000; // 拨号超时（cast::DIAL_TIMEOUT 同值）

/// 端口分配：48000 起，按 pid 分段 + 顺序递增（各 body 间隔 24 避残留）
static PORT_SEQ: AtomicU16 = AtomicU16::new(0);
fn next_port() -> u16 {
    let seq = PORT_SEQ.fetch_add(1, Ordering::Relaxed) as u32;
    (48000 + (std::process::id() % 300) * 24 + seq) as u16
}

/// A 实例 quic 端口（suite init 后登记；a_addr 构造用）
static A_PORT: OnceLock<u16> = OnceLock::new();

fn temp_dir(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("ff-cast-{}-{tag}", std::process::id()));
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

// ---------- B 节点 JSON 查询 helper（chat_fs 同口径） ----------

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

// ---------- B 端观测态与回调蹦床（'static 泄漏指针，进程级有效） ----------

/// 共享端观测：观众接入/离开流水（true = Joined / false = Left，等价旧 ProviderEvent）
struct BProvideObs {
    viewers: Mutex<Vec<bool>>,
}

impl BProvideObs {
    fn new() -> Self {
        Self { viewers: Mutex::new(Vec::new()) }
    }
}

/// 观看端观测：帧（kind, payload 回调期内拷贝）/ 关闭原因
struct WatchObs {
    frames: Mutex<Vec<(u8, Vec<u8>)>>,
    closes: Mutex<Vec<String>>,
}

impl WatchObs {
    fn new() -> Self {
        Self { frames: Mutex::new(Vec::new()), closes: Mutex::new(Vec::new()) }
    }
}

unsafe extern "C" fn b_provide_viewer(ud: *mut c_void, joined: i32, _peer: *const c_char) {
    let obs = unsafe { &*(ud as *const BProvideObs) };
    obs.viewers.lock().unwrap().push(joined != 0);
}

/// 反馈空实现（基座 fb 泵照常排空防缓冲积压，cast.rs provide_feedback 同口径）
unsafe extern "C" fn b_provide_feedback(
    _ud: *mut c_void,
    _rtt_ms: u32,
    _loss_ppm: u32,
    _jitter_ms: u32,
    _buf_ms: u32,
) {
}

unsafe extern "C" fn b_watch_data(
    ud: *mut c_void,
    _session: u64,
    kind: u8,
    _flags: u8,
    data: *const u8,
    len: u32,
) {
    let obs = unsafe { &*(ud as *const WatchObs) };
    let payload = if data.is_null() {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(data, len as usize) }.to_vec()
    };
    obs.frames.lock().unwrap().push((kind, payload));
}

unsafe extern "C" fn b_watch_close(ud: *mut c_void, _session: u64, err: *const c_char) {
    let obs = unsafe { &*(ud as *const WatchObs) };
    let msg = if err.is_null() {
        String::new()
    } else {
        unsafe { std::ffi::CStr::from_ptr(err) }.to_string_lossy().into_owned()
    };
    obs.closes.lock().unwrap().push(msg);
}

// ---------- B 实例装配与链路打通 ----------

struct PeerB {
    short: String,
    token: String,
    /// 节点 FFI 句柄（动作调用入参）
    node: u64,
    /// B 端 cast hub 句柄（b_provide 用；注册为基座 clone 非消费，RAII 随 PeerB 释放）
    hub: ffi::handle::LightHandle,
    _node: ffi::handle::NodeHandle,
}

/// 外部 B 实例：cast hub 注册 + 可选预置 allow.toml（deny 用例只放行指定协议）
/// + cfg peers 预置 A 出站凭据 + 自签口令 + 监听就绪（chat_fs 装配口径 + cast）
fn spawn_b(tag: &str, allow_proto: Option<&str>, a_token: &str) -> PeerB {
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

    // 测试注册表（builtin=0）：cast hub 注册（api 装配 cast::init_state 同口径）
    let mut reg = 0u64;
    ffi::check(unsafe { ffi::ffi_registry_new(0, &mut reg) }, "ffi_registry_new").unwrap();
    let mut hub = 0u64;
    ffi::check(unsafe { ffi::ffi_cast_hub_new(&mut hub) }, "ffi_cast_hub_new").unwrap();
    ffi::check(
        unsafe { ffi::ffi_registry_register_cast(reg, hub) },
        "ffi_registry_register_cast",
    )
    .unwrap();
    let hub = ffi::handle::LightHandle::wrap(hub);

    // cfg = 基座 NodeConfig serde；peers 预置 A 凭据（B dial A 即发起 AUTH）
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
    PeerB { short, token, node, hub, _node: node_h }
}

/// 打通 A↔B（双向 AUTH，chat_fs link_ab 同款，注释详见彼处）
async fn link_ab(tag: &str, allow_proto: Option<&str>) -> PeerB {
    let issued = api::temp_token_rotate(format!("b-{tag}"), 600).unwrap();
    let b = spawn_b(tag, allow_proto, &issued.plaintext);
    // B→A 直拨（FFI 同步调用独立线程）
    let addr = a_addr();
    let node = b.node;
    tokio::task::spawn_blocking(move || {
        let a = CString::new(addr).unwrap();
        ffi::check(unsafe { ffi::ffi_dial(node, a.as_ptr(), DIAL_MS) }, "ffi_dial").unwrap();
    })
    .await
    .unwrap();
    // A→B 连接收口（A 持 B 口令出站 AUTH）
    api::connect(b.short.clone(), b.token.clone(), 15).await.unwrap();
    // 等 A 侧 grants 登记 B（B→A AUTH 完成）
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

/// B provide 注册（基座泵经自身 runtime 投递，spawn_blocking 与生产路径同口径）；
/// 返回 FrameSink 句柄 guard（推帧用 raw()，Drop → ffi_handle_free）
async fn b_provide(b: &PeerB, obs: &'static BProvideObs) -> ffi::handle::LightHandle {
    let hub = b.hub.raw();
    let channel = cstr(&b.short); // channel = 本端 short_id（共享方口径）
    let cbs = ffi::CastProvideCbs {
        feedback_fn: Some(b_provide_feedback),
        viewer_fn: Some(b_provide_viewer),
    };
    tokio::task::spawn_blocking(move || {
        let mut sink = 0u64;
        ffi::check(
            unsafe {
                ffi::ffi_cast_provide(
                    hub,
                    channel.as_ptr(),
                    cbs,
                    obs as *const BProvideObs as *mut c_void,
                    &mut sink,
                )
            },
            "ffi_cast_provide",
        )
        .unwrap();
        ffi::handle::LightHandle::wrap(sink)
    })
    .await
    .unwrap()
}

/// FrameSink 推裸帧（12B 头由基座 FrameSink 填；FFI 同步调用独立线程）
async fn sink_push(sink: u64, data: &[u8]) {
    let data = data.to_vec();
    tokio::task::spawn_blocking(move || {
        ffi::check(
            unsafe { ffi::ffi_cast_sink_push(sink, data.as_ptr(), data.len() as u32) },
            "ffi_cast_sink_push",
        )
        .unwrap();
    })
    .await
    .unwrap();
}

/// B 手写观看（协议级模拟 cast_watch 核心链路）：ffi_open_tunnel 拨 A + META
/// op=provide 信封（cast::cast_watch write_meta 同口径）；返回会话句柄
/// （B 作为观众收 Data 帧 / 结束信号）
async fn b_watch_a(b: &PeerB, obs: &'static WatchObs, a_short: &str) -> u64 {
    let node = b.node;
    let addr = cstr(&a_addr());
    let proto = cstr(CAST_PROTO);
    let target = cstr(a_short);
    let cbs = ffi::SessionDataCbs { data_fn: Some(b_watch_data), close_fn: Some(b_watch_close) };
    // 裸指针不可跨线程：转 usize 传递，闭包内还原（'static 泄漏指针，进程级有效）
    let ud_addr = obs as *const WatchObs as usize;
    let sess = tokio::task::spawn_blocking(move || {
        let mut s = 0u64;
        ffi::check(
            unsafe {
                ffi::ffi_open_tunnel(
                    node,
                    addr.as_ptr(),
                    proto.as_ptr(),
                    target.as_ptr(),
                    DIAL_MS,
                    cbs,
                    ud_addr as *mut c_void,
                    &mut s,
                )
            },
            "ffi_open_tunnel",
        )
        .unwrap();
        s
    })
    .await
    .unwrap();
    session_write(sess, KIND_META, 0, br#"{"op":"provide"}"#.to_vec()).await;
    sess
}

/// 出站会话写一帧（FFI 同步调用独立线程）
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

/// 出站会话主动关闭（FFI 同步调用独立线程；String 参数跨 spawn_blocking）
async fn session_close(sess: u64, reason: String) {
    tokio::task::spawn_blocking(move || {
        let r = CString::new(reason).unwrap();
        ffi::check(unsafe { ffi::ffi_session_close(sess, r.as_ptr()) }, "ffi_session_close")
            .unwrap();
    })
    .await
    .unwrap();
}

/// 轮询观测态取首个 Data 帧（回调线程异步落）
async fn wait_frame(obs: &WatchObs, dur: Duration) -> (u8, Vec<u8>) {
    let deadline = tokio::time::Instant::now() + dur;
    loop {
        if let Some(f) = obs.frames.lock().unwrap().iter().find(|(k, _)| *k == KIND_DATA) {
            return f.clone();
        }
        assert!(tokio::time::Instant::now() < deadline, "等待 B 端帧超时");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

// ---------- suite 与 body ----------

#[tokio::test(flavor = "multi_thread")]
async fn cast_e2e_suite() {
    // A = api 全局单节点（测试进程内 init 一次）
    let a_dir = temp_dir("a");
    let pa = next_port();
    let info = api::init_with_ports(Some(a_dir.display().to_string()), pa, pa, None, true)
        .await
        .unwrap();
    let _ = A_PORT.set(info.quic_port);

    // cast_update 前置校验（PF v2.0 8.7.3）：未 provide 时报错（provide 表进程级，
    // 单线程顺序 body，此处为首次触达）
    let err = cast::cast_update(Some(1), None).unwrap_err();
    assert!(err.to_string().contains("未在屏幕共享中"), "{err}");

    body_frame_loopback().await;
    body_viewer_events().await;
    body_cast_watch_deny().await;
    body_stop_provider().await;
    body_stop_watch().await;
    body_runtime_update_and_stats().await;
}

/// t1 帧回环：B provide 注入假帧 → A cast_watch（绑定包读循环剥头）→ 帧流 seq 递增
async fn body_frame_loopback() {
    let b = link_ab("cast-ok", None).await;
    let prov_obs: &'static BProvideObs = Box::leak(Box::new(BProvideObs::new()));
    // B 注册 channel（=B short_id）：A 拨号 target=B short_id 命中
    let sink = b_provide(&b, prov_obs).await;
    let mut frames = cast::subscribe_frame_bus().unwrap();

    cast::cast_watch(b.short.clone()).await.unwrap();
    // 等 A 读循环 + B 端观众会话 subscribe 完成（broadcast 无历史，防丢首帧）
    tokio::time::sleep(Duration::from_millis(200)).await;
    sink_push(sink.raw(), b"frame-0").await;
    sink_push(sink.raw(), b"frame-1").await;
    sink_push(sink.raw(), b"frame-2").await;

    let got = recv_some(&mut frames, 3, Duration::from_secs(10)).await;
    assert_eq!(got.len(), 3, "应收到 3 帧，实际 {}", got.len());
    for (i, f) in got.iter().enumerate() {
        assert_eq!(f.from, b.short, "帧来源应为共享方 B 的设备代码");
        assert_eq!(f.seq, i as u32, "seq 应从 0 递增");
        assert_eq!(f.data, format!("frame-{i}").into_bytes(), "剥 12B 头后裸载荷应一致");
    }
}

/// t2 观众接入/断开事件（决议 4 弹窗数据源）：A provide → B 拨入观看 →
/// A 收 ViewerJoined{B} + B 收到帧 → B 主动断开 → A 收 ViewerLeft{B}
async fn body_viewer_events() {
    let b = link_ab("cast-ev", None).await;
    let watch_obs: &'static WatchObs = Box::leak(Box::new(WatchObs::new()));
    // 订阅先行（cast_provide_inner 内 ViewerJoined 由事件泵 publish，防丢）
    let mut events = cast::subscribe_cast_bus().unwrap();
    // A provide（tier=None 只注册不采集，测试注入假帧；sink 句柄保活至 body 尾）
    let sink =
        ffi::handle::LightHandle::wrap(cast::cast_provide_inner(None, None).await.unwrap().unwrap());
    let a_short = api::short_id();

    // B 手写观看 + 等观众会话就绪后注入一帧
    let sess = b_watch_a(&b, watch_obs, &a_short).await;
    tokio::time::sleep(Duration::from_millis(200)).await;
    sink_push(sink.raw(), b"ev-frame").await;
    // B 收帧：kind=Data + 12B 头（seq=0）+ 裸载荷
    let (kind, payload) = wait_frame(watch_obs, Duration::from_secs(5)).await;
    assert_eq!(kind, KIND_DATA, "B 观众应收 Data 帧");
    assert!(payload.len() > CAST_HEADER_LEN, "帧应含 12B 头: {} B", payload.len());
    let mut stream = 0u32;
    let mut seq = 0u32;
    let mut ts = 0u32;
    ffi::check(
        unsafe {
            ffi::ffi_cast_parse_header(
                payload.as_ptr(),
                payload.len() as u32,
                &mut stream,
                &mut seq,
                &mut ts,
            )
        },
        "ffi_cast_parse_header",
    )
    .unwrap();
    let _ = (stream, ts); // 本用例只断言 seq（头解析投影经绑定包帧流在 t1 覆盖）
    assert_eq!(seq, 0, "首帧 seq 应为 0");
    assert_eq!(&payload[CAST_HEADER_LEN..], b"ev-frame", "剥 12B 头后裸载荷应一致");

    // A 收 ViewerJoined（共享方弹窗提示）
    let got = recv_some(&mut events, 1, Duration::from_secs(5)).await;
    assert_eq!(got.len(), 1, "实际 {got:?}");
    assert!(
        matches!(&got[0], cast::CastEventDto::ViewerJoined { peer } if peer == &b.short),
        "实际 {:?}",
        got[0]
    );

    // B 主动断开（ffi_session_close → provider 会话退出；旧写端 drop EOF 等价迁移）
    // → A 收 ViewerLeft
    session_close(sess, "viewer done".to_string()).await;
    let got = recv_some(&mut events, 1, Duration::from_secs(5)).await;
    assert_eq!(got.len(), 1, "实际 {got:?}");
    assert!(
        matches!(&got[0], cast::CastEventDto::ViewerLeft { peer } if peer == &b.short),
        "实际 {:?}",
        got[0]
    );

    // 清理 A 侧共享状态（provide 表进程级，后续 body 需复位）
    cast::cast_stop().unwrap();
}

/// t3 Gate deny：B 预置仅放行 tcp → A cast_watch 出站拨号被 B Gate 拒（AC-6）
async fn body_cast_watch_deny() {
    let b = link_ab("cast-deny", Some("/peercap/tcp/1.0.0")).await;
    let mut frames = cast::subscribe_frame_bus().unwrap();

    let err = cast::cast_watch(b.short.clone()).await.unwrap_err();
    assert!(
        err.to_string().contains("拒绝") || err.to_string().contains("拨号"),
        "应被对端 Gate 拒绝: {err}"
    );
    let got = recv_some(&mut frames, 1, Duration::from_secs(2)).await;
    assert!(got.is_empty(), "deny 场景不应产生帧: {got:?}");
}

/// t4 cast_stop 双端停止（AC-4）：A provide → B 观看收帧 → A cast_stop（注销
/// channel → 观众会话广播 Closed）→ B 收结束信号 + A 收 ViewerLeft
async fn body_stop_provider() {
    let b = link_ab("cast-stop", None).await;
    let watch_obs: &'static WatchObs = Box::leak(Box::new(WatchObs::new()));
    // 订阅先行防丢 ViewerJoined
    let mut events = cast::subscribe_cast_bus().unwrap();
    let sink =
        ffi::handle::LightHandle::wrap(cast::cast_provide_inner(None, None).await.unwrap().unwrap());
    let a_short = api::short_id();

    let sess = b_watch_a(&b, watch_obs, &a_short).await;
    tokio::time::sleep(Duration::from_millis(200)).await;
    sink_push(sink.raw(), b"stop-frame").await;
    let (kind, _) = wait_frame(watch_obs, Duration::from_secs(5)).await;
    assert_eq!(kind, KIND_DATA, "B 观看就绪旁证");

    // A cast_stop：采集标志 + hub.take_provider → B 观众会话退出；
    // tier=None 注入的 sink 由测试释放——等价生产采集循环退出时的句柄释放
    // （cast_stop 后基座可能已清 sink 句柄，重释 BAD_HANDLE 静默安全）
    cast::cast_stop().unwrap();
    drop(sink);
    // B 收会话结束信号（CLOSE 帧抵达或 close_fn 触达；旧 reader.next() 收敛
    // EOF/CLOSE 的宽松口径等价迁移）
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    let ended = loop {
        let ok = !watch_obs.closes.lock().unwrap().is_empty()
            || watch_obs.frames.lock().unwrap().iter().any(|(k, _)| *k == KIND_CLOSE);
        if ok || tokio::time::Instant::now() >= deadline {
            break ok;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    assert!(ended, "B 应收会话结束信号（CLOSE 帧或 close_fn）");

    // A 收齐 Joined + Left（Left 为 cast_stop 双端停止的共享方侧事件）
    let got = recv_some(&mut events, 2, Duration::from_secs(5)).await;
    assert_eq!(got.len(), 2, "实际 {got:?}");
    assert!(matches!(&got[0], cast::CastEventDto::ViewerJoined { .. }));
    assert!(
        matches!(&got[1], cast::CastEventDto::ViewerLeft { peer } if peer == &b.short),
        "实际 {:?}",
        got[1]
    );
    let _ = sess; // 会话随 provider 注销塌陷（close_fn 已触达即观测）
}

/// t5 cast_stop_watch 主动停止（AC-4 对端路径）：B provide → A cast_watch 收帧 →
/// A cast_stop_watch（发 CLOSE）→ B（provider）收 ViewerLeft + A 不上抛 WatchEnded
async fn body_stop_watch() {
    let b = link_ab("cast-stopw", None).await;
    let prov_obs: &'static BProvideObs = Box::leak(Box::new(BProvideObs::new()));
    let sink = b_provide(&b, prov_obs).await;
    let mut frames = cast::subscribe_frame_bus().unwrap();
    let mut events = cast::subscribe_cast_bus().unwrap();

    cast::cast_watch(b.short.clone()).await.unwrap();
    tokio::time::sleep(Duration::from_millis(200)).await;
    sink_push(sink.raw(), b"sw-frame").await;
    let got = recv_some(&mut frames, 1, Duration::from_secs(5)).await;
    assert_eq!(got.len(), 1, "A 观看收帧旁证，实际 {got:?}");
    assert_eq!(got[0].data, b"sw-frame".to_vec());

    // A 主动停止观看 → 读循环发 CLOSE → B 会话退出 → viewer_fn 记离开
    cast::cast_stop_watch(b.short.clone()).await.unwrap();
    // B 侧先收接入事件（观看拨入时泵入队），再等停止后的离开
    // （旧 ProviderEvent::ViewerJoined 再 ViewerLeft 序列等价迁移）
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while prov_obs.viewers.lock().unwrap().len() < 2 {
        assert!(tokio::time::Instant::now() < deadline, "B 应收接入+离开两条观众事件");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    let viewers = prov_obs.viewers.lock().unwrap().clone();
    assert_eq!(viewers, vec![true, false], "应先 ViewerJoined 再 ViewerLeft，实际 {viewers:?}");
    // A 主动路径不应上抛 WatchEnded（cast.rs 收尾表条目先行移除防双事件口径）
    let got = recv_some(&mut events, 1, Duration::from_secs(2)).await;
    assert!(got.is_empty(), "主动停止不应产生 WatchEnded: {got:?}");
}

/// t6 运行时调节 + stats RTT（PF v2.0 8.7.3）：cast_update 无 provide 报错已在
/// suite 前置断言；本 body = 注入 provide → cast_update 写共享态断言 → 观看链路
/// stats 探测（绑定包周期发 stats → 对端基座回显 ack → StatsRtt 事件）。
/// 注入路径不采集（tier=None），档位调节落地为 params 状态断言（e2e 无真屏）
async fn body_runtime_update_and_stats() {
    let b = link_ab("cast-rt", None).await;
    let prov_obs: &'static BProvideObs = Box::leak(Box::new(BProvideObs::new()));
    let sink = b_provide(&b, prov_obs).await;
    let mut events = cast::subscribe_cast_bus().unwrap();

    // 注入路径 provide（tier=None 只注册不采集）→ cast_update 写共享态 → 状态断言
    let sink_a =
        ffi::handle::LightHandle::wrap(cast::cast_provide_inner(None, None).await.unwrap().unwrap());
    cast::cast_update(Some(2), Some(7)).unwrap();
    let (tier, screen) = cast::cast_debug_params().unwrap();
    assert_eq!(tier, 2, "cast_update tier 应写入共享态");
    assert_eq!(screen, Some(7), "cast_update screen_id 应写入共享态");

    // 观看链路 stats 探测：A cast_watch → 绑定包周期发 stats（2s 首个周期）→
    // B 基座 run_provider 回显 ack → A watch_in_data 解析 → StatsRtt 事件（RTT ≥ 0）
    cast::cast_watch(b.short.clone()).await.unwrap();
    let got = recv_some(&mut events, 1, Duration::from_secs(8)).await;
    assert!(
        matches!(&got[0], cast::CastEventDto::StatsRtt { ms } if *ms >= 0),
        "观看应收到 StatsRtt 事件: {got:?}"
    );

    // cast_stop 后 cast_update 恢复报错（provide 表已清；stop 双端停止口径）
    cast::cast_stop_watch(b.short.clone()).await.unwrap();
    cast::cast_stop().unwrap();
    drop(sink_a);
    drop(sink);
    let err = cast::cast_update(Some(1), None).unwrap_err();
    assert!(err.to_string().contains("未在屏幕共享中"), "{err}");
}
