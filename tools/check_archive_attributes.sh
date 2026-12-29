#!/bin/sh
# Native ZIP and 7z file metadata, independent of the larger codec fixtures.
set -eu
if test "$(uname -s)" = Darwin; then set -x; fi
tool=${1:-tools/bin/codec_interop_check}
case $tool in /*) ;; *) tool="$PWD/$tool" ;; esac
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
printf '%s\n' data > file
ln -s file first
ln -s first second
touch -h -t 202002020202.02 first
stamp() {
    case $(uname -s) in
        Darwin|FreeBSD) stat -f '%m' "$1" ;;
        *) stat -c '%Y' "$1" ;;
    esac
}
check_stamp() {
    expected=$(stamp "$1")
    actual=$(stamp "$2")
    if test "$expected" != "$actual"; then
        echo "$2 link timestamp was $actual, expected $expected" >&2
        exit 1
    fi
}
for fmt in zip 7z; do
    "$tool" --write-"$fmt" first "link.$fmt" first
    for reader in directory image; do
        out="$fmt-$reader"
        "$tool" --"$reader" "link.$fmt" "$out"
        test "$(readlink "$out/first")" = file
        check_stamp first "$out/first"
    done
    "$tool" --entry "link.$fmt" first "named-$fmt"
    check_stamp first "named-$fmt"
    if test "$(uname -s)" = Linux; then
        mkdir "src-$fmt"
        cp file "src-$fmt/file"
        ln "src-$fmt/file" "src-$fmt/other"
        setfattr -n user.binary -v 0x00ff3b0a "src-$fmt/file"
        setfacl -m u:65534:r-- "src-$fmt/file"
        chmod u-w "src-$fmt/file"
        "$tool" --posix-"$fmt" "src-$fmt" "attrs.$fmt" "attrs-$fmt"
        7z t "attrs.$fmt" >/dev/null
        test "attrs-$fmt/file" -ef "attrs-$fmt/other"
        getfacl -cn "src-$fmt/file" > expected
        getfacl -cn "attrs-$fmt/file" > actual
        cmp expected actual
        getfattr --only-values -n user.binary "src-$fmt/file" > expected
        getfattr --only-values -n user.binary "attrs-$fmt/file" > actual
        cmp expected actual
        test "$(stat -c '%u %g' file)" = "$(stat -c '%u %g' "attrs-$fmt/file")"
        "$tool" --directory "attrs.$fmt" "normal-$fmt"
        test ! "normal-$fmt/file" -ef "normal-$fmt/other"
        if getfattr -n user.binary "normal-$fmt/file" >/dev/null 2>&1; then exit 1; fi
    fi
done
for order in 'first second' 'second first'; do
    base=${order%% *}
    zip -qy "$base.zip" file $order
    for reader in directory image; do
        out="$base-$reader"
        "$tool" --"$reader" "$base.zip" "$out"
        test "$(readlink "$out/second")" = first
        cmp file "$out/second"
    done
done
if command -v 7z >/dev/null 2>&1; then
    ln -s second earlier
    7z a -snl links.7z earlier file first second >/dev/null
    for reader in directory image; do
        out="links-$reader"
        "$tool" --"$reader" links.7z "$out"
        test "$(readlink "$out/earlier")" = second
        test "$(readlink "$out/second")" = first
        cmp file "$out/earlier"
    done
fi
mkdir out elsewhere
ln -s ../elsewhere out/replacement
"$tool" --write-zip file race.zip sub/file
"$tool" --rename-parent race.zip
test ! -e elsewhere/file
cmp file out/original/file
echo "Archive attribute checks passed"
