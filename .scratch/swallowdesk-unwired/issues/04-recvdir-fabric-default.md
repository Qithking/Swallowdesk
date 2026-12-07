# 04: 接收目录基座默认值

**优先级：** P1（配置面与基座失真）

**What to build:** 应用启动时从基座读取默认接收目录并填充设置页与传输落盘；当前设置页显示的是 UI 层写死的固定路径，与基座真实默认不对齐——用户按显示路径找文件可能找不到。

**Blocked by:** None (can start immediately)

**Status:** done

- [x] 首启设置页显示基座真实默认接收目录（基座未加载时空数据源兜底显示占位）——批次②装配恢复已实现（fab.getRecvDir() 绝对路径 + SharedPreferences 覆盖 + demo 占位回退）
- [x] 传输落盘按该目录真实生效（文件落到位）——files.rs open_fn recv_dir_now() 已实现
- [x] 用户修改后持久化并即时生效（走现有目录变更链路）——changeRecvDir setRecvDir + sp 持久化已实现
- [x] analyze/test 基线持平——补 files.rs recv_dir 链路单测（cargo test 通过）
