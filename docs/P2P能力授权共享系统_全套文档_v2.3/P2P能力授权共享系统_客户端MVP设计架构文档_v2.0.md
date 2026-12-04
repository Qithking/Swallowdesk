# P2P能力授权共享系统 客户端 MVP 设计架构文档

> 版本 v2.0 ｜ 日期：2026-11-23 ｜ 交付形式：Markdown（内嵌 Mermaid 图）
> v2.0 架构重构发布：依架构指令"使用Flutter作为主开发架构，要能支持全平台（pc,移动），其中共享通信部分要作为核心模块，单独一个独立项目，后续其他项目可复用。本项目作为这个核心模块的上层应用"，将本文对象从"交互原型技术基线"重构为"客户端 MVP 生产技术架构"——确立三层架构：**核心模块（PeerFabric 基座，独立项目）→ 绑定层（fabric_flutter 官方 Flutter 绑定包）→ 上层应用（PeerCap Flutter 客户端，单代码库覆盖 Android/iOS/Windows/macOS/Linux）**；新增上游变更登记（第 9.2 节）与设计补齐参数登记（第 9.3 节）；v1.0 的原型技术设计（Next.js 实物口径）不再于本文维护，历史版本封存于 00_版本管控/历史归档/v1.0/，原型实物以源码包 v1.1 自带的 README 与源码为准。
> 依据声明：机制口径逐字对齐《开发方案》v2.2 与《详细设计》v2.2（5.2 管线 12 步、5.5 开关判定链、7.x 撤销、9.6 TUN 密钥模型、附录F 基座接口契约）；核心模块侧机制归属与授权中立红线对齐《PeerFabric》v1.1（四域一挂钩、F4 授权中立、FD-3 默认拒绝内置）；本文仅调整客户端实现形态，不改变任何机制语义；上游形态章节的同步事项见第 9.2 节。

## 目录

1. 文档说明
2. 架构总览
3. 核心模块设计（独立项目 · 共享通信基座）
4. 上层应用架构（Flutter）
5. 策略层与领域模型设计
6. 双形态与全平台适配
7. 信息架构与界面设计
8. 工程质量与验证
9. 原型映射与上游变更登记
10. 修订记录

---

## 1. 文档说明

### 1.1 目的与版本定位

本文档给出 PeerCap 客户端 MVP 的生产技术架构：如何以 Flutter 单一代码库覆盖全平台（PC 与移动），如何将共享通信部分沉淀为可复用的独立核心模块（PeerFabric 基座 + 官方 Flutter 绑定包），以及上层应用如何经 Gate 挂钩将授权策略（判定链、管线、口令管理）注入基座。本文是《客户端MVP需求文档》v1.1（PC3）的下游设计文档——PC3 第 5 章（FR-A1~A5）的平台与架构需求在此落点，第 6~8 章交互基线在此承接。

版本定位：v1.0 为交互原型（Next.js 实物）的技术设计基线，已完成使命并封存；v2.0 起本文为生产架构权威设计，原型降级为交互验证介质（映射见第 9.1 节）。

### 1.2 读者与依据

- 读者：Flutter 工程团队（客户端实现）、Rust 基座团队（核心模块与绑定包维护）、产品与评审人员（核对设计—需求—上游口径一致性）。
- 设计依据：PC3 需求文档 v1.1（含架构指令分解）、PC1 方案 v2.2（G4 红线、第 2/5/6/7 章）、PC2 详设 v2.2（第 5/7/9 章、附录F 基座接口契约）、PF PeerFabric v1.1（四域一挂钩、授权中立红线）。

### 1.3 设计约束

| 约束 | 内容 | 设计回应 |
| -- | -- | -- |
| C1 Flutter 主架构 | UI 与业务层统一 Flutter（Dart）；Rust 仅存在于核心模块与其绑定包 | 第 2.2 节选型；策略层以 Dart 实现（第 5 章），密码学算法与规范同上游、实现库经跨语言 fixture 锁定互通（5.4） |
| C2 无 WebView 红线 | 不使用 Electron/Tauri/WebView2 等 WebView 系技术承载 UI（PC1 G4 本义） | Flutter 自绘引擎（Impeller/Skia）天然满足；依赖审计将 webview 系插件列入 CI 禁用清单（8.2） |
| C3 口径零漂移 | 术语、步骤数、错误码与上游文档逐字一致 | 常量零漂移层（5.2）：CHANNELS / PIPE12 / GATE5 集中定义，UI 只渲染不改编 |
| C4 简洁优先 | 三页式导航、演示控件不入生产 | 信息架构见 7.1；演示控制台与种子世界不进入生产（PC3 FR-A5） |
| C5 异步安全 | 管线为异步序列，重置/登出不得残留半程状态 | epoch 世代计数守卫（4.3），延续原型验证过的设计 |
| C6 全平台（v2.0 新增） | Android/iOS/Windows/macOS/Linux 五端单代码库 | 第 6 章平台矩阵与自适应策略；平台差异仅限适配层并登记 |
| C7 核心模块独立复用（v2.0 新增） | 共享通信为独立项目，其他项目可复用；本项目为上层应用 | 第 3 章核心模块边界与绑定层契约；授权中立红线（3.1）；反向依赖禁止 CI（8.2） |
| C8 安全语义保真 | 超时默认拒、拒绝退款、per-subject 撤销、未登记不可达不得弱化 | 4.5 生命周期与 5 章策略层逐条对应上游口径；基座三防线不受上层形态影响 |

### 1.4 架构指令分解

| 分解项 | 指令内容 | 本文落点 |
| -- | -- | -- |
| A1 Flutter 主架构 | 客户端以 Flutter 作为主开发架构 | C1；2.2 选型表；4 章上层应用架构 |
| A2 全平台 | 支持 PC 与移动全平台 | C6；6.1 平台支持矩阵 |
| A3 核心模块独立复用 | 共享通信部分作为核心模块，单独一个独立项目，后续其他项目可复用 | C7；第 3 章（基座独立项目 + fabric_flutter 绑定包）；8.2 反向依赖禁止 |
| A4 上层应用定位 | 本项目作为这个核心模块的上层应用 | 第 4/5 章（策略引擎为 Gate 唯一实现，D-3 不变）；9.1 原型映射 |

