# 设计文档：连接发现降级链（修复 NET-001「未发现设备」误报）

> 日期：2026-12-08　状态：待用户确认
> 需求登记：执行文档.md「2026-12-08 连接失败 NET-001 业务逻辑问题」
> 用户裁决（已确认口径）：
> 1. mDNS 默认开启（推翻 FR-DISC-01「发现开关默认关」）；
> 2. 不考虑会合（rendezvous）服务器，应用本质是点对点：mDNS → P2P 打洞 → 中继兜底；中继可用全球公开地址；
> 3. 跨网段发现走公共 DHT（Kademlia）发布/查询 + 内置公共 relay 地址集兜底，打洞（autonat+dcutr）为建连主路径。

## 1. 根因（已取证）

NET-001「同网段未发现设备」在跨网段场景必然误报，根因三层：

| 层 | 事实 | 位置 |
|---|---|---|
| 基座 DHT 是死的 | kad 事件仅 `tracing::debug!`，无 `kad.add_address` / `kad.bootstrap()` / `put_record` / `get_providers` 接线；即使 `dht=true` 也不入网、不发布、不查询 | runtime.rs:681（fabric-node） |
| 基座无按需发现 API | FFI 面无「给定 PeerId 主动查询」入口；rendezvous 仅注册成功瞬间 discover 一次，对端后上线永不重查 | runtime.rs:615-626 |
| 绑定层无降级链 | connect 阶段1 只轮询 known_peers（100ms），deadline 到未命中即报 NET-001，不再尝试任何其他发现/建连途径 | api.rs:596-600（fabric_flutter） |

另有可发现性缺口：mDNS 默认关（NodeConfig default + Dart discover 默认 false）+ 未配登记点 = 双重不可达。

## 2. 目标链路（降级链）

```
connect(short_id, timeout_secs)
  阶段1 发现（窗口 = min(30s, timeout×60%)）
    ① mDNS 同网段发现（默认开）               ──命中→ known_peers
    ② mDNS 等待期间并行触发 DHT 查询（新增）  ──命中→ kad get_record → 地址回流 known_peers
  阶段2 建连（窗口 = 剩余时间）
    ③ dial LAN 优先地址 → QUIC 直连 / dcutr 打洞（autonat 探测 NAT）
    ④ 打洞失败 → relay 中继兜底（公共 relay 地址集构造 /p2p-circuit 拨号）
  阶段3 验证（AUTH，既有逻辑不变）
```

**关键设计决策：DHT 查询命中统一回流 `add_known_peer`**。绑定层既有 `known_peer_wait` 100ms 轮询无需感知 DHT——mDNS 与 DHT 两条发现源都汇入同一张表，connect 阶段1 改动最小（未命中→触发查询→继续等，而不是报错）。

## 3. 基座改动（SwallowP2p / fabric-node）

### D1. NodeConfig 增参（config.rs）
- `dht_bootstrap: Vec<String>`：DHT 引导节点 multiaddr 列表；**默认 = 内置公共列表（libp2p/IPFS 官方 bootstrap）**，可被配置覆盖（大陆 DNS 污染时用户自定义可达节点）。
- `relay_addrs: Vec<String>`：公共 relay 节点列表（multiaddr 含 /p2p/<PeerId>）；默认 = 内置公共列表，可覆盖。
- `dht_publish_interval_secs: u64`：地址重发布周期，默认 1800（30min）。
- `dht_record_ttl_secs: u64`：发布记录 TTL，默认 7200。
- 默认值翻转：`mdns: false→true`、`dht: false→true`（对应 FR-DISC-01 口径更新，写回需求文档）。
- 发现节 `DiscoverySection` 同步补字段；`to_node_config` 透传。

