//! 批次⑤ AC-4 分组页绑定面测试：组域视图映射（纯函数）+ G 面动作 + 成员面双实例流程。
//!
//! 并行口径与 ac3_allow 一致：NODE 全局单例被占则复用（OnceLock set 报"已初始化"即走
//! 复用分支）；组域动作全局一致（组口令单记录、组池单份），本文件只有 admin_face
//! 动 NODE 的组状态，member_face 的 G 是独立构造实例，互不干扰。

use fabric_flutter::api;
use fabric_flutter::ffi;

/// 确保全局节点就绪（并行下被占则复用；端口 0 由系统分配无冲突）
async fn ensure_node(dir: &std::path::Path) {
    if let Err(e) = api::init_with_ports(Some(dir.to_string_lossy().into()), 0, 0, None, false).await {
        assert!(e.to_string().contains("已初始化"), "init 失败: {e}");
    }
}

/// FFI JSON 调用（单次调用，api::json_call_act 同口径；测试 G 实例专用）。
/// 禁用两段式探询——动作型方法（group_token_issue 等）探询本身就是一次真实
/// 执行，复调会二次签发被基座拒绝（组口令已存在）；预分配 4KiB，超限 rc=-3 明确失败
fn g_call<T: serde::de::DeserializeOwned>(g_node: u64, method: &str, args: &str) -> T {
    const CAP: usize = 4 * 1024;
    let m = std::ffi::CString::new(method).unwrap();
    let a = std::ffi::CString::new(args).unwrap();
    let mut buf = vec![0u8; CAP];
    let rc = unsafe { ffi::ffi_call_json(g_node, m.as_ptr(), a.as_ptr(), buf.as_mut_ptr().cast(), CAP) };
    ffi::check(rc, method).unwrap();
    let len = buf.iter().position(|&b| b == 0).unwrap_or(CAP);
    serde_json::from_slice(&buf[..len]).unwrap()
}

// ---------- 纯函数：组地址 /p2p/ 段解析 ----------

#[test]
fn ac4_addr_segments() {
    // 正常 /p2p/ 段（QUIC multiaddr 尾段即 PeerId）
    let ok = "/ip4/127.0.0.1/udp/4001/quic-v1/p2p/12D3KooWTestPeer";
    assert_eq!(api::peer_id_of_addr(ok).unwrap(), "12D3KooWTestPeer");
    // 缺身份段
    assert!(api::peer_id_of_addr("/ip4/127.0.0.1/udp/4001").is_err());
    // 身份段为空
    assert!(api::peer_id_of_addr("/ip4/127.0.0.1/p2p/").is_err());
}

// ---------- 纯函数：成员表 / 池条目映射（R4 直传不造数据） ----------

#[test]
fn ac4_group_dto_mapping() {
    use fabric_flutter::ffi::dto::{GroupEntry, GroupMember, GroupRole};
    let members = vec![
        GroupMember {
            peer_id: "12D3KooWAdminPeer".into(),
            short_id: "1111111111111111".into(),
            role: GroupRole::Admin,
            joined_at: 111,
        },
        GroupMember {
            peer_id: "12D3KooWMemberPeer".into(),
            short_id: "2222222222222222".into(),
            role: GroupRole::Member,
            joined_at: 222,
        },
    ];
    let entries = vec![GroupEntry {
        owner: "12D3KooWMemberPeer".into(),
        proto: "/peercap/echo/1.0.0".into(),
        target: "*".into(),
        usage_ttl_secs: 3600,
        share_ttl_secs: 0,
        registered_at: 333,
        share_expires_at: 0,
    }];
    let ms = api::group_members_dto(&members);
    assert_eq!(ms.len(), 2);
    assert_eq!(ms[0].role, "admin");
    assert_eq!(ms[1].role, "member");
    assert_eq!(ms[1].short_id, "2222222222222222");
    assert_eq!(ms[1].joined_at, 222);

    // peers 快照为空 → owner_short 回退 sha 派生（非空即可）
    let es = api::group_entries_dto(&entries, &[]);
    assert_eq!(es[0].proto, "/peercap/echo/1.0.0");
    assert_eq!(es[0].target, "*");
    assert_eq!(es[0].usage_ttl_secs, 3600);
    assert_eq!(es[0].share_ttl_secs, 0);
    assert_eq!(es[0].registered_at, 333);
    assert_eq!(es[0].share_expires_at, 0);
    assert!(!es[0].owner_short.is_empty());
}

// ---------- 流程：G 面动作（创建/池登记幂等/撤销/轮换） ----------

