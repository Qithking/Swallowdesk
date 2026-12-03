# 三大业务会话能力（文件传输/文字消息/屏幕共享）实施计划

> Status: APPROVED（1 轮通过 + 用户决议修订 v2，2026-12-02）
> Source: 用户指令（requirement-gap-plan.md 批次④ B6/B7 动作面的具体化：先实现文件传输、文字信息同步及屏幕共享）+ SwallowP2p/requirement.md §1.7/§8 B2/FR-CAST/FR-SCM
> Mode: default（Planner → Architect → Critic，1 次迭代）
> Iterations: 1 / 3
> Author: user
> Last updated: 2026-12-02

## Requirements summary

在 Swallowdesk 上层应用落地三个业务会话动作面：①文字消息同步（聊天）、②文件传输（发送+接收+进度）、③屏幕共享（本端共享+观看对端）。R1 核实结论（Explore 2026-12-02）：基座能力面现成——`open_stream`（node.rs:791-813）、blockstream 收发+断点续传（blockstream.rs:244/375，设计 v1.5 §6.7 已登记"上层 /peercap/fs/1.0.0 内部载体"）、StreamCast 帧管道+CastHub（cast.rs:199-229，经 facade prelude 可达）；缺口 = 绑定包未消费（grep 无 open_stream/echo/cast）+ chat 协议无设计 + 桌面三平台采集零基础（平台目录仅模板壳）。用户决议修订（2026-12-02）：cast 采集为**桌面三平台统一实现**（全平台口径，requirement L22 分批），Android/iOS 随移动端 FFI 绑定排期。

## Acceptance criteria

- AC-1 批次①四项核实结论落执行文档；设计文档升版 PF v1.6（chat 新协议 + fs 上层承载细化 + cast 采集口径）先于任何功能编码（用户规则 2）
- AC-2 文字消息：绑定包双实例测试 GREEN（send→对端事件收到原文 / Gate 未授权拒 / EOM 边界）；UI 双实例互发+接收渲染+本地历史（shared_preferences 限 200 条）
- AC-3 文件传输：双实例回环 send→recv 字节级一致（sha256 断言）/ 进度事件单调递增至 100% / Gate 未授权拒 / 超软限拒绝；UI 进度条接真实事件（替换 _tickFiles 模拟）
- AC-4 屏幕共享（桌面三平台 macOS/Windows/Linux，采集 Rust 侧统一实现）：A provide → B watch 回环渲染、回环帧率 ≥10fps@720p、Gate 未授权拒、stop 双端停止；viewer 接入/断开时共享方收到弹窗提示；demoMode 三入口移除
- AC-5 基线不回退：cargo test workspace 全绿 + clippy 0 告警 + flutter analyze 18 issues 基线 + demoMode 回归截图
- AC-6 三协议全部经 Gate 判定：设备页 protoOptions 增 chat/fs/cast 三项（deny 用例各一）

## RALPLAN-DR

### Principles

- 基座能力零新增优先：open_stream/blockstream/CastHub/Registry 全部现成，原则上不动基座代码（核实发现缺口时最小补法 + 单测 + 执行文档记录）
- 应用协议归上层（PF v1.5 L1013 口径）：chat/fs Converter 在绑定包注册，不进 fabric-convert；基座定位不含应用语义
- 设计文档先行（用户规则 2）：chat 是新协议，/peercap/chat/1.0.0 必须先落 PF v1.6 再编码；fs/cast 按 v1.5 既有章节细化
- R4 原则：UI 适配可得字段不造数据；演示断层显式收敛不静默混用
- 每批独立可验收，绑定包 codegen 合并执行（Architect synthesis）

### Decision drivers

- 基座复用度（决定成本）：三能力基座侧全部现成 → 绑定包薄包装 + UI 接线为主
- FFI 帧流吞吐风险（cast 15fps×~300KB JPEG ≈ 4.5MB/s 经 FRB StreamSink 未实测）→ spike 前置
- Gate 语义完整性：三协议必须走 Gate 审计（权限视图/统计维度一致），不走旁路
- 演示断层收敛：transfer_page 消息面/文件进度演示数据全部替换

