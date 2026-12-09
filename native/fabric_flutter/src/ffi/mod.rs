//! ffi —— 基座 C ABI 适配层（批次 2：静态链接消费，FR-BIND-08 / PFA FD-15）
//!
//! 职责边界：
//! - 全量 `extern "C"` 声明：权威来源 = 基座 fabric-ffi/src/header.rs 的 FABRIC_H 契约文本
//!   （手写头同步断言在基座侧守护；本层与基座任一侧改签名 = 链接期或版本断言期报错）
//! - 回调结构 `repr(C)` 镜像：字段序与基座一致，仅可尾部追加（fabric.h 注释约定）
//! - 错误码 → anyhow 包装：0=成功；负数=FFI 层通用错误；正数=基座 FabricError（文本经
//!   ffi_last_error，线程局部，须在调用线程立即读取）
//! - ffi_version ABI 断言：消费方与静态库声明漂移的双保险（版本串 `fabric-ffi v<pkg> abi=<N>`）
//!
//! 调用约束（FABRIC_H 头注释权威）：禁止在宿主 async 运行时上下文内直接调用（内部 block_on
//! 会 panic）——async 侧一律走 stream.rs 的 spawn_blocking 写泵或 block_in_place。

use std::ffi::{c_char, c_void};

/// 本层声明锚定的 ABI 版本（与基座 `crate::ABI_VERSION` 对拍，漂移 = assert_abi 报错）
pub const FFI_ABI_VERSION: u32 = 2;

/// 输出缓冲不足（基座 fabric.h FFI_ERR_BUF_TOO_SMALL 同值）。两段式协商遇此码
/// 应按新 need 重探重取：查询 payload 可能在探容量与取数两次调用间增长
/// （如节点启动期 listen_addrs 落位），属正常时序非错误。
pub const FFI_ERR_BUF_TOO_SMALL: i32 = -3;

pub mod dto;    // 本地 DTO 重建（基座 JSON 形状逐字段对拍）
pub mod handle; // 句柄 RAII guard
pub mod stream; // FfiStream（AsyncRead/AsyncWrite 双向适配）

// ---------- 回调结构镜像（repr(C)；字段序 = 基座定义序） ----------

/// 节点回调集（fabric.h `ffi_node_callbacks`）
#[repr(C)]
#[derive(Clone, Copy)]
pub struct NodeCbs {
    /// 事件泵：node_event 为 NodeEvent JSON（指针仅回调期内有效）
    pub event_fn: Option<unsafe extern "C" fn(ud: *mut c_void, event_json: *const c_char)>,
}

/// 会话回调集（fabric.h `ffi_session_callbacks`）
#[repr(C)]
#[derive(Clone, Copy)]
pub struct SessionDataCbs {
    /// 数据帧：kind ∈ {0x01 Data, 0x02 Close, 0x03 Ack, 0x04 Ping, 0x05 Meta}
    pub data_fn: Option<unsafe extern "C" fn(ud: *mut c_void, session: u64, kind: u8, flags: u8, data: *const u8, len: u32)>,
    /// 会话关闭：err 空串 = 正常，非空 = 协议违规文本
    pub close_fn: Option<unsafe extern "C" fn(ud: *mut c_void, session: u64, err: *const c_char)>,
}

/// 转换器回调集（fabric.h `ffi_converter_callbacks`）
#[repr(C)]
#[derive(Clone, Copy)]
pub struct ConverterCbs {
    /// 会话打开：ctx_json = {session_id, peer, proto, params, limits}（Duration=秒）
    pub open_fn: Option<unsafe extern "C" fn(ud: *mut c_void, session: u64, ctx_json: *const c_char)>,
    /// 已注册 = 泵模式（逐帧回调）；未注册 = 流模式（io 由 blockstream 消费）
    pub data_fn: Option<unsafe extern "C" fn(ud: *mut c_void, session: u64, kind: u8, flags: u8, data: *const u8, len: u32)>,
    pub close_fn: Option<unsafe extern "C" fn(ud: *mut c_void, session: u64, err: *const c_char)>,
}

