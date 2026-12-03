//! 批次② rc 绑定包 e2e（chat_fs.rs 模板：单 suite 顺序 body，NODE 单例约束）。
//!
//! 拓扑：A = api::init_with_ports（全局节点，rc 注入器为真实 enigo/Fail 降级——
//! 全部 body 不向 A 注入事件，无 TCC 辅助功能权限依赖）；B = 外部 FabricNode，
//! 注册 RcConverter + MockInjector（收集动作序列供断言）。
//!
//! 三 body：① A 控制 B 全链路（拨号/8 事件注入/停止）② 拓扑反转 B 控 A
//! （一键断开 + RC-002 幂等）③ Gate deny（B 预置窄授权 → RC-001）。

use std::path::PathBuf;
use std::sync::atomic::{AtomicU16, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use fabric::{AuthConfig, FabricNode, FrameKind, NodeConfig, PeerSection, Registry};
use fabric_flutter::{
    api, chat,
    rc,
    rinj::{InputInjector, RcAction},
};
use futures::StreamExt;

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

/// mock 注入器：收集动作序列供断言（替代 enigo，测试文件内实现 rinj 抽象）
struct MockInjector {
    size: (f64, f64),
    actions: Mutex<Vec<RcAction>>,
}

impl MockInjector {
    fn new() -> Self {
        Self { size: (1920.0, 1080.0), actions: Mutex::new(Vec::new()) }
    }
    fn actions(&self) -> Vec<RcAction> {
        self.actions.lock().unwrap().clone()
    }
}

impl InputInjector for MockInjector {
    fn display_size(&self) -> anyhow::Result<(f64, f64)> {
        Ok(self.size)
    }
    fn perform(&self, action: &RcAction) -> anyhow::Result<()> {
        self.actions.lock().unwrap().push(action.clone());
        Ok(())
    }
}

struct PeerB {
    short: String,
    token: String,
    addr: String,
    node: Arc<FabricNode>,
    /// B 的 rc 转换器（controlled_count 断言用）
    conv: Arc<rc::RcConverter>,
    /// B 的 mock 注入器（body1 动作断言用）
    mock: Arc<MockInjector>,
}

/// 外部 B 实例：rc 转换器注册 + 可选预置 allow.toml（deny 用例只放行指定 proto）
/// + 预置 A 出站凭据（B dial A 即发起 AUTH）
async fn spawn_b(tag: &str, allow_proto: Option<&str>, a_token: &str) -> PeerB {
    let dir = temp_dir(tag);
    let port = next_port();
    // deny 用例才预置 allow.toml（激活文件模式 Gate）；正常用例 allow_file=None
    // → B 走缺省 AuthAllowGate（AUTH 通过后自动登记 A，放行全部协议）
    let allow_file = allow_proto.map(|proto| {
        let path = dir.join("allow.toml");
        std::fs::write(
            &path,
            format!("[[allow]]\npeer = \"{}\"\nproto = \"{proto}\"\ntarget = \"*\"\n", api::peer_id()),
        )
        .unwrap();
        path
    });
    let a_addr = format!(
        "/ip4/127.0.0.1/udp/{}/quic-v1/p2p/{}",
        A_PORT.get().unwrap(),
        api::peer_id()
    );
    let cfg = NodeConfig {
        quic_port: port,
        tcp_port: port,
        mdns: false,
        key_file: Some(dir.join("ed25519.key")),
        allow_file,
        ipc_sock: Some(dir.join("ipc.sock")),
        auth: AuthConfig { tokens_file: Some(dir.join("tokens.toml")) },
        peers: vec![PeerSection {
            id: api::short_id(),
            addr: a_addr,
            token: a_token.to_string(),
            name: format!("app-{tag}"),
        }],
        ..NodeConfig::default()
    };
    let mock = Arc::new(MockInjector::new());
    let conv = Arc::new(rc::RcConverter::new(mock.clone()));
    let mut registry = Registry::new();
    registry.register(conv.clone()).unwrap();
    let (node, _rx) = FabricNode::new(cfg, None, registry).unwrap();
    let short = fabric::short_id_of(&node.peer_id()).unwrap();
    let token = node.token_create("test", 600).unwrap().1;
    let addr = format!("/ip4/127.0.0.1/udp/{port}/quic-v1/p2p/{}", node.peer_id());
    PeerB { short, token, addr, node, conv, mock }
}

/// 打通 A↔B（双向 AUTH；语义同 chat_fs.rs link_ab）：
/// ① A rotate 签发临时口令 → B 预置 A 凭据装配 → A 持口令出站拨 B → A→B AUTH；
/// ② api::connect 收口；③ B 出站拨 A → B→A AUTH（A register_allow(B,*)）→
///    轮询 A 侧 grants 登记 B 即放行就绪。deny 用例：B 预置 allow.toml 已有 A 条目
///    → register_allow「已有条目不重复登记」跳过 → A 保持仅指定 proto 的窄授权。
async fn link_ab(tag: &str, allow_proto: Option<&str>) -> PeerB {
    let issued = api::temp_token_rotate(format!("b-{tag}"), 600).unwrap();
    let b = spawn_b(tag, allow_proto, &issued.plaintext).await;
    let node = api::node().unwrap();
    node.add_credential(&b.short, &b.addr, &b.token, "swallowdesk");
    node.dial(&b.addr).await.unwrap();
    api::connect(b.short.clone(), b.token.clone(), 15).await.unwrap();
    let a_addr =
        format!("/ip4/127.0.0.1/udp/{}/quic-v1/p2p/{}", A_PORT.get().unwrap(), api::peer_id());
    b.node.dial(&a_addr).await.unwrap();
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
    b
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

/// 等待动作数量达标（注入异步落地）
async fn wait_actions(mock: &Arc<MockInjector>, want: usize, dur: Duration) -> Vec<RcAction> {
    let deadline = tokio::time::Instant::now() + dur;
    loop {
        let acts = mock.actions();
        if acts.len() >= want {
            return acts;
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "动作不足（要 {want}，得 {}）",
            acts.len()
        );
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn rc_e2e_suite() {
    // A = api 全局单节点（测试进程内 init 一次）
    let a_dir = temp_dir("a");
    let pa = next_port();
    let info = api::init_with_ports(Some(a_dir.to_string_lossy().to_string()), pa, pa, None)
        .await
        .unwrap();
    let _ = A_PORT.set(info.quic_port);

    body_full_control_round().await;
    body_reverse_disconnect().await;
    body_gate_deny().await;
}

/// ① 全链路：A rc_control(B) → 8 类事件发送 → B mock 注入动作断言 →
///    rc_stop_control → B ControlledStop（控制方已结束控制）
async fn body_full_control_round() {
    let b = link_ab("rc-ok", None).await;
    let a_short = api::short_id();
    let mut rx = rc::subscribe_rc_bus().unwrap();

    rc::rc_control(b.short.clone()).await.unwrap();
    // 幂等复用：已有会话时二次拨号直通
    rc::rc_control(b.short.clone()).await.unwrap();

    // 8 类事件（与 duplex 单测同序列；mock 全幅 1920×1080）
    let seq = [
        r#"{"t":"mm","x":0.5,"y":0.25}"#,
        r#"{"t":"md","x":0.5,"y":0.25,"b":0}"#,
        r#"{"t":"kd","ch":"x"}"#,
        r#"{"t":"kd","hid":225}"#, // 0xE1 Shift
        r#"{"t":"ku","hid":225}"#,
        r#"{"t":"mw","dy":3}"#,
        r#"{"t":"ku","ch":"x"}"#,
        r#"{"t":"mu","x":0.5,"y":0.25,"b":0}"#,
    ];
    for json in seq {
        rc::rc_send_event(b.short.clone(), json.to_string()).await.unwrap();
    }

    let want = vec![
        RcAction::MouseMoveAbs { x: 960, y: 270 },
        RcAction::MouseMoveAbs { x: 960, y: 270 }, // md 先移动（rustdesk 口径）
        RcAction::ButtonDown { b: 0 },
        RcAction::KeyDown { ch: Some('x'), hid: None },
        RcAction::KeyDown { ch: None, hid: Some(225) },
        RcAction::KeyUp { ch: None, hid: Some(225) },
        RcAction::Scroll { dy: 3 },
        RcAction::KeyUp { ch: Some('x'), hid: None },
        RcAction::MouseMoveAbs { x: 960, y: 270 }, // mu 先移动
        RcAction::ButtonUp { b: 0 },
    ];
    assert_eq!(wait_actions(&b.mock, want.len(), Duration::from_secs(5)).await, want);

    // B 侧被控事件：ControlledStart（peer = A 设备代码）
    let evs = recv_peer(&mut rx, &a_short, 1, Duration::from_secs(5)).await;
    assert!(matches!(&evs[0], rc::RcEventDto::ControlledStart { peer } if peer == &a_short));

    // 控制端停止 → CLOSE → B ControlledStop
    rc::rc_stop_control(b.short.clone()).await.unwrap();
    let evs = recv_peer(&mut rx, &a_short, 1, Duration::from_secs(5)).await;
    let rc::RcEventDto::ControlledStop { peer, reason } = &evs[0] else {
        panic!("应收到 ControlledStop: {evs:?}");
    };
    assert_eq!(peer, &a_short);
    assert_eq!(reason, "控制方已结束控制");

    // B 被控会话已双清
    assert_eq!(b.conv.controlled_count(), 0);
}

/// ② 拓扑反转（B 控 A）：B 直拨 A 的 rc 子流 → A 被控登记（ControlledStart{peer=B}）
///    → A rc_disconnect 一键断开 → B 读到 CLOSE + A ControlledStop{reason=一键断开}
///    → 二次 disconnect 报 RC-002。不发事件：A 注入器为真实 enigo，避免 TCC 依赖。
async fn body_reverse_disconnect() {
    let b = link_ab("rc-rev", None).await;
    let mut rx = rc::subscribe_rc_bus().unwrap();

    let a_addr =
        format!("/ip4/127.0.0.1/udp/{}/quic-v1/p2p/{}", A_PORT.get().unwrap(), api::peer_id());
    let mut io = b
        .node
        .open_tunnel_stream(&a_addr, rc::RC_PROTO, "*", Duration::from_secs(15))
        .await
        .unwrap();

    // A 侧被控登记事件（peer = B 设备代码）
    let evs = recv_peer(&mut rx, &b.short, 1, Duration::from_secs(5)).await;
    assert!(matches!(&evs[0], rc::RcEventDto::ControlledStart { peer } if peer == &b.short));

    // 被控端一键断开：notify 先行（reason 稳定）+ CLOSE 尽力送达
    rc::rc_disconnect().await.unwrap();

    // B 控制端读到 CLOSE
    let frame = tokio::time::timeout(Duration::from_secs(5), io.reader.next())
        .await
        .expect("CLOSE 超时")
        .expect("reader 意外结束")
        .expect("读帧失败");
    assert_eq!(frame.kind, FrameKind::Close);

    // A 侧会话结束事件（一键断开语义）
    let evs = recv_peer(&mut rx, &b.short, 1, Duration::from_secs(5)).await;
    let rc::RcEventDto::ControlledStop { peer, reason } = &evs[0] else {
        panic!("应收到 ControlledStop: {evs:?}");
    };
    assert_eq!(peer, &b.short);
    assert_eq!(reason, "一键断开");

    // 会话清空后再断开 → RC-002
    let err = rc::rc_disconnect().await.unwrap_err();
    assert!(err.to_string().contains("RC-002"), "err={err}");
}

/// ③ Gate deny：B 预置 allow.toml 仅放行 chat → A rc_control 拨 rc 子流被拒
///    （RC-001）且 B 无被控事件；后续 rc_send_event 报 RC-002（无残留会话）
async fn body_gate_deny() {
    let b = link_ab("rc-deny", Some(chat::CHAT_PROTO)).await;
    let mut rx = rc::subscribe_rc_bus().unwrap();

    let err = rc::rc_control(b.short.clone()).await.unwrap_err();
    assert!(err.to_string().contains("RC-001"), "rc_control 应被对端 Gate 拒绝: {err}");

    // B 无被控事件（open 未被调用）
    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    let mut leaked = false;
    while tokio::time::Instant::now() < deadline {
        if let Ok(ev) = rx.try_recv() {
            if matches!(&ev,
                rc::RcEventDto::ControlledStart { peer }
                if peer == &api::short_id())
            {
                leaked = true;
                break;
            }
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(!leaked, "deny 场景不应产生被控事件");
    assert_eq!(b.conv.controlled_count(), 0);

    // 控制链路无残留会话：发送报 RC-002
    let err = rc::rc_send_event(b.short.clone(), r#"{"t":"mm","x":0.5,"y":0.5}"#.into())
        .await
        .unwrap_err();
    assert!(err.to_string().contains("RC-002"), "err={err}");
}
