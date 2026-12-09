//! 绑定注解层（FR-BIND-01）：进程内自起基座节点 + 全局单节点（ADR Option A）。
//!
//! 生命周期：`init()` 一次装配基座节点（缺省 Gate = AuthAllowGate：口令 + allow 准入），
//! 经 C ABI FFI（批次③：fabric path 依赖切换为静态链接 fabric-ffi）创建，句柄存
//! `OnceLock` 后全 API 共享；节点事件由基座事件泵常驻推送（回调 → broadcast 分发）。
//! DTO 手写在本文件；FFI JSON 形状权威 = 基座 ffi/dto.rs（本地镜像 crate::ffi::dto）。

use std::collections::HashSet;
use std::ffi::{c_char, c_void, CString};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use sha2::{Digest, Sha256};

use crate::ffi::{self, dto as fdto};

/// 全局单节点（一个应用进程一个基座节点，ADR Option A；句柄 RAII，Drop = 停机）
static NODE: OnceLock<ffi::handle::NodeHandle> = OnceLock::new();
/// 本机短 id（init 时算一次缓存，避免每次 SHA-256 重算）
static SHORT_ID: OnceLock<String> = OnceLock::new();
/// 全局事件总线（init 装配；subscribe_events 与未来多消费者共用）
static EVENT_BUS: OnceLock<EventBus> = OnceLock::new();
/// data_dir 保存点（init 记录；group_peers.toml 等绑定层自管文件的父目录）
static FABRIC_DIR: OnceLock<PathBuf> = OnceLock::new();
/// 宿主 runtime 句柄（init 时存入；FFI 回调线程不在宿主 reactor 上下文，
/// 各模块在回调里 spawn 读循环任务须经此 Handle）
static RT: OnceLock<tokio::runtime::Handle> = OnceLock::new();

/// 宿主 reactor 上下文 spawn（FFI 回调线程专用；init 前不存在 Handle，直接放弃）
pub(crate) fn spawn_task<F: std::future::Future<Output = ()> + Send + 'static>(fut: F) {
    if let Some(h) = RT.get() {
        let _ = h.spawn(fut);
    }
}

/// init 装配结果（身份面 + 监听端口）
#[derive(Clone)]
pub struct InitInfo {
    /// 完整 PeerId（libp2p 长身份串）
    pub peer_id: String,
    /// 本机设备代码（SHA-256 前 16 hex，UI 展示/连接对端用）
    pub short_id: String,
    pub quic_port: u16,
    pub tcp_port: u16,
}

/// 运行态快照（对应基座 status --json；计数窄化为 u32/u64 保跨端一致）
#[derive(Clone)]
pub struct StatusDto {
    pub peer_id: String,
    pub quic_port: u16,
    pub tcp_port: u16,
    pub connections_active: u32,
    pub connections_via_relay: u32,
    pub sessions_active: u32,
    pub total_bytes_tx: u64,
    pub total_bytes_rx: u64,
    /// 本机监听地址（对端直连用）
    pub listen_addrs: Vec<String>,
}

/// 单会话视图（PeerView.sessions 元）
#[derive(Clone)]
pub struct SessionDto {
    pub proto: String,
    /// out / in
    pub direction: String,
    pub via_relay: bool,
    pub bytes_tx: u64,
    pub bytes_rx: u64,
}

/// 单对端视图（peers 查询面；usage 四元组批次⑥统计页接入时再补）
#[derive(Clone)]
pub struct PeerDto {
    pub short_id: String,
    pub peer_id: String,
    /// out / in
    pub direction: String,
    pub via_relay: bool,
    pub sessions: Vec<SessionDto>,
    /// fixed-token / temp-token；None = 未登记授权
    pub grant: Option<String>,
    /// 对端协议能力集（AUTH 握手双向交换登记，PF v1.7；旧版本对端为空集）
    pub capabilities: Vec<String>,
    /// 对端设备别名（2026-12-03 identify agent_version 交换登记；None = 未广播/旧版本对端）
    pub alias: Option<String>,
}

/// 口令条目视图（token_list/temp_token_rotate 数据源；hash/role 不出绑定层——明文只在签发瞬间存在）
#[derive(Debug, Clone)]
pub struct TokenDto {
    pub id: String,
    pub name: String,
    /// 固定口令（批次③恒 false：用户自设固定口令属演示断层二，v1 首页仅临时口令）
    pub fixed: bool,
    /// 0 = 永久；否则 Unix 秒
    pub expires_at: u64,
    pub created_at: u64,
}

impl From<fdto::TokenRecord> for TokenDto {
    fn from(rec: fdto::TokenRecord) -> Self {
        Self {
            id: rec.id,
            name: rec.name,
            fixed: rec.fixed,
            expires_at: rec.expires_at,
            created_at: rec.created_at,
        }
    }
}

/// 临时口令签发结果（明文仅本次响应可见，重签/重启后不可再取）
#[derive(Debug, Clone)]
pub struct TokenCreated {
    pub token: TokenDto,
    pub plaintext: String,
}

impl From<&fdto::PeerView> for PeerDto {
    fn from(v: &fdto::PeerView) -> Self {
        Self {
            short_id: v.short_id.clone(),
            peer_id: v.peer_id.clone(),
            direction: v.direction.clone(),
            via_relay: v.via_relay,
            sessions: v.sessions.iter().map(session_dto).collect(),
            grant: v.grant.clone(),
            capabilities: v.capabilities.clone(),
            alias: v.alias.clone(),
        }
    }
}

fn session_dto(s: &fdto::SessionView) -> SessionDto {
    SessionDto {
        proto: s.proto.clone(),
        direction: s.direction.clone(),
        via_relay: s.via_relay,
        bytes_tx: s.bytes_tx,
        bytes_rx: s.bytes_rx,
    }
}

/// 基座事件（Dart 映射面，FR-BIND-04 消费面）：七变体与基座 NodeEvent 一一对应。
/// 上下线变体仅携带 peer_id——触发器原则：事件只驱动 Dart 侧重拉快照，不携带状态。
#[derive(Debug, Clone)]
pub enum NodeEventDto {
    PeerConnected {
        peer_id: String,
    },
    PeerDisconnected {
        peer_id: String,
    },
    /// 入站子流（协议名即转换器注册名）
    StreamInbound {
        peer_id: String,
        proto: String,
    },
    /// 协议违规（kind=错误段位，count=累计次数）
    Violation {
        peer_id: String,
        kind: String,
        count: u32,
    },
    /// 会话关闭（reason + 双向字节计量完整上抛，FR-SESS-06 审计口径）
    SessionClosed {
        peer_id: String,
        proto: String,
        reason: String,
        bytes_tx: u64,
        bytes_rx: u64,
    },
    /// 本机地址变化
    AddressChanged {
        addrs: Vec<String>,
    },
    /// AUTH 口令验证完成（PF v1.7：能力交换落账时点，触发上层重拉快照/授权树）
    PeerVerified {
        peer_id: String,
    },
}

impl From<fdto::NodeEvent> for NodeEventDto {
    fn from(ev: fdto::NodeEvent) -> Self {
        match ev {
            fdto::NodeEvent::PeerConnected(p) => Self::PeerConnected { peer_id: p },
            fdto::NodeEvent::PeerDisconnected(p) => Self::PeerDisconnected { peer_id: p },
            fdto::NodeEvent::StreamInbound { peer, proto } => Self::StreamInbound {
                peer_id: peer,
                proto,
            },
            fdto::NodeEvent::Violation { peer, kind, count } => {
                Self::Violation { peer_id: peer, kind, count }
            }
            fdto::NodeEvent::SessionClosed { peer, proto, reason, bytes_tx, bytes_rx } => {
                Self::SessionClosed { peer_id: peer, proto, reason, bytes_tx, bytes_rx }
            }
            fdto::NodeEvent::AddressChanged(addrs) => Self::AddressChanged { addrs },
            fdto::NodeEvent::PeerVerified(p) => Self::PeerVerified { peer_id: p },
        }
    }
}

/// 事件总线（批次②）：节点事件泵单回调 → broadcast 多订阅者分发。
/// lag 容错靠订阅方重拉全量快照兜底（触发器原则），Rust 侧只保证不炸不断流。
#[flutter_rust_bridge::frb(ignore)]
#[derive(Clone)]
pub struct EventBus {
    tx: tokio::sync::broadcast::Sender<fdto::NodeEvent>,
}

impl EventBus {
    pub fn new(capacity: usize) -> Self {
        let (tx, _rx) = tokio::sync::broadcast::channel(capacity);
        Self { tx }
    }

    /// 新开一个订阅者（broadcast 语义：各自独立缓冲，互不影响）
    pub fn subscribe(&self) -> tokio::sync::broadcast::Receiver<fdto::NodeEvent> {
        self.tx.subscribe()
    }

    /// 发布事件（无订阅者时 send 返回 Err，忽略即可）
    pub fn publish(&self, event: fdto::NodeEvent) {
        let _ = self.tx.send(event);
    }
}

fn status_dto(s: fdto::NodeState) -> StatusDto {
    StatusDto {
        peer_id: s.peer_id,
        quic_port: s.quic_port,
        tcp_port: s.tcp_port,
        connections_active: s.connections_active as u32,
        connections_via_relay: s.connections_via_relay as u32,
        sessions_active: s.sessions_active as u32,
        total_bytes_tx: s.total_bytes_tx,
        total_bytes_rx: s.total_bytes_rx,
        listen_addrs: s.listen_addrs,
    }
}

// ---------- FFI 调用辅助 ----------

/// FFI JSON 查询两段式：out=NULL 协商所需字节数 → 分配复调 → DTO 反序列化。
/// 仅限幂等查询——探询本身就是一次真实调用，非幂等动作（签发/撤销/轮换/登记）
/// 会被执行两次且二次结果值可能翻转（bool/Option），缓冲协商随之失配；
/// 动作型一律走 json_call_act。仅限基座纯同步函数；
/// 异步动作（dial/wait/组 client）须包 spawn_blocking（ffi/mod.rs 约束）。
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn json_call<T: serde::de::DeserializeOwned>(
    what: &str,
    mut call: impl FnMut(*mut c_char, usize) -> i32,
) -> anyhow::Result<T> {
    // 两段式协商 + BUF_TOO_SMALL 重试：查询 payload 可能在探容量与取数两次
    // 调用间增长（节点启动期 listen_addrs 落位等时序），-3 按新 need 重探再取。
    // 本函数仅承载纯查询（动作型一律走 json_call_act 单次调用），重试无副作用
    let mut need = call(std::ptr::null_mut(), 0);
    for _ in 0..3 {
        anyhow::ensure!(need > 0, "{what} 缓冲协商失败: rc={need}");
        let mut buf = vec![0u8; need as usize];
        let rc = call(buf.as_mut_ptr().cast(), buf.len());
        if rc == ffi::FFI_ERR_BUF_TOO_SMALL {
            need = call(std::ptr::null_mut(), 0);
            continue;
        }
        ffi::check(rc, what)?;
        // 按首个 NUL 截断（而非固定去尾部 1 字节）：探容量与取数两次调用之间
        // payload 可能收缩（连接抖动期对端清单变化），buf 尾部残留的是旧数据
        // 之外的零填充，truncate(len-1) 会把残留字节当 payload 带入反序列化
        // 报 "trailing characters"；首个 NUL 才是本调用真实 payload 的边界。
        let len = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
        return Ok(serde_json::from_slice(&buf[..len])?);
    }
    anyhow::bail!("{what} 缓冲协商连续 3 次超限（payload 持续增长）")
}

/// 动作型 FFI JSON 调用（单次调用，禁用两段式探询——探询即真实执行动作，
/// 重复执行会使结果值翻转或重复签发，见 json_call 注释）。预分配 4KiB 缓冲，
/// 结果超限以 rc=-3 明确失败（动作型返回值均为小 JSON，无静默截断风险）。
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn json_call_act<T: serde::de::DeserializeOwned>(
    what: &str,
    mut call: impl FnMut(*mut c_char, usize) -> i32,
) -> anyhow::Result<T> {
    const CAP: usize = 4 * 1024;
    let mut buf = vec![0u8; CAP];
    ffi::check(call(buf.as_mut_ptr().cast(), CAP), what)?;
    let len = buf.iter().position(|&b| b == 0).unwrap_or(CAP);
    Ok(serde_json::from_slice(&buf[..len])?)
}

/// serde Value → C 入参字符串（语句内即用即弃，调用方须在同表达式内取 as_ptr）
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn cjson(v: &serde_json::Value) -> anyhow::Result<CString> {
    CString::new(serde_json::to_vec(v)?).map_err(|_| anyhow::anyhow!("入参含 NUL"))
}

/// C 入参字符串（&str 直转）
#[flutter_rust_bridge::frb(ignore)]
pub(crate) fn cstr(s: &str) -> anyhow::Result<CString> {
    CString::new(s).map_err(|_| anyhow::anyhow!("字符串含 NUL: {s}"))
}

/// PeerId → 设备代码（基座 short_id_of 语义本地复刻：sha256(bs58_decode(peer)) 前 8 字节 hex）。
/// 解析失败（非法 PeerId）返回 None，调用方按需回退。（frb ignore：不进 Dart 绑定面，
/// pub 供集成测试双实例拓扑取外部节点短码）
#[flutter_rust_bridge::frb(ignore)]
pub fn short_id_of(peer: &str) -> Option<String> {
    let raw = bs58::decode(peer).into_vec().ok()?;
    let digest = Sha256::digest(&raw);
    Some(digest[..8].iter().map(|b| format!("{b:02x}")).collect())
}

