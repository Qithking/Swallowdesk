//! 批次④ 设备页绑定面（AC-3）：allow 树映射纯函数 + 绑定动作流程。
//!
//! 纯函数测试不依赖全局节点（可与 bind_smoke 并行跑全量）；流程测试经
//! init_with_ports 装配（端口 0 关双栈），并行下全局节点已被占则复用，
//! 断言全部按本测试标记组（peer/proto/target 唯一）相对圈定。

use fabric_flutter::api::{
    allow_add, allow_entries, allow_renew, allow_revoke, grants_tree, init_with_ports, shares_tree,
};
use fabric_flutter::ffi::dto::{AllowEntry, GroupUsageAgg, PeerUsageSummary, PeerView, UsageQuad};

/// 快照对端构造（usage.as_source 注入被用次数）
fn pv(short: &str, pid: &str, dir: &str, src_used: u64) -> PeerView {
    PeerView {
        short_id: short.to_string(),
        peer_id: pid.to_string(),
        direction: dir.to_string(),
        via_relay: false,
        sessions: vec![],
        grant: None,
        usage: Some(PeerUsageSummary {
            as_source: UsageQuad {
                count: src_used,
                ..Default::default()
            },
            as_consumer: UsageQuad::default(),
        }),
        capabilities: vec![],
        grants: vec![],
        alias: None,
    }
}

/// 权限条目字面量构造（fdto::AllowEntry 无 builder；expires 语义对齐原
/// with_share_ttl：登记时即固化 share_expires_at = now + share_ttl）
#[allow(clippy::too_many_arguments)]
fn entry(
    peer: &str,
    proto: &str,
    target: &str,
    usage_ttl: Option<u64>,
    share_ttl: Option<u64>,
    share_expires_at: Option<u64>,
) -> AllowEntry {
    AllowEntry {
        peer: peer.to_string(),
        proto: proto.to_string(),
        target: target.to_string(),
        usage_ttl,
        share_ttl,
        share_expires_at,
    }
}

/// 源端树映射（批次④ AC-3）：proto×target 分组、子行 short id 解析、
/// 通配条目扩展快照对端、被用次数接 as_source、组到期取最早非空。
#[test]
fn shares_tree_groups_by_proto_target_and_counts_usage() {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let entries = vec![
        entry("peerA", "/peercap/tcp/1.0.0", "127.0.0.1:22", Some(1800), Some(3600), Some(now + 3600)),
        entry("peerB", "/peercap/tcp/1.0.0", "127.0.0.1:22", Some(600), Some(7200), Some(now + 7200)),
        // 组授权通配条目：children 应扩展为快照内全部对端
        entry("*", "/peercap/print/1.0.0", "printer.local", None, None, None),
        // 具体条目但对端不在快照（离线）：short_id 走 sha 派生回退
        entry("peerOffline", "/peercap/tcp/1.0.0", "127.0.0.1:3389", Some(0), None, None),
    ];
    let peers = vec![pv("S-A", "peerA", "in", 7), pv("S-B", "peerB", "in", 0)];

    let tree = shares_tree(&entries, &peers, &[]);

    assert_eq!(tree.len(), 3, "按 proto×target 分组");
    let ssh = tree
        .iter()
        .find(|g| g.proto == "/peercap/tcp/1.0.0" && g.target == "127.0.0.1:22")
        .expect("SSH 组存在");
    assert_eq!(ssh.children.len(), 2, "同组两条对端子行");
    let a = ssh.children.iter().find(|c| c.peer_id == "peerA").unwrap();
    assert_eq!(a.short_id, "S-A", "子行 short id 自快照解析");
    assert_eq!(a.usage_ttl, Some(1800), "使用有效期透传（秒）");
    assert_eq!(a.used, 7, "被用次数 = 该端 as_source 四元组");
    let b = ssh.children.iter().find(|c| c.peer_id == "peerB").unwrap();
    assert_eq!(b.used, 0, "无记账事实 = 0，不造数据");
    assert!(
        ssh.share_expires_at.is_some_and(|t| t > now && t <= now + 3600 + 5),
        "组到期 = 组内最早非空（3600s < 7200s，保守展示）"
    );

    let wild = tree
        .iter()
        .find(|g| g.proto == "/peercap/print/1.0.0")
        .expect("通配组存在");
    assert_eq!(wild.children.len(), 2, "通配条目扩展为快照全部对端");

    let off = tree
        .iter()
        .find(|g| g.target == "127.0.0.1:3389")
        .expect("离线对端组存在");
    assert_eq!(off.children.len(), 1);
    assert_eq!(off.children[0].usage_ttl, None, "0 = 未设置");
    assert!(
        !off.children[0].short_id.is_empty(),
        "离线对端 short_id 走派生回退，不为空"
    );
}

