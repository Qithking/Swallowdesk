# requirement 差距收口（上层应用）实施计划

> Status: APPROVED（1 轮通过，含 3 条 reservations）
> Source: SwallowP2p/requirement.md（requirement v0.2，用户指令"检查还有哪些需求没有实现到上层应用中"）
> Mode: default（Planner → Architect → Critic，1 次迭代）
> Iterations: 1 / 3
> Author: user
> Last updated: 2026-12-02

## Requirements summary

对照 requirement v0.2 全部需求条款（§1 八点 / §2 概念 / §3~§7 语义 / §9 平台），与三层现状逐条比对：**上层 UI（Swallowdesk）→ 绑定包（fabric_flutter 27 API）→ 基座（SwallowP2p）**，产出差距清单与分批实施计划。凡基座无承载的差距不纳入本 plan（遵循在册延后决策），plan 只覆盖"基座已有能力未达上层"的收口项。

## Acceptance criteria

- AC-1 差距清单每项均有出处：requirement 条款号 + 现状证据（file:line），二值可核对
- AC-2 各批次交付后 `flutter analyze` 维持 18 issues 基线（0 error，无新增）
- AC-3 各批次交付后绑定包 `cargo test -p fabric_flutter` + workspace 全量测试基线不回退、clippy 0 告警
- AC-4 每项 UI 改动经 macOS flutter run 冒烟 + 截图核对（沿用 /tmp/ac6-shot2），demoMode 回归不混用
- AC-5 真实数据面与 CLI 对拍一致（status/usage/组视图对拍口径沿用批次④~⑥模式）

## 差距清单（核对结论）

### 已闭环（requirement → 上层）

| requirement 条款 | 上层落点 |
| -- | -- |
| §1.1 连接与授权视图（连了谁/给了谁什么） | 设备页 shares/grants 双树（批次④）+ 传输页 peers 在线态（批次②⑦） |
| §1.2/§4 虚拟云端分组 G | 分组页（批次⑤：创建/入组/登记/撤销/轮换/移除/退出） |
| §1.3/§5 双有效期 | allowAdd/组 grant 双 TTL + renew（批次④⑤） |
| §1.4/§6 统计四元组 | 统计页 outStats/useStats（批次⑥） |
| §1.5 去中心化 | 进程内节点（ADR Option A，api.rs init） |
| §2/§11-2.7 设备代码 id 唯一凭证 | connect 无地址发现驱动（批次②） |
| §6 事件驱动 | 事件桥触发重拉（main.dart:228-238） |

### A 类差距：绑定包已有 API、上层未消费（纯 Dart 可收）

| # | 差距 | 证据 |
| -- | -- | -- |
| A1 | status 快照未消费（连接数/会话数/总流量/监听地址） | api.dart:39 有 `status()`；repository.dart AppRepository 无封装 |
| A2 | peers().sessions 会话明细未消费（proto/direction/via_relay/双向字节） | repository.dart:20 注释"sessions 明细页面暂未消费" |
| A3 | 事件变体未分类（Violation/StreamInbound/AddressChanged 仅触发重拉，无违规/入站提示） | main.dart:230 `listen((_) => _refreshPeers)` 吞变体 |
| A4 | 节点别名映射（R7"上层应用自建别名映射"） | 显示层恒短 id；connect 硬编码 name="swallowdesk"（api.rs:442）仅基座记录，非显示别名 |

### B 类差距：基座已有能力、绑定包未暴露（Rust + Dart）

