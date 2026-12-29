#!/bin/sh
# Optional external checks. Run from the repository root after building tools.
set -eu
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
source_file=${1:-README.md}
tool=tools/bin/codec_interop_check
xz --version
riscv=false
if [ "${ZLIB_CHECK_RISCV:-1}" = 0 ]; then
    echo "Using the selected XZ filter set"
elif xz --riscv --lzma2 -c </dev/null >/dev/null 2>&1; then
    riscv=true
else
    echo "Skipped external RISC-V check (installed xz lacks --riscv)"
fi
"$tool"
"$tool" "$source_file" "$dir/"
if [ -n "${LEGACY_ZIP_FIXTURES_DIR:-}" ]; then
    for archive in "$LEGACY_ZIP_FIXTURES_DIR"/SHRUNK.ZIP "$LEGACY_ZIP_FIXTURES_DIR"/imploding-*.zip \
                   "$LEGACY_ZIP_FIXTURES_DIR"/lorem-ipsum-implode.zip; do
        unzip -Z1 "$archive" | while IFS= read -r member; do
            unzip -p "$archive" "$member" > "$dir/ref"
            "$tool" --zip-parts "$member" "$dir/ref" "$archive"
        done
    done
fi
dd if=/dev/zero of="$dir/crossing" bs=1024 count=149 2>/dev/null
cp "$source_file" "$dir/tail"
if command -v zip >/dev/null 2>&1; then
    (cd "$dir" && zip -q -0 -s 64k set.zip crossing tail)
    (cd "$dir" && zip -q -0 flat.zip crossing tail)
    "$tool" --split "$dir/flat.zip" "$dir/made.zip"
    7z t "$dir/made.zip" >/dev/null
    { printf 'MZ'; dd if=/dev/zero bs=1 count=88 2>/dev/null; cat "$dir/flat.zip"; } > "$dir/prefixed.zip"
    "$tool" --directory "$dir/prefixed.zip" "$dir/zip-prefix"
    cmp "$dir/tail" "$dir/zip-prefix/tail"
    "$tool" --split "$dir/prefixed.zip" "$dir/shifted.zip"
    7z t "$dir/shifted.zip" >/dev/null
    7z x -so "$dir/shifted.zip" tail > "$dir/recovered"
    cmp "$dir/tail" "$dir/recovered"
    for name in crossing tail; do
        "$tool" --zip-parts "$name" "$dir/$name" "$dir"/made.z[0-9]* "$dir/made.zip"
        "$tool" --zip-parts "$name" "$dir/$name" "$dir"/set.z[0-9]* "$dir/set.zip"
    done
fi
(cd "$dir" && 7z a -tzip -mx0 -v64k segment.zip crossing tail >/dev/null)
"$tool" --zip-parts crossing "$dir/crossing" "$dir"/segment.zip.[0-9]*
mkdir "$dir/chain"
printf '1234567' > "$dir/odd"
for width in 2 4; do
    (cd "$dir" && 7z a -t7z -m0=Swap"$width" "chain/raw-$width.7z" odd >/dev/null)
    "$tool" --directory "$dir/chain/raw-$width.7z" "$dir/raw-$width"
    cmp "$dir/odd" "$dir/raw-$width/odd"
    "$tool" --swap"$width" "$dir/odd" "$dir/chain/native-$width.7z" odd
    7z x -so "$dir/chain/native-$width.7z" odd > "$dir/decoded"
    cmp "$dir/odd" "$dir/decoded"
done
mkdir -p "$dir/tree/sub"
cp "$dir/tail" "$dir/tree/sub/run"
chmod 751 "$dir/tree/sub/run"
chmod 750 "$dir/tree/sub"
touch -t 202002020202.02 "$dir/tree/sub/run"
touch -t 202104040404.04 "$dir/tree/sub"
touch -t 202206060606.06 "$dir/tree"
archive_stat() {
    stat -c '%a %Y' "$1" 2>/dev/null || stat -f '%Lp %m' "$1"
}
for fmt in 7z zip; do
    (cd "$dir" && 7z a -t"$fmt" "chain/tree.$fmt" tree >/dev/null)
    for reader in directory image; do
        out="$dir/tree-$reader-$fmt"
        "$tool" --"$reader" "$dir/chain/tree.$fmt" "$out"
        cmp "$dir/tree/sub/run" "$out/tree/sub/run"
        for path in tree tree/sub tree/sub/run; do
            test "$(archive_stat "$dir/$path")" = "$(archive_stat "$out/$path")" || {
                echo "Metadata mismatch in $fmt $reader for $path" >&2
                exit 1
            }
        done
    done