/// 消费端树映射（批次④ AC-3 + PF v1.7 能力驱动口径）：列全部连接的对端
/// （in/out 均列——反向拨入的共享端同样需要动作入口），
/// 子行 = 对端协议能力驱动 + 本端记账事实 merge（used 求和 / last_at 取最近）。
#[test]
fn grants_tree_lists_all_connected_peers_with_local_usage() {
    let peers = vec![
        pv("S-X", "peerX", "out", 0),
        pv("S-Y", "peerY", "in", 0),
        pv("S-Z", "peerZ", "out", 0),
    ];
    let consumer = vec![
        GroupUsageAgg {
            owner: "peerX".into(),
            consumer: "self".into(),
            proto: "/peercap/tcp/1.0.0".into(),
            target: "h:1".into(),
            count: 2,
            bytes: 100,
            secs: 5,
            last_at: 7,
        },
        GroupUsageAgg {
            owner: "peerX".into(),
            consumer: "self".into(),
            proto: "/peercap/tcp/1.0.0".into(),
            target: "h:2".into(),
            count: 1,
            bytes: 10,
            secs: 1,
            last_at: 9,
        },
        GroupUsageAgg {
            owner: "peerX".into(),
            consumer: "self".into(),
            proto: "/peercap/udp/1.0.0".into(),
            target: "h:3".into(),
            count: 1,
            bytes: 0,
            secs: 0,
            last_at: 3,
        },
    ];

    let tree = grants_tree(&peers, &consumer);

    assert_eq!(tree.len(), 3, "消费端页 = 全部连接的对端（in/out 均列，PF v1.7）");
    let y = tree
        .iter()
        .find(|g| g.peer_id == "peerY")
        .expect("in 方向对端也在树中（反向拨入共享端有动作入口）");
    assert!(y.children.is_empty(), "in 对端零能力零记账 = 空子行（不造数据）");
    let x = tree.iter().find(|g| g.peer_id == "peerX").expect("peerX 存在");
    assert_eq!(x.children.len(), 2, "子行按 proto 聚合（跨 target 求和）");
    let tcp = x
        .children
        .iter()
        .find(|c| c.proto == "/peercap/tcp/1.0.0")
        .expect("tcp 子行存在");
    assert_eq!((tcp.used, tcp.last_at), (3, 9), "used 求和 / last_at 取最近");
    let z = tree.iter().find(|g| g.peer_id == "peerZ").expect("peerZ 存在");
    assert!(z.children.is_empty(), "零用量对端不造子行（R4 不造数据）");
}

/// 绑定动作流程（全局节点，端口 0 关双栈）：登记 → 树可见 → 续期 → 回收 → 无匹配报错。
#[tokio::test]
async fn allow_binding_flow_add_entries_renew_revoke() {
    let dir = std::env::temp_dir().join(format!("fabric-ac3-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    // 并行下节点已被其它测试占有时复用（重复 init 报错即走复用分支）
    let _ = init_with_ports(Some(dir.to_string_lossy().into_owned()), 0, 0, None, false).await;

    let proto = "/peercap/tcp/1.0.0";
    let target = format!("127.0.0.1:9{}", std::process::id() % 1000);
    let peer = format!("12D3KooWAc3FlowPeer{}", std::process::id() % 1000);

    allow_add(peer.clone(), proto.into(), target.clone(), 1800, 86400)
        .await
        .expect("绑定登记成功");

    let tree = allow_entries().await.expect("树可查");
    let group = tree
        .iter()
        .find(|g| g.proto == proto && g.target == target)
        .expect("登记条目进树");
    assert_eq!(group.children.len(), 1, "无快照对端 → 具体条目子行为自身");
    let child = &group.children[0];
    assert_eq!(child.peer_id, peer);
    assert_eq!(child.usage_ttl, Some(1800));
    assert!(group.share_expires_at.is_some(), "共享到期已固化");
    assert_eq!(child.short_id.len(), 16, "子行 short_id sha 派生");

    allow_renew(peer.clone(), proto.into(), target.clone())
        .await
        .expect("续期命中");
    allow_revoke(peer.clone(), proto.into(), target.clone())
        .await
        .expect("回收命中");

    let tree = allow_entries().await.expect("回收后树可查");
    assert!(
        !tree.iter().any(|g| g.proto == proto && g.target == target),
        "回收后条目下线"
    );

    let err = allow_renew(peer, proto.into(), target).await;
    assert!(err.is_err(), "无匹配条目续期必须报错");
}
