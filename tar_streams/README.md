# Compressed TAR streams

This optional integration crate adapts Zlib filters to Tarlib. Leave the two
core crates independent. Use sibling checkouts of `zlib`, `tarlib`, `cryptolib`
and `hostkit`. From this directory run the following commands.

```sh
alr update
alr build
./bin/check_tar_streams /tmp/sample.tar.
```

The check writes four files with the supplied prefix and reads each one back.
Use a fresh prefix. See [the complete example](src/check_tar_streams.adb).

Wrap a caller-owned output in an aliased `Tar_Streams.Sink` and pass it to
`Tarlib.Writers.Initialize`. Finish the TAR writer before calling `Sink.Finish`.
Wrap an input in `Tar_Streams.Source` and pass it to `Tarlib.Readers.Initialize`.
After the final entry call `Source.Finish` to validate the outer stream through
EOF. Check each Tarlib status. The caller opens and closes the underlying
streams. Keep them alive until the adapters have finished.

Choose `Gzip`, `Zstandard`, `XZ` or `BZip2`. XZ and BZip2 concatenate
independent streams of up to 64 KiB of TAR data. Their input adapters use a
decoder task with a bounded handoff buffer and accept up to `Natural'Last`
decoded bytes. A third-party XZ input may have a much larger block. Errors
map to Tarlib input or output failures. Tarlib owns TAR parsing and metadata.

`Codec_Status` preserves explicit codec failures. Gzip and Zstandard
streaming exceptions map to `Invalid_Header` on decode. Check the Tarlib
result first because the underlying stream can fail independently.
The check also exercises empty TAR archives, directories, long USTAR paths,
three-byte reads, truncated trailers and rejected writes in memory.
