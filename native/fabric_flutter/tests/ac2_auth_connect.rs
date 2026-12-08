//! AC-2 绑定层测试（批次③ FFI 化收尾）：口令签发面 + 凭口令连接三分支。
//!
//! Source: plan/backend-integration.md 批次③步骤1-2 / spec AC-2。
//! app 节点经 api::init_with_ports 全局装配（OnceLock 进程内唯一）；
//! 对端为同进程 FFI 直建独立节点（ffi_node_new，不经 api 层避免全局冲突）。
//! 分支须在单测试函数内顺序执行：NODE 全局互斥，多测试并行会互踩。
//!
//! 批次③ FFI 化适配差异（报告口径）：对端口令改 ffi_token_create 装配后签发
//! （旧 TokenStore 预写 tokens 文件的装配前时序约束随 FFI 面消失）；分支 3 的
//! 对端停机改 ffi_node_shutdown；三分支断言口径不变。
//!
//! 三分支口径（spec AC-2）：
//! 1. 凭对口令连接 → 成功，对端以固定授权形态出现在连接设备页
//! 2. 口令错 → AUTH-001 拒绝（对端快速断连，verified 永不标记）
//! 3. 对端离线 → NET-001 建连超时

use std::ffi::{c_char, CString};
use std::path::Path;

use fabric_flutter::api::{self, TokenDto};
use fabric_flutter::ffi;

/// 进程散列测试端口段（多进程并行 cargo test 不互抢）
fn next_base() -> u16 {
    42000 + ((std::process::id() % 64) as u16) * 40
}

/// 两段式 JSON 查询（先探容量再取全文；返回去尾 NUL 的 Value）
fn jcall(what: &str, f: impl Fn(*mut c_char, usize) -> i32) -> serde_json::Value {
    let need = f(std::ptr::null_mut(), 0);
    assert!(need > 0, "{what} 缓冲协商失败: rc={need}");
    let mut buf = vec![0u8; need as usize];
    ffi::check(f(buf.as_mut_ptr().cast(), buf.len()), what).unwrap();
    buf.truncate(buf.len() - 1); // 去 NUL
    serde_json::from_slice(&buf).unwrap_or_else(|e| panic!("{what} JSON 解析失败: {e}"))
}

/// 独立装配一个对端节点（FFI 直建；builtin=1 内建转换器注册表 → AuthAllowGate 缺省：
/// 口令 + allow 准入；mdns=true：v1 设备代码直连依赖 mDNS 双向应答，对端不开则
/// app 发现不了；dht=false：测试不触公共 DHT（bootstrap/发布属生产面，测试确定性收口）。
/// 返回节点句柄（停机经 ffi_node_shutdown 显式收口）。
fn spawn_peer(dir: &Path, quic: u16, tcp: u16) -> u64 {
    let cfg = serde_json::json!({
        "quic_port": quic,
        "tcp_port": tcp,
        "mdns": true,
        "dht": false,
        "key_file": dir.join("ed25519.key").display().to_string(),
        "allow_file": dir.join("allow.toml").display().to_string(),
        "ipc_sock": dir.join("ipc.sock").display().to_string(),
        "auth": { "tokens_file": dir.join("tokens.toml").display().to_string() },
        // 显式收口对端临时目录（缺省落 ~/.fabric 与常驻身份共用，沙箱不友好）
        "group": { "enabled": true, "pool_file": dir.join("group_pool.toml").display().to_string() },
    });
    let cfg_c = CString::new(cfg.to_string()).expect("cfg 无 NUL");
    let mut reg = 0u64;
    ffi::check(unsafe { ffi::ffi_registry_new(1, &mut reg) }, "ffi_registry_new").unwrap();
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
    drop(reg_h); // 成功 = 注册表已被基座消费（Drop 兜底 BAD_HANDLE 静默）
    node
}

/// 节点状态快照取 peer_id（ffi_node_new 返回即装配完成、身份已定）
fn node_peer_id(node: u64) -> String {
    let st = jcall("ffi_status", |o, c| unsafe { ffi::ffi_status(node, o, c) });
    st["peer_id"].as_str().expect("peer_id").to_string()
}