---

## 2. 架构总览

### 2.1 三层总体架构

```mermaid
graph TB
    subgraph APP["上层应用：PeerCap 客户端（Flutter 单代码库，本项目）"]
        UI["UI 层｜三页式 IA（口令/动态/设置）、双形态自适应壳、L0 一体化按钮"]
        SVC["应用服务层｜Riverpod 状态机、1s 心跳 tick、epoch 守卫"]
        POL["策略层｜PolicyEngine（Gate 唯一实现·D-3）、管线 12 步、口令管理、审计链"]
        BRG["绑定桥层｜pt_bridge：事件流映射、GateProxy 注入、原语调用"]
    end
    subgraph BIND["绑定层：fabric_flutter（基座官方 Flutter 绑定包，随基座发布）"]
        FF["Dart FFI 绑定 + Stream 事件桥 + Gate 回调代理 + 平台脚手架"]
    end
    subgraph CORE["核心模块：PeerFabric 基座（独立项目，Rust crate 族）"]
        FN["fabric-node｜连接域：发现/打洞/中继/连接与子流/事件流"]
        FC["fabric-convert｜会话与转换域：统一帧/背压/八类转换器"]
        FT["fabric-tun｜TUN 数据面（实验，feature 门控）"]
        GT["Gate 挂钩｜未注册默认拒绝（内置三防线）"]
    end
    UI --> SVC --> POL --> BRG --> FF
    FF -->|"C ABI / FFI"| CORE
    POL -.->|"Gate 裁决经 GateProxy 回注"| GT
```

依赖方向：上层应用 → 绑定层 → 核心模块，严格单向；策略裁决以 Gate 回调反向注入基座（虚线），基座不感知上层语义（授权中立）。数据面（转发、打印、TUN 加密搬运）全部在核心模块内完成，只做搬运与流控、不做业务裁决（PF 口径）。

### 2.2 技术选型

| 维度 | 选型 | 用途 | 选型理由 |
| -- | -- | -- | -- |
| UI 与业务框架 | Flutter（stable）+ Dart 3 | 五端统一 UI 与全部业务层 | 单代码库覆盖 Android/iOS/Windows/macOS/Linux（指令 A2）；自绘引擎满足无 WebView 红线本义（C2）；桌面与移动双形态一套交互基线（PC3 FR-A4） |
| 状态管理 | Riverpod 3.x | 单根状态树（PCState Notifier） | 延续原型"单一状态机"理念（v1.0 §4.1）：组件无本地业务状态、可于组件外驱动（心跳/异步管线） |
| 策略层承载 | Dart 纯领域包（pt_policy） | PolicyEngine / 管线 / 口令 / 审计 | 指令 A4：上层应用承载授权策略；与 UI 解耦、可独立单测；Gate 裁决经绑定层回注基座 |
| FFI 桥 | flutter_rust_bridge 2.x | Dart ↔ Rust 绑定生成 | 支持异步回调与事件流桥接；包装基座 fabric facade（C ABI），避免手写胶水漂移 |
| 本地存储 | drift（SQLite，WAL 模式） | 策略、令牌、配额、审计日志 | 与 PC1 2.2 存储选型（rusqlite/SQLite/WAL）同一数据库形态；库表沿用 PC2 附录 A schema（5.5） |
| 哈希与签名原语 | Dart crypto / ed25519 库 | 审计 SHA-256 链、令牌 Ed25519 验签 | 算法与规范同 PC1 2.2（Ed25519 直签规范 CBOR 全文）；实现库不同，以跨语言 fixture 锁定互通（5.4） |
| 密钥存储 | flutter_secure_storage | Ed25519 私钥保管 | 对位 PC1 2.3 OS 密钥库（keyring）：Android Keystore / iOS Keychain / 桌面 DPAPI·Keychain·libsecret |
| 系统集成 | tray_manager / window_manager / flutter_local_notifications | 桌面托盘、窗口、系统通知 | 对位 PC1 2.1 控制面形态（托盘 + 原生对话框 + GUI）；S-2 确认走系统通知通道 |
| 移动常驻 | 平台通道 → Kotlin Foreground Service | Android 前台服务 | 对位原型移动形态常驻通知条（PC3 3.2）；iOS 无对位，边界声明见 6.4 |
| 基座（核心模块） | Rust workspace（PF v1.1 口径不变） | fabric-node / fabric-convert / fabric-tun / fabric facade | 独立项目独立演进；本系统经 git 依赖锁定 rev（PC2 F.1），M4 起 semver 兼容承诺 |

### 2.3 仓库结构与复用方式

```text
fabric/                              核心模块（独立仓库 · 基座项目，PF v1.1）
├─ crates/
│  ├─ fabric-node                    连接域：发现/打洞/中继/连接与子流管理/连接状态机/事件流
│  ├─ fabric-convert                 会话与转换域：统一帧/背压/违规治理/八类转换器/Gate trait
│  ├─ fabric-tun                     TUN L3 数据面（实验，feature 门控）
│  └─ fabric                         facade：重导出常用类型（绑定层唯一消费面）
├─ bindings/
│  └─ fabric_flutter/                官方 Flutter 绑定包（随基座版本发布，独立 semver）
│     ├─ rust/                       flutter_rust_bridge 注解层（仅包装 fabric facade 公开 API）
│     └─ dart/fabric_flutter/        Dart 包：FFI 绑定 / 事件 Stream / GateProxy / 平台脚手架
└─ docs/                             《PeerFabric》文档（v1.1）

peercap-client/                      上层应用仓库（本项目）
├─ apps/peercap/                     Flutter 应用：AdaptiveShell / 三页式页面 / 共享部件 / 装配
├─ packages/pt_domain/               领域类型 + 常量口径层（零漂移层，纯 Dart）
├─ packages/pt_policy/               策略引擎：Gate 实现 / 管线 / 口令管理 / 审计链（纯 Dart，可独立单测）
├─ packages/pt_bridge/               fabric_flutter 封装：事件→领域事件 / GateProxy 注入 / 装配
└─ packages/pt_data/                 drift 持久化（PC2 附录 A schema，SQLite WAL）
```

