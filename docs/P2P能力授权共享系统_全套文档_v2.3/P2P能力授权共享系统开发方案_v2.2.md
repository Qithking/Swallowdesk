# P2P 能力授权共享系统开发方案（PeerCap）

> 版本 v2.2 ｜ 日期：2026-11-16 ｜ 交付形式：Markdown（内嵌 Mermaid 图）
> v2.2 修订记录（第三轮复审闭环 A-7~A-11，与《详细设计》v2.2、《PeerFabric》v1.1 同步）：① 8.1 协议族表补列 usb 行（F-S3-11，与《详细设计》附录A/《PeerFabric》附录B 对齐，消除总表独缺）；② 10.2 鉴权伪代码撤销检查改为 per-subject 世代取值 `current_gen(&tok.sub)`，消除全局单值口径残留（F-S3-14，与 7.2/7.4 及《详细设计》5.1~5.3 一致，避免照伪代码实现出"撤销一人、全员失效"）；③ 6.5 开放判定链图将登记检查前置为第 2 步（先于 L1 房间开关），与 10.6 伪代码及《详细设计》5.5/4.1 口径统一（F-S4-10）；④ 8.6 分块单位统一为 256 KiB（F-S4-12，与《详细设计》1.3 二进制单位约定一致）。
> v2.1 修订记录（评审报告 D.4 扣分点定向补强，与《详细设计》v2.1 同步）：① 13 章 W6 后专项增补"设备组主体（Subject::Group）按用户反馈评估立项"（F-S4-02 从登记升级为路线图演进项）；② 14 章风险 11 同步升级为带演进设计指引——指向《详细设计》3.3 演进预留段（组世代复用 per-subject 机制、十二步管线仅两处局部扩展、零特权代码路径）；③ 响应评审可实现性/架构设计/安全设计三维度剩余扣分点的方案侧同步调整，深化内容全部落《详细设计》（11.1 UDS 适配设计级化、附录F.7 基座迁移执行计划）。
> v2.0 修订记录（第二轮复审闭环）：① **项目分解**——端间通信协议转换共享基础能力析出为独立基座项目 PeerFabric（fabric-node / fabric-convert / fabric-tun crate 族），本系统定位为其上的授权语义层，见新增 1.4 与第 9/13 章交付归属；② 闭环 F-S3-09（relay 增加 allowed_peers 准入，4.4/11.2）；③ 采纳 F-S3-08 方案侧口径（6.4 Wayland 差异）、F-S4-02（14 章设备组演进）、F-S4-04（13 章 W6 后专项）；④ 2/3/4/6/8 章增加基座归属标注。
> v1.1 修订记录（依据《设计评审报告》闭环 4 项 S2 与 1 项文档级 S3）：① gen 撤销世代改为 per-subject（7.2/7.4/附录A），撤销某主体不再误伤其他对端；② 1.3/2.4 显式声明 iOS 范围外；③ 8.1 协议族表补列 notify 行。
> 本方案**不采用任何 WebView 系开发结构**，全部端为原生实现；端到端开发架构与所需开源项目清单见第 2 章；支持多节点组建虚拟房间（云网）与房间级自动授权，见第 5 章；一切对外协议经端点总开关统一开放并受安全管控，见第 6 章；项目分解（基座平台 PeerFabric 与本系统）见 1.4。

## 目录

1. 项目概述与目标
2. 技术选型与开源依赖清单（含 WebView 排除说明与备选栈对比）
3. 总体架构（含系统架构图）
4. 节点发现与建连（含建连授权时序图）
5. 组网能力与虚拟房间（云网）（含房间拓扑图与成员生命周期图）
6. 通用开放开关与协议插件体系（含总开关判定链图）
7. 授权模型与能力令牌（含生命周期图）
8. 协议与接口定义（含打印逐单确认时序图）
9. 模块划分与代码目录
10. 关键流程伪代码
11. 安全设计与威胁建模（STRIDE 清单）
12. 测试与部署运维
13. 实施路线（6 周里程碑表）
14. 风险与开放问题
- 附录A 术语表

---

## 1. 项目概述与目标

### 1.1 背景与问题

在企业、工作室与家庭网络中，大量"能力"被固化在单台物理机上：打印机、扫描仪、串口调试口、USB 加密狗、行业专用 TCP 服务端口等。当另一台设备需要使用这些能力时，常见做法要么是物理挪动设备，要么是开放远程桌面甚至直接开放端口，把整台机器暴露给对端——权限要么全有、要么全无，缺少"给一台机器授权使用另一台机器某一项能力，且提供方始终保留完全控制权"的中间形态。

现有集中式方案（云打印、云中转 SaaS、商业远程桌面）存在三个问题：其一，数据必须经过第三方服务器，打印内容、串口报文、文件内容存在泄露面；其二，依赖商业账号体系，断网、停服、审计均不可控；其三，无法按"能力"粒度做精细管控，通常只能整体暴露机器。

本项目要开发一个端到端程序：两台设备建立 P2P 连接后，能力提供方可以将本机的端口、协议（如打印协议）、串口/USB 设备、文件目录等能力，以**细粒度、可撤销、全程加密**的方式授权给对端使用。提供方拥有完全控制权（谁能用、何时用、用多少、是否逐单确认），使用方只获得受限使用权（在授权范围内访问，无法越界，无法带走控制权）。

### 1.2 设计目标

- **G1 控制权与使用权严格分离**：授权即"签发一张可校验的能力令牌"，提供方任意时刻可撤销；使用方的一切访问都实时通过提供方策略引擎校验，不存在"授权后离线绕过提供方"的路径（文件读的边界说明见 7.4）。
- **G2 去中心化**：无强制云账号。局域网内 mDNS 零配置直连；跨网段优先 NAT 打洞；打洞失败回退到**自建的开源中继**（中继只见加密流量，不解密内容）。
- **G3 开源可控**：全链路使用许可证友好的开源组件（MIT / Apache-2.0 优先），代码可审计、可自行编译分发，无闭源黑盒。第 2 章给出完整依赖与许可证清单。
- **G4 纯原生客户端结构**：不使用 Electron/Tauri/WebView2 等 WebView 系技术（详见 2.1）。桌面端为无头守护进程 + 原生托盘/GUI/CLI；Android 为原生 Kotlin UI + FFI 调用同一 Rust 核心。
- **G5 通道体系：内置 + 通用 + 插件**：内置通道覆盖打印（IPP/CUPS）、串口/USB、文件/目录、剪贴板；通用转发通道覆盖任意 TCP/UDP/Unix socket 协议；协议感知网关提供 HTTP API 与 MQTT 的细粒度 ACL；第三方协议经 WASM 插件受控接入（第 6 章）。
- **G6 细粒度授权**：授权 = 主体（PeerId）× 能力（队列/端口/设备/目录）× 时间窗 × 次数/带宽配额 × 确认模式（静默 / 逐单人工确认）。打印类能力默认逐单确认。
- **G7 组网与房间（云网）**：多个节点可组建虚拟房间，形成一片有边界的云网；能力面向房间开放时，房内成员自动获得使用权，成员进出、移除实时生效（第 5 章）。
- **G8 端点总开关**：本机一切可对外的协议与能力都必须经暴露面管理器开放，提供全局一键切断、L0-L3 分层开关与实时暴露面清单（第 6 章）。

### 1.3 非目标

- 不做通用 VPN 或远程桌面（明确划清边界：只开放"能力"，不开放"机器"）。
- 不提供公共商业中继服务；中继节点由使用者自行部署（开源镜像一键部署）。
- 不提供浏览器控制台；如未来需要只读状态页，仅作为独立旁路存在，不承载授权控制面。
- 不负责打印机驱动安装；假定提供方本机已存在可用打印队列（CUPS 队列，或 IPP 直连可达的打印机）。
- 不覆盖 iOS（v1.1 显式声明）：iOS 的本地网络权限模型与后台执行限制与本系统"前台常驻服务 + 本机 IPC"形态不匹配，列为后续演进评估项；如需纳入将另行专项设计与排期。

### 1.4 项目分解：基座平台与上层系统（v2.0）

本系统在工程上分解为**两个独立立项的项目**，在同一总路线（第 13 章）下并行推进：

| 项目 | 代号 | 定位 | 交付物 | 文档 |
| --- | --- | --- | --- | --- |
| 基座项目 | **PeerFabric** | 端间通信协议转换共享基础能力平台：连接、会话、协议转换、资源共享的**机制本体**；授权中立、可独立使用（纯隧道与协议网关工具形态） | fabric-node / fabric-convert / fabric-tun crate 族 + fabric-cli | 《端间通信协议转换共享基座平台开发方案（PeerFabric）》v1.0 |
| 上层项目 | **PeerCap**（本方案） | 能力授权共享系统：在基座之上叠加身份授权、令牌、房间、总开关、审计等**全部管控语义** | peercap-* crate 族与全部端侧应用 | 本方案 + 《详细设计》 |

```mermaid
flowchart TB
    subgraph UP["上层应用（授权与业务语义）"]
        PC["PeerCap 能力授权共享系统<br/>（本方案）"]
        FUT["未来上层：设备运维面板<br/>批量共享工具 …"]
    end
    FAB["基座项目 PeerFabric<br/>连接域 / 会话域 / 转换域 / Gate 挂钩<br/>（授权中立，默认拒绝内置）"]
    PC -->|"crate 依赖 + Gate 实现（策略引擎）"| FAB
    FUT -->|"同一接口契约"| FAB
```

边界三条红线（与《PeerFabric》1.5 互为权威）：

1. **授权中立**：基座不含令牌 / 策略 / 配额 / 审计语义，一切"谁能用"经 **Gate 挂钩**回调本系统策略引擎裁决；基座未注册 Gate 时默认拒绝一切共享。
2. **反向依赖禁止**：fabric-* 不得依赖 peercap-*（CI 编译期检查）；本系统经 git 依赖锁定基座版本，接口契约见《详细设计》附录F。
3. **协议命名权**：tcp / udp / uds / serial / usb / httpapi / mqtt 七个传输转换协议的线上格式由基座项目维护（前缀沿用 /peercap/ 保持兼容）；auth / ctrl / room / roster / print / fs / clip / notify / plugin 等业务协议由本系统维护。

这样分解的收益：连接与转换机制（打洞、中继、多路复用、协议适配——工程上最难的部分）在基座项目内独立演进，不被业务节奏绑架；授权语义集中在本系统，可审计可测试；同一基座未来可支撑其他共享类上层应用。

---

## 2. 技术选型与开源依赖清单

本章回应两条硬约束：**全栈开源可控**、**不使用 WebView 系开发结构**，并给出可直接开工的依赖清单与备选方案。

### 2.1 技术红线：排除 WebView 系结构

下表所列开发结构**全部排除**，任何一端都不引入浏览器内核或 HTML 渲染引擎：

