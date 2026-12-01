#!/usr/bin/env bash
# 批次① macOS 动态库构建（backend-integration plan 批次①步骤5）：
# 编译基座绑定 crate 并确认产物存在；Xcode "Bundle Framework" phase 从
# ../SwallowP2p/target/release/libfabric_flutter.dylib 直接引用嵌入 app bundle。
set -euo pipefail

# 仓库根 = 本脚本上级的上级（Swallowdesk/scripts -> codeBuddy 根）
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DYLIB="$ROOT/SwallowP2p/target/release/libfabric_flutter.dylib"

cargo build -p fabric_flutter --release --manifest-path "$ROOT/SwallowP2p/Cargo.toml"

ls -l "$DYLIB"
echo "OK: fabric_flutter dylib 已就绪（flutter run / Xcode 构建时经 Bundle Framework phase 嵌入）"
