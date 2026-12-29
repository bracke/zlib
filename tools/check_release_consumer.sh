#!/bin/sh
# Run from the repository root. "candidate" checks the package against the
# development sibling. "index" resolves both dependencies solely via Alire.
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/consumer/src"
cp examples/lzma_alone_roundtrip.adb "$work/consumer/src/"
cd "$work/consumer"
cat >consumer.gpr <<'PROJECT'
with "config/consumer_config.gpr";
with "zlib.gpr";
project Consumer is
   for Source_Dirs use ("src");
   for Main use ("lzma_alone_roundtrip.adb");
   for Object_Dir use "obj";
   for Exec_Dir use "bin";
   package Compiler is
      for Default_Switches ("Ada") use ("-gnat2022");
   end Compiler;
end Consumer;
PROJECT
cat >alire.toml <<'MANIFEST'
name = "consumer"
version = "0.1.0"
description = "Fresh release consumer"
executables = ["lzma_alone_roundtrip"]
[[depends-on]]
gnat_native = "^15"
zlib = "=0.1.0"
MANIFEST
case ${1:-candidate} in
    candidate|dependency)
        mkdir ../zlib
        cp -R "$root/src" "$root/zlib.gpr" "$root/LICENSE" ../zlib/
        cp "$root/alire.release.toml" ../zlib/alire.toml
        printf '%s\n' '[[pins]]' 'zlib = { path = "../zlib" }' >>alire.toml
        if [ "${1:-candidate}" = candidate ]; then
            ln -s "$root/../cryptolib" ../cryptolib
            echo 'cryptolib = { path = "../cryptolib" }' >>alire.toml
        fi ;;
    index) ;;
    *) echo "Use candidate, dependency or index" >&2; exit 2 ;;
esac
alr --non-interactive update
alr --non-interactive build
./bin/lzma_alone_roundtrip