复用方式（其他项目视角，PC3 FR-A3 ③）：`flutter pub add fabric_flutter` → 初始化 FabricNode 并注册自有 Gate 实现 → 订阅事件 Stream。三步即得完整共享通信能力（连接、会话、转换、组网），全程不出现 PeerCap 业务概念（令牌、口令、配额、审计语义零泄漏）。最小示例工程随绑定包交付（NFR-9），复用验证对应 PC3 第 10.3 节 AC-G3 用例。

### 2.4 与原型 v1.1 的关系

原型 v1.1（Next.js 实物）为交互验证介质：其模拟引擎高保真验证了判定链、管线、口令管理与撤销的全部交互口径（PC3 AC-1~12 已 E2E 验证），该交互基线全量承接至本架构（FR-A5）。原型专属物——演示控制台、种子世界、手动双形态切换——不进入生产；生产由真实对端事件驱动。原型设计细节封存于本文 v1.0（历史归档），实物以源码包 v1.1 为准；原型模块与本架构的逐项映射见第 9.1 节。

---

## 3. 核心模块设计（独立项目 · 共享通信基座）

### 3.1 定位与授权中立红线

核心模块即基座平台 PeerFabric（独立立项，PF v1.1）：端间连接、会话、协议转换、通道数据面、TUN 组网、暴露面机制的机制本体，"四域一挂钩"——连接域（fabric-node）、会话域（fabric-convert）、转换域（fabric-convert/fabric-tun）、管控挂钩（Gate trait）。两条红线在 Flutter 架构下原样保持：

- **授权中立（PF F4）**："本项目不含任何授权/令牌/配额/审计语义；一切'谁能用'的问题经 Gate 挂钩交上层裁决，未注册 Gate 时默认拒绝一切共享。"——绑定包与基座 crate 族内不出现任何 PeerCap 业务类型；
- **默认拒绝内置（PF FD-3 三防线）**：未注册 Gate 全拒；未登记协议名的入站子流在网络层直接关闭（未知协议不可达，D-4）；未通过 Gate 的转换请求不产生任何本机出站连接（防探测）。

归属沿用 PC2 2.1 口径：SwarmActor、ChannelSupervisor 的传输调度与帧/背压、tunnel_acceptor 本地镜像监听由基座交付；策略引擎、开关、暴露面、房间、审计为上层（本系统）组件；**Gate 挂钩是两者的接合点**。未认证流量预算先于 Gate 执行（基座内置，资源保护优先于策略）。

### 3.2 对外契约（摘录 PC2 附录F，签名级口径不变）

| 契约 | 内容 | 上层消费方式 |
| -- | -- | -- |
| fabric-node（F.2） | `FabricNode::new(cfg) -> (Self, EventStream)`、`dial` / `open_stream` / `set_idle_timeout` / `local_peer_id`；EventStream 变体 PeerConnected / PeerDisconnected / StreamInbound / Violation / AddressChanged | 绑定层映射为 Dart `FabricNode` 类与广播 Stream |
| fabric-convert（F.3） | `Converter` trait（proto/describe/open/abort）、`Gate` trait：`admit(&StreamRequest) -> GateDecision`（Allow \| Deny(reason) \| Pending(ticket)）、`BaseSessionCtx`（peer/proto/limits/gate:GateHandle 会话内周期复核/events:EventSink）、`Registry`（register / spawn_tunnel_acceptor） | GateProxy（3.3）实现 Gate trait 并转投 Dart；EventSink 会话事件映射为审计数据源 |
| fabric-tun（F.4） | `TunMesh::new(local_key, mesh_id, cidr, members)`（local_key=X25519 私钥，members=(PeerId, tun_pubkey) 公钥表）、`stable_ip`、`teardown`（含路由清理） | 密钥派生与成员策略在上层房间子系统（9.6 口径不变），经绑定层注入 |

Pending 语义映射（PC2 F.3，v2.2 口径）：`GateDecision::Pending(ticket)` 的唯一产生点是管线第 11 步 confirm=per-job/per-op 的人工裁决等待——请求挂起、票据入内存表、60s 守护计时；人工拒绝或超时 → `Deny(POL-010)`（拒绝退款），票据无效或重复 resolve → `Deny(POL-011)`；基座侧"Gate 周期复核"即票据超时守护的挂钩点。除逐单确认外的一切路径不产生 Pending。本架构下该语义完整保留：票据表与守护计时在 Dart 策略层（4.4 tick），基座周期复核经 GateHandle 回调 GateProxy。

### 3.3 绑定层设计（fabric_flutter）

绑定层是核心模块对 Flutter 生态的交付形态（指令 A3），组成三部分：

1. **bridge crate（Rust）**：flutter_rust_bridge 注解层，仅包装 fabric facade 重导出的公开类型——禁止触及基座 crate 内部；编译产物为各平台动态库（.so / .dylib / .dll / xcframework）；
2. **Dart 包**：类型映射（StreamRequest / GateDecision / EventStream 变体 / BaseSessionCtx → Dart sealed class 与记录类型）、异步 Gate 回调（经 isolate port 桥接）、事件广播 Stream、平台脚手架（Android .so 打包、桌面动态库加载、iOS xcframework 链接）；
3. **GateProxy**：实现基座 Gate trait 的 Rust 侧代理——`admit()` 转投 Dart PolicyEngine（异步裁决，带超时守护，见 9.3 补齐参数），裁决结果 Allow/Deny/Pending 回注基座。Pending 票据的产生与 resolve 全在上层，GateProxy 只透传。

事件流桥接：基座 EventStream（连接/违规/地址变化）与 EventSink（会话开/关/字节数）统一映射为 Dart 广播 Stream；上层 pt_bridge 消费并分发为领域事件（请求入站 → 策略层、会话变更 → 状态机与审计、连接事件 → 对端在线状态）。

### 3.4 复用方式与版本化

