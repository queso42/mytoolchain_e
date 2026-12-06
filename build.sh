#!/usr/bin/env bash
set -Eeuo pipefail

# --------------------------------------------------
# Paths and configuration
# --------------------------------------------------

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

if [[ ! -f "$ROOT/toolconf" ]]; then
    echo "Missing toolchain configuration: $ROOT/toolconf" >&2
    exit 1
fi

# crosstool-NG version comes from the config itself (CT_VERSION="x.y.z"),
# so the config and the tool that reads it can never disagree.
VERSION="$(sed -n 's/^CT_VERSION="\(.*\)"$/\1/p' "$ROOT/toolconf")"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    echo "Could not read a valid CT_VERSION from toolconf: '$VERSION'" >&2
    exit 1
fi

TARBALL="crosstool-ng-${VERSION}.tar.xz"
URLS=(
  "https://github.com/crosstool-ng/crosstool-ng/releases/download/crosstool-ng-${VERSION}/${TARBALL}"
  "https://crosstool-ng.org/download/crosstool-ng/${TARBALL}"
)
# Pinned SHA256 of each supported crosstool-NG tarball. When you bump
# CT_VERSION in toolconf, add the new release's checksum here.
declare -A CTNG_SHA256=(
  [1.29.0]="1e0c5efcf2af674993b74a1783fe78727c8d34b500ebab07eb1bb0a45c8fcc87"
)
EXPECTED_SHA256="${CTNG_SHA256[$VERSION]:-}"
if [[ -z "$EXPECTED_SHA256" ]]; then
  echo "No pinned SHA256 for crosstool-NG $VERSION; add it to build.sh" >&2
  exit 1
fi
NAME="${TOOLCHAIN_NAME:-$(basename "$ROOT")}"

WORK="$ROOT/work"
ARCHIVE="$WORK/$TARBALL"
CTNG_SRC="$WORK/crosstool-ng-$VERSION"
CTNG_PREFIX="$WORK/ctng"
BUILD="$WORK/build"
OUT="$ROOT/out"
UPTOOL="$ROOT/uptoolchain"

echo "======================================"
echo " Cross toolchain CI build"
echo "======================================"
echo "Name         : $NAME"
echo "crosstool-NG : $VERSION"
echo "Source       : ${URLS[0]}"
echo "======================================"

# --------------------------------------------------
# Dependencies (Alpine/apk or Debian/Ubuntu/apt)
# --------------------------------------------------

if command -v apk >/dev/null 2>&1; then
  IS_ALPINE=1
  # Containers usually run as root with no sudo.
  apk add --no-cache \
    bash build-base gawk bison flex texinfo help2man libtool automake \
    autoconf ncurses-dev git curl wget xz bzip2 unzip patch rsync \
    python3-dev file gperf meson samurai coreutils findutils tar sed \
    grep diffutils gettext linux-headers
else
  IS_ALPINE=0
  SUDO=""
  [[ "$(id -u)" -ne 0 ]] && SUDO="sudo"
  $SUDO apt-get update
  $SUDO apt-get install -y \
    build-essential gcc g++ gperf bison flex texinfo help2man \
    make libncurses-dev python3-dev autoconf automake libtool \
    libtool-bin gawk wget curl bzip2 xz-utils unzip patch rsync \
    meson ninja-build file ca-certificates \
    {gcc,g++,binutils}-aarch64-linux-gnu
fi

# On an arm64 glibc host, require the aarch64-linux-gnu- compilers up front.
# (Skipped on Alpine and on other hosts, e.g. x86_64 CI runners.)
if [[ "$IS_ALPINE" -eq 0 && "$(uname -m)" =~ ^(aarch64|arm64)$ ]]; then
  missing=()
  for tool in gcc g++ ar as ld nm objcopy objdump ranlib strip; do
    command -v "aarch64-linux-gnu-$tool" >/dev/null 2>&1 \
      || missing+=("aarch64-linux-gnu-$tool")
  done
  if [[ "${#missing[@]}" -gt 0 ]]; then
    echo "Missing on arm64 host: ${missing[*]}" >&2
    echo "Install with: sudo apt-get install gcc-aarch64-linux-gnu g++-aarch64-linux-gnu binutils-aarch64-linux-gnu" >&2
    exit 1
  fi
fi

# --------------------------------------------------
# Build crosstool-NG
# --------------------------------------------------

mkdir -p "$WORK"

echo "Downloading crosstool-NG..."

downloaded=0
for url in "${URLS[@]}"; do
  echo "Trying $url"
  if wget --tries=3 --output-document="$ARCHIVE" "$url" \
     && echo "${EXPECTED_SHA256}  ${ARCHIVE}" | sha256sum --check --status; then
    downloaded=1
    break
  fi
  echo "Download or checksum failed for $url" >&2
done
if [[ "$downloaded" -ne 1 ]]; then
  echo "Could not obtain a verified $TARBALL" >&2
  exit 1
fi

echo "Extracting crosstool-NG..."

rm -rf "$CTNG_SRC"
mkdir -p "$CTNG_SRC"

tar -xJf "$ARCHIVE" \
    -C "$CTNG_SRC" \
    --strip-components=1

