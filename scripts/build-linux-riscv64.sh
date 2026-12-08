#!/usr/bin/env bash
# Build the static Linux RISC-V64 release on an x86-64 Linux host.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

ROOT="$PWD"
TARGET=riscv64gc-unknown-linux-musl
TOOLS="$ROOT/scripts/toolchain"

ZIG_VERSION=0.15.2
PCAP_VERSION=1.11.1

test "$(uname -s)" = Linux
test "$(uname -m)" = x86_64

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

ZIG_ARCHIVE="zig-x86_64-linux-${ZIG_VERSION}.tar.xz"
PCAP_ARCHIVE="libpcap-${PCAP_VERSION}.tar.gz"

curl -fsSL "https://ziglang.org/download/${ZIG_VERSION}/${ZIG_ARCHIVE}" \
    -o "$WORK/$ZIG_ARCHIVE"

curl -fsSL "https://www.tcpdump.org/release/${PCAP_ARCHIVE}" \
    -o "$WORK/$PCAP_ARCHIVE"

(
    cd "$WORK"

    echo "02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239  $ZIG_ARCHIVE" | sha256sum -c -

    echo "7985b1d20ff82c1e384115038046e0b15034648c6f45c92e08601d4ee1b369ed  $PCAP_ARCHIVE" | sha256sum -c -

    tar xf "$ZIG_ARCHIVE"
    tar xzf "$PCAP_ARCHIVE"
)

export NETWATCH_ZIG="$WORK/zig-x86_64-linux-${ZIG_VERSION}/zig"
export ZIG_GLOBAL_CACHE_DIR="$WORK/zig-cache"
export ZIG_LOCAL_CACHE_DIR="$WORK/zig-local-cache"

"$NETWATCH_ZIG" version

PREFIX="$WORK/pcap-out"

(
    cd "$WORK/libpcap-${PCAP_VERSION}"

    CC="$TOOLS/riscv64-linux-musl-gcc" \
    AR="$TOOLS/riscv64-linux-musl-ar" \
    RANLIB="$TOOLS/riscv64-linux-musl-ranlib" \
    CFLAGS="-O2" LDFLAGS="-static" \
    ./configure \
        --host=riscv64-linux-musl \
        --prefix="$PREFIX" \
        --libdir="$PREFIX/lib" \
        --with-pcap=linux \
        --disable-shared \
        --disable-dbus \
        --disable-bluetooth \
        --disable-rdma \
        --disable-usb \
        --disable-remote \
        --without-libnl

    make -j"$(nproc)"
    make install
)

test -s "$PREFIX/lib/libpcap.a"

export LIBPCAP_LIBDIR="$PREFIX/lib"
export LIBPCAP_VER="$PCAP_VERSION"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_ALL_STATIC=1
export PKG_CONFIG_ALLOW_CROSS=1

export CARGO_TARGET_RISCV64GC_UNKNOWN_LINUX_MUSL_LINKER="$TOOLS/riscv64-linux-musl-gcc"
export CC_riscv64gc_unknown_linux_musl="$TOOLS/riscv64-musl-cargo-cc"
export AR_riscv64gc_unknown_linux_musl="$TOOLS/riscv64-linux-musl-ar"

export CARGO_TARGET_RISCV64GC_UNKNOWN_LINUX_MUSL_RUSTFLAGS="-C target-feature=+crt-static -C link-self-contained=no"
export CARGO_TARGET_DIR="$ROOT/target"

cargo auditable build --release --locked \
    --target "$TARGET" --bin netwatch

BIN="$CARGO_TARGET_DIR/$TARGET/release/netwatch"

test -s "$BIN"

echo "========== ELF VALIDATION =========="

HEADER="$(readelf -hW "$BIN")"
grep -q 'ELF64' <<< "$HEADER"
grep -q 'RISC-V' <<< "$HEADER"
grep -q 'double-float ABI' <<< "$HEADER"

PROGRAMS="$(readelf -lW "$BIN")"
DYNAMIC="$(readelf -dW "$BIN")"
SECTIONS="$(readelf -SW "$BIN")"

if grep -q 'INTERP' <<< "$PROGRAMS"; then
    echo "Unexpected ELF interpreter" >&2
    exit 1
fi

if grep -q '(NEEDED)' <<< "$DYNAMIC"; then
    echo "Unexpected dynamic dependency" >&2
    exit 1
fi
grep -q '\.dep-v0' <<< "$SECTIONS"

file "$BIN"
sha256sum "$BIN"

echo "========== QEMU SMOKE TEST =========="

timeout 30s qemu-riscv64 "$BIN" --version
timeout 60s qemu-riscv64 "$BIN" doctor

echo "========== PACKAGE =========="

install -m 755 "$BIN" netwatch-linux-riscv64
tar czf netwatch-linux-riscv64.tar.gz netwatch-linux-riscv64

echo "RISC-V64 BUILD: PASS"
