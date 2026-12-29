#!/bin/sh
# Build the pin-free Alire source distribution from a clean source tree.
set -eu
export LC_ALL=C
unset TAR_OPTIONS GZIP
umask 022
if [ "$#" -gt 1 ]; then
    echo "Usage: sh tools/package_release.sh [output-directory]" >&2
    exit 2
fi
version=$(sed -n 's/^version = "\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)"$/\1/p' alire.release.toml)
case "$version" in
    ''|*[!0-9.]*) echo "Expected a single stable release version" >&2; exit 1 ;;
esac
if [ -n "${RELEASE_TAG:-}" ] && [ "$RELEASE_TAG" != "v$version" ]; then
    echo "Release tag $RELEASE_TAG does not match v$version" >&2
    exit 1
fi
if grep -Eq '^[[:space:]]*\[+pins|^[[:space:]]*\[origin\]' alire.release.toml; then
    echo "Remove pins and index origin metadata from alire.release.toml" >&2
    exit 1
fi

out=${1:-obj/packages}
mkdir -p "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d "$out/.package.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
name=zlib-$version
tree=$work/$name
mkdir "$tree"
# Only include source and distribution files. Keep this independent of Git
# so the same command works from an extracted source distribution.
cp alire.release.toml "$tree/alire.toml"
cp --parents LICENSE README.md llms.txt zlib.gpr alire.release.toml \
    docs/*.md docs/*.csv docs/*.gpr \
    check_zlib/alire.toml check_zlib/*.gpr examples/alire.toml examples/*.gpr examples/README.md \
    tar_streams/alire.toml tar_streams/*.gpr tar_streams/README.md \
    tests/alire.toml tests/tests.gpr tests/fuzz_corpus/*.hex tests/fuzz_corpus/README.md \
    tools/alire.toml tools/*.gpr tools/README.md tools/*.sh tools/*.pl tools/*.ps1 \
    tools/heap_audit/*.gpr tools/heap_audit/*.sh tools/heap_audit/*.pl \
    tools/stack_audit/*.gpr tools/stack_audit/*.sh "$tree"
for dir in src src/platform/* check_zlib/src examples tar_streams/src tests/src \
           tools tools/fuzz tools/heap_audit tools/stack_audit; do
    cp --parents "$dir"/*.ad[bs] "$tree"
done
(
    cd "$work"
    tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
        --mode='a-x,a=rX,u+w' -cf "$name.tar" "$name"
    gzip -n -9 "$name.tar"
    sha256sum "$name.tar.gz" >SHA256SUMS
    mv -f "$name.tar.gz" SHA256SUMS "$out/"
)
(cd "$out" && sha256sum -c SHA256SUMS)