(
    cd "$CTNG_SRC"
    ./configure --prefix="$CTNG_PREFIX"
    make -j"$(nproc)"
    make install
)

export PATH="$CTNG_PREFIX/bin:$PATH"

# --------------------------------------------------
# Configure toolchain
# --------------------------------------------------

echo "Installing toolchain configuration..."

# crosstool-NG leaves its install tree read-only; let a rerun clean it.
chmod -R u+w "$BUILD" "$OUT" 2>/dev/null || true
rm -rf "$BUILD" "$OUT"
mkdir -p "$BUILD" "$HOME/src"

cp "$ROOT/toolconf" "$BUILD/.config"

# ct-ng refuses to run as root (typical in CI containers) unless told otherwise.
if [[ "$(id -u)" -eq 0 ]]; then
  echo "Running as root: enabling CT_ALLOW_BUILD_AS_ROOT"
  sed -i -e '/^CT_EXPERIMENTAL=/d' \
         -e '/^CT_ALLOW_BUILD_AS_ROOT=/d' \
         -e '/^CT_ALLOW_BUILD_AS_ROOT_SURE=/d' \
         -e '/^# CT_EXPERIMENTAL is not set/d' \
         -e '/^# CT_ALLOW_BUILD_AS_ROOT is not set/d' \
         -e '/^# CT_ALLOW_BUILD_AS_ROOT_SURE is not set/d' "$BUILD/.config"
  printf '%s\n' \
    'CT_EXPERIMENTAL=y' \
    'CT_ALLOW_BUILD_AS_ROOT=y' \
    'CT_ALLOW_BUILD_AS_ROOT_SURE=y' >> "$BUILD/.config"
fi

export CT_PREFIX="$OUT"

(
    cd "$BUILD"

    echo "Resolving toolchain configuration..."
    ct-ng olddefconfig

    # --------------------------------------------------
    # Compile toolchain
    # --------------------------------------------------

    echo "Building toolchain (this takes a while)..."
    ct-ng build
)

# --------------------------------------------------
# Detect layout
# --------------------------------------------------

mapfile -t DIRS < <(find "$OUT" -mindepth 1 -maxdepth 1 -type d -printf '%f\n')
if [[ "${#DIRS[@]}" -ne 1 ]]; then
    echo "Expected exactly one dir in out/, found: ${DIRS[*]:-none}" >&2
    exit 1
fi
TRIPLET="${DIRS[0]}"

if [[ "$TRIPLET" == HOST-* ]]; then
    # canadian: out/HOST-<host>/<target>/
    HOST_ARCH="${TRIPLET#HOST-}"
    mapfile -t TARGETS < <(find "$OUT/$TRIPLET" -mindepth 1 -maxdepth 1 -type d -printf '%f\n')
    if [[ "${#TARGETS[@]}" -ne 1 ]]; then
        echo "Expected exactly one target in out/$TRIPLET, found: ${TARGETS[*]:-none}" >&2
        exit 1
    fi
    TARGET="${TARGETS[0]}"
    TCROOT="$OUT/$TRIPLET/$TARGET"
else
    # plain cross: out/<target>/, runs on this machine
    HOST_ARCH="$(uname -m)"
    TARGET="$TRIPLET"
    TCROOT="$OUT/$TRIPLET"
fi

echo "Layout root : $TCROOT"
echo "Target      : $TARGET"

# --------------------------------------------------
# Smoke test
# --------------------------------------------------

GCC="$TCROOT/bin/$TARGET-gcc"
test -x "$GCC" || { echo "Missing compiler: $GCC" >&2; ls -la "$TCROOT/bin" >&2; exit 1; }

# Try to run the compiler instead of guessing from uname: a musl-hosted gcc
# can't execute on a glibc runner, and vice versa.
if GCC_VER="$("$GCC" --version 2>/dev/null | sed -n 1p)" && [[ -n "$GCC_VER" ]]; then
    echo "$GCC_VER"
    printf 'int main(void) { return 0; }\n' > "$WORK/smoke.c"
    "$GCC" -o "$WORK/smoke" "$WORK/smoke.c"
    test -s "$WORK/smoke"
    file "$WORK/smoke"
else
    echo "Compiler for host '${HOST_ARCH}' can't run on this machine ($(uname -m)); skipping execution"
    file -L "$GCC"
fi

# --------------------------------------------------
# Package
# --------------------------------------------------

echo "Packaging toolchain..."

rm -rf "$UPTOOL"
mkdir -p "$UPTOOL"

XZ_OPT="-T0" tar -C "$OUT" -cJf "$UPTOOL/${NAME}-${TRIPLET}.tar.xz" "$TRIPLET"

cp "$ROOT/toolconf" "$UPTOOL/toolconf"

# --------------------------------------------------
# Verify artifact outputs
# --------------------------------------------------

if [[ -z "$(find "$UPTOOL" -type f -name '*.tar.xz' -print -quit)" ]]; then
    echo "ERROR: uptoolchain/ contains no toolchain tarball." >&2
    exit 1
fi

echo
echo "======================================"
echo " BUILD SUCCESSFUL"
echo "======================================"

echo
echo "Toolchain artifacts:"
find "$UPTOOL" -type f -printf '%P\n'

echo
echo "Artifacts are ready for GitHub Actions."
