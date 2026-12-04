#!/bin/sh
# FR-BIND-06 绑定包依赖审计（本地与 CI 同口径；批次 4 起绑定包在 Swallowdesk 仓，脚本随之迁入）
# ① Dart 侧：packages/fabric_flutter 不得依赖 peercap 侧任何 Dart 包
# ② Rust 侧：native/fabric_flutter 仅 FFI 声明（src/ffi/ extern "C"），
#    不依赖基座任何 crate（含 fabric facade / fabric-ffi）——FFI 为链接期二进制依赖，不进 Cargo 依赖图
set -eu
cd "$(dirname "$0")/.."

fail=0

# ① Dart 依赖审计：pubspec.yaml / pubspec.lock 全文检索 peercap 字样（覆盖 hosted/git 路径）
echo "[audit] Dart 侧：packages/fabric_flutter 依赖清单检索 peercap ..."
if grep -ri 'peercap' packages/fabric_flutter/pubspec.yaml packages/fabric_flutter/pubspec.lock; then
  echo "[audit] FAIL：Dart 依赖清单出现 peercap 侧包（FR-BIND-06 反向依赖禁止）"
  fail=1
else
  echo "[audit] PASS：无 peercap Dart 包依赖"
fi

# ② Rust 依赖审计：cargo tree 直接依赖不得出现基座任何 crate（黑名单 = 基座 crate 全族）
echo "[audit] Rust 侧：cargo tree -p fabric_flutter --depth 1 ..."
tree=$(cargo tree -p fabric_flutter --depth 1)
echo "$tree"
for bad in fabric fabric-node fabric-convert fabric-tun fabric-ffi; do
  if printf '%s\n' "$tree" | grep -q "$bad v"; then
    echo "[audit] FAIL：绑定 crate 直接依赖基座 crate：$bad（应为链接期二进制依赖）"
    fail=1
  fi
done

# ③ 正向检查：FFI 声明层在位（src/ffi/ extern "C" 声明 + build.rs 静态链接 libfabric_ffi）
if ls native/fabric_flutter/src/ffi/mod.rs >/dev/null 2>&1 \
  && grep -rq 'extern "C"' native/fabric_flutter/src/ffi/; then
  echo "[audit] PASS：FFI 声明层在位（src/ffi/ extern \"C\"）"
else
  echo "[audit] FAIL：未找到 FFI 声明层（src/ffi/），绑定包缺失基座接入面"
  fail=1
fi
if grep -q 'libfabric_ffi' native/fabric_flutter/build.rs; then
  echo "[audit] PASS：build.rs 静态链接 libfabric_ffi 在位"
else
  echo "[audit] FAIL：build.rs 未声明 libfabric_ffi 静态链接"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "[audit] FR-BIND-06 审计未通过"
  exit 1
fi
echo "[audit] FR-BIND-06 审计通过"