| # | 差距 | 证据 |
| -- | -- | -- |
| B1 | 局域网发现开关 + 扫描节点列表 UI（§7"开关式"） | api.rs:292 `mdns: true` 硬编码；27 API 无 discovery 面 |
| B2 | 使用详情明细（§6"详情明细（逐次会话）可查询"） | api.dart 仅聚合三 API（129/133/137 行），无明细查询 |
| B3 | 组维度统计 V3（§6"成员贡献/消耗"） | 组域 12 API 无 usage 面；分组页无统计卡 |
| B4 | 固定口令/按消费端多口令签发（R6 `--fixed --name`） | 绑定包仅 temp_token_rotate（api.rs:374，撤旧临时签新）；演示断层二在册 |
| B5 | 组内互用动作链（§4.1 use 申请→登记方地址→点对点直连） | 绑定包无 use API（基座 M5 批次①组协议动作集已含 use，执行文档 65 条） |
| B6 | 业务会话动作面（§3 消费端发起子流：tcp/ssh/echo…） | device_page.dart:256 "使用"= toast"会话窗口属后续切片"；transfer_page 消息面演示断层（批次⑦标注）；基座 tunnel/open_stream 仅 CLI |

### C 类差距：基座未实现（在册延后，不纳入本 plan）

文件分享转换器（B2 批次挂起，纳入须先扩展设计文档）｜硬件协议 Modbus/BLE（§8 B4）｜Android/iOS FFI（§9，M4 延后在册）｜打包分发 deb/rpm/dmg/msi｜按次数计量可选（2.3"打印类按次数"）｜条目级成员限定（R10 后续批次）｜组口令按成员签发（R2 后续批次）｜GateProxy 桥接（绑定包 v1 显式裁剪）。

## RALPLAN-DR

### Principles

- R4 原则：UI 适配可得字段，基座取不到不造数据；演示断层显式标注禁止静默混用
- 最小代码：能纯 Dart 解决不进绑定包（A4 别名 R7 明确属上层职责）；能绑定点到即止不动基座
- 外科手术：每步 cite 具体文件；不顺手重构批次①~⑧既有 UI
- 语义不明先核实不假设（B1/B2/B3/B5 均有 R1 强制核实首步）
- 在册延后决策不推翻（C 类只登记不排期）

### Decision drivers

- 用户价值：requirement 八点逐条闭环度（B6 是最大断层）
- 成本梯度：纯 Dart ≪ 绑定包扩展（含 codegen）≪ 基座扩展
- 语义风险：B1 默认值口径冲突、B5 凭据语义待核实
- 双仓 dirty（批次①~⑧ 未提交）：实施前须先处理现有改动

### Viable options

**Option A（favored）：按实现层成本分 4 批次**——批次①纯 Dart 快收（A1~A4）→ 批次②凭据/发现面（B4/B1）→ 批次③统计深化（B2/B3）→ 批次④动作面（B5/B6，澄清前置）。每批独立可验收，依赖单调。
- Pros：低风险项先行快速闭环；每批基线可验证；语义不明项隔离在批次④不阻塞
- Cons：B6 断层延后收口（mitigation：澄清动作前置而非排期后置）

**Option B：按 requirement §1 八点垂直闭环**（每点含绑定包+UI 全链）
- Rejected：八点共享同一批绑定包扩展与 UI 文件，垂直编排反复改同一处；且 §1.7 协议线被 B6 卡死，垂直推进等于全量阻塞

**Option C：仅交付批次①，其余全部挂起等用户逐项决策**
- Rejected：B4（固定口令）基座能力现成且无语义争议、B1/B2/B3 均可 R1 核实后直接推进，全部挂起交付价值过低；保留为"最小范围"备选

## Implementation steps

### 批次①：纯 Dart 快收（A1~A4，无绑定包改动）

