#!/bin/sh
# Use the shipped suite with the package itself as the only local pin.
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
(
    cd "$work"
    alr --non-interactive build
    ./bin/tests
)