/// 取全局节点裸句柄（未 init 时报错；chat/fs/rc 拨号路径与测试共用）
/// （frb ignore：句柄 u64 可跨 FFI；pub 供集成测试直接操作节点）
#[flutter_rust_bridge::frb(ignore)]
pub fn node() -> anyhow::Result<u64> {
    NODE.get()
        .map(|h| h.raw())
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))
}

/// DHT 查询重发间隔（2026-12-08 NET-001 修复①）：公网 DHT 首查收敛实测可达分钟级，
/// 只发一次会在收敛前空等到窗 —— 周期重发保持查询在网，命中即回流 known_peers
const DHT_REQUERY_EVERY: Duration = Duration::from_millis(2500);

/// 发现驱动（降级链阶段1，2026-12-08；connect / group_join / peer_addr_of 共用）：
/// mDNS 等既有发现源（known_peers）100ms 轮询 + DHT 按需查询周期重发（每 2.5s 一次，
/// key = 设备代码 short_id；基座 GetRecord 命中回流 known_peers），两源并行等至 deadline。
/// 命中返回 (完整 PeerId, 首个拨号地址)；全程未命中返回 None（错误文案与段位由调用方负责）。
async fn discover_peer(
    node: u64,
    short_id: &str,
    deadline: tokio::time::Instant,
) -> anyhow::Result<Option<(String, String)>> {
    let mut last_dht: Option<tokio::time::Instant> = None;
    loop {
        let known: fdto::KnownPeers =
            json_call("ffi_known_peers", |o, c| unsafe { ffi::ffi_known_peers(node, o, c) })?;
        for (pid, addrs) in known {
            if short_id_of(&pid).as_deref() == Some(short_id) {
                if let Some(a) = addrs.first() {
                    return Ok(Some((pid, a.clone())));
                }
            }
        }
        if tokio::time::Instant::now() >= deadline {
            return Ok(None);
        }
        // 到期即重发（首轮 last_dht = None 立即触发；之后每 2.5s 一次直至命中/到期）
        let due = last_dht.map_or(true, |t| t.elapsed() >= DHT_REQUERY_EVERY);
        if due {
            last_dht = Some(tokio::time::Instant::now());
            // DHT 查询发起失败不中断发现（mDNS 仍可能命中；返回码忽略，原因排查走基座日志）
            // 关键：ffi_dht_lookup 内部 block_on 会阻塞当前 tokio worker 线程，
            // 在 FRB async 上下文中直接调用会导致 runtime 线程饥饿（block_on 嵌套）——
            // spawn_blocking 隔离到独立阻塞线程，不占用 runtime worker
            let c = cstr(short_id)?;
            let _ = tokio::task::spawn_blocking(move || unsafe {
                ffi::ffi_dht_lookup(node, c.as_ptr())
            })
            .await;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

/// 按 short_id 反查对端拨号地址（rc_control / 模块拨号共用；对端拨入登记后可达）。
/// 降级链（2026-12-08）：mDNS 轮询 + DHT 按需查询周期重发（NET-001 修复①），全窗口等至 deadline
pub(crate) async fn peer_addr_of(
    node: u64,
    short_id: &str,
    timeout: Duration,
) -> anyhow::Result<String> {
    let deadline = tokio::time::Instant::now() + timeout;
    let (pid, a) = discover_peer(node, short_id, deadline).await?.ok_or_else(|| {
        anyhow::anyhow!(
            "NET-001 未发现设备 {short_id}：对端可能未运行，或两端均无法接入发现网络（局域网广播 / 公共 DHT）。请确认对端在线、网络可访问公网"
        )
    })?;
    Ok(if a.contains("/p2p/") {
        a
    } else {
        format!("{a}/p2p/{pid}")
    })
}

/// 事件泵回调（基座 runtime 线程执行，须快速返回）：JSON 解析 + 总线发布（均同步操作）。
/// ud = init 泄漏的 EventBus 指针（节点进程级永驻，与节点生命周期同长，无需回收）。
unsafe extern "C" fn event_trampoline(ud: *mut c_void, event_json: *const c_char) {
    let Ok(s) = std::ffi::CStr::from_ptr(event_json).to_str() else { return };
    let Ok(ev) = serde_json::from_str::<fdto::NodeEvent>(s) else { return };
    let bus = unsafe { &*(ud as *const EventBus) };
    bus.publish(ev);
}

/// 基座 tracing 日志落盘装配（2026-12-08 NET-001 修复③，消除 FFI 嵌入模式排障盲区）：
/// 基座 serve 模式自带 subscriber，GUI 经 FFI 嵌入时无任何 subscriber → 发现链路日志
/// 全丢（NET-001 复发排障即受制于此）。此处装配全局 fmt 订阅器，按日滚动写应用日志
/// 目录（对齐 Dart logger.dart 口径：macOS ~/Library/Logs/Swallowdesk、Windows
/// %APPDATA%\Swallowdesk\logs、其余平台 data_dir），文件名 fabric-node.log（滚动后缀
/// .YYYY-MM-DD）。默认级别 info + 基座 crate debug（DHT 查询未命中等发现链路关键
/// debug 日志），RUST_LOG 可覆盖；OnceLock 进程级一次，失败静默（日志缺失不阻断主流程）。
/// 测试构建不装配（cargo test 不产生日志文件副作用）。
#[cfg(not(test))]
fn init_base_tracing(data_dir: &Path) {
    static LOG_INIT: OnceLock<()> = OnceLock::new();
    if LOG_INIT.set(()).is_err() {
        return;
    }
    // 目录推导对齐 Dart defaultLogDir()（logger.dart）；HOME/APPDATA 缺失回退 data_dir
    #[cfg(target_os = "macos")]
    let dir = std::env::var("HOME")
        .map(|h| PathBuf::from(h).join("Library").join("Logs").join("Swallowdesk"))
        .unwrap_or_else(|_| data_dir.to_path_buf());
    #[cfg(target_os = "windows")]
    let dir = std::env::var("APPDATA")
        .map(|a| PathBuf::from(a).join("Swallowdesk").join("logs"))
        .unwrap_or_else(|_| data_dir.to_path_buf());
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    let dir = data_dir.to_path_buf();
    if std::fs::create_dir_all(&dir).is_err() {
        return;
    }
    let appender = tracing_appender::rolling::daily(&dir, "fabric-node.log");
    // 非阻塞写（专用线程）避免基座高频事件拖慢 FFI 回调；guard drop 会停写线程，
    // 须进程级存活 → forget 泄漏（与节点生命周期同长）
    let (writer, guard) = tracing_appender::non_blocking(appender);
    std::mem::forget(guard);
    let _ = tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info,fabric_node=debug")),
        )
        .with_writer(writer)
        .with_ansi(false)
        .try_init();
}

/// 初始化基座节点（进程内自起，桌面端标准形态 R3）：data_dir 缺省 `~/.fabric`。
/// alias = 本机设备别名（2026-12-03：identify agent_version 广播给其他设备；
/// 构造期固定，修改后重启生效；空白串按未设置处理）。
pub async fn init(data_dir: Option<String>, alias: Option<String>, mdns: bool) -> anyhow::Result<InitInfo> {
    init_with_ports(data_dir, 4001, 4001, alias, mdns).await
}

/// Rust 内部装配入口（冒烟测试用独立端口避开常驻 serve；FRB 忽略不生成）
#[flutter_rust_bridge::frb(ignore)]
pub async fn init_with_ports(
    data_dir: Option<String>,
    quic_port: u16,
    tcp_port: u16,
    alias: Option<String>,
    mdns: bool,
) -> anyhow::Result<InitInfo> {
    if NODE.get().is_some() {
        anyhow::bail!("基座节点已初始化，禁止重复 init");
    }
    // ABI 断言前置（FR-BIND-08 双保险之二）：声明与静态库漂移在装配前即报错，
    // 而非等首个 FFI 调用行为异常才暴露
    ffi::assert_abi()?;
    let dir: PathBuf = data_dir
        .map(PathBuf::from)
        .unwrap_or_else(|| dirs_fabric_dir());
    std::fs::create_dir_all(&dir)?;
    // 基座日志落盘（NET-001 修复③）：FFI 嵌入模式默认无 subscriber，发现链路排障盲区
    #[cfg(not(test))]
    init_base_tracing(&dir);

    // 凭据/授权/IPC 全部收口 data_dir（与 serve 常驻进程隔离，R3）
    // 设备别名（2026-12-03）：trim 后空白按未设置处理（广播空 agent_version = 无别名）
    let alias = alias.map(|a| a.trim().to_string()).filter(|a| !a.is_empty());
    // cfg = 基座 NodeConfig serde 全字段（可缺省；路径 = 字符串）；
    // 组角色恒开（批次⑤ AC-4）：桌面节点 = 应用内常驻节点，天然承载组管理员
    // （空池仅管理员首条；组口令记录存在 = 已创建，plan R1 核实结论）
    // mDNS 开启：设备代码 id = 唯一对接凭证、不限局域网（requirement §11 2.7）
    let cfg = serde_json::json!({
        "quic_port": quic_port,
        "tcp_port": tcp_port,
        "key_file": dir.join("ed25519.key").display().to_string(),
        "allow_file": dir.join("allow.toml").display().to_string(),
        "ipc_sock": dir.join("ipc.sock").display().to_string(),
        "auth": { "tokens_file": dir.join("tokens.toml").display().to_string() },
        "group": { "enabled": true, "pool_file": dir.join("group_pool.toml").display().to_string() },
        // 加入的组恢复：group_peers.toml → targets（add_credential 内存态重启重建）
        "peers": group_peers_load_from(&dir)
            .into_iter()
            .map(|r| serde_json::json!({"id": r.id, "addr": r.addr, "token": r.token, "name": r.name}))
            .collect::<Vec<_>>(),
        // mDNS 开关（2026-12-08 裁决：降级链入口）：设置页「局域网自动发现」持久化值，
        // Dart init 链透传；缺省开（Dart 未设置时传 true），重启后按持久化值装配
        "mdns": mdns,
        // DHT 显式开（2026-12-08 降级链：跨网段发现走公共 DHT 发布/查询；防基座默认漂移，
        // bootstrap/relay 地址集走基座内置公共列表，settings 覆盖通道属后续批次）
        "dht": true,
        "alias": alias,
        // 跨网段登记点（ticket 05）：rendezvous.toml 单条地址注入（重启生效；
        // 文件缺失/未设置 = 空集，仅 mDNS 发现——与批次③前行为一致）
        "rendezvous": rendezvous_load_from(&dir).into_iter().collect::<Vec<String>>(),
        // relay 中继地址（设置页编辑，重启生效）：relay.toml 单条地址注入。
        // 未设置 = 空集 → 基座回落内置 DEFAULT_RELAY_ADDRS 公共中继列表（用户自定义优先）
        "relay_addrs": relay_load_from(&dir).into_iter().collect::<Vec<String>>(),
    });

    let _ = FABRIC_DIR.set(dir);

    // 接收目录管线（决议 2）：外部已设置（测试/设置页）则保留，否则默认 ~/Downloads/Swallowdesk
    crate::files::init_recv_dir(crate::files::default_recv_dir());

    // gate=None → 基座缺省 AuthAllowGate（口令 + allow 准入语义）；
    // 上层应用转换器注册（plan 批次②步骤3 + 批次④ clip）：chat/fs/rc/cast/clip 绑定包装配进应用注册表
    let registry = ffi::handle::RegistryHandle::wrap(new_registry()?);
    crate::chat::init_state(registry.raw())?;
    crate::clip::init_state(registry.raw())?;
    crate::files::init_state(registry.raw())?;
    crate::cast::init_state(registry.raw())?;
    crate::rc::init_state(registry.raw())?;

    // 事件总线先行装配：node_new 返回后基座事件泵立即可能在别的线程回调
    let _ = RT.set(tokio::runtime::Handle::current());
    let bus = EventBus::new(256);
    let _ = EVENT_BUS.set(bus.clone());
    // ud 携带总线指针：进程级泄漏一次引用计数（节点永驻；事件泵停机后指针不再使用）；
    // 以 usize 跨 spawn_blocking（裸指针 upvar 非 Send，闭包内还原）
    let ud = Arc::into_raw(Arc::new(bus)) as *mut c_void as usize;
    let cfg_c = CString::new(cfg.to_string())?;
    let registry_raw = registry.raw();

    // ffi_node_new 内部 block_on 构造节点 → 禁止 async 上下文直调，包 spawn_blocking；
    // registry 成功被基座消费移除（Drop 兜底再 free = BAD_HANDLE，静默）；失败路径 guard Drop 兜底
    let (rc, node_h) = tokio::task::spawn_blocking(move || {
        let mut h = 0u64;
        let cbs = ffi::NodeCbs { event_fn: Some(event_trampoline) };
        let rc = unsafe { ffi::ffi_node_new(cfg_c.as_ptr(), registry_raw, cbs, ud as *mut c_void, &mut h) };
        (rc, h)
    })
    .await
    .map_err(|e| anyhow::anyhow!("节点装配任务失败: {e}"))?;
    drop(registry); // 成功 = 句柄已消费（BAD_HANDLE 静默）；失败 = 兜底释放注册表
    ffi::check(rc, "ffi_node_new")?;
    let node = ffi::handle::NodeHandle::wrap(node_h);

    let st: fdto::NodeState =
        json_call("ffi_status", |o, c| unsafe { ffi::ffi_status(node.raw(), o, c) })?;
    let short = short_id_of(&st.peer_id).unwrap_or_default();
    let info = InitInfo { peer_id: st.peer_id, short_id: short.clone(), quic_port, tcp_port };

    let _ = NODE.set(node);
    let _ = SHORT_ID.set(short);
    Ok(info)
}

/// `~/.fabric` 缺省目录（基座 NodeConfig::default_fabric_dir 等价：HOME 环境变量）。
/// 跨平台 HOME 缺失时回退当前目录（与原基座行为一致，测试显式传 data_dir 不触达）。
fn dirs_fabric_dir() -> PathBuf {
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".into());
    PathBuf::from(home).join(".fabric")
}

/// 应用注册表创建（内建传输转换器 tcp/udp/uds/serial/socks/mqtt + 应用层 chat/fs/rc/cast/clip + print）。
/// 用 ffi_registry_new_no_cast 注册内建传输转换器（不含 StreamCast——cast 由绑定层自带 hub 注册）。
/// PrintGw（/peercap/print/1.0.0）经 ffi_registry_register_print 注入 CUPS 后端（macOS/Linux）。
fn new_registry() -> anyhow::Result<u64> {
    let mut h = 0u64;
    ffi::check(unsafe { ffi::ffi_registry_new_no_cast(&mut h) }, "ffi_registry_new_no_cast")?;
    // PrintGw 注册（macOS/Linux：CUPS 后端注入；Windows 桩返回 BAD_ARGS 静默跳过）
    let rc = unsafe { ffi::ffi_registry_register_print(h) };
    if rc != 0 && rc != -2 {
        // 非 BAD_ARGS 的错误（如重名注册）需上报；BAD_ARGS（Windows 桩）静默跳过
        ffi::check(rc, "ffi_registry_register_print")?;
    }
    Ok(h)
}

/// 事件流（批次②步骤1，AC-6）：订阅全局事件总线，经 FRB 流推给 Dart。
/// 每次调用独立订阅；lag 时跳过错失消息（Dart 侧订阅后立即拉全量快照兜底，
/// 触发器原则）；转发桥形状聚合至 util::spawn_forward（sink 关闭即退出）。
pub fn subscribe_events(
    sink: crate::frb_generated::StreamSink<NodeEventDto>,
) -> anyhow::Result<()> {
    let bus = EVENT_BUS
        .get()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))?;
    let rx = bus.subscribe();
    crate::util::spawn_forward(rx, move |ev| sink.add(NodeEventDto::from(ev)).is_ok());
    Ok(())
}