1. A1 status 卡 — `Swallowdesk/lib/repository.dart` AppRepository 增 `status()` 抽象 + FabricRepository 直传 `fab.status()` + DemoRepository 抛 UnsupportedError（仿 312 行统计域写法）；`Swallowdesk/lib/pages/settings_page.dart` 增节点状态卡（连接数/会话数/总收发/监听地址），main.dart AppState 增 status 字段随事件重拉（`_refreshPeers` 处同批刷新）
2. A2 会话摘要 — `repository.dart` PeerSnapshot 增 sessions 字段（映射 SessionDto）；`transfer_page.dart` 列表行第二行增加会话摘要（proto + 双向字节）；**演示 preview 的去留（批次⑦口径）实施前与用户确认形态**
3. A3 事件提示 — `main.dart` `_bridgeEvents` 分类：`Violation` → 首页违规横幅（state 增 lastViolation），`StreamInbound` → 活动提示；其余变体维持触发重拉不变
4. A4 别名 — Dart 侧 `Map<peerId, 别名>` 持久化 + 显示层 formatSid 调用点（widgets.dart）替换展示 + 对端行编辑别名入口；不进基座/绑定包（R7 上层职责）
5. 验证 — flutter analyze 18 issues 基线持平 + demoMode 回归截图 + CLI status --json 对拍 A1 数据

### 批次②：凭据与发现面（B4/B1，绑定包 codegen）

1. R1 强制核实（B1 前置）— 基座是否有"mDNS 发现对端清单"查询面（peers_snapshot 仅已认证连接）；`NodeConfig.mdns` 构造定型下开关切换的生效语义（FabricNode 是否可重建）；结论落执行文档
2. B4 固定口令 — `crates/fabric_flutter/src/api.rs` 增 `token_create(name, fixed, expires_secs)`（包装基座 TokenStore.create，M2 已有）+ frb codegen；`repository.dart` + 首页口令卡扩展（固定口令签发与临时轮换并列；tokenList fixed 标记已有）
3. B1 发现面 — 按 R1 结论：`api.rs` 增 `discovery_list()`（发现节点清单）+ init 增 mdns 可选参数（缺省 true 保持现状）；`repository.dart` + `settings_page.dart` 发现开关（不可热切换则注明重启生效）+ 发现节点列表（一键 connect，connect 已有）
4. 验证 — cargo test -p fabric_flutter 基线不回退 + 双实例 CLI 对拍（固定口令连接成功/发现清单与实况一致）+ flutter run 冒烟

### 批次③：统计深化（B2/B3，绑定包 codegen）

1. R1 强制核实 — 基座 usage 明细查询面（滚动日志 ~10k 条原始数据是否已有读取 API，执行文档 69 条口径）与组 usage 汇聚查询面（组视图 usage 动作汇聚数据）是否可公开
2. B2 明细 — `api.rs` 增 `usage_detail(peer_id, proto)` 明细查询（缺面则基座先补最小查询 + 单测）；`stats_page.dart` 详情展开 = 逐次会话行（时间/proto/对端/字节/时长）
3. B3 组统计 — `api.rs` 增 `group_usage(groupId)`；`groups_page.dart` 增成员贡献/消耗卡（V3 视图）
4. 验证 — 明细行数与滚动日志对拍一致 + 组统计与 G 节点组视图对拍 + 基线不回退

### 批次④：动作面（B5/B6，澄清前置，未澄清不排码）

1. R1 强制核实（B5 前置）— PF v1.5 §4.7.3 组内成员间 AUTH 凭据语义（组口令能否 AUTH 成员节点）→ 结论落执行文档
2. B5 组内互用 — 绑定包 use/互连 API + `groups_page.dart` "申请使用"入口（登记方地址协调 → 点对点直连 → 计入登记方统计）
3. B6 会话动作 — **前置用户澄清会话窗口切片口径**（首个业务协议：tcp 代理/ssh/echo？交互形态？）：绑定包 open_stream/tunnel API（基座 tunnel open 语义）+ "使用"按钮接真实动作 + 传输页消息面去演示化方案
4. 验证 — 按澄清结果另定（本批不预设）

## Workspace setup

- 实施前运行 `git status --short`（SwallowP2p 与 Swallowdesk 两仓）——**当前双仓均 dirty（批次①~⑧ 改动未提交）**，须先由用户决策提交或分仓整理，禁止把本 plan 改动混入既有未提交改动
- 绑定包改动涉及 SwallowP2p，UI 改动涉及 Swallowdesk；跨仓批次提交策略等用户决策

## Risks & mitigations

