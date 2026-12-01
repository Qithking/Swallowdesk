# Swallowdesk 对接基座后端 Spec

> Status: ALIGNED
> Author: user（dev-grill-docs 三轮访谈确认，2026-12-01）
> Last updated: 2026-12-01

## Background

Swallowdesk 当前为纯 Flutter 演示工程（lib/ 11 个 dart 文件，data.dart 全假数据，无 FFI/桥接依赖），需求文档 requirement.md v0.1 已落盘（6 导航页：首页/传输/设备/分组/统计/设置）。基座 SwallowP2p（Rust，M1–M6 完成、339 测试全绿）在册定义了绑定包 fabric_flutter（PFA 第 6 章：FRB 注解层 + Dart 包，FR-BIND-01~07）但未开工（AC-BIND-01 延后）。本 spec 确定对接形态与 v1 范围，打通"演示 UI → 真实基座数据/动作"。

## In scope

- 基座侧开工 **fabric_flutter 独立绑定包**：flutter_rust_bridge 注解 Rust crate + Dart 包（FFI 绑定 / 事件 Stream / GateProxy 读面），随基座发布、独立 semver（AC-BIND-01 口径）
- 事件推送：FRB 事件 Stream 桥接基座 NodeEvent（在线/离线、会话、统计上报等）
- Swallowdesk v1 真实对接（桌面三端先行：macOS/Windows/Linux；Android/iOS 后行）：
  - **首页**：真实本机 ShortId、临时口令（token 刷新/复制真实）、连接其他设备（AUTH 真实）、最近连接（本地真实记录）
  - **设备页**：我的设备（allow 条目树 权限→设备，添加/续期/回收真实动作）、连接设备（凭据 × 可用权限真实读面）
  - **分组页**：我的分组 / 连接分组（组创建/入组/共享登记真实，"是我共享的"标签）
  - **统计页**：我的统计 / 使用统计（真实四元组：次数/累计时长/字节/最近一次）
  - **传输页**：真实设备/分组列表 + 真实在线状态（事件 Stream）；消息发送保留演示层数据（见 Out of scope）
  - **设置页**：本地设置（主题/语言/目录等）真实；启动登录/上下线提醒按平台能力分期
- SwallowP2p 侧随之扩展的绑定面（IPC/查询/动作 op 经绑定包暴露），按 PF/PFR/PFA 设计文档扩展流程升版

## Out of scope

- **传输页消息发送**：文件/语音/表情/文字消息在基座无承载协议（文件分享转换器 M5/M6 已决策"不纳入本期"）——消息发送保留演示层数据并显式标注，**禁止 echo/tcp 临时承载**，待基座消息/文件协议排期后替换
- **固定口令**：基座 token create 为随机生成仅输出一次，无用户自设固定值能力——v1 首页仅临时口令，固定口令登记基座待办（能力口径需基座侧设计确认）
- Android/iOS 绑定与交叉编译矩阵（AC-BIND-02 后行）
- 语音/剪贴板同步协议承载
- 启动登录/上下线提醒的平台深能力（系统服务注册等）分期实现，v1 不阻塞

## Assumptions

- Flutter/Dart 工具链已可用（Swallowdesk 已有 macOS 构建产物；AC-BIND-01 当时登记"本机无 flutter/dart 工具链"已过时）
- 绑定包 semver 与基座版本配套矩阵登记于其 CHANGELOG（PFA 8.1 既有口径）
- 绑定包 Dart 侧不得依赖 peercap 侧任何 Dart 包（FR-BIND-06，CI 审计）
- Swallowdesk 消费 fabric_flutter 方式：path/git 依赖起步，绑定包具备发布条件后切 pub 版本

## Solution

最小可行方案草图（非实施计划，排期见 dev-plan）：

1. **绑定包骨架**（基座仓库 `crates/fabric_flutter/` + `packages/fabric_flutter/`）：FRB 注解 Rust crate 直连 `fabric` facade（FR-BIND-07 路径），生成 Dart 包；首期 API 面 = 初始化/身份（ShortId）、token 管理、连接（AUTH）、allow 条目读+动作（add/renew/revoke）、组动作、统计查询、事件 Stream（NodeEvent 映射）
2. **事件流**：基座 NodeEvent → FRB 事件 Stream → Dart 侧状态管理（Riverpod/Bloc 由 dev-plan 定）驱动 UI 在线状态/权限树刷新
3. **Swallowdesk 改造**：data.dart 假数据源替换为绑定包数据源（Repository 层收敛，演示断层处保留 DemoDataSource 可切换），6 页面逐页接真实数据
4. **动态库产物**：桌面三端 cdylib 构建（FR-BIND-02 五端口径的桌面子集），macOS 先行打通