| 被排除技术 | 类型 | 排除原因 |
| --- | --- | --- |
| Electron | Chromium + Node 双运行时 | 安装包 80MB 以上、常驻内存高；Chromium CVE 跟进负担重；渲染进程与本地能力（打印/串口/文件）同机共存放大攻击面 |
| Tauri / Wails | 系统 WebView（WebView2 / WebKitGTK） | 各 OS 的 WebView 版本与行为不一致，授权确认 UI 行为不可控；共享浏览器内核攻击面；Windows 侧依赖 Edge WebView2 运行时分发 |
| CefSharp / NW.js | 嵌入式 Chromium | 同 Electron，体积与供应链成本高 |
| Qt WebEngine | 嵌入式 Chromium | 在纯原生 Qt 栈之外额外引入整条 Chromium 构建链 |
| Cordova / Ionic / Capacitor | 混合 App | 移动端本质仍是 WebView 渲染 |
| Flutter（WebView 插件形态） | WebView 容器 | 仅当以 WebView 承载 UI 时排除；本项目整体不采用 Flutter |
| 管理用 Web 控制台 | 浏览器页面 | 控制面不设浏览器入口，避免 CSRF、DNS rebinding 类 Web 攻击面 |

**排除理由归纳为四点**：安全面（渲染器漏洞与本地高权能力同机 = 高危组合）；体积与常驻成本（打印/端口转发属于长期后台服务，不是短会话应用）；跨平台一致性（WebView 引擎碎片化导致授权 UI 行为漂移）；供应链跟版成本（Chromium/WebKit 大版本滚动跟进投入大）。

**替代的端到端开发架构（全部原生，无 WebView）**：

1. **无头守护进程 `peercapd`**：唯一的特权进程，持有网络栈、私钥与能力通道；以 systemd（Linux）、Windows Service、launchd（macOS）、Android 前台服务形态运行。
2. **控制面三形态（与守护进程本机 IPC 通信，不持私钥）**：
   - CLI：`peercap` 命令行，运维与脚本化首选；
   - 系统托盘 + 原生对话框：授权请求弹窗、逐单打印确认，日常使用主入口；
   - 纯原生 GUI 窗口：egui 或 iced（GPU 渲染，单二进制约 10MB，无浏览器内核）。
3. **IPC 通道**：Unix Domain Socket / Windows Named Pipe，承载 JSON-RPC（jsonrpsee）；控制面与守护进程版本解耦，UI 崩溃不影响转发与打印。
4. **Android**：Kotlin + Jetpack Compose 原生 UI，通过 uniffi-rs 生成的 FFI 绑定调用 Rust 核心库；打印消费端直接对接 Android 系统打印框架（android.print）。
5. **Linux 服务端**：无头运行 + 配置文件 + systemd 单元；托盘/弹窗组件自动降级为 CLI 确认或审批队列。

### 2.2 核心技术栈

| 维度 | 选型 | 说明 |
| --- | --- | --- |
| 语言 | Rust（stable，MSRV 固定） | 内存安全、无 GC 抖动、单二进制分发、交叉编译成熟 |
| 异步运行时 | tokio | 全异步 I/O，通道转发吞吐关键 |
| P2P 网络栈 | rust-libp2p（MIT） | 模块化：QUIC/TCP 传输、Noise/TLS、mDNS、Kademlia、autonat、dcutr、circuit-relay-v2、rendezvous、identify、request-response、gossipsub（房间广播） |
| 传输与加密 | QUIC + Noise 优先；TCP + yamux + Noise 兼容老 NAT | QUIC 支持连接迁移（Wi-Fi/有线切换不断流）与快速重连，移动端友好 |
| 身份 | Ed25519 静态密钥，PeerId = 公钥哈希 | 去中心化身份，无需 CA、无需口令 |
| 序列化 | serde + ciborium（CBOR）+ serde_json（IPC/调试） | CBOR 规范化编码用于签名，免疫序列化歧义 |
| 存储 | rusqlite（SQLite，WAL 模式） | 策略、令牌、配额、审计日志 |
| 日志 | tracing + tracing-subscriber | 结构化 JSON 滚动日志，支持链路 span |
| CLI | clap | 子命令式 CLI |
| 错误处理 | thiserror / anyhow | 库内枚举错误 / 应用层聚合 |

选型理由：rust-libp2p 是目前最成熟的开源 P2P 协议栈之一（与 IPFS 同源，MIT 许可），打洞、中继、节点发现这些最难啃的环节都有经过大规模验证的现成实现；项目精力可以集中在**授权模型与能力通道**两个真正差异化的点上。相对 Go：Rust 与原生 UI（egui/iced/tray-icon）、Android FFI（uniffi）、设备层（nusb/tokio-serial）生态的组合更完整，且无 GC 停顿；相对 Node.js：单二进制、内存占用与启动速度优势在 Android 前台服务场景明显。

在授权与签名格式上，方案刻意不使用 JWT/X.509 体系：JWT 的编解码链路带来解析歧义面，X.509 需要证书签发与信任链运维，而本系统的信任模型天然只有 Owner 自签的一对多场景——Ed25519 直接对规范 CBOR 全文签名，验签方只需内置 Owner 公钥（即 PeerId），既去除了 Web 世界的依赖，也让离线校验零网络开销。IPC 侧选用 JSON-RPC 而非 gRPC，是为了让 CLI、托盘与 Android 侧绑定共享同一份极简接口定义，避免引入 protobuf 构建链。

**基座归属说明（v2.0）**：2.3（一）网络与安全层各组件的集成与维护归基座项目 PeerFabric（1.4）；本系统经 crate 依赖消费，不再直接组装 libp2p 行为。

### 2.3 分层开源依赖总表

> 许可证以 crates.io 当前标注为准；发布前统一执行 `cargo deny check` 与 `cargo audit` 生成合规报告，纳入 CI 门禁。

**（一）网络与安全层**

| 用途 | 选型 crate | 许可证 | 备选 |
| --- | --- | --- | --- |
| P2P 总栈 | libp2p（rust-libp2p） | MIT | go-libp2p（Go） |
| QUIC 传输 | libp2p-quic（内含 quinn） | MIT | — |
| TCP 传输 | libp2p-tcp + yamux | MIT | — |
| 加密握手 | libp2p-noise；备选 libp2p-tls（rustls） | MIT；rustls MIT/Apache-2.0/ISC | — |
| 局域网发现 | libp2p-mdns | MIT | zeroconf |
| 登记点（发现） | libp2p-rendezvous | MIT | 自研简版 UDP 登记协议 |
| NAT 状态探测 | libp2p-autonat | MIT | — |
| 打洞升级 | libp2p-dcutr | MIT | — |
| 中继回退 | libp2p-relay（Circuit Relay v2） | MIT | rathole（Apache-2.0） |
| DHT（可选公网引导） | libp2p-kad | MIT | — |
| 房间广播 | libp2p-gossipsub | MIT | floodsub（libp2p 内置） |
| L3 云网（可选） | tun-rs（TUN 虚拟网卡）+ boringtun（用户态 WireGuard） | MIT；BSD-3-Clause | wireguard-go（MIT）；Windows 用 wintun 驱动 |
| 插件沙箱 | wasmtime | Apache-2.0（LLVM 例外） | wasmer（Apache-2.0） |
| 剪贴板 | arboard | MIT/Apache-2.0 | copypasta（MIT/Apache-2.0） |
| HTTP 网关 | hyper（反向代理与路径路由） | MIT | — |
| MQTT 解析 | rumqttd / mqttbytes | MIT/Apache-2.0（以 crates.io 为准） | 自研最小 MQTT 3.1.1 解析器 |
| RPC 协议骨架 | libp2p-request-response | MIT | 自研消息协议 |
| 签名 | ed25519-dalek | BSD-3-Clause | ring |
| 随机/熵 | rand、getrandom | MIT/Apache-2.0 | — |
| OS 密钥库 | keyring | MIT/Apache-2.0 | — |

**（二）能力通道层**

| 用途 | 选型 crate | 许可证 | 备选 |
| --- | --- | --- | --- |
| IPP 打印协议 | ipp（ipp-rs，client + 编解码） | MIT/Apache-2.0 | 自研最小 IPP 子集（以其 ipp-server 为参考实现） |
| Linux 打印后端 | OpenPrinting CUPS（lpstat/lp 或 libcups） | 以版本为准（OpenPrinting 维护） | 直接 IPP 连打印机 URI（免 CUPS） |
| Windows 打印后端 | Microsoft IPP Class Driver（系统自带）或 Print Spooler（windows-rs 原生调用） | 系统组件 | IPP 直连 |
| USB | nusb | MIT/Apache-2.0 | rusb（libusb 绑定） |
| 串口 | tokio-serial（serialport-rs） | MIT；serialport-rs MPL-2.0 | — |
| 文件流与校验 | tokio::fs + sha2 | MIT/Apache-2.0 | — |
| 限速 | governor（令牌桶） | MIT/Apache-2.0 | 自研 ~80 行令牌桶 |

**（三）交互与集成层（全部无 WebView）**

| 用途 | 选型 crate | 许可证 | 备选 |
| --- | --- | --- | --- |
| 原生 GUI | egui + eframe | MIT/Apache-2.0 | iced（MIT）；slint（GPL/商业双轨，注意许可） |
| 系统托盘 | tray-icon | MIT/Apache-2.0 | ksni（Linux DBus StatusNotifier） |
| 原生通知 | notify-rust | MPL-2.0 | Windows 侧经 windows-rs 调系统通知 |
| 文件对话框 | rfd | MIT | native-dialog |
| CLI | clap | MIT/Apache-2.0 | argh |
| 本机 IPC | jsonrpsee + interprocess（UDS/Named Pipe） | MIT；MIT/Apache-2.0 | tonic/gRPC（MIT/Apache-2.0） |
| Android FFI | uniffi-rs | MPL-2.0 | jni crate（MIT/Apache-2.0） |
| Android UI | Kotlin + Jetpack Compose | Apache-2.0 | — |
| 配置 | figment + toml + directories | MIT/Apache-2.0 | config-rs |
| 打包分发 | cargo-deb / rpm；Windows 单文件或 WiX MSI（构建期工具，MS-RL）；macOS .app + 签名公证；Android Gradle APK | — | NSIS |

**（四）存储与可观测层**

| 用途 | 选型 | 许可证 |
| --- | --- | --- |
| 策略/配额/审计库 | rusqlite（bundled SQLite） | MIT |
| 日志 | tracing、tracing-subscriber、tracing-appender | MIT/Apache-2.0 |
| 状态查询 | `peercap status --json`（CLI 直读守护进程） | — |
| 审计导出 | SQLite 到 JSONL 定期归档 | — |

### 2.4 各平台实现矩阵