done
(
mkdir "$dir/link-tests"
cp "$dir/tail" "$dir/link-tests/"
cp -pR "$dir/tree" "$dir/link-tests/"
mkdir "$dir/link-tests/chain"
cp "$dir"/chain/tree.* "$dir/link-tests/chain/"
dir="$dir/link-tests"
mkdir "$dir/links"
ln -s ../tail "$dir/links/up"
ln -s missing "$dir/dangling"
ln -s ../../outside "$dir/links/escape"
ln -s "$dir/tail" "$dir/absolute"
"$tool" --group-7z "$dir/dangling" "$dir/chain/group.7z" member
"$tool" --directory "$dir/chain/group.7z" "$dir/group"
test "$(readlink "$dir/group/member")" = missing
for fmt in 7z zip; do
    "$tool" --write-"$fmt" "$dir/tree/sub/run" "$dir/chain/run.$fmt" run
    "$tool" --entry "$dir/chain/run.$fmt" run "$dir/run-$fmt"
    test "$(archive_stat "$dir/run-$fmt")" = "$(archive_stat "$dir/tree/sub/run")"
    if test "$(uname -s)" = Linux; then
        touch -d '@1600000000.1234567' "$dir/precise"
        "$tool" --write-"$fmt" "$dir/precise" "$dir/chain/precise.$fmt" precise
        "$tool" --entry "$dir/chain/precise.$fmt" precise "$dir/precise-$fmt"
        test "$(stat -c %y "$dir/precise-$fmt")" = "$(stat -c %y "$dir/precise")"
    fi
    "$tool" --write-"$fmt" "$dir/dangling" "$dir/chain/dangling.$fmt" dangling
    "$tool" --entry "$dir/chain/dangling.$fmt" dangling "$dir/dangling-$fmt"
    test "$(readlink "$dir/dangling-$fmt")" = missing
    if test "$fmt" = zip && command -v zip >/dev/null 2>&1; then
        (cd "$dir" && zip -qy chain/links.zip tail links/up)
    else
        (cd "$dir" && 7z a -snl "chain/links.$fmt" tail links/up >/dev/null)
    fi
    for reader in directory image; do
        out="$dir/links-$fmt-$reader"
        "$tool" --"$reader" "$dir/chain/links.$fmt" "$out"
        test "$(readlink "$out/links/up")" = ../tail
        cmp "$dir/tail" "$out/links/up"
        for link in links/escape absolute; do
            "$tool" --write-"$fmt" "$dir/$link" "$dir/chain/unsafe.$fmt" "$link"
            if "$tool" --"$reader" "$dir/chain/unsafe.$fmt" "$out" >/dev/null 2>&1; then
                echo "Unsafe target accepted by $fmt $reader" >&2
                exit 1
            fi
            test ! -L "$out/$link"
        done
        mkdir "$out/other"
        ln -s other "$out/tree"
        if "$tool" --"$reader" "$dir/chain/tree.$fmt" "$out" >/dev/null 2>&1; then
            echo "Followed an existing link in $fmt $reader" >&2
            exit 1
        fi
        test ! -e "$out/other/sub"
    done
done
)
for fmt in 7z zip; do
    (cd "$dir" && 7z a -t"$fmt" "chain/empty.$fmt" '*.absent' >/dev/null)
    "$tool" --directory "$dir/chain/empty.$fmt" "$dir/empty-$fmt"
