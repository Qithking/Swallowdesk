//! 本地 DTO 重建（批次 2：切断 fabric path 依赖前的编译期桥，批次 3 供 FRB 签名直用）
//!
//! 形状权威 = 基座 FFI JSON 输出（fabric-ffi util.rs json_out serde 直出 + node.rs 手工 json! 三处）。
//! 与基座 serde 形状逐字段对拍（tests），漂移即测试失败。三类口径差异在字段注释标注：
//! - Option 字段基座三种输出：null（PeerView.grant，无 skip）/ 字段整体缺失（skip_serializing_if）
//! - AllowEntry TTL 无 _secs 后缀且 Option；GroupEntry TTL 带 _secs 且 u64（0=不过期）——不可共用
//! - NodeEvent 为 serde 默认外部标签（无 tag 属性），变体名 = Rust 原名 PascalCase

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

// ---------- 节点状态（ffi_status → SharedState，serde 直出） ----------

/// 节点共享状态（基座 fabric-node SharedState 镜像；usize 计数本地统一 u64）
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct NodeState {
    pub peer_id: String,
    pub quic_port: u16,
    pub tcp_port: u16,
    pub connections_active: u64,
    pub connections_via_relay: u64,
    pub sessions_active: u64,
    pub total_bytes_tx: u64,
    pub total_bytes_rx: u64,
    /// NewListenAddr 事实清单
    pub listen_addrs: Vec<String>,
}

/// 已知对端地址表（ffi_known_peers → HashMap<完整 peer_id, 地址列表>，LAN 地址排前）
pub type KnownPeers = HashMap<String, Vec<String>>;

/// 对端能力协议名清单（ffi_peer_caps → Vec<String>，AUTH 双向交换登记）
pub type PeerCaps = Vec<String>;

// ---------- 对端视图（ffi_peers_snapshot → Vec<PeerView>，serde 直出） ----------

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PeerView {
    pub short_id: String,
    pub peer_id: String,
    /// 仅 "out" / "in"
    pub direction: String,
    pub via_relay: bool,
    pub sessions: Vec<SessionView>,
    /// 基座无 skip：None 时输出 null（与下方 usage/capabilities/alias 的"缺失"口径不同）
    pub grant: Option<String>,
    /// skip_serializing_if：字段整体缺失而非 null
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub usage: Option<PeerUsageSummary>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub capabilities: Vec<String>,
    /// 对端授权简报（PF v2.0.1 auth 握手 grant_brief 交换登记；空省略——旧对端/未握手 = 缺失）
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub grants: Vec<GrantBriefDto>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub alias: Option<String>,
}

/// 授权简报行（PeerView.grants 元素，与基座 auth::GrantBrief serde 同形）：
/// 对端面向本端的 allow 条目摘要——消费端授权行剩余 TTL 显示面数据源
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GrantBriefDto {
    /// 条目 proto 模式（"*" = 任意协议）
    pub proto: String,
    /// 条目 target 资源模式（glob 单段 '*'）
    pub target: String,
    /// 使用有效期秒（自首用起）；缺失 = 不过期/未设置
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub usage_ttl: Option<u64>,
    /// 该对端（我方）首用墙钟 Unix 秒；缺失 = 未首用（倒计时未起算）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub usage_start: Option<u64>,
    /// 共享有效期秒（与 share_expires_at 配对计算共享剩余进度）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub share_ttl: Option<u64>,
    /// 固化到期 Unix 秒；缺失 = 不过期
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub share_expires_at: Option<u64>,
}