| 平台 | 核心进程 | 控制面 | 打印实现 | 串口/USB | 分发 |
| --- | --- | --- | --- | --- | --- |
| Windows 10/11 x64 | peercapd.exe（Windows Service） | tray-icon 托盘 + egui 窗口 + CLI | ipp-rs 直连打印机 URI；或经系统队列（Microsoft IPP Class Driver） | nusb（WinUSB 接口）；COM 口 tokio-serial | 单文件 exe；可选 WiX MSI |
| Linux 桌面 | systemd user unit | tray-icon/ksni 托盘 + egui | CUPS 队列（lpstat 发现）或 IPP 直连 | tokio-serial；nusb | deb/rpm（cargo-deb） |
| Linux 服务端 | systemd system unit | CLI + 审批队列 | CUPS（服务器常为本机队列） | 同上（服务端多为串口网关形态） | deb/rpm |
| macOS 13+ | launchd LaunchAgent | tray-icon + egui | IPP 直连或系统内置 CUPS | tokio-serial；nusb（需系统授权对话框） | .app + 签名公证 |
| Android 9+ | 前台服务（Rust 核心库内嵌） | Kotlin + Compose 原生 UI | 使用方输出到 Android 系统打印框架 | USB OTG（nusb 支持评估中，列为实验特性） | Gradle APK/AAB |

可选 L3 云网（TUN 模式）需桌面管理员权限、Android 需 VpnService 授权，定位为实验特性，见第 5 章。iOS 不在 v1.x 平台矩阵内（范围裁定见 1.3 非目标，后续演进评估）。

### 2.5 备选技术栈对比（为何是 Rust + libp2p）

| 方案 | 优点 | 缺点 | 结论 |
| --- | --- | --- | --- |
| Rust + rust-libp2p（选定） | 单二进制；内存与启动占优；原生 UI、FFI、USB/串口 crate 生态完整 | 开发速度略慢于 Go；部分 crate 需锁定版本 | 采用 |
| Go + go-libp2p | 交叉编译最省事；libp2p 首发实现 | 移动端绑定（gomobile）与原生 GUI 生态弱；USB/串口库质量参差 | 备选 |
| Node.js + js-libp2p | 前端生态熟悉 | 常驻内存高；移动端差；设备层几乎不可用 | 排除 |
| C++/Qt 自研协议栈 | 平台原生 UI 最强 | 协议栈需自研；安全审计成本最高 | 排除 |

### 2.6 可复用与可借鉴的开源项目全景

| 类别 | 项目 | 许可证 | 在本项目中的用法 |
| --- | --- | --- | --- |
| P2P 协议栈 | rust-libp2p / go-libp2p / js-libp2p | MIT | 直接复用（Rust 实现） |
| P2P 工程实践 | IPFS Kubo | MIT/Apache-2.0 | 参考 relay 与引导节点部署参数 |
| 组网底座 | WireGuard / headscale | GPL-2.0 / BSD-3-Clause | 备选 L3 组网（打洞率不达标时再评估，默认不引入） |
| TCP 隧道 | rathole / bore | Apache-2.0 / MIT | 中继回退备选实现；借鉴重连与流量控制设计 |
| 打印系统 | OpenPrinting CUPS | 以版本为准（历史 GPL 系，已转向 Apache-2.0 方向） | Linux 端打印后端 |
| 打印协议库 | ipp-rs | MIT/Apache-2.0 | 直接复用；其 ipp-server 作对拍测试器 |
| 串口桥 | ser2net / socat | GPL 系 | 仅作行为参考与调试工具，不引入代码 |
| USB over IP | usbip / usbipd-win | GPL / MIT | 参考 USB 会话语义（claim/互斥）；本项目走应用层 nusb 透传 |
| 文件同步 | Syncthing | MPL-2.0 | 借鉴 NAT 穿透与 relay 池工程实践；不做同步语义 |
| PAKE 配对 | Magic Wormhole / spake2 | MIT | 可选"配对码"引导首次授权（防误连） |
| 原生 UI | egui / iced / tray-icon / rfd / notify-rust | 见 2.3 | 直接复用 |
| FFI | uniffi-rs | MPL-2.0 | Android 绑定生成 |
| 组网参考 | Tailscale / ZeroTier / headscale | BSD-3 / BSL / MIT | 房间云网、密钥轮换与 NAT 穿透工程参考（ZeroTier 许可非纯开源，仅作行为参考，不引入代码） |

> 上表"参考实现"类项目均不复制源码，避免 GPL 传染；需要借鉴的只有行为语义与部署参数经验。

---

## 3. 总体架构

### 3.1 分层职责

五个层次，自下而上：

1. **身份与传输层**（机制本体由基座 fabric-node 交付）：Ed25519 节点身份 + libp2p Swarm（QUIC/TCP、Noise 加密、yamux 多路复用）。所有上层流量复用同一条加密连接的多个子流。
2. **发现与中继层**（机制本体由基座 fabric-node 交付；房间广播语义为本系统叠加）：mDNS → rendezvous 登记点 → DHT 三级发现；autonat + dcutr 打洞；circuit relay v2 兜底中继；房间维度新增 roster 广播与成员心跳（第 5 章）。
3. **授权与策略层**（本系统核心）：令牌签发/校验/撤销、配额与时间窗、逐单确认决策、审计。策略引擎是唯一裁决点，通道层不得绕过。
4. **能力通道层**（转换机制与帧由基座 fabric-convert 交付；能力约束与管控为本系统叠加）：内置通道（print/serial/usb/fs/clip）、通用转发通道（tcp/udp/uds）、协议感知网关（httpapi/mqtt）与 WASM 插件通道，把子流适配到本机资源；所有处理器统一经暴露面管理器登记、由策略引擎裁决（第 6 章）。
5. **交互层**（本系统）：CLI / 托盘 / 原生 GUI / Android Compose，经本机 IPC 下发指令、弹出确认、展示状态。UI 永不直接接触网络与私钥。

> 归属总说明（v2.0）：第 3/5 两层与一切管控语义（开关、配额、审计、确认、房间授权）为本系统职责；基座与上层的完整机制/语义边界见 1.4 与《PeerFabric》3.4，工程接口契约见《详细设计》附录F。

**一次典型数据流（打印）**：张三的笔记本（使用方）要打印到李四工作站（提供方）连接的激光打印机。张三在自家托盘里选中"李四的打印机"，发起授权申请；李四托盘弹窗批准，签发令牌。此后张三在系统打印对话框里正常打印——任务进入 peercap 本地打印入口，被封装为 IPP Print-Job 经加密子流发给李四的 peercapd；李四侧策略引擎校验令牌、扣减当日配额，因打印默认逐单确认，再弹一次"允许打印：任务名、页数、单色"确认；批准后 IPP 报文直接转发到打印机 URI（或交本机 CUPS）。打印机状态事件原路回流，双方审计各记一条。

### 3.2 系统架构图

```mermaid
flowchart TB
    subgraph OWN["授权方节点 O —— 能力提供端"]
        OD["peercapd 守护进程"]
        OST["策略引擎: 令牌校验/配额/逐单确认"]
        ODB[("SQLite: 策略/配额/审计")]
        OCH["能力通道层"]
        OCHP["打印通道 IPP/CUPS"]
        OCHT["TCP 端口通道"]
        OCHS["串口/USB 通道"]
        OCHF["文件目录通道"]
        OPRN["本机打印机/CUPS"]
        ODEV["本机串口/USB 设备"]
        OFSD["受共享目录"]
        OUI["原生控制面: 托盘 + egui + CLI"]
        OD --> OST --> ODB
        OD --> OCH
        OCH --> OCHP --> OPRN
        OCH --> OCHT
        OCH --> OCHS --> ODEV
        OCH --> OCHF --> OFSD
        OUI -. "本机 IPC: UDS/NamedPipe" .- OD
    end

    subgraph NETW["去中心化网络层 rust-libp2p"]
        MDNS["mDNS 局域网发现"]
        RENZ["自建 Rendezvous 登记点"]
        RELY["Circuit Relay v2 中继"]
        KAD["Kademlia DHT 可选"]
    end

    subgraph USR["使用方节点 U —— 能力消费端"]
        UD["peercapd 守护进程"]
        UPRX["能力代理层: 令牌携带/协议封装"]
        UAPP["本地应用: 打印/端口客户端/终端"]
        UUI["原生控制面: 托盘 + egui + CLI"]
        UD --> UPRX --> UAPP
        UUI -. "本机 IPC" .- UD
    end

    OWN ---|"QUIC/TCP + Noise 端到端加密"| NETW
    USR ---|"QUIC/TCP + Noise 端到端加密"| NETW
```

图注：中继与登记点只是"无权拆看的邮局"——relay 仅转发加密流量，rendezvous 只存 PeerId 与短期地址租约，两者都不持有任何密钥或业务内容。

### 3.3 关键架构决策

- **D-1 守护进程与控制面分离**：私钥只存在于守护进程进程空间（密钥文件落在 OS keychain/keyring），UI 进程崩溃或被替换不直接影响密钥安全；Linux 服务端可完全不装 UI 组件。
- **D-2 一切能力皆通道**：新增一种能力 = 注册一个协议名 + 实现一个处理器 trait（`ChannelHandler`），网络、授权、审计代码零改动；内置通道、通用转发、协议网关与第三方 WASM 插件全部走这一条路，差异只在处理器的 ACL 粒度（第 6 章）。通道框架本体（转换器 trait、注册表、统一帧）由基座 fabric-convert 提供，本系统的 ChannelHandler 在其上叠加 Capability 语义（1.4）。
- **D-3 策略外置**：通道处理器只问策略引擎"这个 op 带这个令牌放行吗"，不写业务规则，保证授权语义集中、可审计、可测试。
- **D-4 默认拒绝、默认不可见**：未签发令牌的对端，在 identify 层就不返回能力清单；端口/设备/目录对未授权方等同不存在。
- **D-5 控制权单向**：授权方向永远从 Owner 到 Grantee；令牌 audience 绑定单一 PeerId，Grantee 不能二次转授权（防转售、防扩散）。
- **D-6 房间成员资格即授权**：能力可面向房间开放，生效成员由房主签名 roster 决定；roster + room_gen 与个人令牌复用同一套校验、配额与审计管线，房间授权不产生特权代码路径。
- **D-7 总开关一票否决**：端点一切对外能力必须在暴露面管理器登记；全局开关关闭时连子流建立都直接拒绝；紧急切断状态落盘持久，重启不自动恢复开放。

### 3.4 与集中式方案的对比

| 对比维度 | 云打印/云中转 SaaS | 商业远程桌面 | 本方案 |
| --- | --- | --- | --- |
| 数据路径 | 必经第三方云 | 必经厂商中继或插件 | 端到端加密，自建中继仅见密文 |
| 账号体系 | 商业账号 | 商业账号 | 无账号，PeerId 自治 |
| 授权粒度 | 设备级 | 整机桌面级 | 能力级：端口/队列/串口/目录 |
| 逐单确认 | 一般无 | 一般无 | 打印默认逐单，可配静默 |
| 撤销与审计 | 弱 | 弱 | 世代计数器秒级撤销 + 哈希链审计 |
| 断网可用性 | 不可用 | 部分可用 | 局域网 mDNS 完全可用 |

一句话定位：本方案不是"把机器给对方"，而是"把一项能力借给对方，且钥匙始终在自己手里"。

---

## 4. 节点发现与建连