### D2. DHT 接线（runtime.rs 事件循环）
1. **启动引导**：`build_swarm` 后（或 spawn_loop 开头）对 `dht_bootstrap` 逐条 `swarm.dial`（地址须含 /p2p 段）；`ConnectionEstablished` 且对端支持 kad 协议（identify protocols 含 /ipfs/kad/1.0.0）时 `kad.add_address(peer, addr)` + 首次 `kad.bootstrap()`。
2. **identify 喂路由表**（libp2p 标准模式）：Identify Received 时对每个 listen addr 调 `kad.add_address`——既有该事件分支，加一行。
3. **自发布**：定时器（publish_interval）+ listen_addrs 变化触发：`kad.put_record(Record{ key = "/fabric/dev/<self PeerId>", value = 地址清单 JSON, ... })`。地址清单 = 本机 listen_addrs + 每个 `relay_addrs` 节点构造的 circuit 地址 `/…relay…/p2p/<relayPeer>/p2p-circuit/p2p/<self>`。LAN 地址排前（复用 insert_lan_first 口径）。
4. **查询响应回流**：`Kademlia(OutboundQueryProgressed(QueryResult::GetRecord(Ok(rec))))` → 解析 value 地址清单 → 逐条 `add_known_peer(对端PeerId, addr)`；`BootstrapOk/StartProvidingOk/PutRecordOk` → debug 日志；`OutboundQueryProgressed(GetRecord Err(Timeout/NotFound))` → debug 日志（供绑定层文案判断无需感知）。
5. **kad 模式**：保持 Mode::Server（put_record 发布需要）；风险注明（见 §7）。

### D3. 按需发现 API（node.rs + FFI）
- 新增 `FabricNode::dht_lookup(&self, peer_id: &str) -> Result<(), FabricError>`：经 cmd 通道触发 `kad.get_record(RecordKey("/fabric/dev/<peer_id>"))`（查找窗口取 `dht_lookup_timeout_secs`，默认 20s；由 kad 事件回流结果，函数本身只投递）。
- 基座原生 FFI 头（fabric-ffi）暴露 `ffi_dht_lookup(node, peer_id, err_out)`——无返回值，结果经 known_peers 间接可得。

### D4. relay 兜底拨号
- `Command::Dial` 幂等拨号失败（OutgoingConnectionError）后，运行时尝试 `relay_addrs` 构造 circuit 地址（`<relay>/p2p/<relayPeer>/p2p-circuit/p2p/<target>`）逐条 dial（同一窗口内）。既有 relay client transport 已装配（behaviour.rs / build_swarm or_transport），无需新传输。
- dcutr 打洞：既有行为自动执行（relay 建立后打洞升级，成功后迁移直连）——无需改动，验证即可。

### D5. 事件面
- 新增 NodeEvent::DhtPublished / DhtLookupDone（可选，观测用；文案判定不依赖）。

## 4. 绑定层改动（Swallowdesk / native/fabric_flutter + Dart）

### B1. connect 降级链（api.rs connect）
- 阶段1 改造：`known_peer_wait` deadline 到未命中时：
  1. 发起 `ffi_dht_lookup(short_id→完整 PeerId 反查)`（首次未命中即触发，全窗口一次）；
  2. 继续轮询 known_peers 至**发现窗口 deadline**（`min(30s, timeout×60%)`）；
  3. 命中 → 走既有阶段2（ffi_dial + wait_connected + wait_verified，剩余时间）；
  4. 全程未命中 → 报新文案（§6 文案矩阵）。
- `peer_addr_of`（rc_control/模块拨号）与 `group_join` 复用同一降级（抽公共函数）。

### B2. init 配置（api.rs init_with_ports）
- cfg json 增 `"dht": true`（显式，防基座默认漂移）；bootstrap/relay 地址集不传（走基座内置默认），预留 settings 覆盖通道（后续批次，本次不做 UI）。

### B3. FFI 声明
- dto/ffi 增 `ffi_dht_lookup`（含 ABI 断言 assert_abi 更新）。

### B4. 错误码与文案
- 新增段位 **NET-002 = 已发现但建连失败**（发现命中后 dial/打洞/中继全败，窗口耗尽）。
- repository.dart 段位解析补 NET-002。

### B5. Dart 面
- `main.dart`：`discover` 默认 `false→true`（_mdnsKey 未设置时）。
- `settings_page.dart`：移除「登记点 rendezvous」行 + `_editRendezvous` 对话框（L128-132、L294-327）。
- `main.dart`：移除 `rdzAddr` state 字段、`changeRendezvous`、init 链 rdzAddr 恢复（L100-101、L363-371、L548-550）；`repository.dart` 移除 `rendezvousAddr/setRendezvousAddr` Dart 侧方法。
- **基座 rendezvous 能力保留不删**（api.rs rendezvous_load_from/set/get 保留：后端能力不裁撤，仅 UI 不暴露；rendezvous.toml 已存在文件继续生效）。