/// ffi_allow_usage_starts 行（PF v2.0.1 TTL 显示面查询数据源）：
/// 消费端 PeerId × 条目模式三元组 → 首用墙钟 Unix 秒
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct UsageStartRow {
    /// 首用发生时的消费端 PeerId（通配条目首用按实际对端记账）
    pub peer: String,
    /// 条目自身 peer 模式（"*" 或精确——与 AllowEntry.peer 同值，绑定层按行精确归位）
    pub entry_peer: String,
    /// 条目 proto 模式
    pub proto: String,
    /// 条目 target 模式
    pub target: String,
    /// 首用 Unix 秒
    pub first_used: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SessionView {
    pub proto: String,
    pub direction: String,
    pub via_relay: bool,
    pub bytes_tx: u64,
    pub bytes_rx: u64,
}

// ---------- 使用统计（FR-STAT-03 四元组口径） ----------

/// 使用四元组（次数/字节/时长/最近一次 Unix 秒；基座 Default 无 skip，字段恒在）
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct UsageQuad {
    pub count: u64,
    pub bytes: u64,
    pub secs: u64,
    pub last_at: u64,
}

/// 对端使用汇总（ffi_usage_peer_summary 直出；PeerView.usage 嵌套）
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct PeerUsageSummary {
    /// 源端视角：本机开放给该端的资源被用量
    pub as_source: UsageQuad,
    /// 消费端视角：本机使用该端资源的用量
    pub as_consumer: UsageQuad,
}

// ---------- 口令（ffi_token_list/create/fixed_set → TokenRecord，serde 直出） ----------

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TokenRecord {
    /// 临时口令 "tk-XXXX"，组口令固定 "group"
    pub id: String,
    #[serde(default)]
    pub name: String,
    /// 基座实际输出（值形如 salt_hex$sha256_hex；不含的只是明文）
    pub hash: String,
    /// 固定口令 true（不过期）
    pub fixed: bool,
    /// 0 = 永久；否则 Unix 秒
    pub expires_at: u64,
    pub created_at: u64,
    /// 组口令才有；普通凭据字段整体缺失
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub role: Option<GroupRole>,
}

/// 组角色（基座字符串枚举 rename）
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum GroupRole {
    #[serde(rename = "admin")]
    Admin,
    #[serde(rename = "member")]
    Member,
}

/// ffi_token_create 包装（手工 json!）：record + 一次性明文
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TokenCreated {
    pub record: TokenRecord,
    pub plaintext: String,
}

// ---------- 权限条目（ffi_allow_entries → Vec<AllowEntry>，serde 直出） ----------

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AllowEntry {
    /// 消费端 PeerId 或 "*"
    pub peer: String,
    pub proto: String,
    /// host:port / 路径 / "*"
    #[serde(default = "default_target")]
    pub target: String,
    /// 注意：无 _secs 后缀（与 GroupEntry 的 usage_ttl_secs 不同）；缺失 = 不过期
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub usage_ttl: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub share_ttl: Option<u64>,
    /// 登记时按 share_ttl 固化的到期 Unix 秒；缺失 = 永不过期
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub share_expires_at: Option<u64>,
}

fn default_target() -> String {
    "*".into()
}

// ---------- 组视图（ffi_group_view / local_view / usage_view） ----------

/// 组权限池条目（基座 GroupEntry 直出；TTL 带 _secs 且 u64，0 = 不过期/永不过期）
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupEntry {
    /// 资源登记方完整 PeerId
    pub owner: String,
    /// 全名或 "*"
    pub proto: String,
    pub target: String,
    #[serde(default)]
    pub usage_ttl_secs: u64,
    #[serde(default)]
    pub share_ttl_secs: u64,
    pub registered_at: u64,
    /// 0 = 永不过期（非 Option，恒输出）
    pub share_expires_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupMember {
    pub peer_id: String,
    pub short_id: String,
    pub role: GroupRole,
    pub joined_at: u64,
}

/// ffi_group_view 包装（手工 json!）：revision + members + entries
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupView {
    pub revision: u64,
    pub members: Vec<GroupMember>,
    pub entries: Vec<GroupEntry>,
}

/// 组本地快照（ffi_group_local_view → LocalSnapshot 直出）
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct LocalSnapshot {
    /// 未拉取 = 0
    pub revision: u64,
    /// G 节点多址 /p2p/ 形态；未拉取 = null
    pub g_addr: Option<String>,
    pub members: Vec<GroupMember>,
    pub entries: Vec<GroupEntry>,
}

/// 组/登记方使用聚合行（ffi_usage_views 元组二视图 + ffi_group_usage_view 数组直出）
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GroupUsageAgg {
    pub owner: String,
    pub consumer: String,
    pub proto: String,
    pub target: String,
    pub count: u64,
    pub bytes: u64,
    pub secs: u64,
    pub last_at: u64,
}

// ---------- 节点事件（event_fn 回调 JSON：serde 默认外部标签） ----------

/// NodeEvent 镜像（外部标签：`{"<变体名Pascal>": payload}`；PeerId transparent → 纯字符串）
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub enum NodeEvent {
    PeerConnected(String),
    PeerDisconnected(String),
    StreamInbound { peer: String, proto: String },
    Violation { peer: String, kind: String, count: u32 },
    SessionClosed { peer: String, proto: String, reason: String, bytes_tx: u64, bytes_rx: u64 },
    AddressChanged(Vec<String>),
    PeerVerified(String),
}

// ---------- 块流（ffi_blockstream_job_info → Begin 直出；send 入参同形 minus op） ----------

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Begin {
    /// 恒 "fs-begin"（基座填；send 入参仅 {job_id, path, total_len}）
    pub op: String,
    pub job_id: String,
    pub path: String,
    pub total_len: u64,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    /// 通用：基座样例 → 本地反序列化 → 回序列化 JSON 比对（同形即契约一致）
    fn contract<T: serde::de::DeserializeOwned + Serialize>(sample: &str) -> T {
        let v: Value = serde_json::from_str(sample).expect("基座样例非法");
        let dto: T = serde_json::from_value(v.clone()).expect("本地 DTO 反序列化失败");
        let back = serde_json::to_value(&dto).expect("回序列化失败");
        // 缺失字段口径用集合比较会误伤数组顺序，逐键比对：回序列化结构与样例一致
        assert_eq!(v, back, "回序列化与基座样例形状漂移");
        dto
    }

    /// ffi_status → NodeState（全字段）
    #[test]
    fn node_state_contract() {
        let s = r#"{"peer_id":"12D3KooWX","quic_port":4001,"tcp_port":4002,
            "connections_active":2,"connections_via_relay":1,"sessions_active":3,
            "total_bytes_tx":1024,"total_bytes_rx":2048,"listen_addrs":["/ip4/0.0.0.0/tcp/4002"]}"#;
        let dto: NodeState = contract(s);
        assert_eq!(dto.peer_id, "12D3KooWX");
        assert_eq!(dto.total_bytes_rx, 2048);
    }

    /// peers_snapshot：grant=null（无 skip）、usage/alias/capabilities 三种缺失口径全覆盖
    #[test]
    fn peer_view_contract() {
        let s = r#"[{"short_id":"ab12cd34ef56aa00","peer_id":"12D3KooWX","direction":"out","via_relay":false,
            "sessions":[{"proto":"/peercap/tcp/1.0.0","direction":"out","via_relay":false,"bytes_tx":10,"bytes_rx":20}],
            "grant":"fixed-token","usage":{"as_source":{"count":1,"bytes":2,"secs":3,"last_at":100},
            "as_consumer":{"count":4,"bytes":5,"secs":6,"last_at":200}},
            "grants":[{"proto":"/peercap/cast/1.0.0","target":"*","usage_ttl":7200,"usage_start":1732771200,"share_ttl":86400,"share_expires_at":1732857600}]},
            {"short_id":"bb22dd34ef56aa01","peer_id":"12D3KooWY","direction":"in","via_relay":true,
            "sessions":[],"grant":null}]"#;
        let dto: Vec<PeerView> = contract(s);
        assert_eq!(dto.len(), 2);
        assert_eq!(dto[0].grant.as_deref(), Some("fixed-token"));
        let u = dto[0].usage.as_ref().expect("usage 应在");
        assert_eq!(u.as_consumer.bytes, 5);
        // 对端授权简报（PF v2.0.1）：原样还原；None 字段（share_expires_at 有值时 usage_start 在）
        assert_eq!(dto[0].grants.len(), 1);
        assert_eq!(dto[0].grants[0].usage_ttl, Some(7200));
        assert_eq!(dto[0].grants[0].usage_start, Some(1732771200));
        assert_eq!(dto[0].grants[0].share_expires_at, Some(1732857600));
        assert_eq!(dto[1].grant, None, "null → None");
        assert!(dto[1].usage.is_none() && dto[1].alias.is_none() && dto[1].capabilities.is_empty());
        assert!(dto[1].grants.is_empty(), "旧对端无 grants 字段 → 空集");
    }

    /// token_list：普通凭据（role 缺失、expires_at=0）与组口令（role=admin）两形态
    #[test]
    fn token_record_contract() {
        let s = r#"[{"id":"tk-1a2b","name":"demo","hash":"salt$dead","fixed":false,"expires_at":1700000000,"created_at":1699000000},
            {"id":"group","name":"g","hash":"salt$beef","fixed":true,"expires_at":0,"created_at":1699000000,"role":"admin"}]"#;
        let dto: Vec<TokenRecord> = contract(s);
        assert!(dto[0].role.is_none());
        assert_eq!(dto[1].role, Some(GroupRole::Admin));
        assert_eq!(dto[1].expires_at, 0, "0 = 永久");
        // token_create 包装：record + plaintext
        let c = contract::<TokenCreated>(r#"{"record":{"id":"tk-1a2b","name":"n","hash":"h","fixed":false,"expires_at":0,"created_at":1},"plaintext":"one-shot"}"#);
        assert_eq!(c.plaintext, "one-shot");
    }

    /// allow_entries：TTL 三 Option 全缺失 / 双 TTL 在 / share_expires_at 固化 三形态
    #[test]
    fn allow_entry_contract() {
        let s = r#"[{"peer":"*","proto":"/peercap/tcp/1.0.0","target":"*"},
            {"peer":"12D3KooWX","proto":"/peercap/fs/1.0.0","target":"docs/*","usage_ttl":3600,"share_ttl":7200,"share_expires_at":1700064000}]"#;
        let dto: Vec<AllowEntry> = contract(s);
        assert_eq!(dto[0].target, "*", "default_target 兜底");
        assert!(dto[0].usage_ttl.is_none() && dto[0].share_ttl.is_none() && dto[0].share_expires_at.is_none());
        assert_eq!(dto[1].usage_ttl, Some(3600));
        assert_eq!(dto[1].share_expires_at, Some(1700064000));
    }

    /// usage_views：元组二视图（源端聚合 / 消费端聚合）
    #[test]
    fn usage_views_contract() {
        let s = r#"[[{"owner":"A","consumer":"B","proto":"/peercap/tcp/1.0.0","target":"*","count":3,"bytes":300,"secs":30,"last_at":100}],
            [{"owner":"B","consumer":"A","proto":"/peercap/fs/1.0.0","target":"docs/*","count":1,"bytes":100,"secs":10,"last_at":200}]]"#;
        let dto: (Vec<GroupUsageAgg>, Vec<GroupUsageAgg>) = contract(s);
        assert_eq!(dto.0[0].owner, "A");
        assert_eq!(dto.1[0].consumer, "A");
    }

    /// group_view / local_view / usage_view（手工 json! 与直出两口径）
    #[test]
    fn group_views_contract() {
        let s = r#"{"revision":7,"members":[{"peer_id":"12D3KooWX","short_id":"ab12cd34ef56aa00","role":"member","joined_at":1000}],
            "entries":[{"owner":"12D3KooWZ","proto":"*","target":"/peercap/tcp/1.0.0","usage_ttl_secs":0,"share_ttl_secs":600,"registered_at":1000,"share_expires_at":0}]}"#;
        let dto: GroupView = contract(s);
        assert_eq!(dto.revision, 7);
        assert_eq!(dto.entries[0].share_expires_at, 0, "0 = 永不过期");
        assert_eq!(dto.entries[0].usage_ttl_secs, 0, "0 = 不过期（非 Option）");
        // local_view：g_addr null / 多址
        let l = contract::<LocalSnapshot>(r#"{"revision":0,"g_addr":null,"members":[],"entries":[]}"#);
        assert!(l.g_addr.is_none());
        let l2 = contract::<LocalSnapshot>(r#"{"revision":3,"g_addr":"/ip4/1.2.3.4/tcp/4002/p2p/12D3KooWG","members":[],"entries":[]}"#);
        assert!(l2.g_addr.is_some());
        let u: Vec<GroupUsageAgg> = contract(r#"[{"owner":"A","consumer":"B","proto":"*","target":"*","count":1,"bytes":1,"secs":1,"last_at":1}]"#);
        assert_eq!(u.len(), 1);
    }

    /// NodeEvent 外部标签：7 变体全对拍（newtype 裸值 / 结构体对象）
    #[test]
    fn node_event_contract() {
        for (s, want) in [
            (r#"{"PeerConnected":"12D3KooWX"}"#, 0),
            (r#"{"PeerDisconnected":"12D3KooWX"}"#, 1),
            (r#"{"StreamInbound":{"peer":"12D3KooWX","proto":"/peercap/chat/1.0.0"}}"#, 2),
            (r#"{"Violation":{"peer":"12D3KooWX","kind":"NET-003","count":3}}"#, 3),
            (r#"{"SessionClosed":{"peer":"12D3KooWX","proto":"/peercap/fs/1.0.0","reason":"done","bytes_tx":1,"bytes_rx":2}}"#, 4),
            (r#"{"AddressChanged":["/ip4/0.0.0.0/tcp/4002"]}"#, 5),
            (r#"{"PeerVerified":"12D3KooWX"}"#, 6),
        ] {
            let ev: NodeEvent = serde_json::from_str(s).expect("事件样例反序列化失败");
            let idx = match ev {
                NodeEvent::PeerConnected(_) => 0,
                NodeEvent::PeerDisconnected(_) => 1,
                NodeEvent::StreamInbound { .. } => 2,
                NodeEvent::Violation { count, .. } => { assert_eq!(count, 3); 3 }
                NodeEvent::SessionClosed { bytes_rx, .. } => { assert_eq!(bytes_rx, 2); 4 }
                NodeEvent::AddressChanged(_) => 5,
                NodeEvent::PeerVerified(_) => 6,
            };
            assert_eq!(idx, want, "变体 {s} 解析错位");
            // 回序列化同形（外部标签一致）
            let back = serde_json::to_string(&ev).expect("回序列化失败");
            let a: Value = serde_json::from_str(s).expect("s 非法");
            let b: Value = serde_json::from_str(&back).expect("back 非法");
            assert_eq!(a, b);
        }
    }

    /// known_peers / peer_caps / Begin（job_info）
    #[test]
    fn misc_contracts() {
        let k: KnownPeers = contract(r#"{"12D3KooWX":["/ip4/1.2.3.4/tcp/4002"]}"#);
        assert_eq!(k["12D3KooWX"].len(), 1);
        let c: PeerCaps = contract(r#"["/peercap/tcp/1.0.0","/peercap/fs/1.0.0"]"#);
        assert_eq!(c.len(), 2);
        let b: Begin = contract(r#"{"op":"fs-begin","job_id":"j-1","path":"docs/a.txt","total_len":700656}"#);
        assert_eq!(b.op, "fs-begin");
    }
}