> 归属说明（v2.0）：本章机制（发现、打洞、中继、连接管理）由基座项目 fabric-node 交付并维护（《PeerFabric》第 4 章）；本章定义其上的发现准入策略（允许名单、命名空间）与 relay 部署要求。参数级细节见《详细设计》第 4 章。

### 4.1 三级发现

| 级别 | 机制 | 场景 | 成本与说明 |
| --- | --- | --- | --- |
| L1 | libp2p-mdns | 同一局域网（办公室/家庭） | 零配置零依赖，秒级发现 |
| L2 | libp2p-rendezvous 自建登记点 | 跨网段首选 | 轻量 VPS（1C/512M）即可；只存 PeerId + 地址 + 2 小时租约，不存内容 |
| L3 | Kademlia DHT（可选） | 不想自建任何服务器时 | 冷启动慢，需公网引导节点 |

典型组合：办公网两台机器 mDNS 直连；出差场景用一台公司 VPS 同时跑 rendezvous + relay（同一二进制 `peercapd --role relay`）。rendezvous 命名空间按团队/家庭划分（如 `peercap-team-x`），避免陌生人互相发现；Owner 端另有"允许名单"兜底，不在名单内的对端即使发现也建不了授权。

### 4.2 打洞与中继回退链

1. autonat 定期探测自身 NAT 状态（公网 / 可打洞 / 对称 NAT）。
2. 双方至少一方可直连 → 直接建立连接。
3. 双方均在 NAT 后 → 先经 relay 建立中继连接，dcutr 发起 hole punch 升级；成功后流量切直连、释放中继会话；失败则保持中继（仅多一跳转发，加密不受影响）。
4. QUIC 连接迁移兜底网络切换场景（Wi-Fi 切有线不断流）。

回退链全部由 rust-libp2p 现成行为（autonat / dcutr / relay v2）组合而成，无需自研穿透协议——这是选 libp2p 的核心收益之一。

### 4.3 建连与授权时序图

```mermaid
sequenceDiagram
    autonumber
    participant U as 使用方节点 U
    participant R as Rendezvous/Relay 自建
    participant O as 授权方节点 O

    Note over R: 预置: O 管理员已在控制面录入 U 的 PeerId 允许名单
    U->>R: rendezvous discover
    R-->>U: 返回 O 的可达地址列表
    U->>O: libp2p 握手 QUIC + Noise
    Note over U,O: 双向认证: PeerId = 哈希静态公钥, 无 CA 无口令
    O->>U: identify 仅返回 U 已被授权的能力摘要
    U->>O: AuthRequest 申请能力列表 + 期望时间窗
    O->>O: 策略引擎裁决: 允许名单规则自动批 或 托盘弹窗人工批
    O-->>U: AuthGrant 返回 Ed25519 签名能力令牌 含配额与确认模式
    U->>O: 携带令牌请求打开能力通道
    O->>O: 验签 + 时间窗 + 配额 + 世代计数器撤销检查
    O-->>U: 打开子流 对应协议如 /peercap/print/1
    Note over U,O: 通道内每个操作报文携带 nonce + 时间戳 防重放
    U->>O: 持续使用能力 打印/转发/读写
    O->>O: 原子扣减配额 + 写审计日志 + 打印类逐单确认
    O-->>U: 令牌到期/撤销/配额耗尽时关闭通道并通知
```

AuthGrant 之后，U 的所有访问都实时经过 O 的策略引擎，G1 的"不存在离线绕过"由此保证。

### 4.4 自建中继与登记点部署要点

二者合并为同一二进制的 relay 角色运行：`peercapd --role relay --config relay.toml`（基座侧对应 `fabric-relay`，《PeerFabric》4.4）。配置关注四点：其一，监听同时开 QUIC（UDP 4001）与 TCP 4001，兼容封锁 UDP 的网络；其二，开启 relay v2 的预留机制，把预留时长与带宽限制在合理值（如单 Peer 2 小时、4Mbps），防止被当免费隧道滥用；其三，rendezvous 命名空间与 Owner 允许名单联动，仅接受登记过的 PeerId，且 relay 侧同步配置 **allowed_peers 准入名单**（与登记点名单同源；未配置时仅按配额限制，配置后名单外 PeerId 的中继预留直接拒绝——v2.0 修订，防陌生人借道）；其四，中继节点配置密钥与自动更新策略后，日常运维只需关注流量快照与日志滚动。按团队规模横向扩展时，登记点可多实例无状态部署，relay 建议按地域就近部署并在客户端配置候选列表。

---

## 5. 组网能力与虚拟房间（云网）

### 5.1 房间模型：成员资格即授权

点对点授权解决"把能力给某一台机器"；组网能力解决"把若干台机器组成一片封闭云网，能力在网内开放、成员自动可用"。**房间（Room）**就是这一片云网的载体：

- **房间是有边界的虚拟网络**：由房主创建，成员经邀请加入；房内成员互相可见、可直连（或经中继互通），房外节点对房间不可见。
- **成员资格即授权**：能力面向房间开放后，房间内全体成员自动获得使用权，无需逐一签发个人令牌；被移出房间即全部失效。
- **自动可用不等于无限使用**：房主为房间配置默认策略（每日配额、时段、确认模式）。房间场景下打印默认 confirm=silent 配每日 job 配额，保证"放进房间就能用"；仍可按能力改为 per-job 逐单确认。个人级令牌保留，可与房间授权叠加并做更细收紧（如对某成员单独排除）。
- **角色扩展**：房主（Room Owner，创建者与唯一控制者：邀请、移除、能力开放、解散）、成员（Member，自动获得房内开放能力使用权）。第 7 章的 Owner/Grantee 语义在房间维度直接复用：房主即 Owner，全体成员即 Grantee 集合。

典型场景即题设：3 台电脑组成房间 `room:dev-team-01`，房主把自己连接的打印机对房间开放，其余 3 台（含房主共 4 台）随即全部可打印，无需任何逐台配置。

### 5.2 房间拓扑与连接方式

- **Mesh 互联**：房内成员两两建立 libp2p 连接。8 台以内的小房间直接全互联；更大规模按 roster 选边（优先与房主及局域网邻居建边），避免连接数随成员数平方膨胀。
- **房间内发现**：房间专用 rendezvous 命名空间 + gossipsub 房间主题（成员心跳、roster 广播）；局域网内 mDNS 通告携带房间 ID，同房成员秒级互见。
- **穿透与中继**：复用第 4 章回退链（autonat → dcutr → relay v2）；房主可把一台自建 relay 配置为房间兜底中继。
- **可选 L3 云网（实验特性）**：需要"像局域网一样互 ping、互访任意端口"时，启用 TUN 虚拟网卡模式——房内统一分配虚拟 IP（如 10.66.0.0/24），IP 包经用户态 WireGuard（boringtun）加密后在成员间转发。未启用 TUN 的成员仍走应用层通道，两种形态共存于同一房间。

```mermaid
flowchart TB
    subgraph ROOM["虚拟房间 room:dev-team-01 —— 一片封闭云网"]
        B["房主节点 B 能力提供方"]
        M1["成员节点 M1"]
        M2["成员节点 M2"]
        M3["成员节点 M3"]
        RLY["自建 relay 兜底 可选"]
        B --- M1
        B --- M2
        M1 --- M2
        M3 -.->|"打洞失败走中继"| RLY
        RLY -.-> B
    end
    PRN["打印机"] --- B
    ROS["roster 房主签名成员名单 + room_gen"] --- B
```

图注：打印能力对房间开放后，M1/M2/M3 自动获得使用权；roster 是唯一的成员凭证来源，房主签名可信；房外节点看不到房间存在。

### 5.3 房间成员生命周期

```mermaid
flowchart LR
    E["无房间"] -->|"房主创建"| C["房间已创建"]
    C -->|"房主签发邀请码"| W["候选成员"]
    W -->|"房主审批 可设自动通过"| J["成员在线"]
    J -->|"心跳 + roster 同步保持在线"| J
    J -->|"房主移除 或 主动退出"| OUT["已移除: room_gen+1"]
    C -->|"能力对房间开放"| OPEN["全体成员自动获得使用权"]
    J --> OPEN
    OUT -->|"重新邀请需新邀请码"| W
    C -->|"房主解散"| E
```

机制说明：

- **邀请**：房主生成一次性签名邀请码（含房间 ID、候选 PeerId、有效期、单次使用），经安全渠道传递；可选 PAKE 配对码形态，降低误连与转发风险。
- **roster（成员名单）**：房主签名的名单文档（成员 PeerId、加入时间、room_gen、能力开放摘要），经 gossipsub 广播、成员本地缓存；版本单调递增，出现分叉时以最高 room_gen 为准。
- **移除与轮换**：房主移除成员 → roster 更新且 room_gen+1 → 各成员撤销对应路由，被移除者的下一次校验即失败；房间级密钥材料随之轮换。
- **解散**：room_gen 置最大值并广播空 roster，全房间即时失效。

### 5.4 房间级能力令牌

房间授权复用第 7 章令牌格式，仅两处不同：sub 写为 `room:<room_id>`；生效范围不由令牌本身决定，而由"房主签名 roster"决定——**令牌不是凭证，成员资格才是**。

```json
{
  "typ": "peercap.room.grant",
  "sub": "room:dev-team-01",
  "gen": 3,
  "caps": [
    { "cap": "print", "queue": "Office-HL5590", "confirm": "silent", "max_jobs_per_day": 100 }
  ],
  "sig": "房主 Ed25519 签名"
}
```

校验路径（Owner 侧，实时）：来源 PeerId 是否在当前 roster 且 room_gen 匹配 → 按房间策略扣配额 → 放行（伪代码见 10.5）。

叠加规则：房间授权与个人令牌同时命中时取更严格约束；房主可设"排除条目"（某成员对某能力单独拒发），满足"房间开放、个别人收紧"的混合场景。

### 5.5 房间协议族

| 协议名 | 类型 | 用途 |
| --- | --- | --- |
| /peercap/room/1.0.0 | request-response | 创建/加入/审批/离开/心跳/能力变更查询 |
| /peercap/roster/1.0.0 | gossipsub | 房主签名 roster 广播、room_gen 同步 |

两协议同步纳入第 8 章协议族总表；报文信封与防重放机制沿用 8.2。

---

## 6. 通用开放开关与协议插件体系

### 6.1 端点总开关：一切对外的唯一出入口

前面各章的打印、房间等能力，在本章统一收拢到一个更底层的原则之下：**端点是一个对外的总开关**。peercapd 内置"暴露面管理器"（Exposure Manager），本机一切能被对端访问到的东西——内置通道、通用转发、协议网关、插件注册的新能力——必须先在管理器登记；未登记的在网络层直接不可达，而不只是被策略拒绝。总开关语义分四层，任一层关闭、下层即刻失效：

| 层级 | 开关 | 作用域 |
| --- | --- | --- |
| L0 全局总开关 | 一键切断本机一切对外能力，含已建立会话 | 整机 |
| L1 房间开关 | 对某个房间整体开/关 | 单房间全部能力 |
| L2 能力开关 | 对某一项能力（如打印机、某端口、剪贴板）开/关 | 单能力 |
| L3 成员排除 | 房间开放但对个别成员关闭某能力 | 单成员 × 单能力 |

