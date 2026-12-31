#!/bin/bash
# 在 Apple Silicon Mac（云 Mac）上构建 fix-display 版 macOS 27.3 package。
# 用法:  bash build_on_mac.sh [工作目录]
# 默认工作目录: ~/sheng-build
set -euo pipefail

WORK="${1:-$HOME/sheng-build}"
DEVICE_REPO="https://github.com/chenjichang0712/UniXNU-sheng.git"
DEVICE_BRANCH="fix-display"
UNIXNU_REPO="https://github.com/UniXNU/UniXNU.git"
NATIVEMETAL_REPO="https://github.com/UniXNU/NativeMetal.git"
UEFI_REPO="https://github.com/UniXNU/uefi-sheng.git"
UNIXNU_SHA="114d5fa7cfd0a8108a5c40e95dea0fd6c6aa1197"
NATIVEMETAL_SHA="2ff51c48d99817a3ae586108388e8a3af4cd219b"
UEFI_SHA="f8cd5789f33614fabee0901fbb512b050efbaa58"

log() { printf '\n========== %s ==========\n' "$*"; }

log "1/7 检查环境"
[ "$(uname -s)" = "Darwin" ] || { echo "必须在 macOS 上运行"; exit 1; }
[ "$(uname -m)" = "arm64" ] || { echo "必须是 Apple Silicon（arm64），不支持 Intel Mac"; exit 1; }
sw_vers
df -h "$HOME" | tail -1
command -v git >/dev/null || { echo "缺少 git（xcode-select --install）"; exit 1; }
command -v brew >/dev/null || { echo "缺少 Homebrew：请先安装 https://brew.sh"; exit 1; }
command -v python3 >/dev/null || { echo "缺少 python3（xcode-select --install 或 brew install python）"; exit 1; }

XCODE_DEV=""
if [ -d "/Applications/Xcode_26.6.app/Contents/Developer" ]; then
  XCODE_DEV="/Applications/Xcode_26.6.app/Contents/Developer"