| 项 | 口径 |
| -- | -- |
| 独立版本 | fabric_flutter 以独立 semver 随基座发布；Dart API 与基座版本配套矩阵登记于绑定包 CHANGELOG |
| 破坏性变更 | 延续 PC2 F.1/R5 口径：提前一个里程碑通告并双版本并行一个周期；基座侧变更须经上层回归后合入 |
| 反向依赖禁止 | fabric-* 不得 import peercap-*（PC2 R2，CI 编译期检查）；绑定包不得依赖 peercap 侧任何 Dart 包（依赖审计） |
| 共享契约同步 | 帧格式、七个基座协议名（tcp/udp/uds/serial/usb/httpapi/mqtt）、错误码段位为两项目共享契约，双向同步、CI 校验一致（PC2 F.6 口径不变） |
| 复用门槛 | 最小示例工程 + API 文档随包交付（NFR-9）；复用方仅需实现 Gate trait 的 Dart 对应物 |

---

## 4. 上层应用架构（Flutter）

### 4.1 分层架构

```mermaid
graph TB
    subgraph SHELL["应用壳层 apps/peercap"]
        ADP["AdaptiveShell｜桌面壳（托盘/主窗）/ 移动壳（前台服务通知/底部 Tab）"]
        PAGES["三页式页面｜口令主页 / 动态 / 设置"]
        WGT["共享部件｜GateChain / PipelineSteps / ConfirmRing / QuotaBar / DenyBanner"]
    end
    subgraph SERV["应用服务层"]
        ST["PCState Notifier（Riverpod）｜世界数据 / 策略状态 / UI 状态"]
        TK["心跳 tick（1s Timer）｜票据守护 / 口令到期 / 通知轮换 / 撤销波清理"]
    end
    subgraph POLICY["策略层 packages/pt_policy（纯 Dart）"]
        ENG["PolicyEngine｜gate（开关链 5 步）+ runPipeline（12 步）+ 口令管理 + 审计链"]
    end
    subgraph BRIDGE["桥接与领域层"]
        BR["pt_bridge｜事件流映射 / GateProxy 注入 / 装配"]
        DOM["pt_domain｜领域类型 / CHANNELS / PIPE12 / GATE5 常量零漂移层"]
        DATA["pt_data｜drift 持久化（附录A schema）"]
    end
    ADP --> PAGES --> WGT --> ST
    TK --> ST
    ST --> ENG
    ENG --> BR
    ENG --> DOM
    ENG --> DATA
    BR --> DOM
```

依赖方向自上而下单向：页面只经状态树与动作函数触碰业务，状态机是唯一可变点；策略层与领域层为纯 Dart 包，不依赖 Flutter widget（可独立单测）；桥接层是唯一触碰 fabric_flutter 的位置（C7）。

### 4.2 目录职责

| 路径 | 职责 |
| -- | -- |
| `apps/peercap/lib/shell/` | AdaptiveShell：按设备呈现桌面壳（托盘 + 主窗）或移动壳（前台服务通知 + 底部 Tab）；L0 一体化按钮、通知栈、校时引导（6.2/6.3） |
| `apps/peercap/lib/pages/` | tokens_page（口令主页）/ activity_page（动态）/ settings_page（设置）——三页式 IA（7.1） |
| `apps/peercap/lib/widgets/` | 共享部件（7.3 组件对照表） |
| `packages/pt_domain/` | 领域类型（5.1）+ 常量零漂移层（5.2）+ 格式化工具 |
| `packages/pt_policy/` | PolicyEngine：gateRun / runPipeline / finalize / tick / 口令动作（签发/设置/两级撤销/到期）/ 审计链（5 章） |
| `packages/pt_bridge/` | fabric_flutter 封装：EventStream/EventSink → 领域事件分发、GateProxy 注册、装配入口（世界初始化） |
| `packages/pt_data/` | drift 库：tokens / sessions / audit / exposure / rooms / subject_gens 等表（schema 以 PC2 附录 A 为准）、L0 状态落库 |

### 4.3 状态管理与 epoch 守卫

全部世界状态收敛于单一 Riverpod Notifier（`PCState`），字段分四组（延续原型验证过的分组）：

| 分组 | 字段 |
| -- | -- |
| 世界数据 | peers / tokens / sessions / requests / rooms / audit / exposure / peerIdSelf / subjectGens |
| 策略状态 | l0 / caps（11 通道）/ exclusions / revokeWaves |
| UI 状态 | perspective / formFactor / tab（tokens, activity, settings）/ notifications / focusRequestId / skewGuideOpen |
| 运行状态 | now / bootedAt / clockSkewArmed（演示组——seed/注入加速等仅存在于原型，生产不含） |

设计要点：组件无本地业务状态（仅表单草稿用 StatefulWidget），一切裁决性状态进 PCState，保证双形态/双视角/重置后的一致性（PC3 P5）。**epoch 守卫**延续原型设计：管线为异步序列，模块级世代计数器在"重置/登出/世界重建"时 +1；每次异步管线启动捕获当前值，每步恢复后校验不一致则立即中止——半程请求不污染新世界。Grantee 请求的"对端裁决"等待同样受此守卫。

### 4.4 心跳 tick 职责（1s）

| 职责 | 触发条件 | 动作 |
| -- | -- | -- |
| 确认票据守护 | await-confirm 且 now > ticketExpiresAt | 状态 timeout（POL-010）、退款、审计 CONFIRM_TIMEOUT、通知；对位基座 Gate 周期复核挂钩 |
| 临时口令到期 | active 且 now > exp | state=expired、按能力关闭关联主体会话（经基座 API）、审计 TOKEN_EXPIRE、通知 |
| 通知轮换 | now - ts ≥ 6.5s | 移出应用内通知栈（同屏 ≤5 条上限） |
| 撤销波清理 | until ≤ now | 移出 revokeWaves |

tick 同时刷新 `now`，为全部倒计时（ConfirmRing、临时口令徽章、撤销波、会话时长）提供统一时钟。桌面与移动前台均为 1s Timer；Android 后台由前台服务保持 tick 存续（6.3）；iOS 后台无 tick 对位（6.4 边界）。

### 4.5 请求生命周期（生产时序）

