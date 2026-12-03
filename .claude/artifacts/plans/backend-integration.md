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
1. 前置核实（强制首步，2026-12-02 已完成并回写）：组承载 = `NodeConfig.group.enabled`（GroupState::new 构造时定型，group.rs:198），**in-process 桌面节点可同等承载 G 角色，无需 serve 常驻进程**——init 设 `group.enabled=true` + `pool_file=data_dir/group_pool.toml` 即恒以 G 角色起（空池自愈：管理员恒为成员表首条）。「创建分组」= 签发组口令（TokenStore.create_group 固定 id "group"，明文一次性；已创建判定 = token_list 存在 role 记录，cli issue_group_token 同口径）+ 组 id = 本端短 id。入组（成员）= add_credential(G短id, addr, token) → dial → wait_verified → group_snapshot（AUTH 通过自动入组 4.7.3）；add_credential 仅内存 upsert 不落盘 → 绑定层自持久化 data_dir/group_peers.toml（[[peer]] 同 fabric.toml 格式，init 时重载 targets）。组动作双面：G 本机 = node.group_view/group_grant/group_revoke/group_rotate/group_remove_member；成员面 = client 函数（group_snapshot/register/revoke/leave，不依赖本端组角色，需与 G 已认证连接）。组口令签发基座无 FabricNode 入口 → 基座侧补 `group_token_issue/group_created` 两方法。R4 映射：组名基座无承载不造数据（展示组 id）；成员/条目无名字 → 短 id + formatSid；"我共享的" = entry.owner == 本端 peer_id；成员在线态 = GroupMember.peer_id 与 peers_snapshot 比对；G 离线 → 快照不可得显示"未设置"
2. api.rs：GroupMemberDto/GroupEntryDto/GroupViewDto + `group_created/group_create/group_rotate/group_my_view`（G 面）+ `group_join/group_joined_views/group_grant/group_revoke/group_leave/group_remove_member`（成员面走 G 短 id 定位条目，惰性重连 dial+verified 后 snapshot；多组并发拉，失败返回 None 不造数据）；基座侧 FabricNode 补 group_token_issue/group_created；TDD：ac4_group.rs（纯函数映射 + G 面流程 + 成员面双实例流程）
3. groups_page.dart 数据源替换；验证 AC-4：与 CLI `fabric group` 双侧核对

**批次⑥ 统计页真实对接（收口 AC-5）**
1. 前置核对（首步，2026-12-02 已完成并回写）：基座账面 = GroupUsageAgg{owner,consumer,proto,target,count,bytes,secs,last_at}（usage.rs，记账经 record_admit/record_close 聚合）；views() 双视图 = owner/consumer==self_peer 过滤（usage.rs:224），FabricNode::usage_views() 已暴露（node.rs:732），peer_summary 未在 FabricNode 暴露（需补 usage_peer_summary 薄包装）。UI 假数据特化字段（metric="12 页 · 4.6 MB"、files="9 个文件 · 236 MB"、KPI"传输文件"）无基座承载 → 四元组适配：行指标 = 时长·字节文案，KPI 传输文件 → 累计时长，占比条按 count 保留（可计算）。聚合口径 = 统计页按 proto 维度跨 target 求和（count/bytes/secs 可加、last_at 取 max），与设备页 proto×target 树（批次④）维度不同属展示层口径，不造数据。
2. api.rs：OutStatDto/UsageUserDto/UseStatDto/UseRowDto/PeerUsageDto/UsageQuadDto + out_stats_tree/use_stats_tree 纯函数（聚合在 Rust 侧，沿 grants_tree 先例；短 id 用既有 short_of 回退链）+ usage_out_stats/usage_use_stats/usage_peer_summary 三 API（原口径 usage_views() 单 API 拆双 API 贴 UI 两 tab；peer_summary 服务单对端汇总查询面）；基座 FabricNode 补 usage_peer_summary；TDD：ac5_stats.rs（纯函数映射 + 空/记账账本 API 冒烟；记账语义已由 fabric-node usage.rs 单测覆盖，绑定层不再造会话重测）
3. stats_page.dart 数据源替换（demoMode 保留原型）；验证 AC-5：与 usage/events.jsonl（~/.fabric/usage/）对拍
   **批次⑥ 完成回写（2026-12-02，AC-5 全 PASS）**：ac5_stats 3/3 GREEN；CLI 双实例对拍全通——G/M 双实例 echo 两轮后 G status --json usage 双视图（source=[{owner=G,consumer=M,echo,count=4,bytes=0,secs=0}]/consumer=[]）与绑定层 usage_views() 同源一致，events.jsonl/agg.json 抽查吻合；tcp 形态补 bytes 证据（bytes_tx/rx=32，agg bytes=64 入+出和，target 维度记账）；GUI 冒烟两 tab PASS——我的统计 KPI/占比表/明细卡与记账一致（db99-8da4-b6e0-029c · 2 次），使用统计空态。观察项（基座事实）：echo 形态 bytes/secs=0、M 端消费视角 bytes=0、secs 取整秒；「开通权限数」KPI=state.shares 启动快照（事件桥/页面动作驱动刷新，外部文件变更不感知）。教训：CLI bin 须与库同步重建（旧二进制缺记账致对拍假失败）。明细见 SwallowP2p/.work/执行文档.md 第 109 条。

