//! rc 绑定包（批次②）：`/peercap/rc/1.0.0` 远程控制输入事件承载（PF v1.8 §8.7.5）。
//!
//! 方向语义（对齐 chat：无角色协商信封，open 即事件流）：
//! - 被控端（拨入）：open → ControlledStart 事件上抛（弹窗提示）→ 读循环逐信封
//!   解析 → 限速（240 事件/秒滑动窗口）→ 归一化坐标换算 → enigo 注入；
//!   非法信封违规计数 3 次断连（FR-SESS-04）；注入失败上抛 InjectError 引导事件，
//!   连续失败 5 次断会话；CLOSE/EOM/断连 → ControlledStop 上抛
//! - 控制端（拨出）：rc_control 拨号建会话 → rc_send_event 逐事件发信封；
//!   rc_stop_control 发 CLOSE 停止；控制端方向不读事件（v1 断开靠发送失败感知）
//! - 一键断开（被控端）：rc_disconnect 遍历全部被控会话发 CLOSE + aborts 强拆
//!   （对齐 chat FR-SESS-08 撤销路径）
//!
//! 信封（DATA payload）：`[len u32 LE][UTF-8 JSON]`，事件集 v1 六类：
//! `{"t":"mm","x","y"}`（0-1 归一化）/ `{"t":"md"|"mu","x","y","b"}`（0左1右2中）/
//! `{"t":"mw","dy":i32}` / `{"t":"kd"|"ku","ch","hid"}`（至少其一，无 mods——
//! 修饰键独立 kd/ku 序列；hid = USB HID 键盘 usage 值）。
//!
//! 错误段位（RC-00x）：001 拨号失败 / 002 无会话 / 003 发送失败 /
//! 004 注入失败 / 005 信封非法。

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use async_trait::async_trait;
use fabric::{
    short_id_of, Converter, FabricError, Frame, FrameCodec, FrameKind, Registry, SessionCtx,
    SessionIo,
};
use futures::{SinkExt, StreamExt};
use tokio_util::codec::{FramedRead, FramedWrite};

use crate::bus::Bus;
use crate::frb_generated::StreamSink;
use crate::rinj::{EnigoInjector, FailInjector, InputInjector, RcAction};

/// 协议名（Gate target 恒 `*`，PF v1.8 §8.7.5）
pub const RC_PROTO: &str = "/peercap/rc/1.0.0";

/// 出站拨号/会话建立超时（chat 同款）
const DIAL_TIMEOUT: Duration = Duration::from_secs(15);

/// 被控端高吞吐限速：240 事件/秒（mousemove 120Hz × 2 倍余量，滑动窗口 1s）
const RATE_MAX_EVENTS: u32 = 240;
/// 限速滑动窗口
const RATE_WINDOW: Duration = Duration::from_secs(1);

/// 注入连续失败断会话阈值（PF v1.8 §8.7.5 实现时定值）
const MAX_INJECT_FAILS: u32 = 5;

/// rc 事件（RC_BUS；被控端收会话与注入事件，控制端 v1 无事件——断开靠发送失败感知）
#[derive(Debug, Clone)]
pub enum RcEventDto {
    /// 控制方接入（被控端弹窗提示，对齐 cast ViewerJoined 口径）
    ControlledStart {
        /// 控制方设备代码
        peer: String,
    },
    /// 控制会话结束（被控端弹窗提示；reason 为中文短语）
    ControlledStop {
        /// 控制方设备代码
        peer: String,
        /// 结束原因（控制方主动断开 / 一键断开 / 授权撤销 / 协议违规 / 注入失败…）
        reason: String,
    },
    /// 注入失败引导事件（macOS TCC 辅助功能授权引导等）
    InjectError {
        /// 错误描述（RC-004 + 引导文案）
        message: String,
    },
}

/// 事件总线（被控端 open/pump 与测试共用）
static RC_BUS: OnceLock<Bus<RcEventDto>> = OnceLock::new();
/// 全局 rc 转换器句柄（init 注册时存入；rc_control/rc_send_event 使用）
static RC_STATE: OnceLock<Arc<RcConverter>> = OnceLock::new();

fn rc_bus() -> &'static Bus<RcEventDto> {
    RC_BUS.get_or_init(|| Bus::new(64))
}

fn rc_state() -> anyhow::Result<Arc<RcConverter>> {
    RC_STATE
        .get()
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))
}

/// 测试与 Rust 侧消费钩子（Dart 走 subscribe_rc_events 流）
#[flutter_rust_bridge::frb(ignore)]
pub fn subscribe_rc_bus() -> anyhow::Result<tokio::sync::broadcast::Receiver<RcEventDto>> {
    Ok(rc_bus().subscribe())
}

/// Dart 侧 rc 事件流（OS 线程阻塞转发，api.rs subscribe_events 同款模式）
pub fn subscribe_rc_events(sink: StreamSink<RcEventDto>) -> anyhow::Result<()> {
    let mut rx = subscribe_rc_bus()?;
    std::thread::spawn(move || loop {
        match rx.blocking_recv() {
            Ok(ev) => {
                let _ = sink.add(ev);
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
        }
    });
    Ok(())
}

// ---------- 线上事件模型 + 信封编解码 ----------

/// 线上事件（信封解析产物，PF v1.8 §8.7.5 六类）
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum RcEvent {
    /// 鼠标移动（x/y 0-1 归一化）
    MouseMove { x: f64, y: f64 },
    /// 按下（b：0 左 / 1 右 / 2 中）
    MouseDown { x: f64, y: f64, b: u8 },
    /// 释放（b 同上）
    MouseUp { x: f64, y: f64, b: u8 },
    /// 滚轮（dy 正向下负向上）
    Wheel { dy: i32 },
    /// 按键按下（ch/hid 至少其一；无 mods 字段，修饰键独立 kd/ku）
    KeyDown { ch: Option<char>, hid: Option<u32> },
    /// 按键释放
    KeyUp { ch: Option<char>, hid: Option<u32> },
}

/// 构造 DATA 信封帧：`[len u32 LE][JSON UTF-8]`
pub(crate) fn encode_envelope(payload_json: &str) -> Result<Frame, FabricError> {
    let mut payload = Vec::with_capacity(4 + payload_json.len());
    payload.extend_from_slice(&(payload_json.len() as u32).to_le_bytes());
    payload.extend_from_slice(payload_json.as_bytes());
    Ok(Frame::data(payload)?)
}

/// 解析信封 payload → 事件；Err 文案用于违规计数（RC-005）
pub(crate) fn parse_event(payload: &[u8]) -> Result<RcEvent, String> {
    if payload.len() < 4 {
        return Err("payload 短于 4 字节头".into());
    }
    let len = u32::from_le_bytes([payload[0], payload[1], payload[2], payload[3]]) as usize;
    if len != payload.len() - 4 {
        return Err(format!("长度字段 {len} 与实际不符（实际 {}）", payload.len() - 4));
    }
    let v: serde_json::Value = serde_json::from_slice(&payload[4..])
        .map_err(|e| format!("JSON 解析失败: {e}"))?;
    let t = v
        .get("t")
        .and_then(|t| t.as_str())
        .ok_or("缺少 t 字段")?;
    match t {
        "mm" => Ok(RcEvent::MouseMove { x: f01(&v, "x")?, y: f01(&v, "y")? }),
        "md" => Ok(RcEvent::MouseDown {
            x: f01(&v, "x")?,
            y: f01(&v, "y")?,
            b: btn(&v)?,
        }),
        "mu" => Ok(RcEvent::MouseUp { x: f01(&v, "x")?, y: f01(&v, "y")?, b: btn(&v)? }),
        "mw" => {
            let dy = v
                .get("dy")
                .and_then(|d| d.as_i64())
                .ok_or("mw 缺 dy 或非整数")?;
            let dy = i32::try_from(dy).map_err(|_| "dy 超出 i32 范围")?;
            Ok(RcEvent::Wheel { dy })
        }
        "kd" | "ku" => {
            let ch = ch_of(&v)?;
            let hid = hid_of(&v)?;
            if ch.is_none() && hid.is_none() {
                return Err(format!("{t} 缺 ch/hid（至少其一）"));
            }
            if t == "kd" {
                Ok(RcEvent::KeyDown { ch, hid })
            } else {
                Ok(RcEvent::KeyUp { ch, hid })
            }
        }
        _ => Err(format!("未知事件类型 {t}")),
    }
}

/// 归一化坐标字段（0-1 越界即违规）
fn f01(v: &serde_json::Value, key: &str) -> Result<f64, String> {
    let n = v
        .get(key)
        .and_then(|x| x.as_f64())
        .ok_or(format!("{key} 缺失或非数字"))?;
    (0.0..=1.0).contains(&n).then_some(n).ok_or(format!("{key} 越界（0-1）"))
}

/// 按钮字段（0 左 / 1 右 / 2 中）
fn btn(v: &serde_json::Value) -> Result<u8, String> {
    let b = v.get("b").and_then(|b| b.as_u64()).ok_or("md/mu 缺 b 或非法")?;
    u8::try_from(b).ok().filter(|b| *b <= 2).ok_or("b 越界（0-2）".to_string())
}

/// ch 字段（单个 Unicode 字符；缺省 = None）
fn ch_of(v: &serde_json::Value) -> Result<Option<char>, String> {
    match v.get("ch") {
        None | Some(serde_json::Value::Null) => Ok(None),
        Some(serde_json::Value::String(s)) => {
            let mut it = s.chars();
            match (it.next(), it.next()) {
                (Some(c), None) => Ok(Some(c)),
                _ => Err("ch 必须为单字符".into()),
            }
        }
        Some(_) => Err("ch 非字符串".into()),
    }
}

/// hid 字段（USB HID usage 值，u32；缺省 = None）
fn hid_of(v: &serde_json::Value) -> Result<Option<u32>, String> {
    match v.get("hid") {
        None | Some(serde_json::Value::Null) => Ok(None),
        Some(serde_json::Value::Number(n)) => n
            .as_u64()
            .filter(|h| *h <= u32::MAX as u64)
            .map(|h| Some(h as u32))
            .ok_or("hid 越界（u32）".to_string()),
        Some(_) => Err("hid 非数字".into()),
    }
}

// ---------- 动作模型 + 映射表 ----------

/// 归一化坐标 → 绝对像素（越界钳制到 [0, 全幅]）
fn to_abs(norm: f64, full: f64) -> i32 {
    (norm.clamp(0.0, 1.0) * full).round() as i32
}

// ---------- 转换器 ----------

/// 滑动窗口限速：窗口内最多 max 个事件，超限等待滑出
struct RateWindow {
    max: u32,
    window: Duration,
    events: VecDeque<Instant>,
}

impl RateWindow {
    fn new(max: u32, window: Duration) -> Self {
        Self { max, window, events: VecDeque::new() }
    }

    /// 放行一个事件；超限则异步等待窗口内最早事件滑出（背压而非丢事件）
    async fn acquire(&mut self) {
        loop {
            let now = Instant::now();
            while self.events.front().is_some_and(|t| now.duration_since(*t) >= self.window) {
                self.events.pop_front();
            }
            if (self.events.len() as u32) < self.max {
                self.events.push_back(now);
                return;
            }
            // 等待最早事件滑出窗口
            let oldest = *self.events.front().expect("超限时必有最早事件");
            let wait = self
                .window
                .saturating_sub(now.duration_since(oldest));
            tokio::time::sleep(wait.max(Duration::from_millis(1))).await;
        }
    }
}

// ---------- 转换器 ----------

/// 会话条目（写半部收口；读循环只持 reader）
pub(crate) struct RcSession {
    writer: tokio::sync::Mutex<FramedWrite<tokio::io::WriteHalf<fabric::RawStream>, FrameCodec>>,
}

/// 强拆信号 + 拆除原因（abort 先写原因再通知，ControlledStop 文案取此）
struct AbortHandle {
    sig: tokio::sync::Notify,
    reason: Mutex<String>,
}

impl AbortHandle {
    fn new() -> Self {
        Self { sig: tokio::sync::Notify::new(), reason: Mutex::new(String::new()) }
    }
    fn set_reason(&self, reason: &str) {
        *self.reason.lock().unwrap() = reason.to_string();
    }
    fn reason(&self) -> String {
        self.reason.lock().unwrap().clone()
    }
}

/// rc 转换器：控制端会话表 + 被控端会话/强拆表 + 拨号串行化
pub struct RcConverter {
    injector: Arc<dyn InputInjector>,
    /// 控制端会话表：对端设备代码 → 会话（rc_send_event 复用）
    sessions: Mutex<HashMap<String, Arc<RcSession>>>,
    /// 被控端会话表：session_id → 会话（一键断开发 CLOSE 用）
    controlled: Mutex<HashMap<String, Arc<RcSession>>>,
    /// 被控端强拆信号：session_id → 信号（Gate 撤回/一键断开）
    aborts: Mutex<HashMap<String, Arc<AbortHandle>>>,
    /// 拨号串行化（防并发 rc_control 双拨对端产生双会话）
    dial_guard: tokio::sync::Mutex<()>,
}

impl RcConverter {
    /// （frb ignore：Dart 面只经顶层 api 操作）
    #[flutter_rust_bridge::frb(ignore)]
    pub fn new(injector: Arc<dyn InputInjector>) -> Self {
        Self {
            injector,
            sessions: Mutex::new(HashMap::new()),
            controlled: Mutex::new(HashMap::new()),
            aborts: Mutex::new(HashMap::new()),
            dial_guard: tokio::sync::Mutex::new(()),
        }
    }

    /// 控制端会话表查询（测试断言复用语义 + rc_control 双检）
    #[flutter_rust_bridge::frb(ignore)]
    pub fn has_session(&self, peer_short: &str) -> bool {
        self.sessions.lock().unwrap().contains_key(peer_short)
    }

    /// 被控端会话数（测试断言一键断开清表）
    #[flutter_rust_bridge::frb(ignore)]
    pub fn controlled_count(&self) -> usize {
        self.controlled.lock().unwrap().len()
    }

    /// 控制端方向注册会话：writer 入表 + 读循环接管（对齐 chat attach）
    #[flutter_rust_bridge::frb(ignore)]
    pub fn attach(self: &Arc<Self>, peer_short: &str, io: SessionIo) {
        let sess = Arc::new(RcSession { writer: tokio::sync::Mutex::new(io.writer) });
        self.sessions.lock().unwrap().insert(peer_short.to_string(), sess);
        // 读循环（控制端 v1 不读事件：CLOSE/断开即退出清表，断开靠 rc_send_event 报错感知）
        let me = self.clone();
        let peer = peer_short.to_string();
        tokio::spawn(async move {
            let mut reader = io.reader;
            while reader.next().await.is_some() {} // 只耗干到断开
            me.sessions.lock().unwrap().remove(&peer);
        });
    }

    /// 执行一条线上事件：坐标换算 + 注入（md/mu 先移动后按下/释放，rustdesk 口径）
    async fn apply(&self, ev: &RcEvent) -> anyhow::Result<()> {
        match ev {
            RcEvent::MouseMove { x, y } => {
                let (w, h) = self.injector.display_size()?;
                self.injector.perform(&RcAction::MouseMoveAbs {
                    x: to_abs(*x, w),
                    y: to_abs(*y, h),
                })
            }
            RcEvent::MouseDown { x, y, b } => {
                let (w, h) = self.injector.display_size()?;
                self.injector.perform(&RcAction::MouseMoveAbs {
                    x: to_abs(*x, w),
                    y: to_abs(*y, h),
                })?;
                self.injector.perform(&RcAction::ButtonDown { b: *b })
            }
            RcEvent::MouseUp { x, y, b } => {
                let (w, h) = self.injector.display_size()?;
                self.injector.perform(&RcAction::MouseMoveAbs {
                    x: to_abs(*x, w),
                    y: to_abs(*y, h),
                })?;
                self.injector.perform(&RcAction::ButtonUp { b: *b })
            }
            RcEvent::Wheel { dy } => self.injector.perform(&RcAction::Scroll { dy: *dy }),
            RcEvent::KeyDown { ch, hid } => {
                self.injector.perform(&RcAction::KeyDown { ch: *ch, hid: *hid })
            }
            RcEvent::KeyUp { ch, hid } => {
                self.injector.perform(&RcAction::KeyUp { ch: *ch, hid: *hid })
            }
        }
    }

    /// 被控端读循环：逐信封注入；返回结束原因（open 据此上抛 ControlledStop）
    async fn pump_controlled(
        &self,
        ctx: &SessionCtx,
        mut reader: FramedRead<tokio::io::ReadHalf<fabric::RawStream>, FrameCodec>,
        abort: Arc<AbortHandle>,
    ) -> String {
        let mut rate = RateWindow::new(RATE_MAX_EVENTS, RATE_WINDOW);
        let mut fail_streak = 0u32;
        loop {
            let item = tokio::select! {
                item = reader.next() => item,
                // 强拆（FR-SESS-08）：一键断开/Gate 撤回，原因取 handle 记录
                _ = abort.sig.notified() => return abort.reason(),
            };
            match item {
                Some(Ok(frame)) => match frame.kind {
                    FrameKind::Close => return "控制方已结束控制".into(),
                    FrameKind::Data => {
                        match parse_event(&frame.payload) {
                            Ok(ev) => {
                                rate.acquire().await;
                                if let Err(msg) = self.apply(&ev).await {
                                    fail_streak += 1;
                                    rc_bus().publish(RcEventDto::InjectError {
                                        message: msg.to_string(),
                                    });
                                    if fail_streak >= MAX_INJECT_FAILS {
                                        return "连续注入失败断开（RC-004）".into();
                                    }
                                } else {
                                    fail_streak = 0;
                                }
                            }
                            Err(detail) => {
                                // 非法信封：违规计数（累计 3 次断连 FR-SESS-04）
                                if ctx.report_violation(format!("RC-005 信封非法: {detail}")) {
                                    return "协议违规断连（RC-005 违规累计 3 次）".into();
                                }
                            }
                        }
                        if frame.is_eom() {
                            return "控制方已结束控制".into();
                        }
                    }
                    _ => {} // Ping/Meta 等 rc v1 不处理，忽略
                },
                Some(Err(e)) => {
                    if ctx.report_violation(e.to_string()) {
                        return "协议违规断连（违规累计 3 次）".into();
                    }
                }
                None => return "连接断开".into(),
            }
        }
    }
}

#[async_trait]
impl Converter for RcConverter {
    fn proto(&self) -> &str {
        RC_PROTO
    }

    fn describe(&self) -> String {
        "rc 远控输入通道（上层应用协议，绑定包承载，PF v1.8 §8.7.5）".into()
    }

    /// 拨入会话（被控端）：身份解析 → 登记 → ControlledStart → 读循环 → 双清 → ControlledStop。
    /// open 返回即会话结束（converter.rs:111-124 契约）。
    async fn open(&self, ctx: SessionCtx, io: SessionIo) -> Result<(), FabricError> {
        let from = short_id_of(ctx.peer.as_str())
            .unwrap_or_else(|| ctx.peer.as_str().to_string());
        let sid = ctx.session_id.to_string();
        let abort = Arc::new(AbortHandle::new());
        let sess = Arc::new(RcSession { writer: tokio::sync::Mutex::new(io.writer) });
        self.controlled.lock().unwrap().insert(sid.clone(), sess);
        self.aborts.lock().unwrap().insert(sid.clone(), abort.clone());

        rc_bus().publish(RcEventDto::ControlledStart { peer: from.clone() });
        let reason = self.pump_controlled(&ctx, io.reader, abort).await;

        // 退出双清（会话表 + 强拆表）
        self.controlled.lock().unwrap().remove(&sid);
        self.aborts.lock().unwrap().remove(&sid);
        rc_bus().publish(RcEventDto::ControlledStop { peer: from, reason });
        Ok(())
    }

    /// Gate 撤回/本地拆除强拆（FR-SESS-08）：先记原因再通知读循环退出
    fn abort(&self, session_id: &str) {
        if let Some(h) = self.aborts.lock().unwrap().get(session_id) {
            h.set_reason("授权撤销，会话被拆除");
            h.sig.notify_one();
        }
    }
}

// ---------- init 注册 + 顶层 API ----------

/// init 注册入口（api.rs init_with_ports 装配时调用）。
/// 注入器构造失败（如 macOS 无辅助功能权限）不阻断 init：降级 FailInjector，
/// 注入报 RC-004 引导文案（用户决议 2026-12-03）
pub(crate) fn init_state(registry: &mut Registry) -> anyhow::Result<()> {
    let injector: Arc<dyn InputInjector> = match EnigoInjector::new() {
        Ok(e) => Arc::new(e),
        Err(e) => Arc::new(FailInjector(e.to_string())),
    };
    let conv = Arc::new(RcConverter::new(injector));
    registry
        .register(conv.clone())
        .map_err(|e| anyhow::anyhow!("rc 转换器注册失败: {e}"))?;
    let _ = RC_STATE.set(conv);
    Ok(())
}

/// 控制端：与被控端建立控制会话（已存在则幂等复用）
pub async fn rc_control(short_id: String) -> anyhow::Result<()> {
    let conv = rc_state()?;
    if conv.has_session(&short_id) {
        return Ok(());
    }
    // 拨号路径（串行化防并发双拨产生双会话）；双检防等待期间另一请求已建会话
    let _guard = conv.dial_guard.lock().await;
    if conv.has_session(&short_id) {
        return Ok(());
    }
    let node = crate::api::node()?;
    let addr = crate::api::peer_addr_of(&node, &short_id, DIAL_TIMEOUT)
        .await
        .map_err(|e| anyhow::anyhow!("RC-001 拨号失败: {e}"))?;
    let io = node
        .open_tunnel_stream(&addr, RC_PROTO, "*", DIAL_TIMEOUT)
        .await
        .map_err(|e| anyhow::anyhow!("RC-001 拨号失败: {e}"))?;
    conv.attach(&short_id, io);
    Ok(())
}

/// 控制端：发送一条输入事件（payload 为事件 JSON 文本，控制端只打包信封）
pub async fn rc_send_event(short_id: String, payload: String) -> anyhow::Result<()> {
    let conv = rc_state()?;
    // 边界校验：JSON 合法才发（避免浪费对端违规计数）
    if serde_json::from_str::<serde_json::Value>(&payload).is_err() {
        anyhow::bail!("RC-003 事件 JSON 非法");
    }
    let sess = conv
        .sessions
        .lock()
        .unwrap()
        .get(&short_id)
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("RC-002 与 {short_id} 无控制会话"))?;
    let frame = encode_envelope(&payload)?;
    sess.writer
        .lock()
        .await
        .send(frame)
        .await
        .map_err(|e| anyhow::anyhow!("RC-003 事件发送失败: {e}"))?;
    Ok(())
}