done
password='æ東京😀'
(cd "$dir" && 7z a -t7z -mhe=on -p"$password" chain/locked.7z tail >/dev/null)
"$tool" --encrypted "$dir/chain/locked.7z" "$dir/unlocked" "$password"
cmp "$dir/tail" "$dir/unlocked/tail"
"$tool" --write-encrypted "$dir/tail" "$dir/chain/native-locked.7z" "$password"
7z x -so -p"$password" "$dir/chain/native-locked.7z" tail > "$dir/decrypted"
cmp "$dir/tail" "$dir/decrypted"
member='東京😀.txt'
cp "$dir/tail" "$dir/$member"
(cd "$dir" && 7z a -t7z chain/unicode.7z "$member" >/dev/null)
{ printf 'MZ'; dd if=/dev/zero bs=1024 count=1024 2>/dev/null; cat "$dir/chain/unicode.7z"; } > "$dir/chain/sfx.7z"
"$tool" --directory "$dir/chain/sfx.7z" "$dir/unicode"
cmp "$dir/tail" "$dir/unicode/$member"
(cd "$dir" && 7z a -tzip chain/inner.zip tail >/dev/null && 7z a -t7z -mx0 chain/outer.7z chain/inner.zip >/dev/null)
{ printf 'MZ'; cat "$dir/chain/outer.7z"; } > "$dir/chain/nested.7z"
"$tool" --directory "$dir/chain/nested.7z" "$dir/nested"
cmp "$dir/chain/inner.zip" "$dir/nested/chain/inner.zip"
"$tool" --write-7z "$dir/tail" "$dir/chain/native.7z" "$member"
7z x -so "$dir/chain/native.7z" "$member" > "$dir/decoded"
cmp "$dir/tail" "$dir/decoded"
(cd "$dir" && 7z a -t7z -mhc=off -m0=Delta:1 -m1=Delta:2 -m2=Delta:3 -m3=Delta:4 \
    -m4=Delta:5 -m5=Delta:6 -m6=Delta:7 -m7=Delta:8 -m8=LZMA2 chain/nine.7z tail >/dev/null)
"$tool" --directory "$dir/chain/nine.7z" "$dir/nine"
cmp "$dir/tail" "$dir/nine/tail"
if command -v rar >/dev/null 2>&1; then
    dd if=/dev/urandom of="$dir/secret" bs=1024 count=201 2>/dev/null
    cat "$dir/secret" "$dir/secret" "$dir/secret" "$dir/secret" > "$dir/repeated"
    (cd "$dir" && rar a -idq -m3 -hpvalidation -v64k protected.rar repeated)
    "$tool" --rar-secure repeated "$dir/repeated" validation "$dir"/protected.part*.rar
fi
if [ "${LARGE_ARCHIVES:-0}" = 1 ]; then
    mkdir "$dir/large"
    truncate -s 2147483741 "$dir/large/a"
    cp "$source_file" "$dir/large/z"
    (cd "$dir/large" && 7z a -t7z -ms=off -mhc=off -mx0 large.7z a z >/dev/null)
    "$tool" --large-7z "$dir/large/large.7z" "$dir/large/result"
    cmp "$dir/large/z" "$dir/large/result"
fi
if [ "${LARGE_RAR:-0}" = 1 ]; then
    "$tool" --rar7 "$dir/wide.rar"
    unrar t -idq -mdx6g "$dir/wide.rar"
fi
mkdir "$dir/many"
(
    cd "$dir/many"
    i=1
    while [ "$i" -le 4100 ]; do
        echo "entry $i" >"f$i"
        i=$((i + 1))
    done
    7z a -t7z -mx0 -mhc=off -ms=off -v64k ../many.7z f* >/dev/null
)
"$tool" --many-7z "$dir/many.7z.001" "$dir/selected"
cmp "$dir/selected" "$dir/many/f4100"
if command -v zip >/dev/null && command -v zipnote >/dev/null; then
    # 100 comments of over 40 KiB put the directory above the 3 MB quota.
    (cd "$dir/many" && zip -q -0 ../window.zip f1[0-9][0-9])
    zipnote "$dir/window.zip" | awk '{print} /^@ f/ {for(i=0;i<200;i++)printf "%0200d\n",i}' > "$dir/notes"
    zipnote -w "$dir/window.zip" < "$dir/notes"
    test "$(wc -c < "$dir/window.zip")" -gt 4000000
    "$tool" --window "$dir/window.zip" "$dir/window"
    cmp "$dir/window/f199" "$dir/many/f199"
    "$tool" --split "$dir/window.zip" "$dir/catalogue.zip"
    "$tool" --zip-parts f199 "$dir/many/f199" "$dir"/catalogue.z[0-9]* "$dir/catalogue.zip"
    zip -q -s 0 "$dir/catalogue.zip" --out "$dir/joined.zip"
    cmp "$dir/window.zip" "$dir/joined.zip"