```mermaid
sequenceDiagram
    participant B as 基座 fabric-convert
    participant GP as GateProxy（绑定层）
    participant PE as PolicyEngine（pt_policy）
    participant UI as 应用服务层（PCState / 待确认区）
    B->>GP: admit(StreamRequest)（未登记协议已在基座网络层直接关闭·D-4）
    GP->>PE: 转投 Dart 裁决（超时守护见 9.3）
    PE->>PE: 开关链 1~5：L0 → 登记复检 → L1 → L2 → L3
    PE->>PE: 管线 1~10：解码/验签/主体/时间窗/世代/jti/nonce/op/资源/配额 try_take
    alt 第 11 步需人工（per-job/per-op 或敏感命中）
        PE->>UI: GateDecision::Pending(ticket) → 待确认区置顶 + 系统通知（60s 票据）
        UI->>PE: 批准 / 拒绝 / 超时（POL-010 默认拒+退款；POL-011 票据已决）
        PE->>GP: Deny(POL-010) 或 续跑第 12 步
    end
    PE-->>GP: Allow → finalize：审计 ALLOW + 会话建立（经基座 API）
    GP-->>B: GateDecision 回注
    B->>UI: EventSink 会话开/关/字节数 → 审计数据源
```

实现要点（延续原型验证过的语义）：①批准后管线自第 12 步续跑并直接 finalize，不重跑第 11 步（避免二次确认）；②refund 按"方向 + 对端 + 通道"定位口令回退配额（used 下限 0）；③每步失败统一写状态 + 审计 STEP_FAIL；④Deny 全量留痕，审计链 prev→hash（5.5）。

---

## 5. 策略层与领域模型设计

### 5.1 领域类型（pt_domain，自原型 types.ts 平移）

| 类型 | 关键字段 | 说明 |
| -- | -- | -- |
| `Token` | jti / issuer / subject / direction(out,in) / **kind(temp,persist)** / caps / nbf / exp / genAtIssue / quota / confirm / state | 能力令牌；kind 二分临时与持久（5.3） |
| `Cap` | channel / ops / constraint | 能力范围：通道 + 操作集 + 约束（管线第 8/9 步核对对象） |
| `Session` | peer / channel / op / resource / direction / startedAt / state / closedReason / rate | 数据面会话；关闭原因留痕 |
| `AuthRequest` | peer / channel / op / resource / fingerprint / mode / sensitive / byGrantee / quotaCost / state / gate / steps / denyCode / ticketExpiresAt / refunded | 一次授权请求全过程（原型字段 unregistered 在生产由基座网络层先行处置，上层保留复检） |
| `GateStep` / `Step` | n / title / code / status(idle,run,pass,fail) | 开关链步与管线步的可视化状态 |
| `AuditEntry` | seq / ts / actor / event / detail / decision(Allow,Deny,Info) / code / hash / prev | append-only 审计条目，prev→hash 链接 |
| `Room` / `RoomMember` | members / gen / l1 / tun / virtualIp | 虚拟房间；gen 即 room_gen |
| `Exclusion` | room / peer / channel | L3 成员排除项（POL-020） |
| `RevokeWave` | subject / until | 撤销传播演示口径（在线通知倒计时 ≤10s） |

### 5.2 常量口径（零漂移层）

| 常量 | 内容 | 文档依据 |
| -- | -- | -- |
| `CHANNELS`（11 项） | 内置 5（print/fs/clip/serial/usb）+ 通用转发 3（tcp/udp/uds）+ 网关 2（httpapi/mqtt）+ 插件 1（wasm）；每项含 protocol/ops/acl/confirm/quotaUnit | 方案 6 章通道体系 |
| `PIPE12`（12 项） | 管线步骤与错误码：CHN-001 / AUTH-001~006 / CHN-010·011 / QUO-001 / POL-010 / 审计放行；偏差 >120s 转 AUTH-007 校时引导 | 详设 5.2 / 附录D |
| `GATE5`（5 项） | L0 → 登记检查 → L1 → L2 → L3（SWT-001 / D-4 / POL-020） | 详设 5.5 / 方案 6.5 |
| `TTL_OPTIONS` | 30 分钟 / 2 小时 / 8 小时 / 24 小时 | PC3 FR-B3 |
| `defaultQuota` | 页→20、次→50、MB→1024 | PC3 FR-B3 |
| `PERSIST_TTL` | 签发时刻 +5 年（持久口令演示口径，语义上直至撤销） | PC3 6.0 |

### 5.3 口令管理模块（临时/持久二分，承接原型第 5 章全部语义）

| 维度 | temp（临时口令） | persist（持久口令） |
| -- | -- | -- |
| 语义 | 限时授权 | 长期授权，直至撤销 |
| 有效期 | TTL ∈ TTL_OPTIONS，exp = 签发/设置时刻 + TTL | PERSIST_TTL，语义上直至撤销 |
| 到期行为 | tick 扫描 now > exp → state=expired、关闭关联会话、审计 TOKEN_EXPIRE、通知 | 不自然到期 |
| 徽章 | "临时 · 剩余 {fmtDur}"；剩余 <15min 琥珀紧急态 | "持久 · 长期有效" |
| 可逆性 | 设置可切为持久 / 续期（TTL 重选） | 可切为临时（TTL 自当前时刻重算） |

state 三态机（active / expired / revoked）与迁移、组件结构（口令主页 / 类型徽章 / 口令卡 / 设置对话框 / 签发对话框 / 待裁决置顶区）、动作契约（issueToken / setTokenKind / setTokenConfirm / setQuota / revokeJti / revokeSubject）与不变式——全部沿用原型已验证设计（PC3 第 6 章逐条对应），此处不再重复，差异仅两点：①`expireToken` 为演示注入动作，生产不含；②签发/设置/撤销动作在写库（pt_data）同时经基座产生对端通知事件。

口令与管线/心跳联动点同原型 5.4 节：第 4 步 AUTH-003 读 nbf/exp（偏差 >120s 转 AUTH-007）、第 5 步 AUTH-004 读 genAtIssue × subjectGens、第 6 步 AUTH-005 读 state、第 8/9 步读 caps、第 10 步 try_take 读 quota、第 11 步按 confirm × sensitive 裁决（`findTok` 按"方向+对端+通道+active"定位口令）。

### 5.4 密码学原语与跨语言一致性

