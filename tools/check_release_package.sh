#!/bin/sh
# Verify a freshly built archive and run its tests before public dependency resolution is available.
set -eu
out=${1:-obj/packages}
out=$(cd "$out" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd)
sh tools/package_release.sh "$work/repeat"
cmp "$out/SHA256SUMS" "$work/repeat/SHA256SUMS"
(cd "$out" && sha256sum -c SHA256SUMS)
set -- "$work"/repeat/zlib-*.tar.gz
test "$#" -eq 1
archive=${1##*/}
cmp "$out/$archive" "$1"
tar -xzf "$out/$archive" -C "$work"
tree=$work/${archive%.tar.gz}
cmp alire.release.toml "$tree/alire.toml"
if find "$tree" \( -name alire -o -name config -o -name bin -o -name obj -o -name '*.ali' \
    -o -name '*.o' -o -name .claude -o -name Multi_Member -o -name s.7z \) -print | grep -q .; then
    echo "Unexpected local files in $archive" >&2
    exit 1
fi
ln -s "$(cd ../cryptolib && pwd)" "$work/cryptolib"
mkdir "$work/tmp"
export TMPDIR="$work/tmp"
cd "$tree"
sh tools/test_package.sh --local-cryptolib
sh tools/check_release_consumer.sh candidate
