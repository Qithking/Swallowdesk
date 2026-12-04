# Changelog

## Unreleased

### BREAKING —— 绑定消费形态变更（批次 2/3，C ABI 静态链接）

- 绑定层（native/fabric_flutter）从跨仓源码依赖（path → SwallowP2p/crates/fabric）切换为**基座 FFI 二进制静态链接**：build.rs 按 FABRIC_FFI_DIR / vendor/ 查找 libfabric_ffi.a（缺文件 fail-fast）；新增 src/ffi/ 适配层（extern 声明 / 句柄 RAII / FfiStream 流适配 / 本地 DTO 契约对拍）。
- CI 发布不再 checkout 兄弟仓：改按 `FABRIC_FFI_TAG` 从基座 GitHub release 下载 fabric-ffi-{tag}-universal-apple-darwin.zip，构建前 cargo test --lib 校验 ffi_version ABI 号。
- 协议知识零复制：帧编解码 / Gate / 组协议权威全部在基座二进制内，FRB 注解面（Dart API）冻结不变。

### 包体积减重（2026-12-04，执行文档 146/147 条）

- 中文字体 NotoSansSC 三字重子集化 24M→5.7M + 等宽 JetBrainsMono 四字重子集化 0.8M→0.46M（GB2312 全量 + ASCII + UI 符号，覆盖零缺失，缺字回退系统字体）。
- 构建默认 arm64-only（`flutter config --enable-macos-arm64-only`，本机级配置）；release 产物 83.4M→40.0M。Intel 包按分架构策略由 CI 未开该开关的 runner 构建，两包分发。
- flutter build 增加 `--obfuscate --split-debug-info=build/symbols/{arch}-rel`（符号文件随版本留档，崩溃栈还原依赖）。
