//! cast 绑定包（批次③）：`/peercap/cast/1.0.0` 上层屏幕共享（桌面三平台统一，FFI 承载）。
//!
//! 方向语义（基座 StreamCast，PF v1.6 §8.7.3）：
//! - 共享方（被看端）：cast_provide 经 ffi_cast_provide 注册 channel（=本端 short_id），
//!   观众接入/断开由基座 ev 泵经 viewer_fn 回调上抛（决议 4 弹窗）；采集线程经
//!   ffi_cast_sink_push 推裸 JPEG 帧（12B 头由基座 FrameSink 填）。
//! - 观看方：cast_watch 经 ffi_open_tunnel 拨号对端（target=channel=对端 short_id），
//!   发 META 信封 `{"op":"provide"}`（本机 viewer 消费对端 provide——基座 StreamCast
//!   run() 口径核实：对端 run_provider 接 channel=params，op="watch" 是对端 provider
//!   主动拨入推流路径，观看方拨号恒发 op="provide"）；DATA 帧经 ffi_cast_parse_header
//!   剥 12B 头后推帧流（Image.memory 渲染）；cast_stop_watch 发 CLOSE → 对端退出
//!   → ViewerLeft 双端停止（AC-4）。观看端不反馈帧（run_provider 空闲踢基于
//!   反馈帧超时——旧行为等价保持）。
//!
//! 档位（决议 1）：0=480p@10fps / 1=720p@15fps（默认）/ 2=1080p@15fps，JPEG q70。

use std::collections::HashMap;
use std::ffi::{c_char, c_void};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::api::{cstr, node, peer_addr_of, short_id_of};
use crate::bus::Bus;
use crate::ffi::{self, CastProvideCbs, SessionDataCbs, handle::LightHandle};
use crate::frb_generated::StreamSink;

/// 协议名（基座 StreamCast 注册名；Gate target=channel 名模式）
pub const CAST_PROTO: &str = "/peercap/cast/1.0.0";

/// 帧类型（ffi/mod.rs SessionDataCbs 注释口径）：META = 角色信封
pub(crate) const KIND_META: u8 = 0x05;

/// 12B 帧头长（stream u32 + seq u32 + ts_ms u32 LE；基座 CAST_HEADER_LEN）
const CAST_HEADER_LEN: usize = 12;

/// 成功码（ffi/mod.rs 未导出常量，数值口径与基座 error.rs 对齐）
const FFI_OK: i32 = 0;

/// 出站拨号/会话建立超时
const DIAL_TIMEOUT: Duration = Duration::from_secs(15);

/// cast 事件（CAST_BUS；共享方收 Viewer*，观看方收 WatchEnded，错误收 ProviderError）
#[derive(Debug, Clone)]
pub enum CastEventDto {
    /// 观众接入（共享方弹窗提示，决议 4）
    ViewerJoined {
        /// 观众设备代码
        peer: String,
    },
    /// 观众断开（共享方弹窗提示，决议 4）
    ViewerLeft {
        /// 观众设备代码
        peer: String,
    },
    /// 观看结束（对端 CLOSE/断连/主动停止）
    WatchEnded {
        /// 共享方设备代码
        peer: String,
        /// 结束原因（中文短语，UI 展示）
        reason: String,
    },
    /// 共享侧错误（采集初始化失败等；message 为引导文案）
    ProviderError {
        /// 错误描述（TCC 授权引导等）
        message: String,
    },
    /// 观看端 RTT 探测结果（PF v2.0 8.7.3：观看窗质量显示数据源）
    StatsRtt {
        /// 往返时延毫秒（本地 now - 发起 ts，时钟同源；负值钳 0）
        ms: i64,
    },
}

/// 一帧屏幕画面（FRAME_BUS → Dart Image.memory 渲染）
#[derive(Debug, Clone)]
pub struct CastFrameDto {
    /// 共享方设备代码
    pub from: String,
    /// 帧序号（12B 头 seq，单调递增）
    pub seq: u32,
    /// JPEG 编码字节（StreamSink zero-copy → Uint8List，spike 结论）
    pub data: Vec<u8>,
}

/// cast 事件总线（共享方/观看方共用，事件类型区分方向）
static CAST_BUS: OnceLock<Bus<CastEventDto>> = OnceLock::new();
/// 观看方向帧总线（读循环 → Dart 帧流）
static FRAME_BUS: OnceLock<Bus<CastFrameDto>> = OnceLock::new();

