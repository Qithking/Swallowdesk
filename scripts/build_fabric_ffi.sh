#!/usr/bin/env bash
# 构建 SwallowP2p 基座 fabric-ffi 静态库并拷入上层 vendor/（批次 2：静态合并消费口径）
#
# 用法：
#   scripts/build_fabric_ffi.sh            # debug（本地开发迭代快）
#   scripts/build_fabric_ffi.sh --release  # release（flutter build macos / 发布口径）
# 环境变量：
#   FABRIC_BASE_DIR  基座仓库路径（缺省 ~/code/codeBuddy/SwallowP2p）
set -euo pipefail

BASE_DIR="${FABRIC_BASE_DIR:-$HOME/code/codeBuddy/SwallowP2p}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$SCRIPT_DIR/../native/fabric_flutter/vendor"

PROFILE="debug"
ARGS=()
if [[ "${1:-}" == "--release" ]]; then
  PROFILE="release"
  ARGS=(--release)
fi

[[ -d "$BASE_DIR" ]] || { echo "基座仓库不存在: $BASE_DIR（设 FABRIC_BASE_DIR 覆盖）" >&2; exit 1; }

echo "==> cargo build -p fabric-ffi ($PROFILE)"
(cd "$BASE_DIR" && cargo build -p fabric-ffi "${ARGS[@]}")

SRC="$BASE_DIR/target/$PROFILE/libfabric_ffi.a"
[[ -f "$SRC" ]] || { echo "静态库未产出: $SRC" >&2; exit 1; }

mkdir -p "$DEST"
cp "$SRC" "$DEST/libfabric_ffi.a"
echo "==> OK: $SRC → $DEST/libfabric_ffi.a（$(du -h "$DEST/libfabric_ffi.a" | cut -f1)）"