### Viable options

**Option A（favored）：绑定包三薄模块，全复用基座**——chat（自定义 Converter + open_stream 承载 JSON 帧协议）、fs（blockstream 包装 + 接收 Converter）、cast（CastHub 包装 + Dart/Swift 采集）。基座零改动（除非核实缺口）。
- Pros：协议语义经 Gate 可审计（权限/统计一致）；基座不动；绑定包增量可控
- Cons：cast 帧流跨 FFI（Swift→Dart→Rust→对端）链路长，吞吐需 spike 验证

**Option B：通用 tcp tunnel 承载（上层 tcp 代理 + Dart 层实现协议）**
- Rejected：绕开 Gate 协议语义（target 退化成端口），聊天/文件/投屏失去 proto 维度审计与权限视图，违背基座协议网关定位；requirement §1.1"给了谁什么权限"口径失真

**Option C：chat/fs 做进基座 fabric-convert（新转换器入基座）**
- Rejected：PF v1.5 L1013 已定"/peercap/fs/1.0.0 内部载体，不单列协议名"属上层语义；基座定位不含应用协议（requirement 分层口径）；且动基座违背 FR-BIND-06 依赖治理方向。chat 若未来需跨上层复用再评估升基座（follow-up）

## Implementation steps

### 批次①：核实 + 设计升版 + cast spike（无功能代码）

1. 四项核实（结论落执行文档 115 条）：
   - a) `Registry::new()` 是否含 builtin StreamCast（converter.rs:126-171 vs 内建清单 converter.rs:143-159；register 重名拒绝语义）
   - b) CastHub 获取/注入链：cast.rs:199-229 provide/watch 签名、cast.rs:297-301 `StreamCast::with_hub`、绑定包 init 后如何拿到 hub（FabricNode 是否有 getter，缺则基座最小补 `cast_hub()` + 单测）
   - c) blockstream `send_file/recv_file` 签名与进度回调有无（blockstream.rs:244/375）、ResumeKey 断点续传语义（:75）、内存占用口径
   - d) AllowFileGate target 语义（allowfile.rs:108/117）与 chat/fs/cast 三协议 Gate target 口径定稿
   - e) 共享方 viewer 提示实现路径：CastEvent（cast.rs:147-154）仅 Frame/Tier/Closed，无 viewer join/left 事件——核实 Feedback 首帧感知（viewer 500ms 反馈 cast.rs:98-129）能否可靠判定接入/断开，不可靠则基座最小补 ViewerJoined/ViewerLeft 事件 + 单测（缺口补法原则，执行文档记录）
2. 设计文档升版 — `docs/端间通信协议转换共享基座（PeerFabric）/` 方案 v1.5 → v1.6：新增 chat 协议设计（/peercap/chat/1.0.0：`[len u32][json]` 帧格式、字段 msgId/ts/text、双向对称、Gate target=*）；fs 上层承载细化（v1.5 L1013 扩写：send/recv 流程 + 进度事件 + AllowFileGate 口径 + 512MB 软限）；cast 上层采集口径（桌面三平台统一：Rust 侧采集 crate + JPEG 编码，档位三档 480p@10/720p@15/1080p@15 可选默认 720p@15；FR-SCM-01~08 v1 最小集=采集/编码/渲染；Android/iOS 随移动端 FFI 绑定排期属 requirement L22 分批口径、follow-up 登记；共享方 viewer 接入提示）→ PFR/PFA 同步升版
3. cast spike（全平台口径重定）— a) Rust 采集 crate（scrap/screen-capture）三平台支持面核实：Windows DXGI / macOS / Linux X11 可用性、Wayland 缺口与补位方案、JPEG 编码依赖选型，结论落执行文档；b) watch 方向吞吐实测：720p@15fps JPEG 帧（Rust→FRB StreamSink→Image.memory 渲染）帧率/延迟实测（AC-4 阈值依据；采集 Rust 直入 FrameSink 后 provide 方向不再跨 FFI，原最大风险消除）；降级路径 = 480p@10fps 或纹理直送（升级复杂度需用户确认）

