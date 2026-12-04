# P2P 能力授权共享系统详细设计（PeerCap）

> 版本 v2.2 ｜ 日期：2026-11-16 ｜ 文档类型：详细设计说明书 ｜ 交付形式：Markdown（内嵌 Mermaid 图）
> v2.2 修订记录（第三轮复审 A-7~A-11 闭环，与《方案》v2.2、《PeerFabric》v1.1 同步）：① 附录B 补 POL-011（确认票据无效或已决）并将 5.5 图"拒绝/超时"统一为 POL-010，两码语义分离（F-S3-12）；② 附录C room 域补 room.roster.resync（9.2 已引用）与 room.rekey（9.6 新增）（F-S3-13）；③ 10.1 devices 表改复合主键 (path, interface) 并补 interface 列，7.6 明确"内存 Mutex 接口级权威 + 库表持久化标记"分层口径（F-S3-15，与《PeerFabric》6.6 对齐）；④ 9.6 新增密钥派生与分发模型——每成员 X25519 密钥对、tun_pubkey 随 roster 分发（9.2 members 扩展）、成员移除强制全体轮换、TunMesh 注入物形态定稿，F.4 与《PeerFabric》8.4 签名同步（F-S3-16）；⑤ 1.5 转换器计数统一为"八类转换器 + fabric-tun 数据面单列"（F-S4-09）；⑥ 6.3 补房间场景 confirm 默认值（F-S4-11）；⑦ F.3 补 GateDecision::Pending 语义映射（F-S4-13）；⑧ 8.4 补 exposure 表时序注记（F-S4-14）；⑨ 新增用例 TC-U-26~28（15.2）。
> v2.1 修订记录（评审报告 D.4 扣分点定向补强，第二轮复审“通过”后的深化落实）：① 11.1 UDS/Named Pipe 传输适配由声明升级为设计级——适配层职责与伪代码、备选帧循环伪代码、W2 实证验收标准五项（新增 TC-U-24），回应可实现性维度“jsonrpsee UDS 适配仍需 W2 实证”扣分；② 3.3 增补设备组主体演进预留（Subject::Group 语义、组世代复用 per-subject 机制、十二步管线兼容性分析，显式不在 W1~W6 交付），回应安全设计维度“S4 余项”扣分（F-S4-02）；③ 新增附录F.7 基座机制迁移执行计划（迁移清单/完成判定/共享契约单一事实源），回应架构设计维度 N-1 双文档同步成本扣分（新增 TC-U-25）；④ 16.3 风险映射补齐“一人多设备体验”与“基座 semver 承诺”两行（与《方案》14 章风险 11/12 对齐）。
> v2.0 修订记录（第二轮复审闭环）：① **项目分解**——端间通信协议转换共享基础能力析出为独立基座项目 PeerFabric，本文按"机制在基座、语义在本系统"标注归属（新增 1.5；2.1/2.2、第 4 章标题、6.4、第 7 章开篇、9.6、附录A 注记；新增附录F 接口契约）；② 闭环 F-S3-01 未认证流量预算（4.5）、F-S3-02 内存基线口径（15.4）、F-S3-05 TUN 稳定 IP（9.6）、F-S3-07 TUN 残留清理（9.6/13.8）、F-S3-08 Wayland 差异（7.10）、F-S3-09 relay 准入（4.1）、F-S3-10 块流配额粒度（5.6/7.7/10.3）；③ 采纳 F-S4-01 隐藏房间通告（4.3/9.2）、F-S4-03 审计锚点外发（10.4）、F-S4-04 备份里程碑归属（13.1）、F-S4-05 UDS 传输实现与备选（11.1）、F-S4-06 roster 分叉兜底（9.2）、F-S4-07 校时引导（5.2/附录D）、F-S4-08 插件最低宿主版本与吊销名单（13.6）；④ 新增用例 TC-U-20~23（15.2）。
> v1.1 修订记录（依据《设计评审报告》闭环 4 项 S2 与 2 项文档级 S3）：① gen 撤销世代改为 per-subject（3.3/5.1/5.2/5.3/10.1）；② NonceWindow 淘汰水位保留，消除重放缝隙（13.2）；③ httpapi 出站目标收敛：base 段位黑名单 + 域名解析锁定 + 禁跟随重定向（3.2/7.8/13.4）；④ Android 组件图改为同进程 FFI 口径（2.1/2.2）；⑤ 新增用例 TC-U-16~19（15.2）。（iOS 范围声明见《方案》v1.1 第 1.3/2.4 章）
> 上游文档：《P2P 能力授权共享系统开发方案（PeerCap）》v2.2（以下简称《方案》）；基座项目文档：《端间通信协议转换共享基座平台开发方案（PeerFabric）》v1.1（机制归属权威，见 1.5）。本详细设计完整继承《方案》的设计目标（G1~G8）、架构决策（D-1~D-7）、协议命名、crate 划分与安全红线（无 WebView），并将粒度下探到"可直接照此编码"：类型定义、接口签名、状态机、库表 DDL、报文帧格式、错误码与测试用例。
> 全文不引入任何 WebView 系开发结构，《方案》2.1 的排除红线在本设计继续有效。
> 全文以 [W#] 标注各设计的交付里程碑（对齐《方案》第 13 章 W1~W6）；分期项 [W2→W4]、实验项 [W5·实验]、可收缩项 [W5·可收缩]；分级依据见 16.1。基座交付项在相关章节标注"基座交付"（对应《PeerFabric》M1~M4），边界与契约见 1.5 与附录F。

## 目录

1. 文档概述
2. 系统结构与运行时设计
3. 核心数据结构设计（peercap-core）
4. 网络层详细设计（fabric-node，基座项目交付）
5. 授权子系统详细设计
6. 能力通道框架详细设计
7. 内建通道详细设计
8. 总开关与暴露面管理器详细设计
9. 房间子系统详细设计（peercap-room）
10. 存储层详细设计（peercap-storage）
11. 控制面与 IPC 详细设计（peercap-ipc）
12. 关键流程时序设计
13. 安全实现细则
14. 可观测性与配置
15. 测试设计
16. 里程碑标识体系与映射
- 附录A 协议名总表
- 附录B 错误码总表
- 附录C Envelope op 总表
- 附录D 配置项总表
- 附录E 术语补充表

---

## 1. 文档概述

### 1.1 目的与读者

- **目的**：《方案》回答"做什么、用什么做"，本文回答"怎么写"。每个模块给出边界、公开接口（Rust 签名级）、关键数据结构、状态机与流程、持久化格式、错误处理与测试要点，使实现阶段不再需要回到需求侧反复仲裁。
- **读者**：Rust 实现工程师（主要）、平台适配工程师（Windows Service / launchd / Android FFI）、安全评审人员、测试工程师。
- **使用方式**：编码前按 crate 对照阅读第 3~11 章；评审时按 13.7 的"威胁→实现位置映射"逐条核对缓解措施落地；测试阶段按第 15 章用例编号组织用例。

### 1.2 与《方案》的映射关系

| 《方案》条目 | 本文落点 | 里程碑 |
| --- | --- | --- |
| G1 控制权/使用权分离 | 第 5 章授权子系统（校验管线 12 步） | W2 |
| G2 去中心化建连 | 第 4 章网络层（发现/打洞/中继） | W1 |
| G3 开源可控 | 沿用《方案》2.3 依赖清单，本文不更换选型 | 全程 |
| G4 纯原生客户端 | 第 11 章控制面与 IPC（无 WebView） | W2→W5 |
| G5 通道体系（内置+通用+网关+插件） | 第 6 章通道框架 + 第 7 章内建通道 | W3→W6 |
| G6 细粒度授权 | 5.5 策略裁决、5.6 配额模型 | W2 |
| G7 房间云网 | 第 9 章房间子系统 | W2（TUN 为 W5 实验） |
| G8 端点总开关 | 第 8 章总开关与暴露面管理器 | W2→W4 |
| D-1~D-7 架构决策 | 2.1 逐条落实为模块归属 | W1→W6 分项见 16.1 |
| 《方案》8 章协议定义 | 附录A/C 协议名与 op 总表 | W2→W6 随通道 |
| 《方案》11.2 STRIDE 清单 | 13.7 威胁→实现位置映射 | W6 复核 |
| 《PeerFabric》F1~F5 基座能力 | 第 4 章（连接）、4.5/6.4（会话）、7.2~7.9 传输机制、9.6 TUN 数据面（均标注基座交付） | M1/M2/M3 对齐 W1/W4/W5 |

**范围外**（沿用《方案》1.3 非目标）：UI 视觉稿、部署自动化脚本、打印机驱动适配、公共商业中继。

### 1.3 设计约定

- **语言与版本**：Rust stable（MSRV 1.83）、edition 2021；异步运行时 tokio 1.x（多线程调度）。
- **伪代码**：Rust 风格，错误统一 `Result<T, PeercapError>`，`?` 传播；省略 `use` 与派生宏样板。
- **编码**：签名场景一律"规范 CBOR"（ciborium：map 键按字典序、定长整数、禁止 indefinite length）；IPC 与调试场景用 serde_json。
- **图**：Mermaid `flowchart` / `sequenceDiagram` / `stateDiagram-v2`。
- **单位**：时间 unix 秒；大小 KiB/MiB（二进制）；带宽 kbps/Mbps（十进制）。
- **命名**：协议名全小写 `/peercap/<cap>/<semver>`；op 名 `<模块>.<动作>`；错误码 `<前缀>-<三位数字>`；JSON-RPC 方法 `peercap.<域>.<动作>`。
- **里程碑标识**：标题与关键表格以 `[W#]` 标注交付里程碑；`[W2→W4]` 表示 W2 交付最小集、W4 补齐完整语义；分级依据（基础性/通用性等四因素）见 16.1。

### 1.4 术语

沿用《方案》附录A 全部术语（含 v2.0 新增的 PeerFabric / Gate 挂钩 / Converter 等）；本文新增术语见附录E（Envelope、op、Decision、ExposureEntry、SessionCtx、Frame、tunnel 镜像、roster 分叉仲裁等）。

### 1.5 项目分解与基座边界（v2.0）

自 v2.0 起，总盘拆为两个独立项目（《方案》1.4）：**基座项目 PeerFabric**（端间通信协议转换共享基础能力，交付 fabric-node / fabric-convert / fabric-tun crate 族）与**本系统 PeerCap**（授权共享上层）。本文按"机制在基座、语义在本系统"的边界组织：

| 域 | 基座交付（机制） | 本系统叠加（语义） | 本文落点 |
| --- | --- | --- | --- |
| 连接域 | 三级发现、打洞/中继回退、连接与子流管理、连接状态机（Connected 之前） | 发现准入（允许名单/命名空间）、授权视图（Authorized/Restricted） | 第 4 章 |
| 会话域 | 统一帧、背压、协议违规治理、未认证流量预算 | Envelope、12 步校验管线、防重放（13.2） | 4.5、5.2、6.4 |
| 转换域 | Converter/Registry、八类转换器（tcp/udp/uds/httpapi/mqtt/serial/usb/块流）＋ fabric-tun 数据面（TunIp，单列，v2.2 口径统一） | Capability 约束注入、op 集与 ACL 模板、SSRF 策略参数 | 第 6/7 章、9.6 |
| 管控域 | Gate 挂钩（默认拒绝）、会话事件流（EventSink） | L0~L3 开关、暴露面、配额、审计、逐单确认 | 第 5/8 章 |

边界三条红线（与《PeerFabric》1.5 互为权威）：

1. **授权中立**：基座不含令牌/策略/配额/审计语义；一切"放行与否"经 Gate 挂钩回调本系统（PolicyEngine 实现 Gate）；基座未注册 Gate 时默认拒绝一切共享。
2. **反向依赖禁止**：fabric-* 不得 import peercap-*（CI 编译期检查）；本系统经 git 依赖锁定基座版本（附录F.1）。
3. **协议命名权**：/peercap/tcp|udp|uds|serial|usb|httpapi|mqtt 七协议线上格式归基座维护（前缀沿用）；auth/ctrl/room/roster/print/fs/clip/notify/plugin 归本系统（附录A 注记）。

基座机制级的完整设计（参数、帧格式权威定义、转换器规范、独立 CLI）见《PeerFabric》；本文第 4/6/7/9 章中标注"基座交付"的部分与该文档保持同步（同步约束见附录F.6）。基座对上接口契约见附录F。

---

## 2. 系统结构与运行时设计

### 2.1 进程模型与组件视图

按 D-1，特权全部收敛在守护进程 `peercapd`；控制面（CLI/托盘/GUI）为独立进程，经本机 IPC 通信，不持私钥。`--role relay` 模式下同一二进制只装配网络基础设施组件，不装配策略库与通道处理器。

```mermaid
flowchart TB
    subgraph PEERD["peercapd 守护进程（唯一特权进程）"]
        SW["SwarmActor 网络执行体"]
        EV["EventBus 内部事件总线"]
        RM["RoomManager 房间管理"]
        EX["ExposureManager 暴露面管理器"]
        SWM["SwitchManager 总开关"]
        PE["PolicyEngine 策略引擎"]
        QU["QuotaStore 配额账本"]
        CS["ChannelSupervisor 通道调度"]
        CH1["print/tcp/udp/uds 通道"]
        CH2["serial/usb/fs/httpapi/mqtt/clip/notify 通道"]
        PH["PluginHost WASM 插件宿主"]
        AUD["AuditLogger 审计"]
        STO["StorageAccess SQLite"]
        IPCS["IpcServer JSON-RPC"]
    end
    subgraph CTRL["控制面进程（非特权，仅桌面三形态）"]
        CLI["peercap CLI"]
        TRAY["托盘 tray-icon"]
        GUI["egui 窗口/审批弹窗"]
    end
    CLI --> IPCS
    TRAY --> IPCS
    GUI --> IPCS
    IPCS --> SWM
    IPCS --> RM
    SW --> EV
    EV --> CS
    EV --> RM
    CS --> PE
    CS --> CH1
    CS --> CH2
    CS --> PH
    PE --> QU
    PE --> SWM
    PE --> EX
    QU --> STO
    AUD --> STO
    SWM --> EX
    EX --> CS
    CS --> AUD
```

Android 形态例外（v1.1 修订，见 11.6）：Compose UI 与 Rust 核心**同进程**，经 uniffi FFI 直调而非 UDS/Named Pipe IPC；上图控制面子图仅指桌面三形态（CLI/托盘/GUI）。

**组件归属（v2.0 基座拆分，见 1.5）**：SwarmActor、ChannelSupervisor 的传输调度与帧/背压（6.4）、tunnel_acceptor 本地镜像监听由基座 fabric-node / fabric-convert 交付；peercapd 将基座组件与上层组件装配为同一进程。策略引擎、开关、暴露面、房间、审计、插件宿主、IPC 为本系统组件。Gate 挂钩是两者的接合点：PolicyEngine 实现 fabric-convert 的 Gate trait（附录F.3），基座会话事件经 EventSink 上抛供审计消费。

**组件职责边界**（对应 D-1~D-7）：

| 组件 | 职责 | 关键约束 | 里程碑 |
| --- | --- | --- | --- |
| SwarmActor | 唯一持有 libp2p Swarm，驱动事件循环，管理连接与子流 | 其余组件不得直接触碰 Swarm | W1 |
| SwitchManager | 维护 L0~L3 开关状态与持久化 | 关闭状态重启不自动恢复（D-7） | W2→W4 |
| ExposureManager | 能力登记表、暴露面清单查询 | 未登记协议在网络层不可达（D-4/D-7） | W2→W4 |
| PolicyEngine | 唯一裁决点：开关链→令牌→配额→确认（D-3） | 通道层不得内嵌授权规则 | W2 |
| QuotaStore | 配额账本，SQLite 事务原子扣减 | 并发安全，支持退款 | W2 |
| ChannelSupervisor | 子流路由到注册的 ChannelHandler | 只做调度与限流，不做裁决 | W2→W3 |
| PluginHost | WASM 装载、权限校验、host 函数 | 插件不碰数据面与密钥 | W6 |
| RoomManager | roster 维护、心跳、room_gen 轮换 | 成员资格即授权（D-6） | W2 |
| AuditLogger | 哈希链审计 | 所有 Deny 也必须留痕 | W2→W6 |
| IpcServer | JSON-RPC 服务与事件订阅 | 校验调用方为本机同用户 | W2 |

**进程权限分级**：

| 进程 | 持有 | 权限要点 |
| --- | --- | --- |
| peercapd（默认角色） | 私钥、Swarm、SQLite、设备句柄 | 以普通用户运行；仅 TUN 实验特性需要管理员（可选） |
| peercap（CLI）/UI | 无 | 仅 IPC 客户端；崩溃不影响转发与打印 |
| peercapd --role relay | 仅网络身份密钥 | 不装配 channels/policy/ui，攻击面最小 |

### 2.2 Workspace crate 依赖规则 [W1]

```mermaid
flowchart LR
    subgraph BASE["基座项目 PeerFabric（独立仓库，git 依赖锁定 rev）"]
        FABN["fabric-node"]
        FABC["fabric-convert"]
        FABT["fabric-tun"]
        FABN --> FABC
        FABC --> FABT
    end
    CORE["peercap-core"] --> STO["peercap-storage"]
    ROOM["peercap-room"] --> FABN
    ROOM --> FABT
    CHAN["peercap-channels"] --> CORE
    CHAN --> FABC
    CHAN --> STO
    PLUG["peercap-plugins"] --> CORE
    DAEM["peercapd"] --> FABN
    DAEM --> ROOM
    DAEM --> CHAN
    DAEM --> PLUG
    DAEM --> IPC["peercap-ipc"]
    IPC --> CORE
    UI["peercap-ui"] --> IPC
    CLI["peercap-cli"] --> IPC
    AND["peercap-android"] --> CORE
    AND --> FABN
```

| 规则 | 内容 |
| --- | --- |
| R1 | core 不依赖任何网络与基座细节（授权语义纯逻辑，可脱离网络单测） |
| R2 | 基座 crate 禁止反向依赖 peercap-*（CI 编译期检查）；channels 只依赖 core 的 trait、storage 抽象与基座 fabric-convert 契约（附录F.3） |
| R3 | ui/cli 只依赖 ipc，禁止直接 import libp2p 类型（版本解耦，D-1） |
| R4 | android 仅链入 core + fabric-node 精简组合，feature 门控桌面通道 |
| R5 | 基座破坏性变更须提前一个里程碑通告，经本仓库回归（第 15 章对应用例）后合入 |

### 2.3 异步任务模型 [W1]

peercapd 主线程只做信号处理与优雅退出，业务全部在 tokio 运行时任务中。任务清单：

| 任务 | 生成者 | 职责 | 输入源 | 关闭方式 |
| --- | --- | --- | --- | --- |
| swarm_actor | main | Swarm 事件循环（poll/分发/拨号） | libp2p 事件 | CancellationToken |
| room_actor | main | 心跳发送、roster 同步、超时扫描 | gossipsub/定时器 | 同上 |
| clip_watcher | ChannelSupervisor | 剪贴板变化监听（500ms 轮询或平台事件） | 系统剪贴板 | 特性开关 |
| tunnel_acceptor | ChannelSupervisor | 本地镜像端口监听（tcp 通道消费端） | 本地 TCP | 会话表清理 |
| ipc_server | main | JSON-RPC 服务 | UDS/Named Pipe | 退出前 drain |
| event_fanout | main | EventBus 广播到订阅者 | broadcast channel | 随进程 |
| audit_flusher | main | 审计批量落库（200ms 或 64 条） | mpsc 队列 | drain 后退出 |
| quota_gc | main（定时） | 每日 0 点（本地时区）重置日配额、清理过期 | 定时器 | 随进程 |
| relay_reconnect | main（定时） | relay 预留续租与重连退避 | 定时器 | 随进程 |
| plugin_supervisor | PluginHost | 插件实例生命周期与资源限额 | 插件事件 | 随进程 |
| metrics_tick | main（定时） | 30s 聚合指标快照 | 定时器 | 随进程 |

**任务归属（v2.0）**：swarm_actor、tunnel_acceptor、relay_reconnect 由基座 fabric-node / fabric-convert 交付（本系统经装配引入）；其余任务归本系统。基座侧连接/会话事件经 EventSink 上抛（附录F.3），EventBus 在其上分发。

**EventBus**：`tokio::sync::broadcast<Event>`，容量 1024；订阅者落后（`Lagged`）时不回放，向 UI 推送 `StateResync` 事件提示全量刷新。`Event` 枚举主要变体：`PeerConnected(PeerId)`、`PeerDisconnected(PeerId)`、`GrantIssued(jti)`、`GrantRevoked(jti)`、`ConfirmRequested(ConfirmReq)`、`ConfirmResolved(jti, bool)`、`QuotaExhausted(scope)`、`SwitchChanged(level, scope, bool)`、`PanicTriggered(n_closed)`、`RoomMemberChanged(room_id)`、`ClipSynced(direction, size)`、`JobStatus(job_id, state)`、`PluginEvent(name, kind)`。

### 2.4 并发与锁约定 [W1]

- 全局可变状态归各 Actor 所有，跨组件一律 mpsc 请求-响应，禁止跨 `await` 持有 `std::sync::Mutex`。
- SQLite 单写者：`Mutex<Connection>`（rusqlite），WAL 模式读并发；扣配额走 `BEGIN IMMEDIATE`。
- 子流写侧统一经有界通道（每子流 1 MiB 发送窗口）实现背压，见 6.4。

---

## 3. 核心数据结构设计（peercap-core）

### 3.1 身份模块 identity.rs [W1]

```rust
pub struct NodeIdentity {
    sk: ed25519_dalek::SigningKey,   // 静态身份密钥，进程内常驻，zeroize on drop
    peer_id: libp2p::PeerId,
}

impl NodeIdentity {
    /// 加载或生成身份。优先 OS keyring（service="peercapd", user=profile 名），
    /// 失败时兜底 0600 权限文件 ~/.local/state/peercap/identity.key（首次生成弹提示）。
    pub fn load_or_create(profile: &str) -> Result<Self>;
    pub fn peer_id(&self) -> &libp2p::PeerId;
    pub fn public(&self) -> ed25519_dalek::VerifyingKey;
    pub fn sign(&self, msg: &[u8]) -> ed25519_dalek::Signature;
}
```

要点：PeerId 一律由 `PeerId::from(PublicKey::from(&sk))` 派生，与 libp2p 握手身份同源，不存在第二套身份；签名与验签统一走本模块封装，避免各处散落 ed25519 调用；密钥导出接口不提供（13.1）。

### 3.2 能力描述符 Capability [W2 基线，随通道扩充]

一个 enum 覆盖《方案》7.1 全部 cap 类型，新增通道时只加变体（D-2）。CBOR tag 用字符串（`"print"`、`"tcp"`…），与《方案》7.2/6.2 的 JSON 示例字段一一对应：

```rust
#[serde(tag = "cap", rename_all = "snake_case")]
pub enum Capability {
    Print  { queue: QueueName, confirm: Confirm, max_pages_per_job: u32,
             max_jobs_per_day: u32, color: bool, duplex: bool },
    Tcp    { host: IpNet, port: u16, max_sessions: u16, bandwidth_kbps: u32,
             time_window: Option<TimeWindow> },
    Udp    { host: IpNet, port: u16, max_sessions: u16, max_pps: u32,
             max_session_secs: u32 },
    Uds    { paths: Vec<PathBuf>, max_sessions: u16, max_session_secs: u32 },
    Serial { path: DevicePath, baud_whitelist: Vec<u32>, write_mode: WriteMode,
             mirror_audit: bool },
    Usb    { vid: u16, pid: u16, interface: u8, exclusive: bool },
    Fs     { root: PathBuf, read: bool, write: bool, max_file_bytes: u64,
             max_total_bytes: u64, ext_blacklist: Vec<String>, ext_whitelist: Vec<String> },
    HttpApi{ base: Url, allow: Vec<MethodPath>, rpm: u32, max_resp_bytes: u64,
             timeout_secs: u16 },
    Mqtt   { broker: SocketAddr, allow_pub: Vec<TopicFilter>, allow_sub: Vec<TopicFilter>,
             max_msgs_per_min: u32 },
    Clip   { direction: ClipDirection, content_types: Vec<ClipType>,
             max_text_bytes: u64, max_image_bytes: u64, max_ops_per_day: u32 },
    Notify { quiet_hours: Option<(u8, u8)>, max_per_min: u8 },
}
```

约束校验在**构造时**完成（`Capability::validate()`）：`Tcp.host` 解析为 IpNet 且掩码默认 /32；`HttpApi.base` 拒绝 link-local 与未指定地址段（`169.254.0.0/16`、`fe80::/10`、`0.0.0.0`/`::`，v1.1 修订防 SSRF；环回与内网地址保留显式授权能力，不影响本机服务用例）；`HttpApi.allow` 路径模板禁止 `**`；`Fs.root` 必须绝对路径；`Mqtt` 过滤器长度 ≤ 128 字符。非法描述符在签发前即被拒绝（错误码 POL-001），不允许带病令牌进入网络。

### 3.3 能力令牌 GrantToken 与规范 CBOR [W2]

```rust
pub struct GrantPayload {
    pub v: u8,                    // =1
    pub typ: TokenType,           // "peercap.grant" | "peercap.room.grant"
    pub jti: [u8; 6],             // 12 hex 随机
    pub iss: PeerId,              // Owner
    pub sub: Subject,             // Peer(PeerId) | Room(RoomId)
    pub iat: u64, pub nbf: u64, pub exp: u64,
    pub gen: u64,                 // 签发时该 subject 的当前世代（per-subject，见 5.3）
    pub caps: Vec<Capability>,
}
pub struct GrantToken { pub payload: GrantPayload, pub sig: [u8; 64] }

pub fn canonical_cbor<T: Serialize>(v: &T) -> Result<Vec<u8>>;   // 规范编码
pub fn verify(token: &GrantToken, owner_pk: &VerifyingKey) -> Result<()>;
```

**规范 CBOR 四条规则**（签名防歧义的根基）：map 键按 UTF-8 字典序排列；整数用最短定长编码；禁止 indefinite length；浮点一律不出现（金额/比例用整数）。签名覆盖范围 = `canonical_cbor(payload)` 全部字节；验签方用相同编码器重编码后校验，杜绝"解析后再序列化"的歧义路径（T-1 缓解的实现落点）。

`Subject::Room` 序列化为字符串 `"room:<room_id>"`，与《方案》5.4 示例一致。gen 为 **per-subject 世代**（v1.1 修订）：个人令牌 = 签发时该 Peer 的世代，房间令牌 = 签发时 room_gen；实时校验一律以 Owner 本地该 subject 的当前世代为准（5.2 第 5 步、5.4）。

**演进预留：设备组主体 `Subject::Group`（v2.1，评审 F-S4-02 设计草案；不在 W1~W6 交付）**

一人多设备的授权体验演进方向：新增 `Subject::Group(GroupId)` 变体——组是 Owner 侧维护的设备集合（可从房间 roster 取子集，也可独立建组），一人换设备或新增设备时授权自动覆盖，无需逐台签发：

- **令牌语义**：`Subject::Group(gid)` 序列化为字符串 `"group:<gid>"`（前缀式编码，存量 `peer:`/`room:` 令牌解码零影响）；组令牌 `caps` 与个人令牌同构，`GrantPayload` 结构零改动，仅 Subject 枚举增加变体。
- **组世代**：复用 per-subject 世代机制，存储键 `gen:group:<gid>`；组内增删设备 = `bump_gen(Subject::Group(gid))`，该组全部旧令牌即时失效——与 Peer 级撤销同构（5.3），撤销粒度不因引入组而变粗。
- **管线兼容性**：十二步管线（5.2）仅两处局部扩展——第 3 步绑定校验由"来源 == sub"改为"来源 ∈ 组成员集"，第 5 步按 `token.sub`（即组）取世代；其余十步零改动，**不产生特权代码路径**（D-2/D-6 保持）。
- **显式不实现**：W1~W6 不实现本特性；W6 后按用户反馈评估立项（《方案》13 章 W6 后专项、14 章风险 11）。现行实现仅需保证 Subject 枚举与 CBOR 前缀编码的可扩展性，不预留任何运行时代码。

### 3.4 本地策略规则 PolicyRule [W2]

令牌是"对外的承诺"，PolicyRule 是 Owner 本地的裁决依据，二者分离（D-3）：

```rust
pub struct PolicyRule {
    pub id: u64,
    pub subject: RuleSubject,        // Peer(PeerId) | Room(RoomId) | AnyInAllowlist
    pub cap_match: CapMatcher,       // 按 cap 类型 + 资源模式匹配（如 queue 前缀）
    pub window: Option<TimeWindow>,  // 允许授权的时间窗上限
    pub confirm: Confirm,            // silent | per-job | per-op
    pub quota: QuotaSet,             // 允许授予的最大配额（防超发）
    pub enabled: bool,
}
```

规则来源三类：允许名单自动批规则（`AnyInAllowlist` + 指定 cap + 默认配额上限）、人工批准时固化的一条 Peer 专属规则、房间默认策略。匹配顺序：Peer 专属 > Room > AnyInAllowlist；同级冲突取**更严格**值（confirm 取严、quota 取小、窗口取窄），与《方案》5.4 叠加规则同源。

### 3.5 Decision 与错误体系 [W2]

```rust
pub enum Decision { Allow, Deny(DenyReason), PendingConfirm(ConfirmTicket) }
pub struct DenyReason { pub code: ErrorCode, pub detail: String }   // detail 不含敏感内容
```

错误码分层（完整表见附录B）：`AUTH-`（令牌/签名/重放）、`POL-`（策略/描述符）、`QUO-`（配额）、`SWT-`（总开关/暴露面）、`CHN-`（通用通道）、`PRN-/FS-/SER-/USB-/HTTP-/MQTT-/CLP-/NTF-`（各通道业务错）、`NET-`（连接/发现）、`IPC-`（控制面）、`STO-`（存储）。`thiserror` 定义 `PeercapError`，每个变体绑定错误码常量；跨 crate 传播时**只保留码与脱敏 detail**，底层 io 错误仅进日志不进响应（防信息泄露）。

### 3.6 暴露面登记条目 ExposureEntry [W2→W4]

```rust
pub struct ExposureEntry {
    pub proto: ProtocolName,        // "/peercap/print/1.0.0"
    pub cap_id: String,             // 稳定 ID：hash(proto + 资源标识)
    pub resource: ResourceSummary,  // 队列名/host:port/路径/设备…
    pub object: ExposureObject,     // Private | Peer(PeerId) | Room(RoomId)
    pub enabled: bool,              // L2 开关
    pub registered_by: RegistrationSource, // Builtin | Plugin(name)
    pub registered_at: u64,
}
```

ExposureManager 维护该表（内存主本 + `exposure` 表持久化）；`ExposureManager.admit(proto)` 是一切子流建立的第一道闸（8.2）。通道注册即自动写入（Builtin/Plugin 来源），人工"能力开放"动作只修改 `object` 与 `enabled`，不得绕过登记。

---

## 4. 网络层详细设计（fabric-node，基座项目交付）

> 归属（v2.0，见 1.5）：本章全部连接域机制（发现、打洞、中继、连接与子流管理、连接状态机）由基座项目 fabric-node 交付（《PeerFabric》第 4 章），本文为工程级细化，参数与帧常量两文档同步（附录F.6）；4.6 能力通告门控为本系统叠加语义。

### 4.1 Swarm 组装与行为清单 [W1]

`swarm.rs` 用 `NetworkBehaviour` derive 组合单一 behaviour；各子行为参数默认值如下（均可被配置覆盖，键名见附录D）：

| 子行为 | crate | 关键配置 | 默认值 |
| --- | --- | --- | --- |
| mdns | libp2p-mdns | 查询间隔 | 5s；TXT 携带房间 ID 列表 |
| identify | libp2p-identify | protocol_version | `"peercap/1"`；agent 含 OS 与版本 |
| rendezvous client | libp2p-rendezvous | 命名空间 / 租约 | `peercap-team-<profile>` / 2h，30min 续租 |
| rendezvous server | 同上（relay 角色） | 名单校验 | 仅允许名单内 PeerId 登记（S-1 缓解） |
| autonat | libp2p-autonat | 探测周期 | 60s；置信阈值 3 样本 |
| dcutr | libp2p-dcutr | punch 超时 | 10s，失败重试 2 次 |
| relay client | libp2p-relay(client) | 预留 | 单 Peer 2h / 4Mbps（与《方案》4.4 一致） |
| relay server | libp2p-relay(server) | 限额与准入 | 每 Peer 4Mbps、总预留 64 会话；可选 allowed_peers 名单准入（与 rendezvous 名单同源；未配置时仅按配额限制，配置后名单外预留直接拒绝——v2.0 修订，防陌生人借道） |
| gossipsub | libp2p-gossipsub | 心跳/模式 | 1s 心跳、mesh n=6（房间主题） |
| kad（可选） | libp2p-kad | 引导 | 用户显式开启，默认关闭 |
| request-response ×N | libp2p-request-response | 超时 | 按 4.5 协议表 |

事件分发：`swarm_actor` 将 ` SwarmEvent` 映射为内部 `Event`/子流任务；**connection established** 后立即注册空闲超时（默认 5min 无活跃子流断开，移动端省电）；**子流入站**先取协议名走 `ExposureManager.admit()`（8.2），未登记直接 404 语义关闭（S-4 缓解）。

### 4.2 连接建立状态机 [W1]

```mermaid
stateDiagram-v2
    [*] --> Discovering
    Discovering --> Dialing : 获得对端地址
    Discovering --> Offline : 无地址且无 relay
    Offline --> Discovering : 定时重试 30s
    Dialing --> Handshaking : 传输层连上
    Handshaking --> Identified : Noise 握手 + identify 完成
    Handshaking --> Offline : 握手失败 退避
    Identified --> Authorized : 令牌或房间资格有效
    Identified --> Restricted : 未授权（仅握手可见）
    Authorized --> Authorized : 子流复用
    Authorized --> Identified : 全部子流关闭（保持连接）
    Identified --> Closed : 令牌撤销/gen 轮换/超时
    Restricted --> Closed : 5min 无授权活动
    Closed --> [*]
```

状态机说明（v2.0）：Connected 之前的部分即基座 fabric-node 的连接状态机（《PeerFabric》4.3）；Identified/Authorized/Restricted 为本系统叠加的授权视图——是否放行某条子流始终由 Gate/策略引擎裁决，不是传输层状态。

状态迁移动作表：

| 迁移 | 触发 | 动作 |
| --- | --- | --- |
| → Identified | identify 完成 | 记录对端 agent/协议集；仅当已授权或同房间才回能力摘要（D-4） |
| → Authorized | PolicyEngine 预检通过（有有效令牌或 roster 成员） | EventBus `PeerConnected`；启动 ctrl 心跳 |
| → Restricted | 无任何授权 | identify 返回空能力集；允许名单兜底拦截 |
| → Closed | 撤销通知 / gen 或 room_gen 变化 / 空闲超时 | 全部相关子流发 CLOSE 帧（6.4）后 abort |

### 4.3 三级发现细节 [W1]

- **mDNS（L1）**：服务类型 `_peercap._udp.local.`；TXT 记录 `rooms=<id1,id2>`（便于同房成员秒级互见）、`v=1`。多网卡环境监听全部非回环接口；跨 VLAN 不生效（属预期，走 L2）。**隐藏房间通告（v2.0 采纳 F-S4-01）**：房间可标记 `hidden=true`（9.2 roster 字段），此时 mDNS TXT 不携带该房间 ID（仅经 L2 rendezvous 发现），降低同网段元数据泄露；代价是同网段零配置互见失效，由房主权衡。
- **rendezvous（L2）**：注册动作在地址变化（autonat 结论变化、接口 up/down）时触发 + 30min 续租；发现动作在新会话建立前与每 10min 刷新。命名空间隔离团队/家庭（`peercap-team-<profile>`）；relay 角色仅接受允许名单 PeerId 登记（防陌生人探测，《方案》4.1）。
- **DHT（L3，可选）**：默认关闭；开启后仅用于公网引导（bootstrap 节点列表来自配置），不存放任何业务数据。

### 4.4 打洞与中继回退时序 [W1]

```mermaid
sequenceDiagram
    autonumber
    participant U as 使用方 U
    participant R as Relay 自建节点
    participant O as Owner O
    Note over U,O: 前提: 双方均通过 rendezvous 或房间 roster 获得对方 PeerId
    U->>R: relay reserve（预留 2h/4Mbps）
    U->>O: 经中继建立加密连接（兜底可用）
    O->>R: relay listen（Owner 常驻中继监听）
    U->>O: dcutr hole-punch 请求（经中继通道）
    O-->>U: 同步打洞 协同发包
    alt 打洞成功
        Note over U,O: 直连升级成功 流量切换 直连
        U->>R: 释放预留（撤销中继会话）
    else 打洞失败（对称 NAT 等）
        Note over U,O: 保持中继路径 仅多一跳转发 加密不变
    end
```

参数与策略：punch 窗口 10s、重试 2 次；直连升级成功后中继会话保留 30s 再释放（防抖）；QUIC 连接迁移（Wi-Fi/有线切换）由传输层自动处理，应用层无感（对应《方案》4.2）。

### 4.5 request-response 协议实现规范 [W2]

通用信封 Envelope（《方案》8.2）之上，每协议的编解码、超时与重试：

| 协议 | 模式 | 请求超时 | 重试 | 幂等 |
| --- | --- | --- | --- | --- |
| /peercap/auth/1.0.0 | request-response | 10s | 1 次 | 是 |
| /peercap/ctrl/1.0.0 | request-response | 5s | 3 次（退避 1s） | 是 |
| /peercap/room/1.0.0 | request-response | 8s | 1 次 | join 非幂等，带一次性挑战 |
| /peercap/fs/1.0.0 | request-response + 子流 | browse 5s / 块 ACK 30s | 块级重传 | 块幂等 |
| /peercap/httpapi/1.0.0 | request-response | 30s（上游超时） | 0（由客户端重试） | 非幂等 |
| /peercap/clip/1.0.0 | request-response | 5s | 0（丢弃并告警） | 否（nonce 去重） |

编解码统一为 `u32 LE 长度前缀 + CBOR`；单帧上限 16 MiB（打印/文件块可分帧）；解码失败计协议违规，单连接 3 次违规即断开并审计（防畸形报文探测）。**未认证流量预算（v2.0 采纳 F-S3-01，基座机制）**：连接在首次通过策略管线（验签成功）之前，累计解码信封 ≤ 64 KiB 或 ≤ 8 帧，超限直接断连并计入 NET-003（协议违规）与审计——恶意对端无法在通过任何身份校验之前消耗本机解码资源；预算先于一切策略执行，由 fabric-node 内置（用例 TC-U-20）。

### 4.6 identify 能力通告（默认不可见的实现）[W2]

identify 的 `protocol_version = "peercap/1"`；能力摘要在握手完成后的自定义查询（auth 协议的 `caps.query` op）中返回，而非 identify 协议本体。返回集 = 该对端已生效的令牌 caps ∪ 所在房间开放 caps；无任何授权返回空集与"需要申请"标志位。实现上由 PolicyEngine 提供 5s TTL 的预检缓存（只缓存"有无授权"布尔，不缓存配额），避免 identify 路径反复查库。

### 4.7 gossipsub 主题与 roster 消息 [W2]

- 主题命名：`peercap/room/<room_id>/roster`（roster 广播）、`peercap/room/<room_id>/hb`（心跳）。加入主题 = 加入房间；离开即退订。
- roster 消息 = 完整签名 roster 文档（9.2 格式），**全量广播而非增量**，保证乱序容忍。
- 校验顺序：房主签名 → room_id 匹配 → `new.room_gen > local.room_gen` 才接受；相等但内容不同 = 分叉，拒收并告警（roster 分叉仲裁，附录E）。
- 心跳消息：`{ peer, room_id, ts, nonce }`，10s 周期；45s 未收到标记 offline（9.4）。gossipsub 消息均带房主/成员 Ed25519 签名（gossipsub 签名模式开启），防伪造成员广播（S-3/T-4 缓解）。

---

## 5. 授权子系统详细设计

### 5.1 令牌签发流程 [W2]

入口两条：IPC `peercap.grant`（人工/CLI/托盘）、允许名单自动规则（auth 请求命中 PolicyRule 自动批）。流程：

```rust
pub async fn issue(
    &self, req: GrantRequest, src: GrantSource,   // Manual | AutoRule(rule_id) | RoomGrant
) -> Result<GrantToken> {
    self.policy.validate_caps(&req.caps)?;              // 1. 描述符合法性（POL-001）
    self.policy.check_ceiling(&req.subject, &req.caps)?; // 2. 不得超 PolicyRule 上限（POL-002）
    self.switch.require_enabled(&req.caps)?;            // 3. 总开关链放行才可签发（SWT-002）
    let payload = GrantPayload {
        v: 1, typ: req.token_type(),
        jti: rand_hex12(),
        iss: self.identity.peer_id().clone(),
        sub: req.subject,
        iat: now(), nbf: req.nbf.unwrap_or(now()),
        exp: req.exp.unwrap_or(now() + self.cfg.default_ttl), // 默认 24h，上限 30d
        gen: self.store.current_gen(&req.subject),  // per-subject 世代（v1.1，见 5.3）
        caps: req.caps,
    };
    let sig = self.identity.sign(&canonical_cbor(&payload)?);
    let tok = GrantToken { payload, sig };
    self.store.insert_token(&tok, src)?;                // 4. tokens 表留底
    self.audit.grant_issued(&tok, src);                 // 5. 审计
    self.events.send(Event::GrantIssued(tok.jti()));    // 6. UI 刷新暴露面清单
    Ok(tok)
}
```

逐项要点：`check_ceiling` 保证"自动批"永不越过人工设定的天花板（配额取 rule.quota 与请求值较小者）；房间授权（`RoomGrant`）签发的令牌 `sub=room:<id>` 且立即随 roster 广播生效；撤销（`peercap.revoke`）见 5.3。

### 5.2 令牌校验管线（12 步有序检查）[W2]

通道建立与每个 op 都走同一条管线（G1 的"实时校验"落点）。顺序固定，先廉价后昂贵、先全局后局部：

| 步 | 检查 | 失败错误码 | 说明 |
| --- | --- | --- | --- |
| 1 | Envelope CBOR 解码与版本 | CHN-001 | 违规计数，3 次断连 |
| 2 | 验签（iss 公钥，canonical CBOR） | AUTH-001 | 防篡改 T-1 |
| 3 | `sub` 与来源 PeerId 匹配 | AUTH-002 | 防转授权 E-2 |
| 4 | `nbf ≤ now ≤ exp` | AUTH-003 | 时钟偏差 >120s 直接拒（含 T-6 缓解） |
| 5 | `gen == current_gen(subject)` | AUTH-004 | 撤销强一致（per-subject，v1.1：按令牌 sub 取该主体世代，撤销 A 不影响 B）；房间路径该值即 room_gen |
| 6 | jti 不在 revoked 名单 | AUTH-005 | 个体撤销（不推 gen 时） |
| 7 | nonce 未见过 且 时间偏差 ≤ 120 秒 | AUTH-006 | 防重放 T-2；结构见 13.2 |
| 8 | op ∈ 该 cap 允许操作集 | CHN-010 | 如 fs 只读令牌拒 fs.write |
| 9 | op 资源参数 ⊆ cap 约束 | CHN-011 | 页数/端口/路径/方法路径模板逐项核对 |
| 10 | 配额 `try_take` | QUO-001 | SQLite 事务原子扣减（10.3） |
| 11 | confirm 裁决 | POL-010 | per-job/per-op 弹窗 60s 超时默认拒；拒绝退款 |
| 12 | 审计 + 放行 | — | Allow 后才进入通道数据面 |

实现注记：管线整体一次 `authorize(env, token) -> Decision` 调用（签名见 6.1 SessionCtx）；步骤 5/7 的状态在内存（按 subject 索引的 gen 位图、nonce 窗口与水位），步骤 6/10 在 SQLite；管线内**不做任何结果缓存**（配额与 gen 实时性优先，性能由索引与 WAL 保证）。时钟偏差处置（v2.0 采纳 F-S4-07）：第 4 步 Deny(AUTH-007) 时响应附 `detail="clock_skew"` 标记，控制面 UI 据此弹出校时引导（NTP / 手动校时），避免无 NTP 环境（工控/嵌入式）设备被持续拒杀；偏差上限可配置（附录D `limits.max_clock_skew_secs`，默认 120，不建议放宽超过 300）。

### 5.3 撤销机制实现 [W2]

```rust
pub async fn revoke(&self, scope: RevokeScope) -> Result<RevokeReport> {
    // scope: Token(jti) | Peer(PeerId) | All
    // （房间侧为 RoomMember(room, peer)：走 room_gen 轮换，见 9.5）
    let new_gen = match scope {
        Token(jti) => {                                     // 个体名单，不动 gen
            self.store.insert_revoked(jti)?;
            self.store.current_gen(&subject_of(jti))
        }
        Peer(p) => self.store.bump_gen(&Subject::Peer(p))?, // 仅推进该 Peer 的世代，其他对端不受影响
        All     => self.store.bump_gen_all()?,              // 逐 subject 全量推进
    };
    let n = self.sessions.close_for(scope).await;                    // 拆活跃会话
    self.notifier.push_revoke(scope).await;                          // ctrl 通知对端关通道
    self.audit.revoked(scope, new_gen, n);
    Ok(RevokeReport { new_gen, closed_sessions: n })
}
```

- **gen 推进（per-subject，v1.1 修订）**：每个授权主体（PeerId / 房间）各维护独立世代，存储键 `gen:<subject>`（settings 表）；`Peer` 级撤销仅推进该 Peer 的 gen——其他对端的存量令牌不受任何影响（消除"撤销一人、全员失效"误伤）；`All` 逐 subject 推进；房间侧即 room_gen 轮换（9.5）；单 `Token` 撤销写 revoked 名单（不动 gen，避免日常单次撤 token 牵连同主体其他令牌）。
- **在线通知**：ctrl 协议 `CtrlMsg::Revoke(scope)`，对端收到后立即关通道、UI 置灰；通知是尽力而为，**不依赖它保证安全**（Owner 侧管线第 5/6 步才是权威）。
- **CRL**：`{ gen, revoked: [jti…], ts }` 规范 CBOR + Owner 签名，同步到自家 rendezvous 的命名空间下，供离线诊断（对应《方案》7.4 第 3 层）。

### 5.4 房间授权路径与叠加规则 [W2]

房间路径不签个人令牌，校验改为 roster：来源 PeerId ∈ 当前 roster 且 `roster.room_gen` 与本地一致 → 能力对房间开放（L2 开）且不被 L3 排除 → 按房间配额扣减 → confirm。伪代码即《方案》10.5，工程实现注意三点：

1. **本地 roster 副本**是裁决依据，房主离线不阻塞成员使用（roster 已分发、签名可离线验）。
2. **叠加取严**：同一 (peer, op) 同时命中个人令牌与房间授权时，confirm 取严、quota 取小、时间窗取窄；两者都需通过管线。
3. **L3 排除**：`room_exclusions(room_id, peer, cap_id)` 命中即拒（POL-020），优先级高于一切房间开放。

### 5.5 策略引擎裁决总流程 [W2→W4]

《方案》6.5 开放判定链的实现级细化：

```mermaid
flowchart TB
    REQ["子流建立 / Envelope op"] --> A["1. L0 全局开关"]
    A -->|"off"| X["Deny SWT-001 + 审计"]
    A -->|"on"| B["2. ExposureManager 登记"]
    B -->|"未登记"| X
    B -->|"on"| C["3. L1 房间开关（房间路径）"]
    C -->|"off"| X
    C -->|"on 或个人路径"| D["4. L2 能力开关"]
    D -->|"off"| X
    D -->|"on"| E["5. L3 成员排除（房间路径）"]
    E -->|"命中排除"| X
    E -->|"通过"| F["6. 令牌管线 12 步（5.2）"]
    F -->|"Deny"| X
    F -->|"PendingConfirm"| G["7. 审批弹窗 60s"]
    G -->|"拒绝/超时"| H["退款 + Deny POL-010"]
    G -->|"批准"| I["Allow"]
    F -->|"Allow"| I
    I --> J["进入通道数据面 + 用量计数 + 暴露面清单刷新"]
```

第 1~5 步在同一函数 `PolicyEngine::gate()` 中实现（开关链 O(1) 内存查询）；第 6 步起进入 5.2 管线。开关状态变化时 SwitchManager 主动失效 gate 内部的"登记表 + 开关位图"缓存，保证秒级生效。

### 5.6 配额模型 [W2]

| 维度 | 键 | 典型值 | 重置 |
| --- | --- | --- | --- |
| jobs_per_day | (scope, cap_id, date) | 打印 20/日 | 每日 0 点本地时区 |
| pages_per_job | 仅校验 | 50 页 | 不累计 |
| bytes_per_day | (scope, cap_id, date) | fs 1 GiB | 同上 |
| sessions | 并发上限 | tcp 2 | 会话结束释放 |
| rpm / pps | 速率 | httpapi 60/min | 滑动窗口 |

`QuotaSet { jobs_day, bytes_day, sessions, rpm, pps }` 嵌在 PolicyRule（上限）与令牌 caps（实授值）中；实授值 ≤ 上限。扣减/退款接口：

```rust
pub fn try_take(&self, scope: &Scope, cap_id: &str, dim: QuotaDim, amount: u64) -> Result<bool>;
pub fn refund(&self, scope: &Scope, cap_id: &str, dim: QuotaDim, amount: u64);
```

并发与事务见 10.3；退款只发生在"确认拒绝/超时"与"会话建立失败"两类场景，数据面已产生的用量不退。

**块流配额扣减粒度（v2.0 采纳 F-S3-10）**：fs 等块级传输（256 KiB/块，7.7）不逐块触发 `BEGIN IMMEDIATE`——会话建立时按 4 MiB 桶预扣（`try_take(ceil(4 MiB))`），会话结束按实际字节数据实结算（多退少补，同一事务内完成）；块 ACK 与逐块校验不触碰配额库。高吞吐场景写放大由此消除，退款语义同步收窄为"仅预扣未消费部分"。

---

## 6. 能力通道框架详细设计

> 归属（v2.0，见 1.5）：本章框架的传输本体——转换器 trait（Converter）、注册表、统一帧与背压（6.4）——由基座 fabric-convert 交付（《PeerFabric》第 6 章）；本章在其上定义本系统的 ChannelHandler（叠加 Capability/op/ACL 语义）与会话上下文。两文档接口契约见附录F.3。

### 6.1 ChannelHandler trait（D-2 的正式定义）[W2→W3]

```rust
#[async_trait]
pub trait ChannelHandler: Send + Sync + 'static {
    /// 本通道的 libp2p 协议名，如 "/peercap/print/1.0.0"
    fn proto(&self) -> &'static str;
    /// 对应 Capability 变体名，如 "print"
    fn cap_kind(&self) -> &'static str;
    /// 暴露面清单展示用摘要（不含敏感字段）
    fn describe(&self, cap: &Capability) -> Result<ResourceSummary>;
    /// op 是否属于本协议允许的操作集（管线第 8 步）
    fn op_allowed(&self, cap: &Capability, op: &str) -> bool;
    /// 协议感知 ACL（管线第 9 步的资源级核对，如 httpapi 路径模板）
    fn acl_check(&self, cap: &Capability, op: &Op) -> Result<()>;
    /// 建立会话：策略已通过后才会被调用；实现只做资源适配，不做裁决（D-3）
    async fn open(&self, ctx: SessionCtx, stream: Stream) -> Result<()>;
    /// 总开关/撤销触发的强制关闭钩子
    fn abort(&self, cap_id: &str);
}

pub struct SessionCtx {
    pub token: GrantToken,
    pub env: Envelope,
    pub peer: PeerId,
    pub limits: Limits,            // 带宽/速率/并发限制（已按 cap 实例化）
    pub switch: SwitchHandle,      // 会话级开关观察（panic 即 abort）
    pub audit: AuditHandle,        // 会话结束必须写一条审计
}
```

约定：`open` 返回即会话结束（内部自管循环）；handler 内**禁止**访问 tokens/policies 表、禁止再次弹窗（确认已在管线第 11 步完成）；一切异常以 `PeercapError` 上抛，由 ChannelSupervisor 统一计审计与协议违规。

### 6.2 通道注册表与生命周期 [W2→W3]

- **编译期注册**：`peercap-channels` 按 feature（`print`、`tcp`、`serial`…）在 `registry()` 中登记内建 handler；feature 全部默认开启，Android 构建只选 `clip`/`print-consume`/`tcp`。
- **运行期注册**：PluginHost 装载插件后以 `PluginHandler`（6.5）形态注册，协议名强制 `/peercap/plugin/<name>/<semver>`。
- **冲突与保留**：`/peercap/` 前缀仅内核可注册；重名注册返回 CHN-020；注册顺序 = 启动时（内建）→ 配置加载后（插件白名单内）。
- **与暴露面联动**：注册成功即写入 ExposureEntry（`enabled=false, object=Private`），UI 上出现"已安装未开放"条目——满足 D-4/D-7"默认全关、注册即入册"。

### 6.3 通道描述符 schema [W2→W5]

| cap | 必填字段 | 可选字段（默认） | 语义约束 | 里程碑 |
| --- | --- | --- | --- | --- |
| print | queue | confirm(per-job)、max_pages_per_job(50)、max_jobs_per_day(20)、color(false)、duplex(true) | queue 必须是 Owner 本机可见队列或可达 IPP URI | W3 |
| tcp | host、port | max_sessions(2)、bandwidth_kbps(2048)、time_window(无) | host 默认 127.0.0.1/32；放宽需显式 IpNet | W4 |
| udp | host、port | max_sessions(2)、max_pps(200)、max_session_secs(1800) | 禁广播/多播目标 | W4 |
| uds | paths | max_sessions(2)、max_session_secs(1800) | realpath 后必须在白名单 | W4 |
| serial | path、baud_whitelist | write_mode(per-op)、mirror_audit(false) | 波特率 ∈ {9600,19200,38400,57600,115200} 子集 | W4 |
| usb | vid、pid、interface | exclusive(true) | 默认排除 mass-storage 类 | W5·可收缩 |
| fs | root、read | write(false)、max_file_bytes(512MiB)、max_total_bytes(4GiB)、黑白名单 | write=true 时 confirm 默认 per-op | W5 |
| httpapi | base、allow | rpm(60)、max_resp_bytes(8MiB)、timeout_secs(30) | allow 模板禁 `**`；默认仅 GET | W5 |
| mqtt | broker、allow_pub、allow_sub | max_msgs_per_min(120) | QoS 上限 1 | W5 |
| clip | direction、content_types | max_text_bytes(1MiB)、max_image_bytes(10MiB)、max_ops_per_day(200) | 默认 push 单向 | W5 |
| notify | — | quiet_hours(无)、max_per_min(5) | 默认关闭 | W5·轻量 |

**场景默认值（v2.2，闭环 F-S4-11）**：表中 confirm 等默认值为**个人授权路径**默认；房间路径（roster caps）下 print 默认 `confirm=silent` 并配每日 job 配额（"放进房间就能用"），roster 可按房间收紧为 per-job/per-op，亦可对单个成员经 exclusions 或叠加个人令牌进一步收紧（与《方案》5.1 口径一致；成员资格即授权见 9.2/D-6）。

### 6.4 数据面帧格式与背压 [W3]

所有流式通道（print/tcp/udp/uds/serial/usb/fs 块、mqtt）的子流统一帧：

```text
Frame {
  len:    u32 LE,          // payload 长度，≤ 1 MiB
  kind:   u8,              // 0x01 DATA | 0x02 CLOSE | 0x03 ACK | 0x04 PING | 0x05 META
  flags:  u8,              // 0x01 EOM | 0x02 URGENT（撤销通知优先级）
  payload: bytes
}
```

- **背压**：写侧经每子流 1 MiB 有界通道；读侧应用 governor 令牌桶（`bandwidth_kbps`→速率，突发=2×速率×0.1s）。
- **CLOSE 语义**：优雅关闭（先发 CLOSE 帧再 abort 子流）；panic 路径跳过 CLOSE 直接 abort（8.3）。
- **META**：会话元数据（如打印 job-id、文件块偏移），不影响 DATA 序。

> 帧格式的权威定义在《PeerFabric》附录B（基座交付，M1）；本节与其完全一致，修改须双向同步（附录F.6，CI 校验帧常量一致）。

### 6.5 插件接入通道（PluginHandler）[W6]

```rust
pub struct PluginHandler {
    manifest: PluginManifest,          // name/version/proto/perms/signer
    instance: wasmtime::Instance,
}
```

插件进程内限制：内存 64 MiB、单次调用 100ms CPU 时间片、无时钟无随机（由 host 注入受限版）；可用 host 函数仅五个：`log(restricted)`、`read_manifest_config`、`forward(bytes, resource_ref)`（经内核通用转发）、`acl_query(op)`、`deny(reason)`。权限模型详见 13.6。第三方"新协议可开放"的路径即：实现协议适配 → 声明 perms → Owner 确认权限清单 → 注册进 ExposureManager → 走统一令牌/配额/审计管线。

### 6.6 新增一个内建通道的标准六步 [全程]

| 步 | 动作 | 产出 |
| --- | --- | --- |
| 1 | 定义 Capability 变体 + validate 规则 | core/src/token.rs 变体、POL 校验用例 |
| 2 | 实现 ChannelHandler（open/acl_check/describe） | channels/src/<cap>.rs |
| 3 | 注册（feature + registry）+ 协议名常量 | 附录A 新增一行 |
| 4 | op 清单进附录C，Envelope payload 定义 | 协议文档段 |
| 5 | 错误码段位分配（附录B） | 如 xxx-001… |
| 6 | 单测 + 对拍器 + E2E 行 | 第 15 章用例编号 |

---

## 7. 内建通道详细设计

每通道统一给出：语义与 op 集、流程、默认约束、错误段位、测试要点。

> 归属（v2.0，见 1.5）：7.2~7.9 各通道的传输机制本体（字节流搬运、数据报会话化、镜像监听、反代与主题代理、块流校验、透传载体）由基座 fabric-convert 对应转换器交付（《PeerFabric》6.2~6.9）；本章定义叠加其上的 Capability 约束、op 集与 ACL 模板（管线第 8/9 步语义）。print/clip/notify 为本系统应用通道（基于基座帧与子流设施实现）。

### 7.1 打印通道 print [W3]

**op 集**：`print.submit`（元数据 + IPP 报文流）、`print.status`（job 状态订阅）、`print.cancel`（撤单，仅允许撤自己的 job）。

**IPP 属性 → 约束映射**（管线第 9 步资源核对）：

| IPP attribute | 令牌约束 | 越界处置 |
| --- | --- | --- |
| copies | 固定 1（首版） | CHN-011 |
| print-color-mode | color=false 时必须 monochrome | CHN-011 |
| sides | duplex=false 时必须 one-sided | CHN-011 |
| page-ranges / document 页数 | ≤ max_pages_per_job | CHN-011 |
| job-name | 长度 ≤ 128，透传给弹窗 | CHN-001 |

**流程**：Grantee 用 ipp-rs 构造 Print-Job → 子流上传 → Owner 解码后先 `policy.check_print` → confirm 裁决（弹窗展示：对端摘要、任务名、页数、彩色、队列名；60s 超时默认拒）→ 后端落地。后端二选一：`Direct(uri)`（ipp-rs 客户端直连打印机 URI，免驱动）或 `Cups`（经本机队列）。job 事件（queued/completed/failed）从 CUPS 轮询（2s）或 IPP 状态回流原路通知 Grantee；每单结束扣 `max_jobs_per_day` 配额并审计。

**默认值**：confirm=per-job（《方案》8.3）；错误段位 `PRN-001..`（队列不可达、IPP 解码失败、页数越界、后端提交失败）。
**测试要点**：ipp-server 对拍；页数/彩色越界拒绝；per-job 超时默认拒并退款；CUPS 容器全流程（对应《方案》12.1）。

### 7.2 TCP 端口通道 tcp [W4]

**op 集**：`tcp.open {port}` → 每会话一条子流；`tcp.close`。

**流程与约束**：

1. Grantee 本地 `peercap tunnel 127.0.0.1:9090 --via <peer>` 启动 tunnel_acceptor（本地镜像监听）。
2. 本地应用连接镜像端口 → Grantee 向 Owner 发 `tcp.open`（管线全 12 步通过后才向目标发起真实 `TcpStream::connect`——**授权失败不产生任何出站连接**，防探测）。
3. `copy_bidirectional_with_limit` 双向搬运（governor 限速 bandwidth_kbps）。
4. 会话结束（任一侧关闭/令牌失效/panic）写 `tcp.session` 审计（字节数、时长、结果）。

**默认约束**：host=127.0.0.1/32；内网目标需 IpNet 显式授权（I-3 缓解）；max_sessions=2；空闲 5min 关闭。
**错误段位** `TP-001..`（目标拒绝、会话超限、带宽配置非法）。
**测试要点**：回环吞吐 ≥ 200Mbps（本机回环基线 1Gbps）；并发会话超限；令牌撤销时镜像端口即时关闭。

### 7.3 UDP 通道 udp [W4]

**op 集**：`udp.bind {port}` → 数据报会话化转发。

- 会话表：`(grantee_peer, dst_ip, dst_port) → socket 五元组`，空闲 60s 回收；`max_sessions` 限制表大小。
- **仅出站**：禁止广播/多播目标，禁止源地址伪装（D-4 威胁缓解，《方案》11.2）。
- 限速 `max_pps`（governor 按包计数）；会话时长上限 `max_session_secs`（默认 30min）。
- 典型场景：RTSP 监控流、SNMP、工业 UDP 探针。
- 错误段位 `UDP-001..`；测试：pps 超限丢包计数、五元组回收、广播目标拒绝。

### 7.4 UDS 通道 uds [W4]

- `uds.open {path}`：path 先 realpath，再核对白名单（`paths`），再校验 Owner 进程对 socket 的读写权限。
- 转发语义与 tcp 相同（字节流双向）。典型目标：`/var/run/docker.sock`、`ssh-agent`。
- 默认 max_sessions=2、会话 30min；Windows 上等价物为 Named Pipe 白名单（同一 cap 类型，路径写 `\\.\pipe\name`）。
- 错误段位 `UDS-001..`；测试：白名单外路径拒绝、realpath 竞态（13.3）。

### 7.5 串口通道 serial [W4]

**op 集**：`serial.open {path, baud, parity, stop_bits}` → 透传子流；`serial.close`。

- 参数必须落在令牌 `baud_whitelist` 内（默认集合 9600/19200/38400/57600/115200）。
- **写确认**：`write_mode=per-op`（默认）时每个写块需确认；`silent` 仅限明确无副作用设备，UI 开放时明示风险（E-1 缓解）。
- **只读镜像**：`mirror_audit=true` 时写内容同时写入环形缓冲（最近 1 MiB），供 Owner 审计界面查看（不做协议解析）。
- **独占**：tokio-serial 打开期间持文件锁；Owner 本地应用占用中则拒绝共享（返回 SER-004，UI 显示"设备忙"）。
- 测试：`socat -d -d pty,raw,echo=0 pty,raw,echo=0` 虚拟串口对透传无错包（《方案》12.1）。

### 7.6 USB 通道 usb [W5·可收缩]

**op 集**：`usb.ctrl`（控制传输）、`usb.bulk`（批量传输，双向）。

- nusb 枚举 VID:PID → 打开设备句柄 → `claim_interface(interface)`。**接口级互斥分层（v2.2，闭环 F-S3-15，与《PeerFabric》6.6"本地标记"口径对齐）**：运行期互斥以内存 Mutex 为权威，键 `(path, interface)`——path 为物理实例路径，同型号多设备（同 VID:PID 插多件）不撞键；`devices` 表 `busy_by / busy_at`（10.1，复合主键 `(path, interface)`，`interface = -1` 表示整设备级标记）为跨重启的持久化标记，仅用于崩溃恢复期 Mutex 重建前的保守互斥与启动自检（13.8）。复合设备（多 interface）的不同接口可分别授权不同对端并行会话，不再被设备级标记过度互斥（用例 TC-U-26）。
- 默认排除 mass-storage 类设备（防整盘暴露，《方案》14 章风险 4）；USB 打印机建议走 print 通道而非裸 USB。
- 设备拔出：会话立即关闭 + 审计 `usb.device_removed`。
- 错误段位 `USB-001..`（claim 失败、接口忙、传输超时）。

### 7.7 文件通道 fs [W5]

**op 集**：`fs.browse / fs.read / fs.write / fs.mkdir / fs.rm / fs.stat`。

- **沙箱**：所有路径先经 13.3 算法（realpath → 前缀断言 → 逐段 openat），任何越界返回 FS-002；`root` 之外的符号链接一律拒绝。
- **分块传输**：256 KiB 块 + SHA-256 逐块校验；接收端 ACK 窗口 4 块；发送端按块重传（分块与校验机制由基座 BlockStream 转换器提供）。配额按 5.6 桶预扣 + 会话结算，不逐块扣库。
- **断点续传**：续传键 = `(jti, realpath, chunk_index)`；接收端把未完成状态存 `uploads` 表（10.1），7 天未完成清理。
- **写保护**：`write=false` 时管线第 8 步直接拒 fs.write/fs.rm/fs.mkdir；`write=true` 时 confirm 默认 per-op（可被 PolicyRule 收紧）。
- **清单**：fs.browse 返回目录条目（名、大小、mtime），单页 256 条分页。
- 错误段位 `FS-001..`；测试：路径穿越 12 变体（15.2 TC-U-07）、断点续传中断恢复、配额 bytes_per_day。

### 7.8 HTTP API 网关 httpapi [W5]

**语义**：对端把本机（或本机可达）的 HTTP API 当作"开放接口"调用——《方案》6.2 智能设备场景的实现通道。

**op 集**：`http.request {method, path, headers?, body?}`（request-response，单请求单响应）。

**ACL 匹配算法**（管线第 9 步，详见 13.4）：

1. method ∈ 令牌 `allow` 对应条目方法集；
2. path 按段分词，与模板逐段比较；`*` 仅匹配**单段**且仅允许出现在模板末段；
3. 未命中任何模板 → HTTP-002（Deny），默认拒绝。

**转发实现**：Owner 侧 hyper 客户端向 `base` 发起请求；剥离对端请求中的 `Cookie/Authorization/Host` 头，附加固定的受控头（`X-Peercap-Jti` 前 8 位用于追踪）；响应体超 `max_resp_bytes` 截断；上游超时 `timeout_secs`（默认 30s）。限速 `rpm`（governor 滑窗）。**出站目标收敛（v1.1 修订）**：其一，`base` 在 `Capability::validate()` 即拒绝 link-local 与未指定地址段（`169.254.0.0/16`、`fe80::/10`、`0.0.0.0`/`::`，防云 metadata SSRF；环回与内网地址保留显式授权能力，不影响 Home Assistant 等本机用例）；其二，`base` 为域名时在签发时解析并**锁定 IP 集**，每次转发前解析结果必须仍落在该集合内，解析漂移即拒绝（HTTP-003，防 DNS rebinding 至内网/metadata）；其三，上游 3xx **一律不跟随重定向**，原样返回 Grantee（防跳转绕过 ACL）。
**典型场景**：Home Assistant `base=http://127.0.0.1:8123`，allow=`["GET /api/states/*","POST /api/services/light/*"]`（《方案》6.2 示例）。
**错误段位** `HTTP-001..`（002 = ACL 未命中拒绝；003 = 出站目标校验失败/解析漂移，v1.1 新增）；测试：放行/拒绝/通配边界用例集（《方案》12.1 通用通道行）＋出站目标收敛用例（TC-U-18/19）。

### 7.9 MQTT 网关 mqtt [W5]

- Grantee 以 MQTT 客户端经 `/peercap/mqtt/1.0.0` 子流接入，Owner 侧以"伪装客户端"连真实 broker：CONNECT 时 client_id 强制改为 `peercap-<jti前8>`，防对端自选 ID 冒充他人。
- PUB/SUB 双白名单（`allow_pub`/`allow_sub`，MQTT 通配 `+`/`#` 语义按规范层级匹配，13.4）。
- QoS 上限 1（首版）；`max_msgs_per_min` 限速；RETAIN 消息转发时打标。
- 错误段位 `MQTT-001..`；测试：mosquitto 容器主题 ACL 用例。

### 7.10 剪贴板通道 clip [W5]

**方向模型**：`push`（我发对端）/`pull`（对端发我）/`duplex`；默认签发 push 单向（《方案》6.4）。

**op 集**：`clip.push {type, size, hash}` + 内容子流、`clip.pull`。

**流程**（以 push 为例）：

```mermaid
sequenceDiagram
    autonumber
    participant W as O 侧 clip_watcher
    participant P as O 策略引擎
    participant G as Grantee peercapd
    W->>W: 本机剪贴板变化 变更摘要 type+size+hash
    W->>P: clip.push 预检（12 步管线）
    P->>P: 敏感检测（13.5）命中则升级为逐次确认或拒绝
    alt 确认通过
        W->>G: /peercap/clip/1.0.0 push 信封
        G->>G: 写入对端本机剪贴板（arboard）
        G-->>W: ACK（含 hash 校验结果）
    else 拒绝/超时
        W->>W: 退款 + 审计 CLP-003
    end
```

**约束与默认**：文本 1 MiB / 图片 10 MiB；`max_ops_per_day` 200；**去抖**：同 hash 60s 内不重发（剪贴板管理器高频复制防抖）；duplex 冲突用 last-writer-wins + 双条目防抖环；Android 端默认仅文本。
**平台差异（v2.0 采纳 F-S3-08，Wayland）**：Linux Wayland 会话下 arboard 经 wl-clipboard 通道读写，图像类内容与部分桌面环境（无 wl-paste 的最小 WM）受限；运行时能力探测（X11/Wayland/能力集），探测失败即降级为仅文本并在暴露面清单与授予 UI 标注降级态；E2E 矩阵（15.3）覆盖 X11 与 Wayland 两列。
**敏感检测**：规则表见 13.5；命中行为可配（per-op 确认 / 拒绝），默认强制确认。
**错误段位** `CLP-001..`；测试：大小超限、去抖、敏感规则命中路径（15.2 TC-U-10）。

### 7.11 通知通道 notify [W5·轻量]

- `notify.send {title, body}`：title ≤ 64 字、body ≤ 256 字；经 notify-rust 走系统通知。
- 限速 `max_per_min`（默认 5）；`quiet_hours` 时段静默（仅记录不弹）。
- 默认关闭（签发需显式授权）；错误段位 `NTF-001..`。

---

## 8. 总开关与暴露面管理器详细设计

### 8.1 开关状态模型 [W2 闸门→W4 完整]

四级开关（对应《方案》6.1 L0~L3），全部持久化在 `switch_state` 表，启动时全量加载并做"默认全关断言"：

| 层级 | scope_key | 语义 | 生效时机 |
| --- | --- | --- | --- |
| L0 | `"global"` | 全局总开关：一键切断一切对外能力 | 立即，一票否决 |
| L1 | `"room:<room_id>"` | 房间开关 | 立即 |
| L2 | `"cap:<cap_id>"` | 能力开关（某打印机/某端口/剪贴板） | 立即 |
| L3 | `"peer:<peer_id>:cap:<cap_id>"` | 成员排除（房间开放但个别成员关闭） | 立即 |

```rust
pub struct SwitchManager {
    state: RwLock<SwitchBitmap>,           // 内存位图，gate() 热路径 O(1)
    store: StorageHandle,                  // 持久化（WAL）
}
impl SwitchManager {
    pub async fn set(&self, level: SwitchLevel, scope_key: &str, on: bool, by: &str) -> Result<()>;
    pub fn global_on(&self) -> bool;               // L0
    pub fn admit(&self, proto: &str, scope: &Scope) -> bool;  // L0→L1→L2→L3 链
    pub async fn panic_stop(&self) -> Report;
}
```

### 8.2 切换联动与紧急切断流程 [W4]

```mermaid
sequenceDiagram
    autonumber
    participant UI as 控制面（托盘/CLI/GUI）
    participant SW as SwitchManager
    participant CS as ChannelSupervisor
    participant NET as SwarmActor
    participant DB as SQLite
    UI->>SW: set(L0, "global", off) 或 panic
    SW->>DB: 原子落盘 off（tmp+rename）
    par 新流量路径（gate 第一关）
        NET->>SW: 新子流 admit?
        SW-->>NET: 拒绝 SWT-001
    and 已建会话
        SW->>CS: teardown_all（并行 abort 全部子流）
        CS-->>SW: n_closed
    and 本地监听
        SW->>CS: 注销 tunnel_acceptor 全部监听端口
    end
    SW->>DB: 审计 panic（n_closed）
    SW-->>UI: Report{closed: n}
```

**300ms 目标的实现分解**（对应《方案》6.1 紧急切断与 12.1 总开关测试行）：

| 步骤 | 预算 | 实现 |
| --- | --- | --- |
| 落盘 | ≤ 20ms | 先落盘再拆会话（保证重启仍关）；tmp+rename 原子写 |
| 新流量拦截 | 0ms | 内存位图清零，gate 立即返回 false |
| 会话拆除 | ≤ 200ms | `join_all` 并发 abort；跳过 CLOSE 优雅帧，直接关闭子流 |
| 监听注销 | ≤ 50ms | tunnel_acceptor 同步清空监听集合 |
| 审计 | 异步 | 不阻塞返回路径 |

补充语义：切断状态**重启不自动恢复**（启动自检读 `switch_state` 保持 off，UI 提示"总开关已关闭"）；L2/L3 关闭仅影响新会话与对应 cap 的后续 op，已建立的无关会话不动；L1 关闭一个房间即终止该房间全部会话。

### 8.3 暴露面清单 [W4]

数据来源：`exposure` 表（登记）⋈ `quotas`（今日用量）⋈ 会话表（活跃数）。查询接口 `peercap.expose.list` 返回：

```json
{
  "global_on": true,
  "entries": [
    { "cap_id": "cap-print-office", "proto": "/peercap/print/1.0.0",
      "resource": "Office-HL5590", "object": "room:dev-team-01",
      "enabled": true, "active_sessions": 1,
      "used_today": { "jobs": 7, "of": 100 } }
  ]
}
```

托盘菜单与该接口同源（G8"实时可见"），每次用量变化由 EventBus 触发 UI 刷新。

### 8.4 默认全关与首启引导 [W2]

安装后 `switch_state` 初始化为全 off、`exposure` 表为空（启动自检第 1 项断言，13.8）。**时序注记（v2.2，闭环 F-S4-14）**："为空"指安装初态；守护进程首次启动完成内建通道注册（6.2"注册成功即入册"）后，`exposure` 表即为全量内建通道的 `enabled=false` 条目——两者为先后时序关系，不矛盾。首启向导三步：录入允许名单（PeerId 或房间邀请）→ 开启第一个 L2 能力（如打印机）→ 签发首张令牌。向导只是 UI 编排，底层每步仍走标准 IPC 与审计。

---

## 9. 房间子系统详细设计（peercap-room）

### 9.1 房间状态机 [W2]

```mermaid
stateDiagram-v2
    [*] --> Created : 房主 create（生成 room_id）
    Created --> Joining : 邀请码签发
    Joining --> Active : 房主审批通过 成员进 roster
    Active --> Rotating : 成员变更/能力变更 room_gen+1
    Rotating --> Active : 新 roster 全员确认
    Active --> Joining : 追加邀请
    Active --> Dissolved : 房主解散 room_gen 置最大
    Dissolved --> [*]
```

状态归 RoomManager（本端视角）：Owner 端可迁 Created→Active 全程；成员端只有 `Joining（等待审批）→ Active（收到 roster）→ Dissolved`。

### 9.2 roster 文档格式与验证 [W2]

```text
Roster {                       // 规范 CBOR + 房主 Ed25519 签名
  room_id:   RoomId,           // "dev-team-01" 等语义 ID + 随机后缀防撞
  room_gen:  u64,              // 单调递增
  owner:     PeerId,
  members: [ { peer: PeerId, joined_at: u64, label: String,
               tun_pubkey: [u8;32]? } ],  // v2.2（F-S3-16）：TUN 公钥随 roster 签名分发（9.6 密钥派生与分发）；未启用 TUN 的成员省略
  caps:    [ Capability ],     // 对房间开放的 caps（与令牌 caps 同构）
  exclusions: [ { peer, cap_id } ],   // L3 排除条目
  hidden:   bool,              // v2.0（F-S4-01）：隐藏房间通告，mDNS 不携带该房间 ID（4.3）
  ts: u64,
  sig: [u8;64]
}
```

验证顺序（成员端收到 gossipsub 消息时）：房主验签 → room_id 匹配 → `room_gen` 大于本地才接受（等于且内容不同 = 分叉拒收 + 告警）→ 更新本地副本与 room_gen。**分叉兜底（v2.0 采纳 F-S4-06）**：同一 room_gen 不同内容的分叉事件连续计数 > 3 次即升级告警并暂停接受该房间 roster，同时向房主发送 `room.roster.resync` 请求重签，避免房主故障双发时无限拒收无终结（用例 TC-U-23）。**成员资格即授权（D-6）**：Owner 侧裁决直接读本地 roster 副本，房主离线不阻塞校验（5.4）。

### 9.3 邀请码 [W2]

```text
Invite { room_id, candidate: PeerId, exp, one_time: true, secret: [u8;16], sig }  // base58 展示
```

- 房主签发、经安全渠道（口头/加密消息）传递；成员端 `peercap room join <code>` 提交。
- 一次性：房主 `invites` 表记录已用邀请码指纹，二次提交拒绝（ROOM-004）。
- 可选 PAKE 模式：邀请码退化为短配对码（Wormhole 风格），双方经 spake2 交换 roster（《方案》2.6）。
- 轮换：`secret` 随 room_gen 轮换，旧邀请码在 gen 轮换后失效。

### 9.4 心跳与成员存活 [W2]

| 参数 | 值 | 说明 |
| --- | --- | --- |
| 心跳周期 | 10s | gossipsub `…/hb` 主题，签名消息 |
| 超时判定 | 45s（3 miss） | 标记 offline，**不移出 roster**（资格仍在） |
| 重入 | 恢复心跳即 online | 无需重审批 |
| 房主离线 | 成员资格校验不受影响 | 本地 roster 副本 + 房主公钥离线可验 |

规模建议 ≤ 32 台（《方案》14 章风险 7）；连接策略：≤ 8 台全互联，更大按"房主 + 局域网邻居"选边。

### 9.5 room_gen 轮换流程 [W2]

触发：成员移除/加入审批通过/能力开放变更/解散。流程：房主生成新 roster（gen+1）→ gossipsub 广播 → 成员 ACK（room 协议 `roster.ack {gen}`）→ 房主收齐或 30s 超时即固化 → 旧 gen 全部失效（E-3 缓解）。解散 = gen 置 `u64::MAX` + 空 roster 广播，全员即时失效。

### 9.6 L3 云网（TUN，实验特性）[W5·实验]

> 归属（v2.0，见 1.5）：TUN 数据面（IP 分片加密封载、虚拟网卡读写、路由管理、残留清理）由基座 fabric-tun 交付（《PeerFabric》6.10）；会话密钥派生、成员集合与 room_gen 轮换策略为本系统（房间）注入。

- 虚拟 IP（**稳定分配，v2.0 采纳 F-S3-05**）：`ip = 10.66.0.(BLAKE3("peercap-tun:" + room_id + ":" + peer_id) 取模 253 + 2)`，冲突时带计数器二次哈希探测——分配与成员加入顺序无关，成员退出**不改变他端 IP**（消除按成员序分配的漂移缺陷，长连接不中断）；映射表随 roster 分发，冲突重算后全房通告。
- 隧道：boringtun 用户态 WireGuard。**密钥派生与分发（v2.2，闭环 F-S3-16）**：
  - **每成员独立密钥对**：X25519 静态密钥对由各成员本机生成（执行 `room.join` 前），私钥不出端（随 13.1 私钥保护策略加密存储）；不再由邀请码 `secret` 直接派生会话密钥——`secret` 退化为 rendezvous 凭据与控制消息对称密钥（9.3）。
  - **公钥分发载体 = roster**：成员公钥 `tun_pubkey` 随成员条目写入 roster（9.2 members 扩展字段），经房主 Ed25519 签名分发、与 room_gen 同版本化——公钥表真实性由 roster 签名保证，无需独立控制消息。
  - **会话密钥派生**：成员两两之间走 boringtun 标准 Noise IK 握手（本端静态私钥 × 对端 `tun_pubkey`），传输密钥由握手自动轮换，上层不自行派生。
  - **room_gen 轮换的重分发**：caps/排除条目变更 → room_gen+1、roster 重签发，tun 密钥不变；**成员移除（kick/leave）→ 房主经 `room.rekey` 指令全体成员重生成密钥对并回报新公钥，收齐后签发 room_gen+1 的新 roster**（被移除者持有旧公钥集，必须全体换对才能恢复前向隔离，用例 TC-U-27）；解散重建走全新密钥对。
  - **注入物形态（与 F.4 /《PeerFabric》8.4 对齐）**：`TunMesh::new(local_key, members)` 的注入物 = 本端私钥 + `(PeerId → tun_pubkey)` 公钥表，均由 roster 与本机存储构造——"密钥与成员集合由上层注入"至此有确定形态。
- 路由：仅房内网段 `10.66.0.0/24` 进 TUN，其余走系统默认路由（不劫持全局流量）。
- **残留治理（v2.0 采纳 F-S3-07）**：接口按命名约定 `fabric-tun-<room_id 前 8>` 创建；启动自检（13.8 第 7 项）检测并清理本进程残留 TUN 接口与路由表项（仅清理属主为本机的）；SIGTERM/SIGINT 退出路径同步卸载 TUN 与路由（用例 TC-U-21 联测）。
- MTU 1280；平台权限：桌面管理员、Android VpnService（《方案》2.4/14 章风险 8）。未启用 TUN 的成员仍走应用层通道，两种形态共存。

---

## 10. 存储层详细设计（peercap-storage）

### 10.1 库表 DDL [W1 底座→W2 业务]

单库 `peercap.db`，WAL 模式。`db.rs` 内嵌迁移器（`PRAGMA user_version`）：

```sql
-- 0001_init.sql
CREATE TABLE settings      (key TEXT PRIMARY KEY, value TEXT NOT NULL);            -- 各主体世代 gen:<subject>、版本、每日锚点等
CREATE TABLE allowlist     (peer TEXT PRIMARY KEY, label TEXT, added_at INTEGER);
CREATE TABLE tokens        (jti TEXT PRIMARY KEY, sub TEXT NOT NULL, caps_json TEXT,
                            nbf INTEGER, exp INTEGER, gen INTEGER,
                            src TEXT, issued_at INTEGER);
CREATE TABLE revoked       (jti TEXT PRIMARY KEY, revoked_at INTEGER);
CREATE TABLE policies      (id INTEGER PRIMARY KEY, subject TEXT, cap_match TEXT,
                            confirm TEXT, quota_json TEXT, enabled INTEGER);
CREATE TABLE rooms         (room_id TEXT PRIMARY KEY, owner TEXT, room_gen INTEGER,
                            roster_json TEXT, updated_at INTEGER);                 -- Owner 与成员共用（成员为只读副本）
CREATE TABLE room_exclusions (room_id TEXT, peer TEXT, cap_id TEXT, PRIMARY KEY(room_id, peer, cap_id));
CREATE TABLE invites       (code_hash TEXT PRIMARY KEY, room_id TEXT, candidate TEXT,
                            exp INTEGER, used INTEGER DEFAULT 0);
CREATE TABLE quotas        (scope TEXT, cap_id TEXT, dim TEXT, day TEXT, used INTEGER,
                            PRIMARY KEY(scope, cap_id, dim, day));
CREATE TABLE audit_log     (seq INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER,
                            direction TEXT, peer TEXT, jti TEXT, op TEXT,
                            resource TEXT, bytes INTEGER, pages INTEGER,
                            decision TEXT, confirm_by TEXT,
                            prev_hash TEXT, hash TEXT);
CREATE TABLE switch_state  (level TEXT, scope_key TEXT, enabled INTEGER,
                            updated_at INTEGER, by TEXT, PRIMARY KEY(level, scope_key));
CREATE TABLE exposure      (cap_id TEXT PRIMARY KEY, proto TEXT, resource TEXT,
                            object TEXT, enabled INTEGER, registered_by TEXT,
                            registered_at INTEGER);
CREATE TABLE uploads       (jti TEXT, path TEXT, chunk_index INTEGER, state INTEGER,
                            updated_at INTEGER, PRIMARY KEY(jti, path, chunk_index));
CREATE TABLE devices       (path TEXT NOT NULL, kind TEXT, vid INTEGER, pid INTEGER,
                            interface INTEGER NOT NULL DEFAULT -1,  -- v2.2（F-S3-15）：-1 = 整设备级标记
                            busy_by TEXT, busy_at INTEGER,
                            PRIMARY KEY(path, interface));          -- 接口级互斥（7.6）：path = 物理实例键
CREATE INDEX idx_audit_ts  ON audit_log(ts);
CREATE INDEX idx_audit_jti ON audit_log(jti);
CREATE INDEX idx_quotas_day ON quotas(day);
```

### 10.2 迁移与备份 [W1]

- 迁移文件 `migrations/0001_init.sql…` 顺序执行，失败即拒绝启动（STO-002），不做自动降级。
- WAL + `busy_timeout=5000ms`；备份：每日 quota_gc 时 `VACUUM INTO` 滚动保留 3 份。

### 10.3 配额扣减事务 [W2]

```sql
BEGIN IMMEDIATE;
UPDATE quotas SET used = used + :amt
 WHERE scope=:s AND cap_id=:c AND dim=:d AND day=:day AND used + :amt <= :limit;
-- 影响 0 行则 INSERT(used=:amt) 重试一次，仍超限即 QUO-001 回滚
COMMIT;
```

busy 冲突退避重试 3 次（5/15/50ms）；`try_take` 与后续确认失败时的 `refund`（used-amt）对称。多维度（jobs/bytes）在同一事务内扣减，避免半扣。

### 10.4 审计哈希链 [W2→W6]

每条记录：`hash = SHA-256( prev_hash ‖ canonical_cbor(本条除 hash 外全部字段) )`；创世 `prev_hash = 32 字节 0`。每日最后一条 hash 记入 `settings`（锚点），`peercap audit verify --from 7d` 重放校验链完整性（R-1 缓解的实现）。批量落库（200ms/64 条）在单事务内完成，保证链连续。**锚点外发（v2.0 采纳 F-S4-03，默认关闭）**：每日锚点可配置同步至任一指定在线对端（ctrl 协议新增 op `ctrl.audit.anchor`，附录C），留存于对端本地——全盘攻击者需同时篡改两端才能伪造历史；对端仅存锚点不存内容，无泄露面增加。

### 10.5 保留与清理 [W2]

| 数据 | 保留 | 处置 |
| --- | --- | --- |
| audit_log | 180 天 | 滚动导出 JSONL 后删除（`peercap audit export --since`） |
| quotas | 90 天 | quota_gc 清理 |
| uploads | 7 天未完成 | quota_gc 清理 |
| revoked/invites | 永久（手动清理） | 审计需要 |

---

## 11. 控制面与 IPC 详细设计（peercap-ipc）

### 11.1 IPC 传输与安全 [W2]

- 传输：UDS（Linux/macOS `~/.local/state/peercap/daemon.sock`）/ Named Pipe（Windows `\\.\pipe\peercapd`），interprocess crate。
- 协议：JSON-RPC 2.0（jsonrpsee），方法命名 `peercap.<域>.<动作>`。
- **传输实现与备选（v2.0 采纳 F-S4-05）**：jsonrpsee 无现成 UDS/Named Pipe transport——基于 interprocess 实现 jsonrpsee 的 `TransportSender/Receiver` 适配层（约 150 行，W2 预留 2~3 天专项验证）；若适配受阻，备选为手写极简 JSON-RPC 帧循环（`u32 LE 长度前缀 + JSON`，复用 4.5 编码规则），接口层（方法表/订阅语义）不变，仅替换底层传输，风险受控。
- 调用方校验：UDS 对端 uid == daemon uid（SO_PEERCRED）；Windows Named Pipe 校验客户端 SID 同用户；不满足即拒绝（IPC-003）。控制面**无认证凭据**，安全性由 OS 用户边界保证——文档明示多用户共享主机场景需以独立用户运行 peercapd。

**UDS/Named Pipe 传输适配设计（v2.1 深化，F-S4-05 由声明落实为可实证粒度）**

适配层职责与形状（jsonrpsee-core 的 `TransportSender/TransportReceiver` trait 签名以锁定版本为准，此处给出职责级伪代码）：

```rust
// peercap-ipc/src/transport.rs —— interprocess 流 → jsonrpsee 帧收发适配（约 150 行）
struct UdsFramedIo {
    stream: interprocess::local_socket::Stream,  // Linux/macOS=UDS; Windows=Named Pipe（同一 API 面）
    buf:    bytes::BytesMut,                     // 半包缓冲
}
impl UdsFramedIo {
    /// 发送一帧：u32 LE 长度前缀 + JSON 体（与 4.5 编码规则同族），一次写透
    async fn send_frame(&mut self, msg: &[u8]) -> Result<()>;
    /// 接收一帧：先读 4B 长度（>16 MiB 即 IPC-001 断连，防内存攻击），再读定长体
    async fn recv_frame(&mut self) -> Result<Option<String>>;
    /// 关停：写端发 EOF、读端 drain 半包，保证 daemon 滚动重启不悬挂客户端
    async fn shutdown(&mut self) -> Result<()>;
}
```

备选帧循环（适配受阻时启用；方法表与订阅语义不变，仅替换传输底层）：

```rust
loop {
    let len  = read_exact_u32(&mut stream).await?;            // 上限 16 MiB（同上）
    let body = read_exact(&mut stream, len as usize).await?;
    let req: Request = serde_json::from_slice(&body)?;        // 分派至与 jsonrpsee 同源的方法表
    let rsp = dispatch(req).await;                            // 订阅：同连接回推事件帧
    write_framed(&mut stream, &serde_json::to_vec(&rsp)?).await?;
}
```

W2 实证验收标准（五项全达即锁定主路径；任一不达即切换备选帧循环，两者对 11.2 方法总表与 11.3 订阅语义等价）：

| 验收项 | 通过标准 |
| --- | --- |
| 并发客户端 | 100 个 CLI/托盘并发连接，全部请求 200ms 内得到响应 |
| 订阅推送 | `peercap_subscribe/events` 事件端到端延迟 ≤ 50ms |
| 大报文 | 4 MiB `peercap.audit.export` 结果经 IPC 往返无截断（16 MiB 帧上限内） |
| 断线重连 | kill daemon 后客户端 2s 内重连成功，订阅自动收到 `StateResync` 并全量重拉 |
| 编码一致性 | 帧编解码 fuzz 1h 无 panic（与 4.5 共用 fuzz target，见 15.1） |

用例 TC-U-24（15.2）固化上述五项为回归项；实证结论（主路径/备选）写入 W2 周报并更新本节。

### 11.2 JSON-RPC 方法总表 [W2 起，随通道扩展]

| 域 | 方法 | 参数（摘要） | 返回 | 主要错误 |
| --- | --- | --- | --- | --- |
| 状态 | peercap.status | — | 版本/连接/活跃通道/令牌余量 | — |
| 状态 | peercap.peers.list | — | 对端与授权态列表 | — |
| 状态 | peercap.expose.list | — | 暴露面清单（8.3） | — |
| 授权 | peercap.grant | subject、caps、window | GrantToken | POL-001/002、SWT-002 |
| 授权 | peercap.revoke | scope | RevokeReport | AUTH-004 |
| 授权 | peercap.tokens.list | filter | 令牌列表（脱敏） | — |
| 策略 | peercap.policy.set | PolicyRule | id | POL-001 |
| 策略 | peercap.allowlist.add/remove | peer、label | — | — |
| 房间 | peercap.room.create | room_id | room_id | ROOM-001 |
| 房间 | peercap.room.invite | room_id、candidate、ttl | Invite 码 | ROOM-002 |
| 房间 | peercap.room.join | invite 码 | 待审状态 | ROOM-003/004 |
| 房间 | peercap.room.approve | room_id、candidate | — | ROOM-005 |
| 房间 | peercap.room.kick / leave | room_id、peer | — | ROOM-006 |
| 房间 | peercap.room.open | room_id、caps | — | SWT-002 |
| 房间 | peercap.room.close / dissolve | room_id | — | — |
| 房间 | peercap.room.list | — | 房间与成员状态 | — |
| 开关 | peercap.switch.get | — | 四级开关全量状态 | — |
| 开关 | peercap.switch.set | level、scope_key、on | — | SWT-003 |
| 开关 | peercap.panic | — | Report{closed} | — |
| 通道 | peercap.tunnel.open | remote、local_port | tunnel_id | TP-001 |
| 通道 | peercap.tunnel.close | tunnel_id | — | — |
| 通道 | peercap.clip.send | text/image | — | CLP-001/002 |
| 通道 | peercap.fs.browse | peer、cap_id、path | 目录条目分页 | FS-001/002 |
| 审计 | peercap.audit.export | since、format | JSONL 文件路径 | STO-001 |
| 审计 | peercap.audit.verify | from | 链校验报告 | STO-003 |
| 运维 | peercap.config.get/set | key、value | — | IPC-002 |
| 运维 | peercap.log.tail | lines、level | 文本块 | — |
| 运维 | peercap.metrics | — | 指标快照（14.2） | — |
| 确认 | peercap.confirm.resolve | ticket_id、approve | — | POL-011 |

方法域的里程碑归属：状态/授权/策略/开关/房间/确认 = W2；通道域随各通道（print W3、tcp/udp/uds/serial W4、fs/clip/httpapi/mqtt W5、plugin W6）；审计/运维 = W2 起、W6 完整。

### 11.3 事件订阅 [W2]

jsonrpsee 订阅方法 `peercap_subscribe/events`，推送 `Event`（2.3 枚举）JSON 化版本；订阅方 Lag 后收到 `StateResync`，UI 全量重拉 status/expose。审批流：`ConfirmRequested{ticket_id, peer 摘要, op 摘要, 资源, deadline}` → UI 弹窗/托盘 → `peercap.confirm.resolve`；60s 超时守护在 PolicyEngine 侧，UI 崩溃不影响超时默认拒。

### 11.4 CLI 命令树 [W2 起]

```text
peercap
├── status [--json]
├── peers list
├── expose list [--json]
├── grant <peer|room> --cap print --queue Q [--days 7] [--confirm per-job]
├── revoke --token <jti> | --peer <pid> | --all
├── policy set|list|del
├── tunnel <host:port> --via <peer> [--local 127.0.0.1:9090]
├── room create|invite|join|approve|kick|leave|open|close|dissolve|list
├── switch get|set --level L0..L3 --scope <key> --on|off
├── panic [--all]               # 紧急切断（--all 为《方案》兼容写法）
├── audit export --since 7d --format jsonl | verify --from 7d
├── plugin list|install <pkg>|remove
└── config get|set
```

### 11.5 托盘与 GUI [W3 弹窗→W5 完整]

**托盘菜单树**（tray-icon，与 expose/status 接口同源）：`总开关（紧急切断）`、`暴露面清单 ▸（各能力：开/关、今日用量）`、`房间 ▸（成员、邀请…）`、`待确认（N）`、`状态窗口…`、`退出`。

**窗口清单**（egui）：主窗（状态+暴露面）、审批弹窗（确认字段：对端 PeerId 摘要、op、资源、超时倒计时；固定走系统通知通道拉起，S-2 缓解）、首启向导、审计查看。Windows Service / Linux 服务端无桌面时自动降级为 CLI 确认或审批队列（《方案》2.1）。

### 11.6 Android FFI（uniffi）接口子集 [W5]

`status()`、`confirm_resolve(ticket, ok)`、`room_list/join/approve`、`switch_set(level, scope, on)`、`panic()`、`clip_receive(cb)`、事件回调 `on_event(Event)`。Compose UI 仅消费该子集；打印消费走 android.print 系统框架（《方案》2.1）。

---

## 12. 关键流程时序设计

### 12.1 直连建连 + 授权 + 打印全链路 [W3]

```mermaid
sequenceDiagram
    autonumber
    participant G as Grantee peercapd
    participant O as Owner peercapd
    participant GATE as PolicyEngine.gate（开关链）
    participant PIPE as 策略管线 12 步
    participant UI as Owner 托盘/弹窗
    participant CUPS as 本机打印后端
    G->>O: mDNS 发现 + QUIC/Noise 握手 + identify
    G->>O: auth: caps.query
    O->>GATE: admit 检查
    GATE-->>O: 通过（已授权才有摘要）
    O-->>G: 能力摘要（仅已授权集）
    G->>O: auth: AuthRequest（申请 print + 时间窗）
    O->>O: 允许名单规则自动批 或 弹窗人工批
    O-->>G: AuthGrant（签名令牌 jti/gen/caps）
    G->>O: 子流 /peercap/print/1.0.0 + print.submit
    O->>GATE: 开关链 1~5
    O->>PIPE: 12 步管线（验签/gen/nonce/配额）
    PIPE->>UI: ConfirmRequested（per-job）
    UI-->>PIPE: 批准（60s 超时默认拒）
    PIPE-->>O: Allow
    O->>CUPS: ipp-rs 提交队列（页数/彩色校验后）
    CUPS-->>O: job 事件 queued/completed
    O-->>G: print.status 回流 + CLOSE
    O->>O: 扣 jobs/day 配额 + 审计（哈希链）
```

### 12.2 中继回退与打洞 [W1]

见 4.4 时序图；此处补充错误出口：预留被拒（relay 满载）→ 退避 30s 重试并 UI 提示；punch 失败 → 常驻中继模式，带宽受 relay 限额约束。

### 12.3 房间加入与能力开放 [W2]

```mermaid
sequenceDiagram
    autonumber
    participant B as 房主 B
    participant M as 新成员 M
    participant NET as gossipsub 主题
    B->>B: room.create（room_id、roster gen=1）
    B-->>M: 邀请码（一次性，经安全渠道）
    M->>B: room.join(code)
    B->>B: 审批（自动/人工） invites.used=1
    B->>NET: 广播 roster v2（M 入列 gen+1）
    M-->>B: roster.ack(gen)
    Note over M: 成员资格即授权：M 本地 roster 副本生效
    B->>NET: 能力开放变更 roster v3（caps 增 print）
    Note over M,NET: M 及全体成员自动获得使用权 无需个人令牌
    B->>NET: kick M → roster v4（gen+1）
    Note over M: 旧资格立即失效 下一次校验即拒（room_gen 不匹配）
```

### 12.4 智能设备 HTTP API 调用（httpapi 全链路）[W5]

```mermaid
sequenceDiagram
    autonumber
    participant APP as Grantee 本地应用
    participant GD as Grantee peercapd
    participant OD as Owner peercapd
    participant ACL as ACL 匹配（13.4）
    participant HA as Owner 侧 Home Assistant
    APP->>GD: GET http://127.0.0.1:8123/api/states/light.k1
    GD->>OD: /peercap/httpapi/1.0.0 http.request
    OD->>ACL: 方法+路径模板匹配（GET /api/states/*）
    ACL-->>OD: 命中；RPM 扣减
    OD->>HA: hyper 转发（剥离 Cookie/Authorization）
    HA-->>OD: 200 JSON
    OD-->>GD: 响应（≤ max_resp_bytes）
    GD-->>APP: 200 JSON（本地应用无感知）
    OD->>OD: 审计 http.request（路径、大小、决策）
```

### 12.5 剪贴板同步 [W5]

见 7.10 时序图。duplex 场景补：双方同时变更时按 `ts` last-writer-wins，防抖环保留最近 2 条 hash 防回环。

### 12.6 总开关紧急切断 [W4]

见 8.2 时序图；CLI 等效命令 `peercap panic`，Android 端 `panic()` FFI。切断后所有通道 UI 显示"已紧急切断（重启不自动恢复）"。

---

## 13. 安全实现细则

### 13.1 密钥与内存管理 [W2]

- 私钥仅在 peercapd 进程空间（D-1）；keyring 条目 `service="peercapd", user=<profile>`；兜底文件 0600 且首启提示。
- `SigningKey` 实现 `ZeroizeOnDrop`；日志/审计**永不**输出私钥与完整令牌（只记 jti 前 8 位）。
- 不提供任何"导出私钥"接口；迁移场景用全配置加密备份另行处理（后续演进，里程碑归属 W6 后专项——《方案》13 章已落定，v2.0 采纳 F-S4-04）。

### 13.2 防重放窗口结构 [W2]

per-jti 维护：`NonceWindow { bitmap: [u64; 64]（4096 位环形）, base: u64, last_ts: u64 }`；nonce 单调递增，落在 `[base, base+4096)` 内按位查重；越过窗口即整体前移（旧 nonce 不可再出现）。jti 窗口进 LRU（容量 1024）；**淘汰与水位保留（v1.1 修订）**：淘汰窗口时必须把 `(jti, base)` 水位写入常驻侧表（约 48 B/条），该 jti 再次到来时先以水位恢复——任何 ≤ base 的 nonce 一律 AUTH-006，杜绝"淘汰仍有效令牌的窗口"造成的重放缝隙；侧表条目仅在该令牌已过期/已撤销/gen 轮换（管线第 4~6 步必然拒绝）后清理。时间约束 `|now - ts| ≤ 120s`（《方案》8.2 的 120 秒窗）。

### 13.3 路径沙箱算法 [W5]

```rust
fn sandbox_join(root: &Path, req: &Path) -> Result<PathBuf> {
    let abs = if req.is_absolute() { req.to_path_buf() } else { root.join(req) };
    let real = abs.canonicalize()?;                    // 解析 .. 与符号链接
    if !real.starts_with(root.canonicalize()?) { return Err(FS-002); }  // 前缀断言
    Ok(real)                                           // 后续 openat 逐段 + O_NOFOLLOW
}
```

写场景以 `openat` 逐段打开 + `O_NOFOLLOW`（Windows 用 `FILE_FLAG_OPEN_REPARSE_POINT` 语义），缩小符号链接竞态窗口（T-3 残余风险的工程缓解）。

### 13.4 ACL 匹配算法（httpapi / mqtt）[W5]

- **httpapi 路径模板**：按 `/` 分段；`*` 仅匹配单段且仅允许出现在模板末段（`**` 一律拒绝签发）；比较精确段大小写敏感；未命中默认拒绝。
- **httpapi 出站地址收敛（v1.1 修订）**：`base` 段位黑名单（`169.254.0.0/16`、`fe80::/10`、`0.0.0.0`/`::`）在签发期校验（POL-001）；域名 `base` 首次解析后锁定 IP 集，转发期解析漂移即 HTTP-003；上游 3xx 一律不跟随、原样返回（用例 TC-U-18/19）。
- **mqtt 主题过滤器**：按 MQTT 4 规范层级匹配（`+` 单层、`#` 仅末层多层）；`allow_pub` 与 `allow_sub` 分别匹配；`$SYS` 等保留前缀默认拒绝。
- 两个 ACL 均在管线第 9 步执行，通配边界有专门用例（15.2 TC-U-08/09）。

### 13.5 剪贴板敏感内容检测规则 [W5]

| 规则 ID | 检测 | 默认动作 |
| --- | --- | --- |
| CLP-R1 | PEM 私钥头 `-----BEGIN .* PRIVATE KEY` | 强制 per-op 确认 |
| CLP-R2 | 密码管理器导出标记（常见头部特征） | 强制确认 |
| CLP-R3 | 信用卡号形态 + Luhn 校验通过 | 强制确认 |
| CLP-R4 | 高熵连续串（≥ 32 字符 base64/hex） | 提示性确认（可关） |
| CLP-R5 | 图片（截屏类） | 按令牌 content_types 限制 |

规则本地实现（正则 + Luhn），内容**不出本机**、不进日志；命中即升级确认或拒发（可配），对应 I-5 缓解。

### 13.6 WASM 插件权限模型 [W6]

```toml
# 插件 manifest.peercap-plugin.toml
name = "modbus-adapter"
version = "0.1.0"
proto = "/peercap/plugin/modbus/1.0.0"
signer = "12D3KooW…"                    # 作者 Ed25519 公钥
min_host_version = "0.1.0"              # v2.0（F-S4-08）：低于即拒绝装载
perms = [
  "forward.tcp:127.0.0.1:1502",         # 仅允许内核代为转发到该资源
  "host.log:info",
]
```

装载检查：签名验证 → signer 白名单（企业可配）→ **min_host_version 校验与吊销名单核对（v2.0 采纳 F-S4-08：宿主维护随版本发布的内置吊销清单 + 可选远程查询点，命中即拒绝装载并审计——已知漏洞插件可被宿主单方面禁用，无需等作者发版）** → perms 展示给 Owner 确认 → 实例化（内存 64 MiB、100ms CPU 片、无时钟无随机）。可用 host 函数五个（6.5），**无文件系统、无直连网络、无密钥访问**；越界调用即终止实例并审计（E-4 缓解）。

### 13.7 威胁 → 实现位置映射（《方案》11.2 STRIDE 全量）[W6 复核]

| 威胁 | 缓解实现位置 |
| --- | --- |
| S-1 仿冒 Owner | 4.1 rendezvous 名单校验；3.1 身份握手 |
| S-2 伪造弹窗 | 11.3 固定通知通道 + PeerId 摘要/任务指纹字段 |
| S-3 伪造 roster | 9.2 验证顺序（签名→gen） |
| S-4 总开关绕过 | 4.1 入站子流必经 admit；13.8 自检断言 |
| T-1 篡改令牌 | 3.3 规范 CBOR 签名覆盖全文 |
| T-2 重放 | 13.2 NonceWindow + 120s 时间窗 |
| T-3 路径穿越 | 13.3 沙箱算法 |
| T-4 篡改 roster | 9.2 room_gen 单调 + 签名 |
| T-5 httpapi 越权 | 13.4 模板匹配 + 默认拒绝 |
| R-1 抵赖 | 10.4 哈希链 + audit verify |
| I-1 中继窥探 | 端到端加密（4.1 Noise）；rendezvous 短租约 |
| I-2 fs 已读内容 | 5.2 边界提示（UI 授予 fs 时明示）+ 配额 + 审计 |
| I-3 tcp 内网探测 | 7.2 默认 127.0.0.1 + IpNet 白名单 |
| I-4 房间令牌外泄 | 5.4 实时 roster 校验（令牌非凭证） |
| I-5 剪贴板敏感 | 13.5 规则 + 方向默认单向 |
| D-1 会话耗尽 | 7.2 max_sessions + 令牌桶 + 每 Peer 并发上限 + 4.5 未认证预算 |
| D-2 relay 耗尽 | 4.1 relay 预留限额 + allowed_peers 准入（v2.0） |
| D-3 弹窗轰炸 | 11.3 审批队列 + 每来源每分钟上限 |
| D-4 udp 反射 | 7.3 仅出站 + 禁广播/多播 |
| E-1 串口工控风险 | 7.5 per-op 写确认 + 只读镜像 |
| E-2 转授权 | 5.2 第 3 步 sub 绑定 |
| E-3 残留路由 | 9.5 room_gen 轮换 |
| E-4 恶意插件 | 13.6 沙箱 + deny-by-default host 函数 |
| SC-1 供应链 | CI 门禁 cargo-deny/audit（15.1） |

新增条目（编号延续《方案》）：

| 编号 | 类别 | 威胁 | 缓解 | 残余风险 |
| --- | --- | --- | --- | --- |
| T-6 | 篡改 | 系统时钟回拨绕过时间窗 | 5.2 第 4 步偏差 >120s 拒绝；单调时钟校验启动后回拨并告警 | 长期静默回拨（NTP 告警缓解） |
| I-6 | 信息泄露 | 本机剪贴板管理器缓存已同步内容 | 文档明示风险；同步前提示"将写入对端剪贴板历史" | 对端本机缓存不可控 |
| S-5 | 仿冒 | 伪造插件签名 | 13.6 signer 白名单 + 签名验证 | 私钥泄露（常规密钥轮换） |
| D-5 | 拒绝服务 | clip 高频同步刷屏 | 7.10 去抖 60s + max_ops_per_day | 低 |

> 基座侧威胁面（FB-*：仿冒建连、中继窥探、mDNS 元数据、未认证洪水、relay 借道、udp 反射、HttpGw SSRF、TUN 残留等）的建模与缓解见《PeerFabric》7.3，与上表共同构成全盘威胁视图（v2.0）。

### 13.8 启动自检清单（顺序执行，任一失败拒绝对外监听）[W2→W6]

1. `switch_state` 非空且 L0 状态读取成功（panic 状态保持语义）；
2. 身份密钥可解封、文件权限 ≤ 0600；
3. SQLite 迁移到最新版本；
4. 协议注册表只读且无重名；
5. ExposureManager 内建条目全部 `enabled=false` 校验（首启）；
6. 插件白名单签名全部有效；
7. TUN 特性权限检查与残留接口清理——检测并卸载本进程残留的 `fabric-tun-*` 接口与路由表项（按命名约定识别，仅清理属主为本机的；v2.0 采纳 F-S3-07，仅在启用时）；
8. 时钟偏差检查（与 rendezvous 服务器差 >5min 告警）。

---

## 14. 可观测性与配置

### 14.1 日志规范 [W1→W6]

- target 命名：`peercap::net::swarm`、`peercap::policy`、`peercap::channel::print`、`peercap::room`、`peercap::ipc`、`peercap::storage`。
- 级别语义：ERROR=功能受损（含建议动作）、WARN=降级/重试、INFO=关键业务事件（授权/撤销/开关/会话）、DEBUG=协议细节（默认关）。
- 输出：tracing JSON 滚动（按天 + 50MB，保留 14 天）；脱敏见 13.1。
- relay 快照：连接数/转发字节每 60s 一条 INFO JSON。

### 14.2 指标清单（`peercap metrics --json`）[W6]

| 指标 | 类型 | 说明 |
| --- | --- | --- |
| peers_connected | gauge | 活跃连接数 |
| sessions_active | gauge（按 cap 维度） | 活跃会话 |
| ops_total{op,decision} | counter | 管线裁决计数（Allow/Deny 分列） |
| bytes_tx / bytes_rx{cap} | counter | 数据面流量 |
| confirm_latency_seconds | histogram | 弹窗到确认时长 |
| quota_denies_total | counter | QUO-001 次数 |
| panic_closed_total | counter | 历次紧急切断关闭会话数 |
| relay_fallback_sessions | gauge | 当前中继会话数 |

### 14.3 配置文件（TOML 示例，键名与附录D 一致）[W2 起]

```toml
[identity]
profile = "workstation-1"

[listen]
quic_port = 4001
tcp_port  = 4001          # 0 = 关闭 TCP 传输

[discovery]
mdns = true
rendezvous = ["wss://rvz.example.internal:443"]
namespace = "peercap-team-x"
dht = false               # 默认关闭

[relay]
reserve_ttl_secs = 7200
max_bandwidth_kbps_per_peer = 4096

[room]
max_members = 32
heartbeat_secs = 10
tun_enabled = false       # 实验特性

[limits]
default_token_ttl_secs = 86400
max_token_ttl_secs = 2592000
confirm_timeout_secs = 60
idle_session_timeout_secs = 300

[clip]
enable_watcher = true
poll_ms = 500

[log]
level = "info"
dir = "auto"              # 平台数据目录
[storage]
path = "auto"
audit_retention_days = 180
```

### 14.4 输出示例 [W2]

`peercap status --json`（节选）：

```json
{ "version": "0.1.0", "peer_id": "12D3KooW…", "uptime_s": 3600,
  "peers": [ { "peer": "12D3KooWAb…", "state": "Authorized", "via": "direct" } ],
  "channels": { "print": { "sessions": 1 }, "clip": { "sessions": 0 } },
  "switch": { "L0": true, "L1": { "dev-team-01": true }, "L2_off": 0, "L3_excl": 0 } }
```

---

## 15. 测试设计

### 15.1 分层与工具 [全程]

| 层 | 工具 | 环境 | 里程碑 |
| --- | --- | --- | --- |
| 单元 | cargo test + proptest（CBOR/令牌） | 纯内存 | 全程 |
| 集成 | 两节点 test harness（内存 swarm） | docker compose：node-a、node-b、cups 官方容器、mosquitto、httpbin、relay | W3 起 |
| 网络矩阵 | netem（丢包/限速）、NAT 组合脚本 | full-cone/受限/对称 × 双方 | W1、W4 |
| 混沌 | 随机断网 30s、QUIC 迁移（切网卡）、relay 宕机 | harness 注入 | W4→W6 |
| 安全 | cargo-fuzz（Frame/Envelope/路径解析）、路径穿越用例集、重放用例集 | CI 每夜 | W6 |
| 性能 | 回环吞吐、打印端到端时延、panic 时延 | 基线记录入库 | W4→W6 |

### 15.2 单元测试用例（节选编号，全量在用例库维护）[W2→W6]

| 编号 | 模块 | 用例 | 预期 |
| --- | --- | --- | --- |
| TC-U-01 | token | 规范 CBOR 确定性（同对象千次编码字节一致） | 一致 |
| TC-U-02 | token | 令牌 payload 每位翻转 | 验签失败 AUTH-001 |
| TC-U-03 | token | sub 不匹配 / 越窗 / gen 不符 / jti 已撤 | 各自错误码 |
| TC-U-04 | policy | nonce 重放（同 nonce 二次） | AUTH-006 |
| TC-U-05 | quota | 100 并发线程扣同一配额 | 不超限，账实相符 |
| TC-U-06 | quota | 确认拒绝退款 | used 回落 |
| TC-U-07 | fs | 路径穿越 12 变体（../、符号链接、绝对路径、编码绕过…） | 全部 FS-002 |
| TC-U-08 | httpapi | 通配边界（`*` 中段、`**`、大小写） | 签发拒绝或匹配拒绝 |
| TC-U-09 | mqtt | `#` 非末层、`$SYS` | 拒绝 |
| TC-U-10 | clip | 敏感规则 R1~R5 命中 | 强制确认/拒发 |
| TC-U-11 | switch | panic 后重启 | 仍为 off |
| TC-U-12 | audit | 哈希链篡改一条 | verify 失败 STO-003 |
| TC-U-13 | room | roster 分叉（同 gen 不同内容） | 拒收 + 告警 |
| TC-U-14 | room | room_gen 轮换后旧成员 | AUTH/ROOM 拒绝 |
| TC-U-15 | envelope | 3 次协议违规 | 断连 + 审计 |
| TC-U-16 | revoke | per-subject gen：撤销 A 后 B 的令牌照常通过管线；A 的旧令牌 AUTH-004 | 互不误伤 |
| TC-U-17 | policy | 构造 >1024 活跃 jti 触发窗口淘汰，以新 ts 复用已见 nonce | AUTH-006（水位保留，无重放缝隙） |
| TC-U-18 | httpapi | base 签发校验：169.254.169.254、fe80::1、0.0.0.0 | POL-001 签发拒绝 |
| TC-U-19 | httpapi | 域名 base 解析漂移到内网；上游 30x | HTTP-003 拒绝转发 / 3xx 原样返回不跟随 |
| TC-U-20 | net | 未认证流量预算：新连接发送 >64 KiB 或 >8 帧未验签信封 | 超限断连 + NET-003 审计（4.5） |
| TC-U-21 | room/tun | TUN 稳定 IP：成员退出/加入后其余成员虚拟 IP 不变；进程 kill 后重启残留接口被清理 | IP 不漂移；自检清理生效（9.6） |
| TC-U-22 | relay | allowed_peers 名单外 PeerId 请求中继预留 | 预留被拒（4.1） |
| TC-U-23 | room | 构造 roster 分叉（同 gen 不同内容）连续 4 次 | 计数 >3 升级告警 + 请求房主重签（9.2） |
| TC-U-24 | ipc | UDS/Named Pipe 适配实证五项：100 并发、订阅 ≤50ms、4 MiB 导出往返、重连 2s + StateResync、fuzz 1h | 五项全达锁定主路径；任一不达切备选帧循环（11.1） |
| TC-U-25 | ci | 共享契约双仓一致性：故意构造一侧帧常量/协议名/错误码段位漂移后构建 | CI diff 构建失败（附录F.7），N-1 同步漂移被强制拦截 |
| TC-U-26 | usb | 复合设备（多 interface）不同接口分别授权不同对端并行会话；同接口第二会话；重启后 busy 标记保守互斥 | 不同接口并行 Allow；同接口 USB-001 拒；恢复期整设备保守拒（7.6/10.1，v2.2） |
| TC-U-27 | room/tun | 成员移除触发全体 tun 密钥轮换：旧密钥解密新流量失败、新 roster 收敛 | 被移除者不可解密；全员新密钥就绪（9.6，v2.2） |
| TC-U-28 | policy | confirm 票据：人工拒绝/超时 → 退款；票据无效/重复 resolve | 拒绝/超时 Deny(POL-010)；票据无效/已决 Deny(POL-011)，两码语义区分（5.5/11.2/附录B，v2.2） |

### 15.3 E2E 场景矩阵（场景 × 平台 × 预期，节选）[W3→W6]

| 场景 | Windows↔Linux | macOS 参入 | Android 参入 |
| --- | --- | --- | --- |
| 打印共享（per-job） | 全流程 | 同左 | 触发打印 |
| 端口隧道吞吐 ≥ 200Mbps | 是 | 是 | 不适用 |
| 串口 socat 对透传 | 是 | 是 | 仅消费 |
| fs 断点续传 | 是 | 是 | 只读 |
| httpapi 智能设备 ACL | 是 | 是 | 是 |
| 剪贴板 push/敏感确认 | 是 | 是 | 仅文本 |
| 房间 4 台打印自动可用 | 是 | 是 | 是 |
| panic 300ms 全关且重启仍关 | 是 | 是 | 是 |

> v2.0（F-S3-08）：剪贴板行在 Linux 侧分 X11 / Wayland 两列环境执行——Wayland 列预期为"仅文本降级路径通过 + 图像类被标注降级"，不要求全量通过（7.10）。

### 15.4 性能基线 [W4→W6]

tcp 回环 ≥ 1Gbps、跨机 ≥ 200Mbps；打印端到端（不含人工确认）< 3s；panic < 300ms；peercapd 常态内存（未启用插件）< 80 MiB，每启用一个 WASM 插件实例预算 +64 MiB（13.6 限额，启用 k 个插件时上限 80 + 64k MiB——v2.0 修订，消除与插件限额的口径冲突）；roster 广播收敛 < 5s（8 节点）。

---

## 16. 里程碑标识体系与映射

### 16.1 里程碑标识体系与分级依据

全文设计与《方案》第 13 章 W1~W6 里程碑对齐，并在标题与关键表格中以 **[W#]** 标识。标识规则：

| 标记 | 含义 |
| --- | --- |
| [W2] | 该设计在 W2 交付 |
| [W2→W4] | 分期交付：W2 交付最小集（闸门/骨架），W4 补齐完整语义 |
| [W5·实验] | 实验特性，默认关闭，随周交付但不作验收承诺 |
| [W5·可收缩] | 《方案》收缩版（4 周）的裁剪项 |
| [全程] | 持续演进项（测试、日志、用例扩充），随各周能力同步推进 |

**分级依据（四因素）**——里程碑先后由"能力的基础性与通用性"决定，具体度量：

| 因素 | 度量 | 作用 |
| --- | --- | --- |
| 被依赖度 | 有多少上层能力以其为存在前提 | 越被依赖越早：底层（身份/网络/存储）→ 授权 → 通道 → 生态 |
| 场景通用性 | 覆盖的协议/设备/场景广度 | 越通用越早：字节流原语（tcp）早于专用设备（usb）；标准协议（IPP）早于厂商私有（插件） |
| 安全语义前置 | 是否引入新的暴露面 | 能力开放之前，其闸门与切断语义必须先行或同批（总开关最小闸门 W2、完整语义 W4 随通用通道到位） |
| 实现复杂度 | 协议解析/平台差异/互斥语义 | 复杂度高者后置或列为可收缩项（fs 续传、usb 互斥、TUN、插件） |

**能力分层 → 里程碑主分配表**（细粒度标识同时见各节标题）：

| 层 | 模块/能力 | 里程碑 | 分级依据 |
| --- | --- | --- | --- |
| 底层 | 身份与密钥、Swarm/发现/打洞/中继、连接状态机、事件总线、存储底座 | W1 | 被依赖度最高，一切能力的前提 |
| 核心 | 授权管线 12 步、令牌、策略、配额、撤销、审计、IPC 控制面 | W2 | 全部通道的准入与控制权语义（G1/G6） |
| 核心 | 总开关最小闸门（登记检查 + 默认全关 + 首启引导） | W2 | D-7：任何开放动作前闸门必须存在 |
| 核心 | 房间（roster/邀请/room_gen/心跳） | W2 | G7 组网需求；完全复用授权管线，无新增裁决路径（D-6） |
| 核心 | ChannelHandler 框架、注册表、帧格式 | W2→W3 | D-2：框架先行，随首个通道（print）定稿 |
| 通用通道 | print | W3 | 原始需求核心场景；IPP 为标准协议，通用性最高 |
| 通用通道 | tcp / udp / uds | W4 | 字节流/数据报原语，覆盖协议面最广 |
| 核心 | 总开关完整语义（L0~L3、panic 300ms、暴露面清单） | W4 | 通用通道使暴露面放大，切断语义须同批到位 |
| 扩展通道 | serial | W4 | 设备类首例，socat 虚拟对可测，风险可控 |
| 扩展通道 | fs / clip | W5 | 基础能力强，但沙箱续传与敏感内容细则（13.3/13.5）就绪在后 |
| 协议网关 | httpapi / mqtt | W5 | 智能设备开放接口（G5 协议感知层）；依赖 ACL 细则（13.4） |
| 扩展通道 | usb | W5·可收缩 | 平台差异与互斥复杂度最高，收缩版首裁 |
| 扩展通道 | notify | W5·轻量 | 低依赖低风险，随扩展批顺带 |
| 生态 | uniffi/Android 控制面 | W5 | 平台生态扩展，置于核心稳定之后 |
| 生态 | WASM 插件框架 | W6 | 第三方生态，沙箱与供应链成熟度要求最高 |
| 实验 | TUN L3 云网 | W5·实验 | 权限门槛高（管理员/VpnService），默认关闭 |
| 加固 | 打洞联调、fuzz、哈希链加固、打包发布、STRIDE 复核 | W6 | 收尾加固与发布门禁 |

**交付归属（v2.0，见 1.5）**：表中"底层"行的连接域组件（Swarm/发现/打洞/中继/连接状态机）由基座 fabric-node 交付（M1）；"通用通道" tcp/udp/uds 与"扩展通道" serial 的传输机制由 fabric-convert 交付（M2）；httpapi/mqtt 网关机制与块流载体为 M3；TUN 数据面为 fabric-tun（M3）。本表里程碑编号不变，两项目按《PeerFabric》M1~M4 与本表并行推进（《方案》13 章交付归属列）。

与《方案》收缩版（4 周）的对应：裁剪 [W5·可收缩]（usb）、[W5·实验]（TUN）、[W6 生态]（插件、Android）后，保留底层能力、授权、房间、print/tcp 通道与总开关，范围即 W1~W4 合并 W5 的 fs/clip/httpapi（基座相应裁剪至 M1 + M2，转换器仅 TcpForward）。

### 16.2 《方案》13 章路线 → 本文落点

按章聚合的映射如下；细粒度标识以 16.1 主分配表与各节标题 [W#] 为准。

| 周 | 目标 | 详细设计落点 | 关键测试 |
| --- | --- | --- | --- |
| W1 | 骨架与连通 | 2.3 任务模型、4.1 Swarm、4.3 发现 | W1 验收：跨 NAT echo |
| W2 | 授权闭环 + 房间 | 5.1~5.4、10.1 DDL、9.2/9.3 roster/邀请 | 撤销 10s 生效、房间自动可用 |
| W3 | 打印通道 | 7.1、12.1 | ipp-server 对拍、超时默认拒 |
| W4 | 通用转发 + 总开关 | 7.2~7.5、8.1~8.3、6.4 帧 | 吞吐、panic 300ms |
| W5 | fs/clip + 网关 + Android + TUN | 7.7/7.10/7.8/7.9、11.6、9.6 | 续传、ACL、虚拟 IP 互通 |
| W6 | 加固与发布 | 13.7/13.8、6.5 插件、14 章可观测 | fuzz、三平台安装包 |

### 16.3 《方案》14 章风险 → 设计对策

| 风险 | 本文对策位置 |
| --- | --- |
| Android 保活 | 4.2 空闲超时 + 心跳参数可调（W5 实测定版） |
| 对称 NAT 打洞率 | 4.4 常驻中继模式 + 带宽预算 |
| IPP 兼容性 | 7.1 属性映射表 + W3 真机矩阵 |
| USB 独占 | 7.6 互斥 + 默认排除存储类 |
| 许可证合规 | 15.1 CI 门禁（cargo-deny 报告入库） |
| nusb Android | 11.6 接口子集预留降级路径 |
| gossip 开销 | 9.4 32 台上限 + 选边策略 |
| TUN 权限 | 9.6 实验特性开关 |
| 插件生态 | 13.6 白名单 + 权限确认 |
| 剪贴板误用 | 13.5 默认单向 + 低上限 + DLP 后续演进 |
| 一人多设备体验（方案风险 11） | 3.3 演进预留：Subject::Group 设计草案，组世代复用 per-subject；W6 后评估立项 |
| 基座 semver 承诺（方案风险 12） | 附录F.6/F.7 共享契约 CI 双仓校验 + 迁移计划收敛双份定义 |

---

## 附录A 协议名总表

命名规则：`/peercap/<cap>/<semver>`（内核保留前缀）；插件强制 `/peercap/plugin/<name>/<semver>`。版本协商取双方共同最高版本。

| 协议名 | 模式 | 用途 | 本文出处 | 里程碑 |
| --- | --- | --- | --- | --- |
| /peercap/ctrl/1.0.0 | request-response | 撤销通知、配额查询、心跳 | 5.3 | W2 |
| /peercap/auth/1.0.0 | request-response | 能力摘要查询、AuthRequest/Grant | 12.1 | W2 |
| /peercap/print/1.0.0 | 流式 | 打印提交与状态回流 | 7.1 | W3 |
| /peercap/tcp/1.0.0 | 双向子流 | 端口转发 | 7.2 | W4 |
| /peercap/udp/1.0.0 | 数据报子流 | UDP 会话化转发 | 7.3 | W4 |
| /peercap/uds/1.0.0 | 双向子流 | Unix socket 转发 | 7.4 | W4 |
| /peercap/serial/1.0.0 | 双向子流 | 串口透传 | 7.5 | W4 |
| /peercap/usb/1.0.0 | 双向子流 | USB 控制/批量传输 | 7.6 | W5 |
| /peercap/fs/1.0.0 | request-response + 子流 | 目录与文件 | 7.7 | W5 |
| /peercap/httpapi/1.0.0 | request-response | HTTP API 网关 | 7.8 | W5 |
| /peercap/mqtt/1.0.0 | 双向子流 | MQTT 主题 ACL 代理 | 7.9 | W5 |
| /peercap/clip/1.0.0 | request-response | 剪贴板同步 | 7.10 | W5 |
| /peercap/notify/1.0.0 | request-response | 通知推送 | 7.11 | W5 |
| /peercap/room/1.0.0 | request-response | 房间控制 | 9.1~9.5 | W2 |
| /peercap/roster/1.0.0 | gossipsub | roster 广播 | 9.2 | W2 |
| /peercap/plugin/<name>/1.0.0 | 插件声明 | 第三方协议 | 6.5 | W6 |

> 协议归属（v2.0，见 1.5）：tcp / udp / uds / serial / usb / httpapi / mqtt 七个传输转换协议的线上格式由基座项目 PeerFabric 维护（《PeerFabric》附录B，前缀沿用 /peercap/ 保持线上兼容）；其余业务协议归本系统。命名规则与版本协商两文档一致，CI 双向校验（附录F.6）。

## 附录B 错误码总表

| 段 | 范围 | 含义（节选） |
| --- | --- | --- |
| AUTH | 001~010 | 001 验签失败、002 主体不匹配、003 时间窗外、004 世代不符、005 已撤销、006 重放、007 时钟偏差 |
| POL | 001~020 | 001 描述符非法、002 超出规则上限、010 需确认被拒/超时、011 确认票据无效或已决（v2.2，F-S3-12）、020 成员排除 |
| QUO | 001~005 | 001 配额耗尽、002 扣减事务冲突 |
| SWT | 001~003 | 001 总开关关闭、002 能力未登记/未开放、003 开关操作无效 |
| CHN | 001~020 | 001 信封解码失败、010 op 不允许、011 资源越界、020 协议重名 |
| PRN/TP/UDP/UDS/SER/USB/FS/HTTP/MQTT/CLP/NTF | 各 001~ | 各通道业务错误（见第 7 章各节） |
| NET | 001~010 | 001 不可达、002 握手失败、003 协议违规断连、004 relay 预留失败 |
| ROOM | 001~006 | 001 已存在、002 邀请过期、003 非候选人、004 邀请已用、005 无权审批、006 无权移除 |
| IPC | 001~003 | 001 方法不存在、002 参数非法、003 调用方无权 |
| STO | 001~003 | 001 导出失败、002 迁移失败、003 链校验失败 |

各通道业务错误码（PRN/TP/UDP/UDS/SER/USB/FS/HTTP/MQTT/CLP/NTF）的交付里程碑随对应通道，见第 7 章各节标题标识与 16.1 主分配表。

## 附录C Envelope op 总表

`Envelope { ver, token_id, nonce, ts, op, payload }`（CBOR，防重放见 13.2）。op 清单：

| 通道 | op |
| --- | --- |
| auth | auth.caps.query、auth.request、auth.grant |
| ctrl | ctrl.revoke、ctrl.quota.query、ctrl.ping、ctrl.audit.anchor（10.4 锚点外发，v2.0） |
| print | print.submit、print.status、print.cancel |
| tcp | tcp.open、tcp.close |
| udp | udp.bind、udp.datagram |
| uds | uds.open、uds.close |
| serial | serial.open、serial.data、serial.close |
| usb | usb.ctrl、usb.bulk |
| fs | fs.browse、fs.read、fs.write、fs.mkdir、fs.rm、fs.stat |
| httpapi | http.request |
| mqtt | mqtt.connect、mqtt.publish、mqtt.subscribe |
| clip | clip.push、clip.pull |
| notify | notify.send |
| room | room.create、room.join、room.approve、room.leave、room.kick、room.roster.ack、room.roster.resync（9.2 分叉兜底，v2.2）、room.rekey（9.6 TUN 重密钥，v2.2）、room.hb |
| plugin | plugin.<自定义 op>（须以 `plugin.` 前缀，ACL 经插件声明） |

## 附录D 配置项总表（与 14.3 键名一致）

| 键 | 类型 | 默认 | 说明 |
| --- | --- | --- | --- |
| identity.profile | string | 主机名 | keyring 与数据目录后缀 |
| listen.quic_port / tcp_port | u16 | 4001 / 4001 | 0 关闭 |
| discovery.mdns | bool | true | L1 发现 |
| discovery.rendezvous | list | 空 | L2 登记点地址 |
| discovery.namespace | string | peercap-team-default | 命名空间隔离 |
| discovery.dht | bool | false | L3 公网引导 |
| relay.* | — | 见 14.3 | 中继预留与限额 |
| room.max_members | u32 | 32 | 规模上限 |
| room.heartbeat_secs | u32 | 10 | 心跳周期 |
| room.tun_enabled | bool | false | 实验特性 |
| limits.default_token_ttl_secs | u64 | 86400 | 签发默认时长 |
| limits.max_token_ttl_secs | u64 | 2592000 | 签发上限 30d |
| limits.confirm_timeout_secs | u64 | 60 | 弹窗超时 |
| limits.idle_session_timeout_secs | u64 | 300 | 空闲断开 |
| limits.max_clock_skew_secs | u64 | 120 | 管线第 4 步时钟偏差上限（5.2，v2.0；不建议 >300） |
| clip.enable_watcher / poll_ms | bool/u32 | true/500 | 剪贴板监听 |
| log.level / dir | string | info/auto | 日志 |
| storage.path / audit_retention_days | string/u32 | auto/180 | 存储 |

## 附录E 术语补充表

| 术语 | 含义 |
| --- | --- |
| Envelope | 所有业务报文的 CBOR 信封（ver/token_id/nonce/ts/op/payload） |
| op | 信封内的操作名，`<模块>.<动作>` 命名 |
| Decision | 策略引擎裁决结果：Allow / Deny / PendingConfirm |
| ExposureEntry | 暴露面管理器的登记条目（协议、资源、开放对象、开关） |
| SessionCtx | 通道会话上下文（令牌、限额、开关句柄、审计句柄） |
| Frame | 子流统一帧格式（len/kind/flags/payload） |
| tunnel 镜像 | tcp 通道消费端在本机打开的"远程端口镜像"监听 |
| NonceWindow | per-jti 环形位图防重放结构 |
| roster 分叉仲裁 | 同 room_gen 不同内容的 roster 拒收并告警，取更高 gen |
| 审批队列 | 弹窗合并与限流的待确认队列（防疲劳攻击） |
| host 函数 | WASM 插件可调用的受限宿主函数（仅五个，13.6） |
| StateResync | EventBus 滞后后的全量刷新提示事件 |

## 附录F 基座平台接口契约（PeerFabric）

> 权威文档：《端间通信协议转换共享基座平台开发方案（PeerFabric）》第 8 章。本附录摘录本系统的消费面（1.5）。

### F.1 crate 与版本策略 [W1]

| crate | 内容 | 依赖方式 | 里程碑 |
| --- | --- | --- | --- |
| fabric-node | Swarm / 发现 / 打洞 / 中继 / 连接与子流管理 / 连接状态机 / 事件流 | git 依赖锁定 rev；M4 起提供 semver 兼容承诺 | M1 |
| fabric-convert | 统一帧 / 背压 / 违规治理 / 未认证预算 / Converter + 注册表 / 八类转换器 / 镜像监听 | 同上 | M1 骨架→M3 全量 |
| fabric-tun | TunIp L3 数据面（实验，feature 门控） | 同上 | M3 |
| fabric（facade） | 重导出常用类型 | 同上 | M1 |

破坏性变更须提前一个里程碑通告并双版本并行一个周期（R5）；基座侧变更须经本仓库回归（第 15 章对应用例）后合入。

### F.2 fabric-node 公开 API（签名级）

```rust
pub struct FabricNode { /* Swarm 句柄，全基座唯一持有者 */ }
impl FabricNode {
    pub fn new(cfg: NodeConfig) -> Result<(Self, EventStream)>;
    pub async fn dial(&self, peer: &PeerId) -> Result<()>;
    pub async fn open_stream(&self, peer: &PeerId, proto: &str) -> Result<StreamRef>;
    pub fn set_idle_timeout(&self, secs: u64);
    pub fn local_peer_id(&self) -> &PeerId;
}
// EventStream 变体：PeerConnected / PeerDisconnected / StreamInbound(proto, StreamRef) /
//                   Violation(peer, kind, count) / AddressChanged（触发 rendezvous 重注册）
```

本系统 SwarmActor（2.1）即 FabricNode 的事件泵；未认证流量预算（4.5）与空闲超时（4.1）由 fabric-node 内置执行，无需上层参与。

### F.3 fabric-convert 公开 API（Gate 挂钩与转换器）

```rust
#[async_trait]
pub trait Converter: Send + Sync + 'static {   // 基座版，无 Capability 语义
    fn proto(&self) -> &'static str;
    fn describe(&self, cfg: &ConverterConfig) -> Result<ResourceSummary>;
    async fn open(&self, ctx: BaseSessionCtx, stream: StreamRef) -> Result<()>;
    fn abort(&self, session_id: &str);
}
pub trait Gate: Send + Sync + 'static {        // 本系统 PolicyEngine 实现之
    fn admit(&self, req: &StreamRequest) -> GateDecision;   // Allow | Deny(reason) | Pending(ticket)
}
pub struct BaseSessionCtx {
    pub peer: PeerId, pub proto: &'static str,
    pub limits: Limits,                        // 本系统按 Capability 实例化后注入
    pub gate: GateHandle,                      // 会话内周期复核（撤销/开关语义挂接点）
    pub events: EventSink,                     // 会话开/关/字节数上抛 → 本系统审计数据源
}
pub struct Registry { /* 转换器注册表 */ }
impl Registry {
    pub fn register(&mut self, c: Box<dyn Converter>) -> Result<(), FabricError>;   // 重名拒绝
    pub fn spawn_tunnel_acceptor(&self, listen: SocketAddr, target: TargetSpec) -> Result<TunnelId>;
}
```

本系统 peercap-channels 的 ChannelHandler（6.1）在 Converter 之上叠加 Capability / op 集 / ACL 模板（管线第 8/9 步）；SessionCtx 的 audit 句柄即 EventSink 的消费端；PolicyEngine 是 Gate 的唯一实现（策略引擎仍是唯一裁决点，D-3 不因拆分而弱化）。

**Pending 语义映射（v2.2，闭环 F-S4-13）**：本系统侧 `GateDecision::Pending(ticket)` 的唯一产生点是管线第 11 步 confirm=per-job/per-op 的人工裁决等待（5.5 图节点 7）——请求挂起、票据入内存表、60s 守护计时；人工拒绝或超时 → `Deny(POL-010)`（需确认被拒/超时，拒绝退款），票据无效或重复 resolve → `Deny(POL-011)`（11.2，附录B）；基座侧"Gate 周期复核"即票据超时守护的挂钩点。除逐单确认外的一切路径不产生 Pending。

### F.4 fabric-tun 公开 API

```rust
pub struct TunMesh { /* TUN + boringtun */ }
impl TunMesh {
    /// 密钥与成员集合由本系统（房间子系统）注入，基座不持有成员语义。
    /// 注入物形态（v2.2，闭环 F-S3-16）：local_key = 本端 X25519 私钥；
    /// members = (PeerId, 该成员 tun_pubkey) 公钥表（由 roster 派生，9.2/9.6）
    pub fn new(local_key: &[u8; 32], mesh_id: &str, cidr: &str,
               members: &[(PeerId, PublicKey)]) -> Result<Self>;
    pub fn stable_ip(mesh_id: &str, peer: &PeerId) -> Ipv4Addr;   // 9.6 稳定分配算法
    pub fn teardown(self);                                        // 含路由清理（残留治理）
}
```

### F.5 章节归属明细

| 本文章节 | 基座交付内容 | 备注 |
| --- | --- | --- |
| 4.1~4.5 | fabric-node 全部连接域机制 | 4.6 能力通告门控为本系统叠加 |
| 2.3 swarm_actor / tunnel_acceptor / relay_reconnect 任务 | 基座任务（装配引入） | 事件经 EventSink 上抛 |
| 6.4（帧与背压） | 帧格式权威定义（《PeerFabric》附录B） | 双向同步（F.6） |
| 7.2~7.9 各通道"机制"段 | 对应转换器（TcpForward / UdpSession / UdsForward / SerialTap / UsbTap / HttpGw / MqttGw / BlockStream） | 本系统定义约束参数与 ACL 模板 |
| 9.6（TUN 数据面） | fabric-tun | 密钥派生 / 成员策略 / room_gen 为本系统 |

### F.6 同步约束

帧格式、七个基座协议名（tcp/udp/uds/serial/usb/httpapi/mqtt）、连接域默认参数与错误码段位（TP-/UDP-/UDS-/SER-/USB-/HTTP-/MQTT-/NET-）为两项目共享契约：**双向同步、CI 校验一致（差异即构建失败）**；基座侧变更须经本系统第 15 章对应用例回归后合入。《详细设计》第 4/6/7/9 章中基座机制部分自 M1 启动起迁移至基座仓库 docs/ 维护（迁移映射见《PeerFabric》附录C，执行计划见 F.7），本文保留消费视角与叠加语义。

### F.7 基座机制迁移执行计划（v2.1，评审观察项 N-1 落实）

F.6 声明"基座机制部分自 M1 启动起迁移至基座仓库"，本节把该声明落为可执行、可验收的计划，回应评审"双文档同步成本"扣分：

**迁移清单（随 M1~M3 分批完成，各批与基座对应里程碑同周验收）**：

| 批次 | 本文章节（双份定义部分） | 迁移目标 | 迁移后本文形态 |
| --- | --- | --- | --- |
| M1 | 4.1~4.5 连接域机制（发现/打洞/中继/连接管理/编码） | 《PeerFabric》第 4 章 + docs/conn.md | 保留消费视角（参数引用 + 4.6 能力通告门控叠加语义） |
| M2 | 6.4 帧与背压；7.2~7.5 机制段（tcp/udp/uds/serial） | 《PeerFabric》附录B + docs/converters.md | 保留 ACL 模板与约束参数 |
| M3 | 7.6~7.9 机制段（usb/httpapi/mqtt/块流）；9.6 TUN 数据面 | docs/converters.md + docs/tun.md | 保留密钥派生/成员策略/room_gen 语义 |

**完成判定（M1 迁移完成的可验收标准，三项缺一不可）**：

1. 共享契约（帧魔数与版本、七个基座协议名、错误码段位）改为**单一事实源**：常量清单文件存基座仓库，两仓 CI 以 vendor 同步方式引用同一文件，人工双份维护面归零；
2. 本详设对应小节完成"机制段 → 消费视角引用"改写（上表右列），不再出现双份机制定义；
3. TC-U-25 进 CI：故意构造单侧漂移必须构建失败（反向验证校验真实生效）。

**同步成本控制**：迁移完成前（当前 → M1 启动）的双份定义期间，任何帧常量/参数变更必须先改《PeerFabric》再由 CI 反向校验本详设（单向流转，禁止本详设先行）；迁移完成后漂移面由 CI 强制收敛，不再依赖人工纪律。N-1 的残余风险仅剩"迁移未完成窗口期"，且该窗口有明确终点（M1 验收）。