/// cast 提供端回调集（fabric.h `ffi_cast_provider_callbacks`）
#[repr(C)]
#[derive(Clone, Copy)]
pub struct CastProvideCbs {
    /// 观众反馈（FR-CAST-03：rtt / 丢包 ppm / 抖动 / 缓冲水位）
    pub feedback_fn: Option<unsafe extern "C" fn(ud: *mut c_void, rtt_ms: u32, loss_ppm: u32, jitter_ms: u32, buf_ms: u32)>,
    /// 观众接入 / 离开（joined = 1/0；peer 仅回调期内有效，须拷贝）
    pub viewer_fn: Option<unsafe extern "C" fn(ud: *mut c_void, joined: i32, peer: *const c_char)>,
}

/// cast 观看端回调集（fabric.h `ffi_cast_watch_callbacks`）
#[repr(C)]
#[derive(Clone, Copy)]
pub struct CastWatchCbs {
    /// 视频帧（12B 帧头已解析投影；data 仅回调期内有效，须拷贝）
    pub frame_fn: Option<unsafe extern "C" fn(ud: *mut c_void, stream: u32, seq: u32, ts_ms: u32, data: *const u8, len: u32)>,
    /// 档位边界通知（FR-CAST-04）
    pub tier_fn: Option<unsafe extern "C" fn(ud: *mut c_void, tier: u32)>,
    /// 子流断开（撤销 / 空闲 / 超时 / 对端 CLOSE）
    pub closed_fn: Option<unsafe extern "C" fn(ud: *mut c_void)>,
}

// ---------- extern "C" 声明（与 FABRIC_H 逐条对应） ----------