/// 本机设备代码（SHA-256 前 16 hex；未 init 返回空串）
pub fn short_id() -> String {
    SHORT_ID.get().cloned().unwrap_or_default()
}

/// 本机完整 PeerId（未 init 返回空串）
pub fn peer_id() -> String {
    status().map(|s| s.peer_id).unwrap_or_default()
}

/// 运行态快照（status 面板数据源）
pub fn status() -> anyhow::Result<StatusDto> {
    let node = node()?;
    let st: fdto::NodeState =
        json_call("ffi_status", |o, c| unsafe { ffi::ffi_status(node, o, c) })?;
    Ok(status_dto(st))
}

/// 对端连接视图（传输页设备列表数据源）。只保留已通过口令验证（grant = Some）
/// 的设备：基座快照含 DHT/rendezvous 网格建立的数百个陌生对端（未 AUTH），
/// 直接透出会导致 UI 列表闪烁抖动，且可被误点击触发无效拨号（口令验证超时）。
pub fn peers() -> anyhow::Result<Vec<PeerDto>> {
    let node = node()?;
    let views: Vec<fdto::PeerView> =
        json_call("ffi_peers_snapshot", |o, c| unsafe { ffi::ffi_peers_snapshot(node, o, c) })?;
    Ok(views.iter().filter(|p| p.grant.is_some()).map(PeerDto::from).collect())
}

/// 轮换临时口令（批次③步骤1，首页「刷新口令」与启动签发共用）：
/// 撤销全部旧临时口令 + 签发新口令。已准入设备（allow 登记）不受影响；
/// 新设备须凭新口令 AUTH。明文仅本次返回（TokenStore 只存 hash）。
pub fn temp_token_rotate(name: String, expires_secs: u32) -> anyhow::Result<TokenCreated> {
    let node = node()?;
    for old in token_list()?.iter().filter(|t| !t.fixed) {
        let args = cjson(&serde_json::json!({ "id": old.id }))?;
        let ok: bool = json_call_act("ffi_token_revoke", |o, c| unsafe {
            ffi::ffi_token_revoke(node, args.as_ptr(), o, c)
        })?;
        let _ = ok;
    }
    let args = cjson(&serde_json::json!({ "name": name, "ttl_secs": expires_secs }))?;
    let created: fdto::TokenCreated = json_call_act("ffi_token_create", |o, c| unsafe {
        ffi::ffi_token_create(node, args.as_ptr(), o, c)
    })?;
    Ok(TokenCreated { token: created.record.into(), plaintext: created.plaintext })
}

/// 口令条目清单（不含哈希与明文）
pub fn token_list() -> anyhow::Result<Vec<TokenDto>> {
    let node = node()?;
    let recs: Vec<fdto::TokenRecord> =
        json_call("ffi_token_list", |o, c| unsafe { ffi::ffi_token_list(node, o, c) })?;
    Ok(recs.into_iter().map(TokenDto::from).collect())
}

/// 撤销口令（撤销不存在 id 返回 false）
pub fn token_revoke(id: String) -> anyhow::Result<bool> {
    let node = node()?;
    let args = cjson(&serde_json::json!({ "id": id }))?;
    json_call_act("ffi_token_revoke", |o, c| unsafe {
        ffi::ffi_token_revoke(node, args.as_ptr(), o, c)
    })
}

/// 设置/轮换设备固定口令（2026-12-03 首页「固定口令」基座能力）：用户自设明文，
/// 覆盖既有设备固定口令（临时口令/组口令不受影响），永久有效；明文不落盘不回显。
pub fn token_fixed_set(name: String, plaintext: String) -> anyhow::Result<TokenDto> {
    let node = node()?;
    let args = cjson(&serde_json::json!({ "name": name, "plaintext": plaintext }))?;
    let rec: fdto::TokenRecord = json_call_act("ffi_token_fixed_set", |o, c| unsafe {
        ffi::ffi_token_fixed_set(node, args.as_ptr(), o, c)
    })?;
    Ok(rec.into())
}

/// 凭设备代码 + 对端口令发起 AUTH 连接（批次③步骤2 / spec AC-2；v1 发现驱动口径）。
///
/// 一步式：mDNS 发现等待（known_peers 中 short_id 命中即得对端地址；2026-12-01 用户
/// 决策移除地址输入——设备代码 id 为唯一对接凭证、不限局域网，requirement §11 2.7；
/// v1 实现同网段 mDNS 发现，跨网段 rendezvous 属后续批次）→ 登记出站凭据（short_id
/// 索引）→ dial（FFI spawn_blocking，内部 block_on）→ 等待 AUTH 验证。出站验证由
/// 基座自动发起（ConnectionEstablished → run_auth_client，凭据按对端短 id 命中才发起）。
/// 断连事实走事件总线订阅（口令错时对端验证失败快速断连，Connected 可能一闪而过，
/// 轮询 peer_state 会错过瞬态——auth_flow TC-F-AUTH-02 同口径）。
/// 错误段位：AUTH-001 = 口令被拒（对端验证失败断连）；NET-001 = 未发现（mDNS+DHT 发现
/// 全程未命中；报错后后台发现保活最长 5 分钟，命中自动补连，NET-001 修复②）或口令
/// 验证超时；NET-002 = 已发现但建连失败（2026-12-08 降级链口径）。
/// 对端不可达 / 超时。成功返回对端完整 PeerId（recents 记录与联调断言用）。
pub async fn connect(short_id: String, token: String, timeout_secs: u32) -> anyhow::Result<String> {
    let node = node()?;
    let bus = EVENT_BUS
        .get()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))?;

    // 阶段 1：发现窗口固定 30s（2026-12-08 NET-001 修复①）——原 min(30s, 总窗×60%) 在
    // 15s 总窗下仅 9s，公网 DHT 首查收敛（实测分钟级）必然早退；周期重发见 discover_peer。
    // short_id 是 PeerId 单向哈希无法反推，DHT record 以 short_id 直接索引（发布侧同口径）
    const DISCOVER_WINDOW: Duration = Duration::from_secs(30);
    let discover_deadline = tokio::time::Instant::now() + DISCOVER_WINDOW;
    let found = match discover_peer(node, &short_id, discover_deadline).await? {
        Some(f) => f,
        None => {
            // NET-001 修复②：前台报错但发现不停——拉起后台任务（最长 5 分钟，per 设备去重），
            // 命中后自动补凭据拨号并完成验证；PeerConnected 事件经既有事件桥驱动 UI 恢复
            // 「已连接」，无需用户重新点连接
            spawn_bg_discovery(node, short_id.clone(), token.clone());
            anyhow::bail!(
                "NET-001 未发现设备 {short_id}：对端可能未运行，或两端均无法接入发现网络（局域网广播 / 公共 DHT）。应用将在后台持续发现（最长 5 分钟），命中后自动连接。请确认对端在线、网络可访问公网"
            );
        }
    };
    let (peer, addr) = found;

    // 阶段 2：登记凭据 + 拨号 + 等待 AUTH 验证（验证窗 = timeout_secs，发现窗之外独立计）
    let deadline = tokio::time::Instant::now() + Duration::from_secs(timeout_secs as u64);
    let full_addr = if addr.contains("/p2p/") {
        addr
    } else {
        format!("{addr}/p2p/{peer}")
    };
    let cred = cjson(&serde_json::json!({
        "short_id": short_id, "addr": full_addr, "token": token, "name": "swallowdesk",
    }))?;
    ffi::check(unsafe { ffi::ffi_add_credential(node, cred.as_ptr()) }, "ffi_add_credential")?;
    // 事件订阅先于 dial：对端验证失败快速断连事件可能先于 dial 返回触发，
    // 滞后订阅会漏事件（错失 AUTH-001 快速失败，退化成等满超时）
    let mut rx = bus.subscribe();
    let mut saw_connected = false;
    // dial/wait_connected 内部 block_on → spawn_blocking（超时计入总 deadline 口径）
    let addr_c = cstr(&full_addr)?;
    let ms = timeout_secs as u64 * 1000;
    let rc = tokio::task::spawn_blocking(move || unsafe {
        ffi::ffi_dial(node, addr_c.as_ptr(), ms)
    })
    .await
    .map_err(|e| anyhow::anyhow!("NET-001 拨号任务失败: {e}"))?;
    ffi::check(rc, "ffi_dial").map_err(|e| anyhow::anyhow!("NET-001 拨号失败: {e}"))?;

    loop {
        let peer_c = cstr(&peer)?;
        if unsafe { ffi::ffi_is_verified(node, peer_c.as_ptr()) } == 1 {
            return Ok(peer);
        }
        // 事件驱动断连事实 + 50ms 轮询兜底（Lagged 漏事件时仍能凭超时退出）
        tokio::select! {
            ev = rx.recv() => match ev {
                Ok(fdto::NodeEvent::PeerConnected(p)) if p == peer => saw_connected = true,
                Ok(fdto::NodeEvent::PeerDisconnected(p)) if p == peer => anyhow::bail!(
                    "AUTH-001 口令验证未通过，对端断开了连接（口令错误或凭据失效）"
                ),
                _ => {}
            },
            _ = tokio::time::sleep(Duration::from_millis(50)) => {
                if tokio::time::Instant::now() >= deadline {
                    if saw_connected {
                        anyhow::bail!("NET-001 口令验证等待超时（对端未完成准入）");
                    }
                    // 降级链阶段4 耗尽（2026-12-08）：发现已命中，dial/打洞/中继全败
                    anyhow::bail!(
                        "NET-002 已发现设备 {short_id} 但连接失败：直连与 NAT 打洞均未成功，中继不可用。请检查防火墙或网络限制"
                    );
                }
            }
        }
    }
}

/// NET-001 后台发现去重集（2026-12-08 修复②）：同一设备同时只保活一个后台任务，
/// 前台重复报错不叠加任务
static BG_DISCOVERY: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();

/// 后台发现窗（修复②）：5 分钟覆盖公网 DHT 首查收敛实测（分钟级），期间 discover_peer
/// 持续周期重发 DHT 查询
const BG_DISCOVERY_WINDOW: Duration = Duration::from_secs(300);

/// NET-001 修复②（2026-12-08）：前台报「未发现」后保活后台发现——沿用 discover_peer
/// （mDNS 轮询 + DHT 周期重发）直到命中或窗口耗尽；命中后补凭据拨号 + 验证
/// （connect 阶段 2 同构）。spawn 即返回不阻塞错误上报；成败均清去重集（窗口耗尽后
/// 用户再次 connect 可重新拉起）。UI 无需感知本任务：PeerConnected 事件经既有事件桥
/// 触发 UI 重拉快照（触发器原则），自动恢复「已连接」。
fn spawn_bg_discovery(node: u64, short_id: String, token: String) {
    let set = BG_DISCOVERY.get_or_init(|| Mutex::new(HashSet::new()));
    // insert 返回 false = 该设备已有后台任务在跑 → 不叠加
    if !set.lock().map(|mut s| s.insert(short_id.clone())).unwrap_or(false) {
        return;
    }
    tokio::spawn(async move {
        let deadline = tokio::time::Instant::now() + BG_DISCOVERY_WINDOW;
        let r = match discover_peer(node, &short_id, deadline).await {
            Ok(Some((peer, addr))) => {
                bg_dial_and_verify(node, &peer, &addr, &short_id, &token).await
            }
            // 窗口耗尽未命中：静默结束（绑定层无日志面；用户重试 connect 会再次拉起）
            Ok(None) => Ok(()),
            Err(e) => Err(e),
        };
        // 失败静默：自动重连失败循环打扰不可取，留待用户下次 connect 重拉
        if let Err(e) = r {
            let _ = e;
        }
        // 成败均清去重集
        if let Some(s) = BG_DISCOVERY.get() {
            if let Ok(mut s) = s.lock() {
                s.remove(&short_id);
            }
        }
    });
}

