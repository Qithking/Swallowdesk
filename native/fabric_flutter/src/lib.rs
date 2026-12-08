//! fabric_flutter —— PeerFabric 基座 FFI 绑定（FR-BIND-01：FRB 注解层 + 全局单节点）
//!
//! 消费者（Swallowdesk 等）只依赖本 crate 与其生成的 Dart 包；
//! Rust 侧仅依赖 fabric facade（FR-BIND-06：禁止触及 fabric-node / fabric-convert 内部）。

pub mod api;
pub mod cast;
mod bus;
pub mod chat;
pub mod clip;
mod envelope; // 信封编解码（chat/rc/clip 共用；不在 rust_input）
pub mod ffi; // 基座 C ABI 适配层（批次 2：静态链接消费，不在 FRB rust_input）
pub mod lockin;
pub mod rinj; // rc 输入注入器抽象（Rust 内部，不在 rust_input：frb trait 自动桥接会连带实现类型）
pub mod rc;
mod util; // 时间戳/id/事件转发桥小工具（不在 rust_input）
pub mod files;
mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */
