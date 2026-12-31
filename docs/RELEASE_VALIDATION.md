# 0.1.0 release candidate validation

This record covers local Linux x86-64 runs for the [six roadmap milestones](ROADMAP.md).
The working version remains 0.1.0-dev. The candidate uses Alire 2.1.0 and GNAT 15.2.
RISC-V is excluded from the release criteria. Public Alire publication remains pending.

## Validated candidate at af6365e

All six jobs in [GitHub Actions run 52598640014](https://github.com/bracke/zlib/actions/runs/52598640014)
passed for [commit af6365e](https://github.com/bracke/zlib/commit/af6365e343f87bf10601ba719c89fd11c171e6e5)
on `release/0.1.0-candidate`. The run covered the Linux release checklist, Linux
resource checks, compressed TAR adapters, Windows, Intel macOS and Apple silicon macOS.

The local source archive rebuilt from that clean commit matched the tested package
byte for byte. Its SHA-256 applies only to that build. Documentation changes also
change the archive digest. Verify each rebuild against its own `SHA256SUMS`.

```text
4754843b91fcf698e4f3bddce4f7649f442663021849b40090f0a8fb7b41c42c  zlib-0.1.0.tar.gz
```

The [Linux checklist for c114624](https://github.com/bracke/zlib/actions/runs/52591918799)
failed because the local package test used a parent traversal forbidden by `check_zlib`.
The package test now resolves the sibling CryptoLib checkout for local testing.
The published test action still resolves CryptoLib from Alire.

On Linux x86-64 with GNAT 15.2 and Alire 2.1.0, the development, stack-checked
release and extracted package suites each passed all 1,058 tests. The fresh
consumer verified both LZMA writers. GNATprove at level 4 discharged 1,028 checks
in the analyzed units, 311 by flow analysis and 717 by provers.
The ZIP directory tail predicate accounted for six proved checks.
The four new tests exercise XZ metadata destinations, ZIP and ZIP64 directory counts,
oversized decoder callback counts and LZ4 delivery accounting. The Linux archive
attribute checks passed. The reference checks included 228 selected 7z comparisons
with no skips. Zstandard interoperability and all four 1,000-iteration soak seeds
passed with no crashes.

The isolated stack, worker and heap checks passed. All four compressed TAR adapters
passed their checks, and GNU tar listed their outputs. Separate Linux checks
confirmed that XZ index and checkpoint writes rejected a hard link, a symbolic
link and a parent-directory alias of the source. The [paired benchmark](BENCHMARKS.md#candidate-review-after-c114624)
passed the performance checks.

The [package workflow][yml] records the source commit and SHA-256 together.
Reproduce the archive and consumer tests using the
[release package instructions](TESTING.md#release-source-archive).

## Earlier validated candidate at 565952a

The following measurements and archive digest apply only to that earlier revision.

All six jobs in [GitHub Actions run 52533210634](https://github.com/bracke/zlib/actions/runs/52533210634)
passed for commit `565952a` on `release/0.1.0-candidate`. The run covered the Linux release
checklist, Linux resource checks, compressed TAR adapters, Windows, Intel macOS and Apple silicon macOS.

The local source archive for this commit passed all 1,054 packaged tests. A fresh consumer
installed it from the temporary index and verified both LZMA writers. The following SHA-256
identifies that exact archive, including its release manifest. Regenerate the checksum for any rebuild.

```text
7793b0d8b62dcfae61225da09c28ef1e3489cb91db73e84464fb73e3184d3b96  zlib-0.1.0.tar.gz
```

Verify the local copy from the repository root with
`(cd obj/release-candidate && sha256sum -c SHA256SUMS)`.

### Build and public API

The clean build used a source snapshot including new sources, tests, examples, adapters and audit
scripts, with separate sibling checkouts for CryptoLib and Project Tools. Generated object files,
executables and local proof caches were excluded. Follow the [validation commands](TESTING.md)
and [TAR setup](../tar_streams/README.md) to reproduce the checks.

The [consumer check](../tools/bin/release_driver consumer) verified both LZMA writers using
the [release manifest](../alire.release.toml) and the [public example](../examples/lzma_alone_roundtrip.adb).
A path-based build used the public CryptoLib source at revision `b37c4c1`. A separate consumer
installed the 0.1.0 and CryptoLib 0.1.0-dev source archives from a temporary Alire 1.4 index
with SHA-256 hashes, no pins and a fresh settings directory. Both round trips passed.
The public index lacked CryptoLib and zlib 0.1.0 when tested. Public installation requires
both releases to be available. The [testing guide](TESTING.md#release-consumer-and-regression-checks)
describes the separate checks.

- Development and stack-checked release AUnit runs each passed 1,054 tests with zero assertion failures
  or unexpected errors. The examples, tools and smoke test built and ran as described in the roadmap.
- GNATprove at level 4 discharged 1,021 checks in the analyzed units, with 310 by flow analysis
  and 711 by provers. None were justified or unproved.
- The clean snapshot's `tools/bin/check_all` passed, including its built-in `check_zlib` step. It
  verified codec boundaries and ran 14 fuzz targets for 732 iterations without crashes.
  In [driver order](../tools/check_all.adb), the seeds were
  76, 74, 75, 63, 64, 65, 72, 634, 67, 68, 69, 73, 70, 71.
- The Zstandard CLI interoperability check passed. The soak ran 1,000 round trips and 1,000 mutations
  per seed for 74, 917, 31415 and 98765. All 4,000 round trips passed. Mutations produced successful
  decodes or deterministic errors. There were no crashes or failing seeds to retain.

A separate release harness decoded 2,147,483,665 zero bytes in each of
LZ4, Brotli, BZip2 and XZ using `Process_Stream`. Reference encoders read
from `/dev/zero` with the input capped at that length. Brotli used quality 1
and XZ used preset 0 with 4 MiB blocks. Each run checked every byte,
the exact 64-bit output limit, the delivered count and the final status.

### External comparisons

The Linux checks used 7-Zip 23.01, Info-ZIP zip 3.0 and unzip 6.00, gzip 1.12, bzip2 1.0.8,
XZ Utils 5.4.5, Zstandard 1.5.5, Brotli 1.1.0, LZ4 1.9.4 and bsdtar 3.7.2.

- [Reference checks](../tools/bin/codec_interop --required) passed, including 228 selected bidirectional
  7z checks with zero skips, both LZMA-alone directions, linked and independent LZ4 frames, Brotli
  and ZIP method 93. XZ Utils recovered both known-size and end-marker streams. Stock 7-Zip
  extracted both BCJ2 graphs built from plain input. HWZip 2.4 extracted all four Reduce factors,
  Shrink and Implode. Ada recovered HWZip Shrink, Reduce factor 4 and Implode archives after
  checking their method IDs. A separate run deliberately substituted incorrect XZ output. The byte comparison
  stopped the script with a nonzero exit status.
- The compressed TAR adapter suite passed with Tarlib 0.1.0 and Hostkit 0.2.0-dev. All four
  wrappers recovered the same 131,584-byte TAR stream, also checked with GNU tar.

### Resources and throughput

The [heap sweep](HEAP_USAGE.md) finished 84 successful cases and 1,053 allocation refusals
with zero tracked live bytes. The [worker matrix](worker_usage.csv) covered 52 scenarios,
including 18 memory failures. For two XZ workers on 65,549 pseudorandom bytes, removing
callback restaging and the empty transform reduced the worker secondary stack peak from
217,280 to 151,728 bytes. The [updated XZ encoder](BENCHMARKS.md#xz-encoder-and-indexed-decoder)
reduced that measurement to 76,768 bytes. The release resource CI script passed locally.
See the [stack watermarks](STACK_USAGE.md) and
[dynamic frame review](DYNAMIC_FRAMES.md) for separate task and secondary stack figures.

For solid extraction, each of four files contained 4 MiB of zeros followed by a distinct ASCII
digit from 1 to 4. Stock 7-Zip created a single solid block. Each release build extracted the
archive three times into fresh directories. Every extracted member matched its input.

| Reader | Peak RSS in KiB, three runs | Median KiB |
| --- | --- | ---: |
| Before the shared parser | 9,692 / 9,616 / 9,624 | 9,624 |
| Shared parser | 9,876 / 10,072 / 9,968 | 9,968 |

Median RSS initially increased by 344 KiB (3.6%). A second run alternated the readers for 15
pairs pinned to CPU 2. The earlier reader used 9,036 to 9,280 KiB with a median of 9,204 KiB.
The shared parser used 8,948 to 9,208 KiB with a median of 9,004 KiB. Every member matched.
The increase did not reproduce. These process-wide readings include runtime and allocator
overhead. To repeat the initial three-run measurement in a fresh directory,
set `CHECK` to the absolute path of each release build's `tools/bin/codec_interop_check`.

```sh
set -e
for i in 1 2 3 4; do
    head -c 4194304 /dev/zero > "member$i"
    printf '%s' "$i" >> "member$i"
done
7z a -t7z -ms=on -m0=LZMA2:d=1m -mmt=1 solid.7z member*
for i in 1 2 3; do
    /usr/bin/time -f '%M KiB RSS' "$CHECK" --directory solid.7z "out$i"
    for f in member*; do cmp "$f" "out$i/$f"; done
done
```

All [56 benchmark cases](BENCHMARKS.md#cross-codec-matrix) verified the decoded bytes.
Of 52 paired cases, 26 encoded faster and 27 decoded faster by median throughput.
The four standalone LZMA cases establish a new baseline. Host load limited timing precision.

Three [repeat runs](BENCHMARKS.md#follow-up-measurements-after-xz-worker-changes)
after the XZ change passed the paired performance checks. After two noisy runs, the host
averaged 85% idle during the final run. Median paired throughput ratios were 0.991
for encoding and 1.018 for decoding. Encoding was faster in 23 of 52 cases and
decoding in 30 of 52.

[yml]: https://github.com/bracke/zlib/blob/af6365e343f87bf10601ba719c89fd11c171e6e5/.github/workflows/release.yml
