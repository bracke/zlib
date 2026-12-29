#!/bin/sh
# Mandatory reference set for Linux CI. The standalone scripts still allow optional tools.
set -eu
export ZLIB_CHECK_RISCV=0
for tool in 7z zip zipnote unzip gzip bzip2 xz zstd brotli lz4 bsdtar; do
    command -v "$tool" || { echo "Missing required tool $tool" >&2; exit 1; }
done
7z | sed -n '2p'
zip -v | sed -n '2p'
unzip -v | sed -n '1p'
for tool in gzip bzip2 xz zstd brotli lz4 bsdtar; do
    "$tool" --version </dev/null 2>&1 | sed -n '1p'
done
sh tools/check_codec_interop.sh
./tools/bin/seven_zip_interop_check