/// 观看会话共享态（会话级，SessionDataCbs ud = Arc 托管引用：open_tunnel 前先行装配，
/// close_fn 首次触发经 Arc::from_raw 释放；peer 供帧 from 字段归属）
struct WatchCtx {
    /// 共享方设备代码（CastFrameDto.from / WatchEnded.peer）
    peer: String,
    /// 基座会话句柄（写方向/主动关闭；0 = 未登记/已拆除）
    session: AtomicU64,
    /// 会话已关闭（close_fn 幂等释放 + 事件去重判据）
    closed: AtomicBool,
}

/// 观看会话表条目（cast_stop_watch 取会话句柄主动关闭）
struct WatchHandle {
    /// 会话共享态（与回调 ud 同源）
    ctx: Arc<WatchCtx>,
}

/// 本端共享句柄（provide 中）
struct ProvideHandle {
    /// channel 名（=本端 short_id）
    channel: String,
    /// 采集循环停止标志
    stop: Arc<AtomicBool>,
    /// 基座 FrameSink 句柄（RAII 保活不读取：cast_stop 时随句柄 Drop → ffi_handle_free；
    /// tier=None 测试路径所有权移交调用方，此处为 None）
    #[allow(dead_code)]
    sink: Option<LightHandle>,
}

struct CastState {
    /// 基座 CastHub 句柄（进程级永驻，与节点同生命周期；注册时被基座消费引用）
    hub: LightHandle,
    /// 本端共享句柄（None = 未共享）
    provide: Mutex<Option<ProvideHandle>>,
    /// 本端观看表（peer → 会话态）
    watches: Mutex<HashMap<String, WatchHandle>>,
    /// 运行时可调参数共享态（cast_update 写、capture_loop 循环头读；PF v2.0 8.7.3）
    params: Arc<CastParams>,
}

/// 运行时可调参数（画质档位/显示器中途调节，TwinDesk 口径；内部共享态不走 FRB 桥接）
#[derive(Default)]
#[flutter_rust_bridge::frb(ignore)]
struct CastParams {
    /// 档位：0=480p@10 / 1=720p@15 / 2=1080p@15
    tier: AtomicU32,
    /// 目标显示器 id（None=第一台；变化时 capture_loop 重枚举）
    screen_id: Mutex<Option<u32>>,
}

static CAST_STATE: OnceLock<Arc<CastState>> = OnceLock::new();

fn cast_bus() -> &'static Bus<CastEventDto> {
    CAST_BUS.get_or_init(|| Bus::new(64))
}

fn frame_bus() -> &'static Bus<CastFrameDto> {
    FRAME_BUS.get_or_init(|| Bus::new(256))
}

fn cast_state() -> anyhow::Result<Arc<CastState>> {
    CAST_STATE
        .get()
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("基座节点未初始化，请先调用 init"))
}

// ---------- 共享方回调（ud = null：静态总线自足，无悬垂面） ----------

/// 观众接入/断开（基座 ev 泵回调线程，须快速返回）；joined 非零 = 接入
unsafe extern "C" fn provide_viewer(_ud: *mut c_void, joined: i32, peer: *const c_char) {
    let Ok(p) = unsafe { std::ffi::CStr::from_ptr(peer) }.to_str() else { return };
    let peer = short_id_of(p).unwrap_or_else(|| p.to_string());
    cast_bus().publish(if joined != 0 {
        CastEventDto::ViewerJoined { peer }
    } else {
        CastEventDto::ViewerLeft { peer }
    });
}

/// 反馈空实现（v1 不展示延迟；基座 fb 泵照常排空防缓冲积压）
unsafe extern "C" fn provide_feedback(
    _ud: *mut c_void,
    _rtt_ms: u32,
    _loss_ppm: u32,
    _jitter_ms: u32,
    _buf_ms: u32,
) {
}

// ---------- init 注册 ----------