**批次⑦ 传输页列表真实化 + 演示断层标注（收口 AC-7）**
1. transfer_page.dart 会话列表 = 真实 peers（在线态走批次②事件）+ 真实 groups；chatPeerMeta（data.dart:289）改走 repository
2. 消息区保留 chatMsgs 假数据 + 顶部"演示数据"横幅显式标注（演示断层一，禁止 echo/tcp 临时承载）
3. 验证 AC-7
   **R1 核对回写（2026-12-02）**：会话列表现源 = chatMsgs.keys（data.dart 假消息 Map，key=设备短 id / 'g:'+组id）；chatPeerMeta 从假 groups/peerBy 取（name/avc/online/sub）；在线点批次②已接真（state.peerOnline，组分支 L100 恒 true 待精确化）。真实化数据源（Rust 侧零改动，批次②⑤ API 已就绪）：设备会话 = state.peers（PeerSnapshot 无 name/sub 字段 → 名称=短 id 4-4-4-4 分组格式、sub=direction+via_relay 文案，取不到不造数据）；分组会话 = myGroup（'g:'+id，恒在线）+ joinedGroups（快照 null = G 不可达离线，成员数=members.length）。改动面：transfer_page.dart（列表数据源真实分支 + 演示横幅 + meta 构造局部化）+ main.dart（L345 chatTarget 缺省取真实列表首个；peerOnline 组分支按快照态精确化；会话空态提示）；data.dart chatPeerMeta 保留给 demoMode。R4：flutter analyze 基线持平 + GUI 冒烟（协作式截图）+ demo 模式回归。
   **完成回写（2026-12-02，AC-7 全 PASS；git 未提交）**：Rust 侧零改动（批次②⑤ API 已覆盖）。R3 Dart 改动两文件——transfer_page.dart：_convKeys()（demo=chatMsgs.keys；真实=peers shortId + myGroup 'g:id' + joinedGroups 全部，快照 null 保留键位按离线呈现）+ _metaOf() record（设备=formatSid/蓝/「出站·直连」文案；组=myGroup 恒在线「分组·N 成员」、joinedGroups 快照态、G 不可达「分组·G 不可达」、组名「组 formatSid」不造数据）+ build() 真实空态分支（无对端无分组 → inbox 图标「暂无会话」提示）+ _buildFlow 顶部演示横幅（「演示」offb Badge + 「消息收发为原型演示数据（尚未接通基座消息面）」）+ L258-260 RELAY 徽章条件化（demo 恒显原型零变化 / 真实设备按 viaRelay 快照 / 组不显示——首轮冒烟发现恒显 bug 修正）；main.dart：peerOnline 组分支精确化（myGroup 恒在线 / joinedGroups 快照态）+ _chatFirst()（chatTarget null 缺省：demo=chatMsgs 首；真实=peers 首 → myGroup → joinedGroups 首键 → ''）。chatMsgs/chatPeerMeta 保留 demoMode 专用。R4 冒烟（协作式）两轮 PASS：首轮 = 会话列表 2 行（设备行 formatSid 蓝头像绿点 + 组行「群」徽章紫头像绿点）+ 演示横幅 + 消息区空（真实对端无假消息）+ 事件桥实时刷新（nc 触发后 peers 快照 0→1）；修正轮 = 直连会话头部不再显示 RELAY、在线徽章/横幅/列表渲染不变。验证：flutter analyze 0 error、18 issues 基线持平。观察项（登记）：GUI app 重启自动签发 swallowdesk token 并清理其他临时 token（基座批次③启动行为）→ 外部 CLI 联调凭据须重签；tunnel 管道结束后镜像监听进程可残留占端口（重开前需清理）；_metaOf.sub 为元信息备用字段，列表行第二行沿用原型消息 preview 语义（真实对端无消息为空白，非回归）。

**批次⑧ 桌面三端产物 + CI 审计**
1. Windows .dll / Linux .so 构建脚本 + CI 矩阵（macOS 已在①）
2. FR-BIND-06 审计进 CI：packages/fabric_flutter/pubspec 依赖检查（零 peercap Dart 包）+ bridge crate 依赖检查（仅 fabric facade）
3. 绑定包 CHANGELOG 建档：Dart API × 基座版本配套矩阵（PFA 6.3 口径）
4. 三端加载冒烟（有环境则实机，无环境登记既有待办）
   **完成回写（2026-12-02；批次①~⑧ 全部收口，git 未提交）**：交付 4 项——scripts/audit-bind.sh（FR-BIND-06 审计，本地手动 `sh scripts/audit-bind.sh`；**不进 CI**——ci.yml 去留用户决策 2026-12-02 选"直接删除不补"，workflows 收敛为 release.yml 单文件，反向依赖违规无 CI 门禁靠本地脚本保障）+ scripts/build-bind.sh（桌面三端构建：macOS host 原生 / Windows mingw 交叉 / Linux 缺链 fail-fast 提示走 CI）+ .github/workflows/release.yml 扩展（三平台矩阵加 fabric_flutter 构建，fabric-bind-{tag}-{triple}.zip 独立资产，CLI 资产口径零改动；不加审计 job，tag 发布线保持纯构建发布）+ packages/fabric_flutter/CHANGELOG.md（绑定包 0.1.0 ↔ 基座 0.1.0 配套矩阵 + 27 API 面清单）。附带修复 Windows 编译阻塞 bug：api.rs group_peers_save 的 PermissionsExt 无平台门控（批次④引入）→ #[cfg(unix)] 门控（Windows 跳过 0600 收紧）。验证：audit 本机 PASS；build-bind 三段实测（macOS dylib ✓ / Windows dll 18.2MB ✓ / Linux fail-fast ✓）；YAML 语法 ✓；测试基线 GREEN（ac3/ac4/ac5/bind_smoke/event_bus 全绿，ac6 在册 ignore；ac2_auth_connect mDNS 环境阻塞 106 条在册跳过）；clippy 0 告警；macOS 加载冒烟引用批次⑦ flutter run 全程证据。遗留：Windows/Linux 实机加载冒烟 + release 矩阵首次 tag 实跑验证（待办计划登记）。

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
