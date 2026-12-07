//! rc 绑定包（批次③）：`/peercap/rc/1.0.0` FFI 泵模式远控输入事件承载（PF v1.8 §8.7.5）。
//!
//! 方向语义（对齐 chat：无角色协商信封，open 即事件流）：
//! - 被控端（拨入）：converter 注册（data_fn 泵模式）→ open → ControlledStart 事件上抛
//!   （弹窗提示）→ 读循环逐信封解析 → 限速（240 事件/秒滑动窗口）→ 归一化坐标换算 →
//!   enigo 注入；非法信封违规计数 3 次断连（FR-SESS-04，FFI 治理面）；注入失败上抛
//!   InjectError 引导事件，连续失败 5 次断会话；CLOSE/EOM/对端 EOF → ControlledStop 上抛
//! - 控制端（拨出）：rc_control 拨号建会话（open_tunnel Pumped）→ rc_send_event 逐事件
//!   发信封；rc_stop_control 主动拆除（ffi_session_close 发 CLOSE）；drain 任务耗干
//!   帧防积压，会话关闭（对端 CLOSE/EOF）且表中仍登记时上抛 ControlledLost
//!   （ticket 02 断连感知：观看窗立即收口；异常退出无通知路径仍回退发送失败感知，
//!   事件迟到时 Flutter 侧按 _rcOk 去重不双重提示）
//! - 一键断开（被控端）：rc_disconnect 遍历全部被控会话先记原因再拆除（对齐 chat
//!   FR-SESS-08 撤销路径）
//!
//! 信封（DATA payload）：`[len u32 LE][UTF-8 JSON]`，事件集 v2.0 十一类（PF v2.0 §8.7.5）：
//! `{"t":"mm","x","y"}`（0-1 归一化）/ `{"t":"md"|"mu","x","y","b"}`（0左1右2中）/
//! `{"t":"mw","dy":i32}` / `{"t":"kd"|"ku","ch","hid"}`（至少其一，无 mods——
//! 修饰键独立 kd/ku 序列；hid = USB HID 键盘 usage 值）/
//! `{"t":"td"|"tm"|"tu","x","y"}`（触摸三件套，被控端映射 = 左键三件套，触摸即左键）/
//! `{"t":"pz","s":<f32>0>}`（捏合缩放：Ctrl 按住+滚轮±1 逐档循环，每 0.5 步进一档）/
//! `{"t":"mk","code":<u8 1~8>}`（媒体键：1=播放/暂停 2=下一曲 3=上一曲 4=音量+
//! 5=音量- 6=静音 7=亮度+ 8=亮度-）。
//!
//! 错误段位（RC-00x）：001 拨号失败 / 002 无会话 / 003 发送失败 /
//! 004 注入失败 / 005 信封非法。

use std::collections::{HashMap, VecDeque};
use std::ffi::{c_char, c_void};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use crate::api::{cstr, node, peer_addr_of, short_id_of};
use crate::bus::Bus;
use crate::chat::{SessionQueue, FLAG_EOM, KIND_CLOSE, KIND_DATA};
use crate::ffi::{self, ConverterCbs, SessionDataCbs};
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

/// HID 修饰键 Control usage（pz 捏合注入用；rinj hid_to_key 0xE0 → enigo Control）
const HID_CTRL: u32 = 0xE0;

/// rc 事件（RC_BUS；被控端收会话与注入事件，控制端收对端断开通知——ticket 02）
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
    /// 控制端视角：被控端已断开本控制会话（对端 CLOSE / 连接断开；观看窗
    /// 立即收口 rcCtl，对齐 cast watchEnded 口径。本地 rc_stop_control 不发——
    /// 那是用户主动行为，drain 退出时表中已无登记可区分）
    ControlledLost {
        /// 被控端设备代码
        peer: String,
    },
}

/// 事件总线（被控端 pump 与测试共用）
static RC_BUS: OnceLock<Bus<RcEventDto>> = OnceLock::new();
/// 全局 rc 状态（init 注册时存入；rc_control/rc_send_event 使用）
static RC_STATE: OnceLock<Arc<RcState>> = OnceLock::new();

fn rc_bus() -> &'static Bus<RcEventDto> {
    RC_BUS.get_or_init(|| Bus::new(64))
}