fi
# Check RFC 1950 framing independently before handing the blocks to gzip.
# A prefix distinguishes DICTID from the trailer, even for short input.
{ printf '\001'; cat "$source_file"; } > "$dir/dictionary"
adler32() {
    od -An -v -tu1 "$1" | awk '
    BEGIN { a = 1 }
    { for (i = 1; i <= NF; i++) { a = (a + $i) % 65521; b = (b + a) % 65521 } }
    END { printf "%.0f\n", b * 65536 + a }
    '
}
{
    head -c 6 "$dir/dictionary.z"
    tail -c 4 "$dir/dictionary.z"
} | od -An -v -tu1 | awk -v dictid="$(adler32 "$dir/dictionary")" -v adler="$(adler32 "$source_file")" '
    function word(i) { return (($i * 256 + $(i+1)) * 256 + $(i+2)) * 256 + $(i+3) }
    NF == 10 && $1 == 120 && int($2 / 32) % 2 && ($1 * 256 + $2) % 31 == 0 &&
        word(3) == dictid && word(7) == adler { valid = 1 }
    END { if (!valid) { print "Invalid zlib dictionary wrapper"; exit 1 } }
'
# A non-final stored block supplies exactly the same history to gzip's
# independent Deflate decoder. Keep the encoded Deflate blocks unchanged.
tail -c 32768 "$dir/dictionary" > "$dir/history"
cat "$dir/history" "$source_file" > "$dir/expected"
gzip -nc "$dir/expected" > "$dir/wrapper"
length=$(wc -c < "$dir/history")
emit_byte() { printf "\\$(printf '%03o' "$1")"; }
{
    head -c 10 "$dir/wrapper"
    emit_byte 0
    emit_byte "$((length % 256))"
    emit_byte "$((length / 256))"
    emit_byte "$((255 - length % 256))"
    emit_byte "$((255 - length / 256))"
    cat "$dir/history"
    tail -c +7 "$dir/dictionary.z" | head -c -4
    tail -c 8 "$dir/wrapper"
} > "$dir/dictionary.gz"
gzip -dc "$dir/dictionary.gz" > "$dir/back"
cmp "$dir/expected" "$dir/back"
for option in --check=none --check=crc32 --check=crc64 --check=sha256 \
              --delta=dist=4 --x86 --arm --armthumb --ia64 --sparc --powerpc --arm64
do
    xz --block-size=4096 "$option" --lzma2 -c "$source_file" > "$dir/ref.xz"
    "$tool" "$source_file" "$dir/" "$dir/ref.xz"
done
for level in 1 3 7 8 9; do
    "$tool" --xz-encode "$source_file" "$dir/native-$level.xz" "$level"
    xz -dc "$dir/native-$level.xz" | cmp - "$source_file"
done
"$tool" --xz-extreme "$source_file" "$dir/extreme.xz" 9
xz -dc "$dir/extreme.xz" | cmp - "$source_file"
"$tool" --xz-tuned "$source_file" "$dir/tuned.xz" 9
xz -dc "$dir/tuned.xz" | cmp - "$source_file"
"$tool" --raw-lzma2 "$source_file" "$dir/raw.lzma2" 8
xz --format=raw --lzma2=dict=64KiB -dc "$dir/raw.lzma2" | cmp - "$source_file"
xz --format=raw --lzma2=dict=64KiB,lc=1,lp=3,pb=4 -c "$source_file" > "$dir/ref.lzma2"
"$tool" --decode-lzma2 "$dir/ref.lzma2" "$dir/raw.back" "$(wc -c < "$source_file")"
cmp "$dir/raw.back" "$source_file"
# Threaded XZ includes both optional block sizes. Surround it with
# zero-block streams and padding to check transitions into and out of EOF.
xz -c </dev/null > "$dir/empty.xz"
{
    cat "$dir/empty.xz"
    printf '\000\000\000\000'
    xz --threads=+1 --block-size=4096 -c "$source_file"
    cat "$dir/empty.xz"
} > "$dir/sized.xz"
"$tool" "$source_file" "$dir/" "$dir/sized.xz"
# Branch instruction samples at offsets on both sides of the 32-bit wrap.
{
    printf '\350\001\000\000\000\000\000\000\000\000\000\353\001\000\000\224'
    printf '\110\000\000\001\100\000\000\001\000\360\000\370\000\000\000\220'
    printf '\357\000\000\000\227\000\000\000\347\200\000\000\027\061\000\010\001\002\003\004'
} > "$dir/branches"
if "$riscv"; then
    xz --riscv=start=4294967268 --lzma2 -c "$dir/branches" > "$dir/riscv.xz"
    "$tool" "$dir/branches" "$dir/" "$dir/riscv.xz"
