# Dynamic frames

The [current survey](STACK_USAGE.md#compiler-survey) has 82 dynamic
frames without a compiler bound. The optimized-site check located 36
allocation expressions in records with no named dynamic objects.
The 7z entry reader has a 3,312-byte reported frame plus a salt
array limited to 16 bytes. The shared layout and coder readers each use
80 static bytes. The section terminator uses 64 static bytes and the substream reader uses 1,136. The
LZMA-alone writer uses 208 static bytes. Its dictionary and probability
tables are heap-owned. Frame sizes exclude callees.

The XZ callback decoder has a 4,896-byte frame plus up to 16 job
descriptors. Compressed and decoded payloads are heap-owned. Its workers
decode one block with the serial path and cannot launch another batch.
The index scanner has an 8,592-byte static frame including its 8 KiB page.
The indexed read and encoder loop frames are bounded at 816 and 1,200 bytes.
The outer encoder uses 544 static bytes. The arena codec uses 608 static bytes.
The push loop uses 240 static bytes with queued jobs in the heap-owned session.
Trailer comparison uses a fixed 4 KiB page in the bounded 4,304-byte decoder frame.
The verified range visitor has a 1,008-byte frame plus at most 16 jobs.
Each job holds a pointer to its verified output.
The caller-buffer verifier has an 8,752-byte bounded frame, including an
8 KiB input page. Checkpoint creation uses a bounded 17,872-byte frame
and a 4,224-byte save helper. Saved reads use a bounded 4,992-byte frame
and an 8,416-byte source fingerprint helper. Both keep snapshot and
decoder arenas on the heap.

On Linux x86-64, GNAT 15.2 reports 1,104 static bytes for the open-file identity
check and 16 static bytes for the ZIP directory tail predicate. The POSIX check
uses `Join_Strings` for the NUL-terminated destination path. The path length
does not increase its task-stack frame.

Six records from the earlier review appeared with
the callback codecs and parallel archive writers.

| Routine | Source-level bound |
| --- | --- |
| `XZ_Decompress_Stream` | Header up to 1,020 bytes, check up to 32 bytes and an eight-byte legacy header expression |
| `Stream_Encoders.Encode` | LZ4 descriptor of two or ten bytes |
| `Parallel_Jobs.Run` | Up to 16 task objects and 16 results, with worker stacks separate |
| `Write_ZIP_Members` | At most 16 job records with staged payload files |
| `Write_Folders` | At most 16 staged file handles per batch |
| `Deflate_Raw_Stream` | At most 16 jobs with heap-owned input, preceding history and result |

## Earlier review of 52 dynamic frames

These are the 52 GNAT 15 Linux release frames originally marked `dynamic`
without a bound. The numbers identify individual reported functions, including
compiler clones and container instantiations. After the changes **45 remain**
in that category. GCC names dynamic objects in 36 of the 45 call graph
records. The other nine have 22 allocation sites visible in the optimized
compiler output. All nine have source-level limits in this build. The
limits below apply to the objects, excluding alignment, generated bookkeeping
and callees. They do not give exact stack high-water marks.

The original ten records without named objects included a copy of the
decrypted 7z header sized by archive data (row 34). The reader now borrows
the slice and GCC reports 384 bytes, dynamic with a bound. The staged
output path also contained two copies of a path-dependent expression after
inlining (row 36). Both are gone. The three Brotli mode and context arrays
now use one byte per element, reducing their combined upper limit from
70,656 to 17,664 bytes.

## Recover the inlined allocations

Build the standalone audit and release tools from the repository root with
`alr exec -- gprbuild -P tools/drivers/drivers.gpr`.

Run the following separately from the [stack probe](STACK_USAGE.md).
The driver joins the call graph to the optimized code by compiler symbol.
It fails if a frame marked dynamic with zero objects has no matching
allocation. Check the source expressions when the output changes.

```sh
alr build --release -- --subdirs=stack_sites -j3 -cargs:Ada \
    -fstack-usage -fcallgraph-info=su,da -fdump-tree-optimized-lineno
./tools/bin/audit_driver sites
```

For the other frames, inspect the object lists with
`grep 'bytes (dynamic)' obj/release/stack_sites/*.ci`. Match the object file
as well as the routine name. The six GNAT vector instances share the same
source location in `a-convec.adb`. Its repeated-item aggregates depend on
the insertion count. Recheck these rows if adding bulk repeated-item inserts.

| # | Unit and routine | Object and assessment |
|---:|---|---|
| 1 | AR reader · Insert | Member vector appends one record at a time. |
| 2 | AR reader · Extract_Entry | Raw and Chunk each take at most 8,192 bytes. |
| 3 | Brotli decoder · Read_Code.Constprop | Inlined Lengths uses the bounded alphabet from row 5. |
| 4 | Brotli decoder · Read_Context_Map | Group covers up to 256 trees plus 16 run codes. |
| 5 | Brotli decoder · Read_Code | Lengths follows the alphabet. The largest call uses 704 commands. |
| 6 | Brotli decoder · Decode | Modes, Literal_Map and Distance_Map hold up to 256, 16,384 and 1,024 bytes. |
| 7 | bzip2 decoder · Run | Lengths covers at most 256 data symbols plus two. |
| 8 | bzip2 encoder · Encode_Block | Both Source and Result pairs use the 258-symbol limit. |
| 9 | bzip2 encoder · Write_Blocks | Repeat uses Max_Run of 255 bytes. |
| 10 | bzip2 lengths · Make_Code_Lengths | Heap, Weight and Parent scale with the bounded codec alphabets. |
| 11 | CAB reader · Read_File_Record | Text follows the validated name, at most 4,096 bytes. |
| 12 | CPIO reader · Insert | Member vector appends one record per entry. |
| 13 | CPIO reader · Extract_Entry | Raw and Chunk each take at most 8,192 bytes. |
| 14 | Fast Inflate · Dynamic_Block | All_Lengths uses the sum of two five-bit counts plus 258, at most 320. |
| 15 | Fuzzing · Decode_Tiny_Stream | Decoded uses the tiny generated expectation plus nine bytes. |
| 16 | Fuzzing · Mutated | Copies generated inputs or corpus entries up to 16,384 bytes, plus mutations. |
| 17 | Fuzzing · Wrapper_Mix_Once | Joined gzip members use generated payloads under 96 and 48 bytes. |
| 18 | Fuzzing · Flush_Roundtrip_Once | Input and output slices are capped at nine and seven bytes respectively. |
| 19 | Fuzzing · Tiny_Buffer_Once | Joined members use generated payloads under 96 and 48 bytes. |
| 20 | Fuzzing · Run | Two outputs use at most 8 and 32 bytes. Dictionary mutation takes at most 33 bytes. |
| 21 | Huffman builder · Build_Lengths | Symbols, Weights and Built count present symbols in Deflate alphabets. |
| 22 | ISO reader · Insert | Member vector appends one record per directory entry. |
| 23 | ISO reader · Walk_Directory | Raw holds a one-byte-length name, up to 255 bytes. Depth guard is 100. |
| 24 | ISO reader · Extract_Entry | Raw and Chunk can coexist at 32,768 bytes each. Budget for both. |
| 25 | POSIX files · Set_Modification_Time | Removed. NUL-terminated path now built in result storage. |
| 26 | POSIX files · Create_New | Removed. Error messages use Join_Strings. |
| 27 | POSIX files · Replace | Removed. Both terminated paths and error messages use result storage. |
| 28 | POSIX files · Insert | Directory entry vector appends one record at a time. |
| 29 | POSIX files · List_Directory | Removed. Directory error uses Join_Strings. |
| 30 | RAR reader · Insert | Member vector appends one record per member. |
| 31 | RAR reader · Extract_Entry | Raw and Chunk each take at most 8,192 bytes. |
| 32 | 7z coders · AES_Descriptor_Bytes | Removed. Fixed 18-byte properties buffer for the required 16-byte IV. |
| 33 | 7z folder decoding · Run | Salt has at most 16 bytes from the descriptor. |
| 34 | 7z header reading · Decode_Encoded_Header | Bounded after borrowing the decrypted header slice. |
| 35 | 7z volumes · Suffix | Decimal image of Positive and short zero padding. |
| 36 | Staged output · Create | Only the decimal counter image and suffix remain, at most 11 and 24 bytes. |
| 37 | Windows paths · Long_Path_Form | Removed. Prefixed drive and UNC paths use result storage. |
| 38 | Zstd decoder · Load | Both Counts arrays use sequence alphabets up to code 52. |
| 39 | Zstd decoder · Arena_Literals | Up to 128 KiB when unused history cannot hold regenerated literals. |
| 40 | Zstd dictionaries · Load | Counts has 32, 53 or 36 slots for offset, match or literal lengths. |
| 41 | Zstd dictionaries · Learned | Counts matches the sequence frequency tables, at most 53 entries. |
| 42 | Zstd encoder · Write_Sequences | Three count arrays are indexed by sequence codes, each at most 53 slots. |
| 43 | Zstd encoder · Write_Sequences.Bmi2 | Same three count arrays as row 42, also present in the BMI2 clone. |
| 44 | Zstd frames · Insert | Vector insertions append individual items. Payload bytes use separate output storage. |
| 45 | Zstd frames · Read_Range.Constprop | Jobs, worker pool and generated pool storage follow the 16-worker limit. |
| 46 | Zstd frames · Parallel_Decode | Jobs and task pool follow the worker limit of 16. |
| 47 | Zstd frames · Decode_Stream | Jobs, Plain, pool, pool metadata and dispatch order use up to 16 slots. |
| 48 | Zstd frames · Encode_Frames | Jobs follows the worker limit of 16. |
| 49 | Zstd Huffman · Read_Table | Stream is a slice of the compressed weight section of at most 127 bytes. |
| 50 | Zstd Huffman · Build_Encode | Compact, Lengths and Symbols use at most 256 byte values. |
| 51 | Zlib · Finish_Decoded_Payload.Isra | Per-folder coder tables use heap storage sized from the header. |
| 52 | Zlib · Extract_Seven_Zip_Entry | Graph_Methods and Coders use up to eight entries. Salt uses up to 16 bytes. |

Rows 15–20 are repository fuzz helpers. Alphabet and vector limits refer to
the current callers. The generic helpers do not impose all those limits
themselves. Unconstrained results can use GNAT secondary stack chunks on the
heap. This review covers the library objects in this build, excluding callees
in the runtime, native OS libraries and other platform bodies.
