# ADR 0001: Swallowdesk 对接基座采用基座侧独立绑定包 fabric_flutter

Status: Accepted
Date: 2026-12-01

## Context

Swallowdesk（Flutter 五端应用）需从纯演示 UI 转为真实对接 SwallowP2p（Rust 基座，M1–M6 完成）。候选对接形态三种：

1. 应用内嵌 FRB：Swallowdesk 仓库内加 Rust host crate 直连 fabric facade + flutter_rust_bridge 生成 Dart API；
2. 基座侧独立绑定包 fabric_flutter（在册 AC-BIND-01 口径）；
3. CLI 子进程 + IPC/stdio。

约束事实：现有 IPC 通道为 UDS `~/.fabric/ipc.sock`，仅 unix 可用（Windows 无通道）且为单查询短连接无事件推送；基座在册架构（PFA 第 6 章）已定义 fabric_flutter 绑定包（FRB 注解层 + Dart 包，FR-BIND-01/05 Dart 一等面承诺），尚未开工；桌面三端先行（macOS/Windows/Linux），Android/iOS 后行。

## Decision

按在册口径从基座侧开工 fabric_flutter 独立绑定包（flutter_rust_bridge 注解层 + Dart 包，随基座发布、独立 semver），Swallowdesk 作为消费方依赖该包；事件推送经 FRB 事件 Stream 桥接基座 NodeEvent。

## Consequences

- 正：符合在册架构与 Dart 一等面承诺（FR-BIND-01/05）；绑定面可服务未来其他上层消费方；UI 侧零 Rust 工具链耦合。
- 负：跨仓库工程量与发布节奏绑定基座版本；单应用场景下比应用内嵌 host crate 方案更重。
- 后续约束：绑定包 Dart 侧不得依赖 peercap 侧任何 Dart 包（FR-BIND-06，CI 审计）；桌面三端先行，移动端交叉编译后行；若未来出现第二个上层应用，直接复用本绑定包。