/// 控制端：主动停止对某对端的控制（发 CLOSE → 对端 ControlledStop）
pub async fn rc_stop_control(short_id: String) -> anyhow::Result<()> {
    let conv = rc_state()?;
    let sess = conv
        .sessions
        .lock()
        .unwrap()
        .remove(&short_id)
        .ok_or_else(|| anyhow::anyhow!("RC-002 与 {short_id} 无控制会话"))?;
    let _ = sess
        .writer
        .lock()
        .await
        .send(Frame::close("")?)
        .await
        .map_err(|e| anyhow::anyhow!("RC-003 关闭帧发送失败: {e}"));
    Ok(()) // sess Arc 释放 → 子流关闭
}

/// 被控端：一键断开全部控制会话（发 CLOSE + aborts 强拆，FR-SESS-08）
pub async fn rc_disconnect() -> anyhow::Result<()> {
    let conv = rc_state()?;
    let items: Vec<(Arc<RcSession>, Arc<AbortHandle>)> = {
        let ctrl = conv.controlled.lock().unwrap();
        let ab = conv.aborts.lock().unwrap();
        ctrl.iter()
            .filter_map(|(sid, s)| ab.get(sid).map(|h| (s.clone(), h.clone())))
            .collect()
    };
    if items.is_empty() {
        anyhow::bail!("RC-002 当前无被控会话");
    }
    for (sess, h) in items {
        h.set_reason("一键断开");
        // notify 先行：pump 的 select 在 CLOSE 帧与强拆信号同时就绪时随机分支，
        // 先 notify 保证 reason 稳定为「一键断开」（sess clone 持有，CLOSE 照发）
        h.sig.notify_one();
        // CLOSE 尽力而为；失败不阻断强拆语义
        if let Ok(frame) = Frame::close("") {
            let _ = sess.writer.lock().await.send(frame).await;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU32, Ordering};

    /// 信封字节构造（测试专用：[len u32 LE][JSON]）
    fn env(json: &str) -> Vec<u8> {
        let mut p = (json.len() as u32).to_le_bytes().to_vec();
        p.extend_from_slice(json.as_bytes());
        p
    }

    fn env_frame(json: &str) -> Frame {
        encode_envelope(json).unwrap()
    }

    // ---------- 信封编解码 ----------

    #[test]
    fn envelope_roundtrip_all_types() {
        let cases: Vec<(&str, RcEvent)> = vec![
            (r#"{"t":"mm","x":0.5,"y":0.25}"#, RcEvent::MouseMove { x: 0.5, y: 0.25 }),
            (
                r#"{"t":"md","x":0.1,"y":0.2,"b":0}"#,
                RcEvent::MouseDown { x: 0.1, y: 0.2, b: 0 },
            ),
            (
                r#"{"t":"mu","x":0.1,"y":0.2,"b":2}"#,
                RcEvent::MouseUp { x: 0.1, y: 0.2, b: 2 },
            ),
            (r#"{"t":"mw","dy":-3}"#, RcEvent::Wheel { dy: -3 }),
            (
                r#"{"t":"kd","ch":"a"}"#,
                RcEvent::KeyDown { ch: Some('a'), hid: None },
            ),
            (
                r#"{"t":"ku","hid":40}"#,
                RcEvent::KeyUp { ch: None, hid: Some(40) },
            ),
        ];
        for (json, want) in cases {
            assert_eq!(parse_event(&env(json)), Ok(want), "case {json}");
        }
    }

    #[test]
    fn envelope_invalid_cases() {
        let bad: Vec<Vec<u8>> = vec![
            b"garbage".to_vec(),                                  // 短于 4B
            env(r#"{"t":"xx"}"#),                                 // 未知类型
            env(r#"{"t":"mm","x":0.5}"#),                         // 缺 y
            env(r#"{"t":"mm","x":1.5,"y":0.5}"#),                 // x 越界
            env(r#"{"t":"md","x":0.5,"y":0.5,"b":5}"#),           // b 越界
            env(r#"{"t":"kd"}"#),                                 // 缺 ch/hid
            env(r#"{"t":"kd","ch":"ab"}"#),                       // ch 多字符
            env(r#"{"t":"mw"}"#),                                 // 缺 dy
            r#"{"t":"mm","x":0.5,"y":0.5}"#.as_bytes().to_vec(),  // 无 4B 头
        ];
        for p in &bad {
            assert!(parse_event(p).is_err(), "应违规: {p:?}");
        }
    }

    #[test]
    fn envelope_decode_matches_len() {
        // 长度字段显式不符（外层故意放大/缩小）
        let mut p = env(r#"{"t":"mm","x":0.5,"y":0.5}"#);
        p[0] = 99;
        assert!(parse_event(&p).is_err());
    }

    // ---------- 坐标换算 ----------

    #[test]
    fn coord_to_abs() {
        assert_eq!(to_abs(0.5, 800.0), 400);
        assert_eq!(to_abs(0.0, 600.0), 0);
        assert_eq!(to_abs(1.0, 800.0), 800);
        assert_eq!(to_abs(-0.5, 800.0), 0); // 越界钳制
        assert_eq!(to_abs(1.5, 600.0), 600);
        assert_eq!(to_abs(0.25, 601.0), 150); // round(150.25)
    }

    // ---------- 限速窗口 ----------

    #[tokio::test]
    async fn rate_window_throttles_over_max() {
        let mut w = RateWindow::new(2, Duration::from_millis(200));
        w.acquire().await;
        w.acquire().await;
        let t0 = Instant::now();
        w.acquire().await; // 第 3 个必须等待最早事件滑出窗口
        assert!(t0.elapsed() >= Duration::from_millis(100), "限速未生效");
    }

    #[tokio::test]
    async fn rate_window_burst_ok() {
        let mut w = RateWindow::new(240, Duration::from_secs(1));
        let t0 = Instant::now();
        for _ in 0..240 {
            w.acquire().await;
        }
        assert!(t0.elapsed() < Duration::from_millis(100), "窗口内 240 个应立即放行");
    }

    // ---------- duplex 集成：注入序列 / 违规断连 / 注入失败断开 ----------

    /// mock 注入器：记录动作序列 + 可注入失败
    struct InjectorMock {
        size: (f64, f64),
        actions: Mutex<Vec<RcAction>>,
        fail_next: AtomicU32,
    }

    impl InjectorMock {
        fn new() -> Arc<Self> {
            Arc::new(Self {
                size: (800.0, 600.0),
                actions: Mutex::new(Vec::new()),
                fail_next: AtomicU32::new(0),
            })
        }
        fn fail_n(&self, n: u32) {
            self.fail_next.store(n, Ordering::SeqCst);
        }
        fn actions(&self) -> Vec<RcAction> {
            self.actions.lock().unwrap().clone()
        }
    }

    impl InputInjector for InjectorMock {
        fn display_size(&self) -> anyhow::Result<(f64, f64)> {
            Ok(self.size)
        }
        fn perform(&self, action: &RcAction) -> anyhow::Result<()> {
            if self.fail_next.load(Ordering::SeqCst) > 0 {
                self.fail_next.fetch_sub(1, Ordering::SeqCst);
                anyhow::bail!("mock 注入失败");
            }
            self.actions.lock().unwrap().push(action.clone());
            Ok(())
        }
    }

    /// duplex 装配：被控端 open 后台任务 + 控制端帧写手（ctx 复用 chat::test_ctx）
    async fn setup_conv(
        conv: Arc<RcConverter>,
        tag: &'static str,
        on_violation: Option<Arc<dyn Fn(String) -> bool + Send + Sync>>,
    ) -> (
        tokio::task::JoinHandle<Result<(), FabricError>>,
        FramedWrite<tokio::io::WriteHalf<tokio::io::DuplexStream>, FrameCodec>,
    ) {
        let (a, b) = tokio::io::duplex(65536);
        let (_ra, wb) = tokio::io::split(a);
        let mut ctx = crate::chat::test_ctx(tag, RC_PROTO, "*");
        ctx.on_violation = on_violation;
        let task = tokio::spawn(async move {
            let io = SessionIo::new(Box::new(b));
            conv.open(ctx, io).await
        });
        let client = FramedWrite::new(wb, FrameCodec);
        (task, client) // ra 直接丢弃（被控端 v1 不回写）
    }

    /// 收集 n 个匹配事件（bus 为进程级共享，按 peer 标签过滤并行测试噪声）。
    /// InjectError 无 peer 字段：仅注入失败用例收（keep_inject_err=true），其余用例跳过
    async fn recv_filtered(
        rx: &mut tokio::sync::broadcast::Receiver<RcEventDto>,
        tag: &'static str,
        want: usize,
        dur: Duration,
        keep_inject_err: bool,
    ) -> Vec<RcEventDto> {
        let deadline = tokio::time::Instant::now() + dur;
        let mut evs = Vec::new();
        while evs.len() < want {
            match rx.try_recv() {
                Ok(ev) => {
                    let hit = match &ev {
                        RcEventDto::ControlledStart { peer } | RcEventDto::ControlledStop { peer, .. } => {
                            peer == tag
                        }
                        RcEventDto::InjectError { .. } => keep_inject_err,
                    };
                    if hit {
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
    async fn wait_actions(mock: &Arc<InjectorMock>, want: usize, dur: Duration) -> Vec<RcAction> {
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

    #[tokio::test]
    async fn duplex_inject_sequence() {
        let mock = InjectorMock::new();
        let conv = Arc::new(RcConverter::new(mock.clone()));
        let mut rx = subscribe_rc_bus().unwrap();
        let (task, mut client) = setup_conv(conv.clone(), "peer-c@abc", None).await;

        // 控制方写入事件序列：移动/左键按下/字符键/HID 修饰键/滚轮/左键释放
        let seq = [
            r#"{"t":"mm","x":0.5,"y":0.5}"#,
            r#"{"t":"md","x":0.5,"y":0.5,"b":0}"#,
            r#"{"t":"kd","ch":"x"}"#,
            r#"{"t":"kd","hid":225}"#, // 0xE1 Shift
            r#"{"t":"ku","hid":225}"#,
            r#"{"t":"mw","dy":3}"#,
            r#"{"t":"ku","ch":"x"}"#,
            r#"{"t":"mu","x":0.5,"y":0.5,"b":0}"#,
        ];
        for json in seq {
            client.send(env_frame(json)).await.unwrap();
        }

        let want = vec![
            RcAction::MouseMoveAbs { x: 400, y: 300 },
            RcAction::MouseMoveAbs { x: 400, y: 300 }, // md 先移动
            RcAction::ButtonDown { b: 0 },
            RcAction::KeyDown { ch: Some('x'), hid: None },
            RcAction::KeyDown { ch: None, hid: Some(0xE1) },
            RcAction::KeyUp { ch: None, hid: Some(0xE1) },
            RcAction::Scroll { dy: 3 },
            RcAction::KeyUp { ch: Some('x'), hid: None },
            RcAction::MouseMoveAbs { x: 400, y: 300 }, // mu 先移动
            RcAction::ButtonUp { b: 0 },
        ];
        assert_eq!(wait_actions(&mock, want.len(), Duration::from_secs(3)).await, want);

        // 控制方 CLOSE → 被控端会话结束
        client.send(Frame::close("").expect("close 构造")).await.unwrap();
        drop(client); // 写半部释放 → 对端 EOF 兜底

        let evs = recv_filtered(&mut rx, "peer-c@abc", 2, Duration::from_secs(3), false).await;
        assert!(matches!(&evs[0], RcEventDto::ControlledStart { peer } if peer == "peer-c@abc"));
        let RcEventDto::ControlledStop { peer, reason } = &evs[1] else {
            panic!("应收到 ControlledStop: {evs:?}");
        };
        assert_eq!(peer, "peer-c@abc");
        assert_eq!(reason, "控制方已结束控制");

        tokio::time::timeout(Duration::from_secs(3), task)
            .await
            .expect("open 未按时结束")
            .expect("任务 panic")
            .expect("open 返回 Err");
        assert_eq!(conv.controlled_count(), 0);
    }

    #[tokio::test]
    async fn duplex_violation_disconnect() {
        let mock = InjectorMock::new();
        let conv = Arc::new(RcConverter::new(mock));
        let mut rx = subscribe_rc_bus().unwrap();

        let hits = Arc::new(AtomicU32::new(0));
        let cb = {
            let hits = hits.clone();
            Arc::new(move |_msg: String| hits.fetch_add(1, Ordering::SeqCst) + 1 >= 3)
                as Arc<dyn Fn(String) -> bool + Send + Sync>
        };

        let (task, mut client) = setup_conv(conv.clone(), "peer-v@abc", Some(cb)).await;
        for _ in 0..3 {
            client.send(env_frame(r#"{"t":"xx"}"#)).await.unwrap();
        }

        let evs = recv_filtered(&mut rx, "peer-v@abc", 2, Duration::from_secs(3), false).await;
        assert!(matches!(&evs[0], RcEventDto::ControlledStart { .. }));
        let RcEventDto::ControlledStop { reason, .. } = &evs[1] else {
            panic!("应收到 ControlledStop: {evs:?}");
        };
        assert!(reason.contains("违规"), "reason={reason}");
        assert_eq!(hits.load(Ordering::SeqCst), 3, "违规计数应达 3");

        tokio::time::timeout(Duration::from_secs(3), task)
            .await
            .expect("open 未按时结束")
            .expect("任务 panic")
            .expect("open 返回 Err");
        assert_eq!(conv.controlled_count(), 0, "会话应已双清");
    }

    #[tokio::test]
    async fn duplex_inject_fail_disconnect() {
        let mock = InjectorMock::new();
        mock.fail_n(5);
        let conv = Arc::new(RcConverter::new(mock));
        let mut rx = subscribe_rc_bus().unwrap();
        let (task, mut client) = setup_conv(conv.clone(), "peer-f@abc", None).await;

        for _ in 0..5 {
            client.send(env_frame(r#"{"t":"kd","ch":"a"}"#)).await.unwrap();
        }

        // ControlledStart + 5 条 InjectError + ControlledStop（RC-004 断连）
        let evs = recv_filtered(&mut rx, "peer-f@abc", 7, Duration::from_secs(3), true).await;
        assert!(matches!(&evs[0], RcEventDto::ControlledStart { .. }));
        for ev in &evs[1..6] {
            assert!(matches!(ev, RcEventDto::InjectError { .. }), "ev={ev:?}");
        }
        let RcEventDto::ControlledStop { reason, .. } = &evs[6] else {
            panic!("应收到 ControlledStop: {evs:?}");
        };
        assert!(reason.contains("RC-004"), "reason={reason}");

        tokio::time::timeout(Duration::from_secs(3), task)
            .await
            .expect("open 未按时结束")
            .expect("任务 panic")
            .expect("open 返回 Err");
        assert_eq!(conv.controlled_count(), 0, "会话应已双清");
    }
}