### 批次②：chat + fs（绑定包 codegen 合并 + UI 分段验收）

1. 绑定包 chat — 新建 `crates/fabric_flutter/src/chat.rs`：ChatConverter（Converter trait 四方法 proto/describe/open/abort，converter.rs:111-124 契约；open 循环读帧 → CHAT_BUS publish `ChatMsgEvent{from,text,ts}`）+ `chat_send(short_id, text)`（复用 node.rs:791 open_stream）+ `subscribe_chat_events(StreamSink)`（api.rs:933 subscribe_events 同款模式）
2. 绑定包 fs — 新建 `crates/fabric_flutter/src/files.rs`：FsConverter（open → blockstream recv_file 到下载目录 → TRANSFER_BUS publish 进度/完成/校验）+ `fs_send(short_id, local_path)`（open_stream + blockstream send_file blockstream.rs:244 + 进度 publish）+ `subscribe_transfer_events(StreamSink)`
3. init 注册 — `crates/fabric_flutter/src/api.rs` init_with_ports：Registry::new() 后 register(ChatConverter/FsConverter)（核实项 a 确认无重名冲突）；Hub 注入按核实项 b 结论同步
4. codegen — flutter_rust_bridge 2.13 生成 + `packages/fabric_flutter/CHANGELOG.md` API 面增补（27→~33）+ 配套矩阵
5. Dart repository — `lib/repository.dart`：sendChat/chatEvents/sendFile/transferEvents 封装（DemoRepository 同步口径演示数据）
6. UI chat — `lib/pages/transfer_page.dart`：演示移除（demoMode 下会话/消息入口不展示演示数据，决议 5）、消息列表接 chat 流、发送框接 sendChat、历史 shared_preferences（pubspec.yaml:42 已有依赖）限 200 条仅存本地（决议 3）
7. UI fs — transfer_page.dart 文件进度真实化（替换 _tickFiles :32,44-57）：发送 = 系统文件选择器（file_selector 新依赖）+ 进度接 transfer 流；接收落盘 = 设置页「默认接受文件目录」（settings_page.dart:55 现演示态，该项同步真实化：更改按钮接 file_selector + shared_preferences 持久化，默认 ~/Downloads/Swallowdesk——决议 2）
8. Gate 扩展 — `lib/pages/device_page.dart` protoOptions（:130 定义处）增 chat/fs/cast 三项显示名
9. 验证 — cargo test -p fabric_flutter 新增 chat/fs 双实例测试（TDD：原文/进度/sha256/deny）+ analyze 18 基线 + CLI 对拍 + flutter run 冒烟截图 + demoMode 回归

### 批次③：cast 全平台（spike 结论通过后实施）

1. 绑定包 cast — 新建 `crates/fabric_flutter/src/cast.rs`：CastHub 包装（provide/watch cast.rs:199-229）+ `cast_provide(short_id, tier)` / `cast_watch(short_id)` / `cast_stop` / `subscribe_cast_frames(StreamSink)`；采集 Rust 侧直入 FrameSink（cast.rs:264-286）；核实项 e 的 join/left 通知同步经事件总线上抛
2. Rust 采集模块（桌面三平台统一）— 绑定包内按 spike 选型接入采集 crate：macOS/Windows/Linux 一套代码帧直入 FrameSink + JPEG 编码 + 档位参数化（480p@10/720p@15/1080p@15，决议 1）；macOS TCC 权限预检引导 / Windows WGC / Linux X11+Wayland 先行（**选型落定 2026-12-02：xcap 0.9（screenshots 继任者）纯 Rust 依赖零本地库——scrap build.rs 硬依赖 libyuv/libvpx/aom 三件套且无 feature 绕过，本机与 CI 三平台均需额外安装步骤，经用户确认换用 xcap**）
3. UI — 档位选择（共享发起处三档下拉）+ 共享入口（传输页/设备页"共享屏幕"按钮，demoMode 移除）+ 共享方 viewer 接入/断开弹窗提示（决议 4：Gate allow 直接可看、无请求-同意信令，被看端收通知）+ watch 渲染窗（Image.memory 帧流 + raf 节流）+ stop 双端停止
4. 验证 — macOS 双实例回环（A provide → B watch ≥10fps@720p）+ Gate deny 用例；Windows/Linux 实机回环冒烟归入在册遗留（宿主 macOS 无法实跑，与批次⑧实机冒烟同批验证）