| Risk | Mitigation |
| -- | -- |
| B1 基座无 discovered 查询面 | 批次②步骤 1 强制核实先行；缺则基座先补最小查询面（含单测）再进绑定包 |
| mdns 开关不可热切换（NODE OnceLock 单例） | 开关写配置重启生效 + UI 注明；不为此引入节点重建复杂度 |
| B2/B3 基座无明细/汇聚查询面 | 批次③步骤 1 核实先行，基座补面属该批范围（TDD） |
| B5 组内 AUTH 语义不明 | 批次④ R1 核实前置，未核实不写码 |
| A2 改动与批次⑦"preview 沿用"口径冲突 | 实施前与用户确认形态，不静默收敛演示断层 |
| UI 回归 | 每项改动后 demoMode 回归 + flutter analyze 基线 + 截图冒烟（AC-2~4） |

## Verification steps

- AC-2：每批次收尾 `cd Swallowdesk && flutter analyze`（18 issues 基线持平）
- AC-3：`cargo test -p fabric_flutter` + `cargo test --workspace` + `cargo clippy --workspace --all-targets`（0 新增告警）
- AC-4：`flutter run -d macos` 冒烟 + `/tmp/ac6-shot2 <window_id> <out.png>` 截图核对
- AC-5：CLI 对拍——`fabric status --json`（A1）、双实例 token/发现（批次②）、usage 日志对拍（批次③）、组视图对拍（批次③）

## Open questions

1. **B6 会话窗口切片口径（最高优先级）**：首个业务协议选型（tcp 代理/ssh/echo）与交互形态——"使用"按钮已 toast 标注"属后续切片"，等用户定义
2. **B1 发现开关默认值**：requirement §7"默认关闭" vs 绑定包现状 `mdns: true`（connect 发现驱动的支撑，api.rs:292 注释"设备代码 id = 唯一对接凭证"原则）——开关化后默认值需用户裁决；若默认关，connect 前须手动开发现，v1 交互变化
3. A4 别名持久化载体（shared_preferences vs 本地 json）——实施时定，低风险
4. A2 会话摘要行形态（替代演示 preview 还是并存）——与用户确认

## ADR

- **Decision**：采用 Option A 按实现层成本分 4 批次收口上层差距；C 类基座延后项不纳入；批次④以澄清为前置门禁。
- **Drivers**：成本梯度（起决定性）+ 语义风险隔离（B5/B6 不明不排码）+ 在册决策不推翻（C 类）。
- **Alternatives considered**：Option A chosen；Option B rejected（垂直编排重复改同一文件且被 B6 卡死）；Option C rejected（交付价值过低）。
- **Why chosen**：每批独立可验收、依赖单调、低风险先行；最大断层 B6 的澄清动作前置，避免"排期后置=永远不做"。
- **Consequences**：+上层八点闭环度逐批提升；−B6 收口前上层"使用"动作仍空转（统计展示的是 CLI 发起的使用，现状如实）；批次②③需 frb codegen，绑定包 CHANGELOG 需同步版本配套矩阵。
- **Follow-ups**：C 类八项维持待办计划在册口径；B6 澄清结论若需基座扩展组协议，先更新设计文档再实施（用户规则 2）。

## Review trail

- Planner draft v1：三层比对产出 6 闭环 + A4/B6/C8 共 18 项差距；favored Option A 四批次编排
- Architect challenge v1：steelman——"批次①是装饰，B6 断层不解决上层使用链为零"；synthesis——B6 澄清前置为最高优先级 Open question，批次①因独立无争议仍先行；tension：速度 vs 价值（处置：澄清前置、编码后置）
- Critic verdict v1：APPROVED with 3 reservations——①批次② mdns 开关默认值语义冲突未裁决（Open question 2 保留）；②A2 与批次⑦口径冲突需用户确认（Open question 4 保留）；③批次④无预设 AC 属刻意留白（B6 澄清后另定，接受但须在执行文档落澄清结论后才开工）