| 原语 | 算法/规范 | Dart 实现 | 一致性锁定 |
| -- | -- | -- | -- |
| 令牌解码（CHN-001） | CBOR 规范化编码 | Dart cbor 库（规范编码参数锁定） | 与基座 ciborium 双向 fixture 字节级比对 |
| 验签（AUTH-001） | Ed25519 PureEdDSA，直签规范 CBOR 全文，验签方内置 Owner 公钥（PeerId） | Dart ed25519 库 | Rust（ed25519-dalek）签发样本 × Dart 验签、Dart 签发 × Rust 验签，双向 fixture 进 CI |
| 审计哈希 | SHA-256 链（prev→hash） | Dart crypto 包 | 替代原型演示级 FNV-1a（PC2 8 章生产口径） |
| 随机数 | CSPRNG | 平台安全随机 | — |

登记：算法与信任模型与 PC1 2.2 完全一致（Ed25519 直签规范 CBOR、无 JWT/X.509、离线校验零网络开销）；实现库由 Rust 更换为 Dart（C1），互通性以跨语言 fixture 强制锁定（NFR-7、8.1）。若 Dart 侧原语经审计不达标，备选路径为将原语下沉至绑定层 Rust 实现并保持 Dart API 不变（授权中立不受影响——原语属编解码与验签能力，非授权语义）。

### 5.5 审计链与持久化

drift（SQLite，WAL 模式，对齐 PC1 2.2 存储口径）；库表沿用 PC2 附录 A schema（tokens / sessions / audit / exposure / rooms / subject_gens 等，表清单以附录 A 为准，不引入方言差异）。审计链 append-only：`hash = SHA256(prev + event + detail + ts)`，`verifyChain()` 从 genesis 重放比对。L0 切断状态落库（重启后仍保持关闭，PC3 FR-D1 / AC-G5）；会话关闭原因（到期 / 撤销 / 开关）留痕于 sessions.closedReason。

---

## 6. 双形态与全平台适配

### 6.1 平台支持矩阵

| 平台 | 形态 | 关键平台能力 | MVP 适配要点 |
| -- | -- | -- | -- |
| Android 8.0+ | 移动 | Kotlin Foreground Service（平台通道拉起）、VpnService（TUN）、系统通知 | 对齐原型移动形态基线（前台服务常驻通知条显示活跃会话数）；打印消费端对接 android.print |
| iOS 14+ | 移动 | NetworkExtension（NEPacketTunnelProvider，TUN 对位）、UNUserNotificationCenter | 本地网络权限申请；**无 Android 前台服务对位**——边界声明见 6.4 |
| Windows 10+ | 桌面 | 托盘（tray_manager）、窗口（window_manager）、系统通知 | TUN 经 wintun 驱动 + 管理员权限（方案 2.3 口径）；打印对接 IPP Class Driver |
| macOS 12+ | 桌面 | 托盘、窗口、系统通知 | TUN 经 utun（tun-rs）+ 管理员权限；打印对接 CUPS/IPP |
| Linux | 桌面 | 托盘（tray-icon；备选 ksni DBus StatusNotifier）、窗口、系统通知 | X11 与 Wayland 差异沿用方案 7.10 闭环口径；TUN 管理员权限；无头服务端形态见 8.4 |

### 6.2 桌面形态

对齐 PC1 2.1 控制面形态语义（托盘 + 主面板）：托盘菜单（开放/切断状态、视角切换、退出）+ 主窗口（三页式 IA）；L0 一体化按钮（开放态=rose"紧急切断"含确认对话框"含已建立会话、300ms 内全关、落库持久化"，切断态=emerald"恢复开放"）；确认类事件走系统通知（S-2：确认走系统通知通道防仿冒），点按通知回应用内待确认区（通知不承载远程裁决动作）。UI 崩溃不影响转发与打印的守护进程级隔离在单进程形态下弱化（8.4 取舍声明），Linux 无头服务端部署选项保留。

### 6.3 移动形态

Android：Kotlin Foreground Service 经平台通道拉起（宿主进程内，Rust 核心随进程常驻）；常驻通知条显示活跃会话数、点按进入口令页（对齐 PC3 3.2 与原型 mobile 壳验证过的交互）；VpnService 授权流（TUN，FR-F2）；底部三 Tab 导航。前台服务保持 tick 存续与数据面运行；进程被杀后重启恢复世界状态（pt_data 落库）。

### 6.4 iOS 适配边界（v2.0 新增，回应 PC1 1.3 所列限制）

PC1 v2.2 第 1.3 节所列 iOS 限制随架构指令转化为工程边界项（PC3 2.5 变更登记 1），逐条回应如下：

| PC1 1.3 所列限制 | 本架构边界声明 |
| -- | -- |
| 本地网络权限模型 | iOS 14+ 需 NSLocalNetworkUsageDescription 与本地网络授权弹窗；发现与连接在授权拒绝时给出引导文案（对位 AUTH-007 类引导叙事） |
| 后台执行限制 | 无 Android 前台服务对位：应用前台活跃期间全功能；NetworkExtension 隧道活跃期间 TUN 数据面可持续；控制面后台事件唤醒依赖推送，列为后续演进，**MVP 不承诺后台常驻裁决** |
| TUN 形态 | NEPacketTunnelProvider 对位 VpnService；权限流与虚拟 IP 展示同 FR-F2 口径 |
| 通知 | UNUserNotificationCenter 对位系统通知栈；确认类通知仅提醒 + 跳转，不承载远程裁决 |

### 6.5 自适应与状态保持

AdaptiveShell 按运行设备天然定形态（手机=移动形态、桌面=桌面形态），布局断点处理窄桌面窗口（侧导航收窄为图标，对齐原型 SideNav 行为）；双形态共享同一 PCState，状态跨形态保持（PC3 P5）；双形态手动切换仅存在于原型介质。

---

## 7. 信息架构与界面设计

### 7.1 三页式 IA（承接 PC3 4.2，不变）

口令（主页：提示条 → 待确认置顶区 → 我的口令三分区 → 签发入口）/ 动态（请求列表 → 活跃会话 → 审计链）/ 设置（L2 开关 → 房间 → 暴露面登记 → 身份与运行态）。全局外壳：顶栏（视角切换、L0 一体化按钮）、系统通知栈、校时引导对话框（AUTH-007）。

### 7.2 视觉规范映射（原型 Tailwind 值 → Flutter 主题）