fn rc_state() -> anyhow::Result<Arc<RcState>> {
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

/// 线上事件（信封解析产物，PF v2.0 §8.7.5 十一类）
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
    /// 触摸按下（触摸即左键，PF v2.0 TwinDesk 口径）
    TouchDown { x: f64, y: f64 },
    /// 触摸移动
    TouchMove { x: f64, y: f64 },
    /// 触摸抬起
    TouchUp { x: f64, y: f64 },
    /// 捏合缩放（s>1 放大 / s<1 缩小，恒 >0）
    Pinch { s: f32 },
    /// 媒体键（code 白名单 1~8）
    MediaKey { code: u8 },
}

/// 编码 DATA 信封 payload：`[len u32 LE][JSON UTF-8]`
pub(crate) fn encode_payload(payload_json: &str) -> Vec<u8> {
    let mut payload = Vec::with_capacity(4 + payload_json.len());
    payload.extend_from_slice(&(payload_json.len() as u32).to_le_bytes());
    payload.extend_from_slice(payload_json.as_bytes());
    payload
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
        // 触摸三件套（x/y 归一化校验与 mm 一致）
        "td" | "tm" | "tu" => {
            let (x, y) = (f01(&v, "x")?, f01(&v, "y")?);
            Ok(match t {
                "td" => RcEvent::TouchDown { x, y },
                "tm" => RcEvent::TouchMove { x, y },
                _ => RcEvent::TouchUp { x, y },
            })
        }
        // 捏合缩放（s>0；f32 有限性校验防 f64→f32 溢出 inf）
        "pz" => {
            let s = v.get("s").and_then(|x| x.as_f64()).ok_or("pz 缺 s 或非数字")?;
            if s <= 0.0 {
                return Err("pz s 必须大于 0".into());
            }
            let s = s as f32;
            if !s.is_finite() {
                return Err("pz s 超出 f32 范围".into());
            }
            Ok(RcEvent::Pinch { s })
        }
        // 媒体键（code 白名单 1~8）
        "mk" => {
            let code = v
                .get("code")
                .and_then(|c| c.as_u64())
                .ok_or("mk 缺 code 或非法")?;
            let code = u8::try_from(code)
                .ok()
                .filter(|c| (1..=8).contains(c))
                .ok_or("mk code 越界（白名单 1-8）")?;
            Ok(RcEvent::MediaKey { code })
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

// ---------- FFI 泵模式状态 ----------

/// 被控端会话条目（队列 + 拆除原因；一键断开/Gate 撤回先记原因再拆，ControlledStop 文案取此）
pub(crate) struct ControlledSession {
    /// 控制方设备代码（ControlledStart/Stop 事件字段）
    pub(crate) peer: String,
    /// FFI 泵共享队列
    pub(crate) q: Arc<SessionQueue>,
    /// 拆除原因（关闭回调携带 / 一键断开先行记录）
    pub(crate) reason: Mutex<String>,
}

/// rc 全局状态：注入器 + 控制端会话表 + 被控端会话表 + 拨号串行化
#[flutter_rust_bridge::frb(ignore)]
pub struct RcState {
    injector: Arc<dyn InputInjector>,
    /// 控制端会话表：对端设备代码 → 队列（rc_send_event 复用）
    sessions: Mutex<HashMap<String, Arc<SessionQueue>>>,
    /// 被控端会话表：session_id → 条目（一键断开/close 回调定位用）
    controlled: Mutex<HashMap<String, Arc<ControlledSession>>>,
    /// 拨号串行化（防并发 rc_control 双拨对端产生双会话）
    dial_guard: tokio::sync::Mutex<()>,
}

impl RcState {
    fn new(injector: Arc<dyn InputInjector>) -> Self {
        Self {
            injector,
            sessions: Mutex::new(HashMap::new()),
            controlled: Mutex::new(HashMap::new()),
            dial_guard: tokio::sync::Mutex::new(()),
        }
    }

    /// 控制端会话表查询（rc_control 双检）
    pub fn has_session(&self, peer_short: &str) -> bool {
        self.sessions.lock().unwrap().contains_key(peer_short)
    }

    /// 被控端会话数（测试断言一键断开清表）
    pub fn controlled_count(&self) -> usize {
        self.controlled.lock().unwrap().len()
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
            // 触摸三件套 = 左键三件套（td 按下 / tm 移动 / tu 释放，ToDesk 口径）
            RcEvent::TouchDown { x, y } => {
                let (w, h) = self.injector.display_size()?;
                self.injector.perform(&RcAction::MouseMoveAbs {
                    x: to_abs(*x, w),
                    y: to_abs(*y, h),
                })?;
                self.injector.perform(&RcAction::ButtonDown { b: 0 })
            }
            RcEvent::TouchMove { x, y } => {
                let (w, h) = self.injector.display_size()?;
                self.injector.perform(&RcAction::MouseMoveAbs {
                    x: to_abs(*x, w),
                    y: to_abs(*y, h),
                })
            }
            RcEvent::TouchUp { x, y } => {
                let (w, h) = self.injector.display_size()?;
                self.injector.perform(&RcAction::MouseMoveAbs {
                    x: to_abs(*x, w),
                    y: to_abs(*y, h),
                })?;
                self.injector.perform(&RcAction::ButtonUp { b: 0 })
            }
            // 捏合缩放：Ctrl 按住 + 滚轮 ±1 + Ctrl 释放，逐档循环；
            // 步数折算（PF v2.0 实现口径：每 0.5 步进一档，基线 1.0 中性——
            // s=1.0 无缩放不打档；ceil 保证轻微捏合至少 1 步）
            RcEvent::Pinch { s } => {
                let steps = (((*s - 1.0).abs() / 0.5).ceil()) as u32;
                let dy = if *s > 1.0 { 1 } else { -1 };
                let ctrl = Some(HID_CTRL);
                for _ in 0..steps {
                    self.injector.perform(&RcAction::KeyDown { ch: None, hid: ctrl })?;
                    self.injector.perform(&RcAction::Scroll { dy })?;
                    self.injector.perform(&RcAction::KeyUp { ch: None, hid: ctrl })?;
                }
                Ok(())
            }
            RcEvent::MediaKey { code } => {
                self.injector.perform(&RcAction::MediaKey { code: *code })
            }
        }
    }

    /// 违规上报（FFI 治理面，仅入站会话有效；返回 true = 超限须再 session_close 断连）
    fn report_violation(&self, q: &SessionQueue, msg: &str) -> bool {
        let session = q.session_raw();
        if session == 0 {
            return false;
        }
        match cstr(msg) {
            Ok(k) => {
                let rc = unsafe { ffi::ffi_session_report_violation(session, k.as_ptr()) };
                rc == 1
            }
            Err(_) => false,
        }
    }

    /// 被控端读循环：逐信封注入；返回（结束原因，是否需本地拆除）。
    /// EOF（close_fn 已触发）/对端 CLOSE/EOM → 基座泵自行收尾（不 close）；
    /// 违规超限（RC-005）/注入失败（RC-004）→ 本地主动拆除。
    async fn pump_controlled(
        &self,
        q: &SessionQueue,
        tear_reason: &Mutex<String>,
    ) -> (String, bool) {
        let mut rate = RateWindow::new(RATE_MAX_EVENTS, RATE_WINDOW);
        let mut fail_streak = 0u32;
        loop {
            let Some((kind, flags, payload)) = q.pop().await else {
                // EOF 或本地强拆：原因取先行记录（一键断开/Gate 撤回），无记录 = 连接断开
                let r = tear_reason.lock().unwrap().clone();
                return (if r.is_empty() { "连接断开".into() } else { r }, false);
            };
            match kind {
                KIND_DATA => {
                    match parse_event(&payload) {
                        Ok(ev) => {
                            rate.acquire().await;
                            if let Err(msg) = self.apply(&ev).await {
                                fail_streak += 1;
                                rc_bus().publish(RcEventDto::InjectError {
                                    message: msg.to_string(),
                                });
                                if fail_streak >= MAX_INJECT_FAILS {
                                    return ("连续注入失败断开（RC-004）".into(), true);
                                }
                            } else {
                                fail_streak = 0;
                            }
                        }
                        Err(detail) => {
                            // 非法信封：违规计数（累计 3 次断连 FR-SESS-04）
                            if self.report_violation(
                                q,
                                &format!("RC-005 信封非法: {detail}"),
                            ) {
                                return (
                                    "协议违规断连（RC-005 违规累计 3 次）".into(),
                                    true,
                                );
                            }
                        }
                    }
                    if flags & FLAG_EOM != 0 {
                        return ("控制方已结束控制".into(), false);
                    }
                }
                KIND_CLOSE => return ("控制方已结束控制".into(), false),
                _ => {} // Ping/Meta 等 rc v1 不处理，忽略
            }
        }
    }

    /// 被控端会话任务：pump → 本地拆除（如需）→ 双清 → ControlledStop 上抛
    /// （in_open 蹦床与模块测试共用入口）
    pub(crate) async fn controlled_session_task(
        state: Arc<RcState>,
        sid: String,
        cs: Arc<ControlledSession>,
    ) {
        let (reason, need_close) =
            state.pump_controlled(&cs.q, &cs.reason).await;
        if need_close {
            cs.q.shutdown(&reason).await;
        }
        state.controlled.lock().unwrap().remove(&sid);
        rc_bus().publish(RcEventDto::ControlledStop { peer: cs.peer.clone(), reason });
    }

    /// 控制端 drain：耗干入站帧防积压，退出清表。
    /// ticket 02 断连感知——收口即发布 ControlledLost（表中仍登记同一队列 =
    /// 非本地主动拆除；rc_stop_control 先 remove 再 shutdown，届时 remove 返回
    /// None 防误报）。两条结束路径：
    /// - pop 到 CLOSE 帧：对端主动通知（rc_disconnect/q.shutdown 口径），立即
    ///   break 收口，不等 close_fn（基座异步处理实测可晚于 1s）；
    /// - pop 返回 None：对端 EOF / close_fn mark_closed（异常断开路径）。
    async fn drain_out(&self, peer: String, q: Arc<SessionQueue>) {
        while let Some((kind, _, _)) = q.pop().await {
            if kind == KIND_CLOSE {
                break; // 对端会话结束通知，CLOSE 后无有效业务帧
            }
        }
        let prev = self.sessions.lock().unwrap().remove(&peer);
        if prev.as_ref().is_some_and(|p| Arc::ptr_eq(p, &q)) {
            rc_bus().publish(RcEventDto::ControlledLost { peer });
        }
    }
}

// ---------- FFI 蹦床 ----------

// 出站（ud = Arc<SessionQueue>，open_tunnel 先行装配）
unsafe extern "C" fn rc_out_data(
    ud: *mut c_void, _session: u64, kind: u8, flags: u8, data: *const u8, len: u32,
) {
    let q = unsafe { &*(ud as *const SessionQueue) };
    let payload =
        if data.is_null() || len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(data, len as usize) } };
    q.push(kind, flags, payload);
}

