# Swallowdesk 对接基座后端 Implementation Plan

> Status: APPROVED
> Source: .claude/artifacts/designs/backend-integration.md（spec，ALIGNED）+ PFA v1.3 第 6 章 + PFR v1.3 第 10 章 FR-BIND-01~07
> Mode: (default)
> Iterations: 2 / 3
> Author: user
> Last updated: 2026-12-01

## Requirements summary

把 Swallowdesk（Flutter 演示 UI）从假数据切换到真实基座数据/动作：基座侧开工 fabric_flutter 绑定包（FRB 注解层 + Dart 包，FR-BIND-01 口径），事件经 FRB Stream 桥接 NodeEvent，桌面三端（macOS/Windows/Linux）先行；传输页消息发送与固定口令为演示断层（显式标注，禁止临时承载）。

## Acceptance criteria（继承 spec AC-1~7）

- AC-1 macOS Debug 构建加载基座动态库成功，首页本机 ShortId 与 CLI 身份输出一致
- AC-2 凭设备代码+口令连接 → AUTH 成功，对端进连接设备页；口令错/对端离线有失败分支
- AC-3 我的设备页树（权限→设备）与基座 allow 状态一致；续期/回收生效（allow.toml/CLI 双侧核对）
- AC-4 分组创建/入组/共享登记，UI 与 CLI `fabric group` 双侧一致
- AC-5 统计页四元组（次数/累计时长/字节/最近一次）与 usage 日志一致
- AC-6 在线/离线事件经 Stream 推达 UI，无需手动刷新
- AC-7 传输页设备/分组列表与在线状态真实；消息发送区带"演示数据"显式标注

## RALPLAN-DR

### Principles

- 最小代码：绑定 crate 只写 FRB 注解包装，不造抽象；Swallowdesk 沿用 AppState(ChangeNotifier) 模式，不引入新状态框架
- 外科手术式：6 页面 UI 结构不动，只换数据源；演示断层处保留 DemoDataSource 可切换（spec 既定）
- 事件当触发器、查询当事实源：事件只驱动"重新拉快照"，不携带完整状态，映射错误影响面最小化
- 每批次以一条 AC 收口，批次间依赖单调（无并行批次间依赖环）

### Decision drivers

1. Windows 无 UDS 且 IPC 无事件推送（spec ADR 0001）→ 绑定面必须进程内 FFI，Swallowdesk 桌面端 in-process 自起 FabricNode
2. macOS 先行验证 → 批次①以 macOS 端到端（加载+ShortId）收口，Windows/Linux 产物压到批次⑧
3. FR-BIND 红线 → Dart 侧零 peercap 依赖、Rust 侧仅 fabric facade（CI 审计进批次⑧）
4. FRB 版本口径：绑定层技术选型核查报告 v1.0 在册 flutter_rust_bridge 2.13.0，锁定 2.13 系列

### Viable options