fi
if [ "${XZ_MATRIX:-0}" = 1 ]; then
    filters="delta:XZ_Delta x86:XZ_X86 powerpc:XZ_PPC ia64:XZ_IA64 arm:XZ_ARM armthumb:XZ_Thumb sparc:XZ_SPARC arm64:XZ_ARM64"
    if "$riscv"; then filters="$filters riscv:XZ_RISCV"; fi
    cat "$dir/branches" "$dir/branches" "$dir/branches" "$dir/branches" > "$dir/four"
    count=0
    check_chain() {
        # The word lists below contain only the fixed options and Ada names above.
        for check in none crc32 crc64 sha256; do
            xz --check="$check" $1 --lzma2=dict=64KiB -c "$dir/branches"
        done > "$dir/reference.xz"
        "$tool" --xz-chain "$dir/branches" "$dir/reference.xz" "$dir/native.xz" $2
        xz -dc "$dir/native.xz" > "$dir/back"
        cmp "$dir/four" "$dir/back"
        count=$((count + 1))
        if [ "$3" -lt 3 ]; then
            for pair in $filters; do
                check_chain "$1 --${pair%:*}" "$2 ${pair#*:}" "$(($3 + 1))"
            done
        fi
    }
    check_chain "" "" 0
    echo "$count XZ chains passed with all four checks in both directions"
fi
for arch in x86 arm armthumb ia64 sparc powerpc arm64
do
    xz "--$arch=start=4294967280" --lzma2 -c "$dir/branches" > "$dir/branch.xz"
    "$tool" "$dir/branches" "$dir/" "$dir/branch.xz"
done
"$tool" "$dir/branches" "$dir/branch-"
for file in "$dir"/branch-XZ_*.xz
do
    case "$file" in *XZ_RISCV.xz) "$riscv" || continue ;; esac
    xz -dc < "$file" > "$dir/back"
    cmp "$dir/branches" "$dir/back"