/// G 面动作主体（非独立测试）：NODE 全局节点的事件循环绑定创建它的 tokio runtime，
/// 测试结束 runtime drop 即事件循环死亡——跨测试复用 NODE 拨号必得 NET-001 应答丢失
/// （ac2_auth_connect 同口径：NODE 相关分支须在同一测试函数内顺序执行）。
async fn admin_face_body() {
    let dir = std::env::temp_dir().join(format!("ac4-admin-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    ensure_node(&dir).await;

    // 未创建组：判定 false；G 视图 = 管理员首条（空池自愈）+ 空条目
    assert!(!api::group_created().unwrap());
    let v0 = api::group_my_view().unwrap();
    assert_eq!(v0.role, "admin");
    assert_eq!(v0.id, api::short_id());
    assert_eq!(v0.members.len(), 1);
    assert!(v0.entries.is_empty());

    // 创建分组：明文一次性 + 固定 id "group"；重复创建 GROUP-001 报错
    let created = api::group_create().unwrap();
    assert!(!created.plaintext.is_empty());
    assert_eq!(created.token.id, "group");
    assert!(api::group_created().unwrap());
    assert!(api::group_create().is_err());

    // 池登记 + 同 owner×proto×target 幂等覆盖（revision 递增、条目数不变）
    let gid = api::short_id();
    let rev1 = api::group_grant(
        gid.clone(),
        "/peercap/echo/1.0.0".into(),
        "*".into(),
        3600,
        0,
    )
    .await
    .unwrap();
    let rev2 = api::group_grant(
        gid.clone(),
        "/peercap/echo/1.0.0".into(),
        "*".into(),
        7200,
        600,
    )
    .await
    .unwrap();
    assert!(rev2 > rev1);
    let v1 = api::group_my_view().unwrap();
    assert_eq!(v1.entries.len(), 1);
    assert_eq!(v1.entries[0].usage_ttl_secs, 7200);
    assert_eq!(v1.entries[0].share_ttl_secs, 600);
    assert_eq!(v1.revision, rev2);
    // 「我共享的」口径：owner == 本端完整 PeerId
    assert_eq!(v1.entries[0].owner, api::peer_id());

    // 撤销：条目下线、revision 递增；再撤返回 None
    let revoked = api::group_revoke(gid.clone(), "/peercap/echo/1.0.0".into(), "*".into())
        .await
        .unwrap();
    assert!(revoked.is_some());
    assert!(api::group_my_view().unwrap().entries.is_empty());
    assert!(api::group_revoke(gid, "/peercap/echo/1.0.0".into(), "*".into())
        .await
        .unwrap()
        .is_none());

    // 轮换：新明文一次性 + 记录仍为固定 id "group"
    let rotated = api::group_rotate().unwrap();
    assert!(!rotated.plaintext.is_empty());
    assert_ne!(rotated.plaintext, created.plaintext);
    assert_eq!(rotated.token.id, "group");

    // NODE 常驻引用该 dir，测试结束不清理（temp 目录交由系统回收）
}

/// 进程散列测试端口段（ac2_auth_connect 口径；+4/+5 避开 ac2 占用的 base..base+3）
fn next_base() -> u16 {
    42000 + ((std::process::id() % 64) as u16) * 40
}

/// G 实例状态快照（ffi_status 专用导出，两段式协商）
fn g_status(g_node: u64) -> serde_json::Value {
    let call = |out: *mut std::ffi::c_char, cap: usize| unsafe { ffi::ffi_status(g_node, out, cap) };
    let need = call(std::ptr::null_mut(), 0);
    assert!(need > 0, "ffi_status 缓冲协商失败: rc={need}");
    let mut buf = vec![0u8; need as usize];
    ffi::check(call(buf.as_mut_ptr().cast(), buf.len()), "ffi_status").unwrap();
    buf.truncate(buf.len() - 1);
    serde_json::from_slice(&buf).unwrap()
}

/// G 实例组权威视图（ffi_group_view 专用导出，两段式协商）
fn g_group_view(g_node: u64) -> serde_json::Value {
    let call =
        |out: *mut std::ffi::c_char, cap: usize| unsafe { ffi::ffi_group_view(g_node, out, cap) };
    let need = call(std::ptr::null_mut(), 0);
    assert!(need > 0, "ffi_group_view 缓冲协商失败: rc={need}");
    let mut buf = vec![0u8; need as usize];
    ffi::check(call(buf.as_mut_ptr().cast(), buf.len()), "ffi_group_view").unwrap();
    buf.truncate(buf.len() - 1);
    serde_json::from_slice(&buf).unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn ac4_group_admin_then_member_face() {
    // 前半：G 面动作（同 runtime 顺序执行，保 NODE 事件循环存活）
    admin_face_body().await;

    // ---------- 成员面双实例（外部 G 实例 + NODE 作成员） ----------
    // 外部 G 实例（FFI 直建，不经 NODE 全局；内建转换器注册表 builtin=1）：
    // enabled=true + 具体端口（FR-CONN-08：端口 0 = 关传输，无监听地址成员无法拨入）
    // + 关 mDNS，显式地址直连
    let base = next_base();
    let g_dir = std::env::temp_dir().join(format!("ac4-g-{}", std::process::id()));
    std::fs::create_dir_all(&g_dir).unwrap();
    let g_cfg = serde_json::json!({
        "quic_port": base + 4,
        "tcp_port": base + 5,
        "mdns": false,
        "dht": false,
        "key_file": g_dir.join("ed25519.key").display().to_string(),
        "allow_file": g_dir.join("allow.toml").display().to_string(),
        "ipc_sock": g_dir.join("ipc.sock").display().to_string(),
        "auth": { "tokens_file": g_dir.join("tokens.toml").display().to_string() },
        // 显式收口 G 临时目录（缺省落 ~/.fabric 与常驻身份共用，沙箱/隔离双不友好）
        "group": { "enabled": true, "pool_file": g_dir.join("group_pool.toml").display().to_string() },
    });
    let g_cfg_c = std::ffi::CString::new(g_cfg.to_string()).unwrap();
    let mut g_reg = 0u64;
    ffi::check(unsafe { ffi::ffi_registry_new(1, &mut g_reg) }, "ffi_registry_new").unwrap();
    let mut g_node = 0u64;
    ffi::check(
        unsafe {
            ffi::ffi_node_new(
                g_cfg_c.as_ptr(),
                g_reg,
                ffi::NodeCbs { event_fn: None },
                std::ptr::null_mut(),
                &mut g_node,
            )
        },
        "ffi_node_new",
    )
    .unwrap();
    // 组口令签发（cli issue_group_token 同口径；明文一次性）
    let created: serde_json::Value = g_call(g_node, "group_token_issue", "{}");
    let g_token = created["plaintext"].as_str().unwrap().to_string();

    // 等监听就绪（stability_soak wait_listen 口径）：取真实 QUIC 监听地址拼成员拨号地址
    let mut g_peer = String::new();
    let mut g_addr = String::new();
    for _ in 0..150 {
        let st = g_status(g_node);
        if let Some(addr) = st["listen_addrs"]
            .as_array()
            .and_then(|a| a.iter().find(|v| v.as_str().is_some_and(|s| s.contains("/quic-v1"))))
            .and_then(|v| v.as_str())
        {
            g_peer = st["peer_id"].as_str().unwrap().to_string();
            // 0.0.0.0 → 环回（同机联调口径，与 runtime NewListenAddr substitute_loopback 同语义）
            g_addr = format!("{}/p2p/{}", addr.replace("/ip4/0.0.0.0/", "/ip4/127.0.0.1/"), g_peer);
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert!(!g_addr.is_empty(), "G 实例监听未就绪（3s 超时）");

    let g_short = api::short_id_of(&g_peer).unwrap();

    // NODE 作成员（并行下复用；join 的组是外部 G，不依赖 NODE 自身组状态）
    let m_dir = std::env::temp_dir().join(format!("ac4-member-{}", std::process::id()));
    std::fs::create_dir_all(&m_dir).unwrap();
    ensure_node(&m_dir).await;

    // 入组：凭组口令 + G 地址 → AUTH 通过自动入组（4.7.3）→ 快照（显式地址路径）
    let view = api::group_join(g_short.clone(), g_addr.clone(), g_token, 15).await.unwrap();
    assert_eq!(view.id, g_short);
    assert_eq!(view.role, "member");
    assert!(view.members.iter().any(|m| m.peer_id == api::peer_id()));
    assert!(view.members.iter().any(|m| m.role == "admin"));

    // 成员登记条目（自报 owner）→ G 权威视图可见 + revision 同步
    let rev = api::group_grant(
        g_short.clone(),
        "/peercap/tcp/1.0.0".into(),
        "127.0.0.1:19090".into(),
        0,
        0,
    )
    .await
    .unwrap();
    let gv = g_group_view(g_node);
    assert_eq!(gv["revision"].as_u64().unwrap(), rev);
    assert!(gv["entries"].as_array().unwrap().iter().any(|e| {
        e["owner"].as_str() == Some(api::peer_id().as_str())
            && e["target"].as_str() == Some("127.0.0.1:19090")
    }));

    // 加入的组视图清单：实时快照（revision 与 G 一致）
    let joined = api::group_joined_views().await.unwrap();
    let mine = joined
        .iter()
        .find(|(id, _)| id == &g_short)
        .expect("已加入组应在清单");
    let snap = mine.1.as_ref().expect("G 在线快照可得");
    assert_eq!(snap.revision, gv["revision"].as_u64().unwrap());
    assert_eq!(snap.role, "member");

    // 成员面撤销 → G 权威视图条目下线
    let rv = api::group_revoke(
        g_short.clone(),
        "/peercap/tcp/1.0.0".into(),
        "127.0.0.1:19090".into(),
    )
    .await
    .unwrap();
    assert!(rv.is_some());
    assert!(g_group_view(g_node)["entries"].as_array().unwrap().is_empty());

    // 退出分组 → 本地条目删除（清单清空）+ G 成员表回收
    let lv = api::group_leave(g_short.clone()).await.unwrap();
    assert!(lv > 0);
    assert!(api::group_joined_views().await.unwrap().is_empty());
    let members = g_group_view(g_node)["members"].as_array().unwrap().clone();
    assert!(members
        .iter()
        .all(|m| m["peer_id"].as_str() != Some(api::peer_id().as_str())));

    let _ = std::fs::remove_dir_all(&g_dir);
}
