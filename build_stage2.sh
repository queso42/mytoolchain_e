#!/usr/bin/env bash
# Stage 2: static, musl-hosted aarch64-linux-musl toolchain, built with the
# stage-1 toolchain (glibc-hosted, targets aarch64-linux-musl) as the HOST compiler.
#   usage: ./build-stage2.sh path/to/uptoolchain-main.tar.xz
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STAGE1_TAR="$(readlink -f "${1:?usage: $0 stage1.tar.xz}")"
WORK="$ROOT/work2"
OUT="$ROOT/out2"
S1="$WORK/stage1"
CTNG_PREFIX="$ROOT/work/ctng"        # reuse ct-ng built by build.sh
HOST_TUPLE="aarch64-linux-musl"      # stage1's TARGET == stage2's HOST

[[ -x "$CTNG_PREFIX/bin/ct-ng" ]] || { echo "Run build.sh first (need $CTNG_PREFIX), or install ct-ng 1.29.0 there" >&2; exit 1; }
export PATH="$CTNG_PREFIX/bin:$PATH"

# --- unpack stage 1 and put it on PATH --------------------------------------
chmod -R u+w "$WORK" "$OUT" 2>/dev/null || true
rm -rf "$WORK" "$OUT"; mkdir -p "$S1" "$WORK/build" "$HOME/src"
tar -C "$S1" -xJf "$STAGE1_TAR"
S1BIN="$S1/$HOST_TUPLE/bin"
test -x "$S1BIN/$HOST_TUPLE-gcc"

export PATH="$S1BIN:$PATH"   # ct-ng finds the HOST compiler via CT_HOST_PREFIX below

# sanity: stage1 must be able to produce a working (static) musl binary
printf 'int main(void){return 0;}\n' > "$WORK/t.c"
"$HOST_TUPLE-gcc" -static -o "$WORK/t" "$WORK/t.c" && "$WORK/t"

# --- derive stage-2 config from the stage-1 config --------------------------
cd "$WORK/build"
cp "$ROOT/toolconf" .config
ct-ng olddefconfig
ct-ng savedefconfig DEFCONFIG=stage1.defconfig
sed -i -e '/^CT_TOOLCHAIN_TYPE=/d' -e '/^CT_CROSS=/d' -e '/^CT_HOST=/d' stage1.defconfig
cp stage1.defconfig defconfig
cat >> defconfig <<EOT
CT_CANADIAN=y
CT_HOST="$HOST_TUPLE"
CT_HOST_PREFIX="$HOST_TUPLE-"
CT_STATIC_TOOLCHAIN=y
CT_EXTRA_LDFLAGS_FOR_HOST="-static"
# CT_TOOLCHAIN_ENABLE_NLS is not set
EOT
ct-ng defconfig
ct-ng olddefconfig
grep -E '^(CT_CANADIAN|CT_HOST|CT_HOST_PREFIX|CT_STATIC_TOOLCHAIN|CT_TOOLCHAIN_TYPE)=' .config

grep -q '^CT_STATIC_TOOLCHAIN=y' .config || { echo 'CT_STATIC_TOOLCHAIN was dropped (needs CT_CONFIGURE_has_static_link: install libc6-dev static libs on the build host); relying on -static LDFLAGS only' >&2; }

# --- build -------------------------------------------------------------------
export CT_PREFIX="$OUT"
ct-ng build

# --- locate result, verify static -------------------------------------------
TCROOT="$(find "$OUT" -mindepth 2 -maxdepth 2 -type d -path '*/HOST-*/*' -prune -print | head -n1)"
[[ -z "$TCROOT" ]] && TCROOT="$(find "$OUT" -mindepth 2 -maxdepth 2 -type d | head -n1)"
TARGET="${TCROOT##*/}"
echo "Toolchain root: $TCROOT"
G="$TCROOT/bin/$TARGET-gcc"
file -L "$G"
if readelf -l "$G" | grep -q INTERP; then echo "ERROR: $G is dynamically linked" >&2; exit 1; fi
if [[ "$(uname -m)" == aarch64 ]]; then   # static musl binaries run fine on a glibc arm64 runner
  "$G" --version | head -n1
  printf 'int main(void){return 0;}\n' > "$WORK/s.c"
  "$G" -static -o "$WORK/s" "$WORK/s.c" && file "$WORK/s"
fi

# --- package -----------------------------------------------------------------
mkdir -p "$ROOT/uptoolchain2"
XZ_OPT=-T0 tar -C "$(dirname "$TCROOT")" -cJf "$ROOT/uptoolchain2/stage2-$TARGET-musl-static.tar.xz" "$TARGET"
ls -lh "$ROOT/uptoolchain2"