unsafe extern "C" fn rc_out_close(ud: *mut c_void, _session: u64, _err: *const c_char) {
    let q = unsafe { &*(ud as *const SessionQueue) };
    if q.mark_closed() {
        drop(unsafe { Arc::from_raw(ud as *const SessionQueue) });
    }
}

// 入站（ud = RcState 静态指针，converter 永驻进程）
unsafe extern "C" fn rc_in_open(ud: *mut c_void, session: u64, ctx_json: *const c_char) {
    let state = unsafe { &*(ud as *const RcState) };
    let Ok(ctx) = (unsafe { std::ffi::CStr::from_ptr(ctx_json) }).to_str()
        .map(|s| serde_json::from_str::<serde_json::Value>(s))
        .unwrap_or_else(|_| Ok(serde_json::Value::Null))
    else {
        return;
    };
    let peer_full = ctx.get("peer").and_then(|v| v.as_str()).unwrap_or("");
    if peer_full.is_empty() {
        return; // 无 peer 无法归属，放弃消费（会话随基座泵自行收尾）
    }
    let from = short_id_of(peer_full).unwrap_or_else(|| peer_full.to_string());
    let q = Arc::new(SessionQueue::new());
    q.session.store(session, Ordering::SeqCst);
    let sid = session.to_string();
    // 登记/data/close 三处统一用基座回调 session 句柄做 key：ctx.session_id 是
    // 转换器内部序号，与 FFI 回调 session 是不同 ID 空间（曾致入站数据帧查表
    // 落空被丢，e2e body④ 违规断连用例暴露）
    let cs = Arc::new(ControlledSession {
        peer: from.clone(),
        q: q.clone(),
        reason: Mutex::new(String::new()),
    });
    state.controlled.lock().unwrap().insert(sid.clone(), cs.clone());
    rc_bus().publish(RcEventDto::ControlledStart { peer: from });
    // 读循环接管（回调线程经 init 存入的 Handle spawn）；退出双清 + ControlledStop
    crate::api::spawn_task(async move {
        // 读循环需要 Arc<RcState>：从 init 装配的全局句柄取（ud 泄漏指针不可
        // Arc::from_raw，那会消耗托管引用使后续回调悬垂）
        if let Some(st) = RC_STATE.get() {
            RcState::controlled_session_task(st.clone(), sid, cs).await;
        }
    });
}

