with Ada.Unchecked_Deallocation;
with Interfaces;
with AUnit.Assertions; use AUnit.Assertions;
with Zlib;
with Zlib_Fixture_Data;
with Zlib_Conformance_Test_Support;

package body Zlib_Consumer_Fixture_Tests is
   use type Zlib.Byte;
   use type Zlib.Status_Code;

   package F renames Zlib_Fixture_Data;
   package S renames Zlib_Conformance_Test_Support;

   overriding function Name
     (T : Test_Case)
      return AUnit.Message_String
   is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib consumer fixtures");
   end Name;

   procedure Assert_Roundtrip_All_Modes
     (Plain   : Zlib.Byte_Array;
      Message : String)
   is
      Status : Zlib.Status_Code;
   begin
      for Mode in Zlib.Compression_Mode loop
         declare
            Encoded : constant Zlib.Byte_Array := Zlib.Deflate (Plain, Mode, Status);
         begin
            Assert (Status = Zlib.Ok, Message & ": Deflate status");
            S.Assert_One_Shot_OK
              (Encoded, Zlib.Zlib_Header, Plain, Message & ": one-shot roundtrip");
            S.Assert_Streaming_OK
              (Encoded, Zlib.Zlib_Header, Plain, 2, 1,
               Message & ": streaming roundtrip");
         end;
      end loop;
   end Assert_Roundtrip_All_Modes;

   procedure Test_Version_Git_Shaped_Payloads
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
   begin
      Assert_Roundtrip_All_Modes (F.Plain_Git_Empty_Blob, "Git empty blob");
      Assert_Roundtrip_All_Modes (F.Plain_Git_Blob, "Git blob with NUL separator");
      Assert_Roundtrip_All_Modes (F.Plain_Git_Tree_Like, "Git tree-like binary data");
      Assert_Roundtrip_All_Modes (F.Plain_Git_Commit_Like, "Git commit-like text");

      declare
         Status : Zlib.Status_Code;
         Encoded : constant Zlib.Byte_Array :=
           Zlib.Deflate_Dynamic (F.Plain_Git_Blob, Status);
         Decoded : Zlib.Byte_Array (1 .. F.Plain_Git_Blob'Length);
         Decoded_Status : Zlib.Status_Code;
      begin
         Assert (Status = Zlib.Ok, "Git fixture dynamic compression status");
         Decoded := Zlib.Inflate (Encoded, Decoded_Status);
         Assert (Decoded_Status = Zlib.Ok, "Git fixture inflate status");
         Assert (Decoded (8) = 16#00#, "Git fixture preserves NUL separator");
         S.Assert_Bytes_Equal
           (Decoded, F.Plain_Git_Blob, "Zlib does not parse Git headers");
      end;
   end Test_Version_Git_Shaped_Payloads;

   procedure Test_Httpclient_Body_Fixtures
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
   begin
      S.Assert_Streaming_OK
        (F.GZip_Binary, Zlib.GZip, F.Plain_Http_Binary, 1, 1,
         "HttpClient gzip binary body");
      S.Assert_Streaming_OK
        (F.Zlib_Binary, Zlib.Zlib_Header, F.Plain_Binary, 1, 1,
         "HttpClient deflate/zlib binary body");
      S.Assert_Streaming_OK
        (F.GZip_Binary, Zlib.GZip, F.Plain_Http_Binary, 3, 2,
         "HttpClient chunked-like split gzip body");
      S.Assert_Streaming_OK
        (F.Zlib_Binary, Zlib.Zlib_Header, F.Plain_Binary, 3, 2,
         "HttpClient chunked-like split zlib body");
      S.Expect_Streaming_Zlib_Error
        (F.Missing_GZip_Trailer, Zlib.GZip,
         "HttpClient truncated gzip response maps to Zlib_Error");
      S.Expect_Streaming_Zlib_Error
        (F.Truncated_Zlib_Adler, Zlib.Zlib_Header,
         "HttpClient truncated zlib response maps to Zlib_Error");
      S.Expect_Streaming_Zlib_Error
        (F.Bad_GZip_CRC32, Zlib.GZip,
         "HttpClient bad gzip checksum maps to Zlib_Error");
      S.Expect_Streaming_Zlib_Error
        (F.Bad_Zlib_Adler, Zlib.Zlib_Header,
         "HttpClient bad Adler checksum maps to Zlib_Error");
   end Test_Httpclient_Body_Fixtures;

   procedure Test_LZ4_Public_Decoder
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Frame : constant Zlib.Byte_Array :=
        [16#04#, 16#22#, 16#4D#, 16#18#, 16#60#, 16#40#, 16#82#,
         16#05#, 16#00#, 16#00#, 16#80#,
         Character'Pos ('h'), Character'Pos ('e'), Character'Pos ('l'),
         Character'Pos ('l'), Character'Pos ('o'),
         16#00#, 16#00#, 16#00#, 16#00#];
      Plain : constant Zlib.Byte_Array :=
        [Character'Pos ('h'), Character'Pos ('e'), Character'Pos ('l'),
         Character'Pos ('l'), Character'Pos ('o')];
      Status : Zlib.Status_Code;
   begin
      declare
         Decoded : constant Zlib.Byte_Array := Zlib.LZ4 (Frame, Status, 64);
      begin
         Assert (Status = Zlib.Ok, "LZ4 uncompressed frame status");
         S.Assert_Bytes_Equal (Decoded, Plain, "LZ4 uncompressed frame payload");
      end;
      declare
         Decoded : constant Zlib.Byte_Array := Zlib.LZ4 (Frame, Status, 4);
      begin
         Assert (Status = Zlib.Insufficient_Memory, "LZ4 decoded-size limit status");
         Assert (Decoded'Length = 0, "LZ4 decoded-size limit returns no partial output");
      end;
   end Test_LZ4_Public_Decoder;

   procedure Test_LZ4_Block_Boundaries (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Zlib.Byte_Array;
      Magic : constant Zlib.Byte_Array := [4, 34, 77, 24];
      Independent : constant Zlib.Byte_Array := Magic & [96, 64, 130];
      Linked : constant Zlib.Byte_Array := Magic & [64, 64, 192];
      Checked : constant Zlib.Byte_Array := Magic & [112, 64, 173];
      Tail : constant Zlib.Byte_Array := [0, 0, 0, 0];
      Empty_Raw : constant Zlib.Byte_Array := [0, 0, 0, 128];
      --  A single raw A followed by a distance-one match and five literals.
      Pair : constant Zlib.Byte_Array := [1, 0, 0, 128, 65, 9, 0, 0, 0, 4, 1, 0, 80, 66, 67, 68, 69, 70];
      Extensions : constant Zlib.Byte_Array (1 .. 256) := [others => 255];
      Prefix : constant Zlib.Byte_Array := Independent & [11, 1, 0, 0, 31, 65, 1, 0] & Extensions;
      Last_Literals : constant Zlib.Byte_Array := [80, 66, 67, 68, 69, 70];
      Status : Zlib.Status_Code;
   begin
      Assert (Zlib.LZ4 (Independent & Pair & Tail, Status)'Length = 0
              and then Status = Zlib.Invalid_Distance, "independent blocks cannot share history");
      Assert (Zlib.LZ4 (Linked & Pair & Tail, Status) = [1 .. 9 => 65, 10 => 66, 11 => 67, 12 => 68, 13 => 69, 14 => 70]
              and then Status = Zlib.Ok, "linked blocks share history");
      Assert (Zlib.LZ4 (Prefix & [231] & Last_Literals & Tail, Status)'Length = 65_536
              and then Status = Zlib.Ok, "decoded block exactly at the limit");
      Assert (Zlib.LZ4 (Prefix & [232] & Last_Literals & Tail, Status)'Length = 0
              and then Status = Zlib.Invalid_Block_Type, "decoded block exceeds its descriptor");
      Assert (Zlib.LZ4 (Independent & Empty_Raw & Tail, Status)'Length = 0
              and then Status = Zlib.Ok, "empty raw block before the end marker");
      Assert (Zlib.LZ4 (Checked & Empty_Raw & [5, 93, 204, 2] & Tail, Status)'Length = 0
              and then Status = Zlib.Ok, "empty raw block has an XXH32 checksum");
      Assert (Zlib.LZ4 (Checked & Empty_Raw & Tail & Tail, Status)'Length = 0
              and then Status = Zlib.Invalid_Checksum, "empty block checksum is verified");
   end Test_LZ4_Block_Boundaries;

   procedure Test_Alone_Writer (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32, Interfaces.Unsigned_64;
      type Buffer is access Byte_Array;
      procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Buffer);
      Data : Buffer := new Byte_Array (17 .. 17 + 131_072);
      Seed : Interfaces.Unsigned_32 := 1;
      procedure Test (Input : Byte_Array) is
         Status : Status_Code;
         Image : constant Byte_Array := LZMA_Alone_Compress (Input, Status);
         Offset, Written : Natural := 0;
         Total : Interfaces.Unsigned_64;
         procedure Read (B : out Byte_Array; N : out Natural) is
         begin
            N := Natural'Min (7, Natural'Min (B'Length, Image'Length - Offset));
            B (B'First .. B'First + N - 1) := Image (Image'First + Offset .. Image'First + Offset + N - 1);
            Offset := Offset + N;
         end Read;
         procedure Consume (B : Byte_Array; Continue : in out Boolean) is
            pragma Unreferenced (Continue);
         begin
            Assert (B = Input (Input'First + Written .. Input'First + Written + B'Length - 1), "callback bytes");
            Written := Written + B'Length;
         end Consume;
      begin
         Assert (Status = Ok and then Image'Length >= 18, "known-size stream");
         Assert (Image (Image'First .. Image'First + 4) = [93, 0, 0, 1, 0], "properties and dictionary");
         Assert (LZMA_Alone (Image, Status, Input'Length) = Input and then Status = Ok, "one-shot round trip");
         LZMA_Alone_Decompress_Stream (Read'Access, Consume'Access, Input'Length, Total, Status, 65_536);
         Assert (Status = Ok and then Written = Input'Length and then Total = Input'Length, "fragmented stream");
         declare
            Stream : Buffer := new Byte_Array (1 .. 2 * Input'Length + 128);
            Sent, Used : Natural := 0;
            procedure Supply (B : out Byte_Array; N : out Natural) is
            begin
               N := Natural'Min (17, Natural'Min (B'Length, Input'Length - Sent));
               if N > 0 then
                  B (B'First .. B'First + N - 1) := Input (Input'First + Sent .. Input'First + Sent + N - 1);
               end if;
               Sent := Sent + N;
            end Supply;
            procedure Save (B : Byte_Array) is
            begin
               Assert (B'Length > 0, "nonempty callback");
               Stream (Used + 1 .. Used + B'Length) := B;
               Used := Used + B'Length;
            end Save;
            procedure Invalid (B : out Byte_Array; N : out Natural) is
            begin
               B (B'First) := 0;
               N := B'Length + 1;
            end Invalid;
            procedure Refuse (B : Byte_Array) is
               pragma Unreferenced (B);
            begin
               raise Storage_Error;
            end Refuse;
         begin
            LZMA_Alone_Compress_Stream (Supply'Access, Save'Access, Status);
            Assert (Status = Ok and then Stream (6 .. 13) = [1 .. 8 => 255], "unknown size");
            Assert (LZMA_Alone (Stream (1 .. Used), Status, Input'Length) = Input and then Status = Ok, "EOS");
            Used := 0;
            LZMA_Alone_Compress_Stream (Invalid'Access, Save'Access, Status);
            Assert (Status = Input_File_Error, "invalid reader count");
            LZMA_Alone_Compress_Stream (Supply'Access, Refuse'Access, Status);
            Assert (Status = Insufficient_Memory, "failed consumer");
            Free (Stream);
         exception
            when others =>
               Free (Stream);
               raise;
         end;
      end Test;
   begin
      for B of Data.all loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         B := Byte (Interfaces.Shift_Right (Seed, 24));
      end loop;
      Test ([]);
      Test (Data (17 .. 17));
      for N in 65_535 .. 65_537 loop
         Test (Data (17 .. 16 + N));
      end loop;
      Data.all := [others => 7];
      Test (Data.all);
      Free (Data);
   exception
      when others =>
         Free (Data);
         raise;
   end Test_Alone_Writer;

   procedure Test_LZMA_Alone_Public_Decoder
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Frame : constant Zlib.Byte_Array :=
        [16#5D#, 16#00#, 16#00#, 16#80#, 16#00#,
         16#FF#, 16#FF#, 16#FF#, 16#FF#, 16#FF#, 16#FF#, 16#FF#, 16#FF#,
         16#00#, 16#34#, 16#19#, 16#49#, 16#EE#, 16#8E#, 16#68#, 16#21#,
         16#FF#, 16#FF#, 16#FF#, 16#B9#, 16#E0#, 16#00#, 16#00#];
      Plain : constant Zlib.Byte_Array :=
        [Character'Pos ('h'), Character'Pos ('e'), Character'Pos ('l'),
         Character'Pos ('l'), Character'Pos ('o')];
      Status : Zlib.Status_Code;
   begin
      declare
         Decoded : constant Zlib.Byte_Array := Zlib.LZMA_Alone (Frame, Status, 5);
      begin
         Assert (Status = Zlib.Ok, "LZMA-alone end-marker stream status");
         S.Assert_Bytes_Equal (Decoded, Plain, "LZMA-alone end-marker stream payload");
      end;
      declare
         Decoded : constant Zlib.Byte_Array := Zlib.LZMA_Alone (Frame, Status, 4);
      begin
         Assert (Status = Zlib.Insufficient_Memory, "LZMA-alone decoded-size limit status");
         Assert (Decoded'Length = 0, "LZMA-alone limit returns no partial output");
      end;
   end Test_LZMA_Alone_Public_Decoder;

   overriding procedure Register_Tests
     (T : in out Test_Case)
   is
      use AUnit.Test_Cases;
   begin
      Registration.Register_Routine
        (T, Test_Version_Git_Shaped_Payloads'Access,
         "version Git-shaped payloads roundtrip without header parsing");
      Registration.Register_Routine
        (T, Test_Httpclient_Body_Fixtures'Access,
         "HttpClient compressed body fixtures stream exactly");
      Registration.Register_Routine
        (T, Test_LZ4_Public_Decoder'Access,
         "public LZ4 decoder validates frames and output limits");
      Registration.Register_Routine
        (T, Test_LZ4_Block_Boundaries'Access, "LZ4 block history, decoded size and empty blocks");
      Registration.Register_Routine
        (T, Test_Alone_Writer'Access, "known-size LZMA-alone writer and fragmented decoding");
      Registration.Register_Routine
        (T, Test_LZMA_Alone_Public_Decoder'Access,
         "public LZMA-alone decoder handles end markers and limits");
   end Register_Tests;
end Zlib_Consumer_Fixture_Tests;