done
# Force an uncompressed chunk, then back-references into its dictionary.
cat src/*.adb | xz -1c > "$dir/packed"
head -c 65536 "$dir/packed" > "$dir/part"
cat "$dir/part" "$dir/part" > "$dir/mixed"
xz -c "$dir/mixed" > "$dir/mixed.xz"
"$tool" "$dir/mixed" "$dir/" "$dir/mixed.xz"
# Cross internal filter buffer boundaries and force dictionary compaction.
for arch in x86 armthumb ia64 arm64 powerpc sparc arm; do
    xz --check=sha256 "--$arch" --delta=dist=256 --lzma2=dict=4KiB -c "$dir/mixed" > "$dir/filtered.xz"
    "$tool" "$dir/mixed" "$dir/" "$dir/filtered.xz"
done
"$tool" --bz-blocks "$dir/mixed" "$dir/parallel.bz2"
bzip2 -dc "$dir/parallel.bz2" > "$dir/back"
cmp "$dir/mixed" "$dir/back"
for level in 3 7 9; do
    "$tool" --xz-encode "$dir/mixed" "$dir/mixed-$level.xz" "$level"
    xz -dc "$dir/mixed-$level.xz" > "$dir/back"
    cmp "$dir/mixed" "$dir/back"
done
# Two independently compressed blocks must share a single stream index.
"$tool" --xz-blocks "$dir/mixed" "$dir/parallel.xz"
xz --robot --list "$dir/parallel.xz" | awk '$1 == "totals" && $2 == 1 && $3 == 2 {ok=1} END {exit !ok}'
"$tool" "$dir/mixed" "$dir/" "$dir/parallel.xz"
xz --block-size=32KiB --check=sha256 -c "$dir/mixed" > "$dir/indexed.xz"
"$tool" "$dir/mixed" "$dir/" "$dir/indexed.xz"
xz -dc "$dir/parallel.xz" > "$dir/back"
cmp "$dir/mixed" "$dir/back"
xz --format=lzma -dc "$dir/native.lzma" > "$dir/back"
cmp "$source_file" "$dir/back"
xz --format=lzma -dc "$dir/stream.lzma" > "$dir/back"
cmp "$source_file" "$dir/back"
xz --format=lzma -dc "$dir/branch-stream.lzma" > "$dir/back"
cmp "$dir/branches" "$dir/back"
echo "Verified both LZMA-alone writers"
xz --format=lzma --lzma1=dict=4KiB -c "$source_file" > "$dir/ref.lzma"
"$tool" "$source_file" "$dir/" "$dir/ref.lzma"
for file in "$dir"/XZ_*
do
    case "$file" in *XZ_RISCV.xz) "$riscv" || continue ;; esac
    xz -dc < "$file" > "$dir/back"
    cmp "$source_file" "$dir/back"
done
bzip2 -dc "$dir/BZIP2_STREAM" > "$dir/back"
cmp "$source_file" "$dir/back"
cp "$source_file" "$dir/data"
for codec in Copy Deflate Deflate64 BZip2 LZMA PPMd; do
    (cd "$dir" && 7z a -tzip -mm="$codec" "reference-$codec.zip" data >/dev/null)
    method=$(7z l -slt "$dir/reference-$codec.zip" | awk '/^Method = / {print $3}')
    case "$codec:$method" in
        Copy:Store|Deflate:Deflate*|Deflate64:Deflate64*|BZip2:BZip2*|LZMA:LZMA*|PPMd:PPMd*) ;;
        *) echo "Skipped stock $codec encoding (7z selected $method)" ;;
    esac
    "$tool" "$source_file" "$dir/" "$dir/reference-$codec.zip"
    "$tool" --directory "$dir/reference-$codec.zip" "$dir/ref-$codec"
    cmp "$source_file" "$dir/ref-$codec/data"
    for protection in AES256 ZipCrypto; do
        zip="protected-$codec-$protection"
        (cd "$dir" && 7z a -tzip -mm="$codec" -mem="$protection" -pvalidation "$zip.zip" data >/dev/null)
        "$tool" --encrypted "$dir/$zip.zip" "$dir/$zip"
        cmp "$source_file" "$dir/$zip/data"
    done
done
"$tool" --encrypted "$dir/aes-mixed.zip" "$dir/aes-mixed"
for name in one two; do
    cmp "$source_file" "$dir/aes-mixed/$name"
    7z x -pvalidation -so "$dir/aes-mixed.zip" "$name" > "$dir/back"
    cmp "$source_file" "$dir/back"
done
if command -v hwzip >/dev/null; then
    mkdir "$dir/legacy"
    for method in SHRINK REDUCE_1 REDUCE_2 REDUCE_3 REDUCE_4 IMPLODE; do
        (cd "$dir/legacy" && hwzip extract "../ZIP_$method.zip" >/dev/null)
        cmp "$source_file" "$dir/legacy/data"
        rm "$dir/legacy/data"
    done
    # Use compressible data so HWZip cannot silently fall back to Store.
    for i in 1 2 3 4; do cat "$source_file"; done > "$dir/legacy/data"
    for method in shrink reduce implode; do
        (cd "$dir/legacy" && hwzip create -m "$method" "$method.zip" data >/dev/null)
        case "$method" in shrink) id=1 ;; reduce) id=5 ;; implode) id=6 ;; esac
        test "$(od -An -tu1 -j8 -N1 "$dir/legacy/$method.zip" | tr -d ' ')" = "$id"
        "$tool" --zip-parts data "$dir/legacy/data" "$dir/legacy/$method.zip"
        echo "Verified HWZip $method input"
    done
else
    echo "Skipped independent Reduce checks (hwzip unavailable)"
fi
for method in STORE DEFLATE BZIP2 LZMA PPMD SHRINK IMPLODE DEFLATE64 XZ
do
    7z x -pvalidation -so "$dir/aes-ZIP_$method.zip" data > "$dir/back"
    cmp "$source_file" "$dir/back"
    7z x -so "$dir/ZIP_$method.zip" data > "$dir/back"
    cmp "$source_file" "$dir/back"
done
if command -v bsdtar >/dev/null; then
    bsdtar -xOf "$dir/ZIP_ZSTANDARD.zip" data > "$dir/back"
    cmp "$source_file" "$dir/back"
    echo "bsdtar verified ZIP method 93"
else
    echo "Skipped external ZIP method 93 check (bsdtar unavailable)"
fi
if command -v brotli >/dev/null; then
    brotli -dc < "$dir/word.br" > "$dir/back"
    cmp "$dir/word" "$dir/back"
    for image in "$dir"/context.br*; do
        brotli -dc < "$image" > "$dir/back"
        cmp "$dir/context" "$dir/back"
    done
fi
for pair in lz4:LZ4_FRAME lz4:LZ4_LINKED brotli:BROTLI_STREAM
do
    codec=${pair%:*}
    if command -v "$codec" >/dev/null; then
        "$codec" -dc < "$dir/${pair#*:}" > "$dir/back"
        cmp "$source_file" "$dir/back"
        echo "$codec verified ${pair#*:}"
    else
        echo "Skipped external ${pair#*:} check ($codec unavailable)"
    fi
done

for archive in "$dir"/*.7z; do
    expected=$source_file
    case "$archive" in */branch-*) expected=$dir/branches ;; esac
    case "$archive" in
        */graph.7z|*/branch-graph.7z)
            7z x -so "$archive" data > "$dir/back"
            cmp "$expected" "$dir/back"
            echo "Verified native BCJ2 graph ${archive##*/}"
            continue ;;
    esac
    for name in one two; do
        7z x -so "$archive" "$name" > "$dir/back"
        cmp "$expected" "$dir/back"
    done