unsafe extern "C" fn rc_in_data(
    ud: *mut c_void, session: u64, kind: u8, flags: u8, data: *const u8, len: u32,
) {
    let state = unsafe { &*(ud as *const RcState) };
    let payload =
        if data.is_null() || len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(data, len as usize) } };
    if let Some(cs) = state.controlled.lock().unwrap().get(&session.to_string()).cloned() {
        cs.q.push(kind, flags, payload);
    }
}

unsafe extern "C" fn rc_in_close(ud: *mut c_void, session: u64, err: *const c_char) {
    let state = unsafe { &*(ud as *const RcState) };
    if let Some(cs) = state.controlled.lock().unwrap().get(&session.to_string()).cloned() {
        // 基座拆除原因（Gate 撤回/违规强拆文案）先行记录，ControlledStop 取此
        if !err.is_null() {
            let msg = unsafe { std::ffi::CStr::from_ptr(err) }.to_string_lossy().to_string();
            if !msg.is_empty() {
                *cs.reason.lock().unwrap() = msg;
            }
        }
        cs.q.mark_closed();
    }
}

// ---------- init 注册 + 顶层 API ----------

/// init 注册入口（api.rs init_with_ports 装配时调用；ud = RcState 泄漏指针）。
/// 注入器构造失败（如 macOS 无辅助功能权限）不阻断 init：降级 FailInjector，
/// 注入报 RC-004 引导文案（用户决议 2026-12-03）
pub(crate) fn init_state(registry: u64) -> anyhow::Result<()> {
    let injector: Arc<dyn InputInjector> = match EnigoInjector::new() {
        Ok(e) => Arc::new(e),
        Err(e) => Arc::new(FailInjector(e.to_string())),
    };
    let state = Arc::new(RcState::new(injector));
    let ud = Arc::into_raw(state.clone()) as *mut RcState as *mut c_void;
    let cbs = ConverterCbs {
        open_fn: Some(rc_in_open),
        data_fn: Some(rc_in_data),
        close_fn: Some(rc_in_close),
    };
    ffi::check(
        unsafe { ffi::ffi_registry_register_converter(registry, cstr(RC_PROTO)?.as_ptr(), cbs, ud) },
        "rc 转换器注册",
    )?;
    let _ = RC_STATE.set(state);
    Ok(())
}