| 项 | 原型规范 | Flutter 落点 |
| -- | -- | -- |
| 底色 | 页面 #0b0c0f；卡片 #101116；浮层 #14151b | ThemeData.scaffoldBackgroundColor / CardTheme / DialogTheme |
| 语义色 | emerald=正常/放行；amber=等待/紧急；rose=拒绝/危险；cyan=TUN/入站；zinc=中性灰阶 | 自定义 AppColors 语义色扩展（ColorScheme 之外独立枚举，杜绝语义漂移） |
| 形状 | 卡片 rounded-xl、徽章/筛选签 rounded-full | BorderRadius.circular(16) / StadiumBorder |
| 排版 | 正文两级灰阶；标题 tracking-tight；编号 font-mono 小号 | TextTheme 主/次两级 + 等宽字体样式 |
| 动效 | 通知/卡片进出位移+缩放；管线步 run 态 amber 高亮 + 圆点脉冲 | AnimatedSwitcher / 隐式动画 + AnimationController 脉冲（不引第三方动画库） |

### 7.3 组件对照表（原型 React → Flutter）

| 原型组件 | Flutter 对应 | 说明 |
| -- | -- | -- |
| TokensTab / TokenCard / KindBadge | TokensPage / TokenCard / KindBadge | 口令主页（PC3 第 6 章） |
| TokenSettingsDialog / IssueDialog | showDialog 表单页 | 签发/设置/两级撤销二次确认 |
| PendingStrip | PendingStrip | 第 11 步待裁决置顶区 |
| GateChain / PipelineSteps | GateChainView / PipelineStepsView | 开关链 5 步 / 管线 12 步可视化 |
| ConfirmRing | ConfirmRing（CustomPainter） | SVG 倒计时环改自绘，≤10s 变红 |
| QuotaBar | QuotaBar（定制 LinearProgressIndicator） | ≥80% 琥珀、满额 rose |
| DenyBanner / StateBadge | DenyBanner / StateBadge | 拒绝横幅 / 状态徽章 |
| NotificationStack | 应用内 Overlay 栈 + flutter_local_notifications | 轻反馈与应用内栈分层（对齐原型 sonner/NotificationStack 分层） |
| demo-dock | **不迁移** | 演示介质专用（PC3 FR-A5） |
| desktop.tsx / mobile.tsx | AdaptiveShell（6.5） | 双形态合一 |

---

## 8. 工程质量与验证

### 8.1 测试策略

| 层 | 用例来源 | 覆盖 |
| -- | -- | -- |
| 策略层单测（pt_policy） | PC3 AC-1~12 逐条转为单测：开关链 5 步各失败点、管线 12 步逐步错误码断言（含 AUTH-007 分支）、口令 kind 迁移矩阵、两级撤销影响域、try_take/refund 原子性、超时票据守护 | 判定语义全量，不依赖 UI 与网络 |
| 跨语言一致性 fixture（CI） | Rust 签发令牌样本 × Dart 验签；Dart 签发 × Rust 验签；CBOR 规范化字节级比对 | NFR-7：五端判定一致性（5.4） |
| 绑定层集成测试（pt_bridge） | GateProxy 回调时序、Pending 票据产生与 resolve、EventStream/EventSink 事件映射、超时守护 | 契约对齐 PC2 附录F |
| 五端冒烟（CI 矩阵） | 构建产物 + AC-1/2/6/12 冒烟子集（AC-G1）；依赖审计（AC-G2） | 平台适配层 |
| UI golden 测试 | 三页关键态（空态/待裁决/切断态/撤销波）快照 | 视觉规范回归 |

### 8.2 静态与依赖治理

- Dart analyzer 全量通过；CI 五端构建矩阵；
- **webview 系插件禁用清单**：依赖审计脚本扫描全部 pubspec，出现 webview/浏览器内核类依赖即构建失败（C2，AC-G2）；
- 基座侧延续 cargo deny check / cargo audit 门禁（PC1 2.3 口径）；
- 反向依赖禁止：CI 编译期检查 fabric-* 不得 import peercap-*；绑定包不得依赖 peercap 侧 Dart 包（C7）；
- 共享契约（帧常量、协议名、错误码段位）双仓 CI 一致性校验（PC2 F.6/F.7 口径延续）。

### 8.3 性能与预算

NFR-8 预算目标（PC3 第 9 章）：Android 前台服务稳态内存增量 ≤60 MB、冷启动 ≤3 s（中端参考机型）、管线动画期满帧（60 fps 目标）。Gate 本地裁决经绑定层直调（同进程内存调用），延迟量级毫秒级；若高频 op 信封场景实测不达标，预留热点策略下沉方案（L0~L3 开关位图缓存于绑定层，变更时由 Dart 推送），该下沉不改变 Gate 语义与授权中立（裁决答案仍在上层策略）。

### 8.4 已知边界与取舍

| 边界 | 声明 |
| -- | -- |
| 单进程装配 | MVP 采用"UI + 策略 + 基座"同进程装配（对齐 PC2 2.1 peercapd 同进程装配与 Android 同进程 FFI 口径）；隔离性弱于"无头守护 + IPC"形态——UI 崩溃影响数据面，MVP 接受该取舍 |
| 无头服务端部署选项 | Linux 服务端保留 PC1 2.1 #3 形态：peercapd 无头运行 + UDS/Named Pipe JSON-RPC 控制面（PC2 11.1 设计），Flutter UI 作为控制面客户端接入；MVP 主线为单进程 |
| iOS 后台常驻 | 不承诺（6.4 边界声明）；控制面后台唤醒列为后续演进 |
| 演示物 | 种子世界、事件注入、演示加速、手动双形态切换仅存在于原型；生产世界由真实对端事件驱动，首启为空世界 + 本机身份 |
| 撤销传播计时 | ≤10s 在线传播口径不变；离线对端经权威判定（管线第 5/6 步）兜底，通知尽力而为（PC3 FR-B8） |

---

## 9. 原型映射与上游变更登记

### 9.1 原型 v1.1 → 生产架构映射