/// 后台命中后的补连（connect 阶段 2 同构）：登记凭据 → dial（15s）→ is_verified 轮询（15s）
async fn bg_dial_and_verify(
    node: u64,
    peer: &str,
    addr: &str,
    short_id: &str,
    token: &str,
) -> anyhow::Result<()> {
    let full_addr = if addr.contains("/p2p/") {
        addr.to_string()
    } else {
        format!("{addr}/p2p/{peer}")
    };
    let cred = cjson(&serde_json::json!({
        "short_id": short_id, "addr": full_addr, "token": token, "name": "swallowdesk",
    }))?;
    ffi::check(unsafe { ffi::ffi_add_credential(node, cred.as_ptr()) }, "ffi_add_credential")?;
    // dial/wait 内部 block_on → spawn_blocking（15s 拨号窗，与 UI connect 口径一致）
    let addr_c = cstr(&full_addr)?;
    let rc = tokio::task::spawn_blocking(move || unsafe {
        ffi::ffi_dial(node, addr_c.as_ptr(), 15_000)
    })
    .await
    .map_err(|e| anyhow::anyhow!("后台拨号任务失败: {e}"))?;
    ffi::check(rc, "ffi_dial").map_err(|e| anyhow::anyhow!("后台拨号失败: {e}"))?;
    // 验证等待：is_verified 200ms 轮询（无需事件订阅——失败仅静默，无需快速失败语义）
    let peer_c = cstr(peer)?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
    loop {
        if unsafe { ffi::ffi_is_verified(node, peer_c.as_ptr()) } == 1 {
            return Ok(());
        }
        if tokio::time::Instant::now() >= deadline {
            anyhow::bail!("后台拨号后口令验证等待超时");
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
}

// ===== 设备页绑定面（批次④ AC-3）：allow 树映射 + 动作 =====

/// 设备页源端树节点：proto×target 分组 + 每对端子行（AllowEntry 双 TTL 直传，剩余由展示层换算）
#[derive(Clone)]
pub struct ShareDto {
    pub proto: String,
    pub target: String,
    /// 共享到期 Unix 秒；None = 不过期（组内取最早非空，保守展示）
    pub share_expires_at: Option<u64>,
    /// 组内最早到期条目的共享有效期秒（与 share_expires_at 配对计算剩余进度；None = 不过期）
    pub share_ttl: Option<u64>,
    pub children: Vec<ShareChildDto>,
}

/// 源端子行：一个对端在我方 (proto, target) 共享上的一条授权
#[derive(Clone)]
pub struct ShareChildDto {
    /// 完整 PeerId（续期/回收动作参数）
    pub peer_id: String,
    /// 设备代码（快照解析；离线对端回退 sha 派生）
    pub short_id: String,
    /// 使用有效期（秒，自首用起）；None = 未设置
    pub usage_ttl: Option<u64>,
    /// 该端首用墙钟 Unix 秒（首用表读面；None = 未首用，倒计时未起算）
    pub usage_start: Option<u64>,
    /// 该端对我方资源的累计使用次数（peer_summary as_source，按端聚合口径）
    pub used: u64,
}

/// 设备页消费端树节点：我连接的设备 → 该端资源在本端的记账事实
#[derive(Clone)]
pub struct GrantDto {
    pub peer_id: String,
    pub short_id: String,
    /// fixed-token / temp-token；None = 未登记授权
    pub grant: Option<String>,
    pub children: Vec<GrantChildDto>,
}

/// 消费端子行：按 proto 聚合的本端用量（跨 target 求和）+ 对端授权简报 TTL 摘要
#[derive(Clone)]
pub struct GrantChildDto {
    pub proto: String,
    /// 本端使用该端资源的次数
    pub used: u64,
    /// 最近一次使用（Unix 秒）
    pub last_at: u64,
    /// 对端授权使用有效期（秒，自首用起；None = 对端未广播/未设置——空态兜底）
    pub usage_ttl: Option<u64>,
    /// 我方在对端条目上的首用墙钟 Unix 秒（None = 未首用或对端未广播）
    pub usage_start: Option<u64>,
    /// 对端授权固化到期 Unix 秒（None = 不过期或对端未广播）
    pub share_expires_at: Option<u64>,
}

/// usage_ttl 透传映射：0 = 不过期/未设置（7.4 口径）→ None（DTO 直出不过滤，
/// 基座历史条目可含 0 值；None = 未设置的展示语义由本层收口）
fn usage_ttl_opt(v: Option<u64>) -> Option<u64> {
    v.filter(|&s| s > 0)
}

/// 源端树映射纯函数：分组 + 子行解析 + 通配扩展 + 记账事实 + 首用墙钟归位。
/// - 分组键 = (proto, target)，保持登记序；组内到期取最早非空（保守展示），
///   share_ttl 取该最早到期条目的值（与到期配对计算剩余进度）；
/// - 通配条目（peer="*"，组授权）扩展为快照内全部对端；
/// - 离线对端 short_id 回退 sha 派生；被用次数接快照 as_source 四元组；
/// - 首用墙钟按 (子行对端, 条目身份三元组) 精确归位（通配条目首用按实际对端记账）。
#[flutter_rust_bridge::frb(ignore)]
pub fn shares_tree(
    entries: &[fdto::AllowEntry],
    peers: &[fdto::PeerView],
    starts: &[fdto::UsageStartRow],
) -> Vec<ShareDto> {
    // used 事实源 = 快照 PeerView.usage.as_source（PeerDto 窄化不带 usage，此处以视图对账）
    let src_used = |peer_id: &str| -> u64 {
        peers
            .iter()
            .find(|v| v.peer_id == peer_id)
            .and_then(|v| v.usage.as_ref())
            .map(|u| u.as_source.count)
            .unwrap_or(0)
    };
    // 首用墙钟读面归位：键 = (消费端 PeerId, 条目 peer/proto/target 三元组)
    let start_of = |child_peer: &str, e: &fdto::AllowEntry| -> Option<u64> {
        starts
            .iter()
            .find(|r| {
                r.peer == child_peer
                    && r.entry_peer == e.peer
                    && r.proto == e.proto
                    && r.target == e.target
            })
            .map(|r| r.first_used)
    };
    let pdtos: Vec<PeerDto> = peers.iter().map(PeerDto::from).collect();
    // 分组阶段：保持登记序建组，组内到期取最早非空（(到期, 有效期) 配对取最早到期条目）
    let mut groups: Vec<ShareDto> = Vec::new();
    for e in entries {
        match groups
            .iter_mut()
            .find(|g| g.proto == e.proto && g.target == e.target)
        {
            Some(g) => {
                if let Some(exp) = e.share_expires_at {
                    let replace = match g.share_expires_at {
                        None => true,
                        Some(cur) => exp < cur,
                    };
                    if replace {
                        g.share_expires_at = Some(exp);
                        g.share_ttl = e.share_ttl;
                    }
                }
            }
            None => groups.push(ShareDto {
                proto: e.proto.clone(),
                target: e.target.clone(),
                share_expires_at: e.share_expires_at,
                share_ttl: e.share_ttl.filter(|_| e.share_expires_at.is_some()),
                children: Vec::new(),
            }),
        }
    }
    // 子行装配阶段：具体条目逐端一行；通配条目扩展为快照全部对端
    for e in entries {
        let group = groups
            .iter_mut()
            .find(|g| g.proto == e.proto && g.target == e.target)
            .expect("分组阶段已建组");
        if e.peer == "*" {
            for p in peers {
                group.children.push(ShareChildDto {
                    peer_id: p.peer_id.clone(),
                    short_id: p.short_id.clone(),
                    usage_ttl: usage_ttl_opt(e.usage_ttl),
                    usage_start: start_of(&p.peer_id, e),
                    used: src_used(&p.peer_id),
                });
            }
        } else if !group.children.iter().any(|c| c.peer_id == e.peer) {
            group.children.push(ShareChildDto {
                peer_id: e.peer.clone(),
                short_id: short_of(&e.peer, &pdtos),
                usage_ttl: usage_ttl_opt(e.usage_ttl),
                usage_start: start_of(&e.peer, e),
                used: src_used(&e.peer),
            });
        }
    }
    groups
}

/// 消费端树映射纯函数：列全部连接的对端（in/out 均列——反向拨入的共享端同样需要动作入口）；
/// 子行 = 对端协议能力驱动（AUTH 握手双向交换，PF v1.7）+ 本端记账事实 merge + 授权简报 TTL
/// （PF v2.0.1 grant_brief 交换登记）：
/// 能力行缺省 used=0/last_at=0（真实事实非造数据——修复"首次使用前无记账即无入口"死锁）；
/// 记账有但能力无（旧版本对端无 capabilities 上报）→ 回退记账行（向后兼容）；
/// 简报无命中行 → TTL 三 None 空态兜底（旧对端/无授权不造数据）。
#[flutter_rust_bridge::frb(ignore)]
pub fn grants_tree(
    peers: &[fdto::PeerView],
    consumer_usage: &[fdto::GroupUsageAgg],
) -> Vec<GrantDto> {
    peers
        .iter()
        .map(|p| {
            let mut children: Vec<GrantChildDto> = Vec::new();
            // 能力行：对端 AUTH 上报的注册协议集（used=0 = 尚未使用的事实）
            for proto in &p.capabilities {
                if children.iter().any(|c| c.proto == *proto) {
                    continue;
                }
                let (usage_ttl, usage_start, share_expires_at) = brief_summary(&p.grants, proto);
                children.push(GrantChildDto {
                    proto: proto.clone(),
                    used: 0,
                    last_at: 0,
                    usage_ttl,
                    usage_start,
                    share_expires_at,
                });
            }
            // 记账 merge：used 求和 / last_at 取最近；无能力行的记账为旧对端回退路径
            for a in consumer_usage.iter().filter(|a| a.owner == p.peer_id) {
                match children.iter_mut().find(|c| c.proto == a.proto) {
                    Some(c) => {
                        c.used += a.count;
                        c.last_at = c.last_at.max(a.last_at);
                    }
                    None => {
                        let (usage_ttl, usage_start, share_expires_at) =
                            brief_summary(&p.grants, &a.proto);
                        children.push(GrantChildDto {
                            proto: a.proto.clone(),
                            used: a.count,
                            last_at: a.last_at,
                            usage_ttl,
                            usage_start,
                            share_expires_at,
                        });
                    }
                }
            }
            children.sort_by(|x, y| x.proto.cmp(&y.proto));
            GrantDto {
                peer_id: p.peer_id.clone(),
                short_id: p.short_id.clone(),
                grant: p.grant.clone(),
                children,
            }
        })
        .collect()
}

/// 对端授权简报 → 单协议行 TTL 摘要（PF v2.0.1 grant_brief 消费面）：
/// 命中行 = proto 精确或 "*" 通配；usage 摘要取"最早到期"的已首用行（剩余最小者），
/// 全未首用则回退首个带 usage_ttl 的行（倒计时未起算语义）；共享到期取最早非空。
/// 无命中行 → 三 None（空态兜底，不造数据）。
fn brief_summary(
    brief: &[fdto::GrantBriefDto],
    proto: &str,
) -> (Option<u64>, Option<u64>, Option<u64>) {
    let hit = |b: &fdto::GrantBriefDto| b.proto == proto || b.proto == "*";
    let pick = brief
        .iter()
        .filter(|b| hit(b) && b.usage_ttl.is_some() && b.usage_start.is_some())
        .min_by_key(|b| b.usage_start.unwrap_or(0) + b.usage_ttl.unwrap_or(0))
        .or_else(|| brief.iter().find(|b| hit(b) && b.usage_ttl.is_some()));
    let usage_ttl = pick.and_then(|b| usage_ttl_opt(b.usage_ttl));
    let usage_start = pick.and_then(|b| b.usage_start);
    let share_expires_at = brief
        .iter()
        .filter(|b| hit(b))
        .filter_map(|b| b.share_expires_at)
        .min();
    (usage_ttl, usage_start, share_expires_at)
}

/// 对端 short id：快照直取；非快照对端走 sha 派生；解析失败（非法 PeerId，
/// 运行态条目均为真实 PeerId，仅 CLI 手输异常触达）回退原串前 16 位作展示占位
fn short_of(peer: &str, peers: &[PeerDto]) -> String {
    peers
        .iter()
        .find(|p| p.peer_id == peer)
        .map(|p| p.short_id.clone())
        .or_else(|| short_id_of(peer))
        .unwrap_or_else(|| peer.chars().take(16).collect())
}

/// 源端树（设备页「我的设备」tab）：allow.toml 重读后映射（CLI 直写文件即时可见）
pub async fn allow_entries() -> anyhow::Result<Vec<ShareDto>> {
    let node = node()?;
    let entries: Vec<fdto::AllowEntry> =
        json_call("ffi_allow_entries", |o, c| unsafe { ffi::ffi_allow_entries(node, o, c) })?;
    // 首用墙钟读面（PF v2.0.1 TTL 显示面查询数据源）
    let starts: Vec<fdto::UsageStartRow> = json_call("ffi_allow_usage_starts", |o, c| unsafe {
        ffi::ffi_allow_usage_starts(node, o, c)
    })?;
    let views: Vec<fdto::PeerView> =
        json_call("ffi_peers_snapshot", |o, c| unsafe { ffi::ffi_peers_snapshot(node, o, c) })?;
    // used 事实源 = 快照 PeerView.usage.as_source（shares_tree 直接对账，无回填）
    Ok(shares_tree(&entries, &views, &starts))
}

/// 消费端树（设备页「连接设备」tab）：快照 out 方向对端 + 本端消费记账视图。
/// 与 peers() 同口径只保留 grant = Some 的已验证设备（网格陌生对端不进树）。
pub async fn grants() -> anyhow::Result<Vec<GrantDto>> {
    let node = node()?;
    let views: Vec<fdto::PeerView> =
        json_call("ffi_peers_snapshot", |o, c| unsafe { ffi::ffi_peers_snapshot(node, o, c) })?;
    let verified: Vec<fdto::PeerView> = views.into_iter().filter(|p| p.grant.is_some()).collect();
    let (_, consumer) = usage_views_of(node)?;
    Ok(grants_tree(&verified, &consumer))
}

/// usage 双视图（源端聚合[], 消费端聚合[]）
fn usage_views_of(node: u64) -> anyhow::Result<(Vec<fdto::GroupUsageAgg>, Vec<fdto::GroupUsageAgg>)> {
    json_call("ffi_usage_views", |o, c| unsafe { ffi::ffi_usage_views(node, o, c) })
}

/// 添加权限：peer×proto×target + 双 TTL（秒；0 = 不过期不设置），与 CLI allow add 同落盘路径
pub async fn allow_add(
    peer_id: String,
    proto: String,
    target: String,
    usage_ttl_secs: u64,
    share_ttl_secs: u64,
) -> anyhow::Result<()> {
    let node = node()?;
    let args = cjson(&serde_json::json!({
        "peer": peer_id, "proto": proto, "target": target,
        "usage_ttl_secs": usage_ttl_secs, "share_ttl_secs": share_ttl_secs,
    }))?;
    ffi::check(unsafe { ffi::ffi_allow_add(node, args.as_ptr()) }, "ffi_allow_add")
        .map_err(|e| anyhow::anyhow!("AUTH-002 allow 登记失败: {e}"))
}

/// 续期：重置该消费端匹配条目的使用墙钟（0 命中 = 无匹配条目）
pub async fn allow_renew(peer_id: String, proto: String, target: String) -> anyhow::Result<()> {
    let node = node()?;
    let args = cjson(&serde_json::json!({ "peer": peer_id, "proto": proto, "target": target }))?;
    let n: u64 = json_call_act("ffi_allow_renew", |o, c| unsafe {
        ffi::ffi_allow_renew(node, args.as_ptr(), o, c)
    })?;
    if n == 0 {
        anyhow::bail!("AUTH-002 无匹配 allow 条目，续期未执行");
    }
    Ok(())
}

/// 回收：精确匹配移除；peer_id="*" 时同组跨端下线（设备页一级行回收）
pub async fn allow_revoke(peer_id: String, proto: String, target: String) -> anyhow::Result<()> {
    let node = node()?;
    let args = cjson(&serde_json::json!({ "peer": peer_id, "proto": proto, "target": target }))?;
    let n: u64 = json_call_act("ffi_allow_revoke", |o, c| unsafe {
        ffi::ffi_allow_revoke(node, args.as_ptr(), o, c)
    })?;
    if n == 0 {
        anyhow::bail!("AUTH-002 无匹配 allow 条目，回收未执行");
    }
    Ok(())
}

// ===== 统计域（批次⑥ AC-5）：四元组双视图（FR-STAT-03/04） =====
//
// 记账事实 = GroupUsageAgg{owner,consumer,proto,target} × 四元组{count,bytes,secs,last_at}；
// 统计页展示口径 = proto 维度跨 target 求和（count/bytes/secs 可加，last_at 取 max），
// UI 特化字段（页数/文件数）无基座承载适配为四元组（R4 不造数据）。

/// 四元组（FR-STAT-03 最小集：次数/字节/时长/最近一次）
#[derive(Clone)]
pub struct UsageQuadDto {
    pub count: u64,
    pub bytes: u64,
    /// 累计时长（秒）
    pub secs: u64,
    /// 最近一次使用（Unix 秒）
    pub last_at: u64,
}

/// 单对端双向用量汇总（usage_peer_summary）
#[derive(Clone)]
pub struct PeerUsageDto {
    /// 源端视角：本机开放给该端的资源被用量
    pub as_source: UsageQuadDto,
    /// 消费端视角：本机使用该端资源的用量
    pub as_consumer: UsageQuadDto,
}

/// 源端统计——单权限（proto 聚合）行（「我的统计」占比表 + 谁在使用明细卡）
#[derive(Clone)]
pub struct OutStatDto {
    pub proto: String,
    /// 使用设备数（distinct consumer）
    pub peers: u32,
    pub count: u64,
    pub bytes: u64,
    pub secs: u64,
    pub last_at: u64,
    /// 谁在使用明细（consumer 维度四元组）
    pub users: Vec<UsageUserDto>,
}

/// 源端明细行：一个消费端在该权限上的用量
#[derive(Clone)]
pub struct UsageUserDto {
    pub peer_id: String,
    pub short_id: String,
    pub count: u64,
    pub bytes: u64,
    pub secs: u64,
    pub last_at: u64,
}

/// 消费端统计——单设备（owner 聚合）卡（「使用统计」按设备聚合）
#[derive(Clone)]
pub struct UseStatDto {
    pub peer_id: String,
    pub short_id: String,
    pub count: u64,
    pub bytes: u64,
    pub secs: u64,
    pub last_at: u64,
    /// 按权限（proto 聚合）行
    pub rows: Vec<UseRowDto>,
}

/// 消费端行：本端使用某权限的用量
#[derive(Clone)]
pub struct UseRowDto {
    pub proto: String,
    pub count: u64,
    pub bytes: u64,
    pub secs: u64,
    pub last_at: u64,
}

/// 源端统计树映射纯函数：proto 维度建组（跨 target 求和、last_at 取 max）→
/// consumer 维度「谁在使用」明细（次数降序 + 短 id 快照解析）。proto 字典序稳定输出。
#[flutter_rust_bridge::frb(ignore)]
pub fn out_stats_tree(source: &[fdto::GroupUsageAgg], peers: &[PeerDto]) -> Vec<OutStatDto> {
    // 阶段 1：proto 建组 + 四元组求和
    let mut out: Vec<OutStatDto> = Vec::new();
    for a in source {
        match out.iter_mut().find(|o| o.proto == a.proto) {
            Some(o) => {
                o.count += a.count;
                o.bytes += a.bytes;
                o.secs += a.secs;
                o.last_at = o.last_at.max(a.last_at);
            }
            None => out.push(OutStatDto {
                proto: a.proto.clone(),
                peers: 0,
                count: a.count,
                bytes: a.bytes,
                secs: a.secs,
                last_at: a.last_at,
                users: Vec::new(),
            }),
        }
    }
    // 阶段 2：同 proto 下 consumer 明细（跨 target 再求和）+ 次数降序
    for o in &mut out {
        let mut users: Vec<UsageUserDto> = Vec::new();
        for a in source.iter().filter(|a| a.proto == o.proto) {
            match users.iter_mut().find(|u| u.peer_id == a.consumer) {
                Some(u) => {
                    u.count += a.count;
                    u.bytes += a.bytes;
                    u.secs += a.secs;
                    u.last_at = u.last_at.max(a.last_at);
                }
                None => users.push(UsageUserDto {
                    peer_id: a.consumer.clone(),
                    short_id: short_of(&a.consumer, peers),
                    count: a.count,
                    bytes: a.bytes,
                    secs: a.secs,
                    last_at: a.last_at,
                }),
            }
        }
        users.sort_by(|x, y| y.count.cmp(&x.count).then(x.peer_id.cmp(&y.peer_id)));
        o.peers = users.len() as u32;
        o.users = users;
    }
    out.sort_by(|x, y| x.proto.cmp(&y.proto));
    out
}

/// 消费端统计树映射纯函数：owner 维度建卡（四元组求和）→ proto 维度行
/// （跨 target 求和）；行/卡按次数降序。
#[flutter_rust_bridge::frb(ignore)]
pub fn use_stats_tree(consumer: &[fdto::GroupUsageAgg], peers: &[PeerDto]) -> Vec<UseStatDto> {
    // 阶段 1：owner 建卡 + 四元组求和
    let mut out: Vec<UseStatDto> = Vec::new();
    for a in consumer {
        match out.iter_mut().find(|s| s.peer_id == a.owner) {
            Some(s) => {
                s.count += a.count;
                s.bytes += a.bytes;
                s.secs += a.secs;
                s.last_at = s.last_at.max(a.last_at);
            }
            None => out.push(UseStatDto {
                peer_id: a.owner.clone(),
                short_id: short_of(&a.owner, peers),
                count: a.count,
                bytes: a.bytes,
                secs: a.secs,
                last_at: a.last_at,
                rows: Vec::new(),
            }),
        }
    }
    // 阶段 2：卡内 proto 行（跨 target 求和）+ 次数降序
    for s in &mut out {
        let mut rows: Vec<UseRowDto> = Vec::new();
        for a in consumer.iter().filter(|a| a.owner == s.peer_id) {
            match rows.iter_mut().find(|r| r.proto == a.proto) {
                Some(r) => {
                    r.count += a.count;
                    r.bytes += a.bytes;
                    r.secs += a.secs;
                    r.last_at = r.last_at.max(a.last_at);
                }
                None => rows.push(UseRowDto {
                    proto: a.proto.clone(),
                    count: a.count,
                    bytes: a.bytes,
                    secs: a.secs,
                    last_at: a.last_at,
                }),
            }
        }
        rows.sort_by(|x, y| y.count.cmp(&x.count).then(x.proto.cmp(&y.proto)));
        s.rows = rows;
    }
    out.sort_by(|x, y| y.count.cmp(&x.count).then(x.peer_id.cmp(&y.peer_id)));
    out
}

/// UsageQuad → DTO 转换
fn quad_dto(q: &fdto::UsageQuad) -> UsageQuadDto {
    UsageQuadDto { count: q.count, bytes: q.bytes, secs: q.secs, last_at: q.last_at }
}

/// 源端统计视图（统计页「我的统计」AC-5）：我开通出去的权限被用量
pub async fn usage_out_stats() -> anyhow::Result<Vec<OutStatDto>> {
    let node = node()?;
    let (source, _) = usage_views_of(node)?;
    let peers = peers()?;
    Ok(out_stats_tree(&source, &peers))
}

/// 消费端统计视图（统计页「使用统计」AC-5）：我使用别人的用量（按设备聚合）
pub async fn usage_use_stats() -> anyhow::Result<Vec<UseStatDto>> {
    let node = node()?;
    let (_, consumer) = usage_views_of(node)?;
    let peers = peers()?;
    Ok(use_stats_tree(&consumer, &peers))
}

/// 单对端双向用量汇总（源端视角 as_source / 消费端视角 as_consumer，四元组×2）
pub async fn usage_peer_summary(peer_id: String) -> anyhow::Result<PeerUsageDto> {
    let node = node()?;
    let args = cjson(&serde_json::json!({ "peer": peer_id }))?;
    let s: fdto::PeerUsageSummary = json_call("ffi_usage_peer_summary", |o, c| unsafe {
        ffi::ffi_usage_peer_summary(node, args.as_ptr(), o, c)
    })?;
    Ok(PeerUsageDto {
        as_source: quad_dto(&s.as_source),
        as_consumer: quad_dto(&s.as_consumer),
    })
}

// ===== 分组域（批次⑤ AC-4）：G 面权威视图 + 成员面快照/动作 =====
//
// 组承载（plan R1 核实结论）：组角色 = NodeConfig.group.enabled（节点构造时定型），
// 桌面节点 init 恒以 G 角色起（空池仅管理员首条；组口令记录存在 = 已创建）；
// 「创建分组」= 签发组口令（固定 id "group"，明文一次性）+ 组 id = 本端短 id；
// 成员动作走 FFI 组协议 client（group_snapshot/register/revoke_remote/leave，
// 内部 block_on → 一律 spawn_blocking），需与 G 已认证连接。

/// 加入的组条目（data_dir/group_peers.toml，[[peer]] 同 fabric.toml 格式；
/// add_credential 仅内存 upsert → init 重载 targets + 成员动作定位 G 地址/口令）
#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
struct GroupPeerRec {
    /// 组 id = G 短 id
    id: String,
    /// G multiaddr（含 /p2p/ 段）
    addr: String,
    /// 组口令明文（本端持有端只存明文，同 [[peer]] 口径）
    token: String,
    name: String,
}

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Default, serde::Serialize, serde::Deserialize)]
struct GroupPeerFile {
    peer: Vec<GroupPeerRec>,
}