/// init 注册入口（api.rs init_with_ports 装配时调用）：基座 CastHub + StreamCast 注入。
/// hub 句柄进程级永驻（CastState 持 RAII，进程退出随状态释放）。
pub(crate) fn init_state(registry: u64) -> anyhow::Result<()> {
    let mut hub = 0u64;
    ffi::check(unsafe { ffi::ffi_cast_hub_new(&mut hub) }, "ffi_cast_hub_new")?;
    let hub = LightHandle::wrap(hub);
    ffi::check(
        unsafe { ffi::ffi_registry_register_cast(registry, hub.raw()) },
        "ffi_registry_register_cast",
    )?;
    CAST_STATE
        .set(Arc::new(CastState {
            hub,
            provide: Mutex::new(None),
            watches: Mutex::new(HashMap::new()),
            params: Arc::new(CastParams::default()),
        }))
        .map_err(|_| anyhow::anyhow!("cast 状态重复初始化"))?;
    Ok(())
}

// ---------- 共享方（被看端） ----------

/// 开启屏幕共享（决议 1 档位：0=480p@10 / 1=720p@15 / 2=1080p@15）。
/// screen_id：目标显示器（cast_screens 返回的 id；None=第一台，单屏兼容口径）。
/// 注册 channel（=本端 short_id）+ 启动采集循环直入基座 FrameSink；观众接入/断开
/// 经事件流上抛（ViewerJoined/ViewerLeft，决议 4 弹窗提示）。
pub async fn cast_provide(tier: u32, screen_id: Option<u32>) -> anyhow::Result<()> {
    cast_provide_inner(Some(tier), screen_id).await.map(|_| ())
}

/// 内部装配（tier=None 时只注册不采集，供测试注入假帧 / 本地预览扩展；
/// 返回基座 FrameSink 裸句柄，所有权移交调用方——ffi_handle_free 释放）
#[flutter_rust_bridge::frb(ignore)]
pub async fn cast_provide_inner(tier: Option<u32>, screen_id: Option<u32>) -> anyhow::Result<Option<u64>> {
    let st = cast_state()?;
    let channel = crate::api::short_id();
    let channel_c = cstr(&channel)?;
    let stop = Arc::new(AtomicBool::new(false));
    // 占位防并发注册（查重语义保持）；guard 不跨 await（FRB wrap_async 要求 future Send）
    {
        let mut g = st.provide.lock().unwrap();
        if g.is_some() {
            anyhow::bail!("本端已在屏幕共享中（cast_stop 后可重新开启）");
        }
        *g = Some(ProvideHandle { channel: channel.clone(), stop: stop.clone(), sink: None });
    }
    // 共享端注册（ffi_cast_provide 内部 block_on 建 ev/fb 泵 → spawn_blocking）；
    // ud = null：viewer_fn/feedback_fn 均不引用 ud，无悬垂面
    let hub_raw = st.hub.raw();
    let cbs = CastProvideCbs {
        feedback_fn: Some(provide_feedback),
        viewer_fn: Some(provide_viewer),
    };
    let sink = tokio::task::spawn_blocking(move || {
        let mut sink = 0u64;
        let rc = unsafe {
            ffi::ffi_cast_provide(hub_raw, channel_c.as_ptr(), cbs, std::ptr::null_mut(), &mut sink)
        };
        ffi::check(rc, "ffi_cast_provide")?;
        anyhow::Ok(sink)
    })
    .await
    .map_err(|e| anyhow::anyhow!("cast 注册任务失败: {e}"));
    let sink = match sink {
        Ok(Ok(s)) => s,
        Err(e) | Ok(Err(e)) => {
            *st.provide.lock().unwrap() = None; // 注册失败回滚占位（可重试）
            return Err(e);
        }
    };
    match tier {
        Some(t) => {
            // 写运行时参数初值（capture_loop 循环头读态基线）
            *st.params.screen_id.lock().unwrap() = screen_id;
            st.params.tier.store(t, Ordering::Release);
            spawn_capture(sink, st.params.clone(), stop.clone());
            *st.provide.lock().unwrap() =
                Some(ProvideHandle { channel, stop, sink: Some(LightHandle::wrap(sink)) });
            Ok(None)
        }
        None => {
            *st.provide.lock().unwrap() = Some(ProvideHandle { channel, stop, sink: None });
            Ok(Some(sink)) // 所有权移交调用方（测试注入路径）
        }
    }
}