| 原型模块（Next.js 实物） | 本架构对位 | 说明 |
| -- | -- | -- |
| `store.ts` zustand 单一状态机 | pt_policy PolicyEngine + PCState Notifier（Riverpod） | 判定顺序与错误码即生产口径；epoch 守卫延续 |
| 模拟管线（纯前端动画序列） | pt_policy 管线（原语经 5.4 跨语言 fixture 锁定） | 12 步与错误码零漂移 |
| `chrome.tsx` 通知栈 | 应用内 Overlay 栈 + 系统通知（flutter_local_notifications） | S-2 语义一致 |
| `mobile.tsx` 前台服务通知条 | Kotlin Foreground Service + 常驻通知（平台通道） | 交互基线一致 |
| `desktop.tsx` / `mobile.tsx` 双形态壳 | AdaptiveShell（6.5） | 桌面/移动按设备自适应 |
| 三页式 IA / 共享部件 | pages/ + widgets/（7.3 对照表） | 交互基线全量承接（FR-A5） |
| `seed.ts` 种子世界 + 注入 | 首启空世界 + 真实对端事件 | 演示物不入生产 |
| ~~egui/iced（桌面）~~ ~~Kotlin Compose（Android）~~ | **Flutter 全平台统一 UI** | 架构指令变更点（9.2 登记 2/4） |
| ~~UDS JSON-RPC 控制面（MVP 主线）~~ | MVP 单进程装配；UDS 控制面降为 Linux 无头服务端部署选项 | 9.2 登记 5 |
| 审计 hash FNV-1a（演示级） | SHA-256 链（Dart crypto） | PC2 8 章生产口径 |
| 演示控制台保真度声明 | 移除（生产无演示物） | NFR-4 仅原型适用 |

### 9.2 上游文档同步清单（变更登记，随上游下轮修订归一）

| 序 | 上游位置 | 现口径 | 变更为 | 机制影响 |
| -- | -- | -- | -- | -- |
| 1 | PC1 v2.2 第 1.3/2.4 节 | "不覆盖 iOS（v1.1 显式声明）" | 客户端交付范围纳入 iOS（Android/iOS/Windows/macOS/Linux）；iOS 限制转化为适配边界工程项（本文 6.4） | 无（机制口径不变） |
| 2 | PC1 v2.2 第 2.1 节 | "Flutter（WebView 插件形态）……本项目整体不采用 Flutter"；替代架构为 egui/iced | Flutter 自绘形态纳入选型并成为主开发架构（指令 A1）；G4 红线本义（不使用 WebView 系承载 UI）不变，依赖审计延续；WebView 系排除理由四点不因 Flutter 自绘形态复活 | 无（红线本义保持） |
| 3 | PC1 v2.2 第 2.1 节 #2 | 控制面三形态：CLI / 托盘+原生对话框 / egui 或 iced GUI | 桌面 GUI 形态改为 Flutter 主窗 + 托盘；CLI 保留（运维与脚本化） | 无 |
| 4 | PC1 v2.2 第 2.1 节 #4 / PC2 3.3 | Android：Kotlin + Jetpack Compose 原生 UI + uniffi-rs FFI | Flutter UI + fabric_flutter 绑定（FFI 形态不变，同进程） | 无 |
| 5 | PC2 v2.2 第 11.1 节 | UDS/Named Pipe JSON-RPC 控制面（UI 与守护进程解耦） | MVP 主线为单进程装配（本文 8.4）；UDS 控制面保留为 Linux 无头服务端部署选项 | 无 |
| 6 | PC1 13 章交付里程碑 / PC2 W1~W6 | 客户端 UI 工作项按原生栈拆分 | 客户端 UI 工作项合并为 Flutter 单代码库工作项；核心模块里程碑 M1~M4 不变，绑定包（fabric_flutter）为基座新增交付物（随基座发布） | 无 |

同步原则：全部变更仅触及**实现形态**，机制口径（判定链 5 步、管线 12 步、错误码、per-subject 撤销、TUN、审计链、基座授权中立）零变更；PC1/PC2/PF 的修订已登记版本路线图（version.json roadmap，待排期）。

### 9.3 设计补齐参数登记（上游未定义处，由本文补齐并随上游修订归一）

| 参数 | 取值 | 性质 |
| -- | -- | -- |
| Gate 裁决超时 | 2 s（可配置），超时按 Deny 处理（默认拒绝语义） | 本文 MVP 补齐；PC2 F.3 未定义 Dart 桥接场景的裁决时限 |
| Android 最低版本 | 8.0+ | 本文 MVP 口径 |
| iOS 最低版本 | 14+（iOS 14 起适用本地网络权限模型） | 本文 MVP 口径 |
| 绑定包命名与交付 | fabric_flutter，随基座仓库发布、独立 semver | 本文新增交付形态；基座里程碑登记见 9.2 #6 |
| 状态管理 / FFI 桥 | Riverpod 3.x / flutter_rust_bridge 2.x | 本文选型 |
| 移动端资源预算 | 前台服务稳态内存增量 ≤60 MB、冷启动 ≤3 s、满帧 60 fps | PC3 NFR-8（预算目标，可修订） |

---

## 10. 修订记录

| 版本 | 日期 | 变更说明 |
| -- | -- | -- |
| v2.0 | 2026-11-23 | 架构重构发布（主版本，依架构指令）：对象从"交互原型技术基线"重构为"客户端 MVP 生产技术架构"——三层架构（核心模块 PeerFabric 独立项目 / 绑定层 fabric_flutter / 上层应用 PeerCap Flutter 客户端）；新增核心模块设计（授权中立红线、附录F 契约摘录、GateProxy、复用与版本化）、Flutter 上层应用架构（Riverpod 单一状态树、epoch 守卫、生产请求生命周期时序）、策略层设计（领域模型平移、常量零漂移层、口令管理承接、密码学原语与跨语言 fixture、drift 持久化）、全平台适配（五端矩阵、iOS 适配边界逐条回应 PC1 1.3、桌面/移动形态）；新增 9.1 原型映射表（更新生产对位）、9.2 上游同步清单（6 项变更登记）、9.3 设计补齐参数登记；v1.0 原型设计封存于历史归档/v1.0 |
| v1.0 | 2026-11-23 | 初始发布：确立原型 v1.1 设计基线——五层单向依赖架构、临时/持久口令二分模型（kind/state 迁移/管线联动点）、epoch 守卫与请求生命周期时序、口令管理模块（组件/动作契约/交互流）、三页式 IA 与视觉规范、演示引擎、E2E 验证记录与生产实现映射表 |
