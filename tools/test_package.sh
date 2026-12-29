#!/bin/sh
# Only the pre-publication workflow supplies a local CryptoLib checkout.
set -eu
work=$(mktemp -d "$PWD/package-tests.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cp -R tests/src tests/fuzz_corpus tests/tests.gpr "$work/"
cat >"$work/alire.toml" <<'MANIFEST'
name = "tests"
description = "Packaged zlib test suite"
version = "0.1.0"
executables = ["tests"]
[gpr-set-externals]
ZLIB_STACK_CHECK = "true"
[[depends-on]]
gnat_native = "^15"
aunit = "^26.0.0"
zlib = "*"
[[pins]]
zlib = { path = ".." }
MANIFEST
case ${1:-} in
    --local-cryptolib)
        dependency=$(cd ../cryptolib && pwd -P)
        printf 'cryptolib = { path = "%s" }\n' "$dependency" >>"$work/alire.toml" ;;
    "") ;;
    *) echo "Unexpected argument: $1" >&2; exit 2 ;;
esac
(
    cd "$work"
    alr --non-interactive update
    alr --non-interactive build
    ./bin/tests
)
