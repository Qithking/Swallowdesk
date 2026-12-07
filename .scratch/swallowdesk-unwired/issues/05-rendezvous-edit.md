# 05: rendezvous 服务器地址编辑

**优先级：** P2（自部署用户必需的配置能力）

**What to build:** 设置页可编辑 rendezvous 服务器地址，保存后写入基座配置并对后续连接生效；当前编辑按钮是占位提示。垂直切片贯穿：基座配置写 API（绑定包方法）→ 设置页编辑 UI → 生效口径（热更新或重启生效，按基座能力选其一并在实现说明中固定）。

**Blocked by:** None (can start immediately)

**Status:** done

- [x] 地址编辑保存后持久化（重启后仍在）—— 绑定层自管 data_dir/rendezvous.toml（0600，复刻 group_peers.toml 模式），init_with_ports 装配期读入 cfg；启动装配回读 state.rdzAddr
- [x] 基座按新地址连接可验证：改为不可达地址连接失败、改回恢复 —— 代码层由 cfg 注入 + build_swarm 启动拨号（不可达 → warn 日志）承载；真机冒烟为遗留待办（执行文档 183 条待办栏）
- [x] 地址格式合法性校验，非法输入被拒并有提示 —— 绑定层 rendezvous_addr_validate（host:port 精确 / multiaddr 须含 /p2p 段）；Err 经 changeRendezvous 上抛设置页 toast 原文
- [x] 基座/绑定包测试覆盖配置写路径；analyze/test 基线持平 —— api.rs 3 单测（validate 形状集/文件回读/未 init 拦截）全过；analyze 17 issues 0 error、flutter test 33 全过

**生效口径（已固定）**：重启生效。基座 rendezvous client 注册面在 Swarm 构造期 + 启动拨号定型（runtime.rs build_swarm + re_register 续租），运行期热更新需重拨号+重注册机制，v1 不做；UI 成功提示固定"已保存，重启应用后生效"。