done
cp src/zlib.ads "$dir/one"
cp src/zlib.adb "$dir/two"
for method in Copy LZMA LZMA2 PPMd BZip2 Deflate Deflate64; do
    (cd "$dir" && 7z a -t7z -ms=on -m0="$method" "$method.7z" one two >/dev/null)
    "$tool" --directory "$dir/$method.7z" "$dir/$method"
    cmp "$dir/one" "$dir/$method/one"
    cmp "$dir/two" "$dir/$method/two"
    (cd "$dir" && 7z a -t7z -pvalidation -ms=on -m0="$method" "aes-$method.7z" one two >/dev/null)
    "$tool" --encrypted "$dir/aes-$method.7z" "$dir/aes-$method"
    cmp "$dir/one" "$dir/aes-$method/one"
    cmp "$dir/two" "$dir/aes-$method/two"
done
# A real instruction stream puts branches on both sides of callback boundaries.
head -c 262144 "$tool" > "$dir/program"
(cd "$dir" && 7z a -t7z -m0=BCJ2 branch-raw.7z program >/dev/null)
"$tool" --graph "$dir/branch-raw.7z" "$dir/program"
"$tool" --directory "$dir/branch-raw.7z" "$dir/branch-raw"
cmp "$dir/program" "$dir/branch-raw/program"
for mode in plain encrypted; do
    set -- -m0=BCJ2 -m1=LZMA2 -m2=LZMA -m3=LZMA -mb0:1 -mb0s1:2 -mb0s2:3
    action=--directory
    if [ "$mode" = encrypted ]; then
        set -- "$@" -pvalidation
        action=--encrypted
    fi
    (cd "$dir" && 7z a -t7z "$@" "branch-$mode.7z" program >/dev/null)
    "$tool" --graph "$dir/branch-$mode.7z" "$dir/program"
    "$tool" "$action" "$dir/branch-$mode.7z" "$dir/branch-$mode"
    cmp "$dir/program" "$dir/branch-$mode/program"
done
for filter in BCJ Delta:4 Swap2 Swap4; do
    key=${filter%:*}
    (cd "$dir" && 7z a -t7z -ms=on -m0="$filter" -m1=LZMA2 -mx=1 "$key.7z" program one >/dev/null)
    "$tool" --directory "$dir/$key.7z" "$dir/$key"
    cmp "$dir/program" "$dir/$key/program"
    cmp "$dir/one" "$dir/$key/one"