/// 读取加入的组条目（显式 dir 版：init 装配期用）
#[flutter_rust_bridge::frb(ignore)]
fn group_peers_load_from(dir: &std::path::Path) -> Vec<GroupPeerRec> {
    std::fs::read_to_string(dir.join("group_peers.toml"))
        .ok()
        .and_then(|raw| toml::from_str::<GroupPeerFile>(&raw).ok())
        .map(|f| f.peer)
        .unwrap_or_default()
}

/// 读取加入的组条目（运行期；文件缺失/损坏 = 空清单，不阻断其余组域功能）
fn group_peers_load() -> Vec<GroupPeerRec> {
    FABRIC_DIR
        .get()
        .map(|d| group_peers_load_from(d))
        .unwrap_or_default()
}

/// 单条地址配置文件（rendezvous.toml / relay.toml 共用骨架）：addr = "…" 或缺省
#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Default, serde::Serialize, serde::Deserialize)]
struct SingleAddrFile {
    addr: Option<String>,
}

/// 读取单条地址配置（rendezvous/relay load_from 共用骨架）：
/// 文件缺失/损坏/空白 = None
#[flutter_rust_bridge::frb(ignore)]
fn single_addr_load_from(dir: &std::path::Path, filename: &str) -> Option<String> {
    std::fs::read_to_string(dir.join(filename))
        .ok()
        .and_then(|raw| toml::from_str::<SingleAddrFile>(&raw).ok())
        .and_then(|f| f.addr)
        .filter(|a| !a.trim().is_empty())
}

