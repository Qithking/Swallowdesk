# ADR 0001: Swallowdesk 对接基座采用基座侧独立绑定包 fabric_flutter

Status: Accepted（2026-12-04 增补决议：绑定包迁出基座随本仓交付 + C ABI 二进制消费，见文末增补节）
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

## 增补决议（2026-12-04，"C ABI 通用二进制与 Swallowdesk 二进制消费"实施改造批次 4）

### Context（演进事实）

基座实施改造后交付形态变更：上层消费从跨仓源码依赖改为 **C ABI 通用二进制资产**——基座新增 fabric-ffi crate（C ABI facade，lib + cdylib + staticlib），release 交付五端资产（macOS universal dylib+staticlib / Linux·Windows per-triple / Android NDK 4 ABI / iOS xcframework，内含 fabric.h 契约头）。绑定包 fabric_flutter 迁出基座仓库、随本仓交付（native/fabric_flutter）。权威依据：PFR v1.6 第 10 章（FR-BIND-01~08，FR-BIND-06"仅 FFI 声明"、FR-BIND-08 版本锚定）、PFA v1.7 FD-15、PF v1.9 §8.8。

### Decision（增补）

绑定包随本仓独立交付不变；Rust 侧与基座耦合面收敛为 **C ABI FFI 静态链接**：src/ffi 四文件（mod/dto/handle/stream）全量 extern "C" 声明 + FFI_ABI_VERSION 契约号断言，build.rs 静态链接 libfabric_ffi.a（FABRIC_FFI_DIR env → vendor/ 查找顺序，缺库 fail-fast），Cargo 依赖面零基座 crate；CI 经 **FABRIC_FFI_TAG 显式 pin** 基座 release tag 下载资产并 cargo test ABI 校验；本地构建走 scripts/build_fabric_ffi.sh（拷入 vendor/）、反向依赖审计走 scripts/audit-bind.sh（FR-BIND-06 口径）。

### Consequences（增补）

- 正：绑定包与基座解耦为二进制契约（版本漂移即构建/启动双保险失败，FR-BIND-08）；本仓单仓自足构建，不依赖兄弟仓 checkout/symlink；协议知识零复制（帧编解码/Gate/组协议权威留基座二进制内）。
- 负：基座升级需同步 FABRIC_FFI_TAG 与本地 DTO 契约对拍；FFI 签名演进受查询双轨约束（高频显式函数 + ffi_call_json 统一分发）。
- 原决策中"随基座发布、独立 semver"口径废止，由本增补取代；FRB 事件 Stream 桥、GateProxy 异步裁决语义不变（承载通道改 FFI 回调，见 PFA v1.7 第 6 章）。

## 增补决议（2026-12-07，"CI 基座资产 tag 动态跟随"）

### Context（演进事实）

显式 pin 口径出现漂移事故：TTL 显示面 FFI（ffi_allow_usage_starts）引入于基座 v0.1.5/v0.1.6，而 CI pin 仍为 v0.1.3-beta.2 → release 构建链接期 undefined symbol；ABI 对拍（契约号 abi=1 未变）拦不住"新增 extern 在旧 .a 缺失"。用户裁决：CI 不写死 tag，自动获取基座最新发布。

### Decision（增补）

CI 不再 env pin：release.yml / dev-build.yml 下载步骤动态解析基座最新**正式** release（`gh api repos/Qithking/SwallowP2p/releases/latest`，GitHub latest 语义不含 draft/Pre-release → beta 分支资产不会被发布链自动跟随）；dev-build.yml 的 ffi_tag 输入保留为手动覆盖（联调基座尚未发正式版的改动）。本地构建口径不变（scripts/build_fabric_ffi.sh → vendor/）。

### Consequences（增补）

- 正：基座发正式版后 CI 自动跟随，无需改 workflow；pin 漂移类事故（v0.1.3-beta.2 事件）根除。
- 负：构建可复现性从"tag 锚定"降为"时点快照"（基座发新版后重跑同一 tag 会产出不同产物）；macOS/Windows 两 job 各自独立解析，基座恰在发布窗口期更新可致同轮双 job 口径不一致（概率极低，未做 job 间传递）。ABI 契约号断言（assert_abi）仍为版本错位兜底闸门。

## 增补决议（2026-12-08，"连接确认轮询口径"）

### Context（演进事实）

代码审查发现绑定层 connect 与基座查询双轨口径偏差：基座 fabric-ffi 已暴露 ffi_wait_verified（阻塞等待出站方向 AUTH 验证完成），绑定层 connect 未消费该 API，而是 dial 后按间隔轮询 is_peer_verified + 超时判定（错误文案按 NET-001 / AUTH 段位区分）。用户裁决：保留轮询实现，文档口径随之更新。

### Decision（增补）

绑定层连接确认采用 is_peer_verified 轮询口径，超时等待统一收敛于 known_peer_wait helper（peer_addr_of / connect 阶段一 / group_join 三处消费）；ffi_wait_verified 保持基座 API 可用，绑定层不强求消费。后续绑定层新增等待类流程优先复用该 helper，保持口径一致。

### Consequences（增补）

- 正：无阻塞 FFI 调用占用回调/工作线程问题；超时文案与错误段位映射就近可控；三处轮询点行为统一可测。
- 负：验证完成感知存在至多一个轮询间隔延迟（百毫秒级，连接场景 UI 无感）；基座 wait_verified 语义由 CLI 及其他消费方验证。