配套三条硬性规则：**默认全关**——安装后不存在任何可达能力，每一次开放（个人授权、房间开放、插件注册）都是显式动作并留痕；**紧急切断持久**——托盘或 `peercap panic --all` 触发后 300ms 内关闭全部会话并注销监听，切断状态落盘，重启不自动恢复开放；**暴露面清单实时可见**——`peercap expose list` 与托盘同源展示"这台机器现在对谁开着什么、今天用了多少"。

### 6.2 通用通道：任何"能连"的协议都能共享出去

通用化的关键是把"协议"拆成两层：**协议无关的转发原语**（字节流/数据报）与**协议感知的 ACL 层**。转发原语与网关代理的本体（转换器、统一帧、镜像监听）由基座 fabric-convert 交付（《PeerFabric》第 6 章），本节定义其上的 ACL 粒度与开放约束。前者天然覆盖一切基于 TCP/UDP/UDS 的应用协议，后者对可解析协议提供更细的管控粒度：

| 通用通道 | 语义 | 覆盖的典型协议/场景 | ACL 粒度 |
| --- | --- | --- | --- |
| tcp | 字节流双向转发 | HTTP/HTTPS、SSH、RDP、SMB、数据库、MQTT(1883)、RAW 9100 打印 | host:port 白名单 + 会话数 + 带宽 |
| udp | 数据报会话化转发（五元组映射 + 空闲超时） | DNS、RTP 监控流、SNMP、工业 UDP | host:port + 包速率 + 会话时长 |
| uds | 本机 Unix socket 转发 | Docker daemon、ssh-agent、自定义 IPC 服务 | socket 路径白名单 |
| httpapi | 反向代理 + 路径/方法级 ACL | REST API、管理接口、智能设备 HTTP API | 方法 + 路径模板白名单 + RPM 限速 |
| mqtt | MQTT 感知代理 | 智能家居/物联网（Mosquitto/EMQX 后端） | pub/sub 主题白名单 |

**开放接口调用**即 httpapi/mqtt 的直接产物：把本机或本机可达的智能设备能力（摄像头 ONVIF/RTSP 走 tcp、智能开关/窗帘走 httpapi、传感器网关走 mqtt）按 ACL 开放，对端"像本地程序一样"调用。与 I-3 约束保持一致：目标地址显式白名单到具体设备与端口，绝不开放整段网段；协议解析失败或不认识的报文一律放行到 ACL 判定层裁决，而不是默认信任。

对应的令牌 caps 片段（复用第 7 章令牌格式，各能力可独立授权、独立撤销）：

```json
{
  "caps": [
    { "cap": "httpapi", "base": "http://127.0.0.1:8123",
      "allow": ["GET /api/states/*", "POST /api/services/light/*"], "rpm": 60 },
    { "cap": "mqtt", "broker": "127.0.0.1:1883",
      "allow_pub": ["home/light/+/set"], "allow_sub": ["home/+/state"] },
    { "cap": "udp", "host": "192.168.1.64", "port": 554, "max_pps": 200 }
  ]
}
```

### 6.3 插件框架：第三方协议的受控接入

对上述原语覆盖不了的私有/行业协议（Modbus、FTP、厂商私有 SDK 协议等），提供 **WASM 插件**接入：

- **插件只做协议适配，不碰数据面**：协议解析、ACL 判断、命令过滤在 wasmtime 沙箱内运行；实际转发仍由 peercapd 通用内核执行——插件被攻破也拿不到网络栈、令牌与明文存储。
- **deny-by-default 的 host 函数**：插件安装时声明所需权限（可访问的资源、可调用的主机函数），Owner 侧展示权限清单并确认，运行时逐项校验、越界即终止插件实例。
- **注册即入册**：插件注册的新能力自动进入总开关与暴露面清单，复用令牌/配额/审计管线（D-2/D-6 语义，不产生特权代码路径）。
- **签名与白名单**：插件包带作者 Ed25519 签名；未签名插件拒绝加载，企业场景可配置插件白名单。

### 6.4 内置基础能力：剪贴板共享等

- **剪贴板共享（clip）**：基于 arboard 实现跨平台读写本机剪贴板（Linux Wayland 会话经 wl-clipboard 通道，图像类与部分桌面环境受限，能力探测降级为仅文本并在暴露面清单标注，详见《详细设计》7.10）。授权语义 = 方向（push 我发给对端 / pull 对端发给我 / duplex）+ 内容类型（文本/图片/文件引用）+ 单次大小上限（默认文本 1MB、图片 10MB）。每次同步是一个独立的 op：可审计、可配额、可逐次确认；默认关闭、按对端单独开启。敏感内容防线：默认单向、敏感内容检测（内置正则规则，命中密码管理器标记时强制逐次确认）、移动端默认仅文本。
- **通知推送（notify，轻量内置）**：对端可向本机发系统通知（协同提醒场景），限速 + 免打扰时段，默认关闭。
- 以上与未来一切内置能力遵循同一流程：注册进暴露面管理器 → 总开关与策略引擎统一裁决 → 进审计与用量统计。

### 6.5 开放判定链

```mermaid
flowchart TB
    REQ["对端子流/请求"] --> SW0{"L0 全局总开关"}
    SW0 -->|"关: 一票否决"| DENY["拒绝 + 审计"]
    SW0 -->|"开"| REG{"暴露面登记检查（未登记即拒）"}
    REG -->|"未登记"| DENY
    REG -->|"已登记"| SW1{"L1 房间开关"}
    SW1 -->|"关"| DENY
    SW1 -->|"开"| SW2{"L2 能力开关 + L3 成员排除"}
    SW2 -->|"关或被排除"| DENY
    SW2 -->|"通过"| AUTH["令牌/roster 校验 + 配额扣减"]
    AUTH -->|"失败"| DENY
    AUTH -->|"通过"| CH["通道处理器: 内置 / 通用 / 网关 / 插件"]
    CH --> AUD["审计 + 用量计数 + 暴露面清单更新"]
```

登记检查前置为第 2 步、先于 L1 房间开关（v2.2 统一口径，F-S4-10）：与 10.6 伪代码（`is_registered` 在 `authorize` 之前）及《详细设计》5.5 判定链、4.1"子流入站先取协议名走 admit"一致——未登记协议在网络层即不可达（D-4）。判定链伪代码见 10.6；L0-L3 开关全部落库持久化，并作为独立测试矩阵（见 12.1）。

---

## 7. 授权模型与能力令牌

### 7.1 角色与能力描述符

- **Owner（能力提供方）**：本机资源的所有者与唯一控制者。签发令牌、设定策略、逐单确认、随时撤销。
- **Grantee（能力使用方）**：被授权的对端节点。只能在令牌范围内访问。
- **Relay / 登记点**：无角色权利的纯基础设施（见 3.2 图注）。

能力描述符（Capability）与约束维度：

| cap 类型 | 描述符字段 | 约束维度 |
| --- | --- | --- |
| print | 队列名（如 Office-HL5590） | 每单页数上限、单色/彩色、双面、每 job 确认、每日 job 数 |
| tcp | 目标 host:port（默认仅 127.0.0.1） | 并发会话数、带宽 kbps、时段 |
| serial | 设备路径（/dev/ttyUSB0、COM3）、波特率白名单 | 独占写/共享读、会话时长 |
| usb | VID:PID + 接口号 | 接口级互斥、会话时长 |
| fs | 根目录、读/写标志 | 总流量配额、单文件大小上限、扩展名黑白名单 |
| udp | 目标 host:port（UDP） | 包速率、会话时长、会话数 |
| uds | socket 路径白名单 | 会话时长、会话数 |
| httpapi | base URL + 允许的方法/路径模板 | RPM 限速、单请求大小 |
| mqtt | broker 地址 + pub/sub 主题白名单 | 消息速率、连接数 |
| clip | 方向（push/pull/duplex）、内容类型 | 单次大小上限、每日次数 |

### 7.2 能力令牌结构

令牌是**离线可验签、在线可撤销**的 Ed25519 签名 CBOR/JSON 文档（参考 JWT 语义但不复用 JWT 库，避免引入 Web 技术栈）：

```json
{
  "v": 1,
  "typ": "peercap.grant",
  "jti": "9f1a4c3e2b7d",
  "iss": "12D3KooWOwnerPeerIdBase58",
  "sub": "12D3KooWGranteePeerIdBase58",
  "iat": 1763164800,
  "nbf": 1763164800,
  "exp": 1763251200,
  "gen": 7,
  "caps": [
    {
      "cap": "print",
      "queue": "Office-HL5590",
      "confirm": "per-job",
      "max_pages_per_job": 50,
      "max_jobs_per_day": 20,
      "color": false,
      "duplex": true
    },
    {
      "cap": "tcp",
      "host": "127.0.0.1",
      "port": 9090,
      "max_sessions": 2,
      "bandwidth_kbps": 2048
    }
  ],
  "sig": "base64(Ed25519_sign(iss_sk, canonical_cbor(payload)))"
}
```

字段要点：

| 字段 | 含义 |
| --- | --- |
| jti | 令牌唯一 ID，审计与撤销名单的键 |
| iss / sub | 授权方 / 使用方 PeerId；个人授权 sub 单一绑定、禁止转授权；房间授权 sub 写为 room:<room_id>，生效成员以房主签名 roster 为准（见第 5 章） |
| nbf / exp | 时间窗；到期通道自动关闭 |
| gen | 世代计数器（per-subject，v1.1 修订）：Owner 按授权主体（对端 PeerId / 房间）各自维护单调递增 gen；撤销某主体仅推进该主体的 gen、令其旧令牌全部失效，其他对端存量令牌不受影响（见 7.4） |
| confirm | silent（静默）或 per-job（逐单人工确认，打印默认） |
| sig | 对规范 CBOR 编码全文的 Ed25519 签名 |

签名校验只依赖 Owner 公钥（即 PeerId 本身），Grantee 端也能本地验签，确认令牌未被篡改。

令牌生命周期内不携带任何机密：它只是"一份数字化许可"，即使被截获也无法伪造或改签（无私钥）、无法转用（sub 绑定）、无法延期（exp 在签名内）。真正的控制权始终体现在 Owner 侧的校验逻辑上，而非令牌本身——这也是"提供方完全控制、使用方仅有使用权"在工程上的落点。

### 7.3 授权生命周期

```mermaid
flowchart LR
    A["空闲: 默认拒绝"] -->|"管理员批准 / 自动规则"| B["已签发令牌"]
    B -->|"验签+时间窗+配额通过"| C["使用中"]
    C -->|"配额耗尽"| D["已停用"]
    C -->|"到达 exp"| D
    B -->|"撤销 gen+1"| D
    C -->|"撤销 gen+1"| D
    D -->|"Owner 重签发 gen 递增"| A
```

### 7.4 撤销机制（三层）

