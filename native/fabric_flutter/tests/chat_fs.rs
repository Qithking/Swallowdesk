//! 批次③ chat/fs 绑定包 e2e 测试（FFI 承载；批次③收尾从 FRB 真节点适配）。
//!
//! 拓扑（api 单节点约束）：A = api::init_with_ports 全局节点（chat_send/fs_send
//! 完整路径）；B = FFI 直建外部节点（registry builtin=0 + 测试自注册 chat/fs
//! 转换器，ud = 'static 观测态泄漏指针，进程级生命周期）。
//!
//! 断言语义与旧 FRB 版本对齐，适配差异（报告口径）：
//! - B 侧消息/落盘断言由观测态承接（旧 B 为真节点 ChatConverter/FsConverter）；
//! - ③ duplex 改 B→A 真子流：from 断言升级真短码；EOM 后 pump 仅清表不 close
//!   （chat.rs 口径），B close_fn 改由主动 session_close 触发；
//! - ⑥ 软限：BEGIN 虚标预拒改为 B 端迷你软限（1KiB）超限 abort（流模式 BEGIN
//!   传输中不可得）；Rejected 断言迁移 B 观测态（测试 B 为自写 converter）。
//!
//! NODE 单例 runtime 约束：单 #[tokio::test] 顺序执行全部 body，禁止并发测试。

use std::ffi::{c_char, c_void, CString};
use std::io::Write;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU16, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use fabric_flutter::{api, chat, ffi, files};

const KIND_DATA: u8 = 0x01; // chat v1 唯一业务 kind（KIND_CLOSE=0x02）
const FLAG_EOM: u8 = 0x01; // 帧 EOM 标志（PF v1.6 §8.7.1）
const DIAL_MS: u64 = 15_000; // 拨号/传输超时（chat/files SEND_TIMEOUT 同值）
const JOB_WAIT_SLICE_MS: u64 = 30_000; // job_wait 分片（files::wait_job 同值）
const FFI_ERR_TIMEOUT: i32 = -4; // 基座 TIMEOUT（任务仍在后台，可继续 wait/abort）

/// 端口分配：48000 起，按 pid 分段 + 顺序递增（各 body 间隔 24 避残留）
static PORT_SEQ: AtomicU16 = AtomicU16::new(0);
fn next_port() -> u16 {
    let seq = PORT_SEQ.fetch_add(1, Ordering::Relaxed) as u32;
    (48000 + (std::process::id() % 300) * 24 + seq) as u16
}

/// A 实例 quic 端口（suite init 后登记；a_addr 构造用）
static A_PORT: OnceLock<u16> = OnceLock::new();

