#!/usr/bin/env bash
# Stage 2: static, musl-hosted aarch64-linux-musl toolchain.
# Uses the stage-1 tarball (uptoolchain-stage1.tar.xz at the repo root) as the
# HOST compiler. Independent of build.sh; reuses work/ctng if it exists,
# otherwise bootstraps ct-ng into work/ctng itself.
#   usage: ./build-stage2.sh [stage1.tar.xz]
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STAGE1_TAR="$(readlink -f "${1:-$ROOT/uptoolchain-stage1.tar.xz}")"
[[ -f "$STAGE1_TAR" ]] || { echo "Missing stage-1 tarball: $STAGE1_TAR" >&2; exit 1; }
[[ -f "$ROOT/toolconf" ]] || { echo "Missing $ROOT/toolconf" >&2; exit 1; }

WORK="$ROOT/work"
CTNG_PREFIX="$WORK/ctng"
W2="$WORK/stage2"
S1="$W2/stage1"
OUT="$ROOT/out2"
UPTOOL="$ROOT/uptoolchain2"
HOST_TUPLE="aarch64-linux-musl"      # stage1's TARGET == stage2's HOST
NAME="${TOOLCHAIN_NAME:-$(basename "$ROOT")}"

# --- build-machine dependencies (only if something is missing) ---------------
if ! command -v gcc >/dev/null || ! command -v makeinfo >/dev/null || ! command -v gperf >/dev/null; then
  sudo apt-get update
  sudo apt-get install -y build-essential gperf bison flex texinfo help2man \
    make libncurses-dev python3-dev autoconf automake libtool libtool-bin \
    gawk wget curl bzip2 xz-utils unzip patch rsync file ca-certificates
fi

# --- ct-ng: use work/ctng, bootstrap only if absent ---------------------------
if [[ ! -x "$CTNG_PREFIX/bin/ct-ng" ]]; then
  VERSION="$(sed -n 's/^CT_VERSION="\(.*\)"$/\1/p' "$ROOT/toolconf")"
  declare -A SHA=( [1.29.0]="1e0c5efcf2af674993b74a1783fe78727c8d34b500ebab07eb1bb0a45c8fcc87" )
  [[ -n "${SHA[$VERSION]:-}" ]] || { echo "No pinned SHA256 for ct-ng $VERSION" >&2; exit 1; }
  TB="$WORK/crosstool-ng-$VERSION.tar.xz"
  mkdir -p "$WORK"
  wget -q --tries=3 -O "$TB" "https://github.com/crosstool-ng/crosstool-ng/releases/download/crosstool-ng-$VERSION/crosstool-ng-$VERSION.tar.xz" \
    || wget -q --tries=3 -O "$TB" "https://crosstool-ng.org/download/crosstool-ng/crosstool-ng-$VERSION.tar.xz"
  echo "${SHA[$VERSION]}  $TB" | sha256sum --check --status
  rm -rf "$WORK/ctng-src"; mkdir -p "$WORK/ctng-src"
  tar -xJf "$TB" -C "$WORK/ctng-src" --strip-components=1
  ( cd "$WORK/ctng-src" && ./configure --prefix="$CTNG_PREFIX" && make -j"$(nproc)" && make install )
fi
export PATH="$CTNG_PREFIX/bin:$PATH"

# --- unpack stage 1 and put it on PATH ----------------------------------------
chmod -R u+w "$W2" "$OUT" 2>/dev/null || true
rm -rf "$W2" "$OUT"; mkdir -p "$S1" "$W2/build" "$HOME/src"
tar -C "$S1" -xJf "$STAGE1_TAR"
S1BIN="$S1/$HOST_TUPLE/bin"
test -x "$S1BIN/$HOST_TUPLE-gcc" || { echo "Stage-1 tarball must contain $HOST_TUPLE/bin/$HOST_TUPLE-gcc" >&2; ls "$S1" >&2; exit 1; }
export PATH="$S1BIN:$PATH"           # ct-ng finds the HOST compiler via CT_HOST_PREFIX

# sanity: stage1 must produce a working static musl binary
printf 'int main(void){return 0;}\n' > "$W2/t.c"
"$HOST_TUPLE-gcc" -static -o "$W2/t" "$W2/t.c"
[[ "$(uname -m)" == aarch64 ]] && "$W2/t"

# --- derive stage-2 config from toolconf --------------------------------------
cd "$W2/build"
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
grep -q '^CT_STATIC_TOOLCHAIN=y' .config || echo "WARNING: CT_STATIC_TOOLCHAIN dropped; relying on -static LDFLAGS" >&2
cp .config "$W2/stage2.config"

# --- build ---------------------------------------------------------------------
export CT_PREFIX="$OUT"
ct-ng build

# --- locate result, verify static ----------------------------------------------
TCROOT="$(find "$OUT" -mindepth 2 -maxdepth 2 -type d -name 'aarch64*' | head -n1)"
[[ -n "$TCROOT" ]] || { echo "Could not find stage-2 output in $OUT" >&2; find "$OUT" -maxdepth 3 >&2; exit 1; }
TARGET="${TCROOT##*/}"
echo "Toolchain root: $TCROOT"
G="$TCROOT/bin/$TARGET-gcc"
file -L "$G"
if readelf -l "$G" | grep -q INTERP; then echo "ERROR: $G is dynamically linked" >&2; exit 1; fi
if [[ "$(uname -m)" == aarch64 ]]; then   # static musl binaries run fine on a glibc arm64 runner
  "$G" --version | head -n1
  printf 'int main(void){return 0;}\n' > "$W2/s.c"
  "$G" -static -o "$W2/s" "$W2/s.c" && file "$W2/s"
fi

# --- package -------------------------------------------------------------------
rm -rf "$UPTOOL"; mkdir -p "$UPTOOL"
XZ_OPT=-T0 tar -C "$(dirname "$TCROOT")" -cJf "$UPTOOL/${NAME}-${TARGET}-stage2.tar.xz" "$TARGET"
cp "$W2/stage2.config" "$UPTOOL/toolconf-stage2"
ls -lh "$UPTOOL"