/// 运行时调节（PF v2.0 8.7.3 v2.0 修订）：画质档位 / 显示器中途可调（TwinDesk 口径）。
/// 参数写入共享态，capture_loop 循环头逐帧读态生效；无活动 provide 时报错。
/// tier=None 且 screen_id=None 的调用为无操作（返回 Ok）。
pub fn cast_update(tier: Option<u32>, screen_id: Option<u32>) -> anyhow::Result<()> {
    let st = cast_state()?;
    st.provide.lock().unwrap().as_ref().ok_or_else(|| {
        anyhow::anyhow!("本端未在屏幕共享中（cast_provide 后方可调节画质/显示器）")
    })?;
    if let Some(t) = tier {
        st.params.tier.store(t, Ordering::Release);
    }
    if let Some(s) = screen_id {
        *st.params.screen_id.lock().unwrap() = Some(s);
    }
    Ok(())
}

/// 停止屏幕共享（stop 双端停止：注销 channel → 既有观众会话广播 Closed 退出；
/// sink 句柄随 Handle 释放，FrameSink drop → 泵收敛；采集循环随标志退出）
pub fn cast_stop() -> anyhow::Result<()> {
    let st = cast_state()?;
    let Some(handle) = st.provide.lock().unwrap().take() else {
        return Ok(()); // 幂等：未共享时无操作
    };
    handle.stop.store(true, Ordering::Release);
    let channel_c = cstr(&handle.channel)?;
    // 返回值是结果语义非错误码：1 = 本机持有并已拆，0 = 不持有（基座 stream_cast 口径）
    let taken =
        unsafe { ffi::ffi_cast_take_provider(st.hub.raw(), channel_c.as_ptr()) };
    anyhow::ensure!(taken == 0 || taken == 1, "ffi_cast_take_provider 失败: rc={taken}");
    drop(handle); // sink 句柄 RAII 释放
    Ok(())
}

// ---------- 观看方 ----------