fn temp_dir(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("ff-chatfs-{}-{tag}", std::process::id()));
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
fn b_json(what: &str, f: impl Fn(*mut c_char, usize) -> i32) -> serde_json::Value {
    let need = f(std::ptr::null_mut(), 0);
    assert!(need > 0, "{what} 缓冲协商失败: rc={need}");
    let mut buf = vec![0u8; need as usize];
    ffi::check(f(buf.as_mut_ptr().cast(), buf.len()), what).unwrap();
    buf.truncate(buf.len() - 1); // 去 NUL
    serde_json::from_slice(&buf).unwrap_or_else(|e| panic!("{what} JSON 解析失败: {e}"))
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

/// chat 转换器观测：对端接入（短码）/ 消息（text, ts）/ 关闭原因
struct ChatObs {
    peers: Mutex<Vec<String>>,
    msgs: Mutex<Vec<(String, i64)>>,
    closes: Mutex<Vec<String>>,
}

impl ChatObs {
    fn new() -> Self {
        Self { peers: Mutex::new(Vec::new()), msgs: Mutex::new(Vec::new()), closes: Mutex::new(Vec::new()) }
    }
}

/// fs 转换器观测：对端接入 / 落盘事件流水；soft_limit 注入（迷你软限等价覆盖
/// 基座 abort 路径——绑定包 512MiB 常量在测试中不可触发）
struct FsObs {
    dir: PathBuf,
    opens: Mutex<Vec<String>>,
    notes: Mutex<Vec<String>>,
    soft_limit: Mutex<Option<u64>>,
}

impl FsObs {
    fn new(dir: PathBuf) -> Self {
        Self { dir, opens: Mutex::new(Vec::new()), notes: Mutex::new(Vec::new()), soft_limit: Mutex::new(None) }
    }
    fn note(&self, s: String) {
        self.notes.lock().unwrap().push(s);
    }
    fn soft(&self) -> Option<u64> {
        *self.soft_limit.lock().unwrap()
    }
}

/// 出站子流观测（body③）：B→A 真子流的帧/关闭记录
struct SubObs {
    frames: Mutex<Vec<(u8, usize)>>,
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

unsafe extern "C" fn b_chat_open(ud: *mut c_void, _session: u64, ctx_json: *const c_char) {
    let obs = unsafe { &*(ud as *const ChatObs) };
    let peer = unsafe { ctx_field(ctx_json, "peer") };
    if peer.is_empty() {
        return;
    }
    let short = api::short_id_of(&peer).unwrap_or(peer.clone());
    obs.peers.lock().unwrap().push(short);
}

unsafe extern "C" fn b_chat_data(ud: *mut c_void, _session: u64, kind: u8, _flags: u8, data: *const u8, len: u32) {
    let obs = unsafe { &*(ud as *const ChatObs) };
    if kind != KIND_DATA || data.is_null() {
        return;
    }
    let payload = unsafe { std::slice::from_raw_parts(data, len as usize) };
    // 信封 = [len u32 LE][json{msgId,ts,text}]（chat::encode_payload 同形）
    if payload.len() < 4 {
        return;
    }
    let l = u32::from_le_bytes([payload[0], payload[1], payload[2], payload[3]]) as usize;
    if l != payload.len() - 4 {
        return;
    }
    let Ok(v) = serde_json::from_slice::<serde_json::Value>(&payload[4..]) else { return };
    if let (Some(text), Some(ts)) =
        (v.get("text").and_then(|t| t.as_str()), v.get("ts").and_then(|t| t.as_i64()))
    {
        obs.msgs.lock().unwrap().push((text.to_string(), ts));
    }
}

unsafe extern "C" fn b_chat_close(ud: *mut c_void, _session: u64, err: *const c_char) {
    let obs = unsafe { &*(ud as *const ChatObs) };
    let msg = if err.is_null() {
        String::new()
    } else {
        unsafe { std::ffi::CStr::from_ptr(err) }.to_string_lossy().into_owned()
    };
    obs.closes.lock().unwrap().push(msg);
}

unsafe extern "C" fn b_fs_open(ud: *mut c_void, session: u64, ctx_json: *const c_char) {
    let obs = unsafe { &*(ud as *const FsObs) };
    let peer = unsafe { ctx_field(ctx_json, "peer") };
    let params = unsafe { ctx_field(ctx_json, "params") };
    if peer.is_empty() || params.is_empty() {
        return;
    }
    let short = api::short_id_of(&peer).unwrap_or(peer.clone());
    obs.opens.lock().unwrap().push(short);
    // 文件名归一（basename 防路径穿越，files::fs_open 同口径）
    let Some(name) = std::path::Path::new(&params).file_name().map(|n| n.to_string_lossy().to_string()) else {
        return;
    };
    // 全同步 FFI 序列独立线程执行（FABRIC_H：回调线程禁阻塞）
    let ud_addr = ud as usize;
    std::thread::spawn(move || {
        let obs = unsafe { &*(ud_addr as *const FsObs) };
        fs_recv_thread(session, obs, name);
    });
}

/// B 端接收线程（files::run_recv 同形，事件改 obs 记录）：
/// recv_file 承接 → recv_read 弹块写盘（软限/进度）→ job_wait 收尾。
fn fs_recv_thread(session: u64, obs: &FsObs, name: String) {
    let mut store = 0u64;
    ffi::check(unsafe { ffi::ffi_resume_store_new(&mut store) }, "ffi_resume_store_new").unwrap();
    let store = ffi::handle::LightHandle::wrap(store);
    let mut job = 0u64;
    let rc = unsafe {
        ffi::ffi_blockstream_recv_file(session, store.raw(), None, std::ptr::null_mut(), &mut job)
    };
    if ffi::check(rc, "ffi_blockstream_recv_file").is_err() {
        obs.note(format!("recv-file-err:{name}"));
        return;
    }
    let job = ffi::handle::LightHandle::wrap(job);
    let dst = obs.dir.join(&name);
    let mut rejected = false;
    let mut written = 0u64;
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(&dst)
        .ok();
    if let Some(f) = file.as_mut() {
        let mut buf = vec![0u8; 256 * 1024];
        loop {
            let mut n = 0u32;
            let rc = unsafe {
                ffi::ffi_blockstream_recv_read(job.raw(), buf.as_mut_ptr(), buf.len() as u32, &mut n)
            };
            if rc != 0 || n == 0 {
                break; // EOF（0 长）或读半部耗尽
            }
            if rejected {
                continue; // 已拒收：排空管道防发送端卡死（abort 生效后 EOF 退出）
            }
            // 迷你软限（测试注入）：删半写文件 + abort → 发送端确定性失败
            if let Some(limit) = obs.soft() {
                if written + n as u64 > limit {
                    let _ = std::fs::remove_file(&dst);
                    rejected = true;
                    obs.note(format!("rejected:{name}"));
                    unsafe { ffi::ffi_blockstream_job_abort(job.raw()) };
                    continue;
                }
            }
            if f.write_all(&buf[..n as usize]).is_ok() {
                written += n as u64;
                obs.note(format!("progress:{written}"));
            }
        }
    }
    // 任务必须 join（abort 非即时）：TIMEOUT 分片轮询直至终态
    loop {
        let rc = unsafe { ffi::ffi_blockstream_job_wait(job.raw(), JOB_WAIT_SLICE_MS) };
        if rc == FFI_ERR_TIMEOUT {
            continue;
        }
        break;
    }
    if !rejected {
        obs.note(format!("done:{name}:{written}"));
    }
}

unsafe extern "C" fn sub_data(ud: *mut c_void, _session: u64, kind: u8, _flags: u8, data: *const u8, len: u32) {
    let obs = unsafe { &*(ud as *const SubObs) };
    let l = if data.is_null() { 0 } else { len as usize };
    obs.frames.lock().unwrap().push((kind, l));
}

unsafe extern "C" fn sub_close(ud: *mut c_void, _session: u64, err: *const c_char) {
    let obs = unsafe { &*(ud as *const SubObs) };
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
    /// 节点 FFI 句柄（RAII 收尾字段持有 NodeHandle）
    node: u64,
    chat_obs: &'static ChatObs,
    fs_obs: &'static FsObs,
    _node: ffi::handle::NodeHandle,
}

/// 外部 B 实例：测试 chat/fs 转换器注册 + 可选预置 allow.toml（deny 用例只放行
/// 指定协议）+ cfg peers 预置 A 出站凭据 + 自签口令 + 监听就绪（ac4 装配口径）
fn spawn_b(
    tag: &str,
    allow_proto: Option<&str>,
    a_token: &str,
    chat_obs: &'static ChatObs,
    fs_obs: &'static FsObs,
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

    // 测试转换器注册（builtin=0 注册表）：chat 泵模式三回调；fs 流模式仅 open_fn
    let mut reg = 0u64;
    ffi::check(unsafe { ffi::ffi_registry_new(0, &mut reg) }, "ffi_registry_new").unwrap();
    let chat_cbs = ffi::ConverterCbs {
        open_fn: Some(b_chat_open),
        data_fn: Some(b_chat_data),
        close_fn: Some(b_chat_close),
    };
    ffi::check(
        unsafe {
            ffi::ffi_registry_register_converter(
                reg,
                cstr(chat::CHAT_PROTO).as_ptr(),
                chat_cbs,
                chat_obs as *const ChatObs as *mut c_void,
            )
        },
        "chat 转换器注册",
    )
    .unwrap();
    let fs_cbs = ffi::ConverterCbs { open_fn: Some(b_fs_open), data_fn: None, close_fn: None };
    ffi::check(
        unsafe {
            ffi::ffi_registry_register_converter(
                reg,
                cstr(files::FS_PROTO).as_ptr(),
                fs_cbs,
                fs_obs as *const FsObs as *mut c_void,
            )
        },
        "fs 转换器注册",
    )
    .unwrap();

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
    PeerB { short, token, node, chat_obs, fs_obs, _node: node_h }
}

/// 打通 A↔B（双向 AUTH）：① A rotate 签发临时口令 → B 装配（cfg peers 持口令）→
/// ② B dial A（AUTH 发起，A 缺省 AuthAllowGate 登记 B）→ ③ api::connect 收口 →
/// ④ 轮询 A 侧 grants 登记 B ≈ 放行就绪。deny 用例：B 预置 allow.toml 已有 A 条目
/// → register_allow「已有条目不重复登记」保持窄授权（仅指定协议）。
async fn link_ab(
    tag: &str,
    allow_proto: Option<&str>,
    chat_obs: &'static ChatObs,
    fs_obs: &'static FsObs,
) -> PeerB {
    let issued = api::temp_token_rotate(format!("b-{tag}"), 600).unwrap();
    let b = spawn_b(tag, allow_proto, &issued.plaintext, chat_obs, fs_obs);
    // ② B→A 直拨（FFI 同步调用独立线程）
    let addr = a_addr();
    let node = b.node;
    tokio::task::spawn_blocking(move || {
        let a = CString::new(addr).unwrap();
        ffi::check(unsafe { ffi::ffi_dial(node, a.as_ptr(), DIAL_MS) }, "ffi_dial").unwrap();
    })
    .await
    .unwrap();
    // ③ A→B 连接收口（A 持 B 口令出站 AUTH）
    api::connect(b.short.clone(), b.token.clone(), 15).await.unwrap();
    // ④ 等 A 侧 grants 登记 B（B→A AUTH 完成）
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
    // ⑤ 等 B 端 allow 登记 A（connect 收口语义不含反向 AUTH 竞态：A 为 Listener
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

/// 轮询等待观测态出现指定前缀 note（回调线程异步落）
async fn wait_note(obs: &FsObs, prefix: &str, dur: Duration) -> String {
    let deadline = tokio::time::Instant::now() + dur;
    loop {
        if let Some(n) = obs.notes.lock().unwrap().iter().find(|n| n.starts_with(prefix)) {
            return n.clone();
        }
        assert!(tokio::time::Instant::now() < deadline, "等待 {prefix} 超时");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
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

/// 本地编码 chat 信封（chat::encode_payload 同形 [len u32 LE][json]，pub(crate) 不可用）
fn chat_envelope(text: &str) -> Vec<u8> {
    let ts = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64;
    let body = serde_json::json!({"msgId": format!("dup-{text}"), "ts": ts, "text": text}).to_string();
    let mut p = Vec::with_capacity(4 + body.len());
    p.extend_from_slice(&(body.len() as u32).to_le_bytes());
    p.extend_from_slice(body.as_bytes());
    p
}

// ---------- suite 与 body ----------

#[tokio::test(flavor = "multi_thread")]
async fn chat_fs_e2e_suite() {
    let a_dir = temp_dir("a");
    let pa = next_port();
    let info = api::init_with_ports(Some(a_dir.display().to_string()), pa, pa, None, true)
        .await
        .unwrap();
    let _ = A_PORT.set(info.quic_port);

    body_chat_round().await;
    body_chat_deny().await;
    body_envelope_substream().await;
    body_fs_round().await;
    body_fs_deny().await;
    body_fs_soft_limit().await;
    body_fs_progress().await;
}

/// ① chat 互发：A chat_send×2（首条拨号建会话 + 次条复用）→ B converter 收 2 条
async fn body_chat_round() {
    let chat_obs: &'static ChatObs = Box::leak(Box::new(ChatObs::new()));
    let fs_obs: &'static FsObs = Box::leak(Box::new(FsObs::new(temp_dir("chat-ok-recv"))));
    let b = link_ab("chat-ok", None, chat_obs, fs_obs).await;

    let id1 = chat::chat_send(b.short.clone(), "你好，世界".into()).await.unwrap();
    let id2 = chat::chat_send(b.short.clone(), "第二条消息".into()).await.unwrap();
    assert!(!id1.is_empty() && !id2.is_empty() && id1 != id2, "msgId 应非空且互异");

    // 等 B 端 converter 收齐（泵回调异步落）
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    let msgs = loop {
        let m = b.chat_obs.msgs.lock().unwrap().clone();
        if m.len() >= 2 || tokio::time::Instant::now() >= deadline {
            break m;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    };
    assert_eq!(msgs.len(), 2, "B 应收 2 条，实际 {msgs:?}");
    assert_eq!(msgs[0].0, "你好，世界");
    assert_eq!(msgs[1].0, "第二条消息");
    assert!(msgs[0].1 > 0 && msgs[1].1 > 0, "信封 ts 应为正");
    // B 端接入对端 = A 设备代码（converter ctx.peer 短码）
    assert_eq!(
        b.chat_obs.peers.lock().unwrap().last().map(String::as_str),
        Some(api::short_id().as_str())
    );
    // A 侧会话表持有 B
    assert!(chat::chat_has_session(b.short.clone()).unwrap());
    // 本地主动关闭（chat_close 治理面）：CLOSE + 停泵 + 清表；再关返回 false 静默
    assert!(chat::chat_close(b.short.clone()).await.unwrap());
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while chat::chat_has_session(b.short.clone()).unwrap() {
        assert!(tokio::time::Instant::now() < deadline, "chat_close 后会话表应清空");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(!chat::chat_close(b.short.clone()).await.unwrap(), "重复关闭应静默 false");
}

/// ② Gate deny：B 预置仅放行 tcp → chat 拨号被 B Gate 拒（错误含「拒绝」，
/// 无消息、无会话残留）
async fn body_chat_deny() {
    let chat_obs: &'static ChatObs = Box::leak(Box::new(ChatObs::new()));
    let fs_obs: &'static FsObs = Box::leak(Box::new(FsObs::new(temp_dir("chat-deny-recv"))));
    let b = link_ab("chat-deny", Some("/peercap/tcp/1.0.0"), chat_obs, fs_obs).await;
    let mut rx = chat::subscribe_chat_bus().unwrap();

    let err = chat::chat_send(b.short.clone(), "不应送达".into()).await.unwrap_err();
    assert!(err.to_string().contains("拒绝"), "应被对端 Gate 拒绝: {err}");
    assert!(!chat::chat_has_session(b.short.clone()).unwrap(), "deny 不应残留会话");
    assert!(b.chat_obs.msgs.lock().unwrap().is_empty(), "deny 不应产生消息");
    let got = recv_some(&mut rx, 1, Duration::from_secs(2)).await;
    assert!(got.is_empty(), "deny 不应产生事件: {got:?}");
}

/// ③ 信封 duplex（真子流）：B 出站拨 A 的 chat 协议 → 非法帧（违规 1 次不断连）
/// → m1 → m2+EOM 终止 → A 收 2 条（from=B 真短码）+ 会话表清 + B close_fn 触达
async fn body_envelope_substream() {
    let chat_obs: &'static ChatObs = Box::leak(Box::new(ChatObs::new()));
    let fs_obs: &'static FsObs = Box::leak(Box::new(FsObs::new(temp_dir("chat-dup-recv"))));
    let b = link_ab("chat-dup", None, chat_obs, fs_obs).await;
    let mut rx = chat::subscribe_chat_bus().unwrap();
    let sub_obs: &'static SubObs =
        Box::leak(Box::new(SubObs { frames: Mutex::new(Vec::new()), closes: Mutex::new(Vec::new()) }));

    // B→A 真子流（B 出站拨号；A 入站 chat converter = 绑定包装配）
    let node = b.node;
    let addr = cstr(&a_addr());
    let proto = cstr(chat::CHAT_PROTO);
    let target = cstr("*");
    let cbs = ffi::SessionDataCbs { data_fn: Some(sub_data), close_fn: Some(sub_close) };
    // 裸指针不可跨线程：转 usize 传递，闭包内还原（'static 泄漏指针，进程级有效）
    let ud_addr = sub_obs as *const SubObs as usize;
    let sess = tokio::task::spawn_blocking(move || {
        let mut s = 0u64;
        ffi::check(
            unsafe { ffi::ffi_open_tunnel(node, addr.as_ptr(), proto.as_ptr(), target.as_ptr(), DIAL_MS, cbs, ud_addr as *mut c_void, &mut s) },
            "ffi_open_tunnel",
        )
        .unwrap();
        s
    })
    .await
    .unwrap();

    // 非法帧先行（治理面：report_violation 计 1 次不断连，后续消息仍送达）
    session_write(sess, KIND_DATA, 0, b"garbage-not-envelope".to_vec()).await;
    session_write(sess, KIND_DATA, 0, chat_envelope("信封消息一")).await;
    session_write(sess, KIND_DATA, FLAG_EOM, chat_envelope("信封消息二")).await;

    // A 侧收 2 条（非法帧不产生消息；from = B 设备代码）
    let got = recv_some(&mut rx, 2, Duration::from_secs(5)).await;
    assert_eq!(got.len(), 2, "实际 {got:?}");
    assert_eq!(got[0].text, "信封消息一");
    assert_eq!(got[1].text, "信封消息二");
    assert!(got[0].ts > 0 && got[1].ts > 0, "信封 ts 应为正");
    assert_eq!(got[0].from, b.short, "from 应为 B 设备代码（真子流语义）");

    // EOM → A pump 清表（chat_has_session 翻 false）
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while chat::chat_has_session(b.short.clone()).unwrap() {
        assert!(tokio::time::Instant::now() < deadline, "EOM 后会话表未清");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    // B 主动收尾（pump EOM 仅清表不 close，基座口径）→ B close_fn 触达
    tokio::task::spawn_blocking(move || {
        let reason = cstr("test done");
        ffi::check(unsafe { ffi::ffi_session_close(sess, reason.as_ptr()) }, "ffi_session_close")
            .unwrap();
    })
    .await
    .unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while sub_obs.closes.lock().unwrap().is_empty() {
        assert!(tokio::time::Instant::now() < deadline, "主动 close 后 close_fn 未触达");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    // B 入站转换器不应收到本子流帧（方向隔离）
    assert!(b.chat_obs.msgs.lock().unwrap().is_empty());
}

/// ④ fs 传输：A fs_send 1MiB → A bus Progress+Done（job_id/peer/bytes 对账）+
/// B 落盘字节一致 + done note
async fn body_fs_round() {
    let chat_obs: &'static ChatObs = Box::leak(Box::new(ChatObs::new()));
    let fs_obs: &'static FsObs = Box::leak(Box::new(FsObs::new(temp_dir("fs-ok-recv"))));
    let b = link_ab("fs-ok", None, chat_obs, fs_obs).await;
    let mut events = files::subscribe_transfer_bus().unwrap();

    let src = temp_dir("fs-src");
    let path = src.join("big.bin");
    let total = 1024 * 1024u64;
    std::fs::write(&path, (0..total as usize).map(|i| (i % 251) as u8).collect::<Vec<u8>>()).unwrap();

    let job = files::fs_send(b.short.clone(), path.display().to_string()).await.unwrap();
    assert!(!job.is_empty(), "job_id 应非空");

    let got = recv_some(&mut events, 2, Duration::from_secs(10)).await;
    assert!(got.len() >= 2, "应收到 Progress+Done，实际 {got:?}");
    assert!(
        matches!(&got[0], files::TransferEvent::Progress { bytes, .. } if *bytes > 0),
        "实际 {:?}",
        got[0]
    );
    match &got[1] {
        files::TransferEvent::Done { job_id, peer, name, bytes } => {
            assert_eq!(job_id, &job);
            assert_eq!(peer, &b.short);
            assert_eq!(name, "big.bin");
            assert_eq!(*bytes, total);
        }
        other => panic!("应为 Done: {other:?}"),
    }
    // B 端落盘字节一致 + done note
    let note = wait_note(b.fs_obs, "done:big.bin:", Duration::from_secs(5)).await;
    let written: u64 = note.rsplit(':').next().unwrap().parse().unwrap();
    assert_eq!(written, total, "B 落盘字节应一致");
    assert_eq!(
        std::fs::metadata(b.fs_obs.dir.join("big.bin")).unwrap().len(),
        total
    );
}

/// ⑤ Gate deny：B 预置仅放行 chat → fs 出站块流被 B Gate 拒（错误含「拒绝」，
/// 无事件、无会话接入）
async fn body_fs_deny() {
    let chat_obs: &'static ChatObs = Box::leak(Box::new(ChatObs::new()));
    let fs_obs: &'static FsObs = Box::leak(Box::new(FsObs::new(temp_dir("fs-deny-recv"))));
    let b = link_ab("fs-deny", Some(chat::CHAT_PROTO), chat_obs, fs_obs).await;
    let mut events = files::subscribe_transfer_bus().unwrap();

    let src = temp_dir("fs-src");
    let path = src.join("denied.bin");
    std::fs::write(&path, b"never arrives").unwrap();

    let err = files::fs_send(b.short.clone(), path.display().to_string()).await.unwrap_err();
    assert!(err.to_string().contains("拒绝"), "应被对端 Gate 拒绝: {err}");
    assert!(b.fs_obs.opens.lock().unwrap().is_empty(), "deny 不应有会话接入");
    let got = recv_some(&mut events, 1, Duration::from_secs(2)).await;
    assert!(got.is_empty(), "deny 不应产生事件: {got:?}");
}

/// ⑥ 软限拒绝：B 注入 1KiB 迷你软限 → 超限删半写文件 + job_abort →
/// 发送端 Err + Failed 事件；B 观测 rejected note + 不落盘
/// （旧 BEGIN 虚标预拒 → 流模式已收字节超限，语义等价迁移；报告口径）
async fn body_fs_soft_limit() {
    let chat_obs: &'static ChatObs = Box::leak(Box::new(ChatObs::new()));
    let fs_obs: &'static FsObs = Box::leak(Box::new(FsObs::new(temp_dir("fs-soft-recv"))));
    let b = link_ab("fs-soft", None, chat_obs, fs_obs).await;
    *b.fs_obs.soft_limit.lock().unwrap() = Some(1024);
    let mut events = files::subscribe_transfer_bus().unwrap();

    let src = temp_dir("fs-src");
    let path = src.join("tiny.bin");
    // 多块数据（4MiB > ACK 窗口）：块流 ACK 水位在接收端消费前推进，小文件
    // （单块）时 B 端软限 abort 必然晚于 ACK(total)，A 端确定性成功——abort
    // 只有多块在途（A 端窗口停滞等 ACK）才能先于发送完成传播
    std::fs::write(&path, vec![7u8; 4 * 1024 * 1024]).unwrap();

    let err = files::fs_send(b.short.clone(), path.display().to_string()).await.unwrap_err();
    assert!(err.to_string().contains("发送失败"), "发送端应确定性失败: {err}");

    // B 端观测：拒收 note + 半写文件已删
    wait_note(b.fs_obs, "rejected:tiny.bin", Duration::from_secs(5)).await;
    assert!(
        !b.fs_obs.dir.join("tiny.bin").exists(),
        "软限后不应保留半写文件"
    );
    // A 端 Failed 事件（Rejected 由 B 观测态承载：测试 B 为自写 converter，无事件面）
    let got = recv_some(&mut events, 2, Duration::from_secs(5)).await;
    assert!(
        got.iter().any(|ev| matches!(ev,
            files::TransferEvent::Failed { name, reason, .. } if name == "tiny.bin" && !reason.is_empty())),
        "实际 {got:?}"
    );
}

/// ⑦ 进度单调：A fs_send 700KB → Done + B 落盘一致 + B 端 progress 严格递增
async fn body_fs_progress() {
    let chat_obs: &'static ChatObs = Box::leak(Box::new(ChatObs::new()));
    let fs_obs: &'static FsObs = Box::leak(Box::new(FsObs::new(temp_dir("fs-mid-recv"))));
    let b = link_ab("fs-mid", None, chat_obs, fs_obs).await;
    let mut events = files::subscribe_transfer_bus().unwrap();

    let src = temp_dir("fs-src");
    let path = src.join("mid.bin");
    let total = 700 * 1024u64;
    std::fs::write(&path, (0..total as usize).map(|i| (i % 253) as u8).collect::<Vec<u8>>()).unwrap();

    let job = files::fs_send(b.short.clone(), path.display().to_string()).await.unwrap();
    let got = recv_some(&mut events, 2, Duration::from_secs(10)).await;
    let done = got
        .iter()
        .find_map(|ev| match ev {
            files::TransferEvent::Done { job_id, bytes, .. } if job_id == &job => Some(*bytes),
            _ => None,
        })
        .expect("应收到 Done");
    assert_eq!(done, total, "Done bytes 应为文件全量");
    for ev in &got {
        if let files::TransferEvent::Progress { bytes, .. } = ev {
            assert!(*bytes > 0 && *bytes <= total, "进度越界: {ev:?}");
        }
    }

    // B 端：落盘一致 + done note + progress 单调
    let note = wait_note(b.fs_obs, "done:mid.bin:", Duration::from_secs(5)).await;
    let written: u64 = note.rsplit(':').next().unwrap().parse().unwrap();
    assert_eq!(written, total, "B 落盘字节应一致");
    assert_eq!(std::fs::metadata(b.fs_obs.dir.join("mid.bin")).unwrap().len(), total);
    let prog: Vec<u64> = b.fs_obs
        .notes
        .lock()
        .unwrap()
        .iter()
        .filter(|n| n.starts_with("progress:"))
        .filter_map(|n| n["progress:".len()..].parse().ok())
        .collect();
    assert!(!prog.is_empty(), "应有进度记录");
    for w in prog.windows(2) {
        assert!(w[1] > w[0], "进度应单调递增: {prog:?}");
    }
}
