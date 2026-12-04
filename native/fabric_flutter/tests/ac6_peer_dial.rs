//! AC-6 双实例联调对端（#[ignore] 手动触发）：以独立身份 dial app 节点并保持。
//!
//! 用法（app 侧先 `fabric token create` 拿明文口令，flutter run 起实例）：
//! ```
//! APP_ADDR='/ip4/127.0.0.1/udp/4001/quic-v1/p2p/<app完整peerId>' \
//! APP_SHORT=<app短id> APP_TOKEN=<明文口令> HOLD_SECS=20 \
//! cargo test -p fabric_flutter --test ac6_peer_dial -- --ignored --nocapture
//! ```
//!
//! 对端 quic/tcp 均关（端口 0，纯出站，FR-CONN-08）；[[peer]] 表填 app 地址 +
//! 口令（出站 auth 凭据，PF v1.3 4.6.4）；连接建立后对端事件流亦收到
//! PeerConnected（双向事件链路证据）；hold 结束退出 → app 侧翻转 PeerDisconnected。
//!
//! 批次③ FFI 化适配差异（报告口径）：对端节点改 ffi_node_new 直建（builtin=1），
//! 事件流证据改 event_fn 蹦床解析 PeerConnected JSON（externally tagged）落原子
//! 标志（旧 FabricNode 事件流 rx.recv() 等价迁移）；dial 改 ffi_dial；
//! FFI 同步装配/拨号走 spawn_blocking（内部 block_on，与宿主 reactor 隔离）。

use std::ffi::{c_char, c_void, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use fabric_flutter::api;
use fabric_flutter::ffi;

/// 对端侧连接建立证据（event_fn 蹦床置位；hold 窗口读，单测试进程内无并发）
static CONNECTED: AtomicBool = AtomicBool::new(false);

/// 对端事件泵蹦床：PeerConnected JSON（externally tagged `{"PeerConnected":"..."}`）
/// → 打印 + 置位标志（旧 rx.recv() 证据口径等价迁移；泵线程须快速返回）
unsafe extern "C" fn on_event(_ud: *mut c_void, ev_json: *const c_char) {
    let Ok(s) = unsafe { std::ffi::CStr::from_ptr(ev_json) }.to_str() else { return };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(s) else { return };
    if let Some(p) = v.get("PeerConnected").and_then(|p| p.as_str()) {
        println!("[peer] PeerConnected {p}（对端侧事件流证据）");
        CONNECTED.store(true, Ordering::SeqCst);
    }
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

#[tokio::test(flavor = "multi_thread")]
#[ignore]
async fn ac6_dial_app_and_hold() {
    let addr = std::env::var("APP_ADDR").expect("APP_ADDR=app multiaddr（须含 /p2p/ 段）");
    let app_short = std::env::var("APP_SHORT").expect("APP_SHORT=app 短 id");
    let token = std::env::var("APP_TOKEN").expect("APP_TOKEN=明文口令");
    let hold = std::env::var("HOLD_SECS")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(20);

    // 独立临时数据目录：对端身份与 app 分离（双实例口径）
    let dir = std::env::temp_dir().join(format!("fabric-ac6-peer-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();

    let cfg = serde_json::json!({
        // 对端 quic/tcp 均关（端口 0 = 关传输，纯出站，FR-CONN-08）
        "quic_port": 0,
        "tcp_port": 0,
        "key_file": dir.join("ed25519.key").display().to_string(),
        // 独立 IPC 套接字：避免覆盖 app 实例的 ~/.fabric/ipc.sock
        "ipc_sock": dir.join("ipc.sock").display().to_string(),
        "auth": { "tokens_file": dir.join("tokens.toml").display().to_string() },
        // [[peer]] 表填 app 地址 + 口令（出站 auth 凭据，PF v1.3 4.6.4）
        "peers": [ { "id": app_short, "addr": addr.clone(), "token": token, "name": "swallowdesk-app" } ],
        // 显式收口对端临时目录（缺省落 ~/.fabric 与常驻身份共用，沙箱不友好）
        "group": { "enabled": true, "pool_file": dir.join("group_pool.toml").display().to_string() },
    });

    // gate=None → AuthAllowGate 缺省；对端纯出站不开业务子流，白名单不影响 auth
    let cfg_s = cfg.to_string();
    let node = tokio::task::spawn_blocking(move || {
        let cfg_c = CString::new(cfg_s).expect("cfg 无 NUL");
        let mut reg = 0u64;
        ffi::check(unsafe { ffi::ffi_registry_new(1, &mut reg) }, "ffi_registry_new").unwrap();
        let mut node = 0u64;
        ffi::check(
            unsafe {
                ffi::ffi_node_new(
                    cfg_c.as_ptr(),
                    reg,
                    ffi::NodeCbs { event_fn: Some(on_event) },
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
    })
    .await
    .unwrap();

    // 对端身份快照（status；装配完成后身份即定）
    let st = jcall("ffi_status", |o, c| unsafe { ffi::ffi_status(node, o, c) });
    let own = st["peer_id"].as_str().expect("peer_id").to_string();
    let own_short = api::short_id_of(&own).unwrap_or_default();
    println!("[peer] 对端启动 shortId={own_short} peerId={own} → dial app {app_short}");

    // [[peer]] 表只喂出站凭据（node.rs auth.targets.load_config）；拨号显式发起（PF 8.2）。
    // timeout_ms=0 → 基座缺省超时（旧 node.dial 缺省口径等价）
    let addr_c = CString::new(addr).unwrap();
    tokio::task::spawn_blocking(move || {
        ffi::check(unsafe { ffi::ffi_dial(node, addr_c.as_ptr(), 0) }, "ffi_dial").unwrap();
    })
    .await
    .unwrap();

    // hold 窗口：event_fn 异步落标志（PeerConnected 即连接建立 + auth 通过），轮询读
    let deadline = tokio::time::Instant::now() + Duration::from_secs(hold);
    while tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
    assert!(
        CONNECTED.load(Ordering::SeqCst),
        "hold 窗口内未收到 PeerConnected——连接/auth 未建立"
    );
    println!("[peer] hold 结束退出 → app 侧应翻转 PeerDisconnected 并重拉快照");

    // 收尾：对端节点停机（防后台泵残留；rc 失败不影响断言口径）
    let _ = tokio::task::spawn_blocking(move || unsafe { ffi::ffi_node_shutdown(node) }).await;
}