## Workspace setup

- 实施前 `git status --short`（双仓）——**当前双仓均 dirty（批次①~⑧ + requirement-gap-plan 未提交改动在册）**，须先由用户决策提交/整理，禁止混入
- 本 plan 改动面：SwallowP2p（绑定包新模块 + 可能基座最小补法）+ Swallowdesk（Dart UI + macos/ Swift）；跨仓提交策略等用户决策

## Risks & mitigations

| Risk | Mitigation |
| -- | -- |
| watch 方向 StreamSink 吞吐不足（Rust→Dart 720p@15fps 未实测） | 批次① spike 先行实测；降档 480p@10fps；仍不足再议纹理直送（升级复杂度需用户确认） |
| Rust 采集 crate 三平台适配（Linux Wayland 缺口 / Windows DXGI 差异） | 批次① spike 选型前置；Wayland v1 缺位明示（X11 先行），缺口登记 follow-up |
| TCC 屏幕录制权限拒绝（macOS） | 权限预检 + 引导系统设置授权（开发宿主手动处理，参照 mDNS 批次经验；生产 app 正常弹窗） |
| Windows/Linux 实机验证受限（宿主 macOS） | 交叉编译产物验证 + 实机回环冒烟归入在册遗留（与批次⑧实机冒烟同批） |
| viewer join 提示需基座补事件 | 核实项 e 定稿；最小补法 + 单测 + 执行文档记录（缺口补法原则） |
| Registry 重名拒绝（chat/fs 注册 vs builtin） | 批次①核实项 a 前置；冲突则绑定层改用 builtin 清单构造注册表 |
| CastHub 获取链不通 | 批次①核实项 b 前置；缺 getter 则基座最小补法 + 单测 + 执行文档记录 |
| blockstream 大文件内存/1TiB 上限 | v1 软限 512MB + UI 提示（核实项 c 定稿后可调） |
| 演示断层收敛引起 UI 回归 | demoMode 回归 + analyze 18 基线 + 截图冒烟（AC-5） |
| chat 历史膨胀 | shared_preferences 限 200 条 + json/数据库迁移登记 follow-up |
| Converter::open 入站会话生命周期 | 实施前读 trait 契约（converter.rs:111-124）与既有 Converter 实现（echo/cast）参照，abort 语义对齐 |

## Verification steps

- AC-1：执行文档核实条目 + `docs/.../方案 v1.6` 存在且含 chat/fs/cast 三节（grep 协议名）
- AC-2：`cargo test -p fabric_flutter --test chat_fs`（或独立 test target）+ 双实例 flutter run 互发截图
- AC-3：同上测试文件 sha256/进度断言 + UI 进度条截图
- AC-4：双实例回环录屏/截图 + 帧率日志（≥10fps@720p）+ deny 用例
- AC-5：`cargo test --workspace` + `cargo clippy --workspace --all-targets` + `cd Swallowdesk && flutter analyze`（18 issues）
- AC-6：设备页 protoOptions 三项可见 + 各 deny 测试用例

## Resolved decisions（用户决议 2026-12-02）

