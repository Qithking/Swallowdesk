//! 被控端输入锁定（批次⑤）：rdev::grab 全局钩子 consume 键鼠事件（TwinDesk 口径）。
//!
//! 状态机：enable=吞全部键鼠事件（grab 回调返回 None = 事件不落本机）；
//! disable=放行（返回 Some 原事件）。rdev grab 无中断 API（macOS CFRunLoop 阻塞、
//! Windows/Linux 钩子循环阻塞），钩子线程常驻不退出（线程生命周期=进程生命周期），
//! enable/disable 经 SWALLOW 原子标志切换——与计划"disable 退出线程"的功能语义
//! 等价（锁定解除后本机输入恢复），实现口径差异已登记执行文档。
//! 重复 enable 经 GRAB_THREAD 原子标志防叠加线程（幂等）。
//!
//! macOS 辅助功能权限缺失 → grab 错误回调 → BLOCK_BUS 发布 BlockInputError
//! （RC-LOCK-001，上层 toast 降级提示）。Windows/Linux 编译门控保留（grab API
//! 三平台同名），实机验证登记 .work/待办计划.md。

use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::OnceLock;

use crate::bus::Bus;
use crate::frb_generated::StreamSink;

/// 锁定状态（1=已锁定 0=未锁定；上层开关状态回显 + 测试断言）
static LOCK_STATE: AtomicU8 = AtomicU8::new(0);
/// 钩子线程已派生标志（防重复 enable 叠加线程；线程常驻，disable 不复位）
static GRAB_THREAD: AtomicBool = AtomicBool::new(false);
/// 吞事件开关（钩子线程常驻读此标志：true=吞 None / false=放行 Some）
static SWALLOW: AtomicBool = AtomicBool::new(false);

/// 输入锁定异常事件（权限缺失等，BLOCK_BUS 承载，上层 toast 降级提示）
#[derive(Debug, Clone)]
pub struct BlockInputError {
    /// 错误文案（含段位 RC-LOCK-001）
    pub message: String,
}

/// 锁定异常事件总线（进程级；grab 错误回调线程 publish）
static BLOCK_BUS: OnceLock<Bus<BlockInputError>> = OnceLock::new();

fn block_bus() -> &'static Bus<BlockInputError> {
    BLOCK_BUS.get_or_init(|| Bus::new(16))
}

/// 测试与 Rust 侧消费钩子（Dart 走 subscribe_block_input_events 流）
#[flutter_rust_bridge::frb(ignore)]
pub fn subscribe_block_input_bus()
-> anyhow::Result<tokio::sync::broadcast::Receiver<BlockInputError>> {
    Ok(block_bus().subscribe())
}

/// Dart 侧锁定异常事件流（OS 线程阻塞转发，api.rs subscribe_events 同款模式）
pub fn subscribe_block_input_events(sink: StreamSink<BlockInputError>) -> anyhow::Result<()> {
    let mut rx = subscribe_block_input_bus()?;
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

/// 启用/停用本机输入锁定（幂等：重复 enable/disable 无副作用）。
/// 首次 enable 派生全局钩子线程（rdev::grab 阻塞常驻）；此后仅切标志。
pub fn rc_block_local_input(enable: bool) -> anyhow::Result<()> {
    if enable {
        enable_lock(spawn_grab_thread)
    } else {
        disable_lock();
        Ok(())
    }
}

/// 锁定状态查询（上层开关回显 + 测试断言）
pub fn rc_block_local_input_state() -> bool {
    LOCK_STATE.load(Ordering::SeqCst) == 1
}

// ---------- 状态机（线程派生注入点拆分：单测传桩不真派 grab） ----------

/// enable 状态机：派钩子线程（幂等）+ 置吞事件/锁定标志
fn enable_lock(spawn: impl FnOnce()) -> anyhow::Result<()> {
    ensure_grab_thread(spawn);
    SWALLOW.store(true, Ordering::SeqCst);
    LOCK_STATE.store(1, Ordering::SeqCst);
    Ok(())
}

/// disable 状态机：放行 + 解锁（GRAB_THREAD 不复位 = 钩子线程常驻语义）
fn disable_lock() {
    SWALLOW.store(false, Ordering::SeqCst);
    LOCK_STATE.store(0, Ordering::SeqCst);
}

/// 钩子线程幂等派生（GRAB_THREAD 原子 swap 防重；grab 返回后复位允许重派）
fn ensure_grab_thread(spawn: impl FnOnce()) {
    if !GRAB_THREAD.swap(true, Ordering::SeqCst) {
        spawn();
    }
}

/// 真钩子线程：rdev::grab 阻塞常驻（成功即不返回）；吞/放行由 SWALLOW 标志
/// 每事件判定；装配失败（macOS 辅助功能权限缺失最常见）立即 Err → 发布
/// BlockInputError（RC-LOCK-001）并复位派生标志允许重试
fn spawn_grab_thread() {
    std::thread::spawn(move || {
        let cb = |event: rdev::Event| {
            // None=吞事件（锁定生效）；Some=原样放行（未锁定/已停用）
            if SWALLOW.load(Ordering::SeqCst) { None } else { Some(event) }
        };
        if let Err(e) = rdev::grab(cb) {
            let msg = match &e {
                rdev::GrabError::EventTapError => {
                    "事件钩子创建失败（macOS 辅助功能权限缺失，请授权后重试）"
                }
                _ => "输入锁定钩子异常",
            };
            block_bus().publish(BlockInputError { message: format!("{msg}（RC-LOCK-001）") });
        }
        GRAB_THREAD.store(false, Ordering::SeqCst);
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    /// 状态机全链路（单测试函数顺序执行，全局态防并行互踩）：
    /// enable 幂等 + 线程只派生一次 + disable 幂等 + 常驻语义（disable 后不重派）
    #[test]
    fn lock_state_machine_idempotent() {
        // 复位全局态（防前次运行残留）
        LOCK_STATE.store(0, Ordering::SeqCst);
        GRAB_THREAD.store(false, Ordering::SeqCst);
        SWALLOW.store(false, Ordering::SeqCst);

        // enable（注入桩线程，不真派 grab）：锁定 + 吞事件
        let spawned = Arc::new(AtomicU8::new(0));
        let s = spawned.clone();
        enable_lock(move || {
            s.fetch_add(1, Ordering::SeqCst);
        })
        .unwrap();
        assert!(rc_block_local_input_state());
        assert!(SWALLOW.load(Ordering::SeqCst), "enable 后应置吞事件标志");

        // 重复 enable：幂等不叠加线程
        let s2 = spawned.clone();
        ensure_grab_thread(move || {
            s2.fetch_add(1, Ordering::SeqCst);
        });
        assert_eq!(spawned.load(Ordering::SeqCst), 1, "重复 enable 不叠加钩子线程");

        // disable：解锁 + 放行；重复 disable 幂等
        disable_lock();
        assert!(!rc_block_local_input_state());
        assert!(!SWALLOW.load(Ordering::SeqCst), "disable 后应放行");
        disable_lock();
        assert!(!rc_block_local_input_state());

        // 常驻语义：disable 后 GRAB_THREAD 不复位，ensure 不再派生
        let s3 = spawned.clone();
        ensure_grab_thread(move || {
            s3.fetch_add(1, Ordering::SeqCst);
        });
        assert_eq!(spawned.load(Ordering::SeqCst), 1, "钩子线程常驻，disable 后不重派");

        // 复位（防并行测试污染）
        GRAB_THREAD.store(false, Ordering::SeqCst);
    }
}