/// 观看对端屏幕（决议 4：Gate allow 直接可看、无请求-同意信令）。
/// 拨号对端（target=channel=对端 short_id）发 META 信封 `{"op":"provide"}`，
/// DATA 帧经 ffi_cast_parse_header 剥 12B 头后推帧流（subscribe_cast_frames 渲染）。
pub async fn cast_watch(short_id: String) -> anyhow::Result<()> {
    let st = cast_state()?;
    if st.watches.lock().unwrap().contains_key(&short_id) {
        anyhow::bail!("已在观看 {short_id} 的屏幕");
    }
    let node = node()?;
    let addr = peer_addr_of(node, &short_id, DIAL_TIMEOUT).await?;
    // 出站会话：ud = WatchCtx Arc 托管引用（open_tunnel 前先行装配，帧可在
    // 返回前到达；close_fn 首次触发释放）。裸指针以 usize 跨 spawn_blocking。
    let ctx = Arc::new(WatchCtx {
        peer: short_id.clone(),
        session: AtomicU64::new(0),
        closed: AtomicBool::new(false),
    });
    let ud = Arc::into_raw(ctx.clone()) as *mut WatchCtx as *mut c_void as usize;
    let cbs = SessionDataCbs { data_fn: Some(watch_in_data), close_fn: Some(watch_in_close) };
    let (a, p, t) = (cstr(&addr)?, cstr(CAST_PROTO)?, cstr(&short_id)?);
    // last_error 是线程局部：须在产生 rc 的同线程取回（spawn_blocking 跨线程读恒为空）；
    // 句柄在闭包内声明并返回带出（u64 是 Copy，外层变量经 move 捕获的是副本，写不回去）
    let (rc, last, sess) = tokio::task::spawn_blocking(move || unsafe {
        let mut sess = 0u64;
        let rc = ffi::ffi_open_tunnel(
            node, a.as_ptr(), p.as_ptr(), t.as_ptr(),
            DIAL_TIMEOUT.as_millis() as u64, cbs, ud as *mut c_void, &mut sess,
        );
        (rc, ffi::last_error(), sess)
    })
    .await
    .map_err(|e| anyhow::anyhow!("观看任务失败: {e}"))?;
    anyhow::ensure!(rc == 0, "拨号 {short_id} 失败: rc={rc}（{last}）");
    ctx.session.store(sess, Ordering::SeqCst);
    st.watches.lock().unwrap().insert(short_id.clone(), WatchHandle { ctx: ctx.clone() });
    // 角色信封（META 帧）：op=provide（本机 viewer 消费对端 provide；基座口径核实）。
    // 失败收尾：主动关会话（未登记表条目，close_fn 查表无条目 → 无事件，等价旧路径）
    if let Err(e) = write_meta(sess, br#"{"op":"provide"}"#.to_vec()).await {
        let _ = tokio::task::spawn_blocking(move || unsafe {
            ffi::ffi_session_close(sess, b"cast watch setup\0".as_ptr().cast())
        })
        .await;
        return Err(e);
    }
    // stats RTT 探测（PF v2.0 8.7.3 观看端）：周期发 stats 信封（ts=本地毫秒），
    // provider 原样回显 ack → watch_in_data 换算 RTT → StatsRtt 事件（质量显示）。
    // 会话关闭（closed 置位/句柄清零）即退出；probe 与 ud 托管引用同源 Arc，不悬垂
    let probe = ctx.clone();
    tokio::spawn(async move {
        let mut ticker = tokio::time::interval(Duration::from_secs(2));
        ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        ticker.tick().await; // 首个 tick 立即返回，跳过
        loop {
            ticker.tick().await;
            if probe.closed.load(Ordering::SeqCst) {
                break;
            }
            let s = probe.session.load(Ordering::SeqCst);
            if s == 0 {
                break;
            }
            let ts = now_ms();
            let body = format!(r#"{{"op":"stats","ts":{ts}}}"#).into_bytes();
            if write_meta(s, body).await.is_err() {
                break;
            }
        }
    });
    Ok(())
}

/// 会话写一帧 META 信封（ffi_session_write 内部 block_on → spawn_blocking）
async fn write_meta(sess: u64, payload: Vec<u8>) -> anyhow::Result<()> {
    let rc = tokio::task::spawn_blocking(move || unsafe {
        ffi::ffi_session_write(sess, KIND_META, 0, payload.as_ptr(), payload.len() as u32)
    })
    .await
    .map_err(|e| anyhow::anyhow!("cast 信封发送失败: {e}"))?;
    ffi::check(rc, "ffi_session_write").map_err(|e| anyhow::anyhow!("cast 信封发送失败: {e}"))
}

/// 观看读回调（基座泵线程，须快速返回）：DATA 剥 12B 头推帧流；CLOSE 上抛结束事件
unsafe extern "C" fn watch_in_data(
    ud: *mut c_void, _session: u64, kind: u8, _flags: u8, data: *const u8, len: u32,
) {
    let ctx = unsafe { &*(ud as *const WatchCtx) };
    if kind == 0x02 {
        // 对端 CLOSE（对端停止共享）：上抛结束事件（cast_stop_watch 主动路径已
        // 先移除表条目，此处查表以表为准，与旧读循环 remove 判据等价）
        if remove_watch(&ctx.peer) {
            cast_bus().publish(CastEventDto::WatchEnded {
                peer: ctx.peer.clone(),
                reason: "对端停止共享".to_string(),
            });
        }
        return;
    }
    // stats_ack 回显（PF v2.0 8.7.3）：provider 原样回显发起 ts → RTT = 本地 now - ts
    // （发起与应答同端时钟，同源无偏移）；负值钳 0。META 帧不进帧流
    if kind == KIND_META {
        if !data.is_null() {
            let buf = unsafe { std::slice::from_raw_parts(data, len as usize) };
            if let Ok(v) = serde_json::from_slice::<serde_json::Value>(buf) {
                if v["op"] == "stats_ack" {
                    let rtt = (now_ms() - v["ts"].as_i64().unwrap_or(0)).max(0);
                    cast_bus().publish(CastEventDto::StatsRtt { ms: rtt });
                }
            }
        }
        return;
    }
    if kind != 0x01 || data.is_null() || (len as usize) < CAST_HEADER_LEN {
        return;
    }
    // 12B 头（stream+seq+ts_ms LE）后即 JPEG payload；头解析失败整帧丢弃
    let (mut _stream, mut seq, mut _ts) = (0u32, 0u32, 0u32);
    let rc = unsafe { ffi::ffi_cast_parse_header(data, len, &mut _stream, &mut seq, &mut _ts) };
    if rc != FFI_OK {
        return;
    }
    let payload = unsafe { std::slice::from_raw_parts(data.add(CAST_HEADER_LEN), (len as usize) - CAST_HEADER_LEN) };
    frame_bus().publish(CastFrameDto {
        from: ctx.peer.clone(),
        seq,
        data: payload.to_vec(),
    });
}

/// 观看会话关闭回调（EOF/本地拆除/对端断开；幂等释放 ud 托管引用）
unsafe extern "C" fn watch_in_close(ud: *mut c_void, _session: u64, _err: *const c_char) {
    let ctx = unsafe { &*(ud as *const WatchCtx) };
    // 首次关闭才释放托管引用（close_fn 可能多次触达时防双 from_raw）
    if !ctx.closed.swap(true, Ordering::SeqCst) {
        drop(unsafe { Arc::from_raw(ud as *const WatchCtx) });
    }
    // 会话终结（表条目仍在 = 非主动停止路径）：上抛结束事件
    if ctx.session.swap(0, Ordering::SeqCst) != 0 && remove_watch(&ctx.peer) {
        cast_bus().publish(CastEventDto::WatchEnded {
            peer: ctx.peer.clone(),
            reason: "对端断开".to_string(),
        });
    }
}

/// 观看表移除（返回 true = 本调用移除，非 cast_stop_watch 已先行）
fn remove_watch(peer: &str) -> bool {
    match CAST_STATE.get() {
        Some(st) => st.watches.lock().unwrap().remove(peer).is_some(),
        None => false,
    }
}

/// 停止观看（stop 双端停止的对端主动路径：ffi_session_close 发 CLOSE →
/// 对端退出 → ViewerLeft 双端停止；表条目先行移除，收尾事件不上抛）
pub async fn cast_stop_watch(short_id: String) -> anyhow::Result<()> {
    let st = cast_state()?;
    let Some(h) = st.watches.lock().unwrap().remove(&short_id) else {
        return Ok(()); // 幂等：未观看时无操作
    };
    let sess = h.ctx.session.swap(0, Ordering::SeqCst);
    if sess != 0 {
        let reason = b"stop watch\0";
        let _ = tokio::task::spawn_blocking(move || unsafe {
            ffi::ffi_session_close(sess, reason.as_ptr().cast())
        })
        .await;
    }
    Ok(())
}

// ---------- 订阅（Dart 侧） ----------

/// 订阅 cast 事件流（共享方 Viewer* 弹窗 / 观看方 WatchEnded / ProviderError 引导）
pub fn subscribe_cast_events(sink: StreamSink<CastEventDto>) -> anyhow::Result<()> {
    let mut rx = cast_bus().subscribe();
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

/// 订阅观看帧流（JPEG 字节流 → Image.memory；zero-copy 传递）
pub fn subscribe_cast_frames(sink: StreamSink<CastFrameDto>) -> anyhow::Result<()> {
    let mut rx = frame_bus().subscribe();
    std::thread::spawn(move || loop {
        match rx.blocking_recv() {
            Ok(f) => {
                let _ = sink.add(f);
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
        }
    });
    Ok(())
}

/// 测试订阅（Rust 侧原始总线）
#[flutter_rust_bridge::frb(ignore)]
pub fn subscribe_cast_bus() -> anyhow::Result<tokio::sync::broadcast::Receiver<CastEventDto>> {
    Ok(cast_bus().subscribe())
}

/// 测试订阅（Rust 侧原始帧总线）
#[flutter_rust_bridge::frb(ignore)]
pub fn subscribe_frame_bus() -> anyhow::Result<tokio::sync::broadcast::Receiver<CastFrameDto>> {
    Ok(frame_bus().subscribe())
}

// ---------- 档位与采集（决议 1/6：桌面三平台 Rust 侧统一） ----------

/// 可共享显示器（多屏选屏；cast_provide 的 screen_id 参数取 id 值）
pub struct ScreenDto {
    pub id: u32,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub primary: bool,
}

/// 枚举可共享显示器（多屏选屏；桌面三平台，其余平台返回空表）
pub fn cast_screens() -> anyhow::Result<Vec<ScreenDto>> {
    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    {
        use xcap::Monitor;
        let out = Monitor::all()
            .map_err(|e| anyhow::anyhow!("显示器枚举失败: {e}"))?
            .into_iter()
            .map(|m| {
                Ok(ScreenDto {
                    id: m.id().map_err(|e| anyhow::anyhow!("显示器 id 读取失败: {e}"))?,
                    name: m.name().unwrap_or_else(|_| "显示器".into()),
                    width: m.width().unwrap_or(0),
                    height: m.height().unwrap_or(0),
                    primary: m.is_primary().unwrap_or(false),
                })
            })
            .collect::<anyhow::Result<Vec<_>>>()?;
        Ok(out)
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    {
        Ok(Vec::new())
    }
}

/// 档位参数（目标高, 帧率）
fn tier_params(tier: u32) -> (u32, u32) {
    match tier {
        0 => (480, 10),
        1 => (720, 15),
        _ => (1080, 15),
    }
}

/// 启动采集线程（同步循环：Capturer 阻塞取帧 + 编码，不经 async runtime）
fn spawn_capture(sink: u64, params: Arc<CastParams>, stop: Arc<AtomicBool>) {
    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    {
        std::thread::spawn(move || {
            if let Err(e) = capture_loop(sink, params, stop) {
                // 采集异常（TCC 授权缺失等）上抛引导事件后结束
                cast_bus().publish(CastEventDto::ProviderError {
                    message: format!("屏幕采集异常: {e}"),
                });
            }
        });
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    {
        // 移动端采集随移动端 FFI 绑定排期（requirement L22 分批口径，follow-up）
        let _ = (sink, params, stop);
    }
}

/// 按 id 选取显示器（None=第一台，单屏兼容口径）
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn pick_monitor(monitors: Vec<xcap::Monitor>, screen_id: Option<u32>) -> anyhow::Result<xcap::Monitor> {
    match screen_id {
        None => monitors.into_iter().next().ok_or_else(|| anyhow::anyhow!("无可用显示器")),
        Some(id) => monitors
            .into_iter()
            .find(|m| m.id().map(|v| v == id).unwrap_or(false))
            .ok_or_else(|| anyhow::anyhow!("显示器 {id} 不存在（可能已断开）")),
    }
}

/// 采集循环（桌面三平台）：xcap 截屏（RGBA 直出）+ 等比缩放 → JPEG q70 →
/// ffi_cast_sink_push 推裸帧（12B 头由基座 FrameSink 填）。
/// 运行时参数（tier/screen_id）经 params 共享态中途可调（PF v2.0 8.7.3）：
/// 循环头逐帧读态——tier 变化重算档位参数即刻生效；screen_id 变化重枚举
/// Monitor 按 id 匹配（失败保持旧屏并上抛提示，回写 desired 避免逐帧重试）。
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn capture_loop(sink: u64, params: Arc<CastParams>, stop: Arc<AtomicBool>) -> anyhow::Result<()> {
    use xcap::Monitor;
    let mut cur_tier = params.tier.load(Ordering::Acquire);
    let mut cur_screen = *params.screen_id.lock().unwrap();
    let monitors = Monitor::all().map_err(|e| anyhow::anyhow!("显示器枚举失败: {e}"))?;
    let mut monitor = pick_monitor(monitors, cur_screen)?;
    let (mut target_h, mut fps) = tier_params(cur_tier);
    loop {
        if stop.load(Ordering::Acquire) {
            break Ok(());
        }
        // 运行时参数（循环头读态）
        let t = params.tier.load(Ordering::Acquire);
        if t != cur_tier {
            cur_tier = t;
            (target_h, fps) = tier_params(t);
        }
        let want_screen = *params.screen_id.lock().unwrap();
        if want_screen != cur_screen {
            match Monitor::all().map_err(|e| anyhow::anyhow!("显示器枚举失败: {e}"))
                .and_then(|ms| pick_monitor(ms, want_screen))
            {
                Ok(m) => {
                    monitor = m;
                    cur_screen = want_screen;
                }
                Err(e) => {
                    // 切换失败保持旧屏；回写 desired 防止逐帧重试（用户可再次切换重试）
                    cast_bus().publish(CastEventDto::ProviderError {
                        message: format!("显示器切换失败（保持当前屏）: {e}"),
                    });
                    *params.screen_id.lock().unwrap() = cur_screen;
                }
            }
        }
        // 同步截屏（RGBA 直出，宽高随帧实际值；失败多为 TCC 屏幕录制授权缺失）
        let rgba = match monitor.capture_image() {
            Ok(img) => img,
            Err(e) => break Err(anyhow::anyhow!("截屏失败（macOS 需屏幕录制授权）: {e}")),
        };
        let jpeg = encode_frame(&rgba, target_h)?;
        // 推送失败（缓冲满/cast_stop 已注销）属常态而非采集错误——丢帧继续；
        // cast_stop 经 stop 标志在循环头退出
        let _ = ffi::check(
            unsafe { ffi::ffi_cast_sink_push(sink, jpeg.as_ptr(), jpeg.len() as u32) },
            "ffi_cast_sink_push",
        );
        std::thread::sleep(Duration::from_millis((1000 / fps.max(1)) as u64));
    }
}

/// 编码：RGBA → 等比缩放至目标高（仅缩小）→ JPEG q70
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
fn encode_frame(rgba: &image::RgbaImage, target_h: u32) -> anyhow::Result<Vec<u8>> {
    use image::ExtendedColorType;
    use image::codecs::jpeg::JpegEncoder;
    use image::imageops::FilterType;
    let (w, h) = rgba.dimensions();
    if w == 0 || h == 0 {
        anyhow::bail!("帧尺寸异常: {w}×{h}");
    }
    let mut out = Vec::with_capacity(128 * 1024);
    let mut enc = JpegEncoder::new_with_quality(&mut out, 70);
    if target_h < h {
        // 等比缩小（档位 480p/720p/1080p 低于源高时）
        let tw = (((w as u64) * (target_h as u64)) / (h as u64)).max(1) as u32;
        let scaled = image::imageops::resize(rgba, tw, target_h, FilterType::Triangle);
        enc.encode(scaled.as_raw(), tw, target_h, ExtendedColorType::Rgba8)?;
    } else {
        enc.encode(rgba.as_raw(), w, h, ExtendedColorType::Rgba8)?;
    }
    Ok(out)
}

/// Unix 毫秒时间戳（stats RTT 探测发起 ts；时钟同源换算见 watch_in_data）
fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

/// 测试辅助（批次② params 共享态断言；frb(ignore) 不进 codegen）：
/// 返回（tier, screen_id）当前值
#[flutter_rust_bridge::frb(ignore)]
pub fn cast_debug_params() -> anyhow::Result<(u32, Option<u32>)> {
    let st = cast_state()?;
    let tier = st.params.tier.load(Ordering::Acquire);
    let screen = *st.params.screen_id.lock().unwrap();
    Ok((tier, screen))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// cast_update 状态机（合并单函数：CAST_STATE OnceLock 全进程单 set，防并发冲突；
    /// hub 用假句柄 999 不发起 FFI 调用——本组用例只操作绑定包本地状态）
    #[tokio::test]
    async fn cast_update_state_machine() {
        // 未初始化：报节点未初始化
        let err = cast_update(Some(1), None).unwrap_err();
        assert!(err.to_string().contains("未初始化"), "{err}");
        // 手工装配状态（LightHandle::wrap 仅包装 u64，不触基座）
        let st = Arc::new(CastState {
            hub: LightHandle::wrap(999),
            provide: Mutex::new(None),
            watches: Mutex::new(HashMap::new()),
            params: Arc::new(CastParams::default()),
        });
        CAST_STATE.set(st.clone()).map_err(|_| anyhow::anyhow!("状态重复初始化")).unwrap();
        // 无 provide：报"未在屏幕共享中"
        let err = cast_update(Some(1), None).unwrap_err();
        assert!(err.to_string().contains("未在屏幕共享中"), "{err}");
        // 占位 provide（纯状态注入，不走 ffi_cast_provide）
        *st.provide.lock().unwrap() = Some(ProvideHandle {
            channel: "t".into(),
            stop: Arc::new(AtomicBool::new(false)),
            sink: None,
        });
        // 写入生效
        cast_update(Some(2), Some(5)).unwrap();
        assert_eq!(st.params.tier.load(Ordering::Acquire), 2, "tier 应写入共享态");
        assert_eq!(*st.params.screen_id.lock().unwrap(), Some(5), "screen_id 应写入共享态");
        // 全 None 调用为 no-op（Ok）
        cast_update(None, None).unwrap();
        // 占位清空后恢复报错（cast_stop 走 FFI 假句柄不可用，手工清位等价）
        *st.provide.lock().unwrap() = None;
        assert!(cast_update(Some(1), None).is_err());
    }
}