1. **世代计数器（强一致，per-subject）**：Owner 端为每个授权主体（对端 PeerId / 房间）各维护一个单调递增 gen，校验要求 token.gen 等于该主体的当前 gen。撤销某主体仅推进该主体的 gen 并令其全部旧令牌失效，其他对端的存量令牌不受影响（v1.1 修订：消除"撤销一人、全员失效"的误伤）；撤销即刻对后续请求生效，无需等待网络通知。
2. **在线撤销通知（低延迟）**：Owner 通过 ctrl 协议（或已建通道内控制帧）主动通知 Grantee 关闭通道；Grantee 侧 UI 同步刷新状态。
3. **撤销名单（可观测）**：Owner 可选择把带签名的 CRL 文档同步到自家 rendezvous，供离线诊断与审计。

边界说明：文件通道的"读"完成后内容已在使用方本地，撤销只能阻断后续访问、不能追溯删除已读内容——方案通过"默认确认模式 + 流量配额 + 审计"把该风险显式暴露给 Owner（授予 fs 读权时 UI 明确提示此边界）。

---

## 8. 协议与接口定义

### 8.1 协议族

全部基于 libp2p 多址协议名（request-response 或双向子流）：

| 协议名 | 类型 | 用途 |
| --- | --- | --- |
| /peercap/ctrl/1.0.0 | request-response | 撤销通知、配额查询、心跳 |
| /peercap/auth/1.0.0 | request-response | AuthRequest / AuthGrant |
| /peercap/print/1.0.0 | 流式 | 打印任务提交与状态回流 |
| /peercap/tcp/1.0.0 | 双向子流 | 端口映射（每会话一条子流） |
| /peercap/serial/1.0.0 | 双向子流 | 串口透传 |
| /peercap/usb/1.0.0 | 双向子流 | USB 控制/批量传输（接口级互斥，见 8.5） |
| /peercap/fs/1.0.0 | request-response + 子流 | 目录浏览 / 大文件分块传输 |
| /peercap/room/1.0.0 | request-response | 房间创建/加入/审批/心跳（见第 5 章） |
| /peercap/roster/1.0.0 | gossipsub | 房主签名 roster 广播与 room_gen 同步 |
| /peercap/udp/1.0.0 | 数据报子流 | UDP 会话化转发（见第 6 章） |
| /peercap/uds/1.0.0 | 双向子流 | Unix socket 转发 |
| /peercap/httpapi/1.0.0 | request-response + 子流 | HTTP API 反向代理（路径/方法 ACL） |
| /peercap/mqtt/1.0.0 | 双向子流 | MQTT 主题级 ACL 代理 |
| /peercap/clip/1.0.0 | request-response | 剪贴板同步（方向/大小受限） |
| /peercap/notify/1.0.0 | request-response | 通知推送（限速 + 免打扰时段，默认关闭，见 6.4） |
| /peercap/plugin/<name>/1.0.0 | 由插件声明 | 第三方协议适配（WASM 沙箱） |

> 协议归属（v2.0）：tcp / udp / uds / serial / usb / httpapi / mqtt 七个传输转换协议的线上格式由基座项目 PeerFabric 维护（前缀沿用 /peercap/ 保持兼容）；其余业务协议由本系统维护。权威定义见《PeerFabric》附录B 与《详细设计》附录A。

### 8.2 报文信封

所有业务报文共用 CBOR 信封：

```text
Envelope {
  ver: 1,
  token_id: jti,
  nonce: u64 单调递增,
  ts: unix 秒,
  op: "print.submit" | "tcp.open" | "serial.data" | "fs.read" | ...,
  payload: 按 op 定义
}
```

防重放：Owner 维护 (token_id, nonce) 滑动窗口，拒绝已见 nonce；同时要求当前时间与 ts 偏差不超过 120 秒。

### 8.3 打印通道（含逐单确认）

```mermaid
sequenceDiagram
    autonumber
    participant G as Grantee
    participant PE as Owner 策略引擎
    participant PT as Owner 打印后端 CUPS/IPP
    G->>PE: print.submit 元数据 任务名/页数/色彩/双面
    PE->>PE: 令牌校验 + 配额检查
    alt confirm=per-job
        PE-->>G: pending 等待管理员确认
        Note over PE: 托盘弹窗显示对端/任务名/页数/彩色 允许或拒绝 超时默认拒绝
    end
    PE-->>G: accept
    G->>PT: 流式上传 IPP 任务报文 ipp-rs 编码
    PT->>PT: 提交本地队列/打印机 记录 job-id
    PT-->>G: job 事件 queued/completed/failed
    PE->>PE: 扣减每日 job 配额 + 写审计
```

实现要点：Grantee 用 ipp-rs 构造标准 IPP Print-Job（attributes 携带 copies、color、sides 等），经子流发送；Owner 解码后二选一落地——直接以 IPP 客户端转发到打印机 URI（免驱动、与平台无关），或交本机 CUPS 队列（lp/libcups）。无人值守场景可把该队列令牌的 confirm 配置为 silent，但默认值始终是 per-job。

### 8.4 TCP 端口通道

- `tcp.open {port, max_sessions}` → 校验 → 每个会话开一条子流；Owner 侧 `TcpStream::connect(host, port)` 后 `tokio::io::copy_bidirectional` 双向搬运，会话结束即审计一条记录。
- 默认仅允许 127.0.0.1 目标（防止把 Owner 内网整体暴露）；授予内网地址需在令牌中显式写 host 白名单。
- 带宽限制用 governor 令牌桶按 bandwidth_kbps 执行。

典型用例：Owner 机器上运行着仅监听 127.0.0.1:9090 的内部服务。Grantee 获得该端口的 tcp 令牌后，在本地执行 `peercap tunnel 127.0.0.1:9090 --via 李四`，即可在本机 9090 打开一个"远程端口镜像"，普通应用无感知地连接本地端口、流量实际经加密子流到达 Owner 侧服务；令牌到期或撤销时镜像自动关闭。

### 8.5 串口 / USB 通道

- 串口：`serial.open {path, baud, parity, stop_bits}`，参数必须落在令牌白名单内；数据帧原样透传（不做协议解析），Owner 可开启只读镜像审计。
- USB：nusb 枚举 VID:PID → 打开设备 → claim 指定 interface（互斥锁保证同一接口同一时刻至多一个授权会话）→ 控制传输/批量传输按 op 透传。USB 打印机类设备建议走 IPP 而非裸 USB，避免与本地驱动争抢。

### 8.6 文件目录通道

- 操作集：fs.browse / fs.read / fs.write / fs.mkdir / fs.rm，全部限定令牌根目录（沙箱）。
- 路径规范化：解析 `..` 与符号链接，realpath 归一后强制前缀校验，防穿越。
- 大文件：256 KiB 分块 + SHA-256 逐块校验 + 断点续传（以 jti + 路径 + 块序号定位）。
- 写操作默认要求 confirm=per-op，或只发放只读令牌。

---

## 9. 模块划分与代码目录

### 9.1 项目与 workspace 划分（v2.0：两个仓库）

按 1.4 的项目分解，crate 划分为两个仓库。基座 crate 族在 PeerFabric 仓库独立维护（详见《PeerFabric》第 8 章）：

**基座项目交付（PeerFabric 仓库）**：

| crate | 职责 | 依赖要点 |
| --- | --- | --- |
| fabric-node | Swarm 组装、发现/中继/打洞、连接与子流管理、连接状态机 | libp2p 全家桶 |
| fabric-convert | 协议转换引擎：Converter trait、注册表、统一帧与背压、tunnel 镜像、八类转换器（tcp/udp/uds/serial/usb/块流/httpapi/mqtt） | fabric-node、hyper、mqttbytes、tokio-serial、nusb、governor |
| fabric-tun | TUN 虚拟网卡数据面（L3，实验特性） | fabric-node、tun-rs、boringtun |

**本系统交付（peercap workspace）**：

| crate | 职责 | 依赖要点 |
| --- | --- | --- |
| peercap-core | 身份、令牌、策略引擎、配额、审计模型 | ed25519-dalek、ciborium |
| peercap-room | 房间生命周期、roster、邀请、TUN 密钥与成员策略 | fabric-node、fabric-tun、gossipsub |
| peercap-plugins | WASM 插件宿主、权限声明与沙箱管理 | wasmtime |
| peercap-channels | 通道的授权语义叠加层：Capability 约束注入、op 集与 ACL 模板、审计挂接（传输机制由 fabric-convert 提供） | peercap-core、fabric-convert、ipp、arboard |
| peercap-storage | SQLite 访问与迁移 | rusqlite |
| peercap-ipc | JSON-RPC 控制面接口定义与实现 | jsonrpsee、interprocess |
| peercap-ui | 托盘、通知、egui 窗口、审批弹窗 | egui、tray-icon、rfd、notify-rust |
| peercap-cli | clap 子命令 | clap |
| peercapd | 守护进程二进制入口（装配基座与上层组件） | 汇总以上 |
| peercap-android | uniffi 桥与 Kotlin 侧胶水 | uniffi-rs、fabric-node |

分层原则（v2.0 修订）：core 不依赖任何网络与基座细节（授权语义纯逻辑，便于单测）；**基座 crate 禁止反向依赖 peercap-\***（CI 编译期检查）；channels 只做 Capability → 转换器参数的语义适配，策略裁决永远落在 core::policy。这样 Android 侧可以只链入 core 与 fabric-node 的精简组合，桌面侧再叠加 channels 与 ui。

### 9.2 代码目录骨架

```text
peercap/                        # 本系统仓库（peercap workspace）
├── Cargo.toml
├── crates/
│   ├── peercap-core/
│   │   └── src/{identity.rs, token.rs, policy.rs, quota.rs, audit.rs}
│   ├── peercap-room/
│   │   └── src/{room.rs, roster.rs, invite.rs, tun_policy.rs}
│   ├── peercap-plugins/
│   │   └── src/{host.rs, sandbox.rs, registry.rs}
│   ├── peercap-channels/
│   │   └── src/{mod.rs, print/, capability.rs, tcp.rs, udp.rs, uds.rs,
│   │            serial.rs, usb.rs, fs.rs, httpapi.rs, mqtt.rs, clip.rs}
│   ├── peercap-storage/
│   │   └── src/{db.rs, migrations/}
│   ├── peercap-ipc/
│   │   └── src/{rpc.rs, schema.rs}
│   ├── peercap-ui/
│   │   └── src/{tray.rs, notify.rs, approve_window.rs, main_window.rs}
│   ├── peercap-cli/
│   │   └── src/main.rs
│   ├── peercapd/
│   │   └── src/main.rs        # 装配 fabric-* 与 peercap-* 组件
│   └── peercap-android/
│       └── src/lib.rs          # uniffi scaffold
├── android-app/                # Kotlin + Compose 原生 App
│   └── app/src/main/java/dev/peercap/...
├── deploy/
│   ├── peercapd.service        # systemd 单元
│   ├── relay.toml              # 自建中继/登记点配置
│   └── wix/                    # Windows MSI 工程
└── docs/

peerfabric/                     # 基座项目仓库（独立维护，见 1.4）
├── crates/
│   ├── fabric-node/            # 连接域（swarm/discovery/holepunch/relay）
│   ├── fabric-convert/         # 会话域 + 转换域（frame/registry/converters/）
│   └── fabric-tun/             # L3 数据面（实验）
└── fabric-cli/                 # 基座独立使用工具（tunnel/gw/relay）
```

