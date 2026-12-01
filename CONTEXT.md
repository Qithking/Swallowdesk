# Context

## Glossary

| Term | Meaning | Notes |
|---|---|---|
| 基座 | SwallowP2p（PeerFabric），Rust 基础包；不含 UI，唯一操作面 = CLI | 上层一切能力经基座 API/事件消费（分层口径见基座 requirement v0.2） |
| fabric_flutter | 基座侧独立绑定包：flutter_rust_bridge 注解层 + Dart 包（FFI 绑定 / 事件 Stream / GateProxy / 平台脚手架），随基座发布、独立 semver | 在册 PFA 第 6 章 / FR-BIND-01~07；开工待办 AC-BIND-01 |
| 演示断层 | UI 已有需求但基座无承载协议的能力：传输页消息发送（文件/语音/表情/文字）、首页固定口令 | 显式标注为演示层数据，禁止 echo/tcp 临时承载，待基座协议排期后平滑替换 |
| GateProxy 读面 | 绑定包对基座权限/状态数据的只读代理（allow 条目、组视图、使用统计） | 对齐基座 peers/status 查询面与 usage 四元组 |
| 双 TTL | 使用 TTL（按消费端墙钟，到点硬断）+ 共享 TTL（条目级自动回收） | 基座 AllowEntry 语义；UI 的"续期/回收"对应 allow renew 与条目回收 |