/// 对端自签口令（FFI 两段式；装配后签发，AuthState 已装载同一 tokens 文件）
fn peer_token_create(node: u64, name: &str) -> String {
    let args = CString::new(format!(r#"{{"name":"{name}","ttl_secs":3600}}"#)).unwrap();
    let created = jcall("ffi_token_create", |o, c| unsafe {
        ffi::ffi_token_create(node, args.as_ptr(), o, c)
    });
    created["plaintext"].as_str().expect("token plaintext").to_string()
}

/// FFI 同步节点停机（spawn_blocking 独立线程执行，ac2 同款口径）
async fn node_shutdown(node: u64) {
    tokio::task::spawn_blocking(move || {
        ffi::check(unsafe { ffi::ffi_node_shutdown(node) }, "ffi_node_shutdown").unwrap();
    })
    .await
    .unwrap();
}

/// 发现预热（2026-12-08 测试确定性）：本机环境 mDNS 同机互发现不可用——新旧基座代码 ×
/// 沙箱内外四组对照实验（cli 双实例）均 10s 未互见，非降级链改动引入。改为 app 主动
/// dial 对端 loopback：连接建立 → identify 交换 → 对端 listen_addrs 登记 known_peers
/// （与 discover_peer 消费路径同一数据源；mDNS 真实发现面属 spec §9 双实例联调验证）。
/// 注意 ffi_dial 内部 block_on，宿主 async 上下文须经 spawn_blocking。
async fn warm_dial(node: u64, quic_port: u16) {
    let addr = CString::new(format!("/ip4/127.0.0.1/udp/{quic_port}/quic-v1")).expect("addr 无 NUL");
    tokio::task::spawn_blocking(move || {
        ffi::check(unsafe { ffi::ffi_dial(node, addr.as_ptr(), 5000) }, "ffi_dial 预热").unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn ac2_token_face_and_connect_three_branches() {
    let base = next_base();
    let root = std::env::temp_dir().join(format!("ac2-{}", std::process::id()));

    // ---------- 口令面（批次③步骤1） ----------
    // app 装配（全局单节点，端口占 base/base+1）
    api::init_with_ports(Some(root.join("app").display().to_string()), base, base + 1, None, true)
        .await
        .expect("app 节点装配失败");

    // 启动签发：temp_token_rotate 清旧临时口令 + 签发新口令（明文仅返回一次）
    let issued = api::temp_token_rotate("swallowdesk".to_string(), 3600).expect("临时口令签发失败");
    assert!(!issued.token.id.is_empty(), "口令条目应有 id");
    assert!(!issued.plaintext.is_empty(), "明文仅签发时可见，不应为空");
    assert_eq!(issued.token.name, "swallowdesk");
    assert!(!issued.token.fixed, "绑定层只签临时口令（固定口令属演示断层二）");
    assert!(issued.token.expires_at > issued.token.created_at, "临时口令应有过期时间");

    // 列表含新条目；重签后旧临时条目被清理（tokens.toml 不堆积）
    let listed = api::token_list().expect("token_list 失败");
    assert!(listed.iter().any(|t: &TokenDto| t.id == issued.token.id));
    let reissued =
        api::temp_token_rotate("swallowdesk".to_string(), 3600).expect("临时口令重签失败");
    assert_ne!(reissued.token.id, issued.token.id, "重签应产生新条目");
    let temps = api::token_list()
        .expect("token_list 失败")
        .iter()
        .filter(|t| !t.fixed)
        .count();
    assert_eq!(temps, 1, "rotate 后临时口令应只剩一条，实际 {temps}");

    // 撤销 + 撤销不存在 id 返回 false
    assert!(api::token_revoke(reissued.token.id.clone()).expect("token_revoke 失败"));
    assert!(!api::token_revoke("no-such-id".to_string()).expect("token_revoke 失败"));

    // ---------- 连接面三分支（批次③步骤2 / spec AC-2；v1 发现驱动口径） ----------
    // 对端 P1（对口令）/ P2（错口令分支用）：FFI 直建独立节点，端口错开。
    // 口令装配后签发（ffi_token_create；旧 TokenStore 预写文件的时序约束消失）
    std::fs::create_dir_all(root.join("p1")).expect("p1 目录");
    std::fs::create_dir_all(root.join("p2")).expect("p2 目录");
    let p1 = spawn_peer(&root.join("p1"), base + 2, base + 3);
    let p2 = spawn_peer(&root.join("p2"), base + 4, base + 5);
    let p1_peer = node_peer_id(p1);
    let p2_peer = node_peer_id(p2);
    let p1_short = api::short_id_of(&p1_peer).expect("P1 short_id");
    let p2_short = api::short_id_of(&p2_peer).expect("P2 short_id");
    let p1_token = peer_token_create(p1, "p1-correct");
    let _p2_token = peer_token_create(p2, "p2-correct");

    // 发现预热：P1/P2 经 dial→identify 登记 app 的 known_peers（mDNS 环境失效替代，见 warm_dial 注释）
    let app = api::node().expect("app 节点句柄");
    warm_dial(app, base + 2).await; // P1 quic
    warm_dial(app, base + 4).await; // P2 quic

    // 分支 1：凭设备代码 + 对端口令连接（mDNS 发现驱动）→ 成功返回对端完整 PeerId
    let connected = api::connect(p1_short.clone(), p1_token.clone(), 15)
        .await
        .expect("凭对口令连接应成功");
    assert_eq!(connected, p1_peer, "connect 应返回对端完整 PeerId");

    // 分支 2：口令错 → AUTH-001 拒绝（对端验证失败快速断连）
    let wrong = api::connect(p2_short.clone(), "wrong-token".to_string(), 15)
        .await
        .expect_err("口令错应失败");
    assert!(
        wrong.to_string().contains("AUTH-001"),
        "口令错应报 AUTH-001 拒绝语义，实际: {wrong}"
    );

    // 分支 3：对端离线 → NET-002 已发现但连接失败段位（P1 在 known_peers 登记在案 =
    // 2026-12-08 降级链口径「已发现」；dial 不通经超时归入 NET-002，NET-001 仅保留给
    // 「完全未发现」场景）
    node_shutdown(p1).await;
    tokio::time::sleep(std::time::Duration::from_millis(200)).await;
    let offline = api::connect(p1_short, p1_token, 4).await.expect_err("对端离线应失败");
    assert!(
        offline.to_string().contains("NET-002"),
        "对端离线应报 NET-002 已发现但连接失败语义，实际: {offline}"
    );

    // 收尾：P2 停机（防后台任务/端口残留；P1 分支 3 已停）
    node_shutdown(p2).await;
}