/// 保存单条地址配置（rendezvous/relay set 共用骨架）：
/// 校验由调用方提供（validate 闭包）；空串 = 清除；落盘 0600；重启生效
fn single_addr_set(
    filename: &str,
    addr: String,
    validate: impl Fn(&str) -> anyhow::Result<()>,
) -> anyhow::Result<()> {
    let dir = FABRIC_DIR
        .get()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))?;
    let a = addr.trim().to_string();
    if !a.is_empty() {
        validate(&a)?;
    }
    write_self_cfg(
        &dir.join(filename),
        &toml::to_string_pretty(&SingleAddrFile { addr: (!a.is_empty()).then_some(a) })?,
    )
}

/// 查询单条地址配置（rendezvous/relay get 共用骨架）：
/// 基座未初始化 = Err；文件缺失/空 = ""
fn single_addr_get(filename: &str) -> anyhow::Result<String> {
    let dir = FABRIC_DIR
        .get()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))?;
    Ok(single_addr_load_from(dir, filename).unwrap_or_default())
}

/// 绑定层自管配置落盘（group_peers.toml / rendezvous.toml 共用；unix 0600 收紧，
/// 与 tokens.toml / fabric.toml 明文口径一致；Windows 无 mode 语义，由用户 profile
/// 目录保护）
fn write_self_cfg(path: &std::path::Path, content: &str) -> anyhow::Result<()> {
    std::fs::write(path, content)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    }
    Ok(())
}

/// 写回加入的组条目（unix 0600，与 tokens.toml / fabric.toml 明文口径一致）
fn group_peers_save(recs: &[GroupPeerRec]) -> anyhow::Result<()> {
    let dir = FABRIC_DIR
        .get()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))?;
    write_self_cfg(
        &dir.join("group_peers.toml"),
        &toml::to_string_pretty(&GroupPeerFile { peer: recs.to_vec() })?,
    )
}

// ---------- rendezvous 服务器地址（ticket 05：设置页编辑，重启生效口径） ----------
//
// 生效口径固定为「重启生效」：基座 rendezvous client 注册面在 Swarm 构造期 + runtime
// 启动拨号时按 NodeConfig.rendezvous 定型（runtime.rs L175 拨号 / re_register 续租），
// 运行期热更新需重拨号+重注册机制，v1 不做。持久化 = data_dir/rendezvous.toml（绑定层
// 自管，与 group_peers.toml 同模式），init_with_ports 装配期读入 cfg JSON。

/// 读取登记点地址（显式 dir 版：init 装配期用；文件缺失/损坏/空 = None）
#[flutter_rust_bridge::frb(ignore)]
fn rendezvous_load_from(dir: &std::path::Path) -> Option<String> {
    single_addr_load_from(dir, "rendezvous.toml")
}

/// 地址格式校验（与基座 parse_rendezvous_addr 同源口径：multiaddr 或 host:port）：
/// - host:port：host 非空 + 端口 1..65535 数字（基座按 /ip4 或 /dns4 + /tcp 拼接拨号）
/// - multiaddr：结构终判在基座（解析失败仅 warn 拨号跳过），绑定包预检防呆——
///   须携带 /p2p/<PeerId> 段（extract_peer_id 失败 = 仅拨号不登记，跨网段发现失效）
fn rendezvous_addr_validate(addr: &str) -> anyhow::Result<()> {
    anyhow::ensure!(!addr.is_empty() && !addr.chars().any(char::is_whitespace), "地址不能为空或含空白");
    if addr.starts_with('/') {
        anyhow::ensure!(
            addr.contains("/p2p/") && !addr.ends_with("/p2p"),
            "multiaddr 须携带 /p2p/<PeerId> 段（登记点注册需要服务器 PeerId）"
        );
    } else {
        let (host, port) = addr
            .rsplit_once(':')
            .ok_or_else(|| anyhow::anyhow!("地址须为 host:port 或 multiaddr 形态"))?;
        anyhow::ensure!(!host.is_empty(), "host 不能为空");
        let p: u16 = port
            .parse()
            .map_err(|_| anyhow::anyhow!("端口须为 1-65535 数字"))?;
        anyhow::ensure!(p > 0, "端口须为 1-65535");
    }
    Ok(())
}

/// 查询登记点地址（设置页展示；"" = 未设置）
pub fn get_rendezvous_addr() -> anyhow::Result<String> {
    single_addr_get("rendezvous.toml")
}

/// 保存登记点地址（校验失败 Err 带 UI 可示提示；空串 = 清除；落盘后重启生效）
pub fn set_rendezvous_addr(addr: String) -> anyhow::Result<()> {
    single_addr_set("rendezvous.toml", addr, rendezvous_addr_validate)
}

// ---------- relay 中继地址（设置页编辑，重启生效口径） ----------
//
// 生效口径同 rendezvous：基座 relay 兜底在 runtime.rs 事件循环中按 NodeConfig.relay_addrs
// 定型（relay_addrs_or_default() 取值），运行期热更新需重启。持久化 = data_dir/relay.toml
// （绑定层自管，与 rendezvous.toml 同模式），init_with_ports 装配期读入 cfg JSON。
// 用户未配置时（relay.toml 缺失/空）= 空集 → 基座回落内置 DEFAULT_RELAY_ADDRS 公共中继列表。

/// 读取 relay 中继地址（显式 dir 版：init 装配期用；文件缺失/损坏/空 = None → 走内置公共列表）
#[flutter_rust_bridge::frb(ignore)]
fn relay_load_from(dir: &std::path::Path) -> Option<String> {
    single_addr_load_from(dir, "relay.toml")
}

/// relay 地址格式校验（multiaddr 形态，须含 /p2p/<PeerId> 段）：
/// 与 rendezvous_addr_validate 不同——relay 必须是完整 multiaddr（含 /p2p 段），
/// 不接受 host:port 简写（circuit relay 拨号需 relay 节点的 PeerId 构造 /p2p-circuit 地址）
fn relay_addr_validate(addr: &str) -> anyhow::Result<()> {
    anyhow::ensure!(!addr.is_empty() && !addr.chars().any(char::is_whitespace), "地址不能为空或含空白");
    anyhow::ensure!(
        addr.starts_with('/'),
        "relay 地址须为 multiaddr 形态（如 /ip4/1.2.3.4/udp/4001/quic-v1/p2p/12D3KooW...）"
    );
    anyhow::ensure!(
        addr.contains("/p2p/") && !addr.ends_with("/p2p"),
        "relay 地址须携带 /p2p/<PeerId> 段（circuit relay 拨号需 relay 节点 PeerId）"
    );
    anyhow::ensure!(
        !addr.contains("/p2p-circuit"),
        "relay 地址不应含 /p2p-circuit 段（该段由基座拨号时自动拼接，请填写 relay 节点本体地址）"
    );
    Ok(())
}

/// 查询 relay 中继地址（设置页展示；"" = 未设置，使用内置公共中继列表）
pub fn get_relay_addr() -> anyhow::Result<String> {
    single_addr_get("relay.toml")
}

/// 保存 relay 中继地址（校验失败 Err 带 UI 可示提示；空串 = 清除→回落内置公共列表；落盘后重启生效）
pub fn set_relay_addr(addr: String) -> anyhow::Result<()> {
    single_addr_set("relay.toml", addr, relay_addr_validate)
}

/// 应用数据目录（绑定层自管持久文件父目录；语音录音输出 voice-out/ 子目录）
pub fn get_data_dir() -> anyhow::Result<String> {
    FABRIC_DIR
        .get()
        .map(|d| d.to_string_lossy().to_string())
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))
}

/// 基座绑定层版本串（ffi_version 直读，形如 fabric-ffi vX.Y.Z abi=N；关于对话框展示）
pub fn get_bind_version() -> anyhow::Result<String> {
    crate::ffi::version()
}

/// 组成员视图（成员表条目；基座无名字概念，展示层用短 id）
#[derive(Clone)]
pub struct GroupMemberDto {
    pub peer_id: String,
    pub short_id: String,
    /// admin / member
    pub role: String,
    /// 加入时间（Unix 秒）
    pub joined_at: u64,
}

/// 组权限池条目视图（owner×proto×target×双有效期）
#[derive(Clone)]
pub struct GroupEntryDto {
    /// 登记方完整 PeerId（== 本端 peer_id 即「我共享的」）
    pub owner: String,
    /// 登记方短 id（展示）
    pub owner_short: String,
    pub proto: String,
    pub target: String,
    /// 使用有效期秒（0 = 不过期，7.4 口径）
    pub usage_ttl_secs: u64,
    /// 共享有效期秒（0 = 不过期）
    pub share_ttl_secs: u64,
    /// 登记时间（Unix 秒）
    pub registered_at: u64,
    /// 共享到期 Unix 秒（0 = 不过期，GroupEntry 原口径）
    pub share_expires_at: u64,
}

/// 组视图（G 面权威视图 / 成员面快照统一形态；组名基座无承载，展示层用组 id）
#[derive(Clone)]
pub struct GroupViewDto {
    /// 组 id = G 节点短 id
    pub id: String,
    /// 本端在组内角色：admin / member
    pub role: String,
    pub revision: u64,
    pub members: Vec<GroupMemberDto>,
    pub entries: Vec<GroupEntryDto>,
}

/// 成员表映射（G 面与成员面共用；角色位 → admin/member 字符串）
#[flutter_rust_bridge::frb(ignore)]
pub fn group_members_dto(members: &[fdto::GroupMember]) -> Vec<GroupMemberDto> {
    members
        .iter()
        .map(|m| GroupMemberDto {
            peer_id: m.peer_id.clone(),
            short_id: m.short_id.clone(),
            role: match m.role {
                fdto::GroupRole::Admin => "admin".into(),
                fdto::GroupRole::Member => "member".into(),
            },
            joined_at: m.joined_at,
        })
        .collect()
}

/// 池条目映射（owner 短 id 经快照/sha 派生；「我共享的」由展示层比对 owner == peer_id()）
#[flutter_rust_bridge::frb(ignore)]
pub fn group_entries_dto(entries: &[fdto::GroupEntry], peers: &[PeerDto]) -> Vec<GroupEntryDto> {
    entries
        .iter()
        .map(|e| GroupEntryDto {
            owner: e.owner.clone(),
            owner_short: short_of(&e.owner, peers),
            proto: e.proto.clone(),
            target: e.target.clone(),
            usage_ttl_secs: e.usage_ttl_secs,
            share_ttl_secs: e.share_ttl_secs,
            registered_at: e.registered_at,
            share_expires_at: e.share_expires_at,
        })
        .collect()
}

/// multiaddr /p2p/ 段解析（身份载体段；组地址必须含身份段）
#[flutter_rust_bridge::frb(ignore)]
pub fn peer_id_of_addr(addr: &str) -> anyhow::Result<String> {
    if !addr.contains("/p2p/") {
        anyhow::bail!("GROUP-001 地址缺少 /p2p/ 身份段: {addr}");
    }
    let seg = addr.rsplit("/p2p/").next().unwrap_or_default();
    if seg.is_empty() || seg.contains('/') {
        anyhow::bail!("GROUP-001 地址 /p2p/ 段非法: {addr}");
    }
    Ok(seg.to_string())
}

/// 「创建分组」判定：组口令记录存在（cli issue_group_token 同口径）
pub fn group_created() -> anyhow::Result<bool> {
    let node = node()?;
    let m = cstr("group_created")?;
    let args = cstr("{}")?;
    json_call("ffi_call_json", |o, c| unsafe {
        ffi::ffi_call_json(node, m.as_ptr(), args.as_ptr(), o, c)
    })
}

/// 创建分组（签发组口令，明文一次性；已创建报错——轮换走 group_rotate）
pub fn group_create() -> anyhow::Result<TokenCreated> {
    let node = node()?;
    let m = cstr("group_token_issue")?;
    let args = cstr("{}")?;
    let created: fdto::TokenCreated = json_call_act("ffi_call_json", |o, c| unsafe {
        ffi::ffi_call_json(node, m.as_ptr(), args.as_ptr(), o, c)
    })
    .map_err(|e| anyhow::anyhow!("GROUP-001 {e}"))?;
    Ok(TokenCreated { token: created.record.into(), plaintext: created.plaintext })
}

/// 组口令轮换（管理员；新明文一次性；基座断开全部成员连接并复位组认证态，4.7.2）
pub fn group_rotate() -> anyhow::Result<TokenCreated> {
    let node = node()?;
    let plain: String = json_call_act("ffi_group_rotate", |o, c| unsafe {
        ffi::ffi_group_rotate(node, o, c)
    })
    .map_err(|e| anyhow::anyhow!("GROUP-003 {e}"))?;
    let rec = token_list()?
        .into_iter()
        .find(|t| t.id == "group")
        .ok_or_else(|| anyhow::anyhow!("GROUP-003 轮换后组口令记录缺失"))?;
    Ok(TokenCreated { token: rec, plaintext: plain })
}

/// 我的组视图（G 面权威视图；未创建组 = 仅管理员首条 + 空池，UI 以 group_created 决定展示）
pub fn group_my_view() -> anyhow::Result<GroupViewDto> {
    let node = node()?;
    let view: fdto::GroupView =
        json_call("ffi_group_view", |o, c| unsafe { ffi::ffi_group_view(node, o, c) })?;
    let peers = peers()?;
    Ok(GroupViewDto {
        id: short_id(),
        role: "admin".into(),
        revision: view.revision,
        members: group_members_dto(&view.members),
        entries: group_entries_dto(&view.entries, &peers),
    })
}