## Edge cases & risks

| Category | Notes |
|---|---|
| Boundary conditions | 基座未初始化（无 ~/.fabric 身份）时 UI 需引导初始化（id init 等价动作）；绑定包未加载/动态库缺失的降级提示 |
| Failure modes | AUTH 失败（口令错/对端离线）分支 UI 已有模拟态，接真实错误码；IPC/事件流断连重连 |
| Risks | FRB 版本与工具链兼容性（PFA 8.4 风险 9 在册）；Windows 无 UDS——绑定面必须走进程内 FFI（规避 IPC 通道平台差）；跨仓库版本配套漂移 |
| Mitigation | 双端冒烟测试（dart:ffi 加载 + ffigen 生成冒烟，PFBT P2 口径）进 CI；绑定包 CHANGELOG 配套矩阵；演示断层显式标注禁止临时承载 |

## Acceptance criteria

- AC-1 macOS Debug 构建加载基座动态库成功，首页本机 ShortId 与 `fabric status` 输出一致
- AC-2 UI 凭设备代码+口令连接对端 → AUTH 成功，对端出现在连接设备页；口令错误/对端离线给出对应失败分支
- AC-3 我的设备页树形（权限→设备）与基座 allow 状态一致；续期/回收动作生效（与 allow.toml/CLI 双侧核对）
- AC-4 分组创建/入组/共享登记，UI 与 CLI `fabric group` 双侧状态一致
- AC-5 统计页四元组（次数/累计时长/字节/最近一次）与 usage 日志一致
- AC-6 在线/离线事件经事件 Stream 推达 UI（状态翻转 ≤ 事件产生即推达，无需手动刷新）
- AC-7 传输页设备/分组列表与在线状态为真实数据；消息发送区带"演示数据"显式标注

## Open questions

（无阻塞项；以下为 dev-plan 细化输入，非本 spec 阻塞）

- 绑定包 API 面逐条签名与错误码映射（dev-plan 批次① 细化，对齐 PFA 第 6 章）
- Swallowdesk 状态管理选型（Riverpod/Bloc）与 Repository 层形态（dev-plan 定）
- 事件 Stream 断线重连语义（跟随基座重连口径）

## Core entities (ontology)

| Entity | Type | Key fields | Relationship |
|---|---|---|---|
| 基座（PeerFabric） | 系统 | M1–M6 能力面、CLI、NodeEvent | 被 fabric_flutter 绑定 |
| fabric_flutter | 绑定包 | FRB 注解层 + Dart 包 + 事件 Stream + GateProxy 读面 | 绑定基座，被 Swallowdesk 消费 |
| Swallowdesk | 上层应用 | 6 导航页、Repository 层、演示断层标注 | 消费 fabric_flutter |
| 演示断层 | 约束概念 | 传输消息发送、固定口令 | 显式 out of scope，待基座排期 |

## Interview metadata

- Mode: default
- Waves: 3
- Final ambiguity: ~12.5%
- Status: PASSED

### Clarity breakdown

| Dimension | Score | Weight | Weighted |
|---|---|---|---|
| Goal | 0.9 | 0.40 | 0.36 |
| Scope | 0.9 | 0.25 | 0.225 |
| AC | 0.8 | 0.25 | 0.20 |
| Context | 0.9 | 0.10 | 0.09 |

### 决策记录（三轮）

1. Wave 1 对接形态 → **基座侧独立绑定包 fabric_flutter**（在册 AC-BIND-01 口径；否决应用内嵌 FRB、CLI+IPC——后者 Windows 无通道且无事件推送）
2. Wave 2 传输页承载 → **真实列表+演示消息**（不扩基座范围，符合 M5/M6 决策；禁止 echo/tcp 临时承载）
3. Wave 3 v1 范围 → **全真实对接+固定口令延后**（首页/设备/分组/统计真实对接；固定口令登记基座待办）