extern "C" {
    // ---- 版本 / 错误 ----
    pub fn ffi_last_error() -> *const c_char;
    pub fn ffi_version(buf: *mut c_char, cap: usize) -> i32;

    // ---- 注册表 ----
    pub fn ffi_registry_new(builtin: i32, out: *mut u64) -> i32;
    /// 创建注册表（内建转换器不含 StreamCast；供绑定层自行注册 cast converter）
    pub fn ffi_registry_new_no_cast(out: *mut u64) -> i32;
    pub fn ffi_registry_free(registry: u64) -> i32;

    // ---- 节点生命周期 ----
    pub fn ffi_node_new(cfg_json: *const c_char, registry: u64, cbs: NodeCbs, ud: *mut c_void, out_node: *mut u64) -> i32;
    pub fn ffi_node_shutdown(node: u64) -> i32;

    // ---- 低频查询统一分发 ----
    pub fn ffi_call_json(node: u64, method: *const c_char, args_json: *const c_char, out: *mut c_char, cap: usize) -> i32;

    // ---- 查询（JSON 进出；out=NULL 查询所需大小） ----
    pub fn ffi_status(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_known_peers(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_peers_snapshot(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_token_list(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_token_create(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_token_fixed_set(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_token_revoke(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_sweep_expired(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_add_credential(node: u64, in_json: *const c_char) -> i32;
    pub fn ffi_allow_entries(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_allow_usage_starts(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_allow_add(node: u64, in_json: *const c_char) -> i32;
    pub fn ffi_allow_revoke(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_allow_renew(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_usage_views(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_usage_peer_summary(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_group_view(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_group_local_view(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_group_usage_view(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_group_grant(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_group_revoke(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_group_rotate(node: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_group_remove_member(node: u64, in_json: *const c_char, out: *mut c_char, cap: usize) -> i32;
    /// 返回 1/0（无 int32_t* out 参数）
    pub fn ffi_is_verified(node: u64, peer: *const c_char) -> i32;
    /// 状态码：0=无记录 1=Discovering 2=Dialing 3=Handshaking 4=Connected 5=Offline 6=Closed
    pub fn ffi_peer_state(node: u64, peer: *const c_char) -> i32;
    pub fn ffi_peer_caps(node: u64, peer: *const c_char, out: *mut c_char, cap: usize) -> i32;

    // ---- 异步动作（timeout_ms，0 = 缺省 30s） ----
    pub fn ffi_dial(node: u64, addr: *const c_char, timeout_ms: u64) -> i32;
    /// DHT 按需查询（2026-12-08 降级链：key=/fabric/dev/<设备代码 short_id>；无同步返回值，
    /// 命中地址经 GetRecord 回流 known_peers，上层轮询 ffi_known_peers 感知）
    pub fn ffi_dht_lookup(node: u64, peer: *const c_char) -> i32;
    pub fn ffi_wait_connected(node: u64, peer: *const c_char, timeout_ms: u64) -> i32;
    pub fn ffi_wait_verified(node: u64, peer: *const c_char, timeout_ms: u64) -> i32;

    // ---- 组协议 client ----
    pub fn ffi_group_snapshot(node: u64, addr: *const c_char, timeout_ms: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_group_register(node: u64, addr: *const c_char, proto: *const c_char, target: *const c_char, usage_ttl_secs: u64, share_ttl_secs: u64, timeout_ms: u64, out: *mut u64) -> i32;
    pub fn ffi_group_revoke_remote(node: u64, addr: *const c_char, proto: *const c_char, target: *const c_char, timeout_ms: u64, out: *mut u64) -> i32;
    pub fn ffi_group_leave(node: u64, addr: *const c_char, timeout_ms: u64, out: *mut u64) -> i32;

    // ---- 数据面：会话 ----
    pub fn ffi_open_tunnel(node: u64, addr: *const c_char, proto: *const c_char, target: *const c_char, timeout_ms: u64, cbs: SessionDataCbs, ud: *mut c_void, out_session: *mut u64) -> i32;
    pub fn ffi_session_write(session: u64, kind: u8, flags: u8, data: *const u8, len: u32) -> i32;
    pub fn ffi_session_close(session: u64, reason: *const c_char) -> i32;
    /// 返回 1 = 已达上限应断连；0 = 未达上限或无治理面
    pub fn ffi_session_report_violation(session: u64, kind: *const c_char) -> i32;

    // ---- 数据面：帧编解码 ----
    pub fn ffi_decoder_new(out_decoder: *mut u64) -> i32;
    pub fn ffi_decoder_feed(decoder: u64, data: *const u8, len: u32) -> i32;
    pub fn ffi_decoder_next(decoder: u64, out_kind: *mut u8, out_flags: *mut u8, out: *mut u8, cap: usize, out_len: *mut u32) -> i32;
    pub fn ffi_frame_encode(kind: u8, flags: u8, payload: *const u8, len: u32, out: *mut u8, cap: usize, out_len: *mut u32) -> i32;

    // ---- 数据面：转换器注册 ----
    pub fn ffi_registry_register_converter(registry: u64, proto: *const c_char, cbs: ConverterCbs, ud: *mut c_void) -> i32;

    // ---- 数据面：块流传输 ----
    pub fn ffi_resume_store_new(out_store: *mut u64) -> i32;
    pub fn ffi_blockstream_send(node: u64, addr: *const c_char, proto: *const c_char, target: *const c_char, timeout_ms: u64, begin_json: *const c_char, progress_fn: Option<unsafe extern "C" fn(ud: *mut c_void, bytes: u64)>, ud: *mut c_void, out_job: *mut u64) -> i32;
    pub fn ffi_blockstream_send_chunk(job: u64, data: *const u8, len: u32) -> i32;
    pub fn ffi_blockstream_send_end(job: u64) -> i32;
    pub fn ffi_blockstream_recv(node: u64, addr: *const c_char, proto: *const c_char, target: *const c_char, timeout_ms: u64, resume_store: u64, progress_fn: Option<unsafe extern "C" fn(ud: *mut c_void, bytes: u64)>, ud: *mut c_void, out_job: *mut u64) -> i32;
    pub fn ffi_blockstream_recv_file(session: u64, resume_store: u64, progress_fn: Option<unsafe extern "C" fn(ud: *mut c_void, bytes: u64)>, ud: *mut c_void, out_job: *mut u64) -> i32;
    /// 阻塞弹出块数据；返回 0 长度 = EOF（传输完成）
    pub fn ffi_blockstream_recv_read(job: u64, out: *mut u8, cap: u32, out_len: *mut u32) -> i32;
    pub fn ffi_blockstream_job_info(job: u64, out: *mut c_char, cap: usize) -> i32;
    pub fn ffi_blockstream_job_wait(job: u64, timeout_ms: u64) -> i32;
    pub fn ffi_blockstream_job_abort(job: u64) -> i32;

    // ---- 数据面：cast 本地共享面 ----
    pub fn ffi_cast_hub_new(out_hub: *mut u64) -> i32;
    pub fn ffi_registry_register_cast(registry: u64, hub: u64) -> i32;
    /// 注册 PrintGw converter（注入 CUPS 后端，macOS/Linux）到注册表
    pub fn ffi_registry_register_print(registry: u64) -> i32;
    pub fn ffi_cast_provide(hub: u64, channel: *const c_char, cbs: CastProvideCbs, ud: *mut c_void, out_sink: *mut u64) -> i32;
    /// 推送一帧进扇出通道（payload = 12B 帧头 + 裸帧数据）
    pub fn ffi_cast_sink_push(sink: u64, data: *const u8, len: u32) -> i32;
    /// 取消 provider 注册；返回 1 = 本机持有并已拆，0 = 不持有
    pub fn ffi_cast_take_provider(hub: u64, channel: *const c_char) -> i32;
    pub fn ffi_cast_watch(hub: u64, channel: *const c_char, cbs: CastWatchCbs, ud: *mut c_void, out_slot: *mut u64) -> i32;
    pub fn ffi_cast_feedback_update(slot: u64, rtt_ms: u32, loss_ppm: u32, jitter_ms: u32, buf_ms: u32) -> i32;
    /// 解析 12B 视频帧头；缓冲不足 12B = FFI_ERR_BAD_ARGS(-2)
    pub fn ffi_cast_parse_header(data: *const u8, len: u32, out_stream: *mut u32, out_seq: *mut u32, out_ts: *mut u32) -> i32;

    // ---- 轻句柄统一释放（node/registry/session 有专用释放，误用 = BAD_HANDLE） ----
    pub fn ffi_handle_free(handle: u64) -> i32;
}

// ---------- 错误 / 版本辅助（anyhow 包装） ----------

/// 读线程局部 last_error 文本（失败诊断；须在出错调用线程立即读取）
pub fn last_error() -> String {
    unsafe {
        let p = ffi_last_error();
        if p.is_null() {
            "<none>".into()
        } else {
            std::ffi::CStr::from_ptr(p).to_string_lossy().into_owned()
        }
    }
}

/// 返回码 → anyhow：0=成功；负数=FFI 层错误；正数=基座 FabricError（附 last_error 文本）
pub fn check(rc: i32, what: &str) -> anyhow::Result<()> {
    if rc == 0 {
        Ok(())
    } else {
        Err(anyhow::anyhow!("{what} 失败: rc={rc}（{}）", last_error()))
    }
}

/// 读版本串（buf=NULL 协商所需字节数 → 分配 → 复调）
pub fn version() -> anyhow::Result<String> {
    let need = unsafe { ffi_version(std::ptr::null_mut(), 0) };
    anyhow::ensure!(need > 0, "ffi_version 协商返回 {need}");
    let mut buf = vec![0u8; need as usize];
    unsafe { std::ptr::write(buf.as_mut_ptr(), 0) };
    anyhow::ensure!(unsafe { ffi_version(buf.as_mut_ptr().cast::<c_char>(), buf.len()) } == 0, "ffi_version 复调失败");
    buf.pop(); // 去掉 NUL
    Ok(String::from_utf8_lossy(&buf).into_owned())
}

/// ABI 断言：解析版本串 `fabric-ffi v<pkg> abi=<N>`，断言 N = FFI_ABI_VERSION。
/// 消费方声明与静态库漂移时报错（FR-BIND-08 双保险之一）
pub fn assert_abi() -> anyhow::Result<()> {
    let v = version()?;
    let n = v
        .rsplit("abi=")
        .next()
        .and_then(|s| s.trim().parse::<u32>().ok());
    anyhow::ensure!(
        n == Some(FFI_ABI_VERSION),
        "ABI 版本漂移：静态库报 {v:?}，本层声明锚定 abi={FFI_ABI_VERSION}"
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// spike 验收：静态链接后可直调基座符号 + ABI 断言通过
    #[test]
    fn static_link_and_abi() {
        let v = version().expect("ffi_version 直调失败（静态链接未生效）");
        assert!(v.starts_with("fabric-ffi v"), "版本串异常: {v}");
        assert!(v.contains(&format!("abi={FFI_ABI_VERSION}")), "ABI 号不符: {v}");
        assert_abi().expect("ABI 断言失败");
    }
}