**Option A：进程内自起节点 + 全局单节点 + broadcast 事件分发（favored）**
- 实现思路：bridge crate `init()` 内部 `FabricNode::new` 起节点，`Arc<FabricNode>` 存 OnceLock；事件 Receiver 由转发任务接管后经 `tokio::sync::broadcast` 分发给 Dart 订阅者；API 面为模块级函数（init/identity/status/peers/token/allow/group/usage/connect/events）
- 改动文件：crates/fabric_flutter/*（新建）、packages/fabric_flutter/*（codegen 生成）、Swallowdesk lib/repository.dart 等
- Pros：API 面最窄、代码最少；单节点与"一个应用进程一个基座节点"现实一致；broadcast 解决 Receiver 单消费者与 Dart 重订阅（热重载）
- Cons：隐式全局状态，多实例测试不可行（Rust 侧单测直接构造 node 实例规避，不依赖全局）

**Option B：RustOpaque 句柄式 API（rejected）**
- 实现思路：FabricNode 包装为 opaque class，Dart 持句柄管理生命周期，事件流为实例方法
- Pros：FRB 惯例一致、多实例友好、显式所有权
- Cons：DTO/生命周期代码量明显增多；Swallowdesk 永远单节点，多实例能力无现实需求（YAGNI）；Gate 参数、配置对象都要跟着变句柄
- invalidation rationale：不是陪跑选项——若未来出现"一个应用多节点"需求，B 是正确形态；v1 以 A 起步、注解层薄包装下向 B 迁移成本低

**Option C：CLI 子进程 + IPC（rejected，spec ADR 0001 已否决）**
- Windows 无 UDS 通道、IPC 单查询短连接无事件推送，AC-6 无法达成

### Implementation steps

批次依赖：① → ② → ③ → ④ → ⑤ → ⑥ → ⑦ → ⑧（⑧ 仅依赖 ①，可提前并行，默认按序）。

**批次① 绑定包骨架 + 身份面 + macOS 加载（收口 AC-1）**
1. 新建 `crates/fabric_flutter/Cargo.toml`：crate-type=["cdylib","lib"]，依赖 fabric（path）、flutter_rust_bridge 2.13、tokio；根 `Cargo.toml:3-9` workspace 成员加入
2. 新建 `crates/fabric_flutter/src/api.rs` FRB 注解函数：`init(data_dir: Option<String>) -> InitInfo`（内部 NodeConfig 装配 + `FabricNode::new` node.rs:203 + AuthState 缺省 Gate auth.rs:679 + 事件 Receiver 转发任务）、`short_id()`（short_id_of auth.rs:46）、`peer_id()`、`status()`（state() node.rs:283 → SharedState 映射）、`peers()`（peers_snapshot node.rs:538 → PeerViewDto）
3. frb_codegen 生成 `packages/fabric_flutter`（name=fabric_flutter，pubspec publish_to: none）；DTO 手写在 api.rs（NodeEventDto/PeerViewDto 等）
4. 新建 Swallowdesk `lib/repository.dart`：`abstract AppRepository` + `DemoRepository`（包装现有 data.dart 常量）+ `FabricRepository`（经 fabric_flutter）；`AppState`（main.dart:16）持有 repository 字段；批次①仅接身份面（`Me.shortId` 数据源 home_page.dart 替换）
5. macOS 产物：`cargo build -p fabric_flutter --release` + 构建脚本复制 fabric_flutter.dylib 到 `macos/Runner/Frameworks/`；Swallowdesk `pubspec.yaml` 加 path 依赖 packages/fabric_flutter；Dart 侧 ExternalLibrary 配置加载路径
6. Rust 冒烟单测 `crates/fabric_flutter/tests/bind_smoke.rs`：临时 data_dir → init → short_id 非空 → status 可查 → 长驻任务存活（tokio runtime + node spawn 兼容性验证点）
7. 验证 AC-1：`flutter run -d macos` 首页 ShortId 与 CLI `id` 命令族（cli/src/lib.rs）输出对拍

**批次② 事件 Stream + 状态桥接（收口 AC-6）**
1. api.rs 增 `subscribe_events(sink: StreamSink<NodeEventDto>)`：批次①转发任务改为 broadcast channel 分发；NodeEvent 六变体（events.rs:7-23）→ NodeEventDto sealed class 映射
2. Swallowdesk 侧订阅入口（repository.dart FabricRepository.stream）→ AppState 桥：PeerConnected/PeerDisconnected 更新 peers 在线态 + commit()；事件触发重拉 peers 快照（触发器原则）
3. 断线语义：Dart 重订阅 + 订阅后立即拉一次全量快照兜底（broadcast lag 容错）
4. 验证 AC-6：双实例联调（两份 data_dir + 独立端口），对端启停翻转 UI 在线态

**批次③ 首页 + AUTH 连接真实对接（收口 AC-2）**
1. api.rs：`token_create(name, expires_secs)`（TokenStore.create auth.rs:134，明文仅返回一次）、`token_list`/`token_revoke`（auth.rs:185）；首页"刷新口令"= revoke 旧 + create 新（基座无刷新语义，续签=重建）
2. api.rs：`credential_add(short_id, token)`（add_credential node.rs:394）、`connect(short_id, token)`（dial node.rs:311 → wait_verified node.rs:406 异步，返回结果/错误码）
3. 首页连接对话框真实调用 + 失败分支（FabricError 错误码段位 → Dart Exception 映射）；固定口令入口置灰标注"待基座能力"（演示断层二，main.dart:26 fixedPwd 保留状态不启用）
4. 最近连接：AUTH 成功后写本地记录（shared_preferences），首页 recents 数据源替换
5. 验证 AC-2：双实例凭口令连接成功/口令错/对端离线三分支

**批次④ 设备页真实对接（收口 AC-3）**
1. 核对 data.dart 假数据形状 vs 基座真实形状（首步）：Share/ShareChild/Grant/GrantChild 字段映射到 AllowEntry（allowfile.rs:42-56）+ PeerView.grant；TTL 剩余时间按 share_expires_at 可得值展示，取不到的显示"未设置"（映射缺口见 Risks R4）
2. api.rs：`allow_entries()`（AuthState 条目 + peers_snapshot 组合成树）、`allow_add(peer, proto, target, usage_ttl, share_ttl)`（AllowFileGate.add allowfile.rs:133 / register_allow auth.rs:580）、`allow_renew`（node.allow_renew node.rs:654）、`allow_revoke`（auth.rs:594）
3. device_page.dart 双 tab 数据源替换（myShares/myGrants → repository），动作按钮接真实 API
4. 验证 AC-3：与 allow.toml 及 CLI allow 命令族（cli/src/lib.rs:691）双侧核对 add/renew/revoke

**批次⑤ 分组页真实对接（收口 AC-4）**
1. 前置核实（强制首步）：组创建/入组的确切入口——以 CLI group 命令族（cli/src/lib.rs）与 group_request 信封（group.rs:557-592）为基准核实，回写本 plan 该节
2. api.rs：`group_view`（node.rs:431）、`group_local_view`（node.rs:436）、`group_grant/group_revoke`（node.rs:465/479）、组侧 `group_snapshot/group_register/group_leave`（group.rs:932/945/993）；"是我共享的"标签 = 共享登记 owner 比对
3. groups_page.dart 数据源替换；验证 AC-4：与 CLI `fabric group` 双侧核对

**批次⑥ 统计页真实对接（收口 AC-5）**
1. 核对假数据形状（首步）：基座 usage 仅四元组 UsageQuad{count,bytes,secs,last_at}（usage.rs:63-69），UI 假数据的"12 页""9 个文件"等特化字段无基座承载——stats_page.dart 行展示适配为四元组口径
2. api.rs：`usage_views()`（views() usage.rs:224 源端/消费端双视图 → OutStat/UseStat DTO）、`usage_peer_summary`（usage.rs:240）
3. stats_page.dart 数据源替换；验证 AC-5：与 usage/events.jsonl（~/.fabric/usage/）对拍

**批次⑦ 传输页列表真实化 + 演示断层标注（收口 AC-7）**
1. transfer_page.dart 会话列表 = 真实 peers（在线态走批次②事件）+ 真实 groups；chatPeerMeta（data.dart:289）改走 repository
2. 消息区保留 chatMsgs 假数据 + 顶部"演示数据"横幅显式标注（演示断层一，禁止 echo/tcp 临时承载）
3. 验证 AC-7

**批次⑧ 桌面三端产物 + CI 审计**
1. Windows .dll / Linux .so 构建脚本 + CI 矩阵（macOS 已在①）
2. FR-BIND-06 审计进 CI：packages/fabric_flutter/pubspec 依赖检查（零 peercap Dart 包）+ bridge crate 依赖检查（仅 fabric facade）
3. 绑定包 CHANGELOG 建档：Dart API × 基座版本配套矩阵（PFA 6.3 口径）
4. 三端加载冒烟（有环境则实机，无环境登记既有待办）

### Workspace setup

- 实施前分别运行 `git status --short` 与 `git branch --show-current`（SwallowP2p 与 Swallowdesk 两仓库）。
- 工作树干净且将修改代码时，先询问用户是否建 worktree（`git worktree add -b codex/fabric-bind ../SwallowP2p-fabric-bind`）。
- 按用户规则：不自动 git 提交，提交由用户决策；若树已 dirty，保护现有改动不混入。

## Risks & mitigations

| Risk | Mitigation |
|---|---|
| R1 FRB 2.x 与工具链兼容（PFA 8.4 风险 9 在册） | 锁定 2.13 系列；批次①冒烟单测先行，不兼容即停在批次① |
| R2 FabricNode::new 需 tokio runtime 上下文，与 FRB async executor 结合未验证 | 批次① bind_smoke.rs 显式验证长驻任务存活；不行则绑定 crate 自建 runtime 托管 |
| R3 in-process 节点与 serve 常驻进程并存冲突（端口/身份与 allow.toml 并发写） | v1 文档口径：桌面端 in-process 为标准形态、serve 面向无 UI 主机；端口/数据目录配置化，联调用独立 data_dir 实例 |
| R4 假数据形状 > 基座真实形状（打印页数、文件数、TTL 百分比进度等无承载） | 批次④/⑥ 首步逐字段核对，UI 适配四元组/可得字段，取不到的显示"未设置"，不造数据 |
| R5 组创建/入组入口未核实 | 批次⑤强制首步核实并回写 plan，CLI group 命令族为基准 |
| R6 TokenStore 无刷新语义 | UI"刷新"= revoke+create；明文仅 create 返回一次，UI 复制提示一次性 |
| R7 事件 broadcast lag 丢消息 | 触发器原则：事件只触发重拉快照，状态以查询为准；重订阅后全量拉一次 |
| R8 Windows/Linux 交叉工具链缺失（.work 在册） | 产物压批次⑧，缺环境则沿用在册延后口径 |

## Verification steps

- AC-1：`cargo test -p fabric_flutter` 冒烟绿 → `flutter run -d macos` 首页 ShortId 与 CLI `id` 命令族输出一致
- AC-2/6：双实例联调脚本（两份 data_dir + 独立端口），连接三分支 + 在线态翻转无手动刷新
- AC-3：`cargo run -p fabric-cli -- allow`（Add/Renew/List，cli/src/lib.rs:691）与 UI 双侧一致 + allow.toml 落盘核对
- AC-4：`fabric group` 命令族与 UI 双侧一致
- AC-5：`fabric status` usage 双视图（ipc.rs:74-90）与 UI 四元组一致，抽查 usage/events.jsonl 明细
- AC-7：UI 目视（列表真实 + 演示标注横幅存在）

## Open questions

- 组创建/入组确切 API 入口（R5）——批次⑤首步核实，不阻塞批次①~④
- 绑定包 v1 API 不含 GateProxy 异步裁决桥接（FR-BIND-03/AC-BIND-02）：spec API 面清单未点名它，v1 用基座缺省 Gate（AuthAllowGate auth.rs:679）承载口令+allow 准入语义；该裁剪为显式决策，登记 follow-up 待上层自定义策略需求出现后排期

## ADR

- **Decision**：基座侧新建 fabric_flutter 绑定包（bridge crate + Dart 包，仓库内 crates/fabric_flutter + packages/fabric_flutter），进程内 FFI 全生命周期包装 FabricNode（init 自起节点），全局单节点 + broadcast 事件分发；Swallowdesk Repository 层 Demo/Fabric 双数据源；v1 用基座缺省 AuthAllowGate。
- **Drivers**：Windows 无 UDS（决定性）→ 进程内 FFI；macOS 先行（决定性）→ 批次①端到端收口；FR-BIND 红线（决定性）→ CI 审计；最小代码 → Option A。
- **Alternatives considered**：A chosen；B rejected（多实例能力 YAGNI，迁移成本低，非陪跑）；C rejected（spec ADR 0001 在案）。
- **Why chosen**：事件推送硬需求（AC-6）只有进程内可达成；全局单例 API 面最窄、代码最少；FRB 注解层是天然稳定边界，后续迁移 Option B 成本可控。
- **Consequences**：Swallowdesk 桌面端成为"自带基座节点"的应用，与 serve 常驻形态并存需文档口径（R3）；绑定包 semver 从批次⑧起承担配套矩阵义务；GateProxy 桥接延后不阻塞 v1 全部 AC。
- **Follow-ups**：GateProxy 异步裁决桥接（FR-BIND-03/AC-BIND-02）待上层策略需求；固定口令能力待基座 token 自设值设计；传输消息/文件协议待基座排期（演示断层）；Android/iOS 交叉编译矩阵（AC-BIND-02 后行，.work 在册）。

## Review trail

- Planner draft v1：Option A（全局单例+进程内）/ B（opaque 句柄）/ C（CLI+IPC），批次①~⑧
- Architect challenge v1：steelman = in-process 与 serve 生态互不可见、并发写竞态，要求 attach 模式；回应 = attach 拿不到事件流，AC-6 不可达，in-process 是唯一全平台统一路径（采纳，R3 显式化）；tension① 最小 API vs 长期 semver（采纳：命名按 semver 标准、实现按最小）；tension② broadcast lag（采纳：触发器原则 R7）
- Critic verdict v1：REVISE——缺 R4 形状映射、R5 组入口核实、AC 对拍命令不具体
- Planner draft v2：补批次④/⑥首步形状核对、R5 强制首步+回写、verification 具体化到 cli 命令与 jsonl 抽查
- Critic verdict v2：APPROVED，reservations：批次⑤排期建立在未核实的组入口上（已转强制首步）；FRB/runtime 结合是批次①最大不确定性（已转 R2 显式验证点）；RESERVATION 保留：AC-4 双侧核对依赖 CLI group 命令族在双实例场景的操作路径，批次⑤验证前需再确认 CLI 指定 data_dir 的能力
- Final iterations: 2 / 3