## 5. 超时分配

| 窗口 | 取值 | 说明 |
|---|---|---|
| 总窗口 | `timeout_secs`（既有 connect 参数，UI 现值 90s） | 不变 |
| 阶段1 发现 | `min(30s, 总×60%)` | mDNS + DHT 查询并行；DHT lookup 内部超时 = 发现窗口−5s |
| 阶段2 建连 | 剩余时间（≥30s） | dial→打洞→中继共享 |
| 阶段3 验证 | 剩余时间 | 既有 wait_verified 逻辑 |

## 6. 错误文案矩阵

| 场景 | 段位 | 文案 |
|---|---|---|
| mDNS+DHT 全程未命中 | NET-001 | `未发现设备 {id}：对端可能未运行，或两端均无法接入发现网络（局域网广播 / 公共 DHT）。请确认对端在线、网络可访问公网` |
| 发现地址但直连/打洞/中继全败 | NET-002 | `已发现设备 {id} 但连接失败：直连与 NAT 打洞均未成功，中继不可用。请检查防火墙或网络限制` |
| 连接建立但口令验证超时 | 既有 NET-001 段位改 AUTH 语义段位 | `口令验证等待超时（对端未完成准入）`——沿用现文案，段位改挂 AUTH（具体落点实施时按现错误表对齐） |
| 口令被拒 | AUTH-001 | 不变 |
| 组加入未发现 G 节点 | NET-001 | `未发现组 {id}：G 节点可能未运行，或两端均无法接入发现网络` |

## 7. 风险与注明

1. **大陆可达性**：内置公共 DHT bootstrap / relay 列表在部分网络环境可能不可达（DNS 污染/封锁）。缓解：a) 全部参数可配置覆盖；b) mDNS 与 LAN 直连不依赖公网；c) 文案矩阵提示用户检查网络。
2. **kad Server 模式承载公网流量**：接入公共 IPFS DHT 网络后，本节点会参与路由并存储他人 record（MemoryStore 有容量上限）。记录 key 用 `/fabric/dev/` 应用专属命名空间，避免语义冲突；流量影响在观测后决定是否调 Mode/限流（后续批次）。
3. **公共 relay 实际可用性**：公共 relay 需节点开启 relay 服务角色；内置列表挑选长期在线的公共 relay，全不可用时文案明确回落 NET-002 提示，不静默失败。
4. **回归影响**：ac2_auth_connect 分支3「对端离线→NET-001」断言 `contains("NET-001")` 仍兼容；双实例发现测试需验证 DHT 回流路径（需外网，测试环境无外网时降级为单元级断言 + 手动联调清单）。

## 8. 回归测试

- 基座单测：config 默认值（mdns/dht=true、bootstrap 非空）、circuit 地址构造、record value 序列化/反序列化、GetRecord 回流 add_known_peer（内存 kad 直调）。
- 基座双实例（有网环境）：A 发布 + B lookup → B known_peers 出现 A 地址 → dial 连通（手动联调清单项）。
- 绑定层测试：connect 全败文案分段（未发现 vs 建连失败）；peer_addr_of/group_join 降级复用；rendezvous get/set 保留回归。
- Dart：settings 页无登记点行；discover 默认 true；NET-002 段位解析。
- 现有 45+ 项测试全绿为验收线。

## 9. 实施顺序（小步提交）

1. 基座 D1（参数+默认翻转+文档口径）→ cargo test；
2. 基座 D2+D3（kad 接线 + lookup API + FFI）→ cargo test；
3. 基座 D4（relay 兜底拨号）→ cargo test；
4. 绑定层 B3+B1+B2+B4（FFI + connect 降级 + 文案）→ cargo test（绑定层）；
5. Dart B5（默认值翻转 + UI 移除 + NET-002）→ flutter analyze/test；
6. 双实例手动联调（同网段 mDNS / 跨网段 DHT / 中继兜底三分支）。