else
  LATEST_26=$(ls -d /Applications/Xcode_26.*.app 2>/dev/null | sort -V | tail -n 1 || true)
  if [ -n "$LATEST_26" ] && [ -d "$LATEST_26/Contents/Developer" ]; then
    XCODE_DEV="$LATEST_26/Contents/Developer"
  elif [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    XCODE_DEV="/Applications/Xcode.app/Contents/Developer"
  fi
fi
[ -n "$XCODE_DEV" ] || { echo "没找到 Xcode：请先从 App Store 安装 Xcode 26（约 10GB+）"; exit 1; }
export DEVELOPER_DIR="$XCODE_DEV"
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version

log "2/7 安装 Homebrew 依赖（约 10–20 分钟，取决于网速）"
export HOMEBREW_NO_AUTO_UPDATE=1
brew install dtc llvm lld cmake mtools ninja bison pkgconf rustup blacktop/tap/ipsw unifdef zstd openssl@3 glslang
LLVM_PREFIX=$(brew --prefix llvm)
LLD_PREFIX=$(brew --prefix lld)
BISON_PREFIX=$(brew --prefix bison)
export PATH="$HOME/.cargo/bin:$BISON_PREFIX/bin:$PATH"
TOOLCHAIN_DIR="$WORK/uefi-toolchain"
mkdir -p "$TOOLCHAIN_DIR"
for n in clang llvm-lib llvm-rc llvm-nm llvm-objcopy; do
  ln -sf "$LLVM_PREFIX/bin/$n" "$TOOLCHAIN_DIR/$n"
done
ln -sf "$LLD_PREFIX/bin/lld-link" "$TOOLCHAIN_DIR/lld-link"
export CLANG_BIN="$TOOLCHAIN_DIR/"

log "3/7 克隆仓库（device=fix-display；其余按 v1.1.2 pins）"
mkdir -p "$WORK"
cd "$WORK"
if [ ! -d device/.git ]; then
  git clone --branch "$DEVICE_BRANCH" --single-branch --recurse-submodules "$DEVICE_REPO" device
fi
(
  cd device
  git fetch origin "$DEVICE_BRANCH"
  git checkout "$DEVICE_BRANCH"
  git pull --ff-only origin "$DEVICE_BRANCH"
  git submodule update --init --recursive
)
if [ ! -d UniXNU/.git ]; then git clone "$UNIXNU_REPO" UniXNU; fi
(
  cd UniXNU
  git fetch origin || true
  git checkout "$UNIXNU_SHA"
  git submodule update --init --recursive
)
if [ ! -d NativeMetal/.git ]; then git clone "$NATIVEMETAL_REPO" NativeMetal; fi
(
  cd NativeMetal
  git fetch origin || true
  git checkout "$NATIVEMETAL_SHA"
)
if [ ! -d uefi-sheng/.git ]; then git clone "$UEFI_REPO" uefi-sheng; fi
(
  cd uefi-sheng
  git fetch origin || true
  git checkout "$UEFI_SHA"
)
export NATIVE_METAL_DIR="$WORK/NativeMetal"
export UNIXNU_NATIVEMETAL_DIR="$WORK/NativeMetal"

log "4/7 Rust 工具链"
RUST_CHANNEL="stable"
if [ -f "$WORK/NativeMetal/rust-toolchain.toml" ]; then
  RUST_CHANNEL=$(cd "$WORK" && python3 - <<'PY'
import tomllib
from pathlib import Path
tc = tomllib.loads(Path('NativeMetal/rust-toolchain.toml').read_text()).get('toolchain', {})
print(tc.get('channel', 'stable'))
PY
)
fi
rustup toolchain install "$RUST_CHANNEL" --profile minimal --component rust-src
rustup default "$RUST_CHANNEL"

log "5/7 工具自检"
ok=1
for t in clang xcodebuild make git ninja cmake dtc fdtget fdtput aea compression_tool mformat mcopy ipsw unifdef zstd; do
  command -v "$t" >/dev/null || { echo "missing tool: $t"; ok=0; }
done
for t in lld-link llvm-lib llvm-rc llvm-nm llvm-objcopy; do
  [ -x "$TOOLCHAIN_DIR/$t" ] || { echo "missing LLVM tool: $t"; ok=0; }
done
[ "$ok" = 1 ] || { echo "工具不全，请把缺的工具名发回"; exit 1; }

log "6/7 开始构建（约 40–60 分钟；会下载 Apple IPSW 约 25GB）"
cd "$WORK/device"
export UNIXNU_UNIQUE_CHIP_ID="00000001"
export UNIXNU_LAB_PASSWORD="password"
export UNIXNU_DATA_GIB="96"
export INIT_DATA="true"
export OS_PROFILE="macos"
export PAGE_SIZE="16k"
export RAM_TARGET="12gb"
export USES_SEED="true"
scripts/package.sh --os "$OS_PROFILE" --page-size "$PAGE_SIZE" --ram "$RAM_TARGET" --gpu-backend native --unixnu ../UniXNU --uefi ../uefi-sheng --init-data

log "7/7 汇总产物并打包"
OUT="$WORK/UniXNU/out/sheng/macos-27.3-26C5035r/sheng_macos"
ls -lh "$OUT/boot/" "$OUT/payload/payload.img" "$OUT/kernel/kernel.macho" "$OUT/package.manifest.json" "$OUT/runtime/data.dbr" "$OUT/runtime/inputs.json" || true
cd "$OUT"
tar -czf "$WORK/sheng-fixed-artifacts.tar.gz" \
  boot/boot-12gb.img boot/boot-8gb.img boot/boot-16gb.img boot/boot.img \
  payload/payload.img kernel/kernel.macho package.manifest.json \
  runtime/data.dbr runtime/inputs.json
ls -lh "$WORK/sheng-fixed-artifacts.tar.gz"
shasum -a 256 "$WORK/sheng-fixed-artifacts.tar.gz"
echo
echo "构建完成。把 $WORK/sheng-fixed-artifacts.tar.gz 传回 Windows 电脑即可。"
echo "产物目录: $OUT"
