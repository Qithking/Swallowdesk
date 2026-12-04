#!/usr/bin/env bash
# macOS 动态库构建（批次 4 起单仓自足：基座 FFI 经 vendor/ 静态链接，不再跨仓构建）
# 编译本仓绑定 crate fabric_flutter（Cargo 依赖面零基座 crate，FR-BIND-06 新口径），
# 产物归位 target/release/（pbxproj "Bundle Framework" phase 按 ../target/release/ 引用嵌入 app bundle）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DYLIB="$ROOT/target/release/libfabric_flutter.dylib"

# 基座 FFI 静态库前置检查（vendor/ 不入 git；build.rs 亦 fail-fast，此处提前给出可操作提示）
if [ ! -f "$ROOT/native/fabric_flutter/vendor/libfabric_ffi.a" ]; then
  echo "缺少基座 FFI 静态库 native/fabric_flutter/vendor/libfabric_ffi.a" >&2
  echo "请先执行 scripts/build_fabric_ffi.sh（本地源码构建），或按 CI 口径下载基座" >&2
  echo "fabric-ffi-{tag}-universal-apple-darwin.zip 解压至 native/fabric_flutter/vendor/" >&2
  exit 1
fi

cargo build -p fabric_flutter --release --manifest-path "$ROOT/Cargo.toml"

ls -l "$DYLIB"
echo "OK: fabric_flutter dylib 已就绪（flutter run / Xcode 构建时经 Bundle Framework phase 嵌入）"
