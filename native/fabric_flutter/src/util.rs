//! 跨模块小工具（2026-12-08 审查聚合）：时间戳 / id 生成 / Dart 事件流转发桥。
//!
//! 原先 now/next_id 散落 chat、clip、cast、files 四处，订阅转发桥同形八处
//! （api/rc/chat/clip/cast×2/lockin/files），语义不变收拢一处。

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

/// 当前 Unix 毫秒（信封 ts 字段 / RTT 探测发起 ts；时钟回拨兜底 0）
pub(crate) fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

static ID_SEQ: AtomicU64 = AtomicU64::new(0);

/// uuid 形态 id（时间纳秒 + 进程内序号；不引入 uuid 依赖）
pub(crate) fn next_id(prefix: &str) -> String {
    let n = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    format!("{prefix}:{n:x}-{}", ID_SEQ.fetch_add(1, Ordering::Relaxed))
}

/// Dart 事件流转发桥（OS 线程阻塞转发，不占 tokio runtime；全订阅面共用形状）：
/// - Lagged：订阅缓冲溢出，跳过继续（上层凭重拉快照兜底，触发器原则）
/// - 转发闭包返回 false（sink.add Err = Dart 流已关闭）→ 退出转发线程防泄漏
/// - Closed：总线销毁（进程退出）→ 退出
pub(crate) fn spawn_forward<T: Clone + Send + 'static>(
    mut rx: tokio::sync::broadcast::Receiver<T>,
    mut add: impl FnMut(T) -> bool + Send + 'static,
) {
    std::thread::spawn(move || loop {
        match rx.blocking_recv() {
            Ok(ev) => {
                if !add(ev) {
                    break;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
        }
    });
}