> 基座经 git 依赖引入（锁定 rev，接口契约见《详细设计》附录F）；协议名与帧格式两仓库 CI 双向校验一致（《PeerFabric》附录C）。

---

## 10. 关键流程伪代码（Rust 风格）

### 10.1 令牌签发

```rust
pub fn issue_grant(
    owner: &Keypair, grantee: &PeerId, caps: Vec<Capability>,
    window: TimeWindow, gen: u64,
) -> Result<GrantToken> {
    let payload = GrantPayload {
        v: 1, jti: rand_hex12(),
        iss: owner.peer_id(), sub: *grantee,
        nbf: window.nbf, exp: window.exp, gen,
        caps,
    };
    let bytes = canonical_cbor(&payload)?;   // 规范 CBOR，签名防序列化歧义
    let sig = owner.sign_ed25519(&bytes)?;
    Ok(GrantToken { payload, sig })
}
```

### 10.2 通道鉴权中间件（策略引擎唯一裁决点）

```rust
pub async fn authorize(&self, env: &Envelope, tok: &GrantToken) -> Decision {
    if tok.sig_invalid(self.owner_pk)       { return Deny("签名无效"); }
    if tok.sub != env.from_peer             { return Deny("主体不匹配"); }
    if now() < tok.nbf || now() > tok.exp   { return Deny("时间窗外"); }
    if tok.gen != self.current_gen(&tok.sub) { return Deny("已被撤销（per-subject 世代，见 7.2/7.4）"); }
    if self.replay_seen(tok.jti, env.nonce) { return Deny("重放"); }
    if !self.quota.try_take(tok, &env.op)?  { return Deny("配额耗尽"); } // SQLite 事务原子扣减
    if tok.needs_confirm(&env.op) {
        match self.ui.ask(env.summary()).timeout(Duration::from_secs(60)) {
            Approve => Allow,               // 逐单确认通过
            _ => { self.quota.refund(tok, &env.op); Deny("人工拒绝/超时"); }
        }
    } else { Allow }
}
```

### 10.3 TCP 端口转发核心

```rust
async fn handle_tcp_session(
    mut stream: Stream, cfg: TcpCap, lim: RateLimiter,
) -> Result<()> {
    let mut up = TcpStream::connect((cfg.host.as_str(), cfg.port)).await?;
    copy_bidirectional_with_limit(&mut stream, &mut up, lim).await?;
    Ok(())  // 会话结束写一条 tcp.session 审计
}
```

### 10.4 打印任务落地（Owner 侧）

```rust
async fn handle_print_submit(
    meta: PrintMeta, mut body: Stream, tok: &GrantToken, backend: &PrintBackend,
) -> Result<JobId> {
    let ipp_req = read_ipp_request(&mut body).await?;  // ipp-rs 解码
    policy.check_print(&meta, tok)?;                   // 页数/彩色/双面约束
    match backend {
        PrintBackend::Direct(uri) => ipp_client::print_job(uri, ipp_req).await,
        PrintBackend::Cups => cups::submit_from_ipp(&ipp_req).await,
    }
}
```

### 10.5 房间能力校验（roster 即授权）

```rust
pub async fn authorize_room(&self, env: &Envelope) -> Decision {
    // 成员资格校验: 房主签名 roster + 房间世代匹配
    let Some(m) = self.roster.verify_member(&env.from_peer)
        .filter(|m| m.gen == self.room_gen)
    else { return Deny("非房间成员或资格已轮换"); };
    let Some(cap) = self.room_caps.matching(&env.op)   // 房间开放的能力
    else { return Deny("能力未对房间开放"); };
    if !self.quota.try_take_room(&m, cap)? { return Deny("房间配额耗尽"); }
    if cap.confirm_needed() { return self.confirm_or_refund(env, cap).await; } // 同 10.2
    Allow
}
```

### 10.6 总开关与紧急切断

```rust
pub async fn panic_stop(&self) -> Report {
    self.switch.set_global(false).await;         // L0 一票否决, 新子流直接拒绝
    let n = self.sessions.teardown_all().await;  // 拆除全部已建会话/子流
    self.listeners.unregister_all().await;       // 注销全部协议监听
    self.persist_switch_state(false)?;           // 切断状态落盘, 重启不自动恢复
    audit::log("panic", n);
    Report { closed: n }
}

pub async fn admit(&self, proto: &str, env: &Envelope) -> Decision {
    if !self.switch.global_on() { return Deny("总开关关闭"); }
    if !self.exposure.is_registered(proto) { return Deny("能力未登记"); }
    self.authorize(env).await                    // 进入第 7 章策略管线
}
```

---

## 11. 安全设计与威胁建模

### 11.1 传输与身份安全基线

- 全流量端到端加密（Noise XX / TLS 1.3），中继不可见明文；
- PeerId 与静态密钥强绑定，握手即身份认证，无口令、无 CA；
- 授权默认拒绝、能力默认不可见（identify 不回未授权清单）；
- 私钥存 OS keychain（keyring），密钥文件权限 0600 兜底；
- 逐操作 nonce + 时间戳防重放；配额 SQLite 事务原子扣减，防并发绕过；
- 审计日志哈希链，防事后篡改。

### 11.2 STRIDE 威胁建模清单

| 编号 | 类别 | 威胁场景 | 缓解措施 | 残余风险 |
| --- | --- | --- | --- | --- |
| S-1 | 仿冒 | 冒充 Owner PeerId 诱导连接 | Noise 握手验证静态密钥；rendezvous 记录短租约 | 无实质风险 |
| S-2 | 仿冒 | 伪造授权确认弹窗诱导管理员点允许 | 弹窗固定走系统通知通道 + 显示对端 PeerId 摘要与任务指纹；托盘图标常驻可辨 | 社会工程 |
| T-1 | 篡改 | 篡改令牌扩大权限 | Ed25519 签名覆盖规范 CBOR 全文，改一字节即失效 | 低 |
| T-2 | 篡改 | 重放历史报文重复打印/读文件 | nonce 滑窗 + 120 秒时间窗 | 低 |
| T-3 | 篡改 | 文件路径穿越读取沙箱外文件 | realpath 规范化 + 前缀强制校验 + 扩展名黑白名单 | 符号链接竞态（O_NOFOLLOW 缓解） |
| R-1 | 抵赖 | Grantee 否认曾打印/读取 | 审计日志含 jti、PeerId、op、资源、结果，哈希链防篡改 | Owner 端日志被本机管理员删除（支持异地导出） |
| I-1 | 信息泄露 | 中继/登记点窥探内容 | 端到端加密；rendezvous 仅存短租约地址；relay 仅转发密文 | 流量特征分析（时间/体积） |
| I-2 | 信息泄露 | fs 授权后被读走的内容二次泄露 | 7.4 边界提示 + 默认只读 + 流量配额 + 审计 | 已下载内容不可控（授予时明示） |
| I-3 | 信息泄露 | tcp 通道探测 Owner 内网 | 默认仅 127.0.0.1；host 白名单显式授权 | 白名单内服务被滥访（配额缓解） |
| D-1 | 拒绝服务 | Grantee 疯狂建会话耗尽 Owner 资源 | max_sessions + 令牌桶 + 每 Peer 并发上限 + 失败退避 | 分布式多账号（rendezvous 允许名单缓解） |
| D-2 | 拒绝服务 | relay 带宽耗尽 | relay v2 内建预留令牌与速率限制；按 PeerId 限额；可选 allowed_peers 名单准入（4.4） | 自建 relay 需容量规划（见第 12 章） |
| D-3 | 拒绝服务 | 逐单确认弹窗轰炸管理员 | 弹窗合并 + 审批队列 + 每来源每分钟上限 | 疲劳攻击（默认超时拒绝） |
| E-1 | 权限提升 | 串口写入控制 Owner 侧工控设备 | 串口写默认需逐单确认；设备只读属性标记 | 物理后果由 Owner 逐单确认承担 |
| E-2 | 权限提升 | 令牌转授权给第三方 | sub 绑定单一 PeerId；通道建立时重复验证来源 PeerId | 对端自愿共享本地访问的间接泄露 |
| S-3 | 仿冒 | 伪造 roster 冒充房间成员 | roster 由房主 Ed25519 签名，校验签名、成员 PeerId 与 room_gen | 低 |
| T-4 | 篡改 | 篡改 roster 扩大成员或能力 | 签名覆盖全文 + roster 版本单调递增 + room_gen 校验 | 低 |
| I-4 | 信息泄露 | 房间令牌外泄被非成员使用 | 令牌非凭证：Owner 侧实时校验来源是否在当前 roster | 房间元数据可见 |
| E-3 | 权限提升 | 被移除成员残留路由与缓存资格 | room_gen 轮换使旧资格失效；邻居按新 roster 撤销路由 | 移除通知到达前的短窗口 |
| T-5 | 篡改 | httpapi 路径越权（未授权的管理接口可达） | allow 列表精确到方法 + 路径模板；默认拒绝通配之外路径；代理层二次校验 | 通配符过宽（评审与测试用例缓解） |
| D-4 | 拒绝服务 | udp 通道被用作反射/放大跳板 | 仅出站转发、包速率与五元组限额、禁用广播/多播目标 | 低 |
| E-4 | 权限提升 | 恶意 WASM 插件越权访问资源 | wasmtime 沙箱 + deny-by-default host 函数 + 权限声明清单 + 插件签名白名单 | 沙箱逃逸零日（社区共担） |
| I-5 | 信息泄露 | 剪贴板同步带出密码/截屏等敏感内容 | 方向默认单向 + 大小上限 + 敏感内容检测 + 可选逐次确认 | 检测漏报（低上限缓解） |
| S-4 | 仿冒 | 总开关被绕过（私有协议路径） | 一切子流建立必须经暴露面登记检查；未知协议名直接拒绝；启动自检断言默认全关 | 低 |
| SC-1 | 供应链 | crate 投毒/恶意版本 | cargo-deny + cargo-audit + Cargo.lock 锁定 + 依赖白名单评审 | 零日漏洞（开源社区共担） |

### 11.3 审计日志

每条审计记录字段：`ts, direction, peer, jti, op, resource(queue/port/path/device), bytes, pages, decision, confirm_by`。SQLite 存储 + 哈希链（每条含前条哈希），`peercap audit export --since 7d` 导出 JSONL 供离线核查与留档。

---

## 12. 测试与部署运维

### 12.1 测试策略