done
# The stock zstd CLI emits just the frame. Wrap it in minimal ZIP32 records.
if command -v zstd >/dev/null; then
    zstd -q -c "$source_file" > "$dir/frame"
    gzip -nc "$source_file" | tail -c 8 | head -c 4 > "$dir/crc"
    le16() { emit_byte "$(($1 % 256))"; emit_byte "$(($1 / 256))"; }
    le32() { le16 "$(($1 % 65536))"; le16 "$(($1 / 65536))"; }
    packed=$(wc -c < "$dir/frame")
    plain=$(wc -c < "$source_file")
    for id in 93 20; do
        {
            le16 63; le16 0; le16 "$id"; le32 0
            cat "$dir/crc"
            le32 "$packed"; le32 "$plain"; le16 4; le16 0
        } > "$dir/fields"
        {
            printf 'PK\003\004'; cat "$dir/fields"; printf data; cat "$dir/frame"
            printf 'PK\001\002'; le16 63; cat "$dir/fields"
            le16 0; le16 0; le16 0; le32 0; le32 0; printf data
            printf 'PK\005\006'; le32 0; le16 1; le16 1; le32 50; le32 "$((34 + packed))"; le16 0
        } > "$dir/zstd-$id.zip"
        "$tool" "$source_file" "$dir/" "$dir/zstd-$id.zip"
        "$tool" --directory "$dir/zstd-$id.zip" "$dir/out-$id"
        cmp "$source_file" "$dir/out-$id/data"
    done
else
    echo "Skipped stock Zstandard input checks (zstd unavailable)"
fi

"$tool" --zip-count "$dir/count.zip"
7z t "$dir/count.zip" > "$dir/listing"
grep -q 'Folders: 65536' "$dir/listing"

# Optional decoded libarchive regression fixtures, supplied by the tester.
if [ -n "${RAR_FIXTURES_DIR:-}" ]; then
    prefix="$RAR_FIXTURES_DIR/test_read_format_rar"
    unrar p -inul "${prefix}_filter.rar" bsdcat.exe > "$dir/back"
    "$tool" --rar "${prefix}_filter.rar" bsdcat.exe "$dir/back"
    for version in 4 5; do
        for flavor in encrypted encrypted_filenames solid_encrypted solid_encrypted_filenames; do
            file="${prefix}${version}_$flavor.rar"
            for name in a b c d; do
                password=password
                if [ "$flavor" = encrypted ]; then
                    case $name in a|c) password="" ;; d) password=password2 ;; esac
                fi
                unrar p -inul "-p${password:--}" "$file" "$name.txt" > "$dir/back"
                "$tool" --rar "$file" "$name.txt" "$dir/back" "$password"
            done
        done
    done
    echo "RAR legacy filter and encrypted archive checks passed"
fi

# Optional multipart regression sets. Use only the named test cases.
if [ -n "${VOLUME_FIXTURES_DIR:-}" ]; then
    root="$VOLUME_FIXTURES_DIR"
    for base in test_rar_multivolume_single_file test_rar_multivolume_multiple_files \
                test_read_format_rar5_multiarchive test_read_format_rar5_multiarchive_solid; do
        set -- "$root/$base".part*.rar
        unrar lb -v "$1" > "$dir/list"
        sort -u "$dir/list" > "$dir/names"
        test -s "$dir/names"
        while IFS= read -r name; do
            unrar p -inul "$1" "$name" > "$dir/back" </dev/null
            "$tool" --rar-parts "$name" "$dir/back" "$@"
        done < "$dir/names"
    done
    unrar p -inul "$root/test_read_format_rar5_hardlink.rar" file.txt > "$dir/back"
    "$tool" --rar-parts hardlink.txt "$dir/back" "$root/test_read_format_rar5_hardlink.rar"
    printf file.txt > "$dir/back"
    "$tool" --rar-parts symlink.txt "$dir/back" "$root/test_read_format_rar5_symlink.rar"
    for i in 1 2 3 4 5; do
        printf 'This is the data from cabinet part %s.\n' "$i"
    done > "$dir/text"
    for i in 1 2 3; do
        case $i in
            1) head -n 2 "$dir/text" ;;
            2) sed -n 3p "$dir/text" ;;
            3) tail -n 2 "$dir/text" ;;
        esac > "$dir/back"
        "$tool" --cab-parts "test$i.txt" "$dir/back" "$root"/multi_basic_pt[1-5].cab
    done
    echo "Multipart CAB, RAR and RAR5 link checks passed"
fi