/// 控制端：与被控端建立控制会话（已存在则幂等复用）
pub async fn rc_control(short_id: String) -> anyhow::Result<()> {
    let state = rc_state()?;
    if state.has_session(&short_id) {
        return Ok(());
    }
    // 拨号路径（串行化防并发双拨产生双会话）；双检防等待期间另一请求已建会话
    let _guard = state.dial_guard.lock().await;
    if state.has_session(&short_id) {
        return Ok(());
    }
    let node = node()?;
    let addr = peer_addr_of(node, &short_id, DIAL_TIMEOUT)
        .await
        .map_err(|e| anyhow::anyhow!("RC-001 拨号失败: {e}"))?;
    let q = Arc::new(SessionQueue::new());
    // Pumped：帧可在 open_tunnel 返回前到达 → 回调 ud 先行装配
    // （裸指针不可跨 spawn_blocking：以 usize 携带、闭包内还原）
    let ud = Arc::into_raw(q.clone()) as *mut SessionQueue as *mut c_void as usize;
    let cbs = SessionDataCbs { data_fn: Some(rc_out_data), close_fn: Some(rc_out_close) };
    let (a, p, t) = (cstr(&addr)?, cstr(RC_PROTO)?, cstr("*")?);
    // 句柄在闭包内声明并返回带出（u64 是 Copy，外层变量经 move 捕获的是副本，写不回去）
    let (rc, sess) = tokio::task::spawn_blocking(move || unsafe {
        let mut sess = 0u64;
        let rc = ffi::ffi_open_tunnel(
            node, a.as_ptr(), p.as_ptr(), t.as_ptr(),
            DIAL_TIMEOUT.as_millis() as u64, cbs, ud as *mut c_void, &mut sess,
        );
        (rc, sess)
    })
    .await
    .map_err(|e| anyhow::anyhow!("RC-001 拨号任务失败: {e}"))?;
    ffi::check(rc, "ffi_open_tunnel").map_err(|e| anyhow::anyhow!("RC-001 拨号失败: {e}"))?;
    q.session.store(sess, Ordering::SeqCst);
    state.sessions.lock().unwrap().insert(short_id.clone(), q.clone());
    // 控制端 v1 不读事件：drain 耗干到关闭（退出清表）
    let st = state.clone();
    let peer = short_id.clone();
    crate::api::spawn_task(async move {
        st.drain_out(peer, q).await;
    });
    Ok(())
}

