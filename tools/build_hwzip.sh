#!/bin/sh
# Build the independent reference executable only for interoperability checks.
set -eu
dest=${1:?supply an existing destination directory}
dest=$(cd "$dest" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
curl --fail --location --retry 3 -o hwzip.zip https://www.hanshq.net/files/hwzip/hwzip-2.4.zip
echo "5a3fecfaf362972673d40ca0611622cfa94170c70029fbd8c9aa64a9e7d387ac  hwzip.zip" | sha256sum -c -
unzip -q hwzip.zip
cc generate_tables.c -o generate
./generate >tables.c
cc -O2 -DNDEBUG -o "$dest/hwzip" crc32.c deflate.c huffman.c hwzip.c implode.c lz77.c reduce.c shrink.c tables.c zip.c