1. cast v1 档位：默认 720p@15fps JPEG，UI 提供档位可选（480p@10fps / 720p@15fps / 1080p@15fps 三档；自适应/反控 follow-up）
2. 文件接收路径：按设置页既有「默认接受文件目录」（settings_page.dart:55）存储；该项批次②真实化（file_selector + 持久化），默认 `~/Downloads/Swallowdesk`
3. chat 本地历史：仅存本地（shared_preferences 限 200 条，P2P 无云端漫游）
4. watch 交互形态：共享屏幕开放权限（Gate allow）可直接连接、无请求-同意信令；**共享方（被看端）需有弹窗提示**（viewer 接入/断开通知，实现路径=核实项 e）
5. demoMode 口径：移除演示（三业务入口 demoMode 下不展示演示数据，演示横幅语义同步收敛）
6. 平台范围：**全平台口径纠正（用户明确"一直强调全平台，不是特指某个端"）**——采集为桌面三平台 macOS/Windows/Linux 统一实现（Rust 侧采集）；Android/iOS 随移动端 FFI 绑定排期（requirement L22「全平台分批」既定口径，登记 follow-up 非砍掉）

## ADR

- **Decision**：Option A——绑定包三薄模块（chat Converter/fs blockstream 包装/cast CastHub 包装）全复用基座现成能力，基座原则上零改动；chat 新协议先落设计文档 v1.6；cast 采集桌面三平台 Rust 侧统一实现（用户决议 6 全平台口径）、watch 方向吞吐 spike 前置；chat+fs 合批 codegen。
- **Drivers**：基座复用度（起决定性：三能力全部现成，成本集中在绑定包装与 UI）+ Gate 语义完整性（不走 tcp 旁路）+ 设计文档先行规则。
- **Alternatives considered**：Option A chosen；Option B rejected（Gate 审计语义丢失）；Option C rejected（应用协议归上层是设计文档既定口径）。
- **Why chosen**：最小改动面达成三能力闭环；协议语义进 Gate 使权限视图/使用统计/审计链在三协议上与既有六协议一致；spike 前置把最大技术风险（FFI 吞吐）隔离在设计批次。
- **Consequences**：+上层八点闭环中"使用"动作面从零到三协议；+transfer_page/设置页演示断层收敛；−绑定包 API 面 27→~33 需 codegen 与 CHANGELOG 同步；−cast watch 方向帧流跨 FFI（采集 Rust 直入后 provide 方向不跨），性能上限依赖 spike 结论。
- **Follow-ups**：FR-SCM-02~08（自适应/反控）；Android/iOS 采集随移动端 FFI 绑定排期；Linux Wayland 采集补位；chat 历史 json/数据库迁移；若 chat 需跨上层复用再评估升基座转换器。

## Review trail

- Planner draft v1：三层核实（Explore 2026-12-02）→ Option A 三薄模块编排（①核实+设计+spike ②chat+fs ③cast）
- Architect challenge v1：steelman——"批次②③串行改 transfer_page 同一文件低效；批次④最重却排最后，spike 失败则前两批白交付"；synthesis——chat+fs 合并 codegen（合入批次②步骤 4）、spike 从批次④提到批次①步骤 3（合入）；tension：速度 vs 风险（spike 前置处置）
- Critic verdict v1：APPROVED with 3 reservations——①FFI 吞吐未实测即设定 720p@15fps（mitigation：spike 前置 + 降级路径明确，接受但 spike 结论必须落执行文档）；②Converter::open 生命周期契约未细化到行级（实施时先读 trait 契约 + echo/cast 参照，风险表已登记）；③Open question 4 无信令的 watch 交互若用户要求加信令则范围扩大（已声明 v1 不做、follow-up 登记）
- 用户决议修订 v2（2026-12-02）：6 项澄清落档为 Resolved decisions。关键变化：全平台口径纠正 → 采集改 Rust 侧桌面三平台统一实现（原 Swift ScreenCapturePlugin→Dart→FFI 链路作废，provide 方向吞吐风险消除，spike 重定义）；watch 增共享方弹窗提示（新增核实项 e：CastEvent 无 join/left 变体，Feedback 首帧感知 or 基座最小补事件）；文件接收路径改设置页既有项（批次②同步真实化）；demoMode 移除演示；档位 UI 三档可选