/// 控制端：发送一条输入事件（payload 为事件 JSON 文本，控制端只打包信封）
pub async fn rc_send_event(short_id: String, payload: String) -> anyhow::Result<()> {
    let state = rc_state()?;
    // 边界校验：JSON 合法才发（避免浪费对端违规计数）
    if serde_json::from_str::<serde_json::Value>(&payload).is_err() {
        anyhow::bail!("RC-003 事件 JSON 非法");
    }
    let q = state
        .sessions
        .lock()
        .unwrap()
        .get(&short_id)
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("RC-002 与 {short_id} 无控制会话"))?;
    let frame = encode_payload(&payload);
    q.write(KIND_DATA, 0, &frame)
        .await
        .map_err(|e| anyhow::anyhow!("RC-003 事件发送失败: {e}"))?;
    Ok(())
}

/// 控制端：主动停止对某对端的控制（ffi_session_close 发 CLOSE → 对端 ControlledStop）
pub async fn rc_stop_control(short_id: String) -> anyhow::Result<()> {
    let state = rc_state()?;
    let q = state
        .sessions
        .lock()
        .unwrap()
        .remove(&short_id)
        .ok_or_else(|| anyhow::anyhow!("RC-002 与 {short_id} 无控制会话"))?;
    // 发 CLOSE + 停泵；对端收 CLOSE 帧结束会话（reason 文案对端固定）
    q.shutdown("本地停止").await;
    Ok(())
}