/// 成员动作前置：确保与 G 已认证连接（已认证短路；重复拨号属正常竞态，Err 忽略）
async fn ensure_member_conn(node: u64, g_addr: &str, timeout_secs: u64) -> anyhow::Result<()> {
    let pid = peer_id_of_addr(g_addr)?;
    let pid_c = cstr(&pid)?;
    if unsafe { ffi::ffi_is_verified(node, pid_c.as_ptr()) } == 1 {
        return Ok(());
    }
    // dial Err 忽略（重复拨号竞态属正常）；wait_verified 同步断言认证态
    let addr = g_addr.to_string();
    tokio::task::spawn_blocking(move || unsafe {
        let a = CString::new(addr).ok()?;
        let rc = ffi::ffi_dial(node, a.as_ptr(), 0);
        if rc == 0 { None } else { Some(rc) }
    })
    .await
    .map_err(|e| anyhow::anyhow!("dial 任务失败: {e}"))?;
    let a = CString::new(g_addr).map_err(|_| anyhow::anyhow!("地址含 NUL"))?;
    let rc = tokio::task::spawn_blocking(move || unsafe {
        ffi::ffi_wait_verified(node, a.as_ptr(), timeout_secs * 1000)
    })
    .await
    .map_err(|e| anyhow::anyhow!("wait_verified 任务失败: {e}"))?;
    ffi::check(rc, "ffi_wait_verified")
        .map_err(|e| anyhow::anyhow!("GROUP-001 与组管理员认证未完成（对端离线或口令失效）: {e}"))
}

/// 成员面快照拉取（需与 G 已认证；G 离线 → Err 透传由调用方决定展示）
async fn member_snapshot(node: u64, g_addr: &str) -> anyhow::Result<GroupViewDto> {
    let pid = peer_id_of_addr(g_addr)?;
    let a = CString::new(g_addr).map_err(|_| anyhow::anyhow!("地址含 NUL"))?;
    let snap: fdto::GroupView = tokio::task::spawn_blocking(move || {
        json_call::<fdto::GroupView>("ffi_group_snapshot", |o, c| unsafe {
            ffi::ffi_group_snapshot(node, a.as_ptr(), 0, o, c)
        })
    })
    .await
    .map_err(|e| anyhow::anyhow!("组快照任务失败: {e}"))??;
    let peers = peers()?;
    Ok(GroupViewDto {
        id: short_id_of(&pid).unwrap_or_default(),
        role: "member".into(),
        revision: snap.revision,
        members: group_members_dto(&snap.members),
        entries: group_entries_dto(&snap.entries, &peers),
    })
}