| 层 | 手段 |
| --- | --- |
| 单元 | 令牌签发/验签/过期/撤销/重放全覆盖；策略引擎表驱动测试 |
| 集成 | 两节点 docker compose；CUPS 用官方容器起真实打印队列；打印用 ipp-rs 的 ipp-server 对拍；串口用 `socat pty` 虚拟对 |
| 网络矩阵 | netem 模拟丢包/限速；NAT 组合矩阵（full-cone/受限/对称 双方组合）；relay 强制回退路径 |
| 混沌 | 随机断网 30 秒重连、QUIC 连接迁移（切 Wi-Fi）、relay 宕机切换 |
| 房间 | 创建/邀请/移除全流程；roster 分叉合并；room_gen 轮换后旧成员立即失效；8 节点 mesh 打洞矩阵 |
| 通用通道 | tcp/udp/uds 转发正确性与超时；httpapi 路径 ACL 用例集（放行/拒绝/通配边界）；mqtt 主题 ACL |
| 总开关 | panic 后 300ms 内全部会话关闭；重启后仍关；L0-L3 分层开关矩阵 |
| 安全 | cargo-fuzz 模糊测试通道解析器；路径穿越用例集；重放用例集 |
| 性能 | tcp 通道吞吐目标 200Mbps 以上（本机回环基线 1Gbps）；打印单任务端到端（不含人工确认等待）小于 3 秒 |

### 12.2 部署形态

- 桌面：单二进制安装（exe/deb/rpm/app），首启生成身份并引导录入允许名单；
- 服务端：systemd unit（`peercapd --config /etc/peercap/relay.toml`），journald + JSON 滚动日志；
- 中继/登记点：同一二进制 `--role relay`，最小规格 1C/512M；带宽按"并发中继会话 × 平均码率"估算并预留 2 倍余量（经验参考：10Mbps 上行可支撑若干轻量串口/打印会话，不适合承载数百路 tcp 流量；生产建议独享带宽并设告警）；
- Android：APK 直装（无商店依赖，符合去中心化定位）。

### 12.3 升级与兼容

协议名带版本号（/1），新旧版本并行注册，能力通告时协商最高共同版本；令牌 v 字段向后兼容读取；数据库迁移用 peercap-storage 内建 migrations 目录管理。

### 12.4 可观测性与运维

- `peercap status --json`：当前连接、活跃通道、令牌余量、软件版本；
- `peercap audit export --since 7d --format jsonl`：审计导出；
- 日志：tracing JSON 滚动（按天 + 50MB 切割），ERROR/WARN 字段化便于告警接入；
- relay 侧：连接数、转发字节数输出周期性 JSON 快照，可用既有监控体系（如 node_exporter 自定义采集）拉取，不引入重运行时。

### 12.5 工程化与交付清单

代码托管采用单仓库（workspace 单仓），CI 覆盖三条流水线：检查流水线（fmt、clippy、cargo deny/audit、单元测试）；集成流水线（docker compose 起两节点与 CUPS 容器跑端到端用例）；发布流水线（cross 交叉编译三桌面目标 + Gradle 构建 APK，产物带版本号与 SBOM 清单入库）。每个版本的发布物包括：各平台二进制或安装包、变更日志、cargo-deny 合规报告、威胁建模清单的当版复核记录。

---

## 13. 实施路线（6 周里程碑）

| 周 | 目标 | 产出物 | 验收标准 | 交付归属（v2.0） |
| --- | --- | --- | --- | --- |
| W1 | 骨架与连通 | workspace、身份生成、Swarm 组装、mDNS + rendezvous 发现 | 两台真机跨 NAT 建立加密连接并互发 echo 流 | 基座 M1 + 上层（workspace/身份/存储底座） |
| W2 | 授权闭环（个人 + 房间） | 令牌签发/验签/撤销、auth 协议、策略引擎、CLI 授予/撤销、房间创建/邀请/roster 广播 | 未授权对端不可见；授权后可见；撤销 10 秒内生效；房间开放打印成员自动可用 | 上层（消费基座 M1 交付） |
| W3 | 打印通道 | print 协议、ipp-rs 集成、CUPS/IPP 直连后端、托盘逐单确认弹窗 | Windows 与 Linux 互共享打印全流程；确认超时默认拒绝 | 上层 |
| W4 | 通用转发 + 总开关 | tcp/udp/uds 通用通道 + 限速；serial 通道 + 波特率白名单；总开关/暴露面清单/紧急切断 | 端口映射吞吐达标；socat 虚拟串口对透传无错包；panic 后 300ms 全关且重启仍关 | 基座 M2（转换器/帧完整语义）+ 上层（开关语义） |
| W5 | 文件/剪贴板 + 网关 + 移动端 | fs 沙箱 + 分块续传；clip 通道；httpapi/mqtt 网关；uniffi 桥 + Compose 最小 App；TUN 云网实验（虚拟 IP 互通） | 断点续传验证；剪贴板方向/限额生效；智能设备按 ACL 可调；Android 可触发打印；房内虚拟 IP 互 ping 且成员退出后他端 IP 不漂移 | 基座 M3（网关/块流/USB/TUN）+ 上层 |
| W6 | 加固与发布 | 打洞/中继联调、fuzz、审计哈希链、cargo-deny、WASM 插件框架初版 + 示例插件、打包 MSI/deb/APK、使用文档 | 威胁清单全部缓解或列明残余；三平台安装包可用；示例插件在沙箱权限声明下可用 | 基座 M4（fuzz/NAT 矩阵/独立发布）+ 上层 |

基座 M1~M4 的细化交付与验收见《PeerFabric》第 10 章；两项目共用同一周轴，各周末做联合集成验收。收缩版（4 周）：合并 W4/W5，砍掉 Android、USB 通道、TUN 云网实验与插件框架，保留桌面三通道、总开关与基础房间能力（基座相应裁剪至 M1 + M2，转换器仅 TcpForward）。W6 后专项：私钥加密备份与迁移（《详细设计》13.1，评审行动项 F-S4-04 归属落定）；设备组主体（Subject::Group）按用户反馈评估立项（《详细设计》3.3 已备演进设计草案，评审 F-S4-02）。

---

## 14. 风险与开放问题

1. **Android 后台保活**：厂商 ROM 杀后台差异大，需前台服务 + 电池优化白名单引导；Doze 模式下长连接心跳策略在 W5 实测定版。
2. **对称 NAT 打洞率**：双方均为对称 NAT 时 dcutr 成功率低，只能依赖 relay；自建 relay 带宽成本按团队规模预算。
3. **打印机 IPP 兼容性**：部分厂商固件对 IPP 扩展属性支持不全，W3 需真实打印机矩阵（至少 HP/兄弟/佳能各一）回归。
4. **USB 独占冲突**：claim interface 与本机已加载驱动争抢（如 U 盘自动挂载），提供方 UI 需明确"共享中"状态，并默认排除存储类设备。
5. **许可证合规**：serialport-rs（MPL-2.0）按文件级隔离使用即可；CUPS 以所选版本许可为准；uniffi 生成代码含 MPL 头需保留声明；发布前出 cargo-deny 报告归档。
6. **nusb Android 支持**：仍在评估，必要时 Android 侧 USB 通道降级为"仅消费、不提供"。
7. **房间规模的 gossip 开销**：roster 广播与心跳按成员数线性增长，房间规模建议控制在 32 台以内；更大规模需引入房内汇聚点（列为后续演进）。
8. **TUN 模式权限门槛**：桌面端创建虚拟网卡需管理员权限，Android 需 VpnService 授权，部分企业终端管控会拦截；故 L3 云网定位为可选实验特性，默认走应用层房间通道。
9. **插件生态安全**：WASM 沙箱逃逸属低概率高危害事件；上线初期仅加载官方签名插件，第三方插件走白名单审批，并建立漏洞披露与响应渠道。
10. **剪贴板等基础通道误用**：剪贴板天然承载密码、截屏等敏感内容，默认单向 + 低大小上限；企业场景建议叠加 DLP 策略（列为后续演进）。
11. **一人多设备的授权体验**（评审 F-S4-02，v2.1 由登记升级为演进设计指引）：授权主体当前是设备（PeerId），一人多设备需逐一授权；演进设计草案已备于《详细设计》3.3——新增 `Subject::Group` 设备组主体（组为 Owner 侧设备集合，可取 roster 子集；组世代复用 per-subject 机制，组内增删设备即时失效旧组令牌；十二步管线仅第 3/5 步局部扩展，零特权代码路径），W6 后按用户反馈评估立项，不在 W1~W6 交付范围。
12. **基座独立发布的兼容承诺**：PeerFabric 自 M4 起提供 semver 承诺，破坏性变更须提前一个里程碑通告；两仓库协议名/帧格式由 CI 双向校验（《PeerFabric》附录C），同步成本可控。

---

## 附录A 术语表

| 术语 | 含义 |
| --- | --- |
| PeerId | libp2p 节点身份，由静态 Ed25519 公钥哈希而来 |
| mDNS | 局域网多播 DNS，零配置发现同网段节点 |
| Rendezvous | 登记点协议，节点登记地址供他人发现（本项目自建） |
| Circuit Relay v2 | libp2p 中继协议，打洞失败时转发加密流量 |
| autonat / dcutr | NAT 状态自动探测 / 经中继打洞升级直连 |
| QUIC | 现代加密传输协议，支持连接迁移与多路复用 |
| Noise | 轻量加密握手框架，libp2p 默认安全通道 |
| IPP | 互联网打印协议，CUPS/Windows/打印机均支持的标准打印协议 |
| CUPS | Linux/macOS 打印系统（OpenPrinting 维护） |
| PAKE | 口令认证密钥交换（Wormhole 配对码方案的基础） |
| STRIDE | 威胁建模分类法：仿冒/篡改/抵赖/信息泄露/拒绝服务/权限提升 |
| gen（世代） | Owner 端按授权主体（PeerId/房间）各自维护的单调计数器，撤销某主体时仅推进其 gen、即时失效该主体全部旧令牌 |
| 房间（Room） | 由房主创建的封闭逻辑网络，成员自动获得房内开放能力的使用权 |
| roster | 房主签名的房间成员名单文档，经 gossipsub 广播 |
| room_gen | 房间世代计数器，成员或能力变更时递增，旧资格立即失效 |
| TUN | 虚拟网卡设备，用于可选的 L3 云网（虚拟 IP 互通） |
| gossipsub | libp2p 发布订阅协议，用于 roster 广播与成员心跳 |
| 总开关 | 端点一切对外能力的唯一出入口开关，一票否决且切断状态持久 |
| 暴露面清单 | 当前端点所有对外能力、开放对象与策略用量的实时视图 |
| UDS | Unix Domain Socket，本机进程间通信 socket，可作转发目标 |
| WASM 插件 | 以 WebAssembly 沙箱运行的第三方协议适配插件 |
| arboard | Rust 跨平台剪贴板库 |
| PeerFabric（基座） | 端间通信协议转换共享基座平台，独立立项（见 1.4），交付 fabric-node / fabric-convert / fabric-tun |
| fabric-node / fabric-convert / fabric-tun | 基座 crate：连接域 / 会话+转换域 / L3 数据面 |
| Gate 挂钩 | 基座暴露的准入回调接口；本系统策略引擎为其实现，未注册时基座默认拒绝 |
| Converter（转换器） | 基座的资源共享双向适配器；本系统 ChannelHandler 在其上叠加 Capability 语义 |