/// 被控端：一键断开全部控制会话（先记原因再拆除，FR-SESS-08）
pub async fn rc_disconnect() -> anyhow::Result<()> {
    let state = rc_state()?;
    let items: Vec<(String, Arc<ControlledSession>)> = state
        .controlled
        .lock()
        .unwrap()
        .iter()
        .map(|(sid, cs)| (sid.clone(), cs.clone()))
        .collect();
    if items.is_empty() {
        anyhow::bail!("RC-002 当前无被控会话");
    }
    for (_sid, cs) in items {
        // 原因先行记录（pump EOF 分支取此文案，保证 reason 稳定为「一键断开」）；
        // shutdown 发 CLOSE（控制端 drain 感知）+ 本地停泵
        *cs.reason.lock().unwrap() = "一键断开".into();
        cs.q.shutdown("一键断开").await;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rinj::InputInjector;

    /// mock 注入器：记录动作序列（apply 映射断言粒度；1000×500 全幅）
    struct MockInjector {
        actions: std::sync::Mutex<Vec<RcAction>>,
    }

    impl MockInjector {
        fn new() -> Arc<Self> {
            Arc::new(Self { actions: std::sync::Mutex::new(Vec::new()) })
        }
        fn taken(&self) -> Vec<RcAction> {
            self.actions.lock().unwrap().clone()
        }
    }

    impl InputInjector for MockInjector {
        fn display_size(&self) -> anyhow::Result<(f64, f64)> {
            Ok((1000.0, 500.0))
        }
        fn perform(&self, action: &RcAction) -> anyhow::Result<()> {
            self.actions.lock().unwrap().push(action.clone());
            Ok(())
        }
    }

    /// 构造完整信封（[len u32 LE][JSON]，parse_event 输入口径）
    fn env(json: &str) -> Vec<u8> {
        let mut p = (json.len() as u32).to_le_bytes().to_vec();
        p.extend_from_slice(json.as_bytes());
        p
    }

    // ---------- parse_event：v2.0 新五类 ----------

    #[test]
    fn parse_touch_triple_ok() {
        assert_eq!(
            parse_event(&env(r#"{"t":"td","x":0.1,"y":0.9}"#)).unwrap(),
            RcEvent::TouchDown { x: 0.1, y: 0.9 }
        );
        assert_eq!(
            parse_event(&env(r#"{"t":"tm","x":0.5,"y":0.5}"#)).unwrap(),
            RcEvent::TouchMove { x: 0.5, y: 0.5 }
        );
        assert_eq!(
            parse_event(&env(r#"{"t":"tu","x":0.3,"y":0.7}"#)).unwrap(),
            RcEvent::TouchUp { x: 0.3, y: 0.7 }
        );
    }

    #[test]
    fn parse_touch_coord_invalid() {
        // 越界 / 缺字段（x/y 校验与 mm 一致，非法走 RC-005）
        assert!(parse_event(&env(r#"{"t":"tm","x":1.5,"y":0.5}"#)).is_err());
        assert!(parse_event(&env(r#"{"t":"td","x":-0.1,"y":0.5}"#)).is_err());
        assert!(parse_event(&env(r#"{"t":"tu","x":0.5}"#)).is_err());
    }

    #[test]
    fn parse_pinch_ok_and_invalid() {
        assert_eq!(
            parse_event(&env(r#"{"t":"pz","s":2.5}"#)).unwrap(),
            RcEvent::Pinch { s: 2.5 }
        );
        assert_eq!(
            parse_event(&env(r#"{"t":"pz","s":0.5}"#)).unwrap(),
            RcEvent::Pinch { s: 0.5 }
        );
        // s ≤ 0 / 非数字 / 缺字段 = RC-005（PF v2.0 §8.7.5）
        for bad in [
            r#"{"t":"pz","s":0}"#,
            r#"{"t":"pz","s":-1}"#,
            r#"{"t":"pz","s":"x"}"#,
            r#"{"t":"pz"}"#,
        ] {
            assert!(parse_event(&env(bad)).is_err(), "{bad}");
        }
    }

    #[test]
    fn parse_media_key_whitelist() {
        for code in 1..=8u8 {
            let payload = env(&format!(r#"{{"t":"mk","code":{code}}}"#));
            assert_eq!(parse_event(&payload).unwrap(), RcEvent::MediaKey { code });
        }
        // 出白名单 / 非数字 / 缺字段 = RC-005
        for bad in [0u64, 9, 255, 1 << 20] {
            let payload = env(&format!(r#"{{"t":"mk","code":{bad}}}"#));
            assert!(parse_event(&payload).is_err(), "code={bad}");
        }
        assert!(parse_event(&env(r#"{"t":"mk"}"#)).is_err());
        assert!(parse_event(&env(r#"{"t":"mk","code":-1}"#)).is_err());
    }

    // ---------- apply：新五类注入映射 ----------

    #[tokio::test]
    async fn apply_touch_maps_to_left_button_triple() {
        let mock = MockInjector::new();
        let st = RcState::new(mock.clone());
        st.apply(&RcEvent::TouchDown { x: 0.25, y: 0.5 }).await.unwrap();
        st.apply(&RcEvent::TouchMove { x: 0.5, y: 0.5 }).await.unwrap();
        st.apply(&RcEvent::TouchUp { x: 0.75, y: 0.5 }).await.unwrap();
        // 触摸即左键：td = 移动+按下、tm = 移动、tu = 移动+释放
        assert_eq!(
            mock.taken(),
            vec![
                RcAction::MouseMoveAbs { x: 250, y: 250 },
                RcAction::ButtonDown { b: 0 },
                RcAction::MouseMoveAbs { x: 500, y: 250 },
                RcAction::MouseMoveAbs { x: 750, y: 250 },
                RcAction::ButtonUp { b: 0 },
            ]
        );
    }

    #[tokio::test]
    async fn apply_pinch_steps_by_half_tier() {
        let mock = MockInjector::new();
        let st = RcState::new(mock.clone());
        st.apply(&RcEvent::Pinch { s: 1.0 }).await.unwrap();
        assert!(mock.taken().is_empty(), "s=1.0 中性不打档");

        st.apply(&RcEvent::Pinch { s: 0.5 }).await.unwrap(); // 缩小 1 档
        st.apply(&RcEvent::Pinch { s: 2.0 }).await.unwrap(); // 放大 2 档
        let acts = mock.taken();
        // s=0.5：Ctrl down + 滚轮下 + Ctrl up
        assert_eq!(
            acts[0..3],
            [
                RcAction::KeyDown { ch: None, hid: Some(HID_CTRL) },
                RcAction::Scroll { dy: -1 },
                RcAction::KeyUp { ch: None, hid: Some(HID_CTRL) },
            ]
        );
        // s=2.0：两组 Ctrl+滚轮上循环
        assert_eq!(acts.len(), 9, "1 档缩小(3) + 2 档放大(6) = 9 动作");
        for i in 0..2 {
            let g = |k: usize| acts[3 + i * 3 + k].clone();
            assert_eq!(g(0), RcAction::KeyDown { ch: None, hid: Some(HID_CTRL) });
            assert_eq!(g(1), RcAction::Scroll { dy: 1 });
            assert_eq!(g(2), RcAction::KeyUp { ch: None, hid: Some(HID_CTRL) });
        }
    }

    #[tokio::test]
    async fn apply_media_key_passes_through() {
        let mock = MockInjector::new();
        let st = RcState::new(mock.clone());
        for code in 1..=8u8 {
            st.apply(&RcEvent::MediaKey { code }).await.unwrap();
        }
        assert_eq!(
            mock.taken(),
            (1..=8).map(|code| RcAction::MediaKey { code }).collect::<Vec<_>>()
        );
    }

    // ---------- drain_out：控制端断连感知三路径（ticket 02） ----------

    /// 1s 窗口收指定 peer 的 ControlledLost（三用例共用；收不到即 fail）
    async fn expect_lost(rx: &mut tokio::sync::broadcast::Receiver<RcEventDto>, peer_tag: &str) {
        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(1);
        loop {
            match rx.try_recv() {
                Ok(ref ev @ RcEventDto::ControlledLost { ref peer }) if peer == peer_tag => return,
                Ok(_) => continue,
                Err(tokio::sync::broadcast::error::TryRecvError::Empty) => {
                    assert!(tokio::time::Instant::now() < deadline, "未收到 ControlledLost");
                    tokio::time::sleep(std::time::Duration::from_millis(5)).await;
                }
                Err(e) => panic!("事件接收失败: {e}"),
            }
        }
    }

    /// CLOSE 帧路径：对端主动通知（rc_disconnect/q.shutdown 口径）→ 立即 break
    /// 收口发布，不等 close_fn（基座异步处理实测可晚于 1s）
    #[tokio::test]
    async fn drain_publishes_on_close_frame() {
        let st = RcState::new(MockInjector::new());
        let q = Arc::new(SessionQueue::new());
        st.sessions.lock().unwrap().insert("peerClose".into(), q.clone());
        let mut rx = subscribe_rc_bus().unwrap();
        q.push(KIND_CLOSE, 0, "一键断开".as_bytes());
        st.drain_out("peerClose".into(), q.clone()).await;
        expect_lost(&mut rx, "peerClose").await;
    }

    /// EOF/mark_closed 路径：close_fn 触发（对端 EOF）→ pop 返回 None → 表仍登记
    /// → 发布（异常断开兜底：发送失败感知之外的主动通知）
    #[tokio::test]
    async fn drain_publishes_on_eof_with_registered_session() {
        let st = RcState::new(MockInjector::new());
        let q = Arc::new(SessionQueue::new());
        st.sessions.lock().unwrap().insert("peerEof".into(), q.clone());
        let mut rx = subscribe_rc_bus().unwrap();
        q.mark_closed(); // 模拟 rc_out_close 触发
        st.drain_out("peerEof".into(), q.clone()).await;
        expect_lost(&mut rx, "peerEof").await;
    }

    /// 本地 stop 防误报：rc_stop_control 先 remove 再 shutdown → drain 退出时
    /// remove 返回 None → 不发布（用户主动行为不该收到"被断开"提示）。
    /// RC_BUS 进程级共享（测试并行），只过滤本测试 peer 标签防串扰
    #[tokio::test]
    async fn drain_no_publish_after_local_stop() {
        let st = RcState::new(MockInjector::new());
        let q = Arc::new(SessionQueue::new());
        st.sessions.lock().unwrap().insert("peerStop".into(), q.clone());
        let mut rx = subscribe_rc_bus().unwrap();
        st.sessions.lock().unwrap().remove("peerStop"); // 本地 stop 语义：先移表
        q.mark_closed();
        st.drain_out("peerStop".into(), q.clone()).await;
        // 100ms 窗口内无本 peer 事件即通过（防误报）
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        while let Ok(ev) = rx.try_recv() {
            assert!(
                !matches!(&ev, RcEventDto::ControlledLost { peer } if peer == "peerStop"),
                "本地 stop 不该发布 ControlledLost"
            );
        }
    }
}