/// 入组（成员面）：凭组口令 + G 地址 → AUTH 通过自动入组（4.7.3）→ 快照。
/// addr 为空走发现驱动（connect 阶段1 同款：组短 id 反查 known_peers，UI 凭组 id 入组）；
/// 显式地址直拨（双实例联调）。成功后条目落盘 group_peers.toml（重启重连）。
pub async fn group_join(
    group_id: String,
    addr: String,
    token: String,
    timeout_secs: u32,
) -> anyhow::Result<GroupViewDto> {
    let node = node()?;
    let addr = if addr.is_empty() {
        // 发现窗口 = min(30s, 总窗×60%)（2026-12-08 降级链与 connect 同口径：mDNS + DHT 查询）
        let discover_deadline = tokio::time::Instant::now()
            + (Duration::from_secs(timeout_secs as u64) * 60 / 100).min(Duration::from_secs(30));
        let found = discover_peer(node, &group_id, discover_deadline).await?.ok_or_else(|| {
            anyhow::anyhow!(
                "NET-001 未发现组 {group_id}：G 节点可能未运行，或两端均无法接入发现网络（局域网广播 / 公共 DHT）"
            )
        })?;
        let (peer, a) = found;
        if a.contains("/p2p/") { a } else { format!("{a}/p2p/{peer}") }
    } else {
        addr
    };
    let pid = peer_id_of_addr(&addr)?;
    let g_short = short_id_of(&pid)
        .ok_or_else(|| anyhow::anyhow!("GROUP-001 组地址身份解析失败"))?;
    let cred =
        cjson(&serde_json::json!({ "short_id": g_short, "addr": addr, "token": token, "name": "group" }))?;
    ffi::check(unsafe { ffi::ffi_add_credential(node, cred.as_ptr()) }, "ffi_add_credential")?;
    let addr_c = cstr(&addr)?;
    let ms = timeout_secs as u64 * 1000;
    let rc = tokio::task::spawn_blocking(move || unsafe {
        ffi::ffi_dial(node, addr_c.as_ptr(), ms)
    })
    .await
    .map_err(|e| anyhow::anyhow!("GROUP-001 拨号任务失败: {e}"))?;
    ffi::check(rc, "ffi_dial").map_err(|e| anyhow::anyhow!("GROUP-001 拨号失败: {e}"))?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(timeout_secs as u64);
    while tokio::time::Instant::now() < deadline {
        let pid_c = cstr(&pid)?;
        if unsafe { ffi::ffi_is_verified(node, pid_c.as_ptr()) } == 1 {
            let mut recs = group_peers_load();
            let rec = GroupPeerRec { id: g_short, addr: addr.clone(), token, name: "group".into() };
            match recs.iter_mut().find(|r| r.id == rec.id) {
                Some(r) => *r = rec,
                None => recs.push(rec),
            }
            group_peers_save(&recs)?;
            return member_snapshot(node, &addr).await;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    anyhow::bail!("GROUP-001 入组认证未完成（口令错误或对端离线）")
}

/// 加入的组视图清单：每条目惰性重连后实时拉快照（G 不可达 → None，R4 不造数据）
pub async fn group_joined_views() -> anyhow::Result<Vec<(String, Option<GroupViewDto>)>> {
    let node = node()?;
    let recs = group_peers_load();
    let mut futs = Vec::with_capacity(recs.len());
    for rec in recs {
        futs.push(tokio::spawn(async move {
            let view = match ensure_member_conn(node, &rec.addr, 5).await {
                Ok(()) => member_snapshot(node, &rec.addr).await.ok(),
                Err(_) => None,
            };
            (rec.id, view)
        }));
    }
    let mut out = Vec::with_capacity(futs.len());
    for f in futs {
        out.push(f.await.map_err(|e| anyhow::anyhow!("组视图任务失败: {e}"))?);
    }
    Ok(out)
}

/// 组池登记（自己的组 = G 本机权威动作；加入的组 = 成员面 group_register 自报 owner）。
/// 双 TTL 秒（0 = 不过期，7.4 口径）；同 owner×proto×target 幂等覆盖（revision 递增）
pub async fn group_grant(
    group_id: String,
    proto: String,
    target: String,
    usage_ttl_secs: u64,
    share_ttl_secs: u64,
) -> anyhow::Result<u64> {
    let node = node()?;
    if group_id == short_id() {
        let args = cjson(&serde_json::json!({
            "proto": proto, "target": target,
            "usage_ttl_secs": usage_ttl_secs, "share_ttl_secs": share_ttl_secs,
        }))?;
        return json_call_act::<u64>("ffi_group_grant", |o, c| unsafe {
            ffi::ffi_group_grant(node, args.as_ptr(), o, c)
        })
        .map_err(|e| anyhow::anyhow!("GROUP-002 组池登记失败: {e}"));
    }
    let rec = group_peers_load()
        .into_iter()
        .find(|r| r.id == group_id)
        .ok_or_else(|| anyhow::anyhow!("GROUP-002 未加入该组: {group_id}"))?;
    ensure_member_conn(node, &rec.addr, 10).await?;
    let addr = rec.addr;
    let rev = tokio::task::spawn_blocking(move || {
        let (a, p, t) = (
            CString::new(addr).map_err(|_| anyhow::anyhow!("地址含 NUL"))?,
            CString::new(proto).map_err(|_| anyhow::anyhow!("proto 含 NUL"))?,
            CString::new(target).map_err(|_| anyhow::anyhow!("target 含 NUL"))?,
        );
        let mut rev = 0u64;
        let rc = unsafe {
            ffi::ffi_group_register(node, a.as_ptr(), p.as_ptr(), t.as_ptr(), usage_ttl_secs, share_ttl_secs, 0, &mut rev)
        };
        ffi::check(rc, "ffi_group_register").map(|_| rev)
    })
    .await
    .map_err(|e| anyhow::anyhow!("组池登记任务失败: {e}"))?
    .map_err(|e| anyhow::anyhow!("GROUP-002 组池登记失败: {e}"))?;
    Ok(rev)
}

/// 组池撤销（自己的组 = G 本机动作；加入的组 = 成员面 group_revoke；条目不存在返回 None）
pub async fn group_revoke(group_id: String, proto: String, target: String) -> anyhow::Result<Option<u64>> {
    let node = node()?;
    if group_id == short_id() {
        let args = cjson(&serde_json::json!({ "proto": proto, "target": target }))?;
        return json_call_act::<Option<u64>>("ffi_group_revoke", |o, c| unsafe {
            ffi::ffi_group_revoke(node, args.as_ptr(), o, c)
        })
        .map_err(|e| anyhow::anyhow!("GROUP-002 组池撤销失败: {e}"));
    }
    let rec = group_peers_load()
        .into_iter()
        .find(|r| r.id == group_id)
        .ok_or_else(|| anyhow::anyhow!("GROUP-002 未加入该组: {group_id}"))?;
    ensure_member_conn(node, &rec.addr, 10).await?;
    let addr = rec.addr;
    let rev = tokio::task::spawn_blocking(move || {
        let (a, p, t) = (
            CString::new(addr).map_err(|_| anyhow::anyhow!("地址含 NUL"))?,
            CString::new(proto).map_err(|_| anyhow::anyhow!("proto 含 NUL"))?,
            CString::new(target).map_err(|_| anyhow::anyhow!("target 含 NUL"))?,
        );
        let mut rev = 0u64;
        let rc = unsafe { ffi::ffi_group_revoke_remote(node, a.as_ptr(), p.as_ptr(), t.as_ptr(), 0, &mut rev) };
        ffi::check(rc, "ffi_group_revoke_remote").map(|_| rev)
    })
    .await
    .map_err(|e| anyhow::anyhow!("组池撤销任务失败: {e}"))?
    .map_err(|e| anyhow::anyhow!("GROUP-002 组池撤销失败: {e}"))?;
    Ok(Some(rev))
}

/// 退出分组（成员面；管理员不可退出——基座 Leave 对 G 自身拒绝）。
/// 成功后删除本地条目（重启不再恢复该组）
pub async fn group_leave(group_id: String) -> anyhow::Result<u64> {
    let node = node()?;
    let rec = group_peers_load()
        .into_iter()
        .find(|r| r.id == group_id)
        .ok_or_else(|| anyhow::anyhow!("GROUP-001 未加入该组: {group_id}"))?;
    ensure_member_conn(node, &rec.addr, 10).await?;
    let addr = rec.addr;
    let rev = tokio::task::spawn_blocking(move || {
        let a = CString::new(addr).map_err(|_| anyhow::anyhow!("地址含 NUL"))?;
        let mut rev = 0u64;
        let rc = unsafe { ffi::ffi_group_leave(node, a.as_ptr(), 0, &mut rev) };
        ffi::check(rc, "ffi_group_leave").map(|_| rev)
    })
    .await
    .map_err(|e| anyhow::anyhow!("退出分组任务失败: {e}"))?
    .map_err(|e| anyhow::anyhow!("GROUP-001 退出分组失败: {e}"))?;
    let recs: Vec<GroupPeerRec> = group_peers_load().into_iter().filter(|r| r.id != group_id).collect();
    group_peers_save(&recs)?;
    Ok(rev)
}

/// 移除成员（管理员，自己的组；条目整批回收 + 断开其连接，4.7.4）
pub fn group_remove_member(group_id: String, target_short_id: String) -> anyhow::Result<Option<u64>> {
    let node = node()?;
    if group_id != short_id() {
        anyhow::bail!("GROUP-001 仅组管理员（自己的组）可移除成员");
    }
    let args = cjson(&serde_json::json!({ "short_id": target_short_id }))?;
    json_call_act::<Option<u64>>("ffi_group_remove_member", |o, c| unsafe {
        ffi::ffi_group_remove_member(node, args.as_ptr(), o, c)
    })
    .map_err(|e| anyhow::anyhow!("GROUP-001 移除成员失败: {e}"))
}

// ===== 设备页树映射纯函数测试（ticket 03 权限 TTL 显示面） =====

#[cfg(test)]
mod tests {
    use super::*;

    const P_A: &str = "12D3KooWPeerAAAA";
    const P_B: &str = "12D3KooWPeerBBBB";

    /// PeerView 样例（usage.as_source.count 驱动 shares_tree used 事实源）
    fn view(peer_id: &str, used: u64, grants: Vec<fdto::GrantBriefDto>) -> fdto::PeerView {
        fdto::PeerView {
            short_id: short_id_of(peer_id).unwrap_or_default(),
            peer_id: peer_id.into(),
            direction: "out".into(),
            via_relay: false,
            sessions: vec![],
            grant: Some("fixed-token".into()),
            usage: Some(fdto::PeerUsageSummary {
                as_source: fdto::UsageQuad { count: used, ..Default::default() },
                as_consumer: Default::default(),
            }),
            capabilities: vec![],
            grants,
            alias: None,
        }
    }

    /// allow 条目样例（TTL 缺省 None）
    fn entry(peer: &str, proto: &str, target: &str) -> fdto::AllowEntry {
        fdto::AllowEntry {
            peer: peer.into(),
            proto: proto.into(),
            target: target.into(),
            usage_ttl: None,
            share_ttl: None,
            share_expires_at: None,
        }
    }

    /// 首用读面行样例
    fn row(peer: &str, entry_peer: &str, proto: &str, target: &str, at: u64) -> fdto::UsageStartRow {
        fdto::UsageStartRow {
            peer: peer.into(),
            entry_peer: entry_peer.into(),
            proto: proto.into(),
            target: target.into(),
            first_used: at,
        }
    }

    /// 授权简报行样例（target 语义不参与摘要命中，恒 "*"）
    fn brief(
        proto: &str,
        usage_ttl: Option<u64>,
        usage_start: Option<u64>,
        share_expires_at: Option<u64>,
    ) -> fdto::GrantBriefDto {
        fdto::GrantBriefDto {
            proto: proto.into(),
            target: "*".into(),
            usage_ttl,
            usage_start,
            share_ttl: None,
            share_expires_at,
        }
    }

    /// 消费端记账聚合行样例
    fn agg(owner: &str, proto: &str, count: u64, last_at: u64) -> fdto::GroupUsageAgg {
        fdto::GroupUsageAgg {
            owner: owner.into(),
            consumer: "self".into(),
            proto: proto.into(),
            target: "t".into(),
            count,
            bytes: 0,
            secs: 0,
            last_at,
        }
    }

    // ---------- shares_tree（源端树） ----------

    /// 具体条目：首用行按 (子行对端, 条目三元组) 精确归位；share_ttl 与最早到期条目配对
    #[test]
    fn shares_tree_exact_start_and_paired_ttl() {
        let mut e = entry(P_A, "/p/tcp", "h:1");
        e.usage_ttl = Some(3600);
        e.share_ttl = Some(86400);
        e.share_expires_at = Some(2_000_000);
        let peers = vec![view(P_A, 3, vec![])];
        let starts = vec![row(P_A, P_A, "/p/tcp", "h:1", 1732771200)];
        let tree = shares_tree(&[e], &peers, &starts);
        assert_eq!(tree.len(), 1);
        let g = &tree[0];
        assert_eq!(g.share_expires_at, Some(2_000_000));
        assert_eq!(g.share_ttl, Some(86400));
        assert_eq!(g.children.len(), 1);
        let c = &g.children[0];
        assert_eq!(c.usage_ttl, Some(3600));
        assert_eq!(c.usage_start, Some(1732771200));
        assert_eq!(c.used, 3);
    }

    /// 通配条目扩展为快照全部对端，首用按实际对端记账行归位；无记录 → None（不造数据）
    #[test]
    fn shares_tree_wildcard_extends_and_locates_per_peer() {
        let e = entry("*", "/p/udp", "*");
        let peers = vec![view(P_A, 1, vec![]), view(P_B, 0, vec![])];
        let starts = vec![row(P_B, "*", "/p/udp", "*", 1732770000)];
        let tree = shares_tree(&[e], &peers, &starts);
        let g = &tree[0];
        assert_eq!(g.children.len(), 2);
        let a = g.children.iter().find(|c| c.peer_id == P_A).unwrap();
        let b = g.children.iter().find(|c| c.peer_id == P_B).unwrap();
        assert_eq!(a.usage_start, None); // A 未首用：空态不造假值
        assert_eq!(b.usage_start, Some(1732770000)); // 通配条目首用按实际对端记账
        assert_eq!(b.used, 0);
        assert_eq!(a.used, 1);
    }

    /// 组内多条目：到期取最早非空，share_ttl 取该最早到期条目的值（配对语义）
    #[test]
    fn shares_tree_group_pairs_earliest_expiry() {
        let mut e1 = entry(P_A, "/p/tcp", "h:1");
        e1.share_ttl = Some(86400);
        e1.share_expires_at = Some(2_000_000);
        let mut e2 = entry(P_B, "/p/tcp", "h:1");
        e2.share_ttl = Some(7200);
        e2.share_expires_at = Some(1_000_000);
        // 手编异常样例：有 share_ttl 无固化到期 → 视为不过期，不参与最早比较
        let mut e3 = entry(P_A, "/p/tcp", "h:1");
        e3.share_ttl = Some(60);
        let peers = vec![view(P_A, 0, vec![]), view(P_B, 0, vec![])];
        let tree = shares_tree(&[e1, e2, e3], &peers, &[]);
        assert_eq!(tree.len(), 1);
        let g = &tree[0];
        assert_eq!(g.share_expires_at, Some(1_000_000));
        assert_eq!(g.share_ttl, Some(7200)); // 与最早到期条目配对，非组内最小 ttl
        assert_eq!(g.children.len(), 2);
    }

    // ---------- grants_tree（消费端树） ----------

    /// 简报命中：能力行 TTL 三元组来自对端简报；used 缺省 0（能力行无记账不造数据）
    #[test]
    fn grants_tree_brief_hit_exact_proto() {
        let mut p = view(
            P_A,
            0,
            vec![brief("/p/tcp", Some(7200), Some(1732771200), Some(1732857600))],
        );
        p.capabilities = vec!["/p/tcp".into()];
        let tree = grants_tree(&[p], &[]);
        assert_eq!(tree.len(), 1);
        let c = &tree[0].children[0];
        assert_eq!(c.proto, "/p/tcp");
        assert_eq!(c.used, 0);
        assert_eq!(c.usage_ttl, Some(7200));
        assert_eq!(c.usage_start, Some(1732771200));
        assert_eq!(c.share_expires_at, Some(1732857600));
    }

    /// "*" 通配简报命中 + 记账 merge：used 求和、last_at 取最近，TTL 仍来自简报
    #[test]
    fn grants_tree_wildcard_brief_and_usage_merge() {
        let mut p = view(P_A, 0, vec![brief("*", Some(3600), Some(1000), Some(2000))]);
        p.capabilities = vec!["/p/tcp".into()];
        let tree = grants_tree(&[p], &[agg(P_A, "/p/tcp", 2, 500), agg(P_A, "/p/tcp", 1, 900)]);
        let c = &tree[0].children[0];
        assert_eq!(c.used, 3);
        assert_eq!(c.last_at, 900);
        assert_eq!((c.usage_ttl, c.usage_start, c.share_expires_at), (Some(3600), Some(1000), Some(2000)));
    }

    /// 旧对端无 grants（字段缺失）：TTL 三 None 空态兜底，能力行与记账行均不造数据
    #[test]
    fn grants_tree_no_brief_empty_state() {
        let mut p = view(P_A, 0, vec![]);
        p.capabilities = vec!["/p/tcp".into()];
        // 记账有但能力无的旧对端回退路径
        let mut old = view(P_B, 0, vec![]);
        old.capabilities = vec![];
        let tree = grants_tree(&[p, old], &[agg(P_B, "/p/udp", 5, 42)]);
        let tcp = tree.iter().find(|g| g.peer_id == P_A).unwrap();
        let c = &tcp.children[0];
        assert_eq!((c.usage_ttl, c.usage_start, c.share_expires_at), (None, None, None));
        let udp = tree.iter().find(|g| g.peer_id == P_B).unwrap();
        let c = &udp.children[0];
        assert_eq!(c.proto, "/p/udp");
        assert_eq!(c.used, 5);
        assert_eq!((c.usage_ttl, c.usage_start, c.share_expires_at), (None, None, None));
    }

    // ---------- brief_summary（简报摘要） ----------

    /// 已首用行取"最早到期"（start+ttl 最小者）；其余命中行不参与
    #[test]
    fn brief_summary_picks_earliest_expiry_among_started() {
        let rows = vec![
            brief("/p/tcp", Some(7200), Some(10_000), Some(50_000)), // 到期 17200
            brief("/p/tcp", Some(600), Some(20_000), None),          // 到期 20600，更晚不参与
        ];
        let (ttl, start, share) = brief_summary(&rows, "/p/tcp");
        assert_eq!((ttl, start, share), (Some(7200), Some(10_000), Some(50_000)));
    }

    /// 全未首用回退首个带 usage_ttl 行（倒计时未起算语义），usage_start = None
    #[test]
    fn brief_summary_falls_back_to_first_ttl_row_when_never_used() {
        let rows = vec![
            brief("/p/tcp", None, None, None),
            brief("/p/tcp", Some(3600), None, Some(99_999)),
        ];
        let (ttl, start, share) = brief_summary(&rows, "/p/tcp");
        assert_eq!((ttl, start, share), (Some(3600), None, Some(99_999)));
    }

    /// 无命中行（旧对端/无授权）→ 三 None；usage_ttl=0（不过期）过滤为 None
    #[test]
    fn brief_summary_no_hit_and_zero_ttl_filtered() {
        let rows = vec![brief("/p/udp", Some(0), Some(1), Some(2))];
        assert_eq!(brief_summary(&rows, "/p/tcp"), (None, None, None));
        let (ttl, _, _) = brief_summary(&rows, "/p/udp");
        assert_eq!(ttl, None); // 0 = 不过期 → None（usage_ttl_opt 收口）
    }

    // ---------- rendezvous 地址（ticket 05 配置写路径） ----------

    /// 校验口径：host:port（域名/IP + 端口界）与含 /p2p 的 multiaddr 通过；非法形态拒绝
    #[test]
    fn rendezvous_addr_validate_shapes() {
        assert!(rendezvous_addr_validate("relay.example.com:4001").is_ok());
        assert!(rendezvous_addr_validate("10.0.0.7:4001").is_ok());
        assert!(rendezvous_addr_validate("/dns4/relay.example.com/tcp/4001/p2p/12D3KooWX").is_ok());
        assert!(rendezvous_addr_validate("").is_err()); // 空
        assert!(rendezvous_addr_validate("relay.example.com:4001 extra").is_err()); // 空白
        assert!(rendezvous_addr_validate("relay.example.com").is_err()); // 缺端口
        assert!(rendezvous_addr_validate("host:0").is_err()); // 端口 0
        assert!(rendezvous_addr_validate("host:65536").is_err()); // 端口越界
        assert!(rendezvous_addr_validate("/dns4/relay.example.com/tcp/4001").is_err()); // 缺 /p2p
        assert!(rendezvous_addr_validate("/dns4/h/tcp/4001/p2p").is_err()); // /p2p 无值
    }

    /// rendezvous.toml 读写 roundtrip：有效值回读、未设置过滤、文件缺失 = None
    #[test]
    fn rendezvous_file_roundtrip_and_missing() {
        let dir = std::env::temp_dir().join(format!("fabric-rdz-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(rendezvous_load_from(&dir), None); // 文件缺失
        set_file(&dir, "addr = \"relay.example.com:4001\"");
        assert_eq!(rendezvous_load_from(&dir).as_deref(), Some("relay.example.com:4001"));
        set_file(&dir, "addr = \"  \"");
        assert_eq!(rendezvous_load_from(&dir), None); // 空白值按未设置
        std::fs::remove_dir_all(&dir).ok();

        /// 写测试样例 toml（局部辅助：避免测试依赖 set_rendezvous 的 FABRIC_DIR 单例）
        fn set_file(dir: &std::path::Path, raw: &str) {
            std::fs::write(dir.join("rendezvous.toml"), raw).unwrap();
        }
    }

    /// 未 init 时 get/set 报错（FABRIC_DIR 单例未装配 = 明确失败，不静默）
    #[test]
    fn rendezvous_get_set_require_init() {
        if FABRIC_DIR.get().is_some() {
            return; // 并行测试可能已 init：跳过（set/get 失败路径由显式装配用例覆盖）
        }
        assert!(get_rendezvous_addr().is_err());
        assert!(set_rendezvous_addr("relay.example.com:4001".into()).is_err());
    }

    // ---------- relay 中继地址校验 ----------

    /// relay 校验口径：必须是完整 multiaddr（含 /p2p/<PeerId>），不接受 host:port，拒绝 /p2p-circuit
    #[test]
    fn relay_addr_validate_shapes() {
        assert!(relay_addr_validate("/ip4/1.2.3.4/udp/4001/quic-v1/p2p/12D3KooWX").is_ok());
        assert!(relay_addr_validate("/dns4/relay.example.com/tcp/4001/p2p/12D3KooWX").is_ok());
        assert!(relay_addr_validate("/dnsaddr/bootstrap.libp2p.io/p2p/QmNnooDu7bfjPFoTZYxMNLWUQJyrVwtbZg5gBMjTezGAJN").is_ok());
        assert!(relay_addr_validate("").is_err()); // 空
        assert!(relay_addr_validate("relay.example.com:4001").is_err()); // 不接受 host:port
        assert!(relay_addr_validate("/ip4/1.2.3.4/udp/4001 extra").is_err()); // 空白
        assert!(relay_addr_validate("/ip4/1.2.3.4/udp/4001").is_err()); // 缺 /p2p
        assert!(relay_addr_validate("/dns4/h/tcp/4001/p2p").is_err()); // /p2p 无值
        assert!(relay_addr_validate("/ip4/1.2.3.4/udp/4001/quic-v1/p2p/12D3KooWX/p2p-circuit").is_err()); // 含 /p2p-circuit
    }

    /// relay.toml 读写 roundtrip：有效值回读、未设置过滤、文件缺失 = None
    #[test]
    fn relay_file_roundtrip_and_missing() {
        let dir = std::env::temp_dir().join(format!("fabric-relay-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(relay_load_from(&dir), None); // 文件缺失
        std::fs::write(dir.join("relay.toml"), "addr = \"/ip4/1.2.3.4/udp/4001/quic-v1/p2p/12D3KooWX\"").unwrap();
        assert_eq!(relay_load_from(&dir).as_deref(), Some("/ip4/1.2.3.4/udp/4001/quic-v1/p2p/12D3KooWX"));
        std::fs::write(dir.join("relay.toml"), "addr = \"  \"").unwrap();
        assert_eq!(relay_load_from(&dir), None); // 空白值按未设置
        std::fs::remove_dir_all(&dir).ok();
    }
}
