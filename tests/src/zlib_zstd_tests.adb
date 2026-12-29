with AUnit.Assertions; use AUnit.Assertions;

with Ada.Directories;
with Ada.Streams.Stream_IO;

with Interfaces;

with Zlib;
with Zlib.Wait_For_CPU_Tick;
with Zlib.Zstd_Decoder;
with Zlib.Zstd_Bits;
with Zlib.Zstd_Encoder;
with Zlib.Zstd_FSE;
with Zlib.Zstd_Huffman;
with Zlib.Zstd_Tables;
with Zlib.Zstd_XXH64;

with Zlib_Zstd_Fixtures;

package body Zlib_Zstd_Tests is

   use type Interfaces.Unsigned_64;
   use type Zlib.Byte;
   use type Zlib.Byte_Array;
   use type Zlib.Status_Code;

   overriding
   function Name (T : Test_Case) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib.Zstd codec");
   end Name;

   procedure Assert_Same
     (Got   : Zlib.Byte_Array;
      Want  : Zlib.Byte_Array;
      Label : String);

   procedure Assert_Same
     (Got   : Zlib.Byte_Array;
      Want  : Zlib.Byte_Array;
      Label : String) is
   begin
      Assert (Got'Length = Want'Length,
              Label & ": length must be" & Natural'Image (Want'Length)
              & ", got" & Natural'Image (Got'Length));

      for Index in 0 .. Natural'Min (Got'Length, Want'Length) - 1 loop
         Assert (Got (Got'First + Index) = Want (Want'First + Index),
                 Label & ": byte" & Natural'Image (Index) & " differs");
      end loop;
   end Assert_Same;

   procedure Assert_Decodes
     (Payload : Zlib.Byte_Array;
      Plain   : Zlib.Byte_Array;
      Label   : String);

   procedure Assert_Decodes
     (Payload : Zlib.Byte_Array;
      Plain   : Zlib.Byte_Array;
      Label   : String)
   is
      Status  : Zlib.Status_Code;
      Decoded : constant Zlib.Byte_Array :=
        Zlib.Zstd_Decoder.Decode (Payload, Status);
   begin
      Assert (Status = Zlib.Ok,
              Label & ": status must be Ok, got "
              & Zlib.Status_Code'Image (Status));
      Assert_Same (Decoded, Plain, Label);
   end Assert_Decodes;

   procedure Assert_Round_Trip
     (Plain : Zlib.Byte_Array;
      Label : String);

   procedure Assert_Round_Trip
     (Plain : Zlib.Byte_Array;
      Label : String)
   is
      Encode_Status : Zlib.Status_Code;
      Coded : constant Zlib.Byte_Array :=
        Zlib.Zstd_Encoder.Encode (Plain, Encode_Status);
   begin
      Assert (Encode_Status = Zlib.Ok,
              Label & ": encode must be Ok, got "
              & Zlib.Status_Code'Image (Encode_Status));
      Assert_Decodes (Coded, Plain, Label & " round trip");
   end Assert_Round_Trip;

   --  Decoding streams from the real encoder.

   procedure Test_Stock_Empty (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Empty : constant Zlib.Byte_Array (1 .. 0) := [others => 0];
   begin
      Assert_Decodes (Zlib_Zstd_Fixtures.Empty_ZST, Empty, "stock empty");
   end Test_Stock_Empty;

   procedure Test_Stock_Hello (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Assert_Decodes
        (Zlib_Zstd_Fixtures.Hello_ZST, Zlib_Zstd_Fixtures.Hello_Plain,
         "stock hello");
   end Test_Stock_Hello;

   procedure Test_Stock_Runs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Assert_Decodes
        (Zlib_Zstd_Fixtures.Runs_ZST, Zlib_Zstd_Fixtures.Runs_Plain,
         "stock runs");
   end Test_Stock_Runs;

   procedure Test_Stock_Noise (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      --  Incompressible: exercises raw literals and raw blocks.
      Assert_Decodes
        (Zlib_Zstd_Fixtures.Noise_ZST, Zlib_Zstd_Fixtures.Noise_Plain,
         "stock noise");
   end Test_Stock_Noise;

   procedure Test_Stock_Level_1 (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
   begin
      Assert_Decodes
        (Zlib_Zstd_Fixtures.Level1_ZST,
         Zlib_Zstd_Fixtures.Pattern_Plain (200_000),
         "stock level 1");
   end Test_Stock_Level_1;

   procedure Test_Stock_Level_19 (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
   begin
      --  Level 19 turns on zstd's block splitter, so blocks stop being uniform
      --  and start reusing entropy tables across one another. This is the case
      --  that caught the FSE end-of-stream rule.
      Assert_Decodes
        (Zlib_Zstd_Fixtures.Multi_ZST,
         Zlib_Zstd_Fixtures.Pattern_Plain (300_000),
         "stock level 19");
   end Test_Stock_Level_19;

   --  Our own encoder, checked by our own decoder.

   procedure Test_Round_Trips (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Empty  : constant Zlib.Byte_Array (1 .. 0) := [others => 0];
      Single : constant Zlib.Byte_Array (1 .. 1) := [16#5A#];
      Repeat : constant Zlib.Byte_Array (1 .. 200_000) := [others => 16#41#];
   begin
      Assert_Round_Trip (Empty, "empty");
      Assert_Round_Trip (Single, "one byte");
      Assert_Round_Trip (Zlib_Zstd_Fixtures.Hello_Plain, "hello");
      Assert_Round_Trip (Zlib_Zstd_Fixtures.Runs_Plain, "runs");
      --  Incompressible, so the encoder must fall back to stored blocks.
      Assert_Round_Trip (Zlib_Zstd_Fixtures.Noise_Plain, "noise");
      --  Longer than one block, so this covers the block loop.
      Assert_Round_Trip
        (Zlib_Zstd_Fixtures.Pattern_Plain (300_000), "multi-block pattern");
      Assert_Round_Trip (Repeat, "one repeated byte");
   end Test_Round_Trips;

   procedure Test_Compresses (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Plain  : constant Zlib.Byte_Array :=
        Zlib_Zstd_Fixtures.Pattern_Plain (200_000);
      Status : Zlib.Status_Code;
      Coded  : constant Zlib.Byte_Array :=
        Zlib.Zstd_Encoder.Encode (Plain, Status);
   begin
      Assert (Status = Zlib.Ok, "encode must be Ok");
      --  A repeating pattern must actually compress, not merely round trip.
      Assert (Coded'Length < Plain'Length / 100,
              "200k of a repeating pattern must compress hard, got"
              & Natural'Image (Coded'Length) & " bytes");
   end Test_Compresses;

   procedure Test_Rejects_Bad_Magic
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Bad    : Zlib.Byte_Array := Zlib_Zstd_Fixtures.Hello_ZST;
      Status : Zlib.Status_Code;
   begin
      Bad (Bad'First) := 16#00#;
      declare
         Decoded : constant Zlib.Byte_Array :=
           Zlib.Zstd_Decoder.Decode (Bad, Status);
      begin
         Assert (Status = Zlib.Invalid_Header,
                 "a corrupt magic must give Invalid_Header, got "
                 & Zlib.Status_Code'Image (Status));
         Assert (Decoded'Length = 0, "a failed decode must return no bytes");
      end;
   end Test_Rejects_Bad_Magic;

   procedure Test_Rejects_Truncation
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Full   : constant Zlib.Byte_Array := Zlib_Zstd_Fixtures.Multi_ZST;
      Cut    : constant Zlib.Byte_Array :=
        Full (Full'First .. Full'Last - 20);
      Status : Zlib.Status_Code;
   begin
      declare
         Decoded : constant Zlib.Byte_Array :=
           Zlib.Zstd_Decoder.Decode (Cut, Status);
      begin
         Assert (Status /= Zlib.Ok,
                 "a truncated stream must not decode as Ok");
         Assert (Decoded'Length = 0, "a failed decode must return no bytes");
      end;
   end Test_Rejects_Truncation;

   procedure Test_XXH64 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Empty : constant Zlib.Byte_Array (1 .. 0) := [others => 0];
      Abc   : constant Zlib.Byte_Array (1 .. 3) :=
        [Character'Pos ('a'), Character'Pos ('b'), Character'Pos ('c')];
      Buffer : Zlib.Byte_Array (Natural'Last - 255 .. Natural'Last);
   begin
      --  zstd's content checksum is XXH64, not the XXH3 CryptoLib offers.
      Assert (Zlib.Zstd_XXH64.Compute (Empty) = 16#EF46_DB37_51D8_E999#,
              "XXH64 of the empty input must be 16#EF46DB3751D8E999#");
      Assert (Zlib.Zstd_XXH64.Compute (Abc) = 16#44BC_2CF5_AD77_0999#,
              "XXH64 of ""abc"" must be 16#44BC2CF5AD770999#");
      --  Reference XXH64 values for the byte sequences 0 .. N - 1.
      --  Exercise unaligned stripes, a final eight-byte tail, and a
      --  full stripe ending at the largest representable array index.
      for Shift in 0 .. 7 loop
         declare
            First : constant Natural := Buffer'Last - 71 - Shift;
         begin
            for I in 0 .. 71 loop
               Buffer (First + I) := Zlib.Byte (I);
            end loop;
            Assert (Zlib.Zstd_XXH64.Compute (Buffer (First .. First + 31)) = 16#CBF5_9C51_16FF_32B4#,
                    "single XXH64 stripe");
            Assert (Zlib.Zstd_XXH64.Compute (Buffer (First .. First + 71)) = 16#FB0B_1F05_0CB8_F00D#,
                    "two XXH64 stripes and a tail");
         end;
      end loop;
      for I in 0 .. 63 loop
         Buffer (Buffer'Last - 63 + I) := Zlib.Byte (I);
      end loop;
      Assert (Zlib.Zstd_XXH64.Compute (Buffer (Buffer'Last - 63 .. Buffer'Last)) = 16#F7C6_7301_DB67_13F0#,
              "XXH64 stripe ending at Natural'Last");
      for I in 0 .. 255 loop
         Buffer (Buffer'First + I) := Zlib.Byte (I);
      end loop;
      Assert (Zlib.Zstd_XXH64.Compute (Buffer) = 16#1FAC_BE84_06CD_904B#,
              "eight XXH64 stripes ending at Natural'Last");
      --  Feeding one byte at a time forces the buffered scalar stripe.
      --  Compare with two full groups after completing a partial stripe.
      declare
         Data : Zlib.Byte_Array (Natural'Last - 575 .. Natural'Last);
         Scalar, Grouped : Zlib.Zstd_XXH64.State;
      begin
         for I in Data'Range loop
            Data (I) := Zlib.Byte ((I mod 251) + 1);
         end loop;
         for Shift in 0 .. 31 loop
            declare
               First : constant Natural := Data'First + Shift;
            begin
               Zlib.Zstd_XXH64.Reset (Scalar, 37);
               Zlib.Zstd_XXH64.Reset (Grouped, 37);
               for I in First .. Data'Last loop
                  Zlib.Zstd_XXH64.Update (Scalar, Data (I .. I));
               end loop;
               Zlib.Zstd_XXH64.Update (Grouped, Data (First .. First + 16));
               Zlib.Zstd_XXH64.Update (Grouped, Data (First + 17 .. Data'Last));
               Assert (Zlib.Zstd_XXH64.Digest (Scalar) = Zlib.Zstd_XXH64.Digest (Grouped),
                       "unaligned grouped checksum" & Shift'Image);
            end;
         end loop;
      end;
   end Test_XXH64;

   ----------------------------------------------------------------------------
   --  Hand-built frames. Each is the smallest stream that reaches one rule.
   --
   --  The raw frame declares its size. The compressed test blocks use a
   --  1 KiB window (descriptor and window byte zero) because their compressed
   --  payloads exceed their decoded sizes. Block headers have three
   --  bytes little-endian, Last + 2 * Kind + 8 * Size. A compressed block here
   --  carries raw literals (header byte 8 * count), one sequence (01), RLE mode
   --  for all three tables (54) with literal, offset and match codes, then the
   --  backward bitstream: the extra bits below a high end-mark bit.
   ----------------------------------------------------------------------------

   --  "ABCDEFGHIJ" as a raw block.
   Frame_ABCDEFGHIJ : constant Zlib.Byte_Array :=
     [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#20#, 16#0A#,
      16#51#, 16#00#, 16#00#,
      16#41#, 16#42#, 16#43#, 16#44#, 16#45#,
      16#46#, 16#47#, 16#48#, 16#49#, 16#4A#];

   --  Literals "VWXYZ", then a match of 3 at offset 5 (offset code 3, extra
   --  bits 000): "VWXYZVWX". Leaves 5 as the first repeat offset.
   Frame_VWXYZVWX : constant Zlib.Byte_Array :=
     [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#00#, 16#00#,
      16#65#, 16#00#, 16#00#,
      16#28#, 16#56#, 16#57#, 16#58#, 16#59#, 16#5A#,
      16#01#, 16#54#, 16#05#, 16#03#, 16#00#, 16#08#];

   --  No literals, then a match of 3 at offset 5: within this frame there is
   --  nothing to copy from, so it can only be satisfied from a frame before.
   Frame_Reaches_Back : constant Zlib.Byte_Array :=
     [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#00#, 16#00#,
      16#3D#, 16#00#, 16#00#,
      16#00#,
      16#01#, 16#54#, 16#00#, 16#03#, 16#00#, 16#08#];

   --  Literals "VW", then a match of 3 at repeat offset 1 (offset code 0). A
   --  fresh frame's first repeat offset is 1: "VWWWW". Had the repeat offsets
   --  carried over from Frame_VWXYZVWX, it would name offset 5 instead.
   Frame_VWWWW : constant Zlib.Byte_Array :=
     [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#00#, 16#00#,
      16#4D#, 16#00#, 16#00#,
      16#10#, 16#56#, 16#57#,
      16#01#, 16#54#, 16#02#, 16#00#, 16#00#, 16#01#];

   --  Literals "VWXYZ" and a sequence whose three tables are all "repeat the
   --  previous block's": in a frame's first block there is none, whatever an
   --  earlier frame defined.
   Frame_Repeats_Tables : constant Zlib.Byte_Array :=
     [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#00#, 16#00#,
      16#4D#, 16#00#, 16#00#,
      16#28#, 16#56#, 16#57#, 16#58#, 16#59#, 16#5A#,
      16#01#, 16#FC#, 16#08#];

   procedure Write_File (Path : String; Data : Zlib.Byte_Array);

   procedure Write_File (Path : String; Data : Zlib.Byte_Array) is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Create (File, Ada.Streams.Stream_IO.Out_File, Path);
      for Item of Data loop
         Ada.Streams.Stream_Element'Write
           (Ada.Streams.Stream_IO.Stream (File),
            Ada.Streams.Stream_Element (Item));
      end loop;
      Ada.Streams.Stream_IO.Close (File);
   end Write_File;

   procedure Assert_Rejects
     (Payload : Zlib.Byte_Array;
      Want    : Zlib.Status_Code;
      Label   : String;
      Prefix  : Natural := 0);
   --  One-shot failure is atomic. The streaming file helper can already
   --  have delivered the valid frames preceding the malformed one.

   procedure Assert_Rejects
     (Payload : Zlib.Byte_Array;
      Want    : Zlib.Status_Code;
      Label   : String;
      Prefix  : Natural := 0)
   is
      Path      : constant String := "zlib_zstd_malformed.zst";
      Status    : Zlib.Status_Code := Zlib.Ok;
      Length    : Natural := 0;
      Escaped   : Boolean := False;
      Size      : Interfaces.Unsigned_64 := 0;
      Delivered : Natural := 0;

      procedure Take (Bytes : Zlib.Byte_Array; Continue : in out Boolean);

      procedure Take (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
      begin
         Delivered := Delivered + Bytes'Length;
      end Take;
   begin
      begin
         declare
            Decoded : constant Zlib.Byte_Array :=
              Zlib.Zstd_Decoder.Decode (Payload, Status);
         begin
            Length := Decoded'Length;
         end;
      exception
         when others =>
            Escaped := True;
      end;

      Assert (not Escaped, Label & ": the decoder must report a status, not raise");
      Assert (Status = Want,
              Label & ": expected " & Zlib.Status_Code'Image (Want)
              & ", got " & Zlib.Status_Code'Image (Status));
      Assert (Length = 0, Label & ": a failed decode must return no bytes");

      Write_File (Path, Payload);
      Zlib.Zstd_File_To_Consumer (Path, Payload'Length, Take'Access, Size, Status);
      if Ada.Directories.Exists (Path) then
         Ada.Directories.Delete_File (Path);
      end if;

      Assert (Status = Want,
              Label & " (file): expected " & Zlib.Status_Code'Image (Want)
              & ", got " & Zlib.Status_Code'Image (Status));
      Assert (Size = Interfaces.Unsigned_64 (Prefix) and then Delivered = Prefix,
              Label & " (file): unexpected prefix before failure");
   end Assert_Rejects;

   procedure Test_Rejects_Oversized_Offset_Codes
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      --  Offset code 31: 2 ** 31 does not fit a Natural.
      Code_31 : constant Zlib.Byte_Array :=
        [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#00#, 16#00#,
         16#65#, 16#00#, 16#00#,
         16#28#, 16#56#, 16#57#, 16#58#, 16#59#, 16#5A#,
         16#01#, 16#54#, 16#05#, 16#1F#, 16#00#, 16#08#];
      --  Offset code 30 with thirty zero extra bits: 2 ** 30 fits, and is far
      --  past the five bytes of output.
      Code_30 : constant Zlib.Byte_Array :=
        [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#00#, 16#00#,
         16#7D#, 16#00#, 16#00#,
         16#28#, 16#56#, 16#57#, 16#58#, 16#59#, 16#5A#,
         16#01#, 16#54#, 16#05#, 16#1E#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#40#];
   begin
      Assert_Rejects (Code_31, Zlib.Invalid_Distance, "offset code 31");
      Assert_Rejects (Code_30, Zlib.Invalid_Distance, "offset code 30");
   end Test_Rejects_Oversized_Offset_Codes;

   procedure Test_Rejects_Oversized_Skippable_Frames
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      --  Sizes of 2 ** 31 and 2 ** 32 - 1 overflow a Natural; neither frame's
      --  bytes are present.
      Half : constant Zlib.Byte_Array :=
        [16#50#, 16#2A#, 16#4D#, 16#18#, 16#00#, 16#00#, 16#00#, 16#80#];
      Full : constant Zlib.Byte_Array :=
        [16#5F#, 16#2A#, 16#4D#, 16#18#, 16#FF#, 16#FF#, 16#FF#, 16#FF#, 16#00#];
      --  A small size whose bytes are cut short is truncation as well.
      Short : constant Zlib.Byte_Array :=
        [16#50#, 16#2A#, 16#4D#, 16#18#, 16#03#, 16#00#, 16#00#, 16#00#,
         16#AA#, 16#BB#];
      --  And a whole skippable frame is still skipped.
      Skipped : constant Zlib.Byte_Array :=
        Zlib.Byte_Array'[16#50#, 16#2A#, 16#4D#, 16#18#, 16#02#, 16#00#, 16#00#, 16#00#,
         16#AA#, 16#BB#] & Frame_ABCDEFGHIJ;
      Want : constant Zlib.Byte_Array :=
        [16#41#, 16#42#, 16#43#, 16#44#, 16#45#,
         16#46#, 16#47#, 16#48#, 16#49#, 16#4A#];
   begin
      Assert_Rejects (Half, Zlib.Unexpected_End_Of_Input, "skippable size 2 ** 31");
      Assert_Rejects (Full, Zlib.Unexpected_End_Of_Input, "skippable size 2 ** 32 - 1");
      Assert_Rejects (Short, Zlib.Unexpected_End_Of_Input, "truncated skippable frame");
      Assert_Decodes (Skipped, Want, "a skippable frame before a frame");
   end Test_Rejects_Oversized_Skippable_Frames;

   procedure Test_Rejects_Empty_Compressed_Block
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      --  A last compressed block of size 0, at the very end of the input.
      At_End : constant Zlib.Byte_Array :=
        [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#20#, 16#00#,
         16#05#, 16#00#, 16#00#];
      --  The same with bytes after it, which must not be read as its body.
      Before_More : constant Zlib.Byte_Array :=
        At_End & Zlib.Byte_Array'[16#00#, 16#00#, 16#00#, 16#00#];
   begin
      Assert_Rejects (At_End, Zlib.Invalid_Block_Type, "empty compressed block at the end");
      Assert_Rejects (Before_More, Zlib.Invalid_Block_Type, "empty compressed block");
   end Test_Rejects_Empty_Compressed_Block;

   procedure Test_Frames_Are_Independent
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Expected : constant Zlib.Byte_Array :=
        [16#41#, 16#42#, 16#43#, 16#44#, 16#45#,
         16#46#, 16#47#, 16#48#, 16#49#, 16#4A#,
         16#56#, 16#57#, 16#58#, 16#59#, 16#5A#, 16#56#, 16#57#, 16#58#,
         16#56#, 16#57#, 16#57#, 16#57#, 16#57#];
   begin
      --  The hand-built frames are sound on their own terms.
      Assert_Decodes
        (Frame_ABCDEFGHIJ & Frame_VWXYZVWX & Frame_VWWWW, Expected,
         "three hand-built frames");

      --  A match may not reach into the frame before: this one would copy
      --  "FGH" out of "ABCDEFGHIJ" were the window shared.
      Assert_Rejects
        (Frame_ABCDEFGHIJ & Frame_Reaches_Back, Zlib.Invalid_Distance,
         "a match reaching into the previous frame", Prefix => 10);

      --  Nor may a block lean on the previous frame's entropy tables.
      Assert_Rejects
        (Frame_VWXYZVWX & Frame_Repeats_Tables, Zlib.Invalid_Huffman_Code,
         "repeat tables at the start of a frame", Prefix => 8);
   end Test_Frames_Are_Independent;

   procedure Test_Multi_Frame_Round_Trip
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Status_1 : Zlib.Status_Code;
      Status_2 : Zlib.Status_Code;
      Status_3 : Zlib.Status_Code;
      Plain_1  : constant Zlib.Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (150_000);
      Plain_2  : constant Zlib.Byte_Array := Zlib_Zstd_Fixtures.Hello_Plain;
      Plain_3  : constant Zlib.Byte_Array := Zlib_Zstd_Fixtures.Noise_Plain;
      Coded_1  : constant Zlib.Byte_Array := Zlib.Zstd_Encoder.Encode (Plain_1, Status_1);
      Coded_2  : constant Zlib.Byte_Array := Zlib.Zstd_Encoder.Encode (Plain_2, Status_2);
      Coded_3  : constant Zlib.Byte_Array := Zlib.Zstd_Encoder.Encode (Plain_3, Status_3);
      Joined   : constant Zlib.Byte_Array := Coded_1 & Coded_2 & Coded_3;
      Damaged  : Zlib.Byte_Array := Joined;
   begin
      Assert (Status_1 = Zlib.Ok and then Status_2 = Zlib.Ok and then Status_3 = Zlib.Ok,
              "fixture: every frame must encode");

      --  Each frame carries a content checksum of its own content only.
      Assert_Decodes (Joined, Plain_1 & Plain_2 & Plain_3, "three encoded frames");

      --  The last four bytes are the last frame's checksum.
      Damaged (Damaged'Last) := Damaged (Damaged'Last) xor 16#01#;
      Assert_Rejects (Damaged, Zlib.Invalid_Checksum, "a damaged last-frame checksum",
                      Prefix => Plain_1'Length + Plain_2'Length);
   end Test_Multi_Frame_Round_Trip;

   procedure Test_XXH64_Streaming
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Data   : constant Zlib.Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (1_000);
      Splits : constant array (1 .. 11) of Positive := [1, 3, 7, 31, 32, 33, 100, 255, 256, 257, 1_000];
      Totals : constant array (1 .. 11) of Natural := [0, 5, 31, 32, 33, 64, 255, 256, 257, 999, 1_000];
   begin
      for Total of Totals loop
         declare
            Whole : constant Interfaces.Unsigned_64 :=
              Zlib.Zstd_XXH64.Compute (Data (Data'First .. Data'First + Total - 1));
         begin
            for Step of Splits loop
               declare
                  S, With_Copy : Zlib.Zstd_XXH64.State;
                  Copy : Zlib.Byte_Array (Natural'Last - Total .. Natural'Last - 1);
                  Next : Natural := Data'First;
                  Stop : constant Natural := Data'First + Total;
               begin
                  Zlib.Zstd_XXH64.Reset (S);
                  Zlib.Zstd_XXH64.Reset (With_Copy);
                  while Next < Stop loop
                     declare
                        First : constant Natural := Copy'First + (Next - Data'First);
                        Take : constant Natural := Natural'Min (Step, Stop - Next);
                     begin
                        Zlib.Zstd_XXH64.Update (S, Data (Next .. Next + Take - 1));
                        Zlib.Zstd_XXH64.Update_Copy
                          (With_Copy, Data (Next .. Next + Take - 1), Copy (First .. First + (Take - 1)));
                        Next := Next + Take;
                     end;
                  end loop;
                  Assert_Same (Copy, Data (Data'First .. Data'First + Total - 1), "XXH64 copied bytes");
                  Assert (Zlib.Zstd_XXH64.Digest (With_Copy) = Whole, "XXH64 with output copy");
                  Assert (Zlib.Zstd_XXH64.Digest (S) = Whole,
                          "XXH64 of" & Natural'Image (Total) & " bytes fed"
                          & Natural'Image (Step) & " at a time must match");
               end;
            end loop;
         end;
      end loop;
   end Test_XXH64_Streaming;

   procedure Test_Streaming (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Natural_Array is array (Positive range <>) of Natural;
      Block_Size : constant := 131_072;
      Length : Natural := 0;
      Sent, Packed, Taken, Received, Calls : Natural := 0;
      Data : Zlib.Byte_Array (1 .. 4_096);
      Stop : Boolean := False;

      function Pattern (Index : Natural) return Zlib.Byte is (Zlib.Byte (Index mod 17));

      procedure Source (Bytes : out Zlib.Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (7, Natural'Min (Length - Sent, Bytes'Length));
         for I in 0 .. Count - 1 loop
            Bytes (Bytes'First + I) := Pattern (Sent + I);
         end loop;
         Sent := Sent + Count;
      end Source;

      procedure Save (Bytes : Zlib.Byte_Array) is
      begin
         if Packed = 6 and then Length > Block_Size then
            Assert (Sent = Block_Size, "first block written before input ends");
         end if;
         Data (Packed + 1 .. Packed + Bytes'Length) := Bytes;
         Packed := Packed + Bytes'Length;
      end Save;

      procedure Feed (Bytes : out Zlib.Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (1, Packed - Taken);
         if Count > 0 then
            Taken := Taken + 1;
            Bytes (Bytes'First) := Data (Taken);
         end if;
      end Feed;

      procedure Check (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
      begin
         Calls := Calls + 1;
         Assert (Bytes'Length in 1 .. Block_Size, "bounded output");
         if Calls = 1 and then Length > Block_Size then
            Assert (Taken < Packed, "deliver before end of frame");
         end if;
         for Item of Bytes loop
            Assert (Item = Pattern (Received), "decoded pattern");
            Received := Received + 1;
         end loop;
         Continue := not Stop;
      end Check;

      procedure Run is
      begin
         Taken := 0;
         Received := 0;
         Calls := 0;
         Zlib.Zstd_Decompress_Stream (Feed'Access, Check'Access);
      end Run;
   begin
      for N of Natural_Array'[0, 1, Block_Size, Block_Size * 2 + 11] loop
         Length := N;
         Sent := 0;
         Packed := 0;
         Zlib.Zstd_Compress_Stream (Source'Access, Save'Access);
         Run;
         Assert (Received = N and then Taken = Packed, "stream round trip");
      end loop;
      Stop := True;
      Run;
      Assert (Calls = 1 and then Taken < Packed, "stop skips remaining blocks");
      Stop := False;
      Data (Packed) := Data (Packed) xor 1;
      begin
         Run;
         Assert (False, "bad checksum accepted");
      exception
         when Zlib.Zlib_Error =>
            Assert (Received = 2 * Block_Size, "checksum failure holds back final block");
      end;
      Packed := Packed - 1;
      begin
         Run;
         Assert (False, "short checksum accepted");
      exception
         when Zlib.Zlib_Error => null;
      end;
   end Test_Streaming;

   procedure Test_Backward_Writer (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Bits renames Zlib.Zstd_Bits;
      use type Interfaces.Unsigned_32;
      A : constant Interfaces.Unsigned_32 := 16#FA87_21DB#;
      B : constant Interfaces.Unsigned_32 := 16#E5C3_49AB#;

      procedure Check (Prefix, Width : Natural) is
         Capacity : constant Positive := (Prefix + Width) / 8 + 1;
         W : Bits.Backward_Writer (Capacity);
         Expected : Zlib.Byte_Array (1 .. Capacity) := [others => 0];
         Actual : Zlib.Byte_Array (1 .. Capacity);
         Used, Position : Natural := 0;

         procedure Append (Value : Interfaces.Unsigned_32; Count : Natural) is
         begin
            for I in 1 .. Count loop
               if (Interfaces.Shift_Right (Value, I - 1) and 1) /= 0 then
                  Expected (1 + Position / 8) := Expected (1 + Position / 8) or 2 ** (Position mod 8);
               end if;
               Position := Position + 1;
            end loop;
         end Append;
      begin
         Append (A, Prefix);
         Append (B, Width);
         Append (1, 1);
         Bits.Reset (W);
         Bits.Write (W, A, Prefix);
         Bits.Write (W, B, Width);
         Bits.Finish (W, Used);
         Assert (Used = Capacity, "exact writer capacity");
         Bits.Copy_To (W, Actual);
         Assert (Actual = Expected, "backward writer" & Prefix'Image & Width'Image);
         Bits.Reset (W);
         Bits.Finish (W, Used);
         Assert (Used = 1 and then Bits.Octet (W, 1) = 1, "empty stream after reset");
      end Check;
   begin
      for Prefix in 0 .. 32 loop
         for Width in 0 .. 32 loop
            Check (Prefix, Width);
         end loop;
      end loop;
   end Test_Backward_Writer;

   procedure Test_Backward_Bits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Bits renames Zlib.Zstd_Bits;
      use type Interfaces.Unsigned_32;
      Payload : Zlib.Byte_Array (Natural'Last - 32 .. Natural'Last);
      R : Bits.Backward_Reader;
      Status : Zlib.Status_Code;

      function Expected (Position, Width : Natural) return Interfaces.Unsigned_32 is
         V : Interfaces.Unsigned_32 := 0;
      begin
         for I in Position .. Position + Width - 1 loop
            V := V * 2;
            if I < Payload'Length * 8 and then
              (Payload (Payload'Last - I / 8) and 2 ** (7 - I mod 8)) /= 0
            then
               V := V + 1;
            end if;
         end loop;
         return V;
      end Expected;

      procedure Check_Group (Position, X, Y, Z : Natural) is
         Reader : Bits.Backward_Reader := R;
         S : Zlib.Status_Code;
         A, B, C : Natural;
         Next : constant Natural := Position + X + Y + Z;
      begin
         Bits.Read_Fields (Reader, Payload, X, Y, Z, A, B, C, S);
         if Next > Payload'Length * 8 then
            Assert (S = Zlib.Unexpected_End_Of_Input and then Bits.Exhausted (Reader)
                    and then not Bits.Over_Consumed (Reader), "truncated sequence fields");
         else
            Assert (S = Zlib.Ok and then A = Natural (Expected (Position, X))
                    and then B = Natural (Expected (Position + X, Y))
                    and then C = Natural (Expected (Position + X + Y, Z)), "sequence field values");
            Assert (Bits.Peek (Reader, Payload, 8) = Expected (Next, 8), "position after sequence fields");
         end if;
      end Check_Group;

      procedure Check_Transitions (First : Natural) is
         Reader : Bits.Backward_Reader := R;
         S : Zlib.Status_Code;
         Position : Natural := First;
         A, B, C : Natural;
      begin
         --  Prime the cache, then advance across several word boundaries
         --  with direct reads before switching back to the cached tail.
         Assert (Bits.Peek (Reader, Payload, 32) = Expected (Position, 32), "prime backward cache");
         while Position + 23 <= Payload'Length * 8 loop
            Bits.Read_Fields (Reader, Payload, 11, 7, 5, A, B, C, S);
            Assert (S = Zlib.Ok and then A = Natural (Expected (Position, 11))
                    and then B = Natural (Expected (Position + 11, 7))
                    and then C = Natural (Expected (Position + 18, 5)), "consecutive sequence reads");
            Position := Position + 23;
         end loop;
         declare
            Tail : constant Natural := Payload'Length * 8 - Position;
            Value : constant Interfaces.Unsigned_32 := Bits.Read (Reader, Payload, Tail, S);
         begin
            Assert (S = Zlib.Ok and then Value = Expected (Position, Tail)
                    and then Bits.Exhausted (Reader), "cached tail after sequence reads");
         end;
      end Check_Transitions;
   begin
      for I in 0 .. Payload'Length - 1 loop
         Payload (Payload'First + I) := Zlib.Byte ((37 * I + 89) mod 256);
      end loop;
      for Padding in 0 .. 7 loop
         Payload (Payload'Last) := 2 ** (7 - Padding);
         Bits.Start (R, Payload, Status);
         Assert (Status = Zlib.Ok, "start bit reader");
         Check_Transitions (Padding + 1);
         for Position in Padding + 1 .. Payload'Length * 8 loop
            Check_Group (Position, 0, 0, 0);
            Check_Group (Position, 9, 0, 0);
            Check_Group (Position, 0, 9, 0);
            Check_Group (Position, 0, 0, 9);
            Check_Group (Position, 5, 8, 7);
            Check_Group (Position, 9, 9, 9);
            for Width in 24 .. 30 loop
               Check_Group (Position, Width, 16, 16);
            end loop;
            for Width in 0 .. 32 loop
               Assert (Bits.Peek (R, Payload, Width) = Expected (Position, Width), "backward bit lookup");
            end loop;
            if Position < Payload'Length * 8 then
               Bits.Skip (R, 1, Status);
               Assert (Status = Zlib.Ok, "skip one bit");
            end if;
         end loop;
         Assert (Bits.Exhausted (R) and then not Bits.Over_Consumed (R), "exact end");
         Assert (Bits.Read_Padded (R, Payload, 32) = 0 and then Bits.Over_Consumed (R), "past end");
      end loop;
   end Test_Backward_Bits;

   procedure Test_Highest_Bit (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      function Highest_Bit (Value : Natural) return Natural renames Zlib.Zstd_Tables.Highest_Bit;
      Power : Positive := 1;
      Index : Natural := 0;
   begin
      loop
         Assert (Highest_Bit (Power) = Index, "highest bit of a power of two");
         if Power > 1 then
            Assert (Highest_Bit (Power - 1) = Index - 1, "highest bit below a power of two");
            Assert (Highest_Bit (Power + 1) = Index, "highest bit above a power of two");
         end if;
         exit when Power > Natural'Last / 2;
         Power := Power * 2;
         Index := Index + 1;
      end loop;
      Assert (Highest_Bit (Natural'Last) = Index, "highest bit of Natural'Last");
   end Test_Highest_Bit;

   procedure Test_FSE_Encode_Sequence (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package FSE renames Zlib.Zstd_FSE;
      package Bits renames Zlib.Zstd_Bits;
      use type Interfaces.Unsigned_32;
      Table : FSE.Encode_Table;
      A, B : Bits.Backward_Writer (4);
      Status : Zlib.Status_Code;
      Value : Interfaces.Unsigned_32;
      Width, Size_A, Size_B : Natural;
   begin
      --  Sixteen rare symbols need one state each. No single common
      --  symbol can surrender all the states needed to fit the table.
      declare
         Freq : constant Zlib.Zstd_Tables.Value_Array (0 .. 19) := [0 .. 3 => 100, others => 1];
         Counts : Zlib.Zstd_Tables.Count_Array (Freq'Range);
      begin
         FSE.Normalize (Freq, 416, Freq'Last, 5, Counts, Status);
         Assert (Status = Zlib.Ok, "normalize many rare symbols");
         for I in Counts'Range loop
            Assert (Counts (I) = (if I < 4 then 4 else 1), "balanced FSE state distribution");
         end loop;
         FSE.Build_Encode (Counts, 5, Table, Status);
         Assert (Status = Zlib.Ok, "build balanced FSE table");
      end;
      --  Symbol zero needs zero or one bit, symbol one needs nine.
      --  Compare the grouped transition with three independent writes.
      FSE.Build_Encode ([0 => 511, 1 => -1], 9, Table, Status);
      Assert (Status = Zlib.Ok, "build batch table");
      for Codes in 0 .. 7 loop
         for I in 0 .. 511 loop
            declare
               O : Natural := 512 + I;
               M : Natural := 1_023 - I;
               L : Natural := 512 + (I * 13 mod 512);
               Off : Natural := O;
               Mat : Natural := M;
               Lit : Natural := L;
               X : constant Natural := Codes mod 2;
               Y : constant Natural := Codes / 2 mod 2;
               Z : constant Natural := Codes / 4;
            begin
               Bits.Reset (A);
               Bits.Reset (B);
               FSE.Encode (Table, X, O, A);
               FSE.Encode (Table, Y, M, A);
               FSE.Encode (Table, Z, L, A);
               FSE.Encode_Sequence (Table, Table, Table, X, Y, Z, Off, Mat, Lit, Value, Width);
               Assert (Off = O and then Mat = M and then Lit = L, "batched encoder states");
               Assert (Width <= 27 and then Value < 2 ** Width, "packed transition bits");
               Bits.Write (B, Value, Width);
               Bits.Finish (A, Size_A);
               Bits.Finish (B, Size_B);
               Assert (Size_A = Size_B, "transition byte count");
               for J in 1 .. Size_A loop
                  Assert (Bits.Octet (A, J) = Bits.Octet (B, J), "transition order");
               end loop;
            end;
         end loop;
      end loop;
   end Test_FSE_Encode_Sequence;

   procedure Test_Wide_Sequence (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      Half : constant := 60_001;
      Plain : Byte_Array (1 .. 2 * Half);
      Seed : Interfaces.Unsigned_32 := 317;
      Status : Status_Code;
   begin
      --  A long run of literals followed by a distant copy requires
      --  more than 32 extra bits for one sequence.
      for I in 1 .. Half loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         Plain (I) := Byte (Interfaces.Shift_Right (Seed, 24));
      end loop;
      Plain (Half + 1 .. Plain'Last) := Plain (1 .. Half);
      declare
         Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Level => 1);
      begin
         Assert (Status = Ok and then Frame'Length < Half + 100, "long literal run and match");
         Assert_Same (Zstd_Decompress (Frame, Status), Plain, "wide sequence extras");
         Assert (Status = Ok, "wide sequence decode");
      end;
   end Test_Wide_Sequence;

   procedure Test_Sequence_Reload (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  Sixteen RLE blocks provide a full 2 MiB window. The next 96
      --  sequences each read 21 offset bits, 9 match bits and 1 literal
      --  bit, forcing a reload before the literal at every bit alignment.
      Block : constant Byte_Array := [2, 0, 16, 65];
      Four : constant Byte_Array := Block & Block & Block & Block;
      Header : constant Byte_Array :=
        [40, 181, 47, 253, 0, 88] & Four & Four & Four & Four
        & [237, 11, 0, 5, 102, 88, 96, 84, 16, 21, 45];
      Bits : Byte_Array (0 .. 96 * 31 / 8) := [others => 0];
      --  Extra values 3, 3 and 1 yield distance 2**21, match 518 and 17 literals.
      Value : constant := 3 * 2 ** 10 + 3 * 2 + 1;
      Expected : constant Byte_Array (1 .. 535) := [1 .. 17 => 88, others => 65];
      Status : Status_Code;
   begin
      for I in 0 .. 96 * 31 - 1 loop
         if (Value / 2 ** (I mod 31)) mod 2 = 1 then
            Bits (I / 8) := Bits (I / 8) or Byte (2 ** (I mod 8));
         end if;
      end loop;
      Bits (Bits'Last) := 1;
      for Fast in Boolean loop
         declare
            Data : constant Byte_Array :=
              Zstd_Decompress (Header & Bits, Status, Options => (Use_SIMD => Fast, others => <>));
         begin
            Assert (Status = Ok and then Data'Length = 2 ** 21 + 96 * Expected'Length, "wide sequence reload");
            for I in 0 .. 95 loop
               declare
                  Last : constant Positive := Data'Last - I * Expected'Length;
               begin
                  Assert_Same (Data (Last - Expected'Length + 1 .. Last), Expected, "reload" & I'Image);
               end;
            end loop;
         end;
      end loop;
   end Test_Sequence_Reload;

   procedure Test_FSE_Entries (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package FSE renames Zlib.Zstd_FSE;
      package Bits renames Zlib.Zstd_Bits;
      Counts : Zlib.Zstd_Tables.Count_Array (0 .. 255) := [0 => 511, 255 => -1, others => 0];
      Table : FSE.Decode_Table;
      Reader : Bits.Backward_Reader;
      Status : Zlib.Status_Code;
      L, M, O : Natural := 511;
      Full : constant Zlib.Byte_Array := [255, 255, 255, 15];
      Short : constant Zlib.Byte_Array := [0, 0, 0, 4];
   begin
      --  The reserved last slot emits symbol 255 and reads nine bits.
      FSE.Build_Decode (Counts, 9, Table, Status);
      Assert (Status = Zlib.Ok and then FSE.Symbol (Table, 511) = 255, "maximum FSE symbol");
      Bits.Start (Reader, Full, Status);
      Assert (Status = Zlib.Ok, "start 27-bit stream");
      FSE.Advance_Sequence (Table, Table, Table, Reader, Full, L, M, O, Status);
      Assert (Status = Zlib.Ok and then Bits.Exhausted (Reader)
              and then L = 511 and then M = 511 and then O = 511, "three nine-bit transitions");

      Bits.Start (Reader, Short, Status);
      Assert (Status = Zlib.Ok, "start 26-bit stream");
      FSE.Advance_Sequence (Table, Table, Table, Reader, Short, L, M, O, Status);
      Assert (Status = Zlib.Unexpected_End_Of_Input and then Bits.Exhausted (Reader)
              and then L = 511 and then M = 511 and then O = 511, "truncated FSE transitions");

      --  A single symbol occupying all slots stores the slot itself as
      --  the next state and consumes no bits, even at the end of input.
      Counts := [255 => 512, others => 0];
      FSE.Build_Decode (Counts, 9, Table, Status);
      Assert (Status = Zlib.Ok, "build single-symbol table");
      FSE.Advance_Sequence (Table, Table, Table, Reader, Short, L, M, O, Status);
      Assert (Status = Zlib.Ok and then L = 511 and then M = 511 and then O = 511, "maximum FSE base state");

      --  A symbol with frequency N visits counts N through 2*N - 1.
      --  Powers of two cover every possible count at each accuracy log.
      for Log in 0 .. FSE.Max_Log loop
         if Log = 0 or else Log in FSE.Log_Range then
            for Power in 0 .. Log loop
               declare
                  Size : constant Positive := 2 ** Log;
                  N : constant Positive := 2 ** Power;
                  Taken : array (0 .. 1) of Natural := [N, Size - N];
               begin
                  FSE.Build_Decode ([0 => N, 1 => Size - N], Log, Table, Status, FSE.Match_Length);
                  Assert (Status = Zlib.Ok, "build FSE transitions");
                  for I in 0 .. Size - 1 loop
                     declare
                        Code : constant Natural := FSE.Symbol (Table, I);
                        Item : constant FSE.Entry_Record := FSE.Transition (Table, I);
                        Value : Natural := Taken (Code);
                        Width : Natural := 0;
                     begin
                        Assert (Value > 0, "FSE emitted an absent symbol");
                        while Value < Size loop
                           Value := Value * 2;
                           Width := Width + 1;
                        end loop;
                        Assert (Item.Next_State = Value - Size and then Item.Bits = Width
                                and then Item.Base = Code + 3 and then Item.Extra = 0,
                                "FSE transition at log" & Log'Image & " slot" & I'Image);
                        Taken (Code) := Taken (Code) + 1;
                     end;
                  end loop;
                  Assert (Taken = [2 * N, 2 * (Size - N)], "FSE symbol frequencies");
               end;
            end loop;
         end if;
      end loop;
   end Test_FSE_Entries;

   procedure Test_Short_Sequences (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  960 raw literals and 64 sequences. Single-symbol tables select
      --  the largest lengths with no extra bits (15 literals, 34 match)
      --  and four zero offset bits give distance 13 on every iteration.
      Header : constant Byte_Array := [40, 181, 47, 253, 0, 56, 69, 31, 0, 4, 60];
      Lits : Byte_Array (1 .. 960);
      Expected : Byte_Array (1 .. 64 * 49);
      Zeros : constant Byte_Array (1 .. 32) := [others => 0];
      Status : Status_Code;
   begin
      for I in Lits'Range loop
         Lits (I) := Byte (I mod 251);
      end loop;
      for I in 0 .. 63 loop
         Expected (49 * I + 1 .. 49 * I + 15) := Lits (15 * I + 1 .. 15 * I + 15);
         for J in 16 .. 49 loop
            Expected (49 * I + J) := Expected (49 * I + J - 13);
         end loop;
      end loop;
      for Fast in Boolean loop
         declare
            Opt : constant Zstd_Options := (Use_SIMD => Fast, others => <>);
            Frame : constant Byte_Array := Header & Lits & [64, 84, 15, 4, 31] & Zeros & [1];
            --  Four additional offset bits request a sequence past the literals.
            Short : constant Byte_Array := Header & Lits & [65, 84, 15, 4, 31] & Zeros & [16];
         begin
            Assert_Same (Zstd_Decompress (Frame, Status, Options => Opt), Expected, "short sequence lengths");
            Assert (Status = Ok, "short sequence decode");
            Assert (Zstd_Decompress (Short, Status, Options => Opt)'Length = 0, "missing literals");
            Assert (Status = Unexpected_End_Of_Input, "short sequence literal exhaustion");
         end;
      end loop;
   end Test_Short_Sequences;

   procedure Test_Sequence_Lookahead (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  Seed the first two repeat distances with four bytes of history.
      Header : constant Byte_Array := [40, 181, 47, 253, 0, 56, 32, 0, 0, 65, 66, 67, 68];
      Zeros : constant Byte_Array (1 .. 8) := [others => 0];
      Status : Status_Code;
   begin
      --  Each sequence consumes one zero offset bit. Vary the end marker
      --  to start at every alignment and pass through 57 bits remaining.
      for N in 64 .. 71 loop
         declare
            Block_Header : constant Natural := (N + 16) * 8 + 5;
            Literal_Header : constant Natural := N * 16 + 4;
            Lits : Byte_Array (1 .. N);
            Expected : Byte_Array (1 .. 4 + N * 4);
         begin
            Expected (1 .. 4) := [65, 66, 67, 68];
            for I in Lits'Range loop
               Lits (I) := Byte (I);
               Expected (4 * I + 1) := Lits (I);
               --  Repeat slot two swaps the distances 4 and 1.
               for J in 2 .. 4 loop
                  Expected (4 * I + J) := Expected (4 * I + J - (if I mod 2 = 1 then 4 else 1));
               end loop;
            end loop;
            declare
               Frame : constant Byte_Array := Header
                 & [Byte (Block_Header mod 256), Byte (Block_Header / 256), 0,
                    Byte (Literal_Header mod 256), Byte (Literal_Header / 256)]
                 & Lits & [Byte (N), 84, 1, 1, 0] & Zeros & [Byte (2 ** (N mod 8))];
            begin
               for Fast in Boolean loop
                  Assert_Same (Zstd_Decompress (Frame, Status, Options => (Use_SIMD => Fast, others => <>)),
                               Expected, "sequence lookahead alignment" & N'Image);
                  Assert (Status = Ok, "sequence lookahead status");
               end loop;
            end;
         end;
      end loop;
   end Test_Sequence_Lookahead;

   procedure Test_Match_Only_Sequences (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  A raw block seeds a 13-byte pattern. The next block contains
      --  96 matches of length 34 at distance 13 and ends in unused literals.
      Header : constant Byte_Array := [40, 181, 47, 253, 0, 56, 104, 0, 0];
      Seed : constant Byte_Array := [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13];
      Offsets : constant Byte_Array (1 .. 49) := [49 => 1, others => 0];
      Pattern : Byte_Array (1 .. 13 + 96 * 34);
      Status : Status_Code;
   begin
      for I in Pattern'Range loop
         Pattern (I) := Seed (Seed'First + (I - Pattern'First) mod Seed'Length);
      end loop;
      for N in 0 .. 16 loop
         declare
            Tail : constant Byte_Array (1 .. N) := [others => 255];
            --  Literal header, sequence header with RLE symbols and offset stream.
            Fixed_Size : constant := 1 + 5 + Offsets'Length;
            Size : constant Natural := (Fixed_Size + N) * 8 + 5;
            Prefix : constant Byte_Array :=
              Header & Seed & [Byte (Size mod 256), Byte (Size / 256), 0, Byte (N * 8)] & Tail;
            Frame : constant Byte_Array := Prefix & [96, 84, 0, 4, 31] & Offsets;
            Invalid : constant Byte_Array := Prefix & [96, 84, 1, 4, 31] & Offsets;
         begin
            for Fast in Boolean loop
               declare
                  Opt : constant Zstd_Options := (Use_SIMD => Fast, others => <>);
               begin
                  Assert_Same (Zstd_Decompress (Frame, Status, Options => Opt), Pattern & Tail, "match-only tail");
                  Assert (Status = Ok, "match-only sequence decode");
                  Assert (Zstd_Decompress (Invalid, Status, Options => Opt)'Length = 0, "missing literal bytes");
                  Assert (Status = Unexpected_End_Of_Input, "literal exhaustion in match-only tail");
               end;
            end loop;
         end;
      end loop;
   end Test_Match_Only_Sequences;

   procedure Test_Short_Match_Copies (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      package Tables renames Zlib.Zstd_Tables;
      Lengths : constant array (1 .. 24) of Positive :=
        [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 31, 32, 33, 47, 48, 49, 63, 64, 65];
      Status : Status_Code;

      procedure Check_Run (Count : Positive; Count_Bytes : Byte_Array) is
      begin
         --  Exercise each short period and both sides of the vector boundary.
         --  Overlapping matches must see the bytes written by earlier moves.
         for Distance in 1 .. 17 loop
            for Length of Lengths loop
               declare
                  Code : constant Natural := Tables.Match_Code (Length);
                  Extra : constant Natural := Tables.Match_Extra_Bits (Code);
                  Offset_Code : constant Positive := Tables.Highest_Bit (Distance + 3);
                  Width : constant Positive := Offset_Code + Extra;
                  Value : constant Natural :=
                    (Distance + 3 - 2 ** Offset_Code) * 2 ** Extra + Length - Tables.Match_Baseline (Code);
                  Bits : Byte_Array (0 .. Count * Width / 8) := [others => 0];
                  Size : constant Natural := (5 + Count_Bytes'Length + Bits'Length) * 8 + 5;
                  Expected : Byte_Array (1 .. Distance + Count * Length);
               begin
                  for I in Expected'Range loop
                     Expected (I) := Byte (I mod Distance);
                  end loop;
                  --  All sequences use the same three RLE symbols. Pack
                  --  the length and offset bits under a final end marker.
                  for I in 0 .. Count * Width - 1 loop
                     if (Value / 2 ** (I mod Width)) mod 2 = 1 then
                        Bits (I / 8) := Bits (I / 8) or Byte (2 ** (I mod 8));
                     end if;
                  end loop;
                  Bits (Bits'Last) := 1;
                  declare
                     Frame : constant Byte_Array :=
                       [40, 181, 47, 253, 0, 56, Byte (Distance * 8), 0, 0] & Expected (1 .. Distance)
                       & [Byte (Size mod 256), Byte (Size / 256), 0, 0] & Count_Bytes
                       & [84, 0, Byte (Offset_Code), Byte (Code)] & Bits;
                  begin
                     for Fast in Boolean loop
                        Assert_Same (Zstd_Decompress (Frame, Status, Options => (Use_SIMD => Fast, others => <>)),
                                     Expected, "match length" & Length'Image & " distance" & Distance'Image);
                        Assert (Status = Ok, "overlapping short match");
                     end loop;
                  end;
               end;
            end loop;
         end loop;
      end Check_Run;
   begin
      --  Exercise the ordinary and packed loops with the corresponding
      --  one-byte and two-byte sequence counts.
      Check_Run (96, [96]);
      Check_Run (384, [129, 128]);
   end Test_Short_Match_Copies;

   procedure Test_Distant_Sequences (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  Fill a 2 MiB window and two spare blocks. After wrap, each
      --  sequence emits X and copies three bytes from one window back.
      --  The source changes from C to G after 43 matches. The fast
      --  loop stops early when fewer than 16 literals remain.
      Five_Runs : constant Byte_Array :=
        [2, 0, 16, 68, 2, 0, 16, 69, 2, 0, 16, 70, 2, 0, 16, 71, 2, 0, 16, 72];
      Header : constant Byte_Array :=
        [40, 181, 47, 253, 0, 88, 2, 0, 16, 65, 2, 0, 16, 66, 98, 5, 0, 67, 162, 250, 15, 71]
        & Five_Runs & Five_Runs & Five_Runs & [101, 21, 0, 21, 16, 88, 129, 1, 84, 1, 21, 0];
      Count : constant := 257;
      Bits : Byte_Array (0 .. Count * 21 / 8) := [others => 0];
      Status : Status_Code;

      procedure Set_Bit (Index : Natural) is
      begin
         Bits (Index / 8) := Bits (Index / 8) or Byte (2 ** (Index mod 8));
      end Set_Bit;
   begin
      --  Offset code 21 with extra bits 3 gives distance 2**21.
      for I in 0 .. Count - 1 loop
         Set_Bit (I * 21);
         Set_Bit (I * 21 + 1);
      end loop;
      Set_Bit (Count * 21);
      for Fast in Boolean loop
         declare
            Data : constant Byte_Array :=
              Zstd_Decompress (Header & Bits, Status, Options => (Use_SIMD => Fast, others => <>));
         begin
            Assert (Status = Ok and then Data'Length = 18 * 131_072 + Count * 4, "distant sequence length");
            for I in 0 .. Count - 1 loop
               declare
                  Last : constant Positive := Data'Last - (Count - I - 1) * 4;
                  Value : constant Byte := (if I < 43 then 67 else 71);
               begin
                  Assert (Data (Last - 3 .. Last) = [88, Value, Value, Value],
                          "distant sequence order" & I'Image);
               end;
            end loop;
         end;
      end loop;
      --  The reverse reader encounters this invalid distance in the
      --  middle of the block. Fallback must resume at that exact sequence.
      Set_Bit ((Count - 79) * 21 + 20);
      Assert_Rejects (Header & Bits, Invalid_Distance, "out-of-window match in a run", Prefix => 18 * 131_072);
   end Test_Distant_Sequences;

   procedure Test_Long_History_Matches (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  Four RLE blocks fill a 128 KiB window and two spare blocks.
      --  The final block contains 96 matches of length 131 at distance
      --  8,189. Match 32 crosses the history wrap and match 63 crosses
      --  from the preceding block into the current block.
      Header : constant Byte_Array :=
        [40, 181, 47, 253, 0, 56, 2, 0, 16, 65, 2, 0, 16, 66, 10, 128, 15, 67, 250, 127, 0, 68];
      Bits : constant Byte_Array (1 .. 241) := [241 => 1, others => 0];
      Frame : constant Byte_Array := Header & [189, 7, 0, 0, 96, 84, 0, 13, 43] & Bits;
      Window : constant := 131_072;
      Expected : Byte_Array (1 .. 3 * Window + 96 * 131);
      Status : Status_Code;
   begin
      Expected (1 .. Window) := [others => 65];
      Expected (Window + 1 .. 2 * Window) := [others => 66];
      Expected (2 * Window + 1 .. 3 * Window - 4_095) := [others => 67];
      Expected (3 * Window - 4_094 .. 3 * Window) := [others => 68];
      for I in 3 * Window + 1 .. Expected'Last loop
         Expected (I) := Expected (I - 8_189);
      end loop;
      for Fast in Boolean loop
         Assert_Same (Zstd_Decompress (Frame, Status, Max_Window_Bytes => Window,
                                       Options => (Use_SIMD => Fast, others => <>)),
                      Expected, "long history matches and boundary crossing");
         Assert (Status = Ok, "long history match decode");
      end loop;
   end Test_Long_History_Matches;

   procedure Test_Match_Spans (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  Match length 65_539, distance 5, no literals, three single-symbol
      --  sequence tables. The low sixteen bits extend the match length.
      Match : constant Byte_Array := [77, 0, 0, 0, 1, 84, 0, 3, 52, 0, 0, 8];
      Header : constant Byte_Array := [40, 181, 47, 253, 0, 56];
      With_Dict : constant Byte_Array := Header & [24, 0, 0, 67, 68, 69] & Match;
      --  Seven bytes fill the ring. Three more advance its cursor to
      --  position three so that the match reads both ends of the ring.
      Wrapped : constant Byte_Array := Header & [56, 0, 0] & Frame_ABCDEFGHIJ (9 .. 15)
        & [24, 0, 0] & Frame_ABCDEFGHIJ (16 .. 18) & Match;
      Status : Status_Code;
      Expected : Byte_Array (1 .. 65_549);
   begin
      for I in Expected'Range loop
         Expected (I) := Byte (65 + (I - 1) mod 5);
      end loop;
      for Fast in Boolean loop
         Assert_Same (Zstd_Decompress (With_Dict, Status, Dictionary => [65, 66],
                                       Options => (Use_SIMD => Fast, others => <>)),
                      Expected (3 .. 65_544), "dictionary through history into overlap");
         Assert (Status = Ok, "dictionary match result");
      end loop;
      Expected (1 .. 10) := Frame_ABCDEFGHIJ (9 .. 18);
      for I in 11 .. Expected'Last loop
         Expected (I) := Byte (70 + (I - 11) mod 5);
      end loop;
      for Fast in Boolean loop
         Assert_Same (Zstd_Decompress (Wrapped, Status, Max_Window_Bytes => 7,
                                       Options => (Use_SIMD => Fast, others => <>)),
                      Expected, "split history into overlap");
         Assert (Status = Ok, "wrapped match result");
      end loop;
      --  384 sequences each append X and copy three bytes at distance
      --  four. The first match needs ABC from the dictionary. The packed
      --  loop must leave that sequence intact for the checked reader.
      declare
         Offsets : constant Byte_Array (1 .. 97) := [97 => 1, others => 255];
         Dense : constant Byte_Array :=
           [40, 181, 47, 253, 96, 0, 5, 85, 3, 0, 5, 24, 88, 129, 128, 84, 1, 2, 0] & Offsets;
         Plain : Byte_Array (1 .. 1_536);
         Runs : constant Byte_Array := [2, 0, 16, 65, 2, 0, 16, 65, 2, 0, 16, 65];
         Prefix : constant := 3 * 131_072;

         procedure Check_Wrap (Frame : Byte_Array; Distance : Positive; Options : Zstd_Options) is
            Data : constant Byte_Array := Zstd_Decompress (Frame, Status, Options => Options);
            Filter : Zstd_Filter;
            Chunk : Byte_Array (1 .. 4_093);
            Used, Made, Taken, Written : Natural := 0;
         begin
            Assert (Status = Ok and then Data'Length = Prefix + Plain'Length, "packed wrap length");
            Zstd_Init (Filter, Zstd_Decode, Options => Options);
            while not Zstd_Stream_End (Filter) loop
               Zstd_Translate (Filter, Frame (Frame'First + Taken .. Frame'Last), Used, Chunk, Made, Finish);
               Assert (Used + Made > 0 or else Zstd_Stream_End (Filter), "packed wrap progress");
               if Made > 0 then
                  Assert_Same (Chunk (1 .. Made), Data (Data'First + Written .. Data'First + Written + Made - 1),
                               "packed filter wrap");
               end if;
               Written := Written + Made;
               Taken := Taken + Used;
            end loop;
            Zstd_Close (Filter);
            Assert (Written = Data'Length and then Taken = Frame'Length, "packed wrap consumption");
            for I in 0 .. 383 loop
               declare
                  First : constant Natural := Data'First + Prefix + 4 * I;
               begin
                  Assert (Data (First) = 88, "packed wrap literal");
                  for J in 1 .. 3 loop
                     Assert (Data (First + J) = Data (First + J - Distance), "packed wrap match" & I'Image);
                  end loop;
               end;
            end loop;
         end Check_Wrap;
      begin
         for I in 0 .. 383 loop
            Plain (4 * I + 1 .. 4 * I + 4) := [88, 65, 66, 67];
         end loop;
         --  With a 128 KiB window, three full RLE blocks force a wrap just
         --  before Dense. Its first match reads the old segment and
         --  all remaining matches read the new one.
         for Fast in Boolean loop
            declare
               Options : constant Zstd_Options := (Use_SIMD => Fast, others => <>);
            begin
               Check_Wrap (Header & Runs & Dense (Dense'First + 7 .. Dense'Last), 4, Options);
               --  After the first checked match, the second match has
               --  15, 16 or 17 readable bytes before the wrap.
               for Distance in 20 .. 22 loop
                  declare
                     Nibble : constant Byte := Byte (Distance + 3 - 16);
                     Fields : constant Byte_Array (1 .. 193) := [193 => 1, others => Nibble * 17];
                  begin
                     Check_Wrap (Header & Runs & [85, 6, 0, 5, 24, 88, 129, 128, 84, 1, 4, 0] & Fields,
                                 Distance, Options);
                  end;
               end loop;
               Assert_Same (Zstd_Decompress (Dense, Status, Dictionary => [65, 66, 67], Options => Options),
                            Plain, "packed dictionary fallback");
               Assert (Status = Ok, "packed dictionary match result");
               Assert (Zstd_Decompress (Dense, Status, Options => Options)'Length = 0, "missing prefix");
               Assert (Status = Invalid_Distance, "packed missing dictionary distance");
            end;
         end loop;
      end;
      --  All 384 sequences consume exactly one match-length bit and
      --  repeat the preceding X 35 times. The last 56 bits span many
      --  sequences. Moving the end marker down one bit must fail.
      declare
         Header : constant Byte_Array :=
           [40, 181, 47, 253, 96, 0, 53, 213, 1, 0, 5, 24, 88, 129, 128, 84, 1, 0, 32];
         Bits : constant Byte_Array (1 .. 49) := [49 => 1, others => 0];
         Short : constant Byte_Array (1 .. 48) := [48 => 128, others => 0];
         Bad : Byte_Array := Header & Short;
         Failure : Status_Code := Ok;
      begin
         Bad (Bad'First + 7) := 205;
         for Fast in Boolean loop
            declare
               Options : constant Zstd_Options := (Use_SIMD => Fast, others => <>);
            begin
               Assert_Same (Zstd_Decompress (Header & Bits, Status, Options => Options),
                            [1 .. 13_824 => 88], "packed last word");
               Assert (Status = Ok, "packed last word result");
               Assert (Zstd_Decompress (Bad, Status, Options => Options)'Length = 0, "missing final bit");
               Assert (Status /= Ok, "accepted missing match bit");
               if Fast then
                  Assert (Status = Failure, "last word changed failure status");
               else
                  Failure := Status;
               end if;
            end;
         end loop;
      end;
   end Test_Match_Spans;

   procedure Test_Huffman_Reuse (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Header : constant Byte_Array := [40, 181, 47, 253, 0, 0];
      --  Each block contains 64 one-bit codes, an end marker and no
      --  sequences. Code 1 selects symbol 1, then symbol 3 after the
      --  replacement tree introduces two absent symbols.
      Body_Bytes : constant Byte_Array := [255, 255, 255, 255, 255, 255, 255, 255, 1, 0];
      First : constant Byte_Array := [124, 0, 0, 2, 196, 2, 128, 16] & Body_Bytes;
      Reused : constant Byte_Array := [108, 0, 0, 3, 68, 2] & Body_Bytes;
      Changed : constant Byte_Array := [132, 0, 0, 2, 4, 3, 130, 16, 0] & Body_Bytes;
      Last : constant Byte_Array := [109, 0, 0, 3, 68, 2] & Body_Bytes;
      Frame : constant Byte_Array := Header & First & Reused & Changed & Last;
   begin
      Assert_Decodes (Frame, [1 .. 128 => 1, 129 .. 256 => 3], "replace and reuse literal trees");
      Assert_Rejects (Frame & Header & Last, Invalid_Huffman_Code, "literal tree across frames", Prefix => 256);
   end Test_Huffman_Reuse;

   procedure Test_Huffman_Words (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      package Huff renames Zlib.Zstd_Huffman;
      Table : Huff.Decode_Table;
      Used : Natural;
      Status : Status_Code;
   begin
      --  One explicit weight and one implied weight give codes 0 and 1.
      Huff.Read_Table (Byte_Array'(1 => 128, 2 => 16), 1, Table, Used, Status);
      Assert (Status = Ok and then Used = 2, "one-bit literal table");
      for Bits in 55 .. 80 loop
         declare
            Data : Byte_Array (3 .. 3 + Bits / 8) := [others => 16#55#];
            Last : constant Natural := Natural'Last;
            Output : Byte_Array (Last - Bits .. Last);
            Marker : constant Natural := 2 ** (Bits mod 8);
         begin
            Data (Data'Last) := Byte (Marker + 16#55# mod Marker);
            Huff.Decode_Stream (Table, Data, Output (Output'First .. Last - 1), Status);
            Assert (Status = Ok, "literal bit count" & Bits'Image);
            for I in 1 .. Bits loop
               Assert (Output (Last - I) = Byte (I mod 2), "literal bit order");
            end loop;
            Huff.Decode_Stream (Table, Data, Output, Status);
            Assert (Status = Unexpected_End_Of_Input, "missing final literal");
            Huff.Decode_Stream (Table, Data, Output (Output'First .. Last - 2), Status);
            Assert (Status = Invalid_Huffman_Code, "extra literal bit");

            --  Exercise the four-stream load on both sides of the 57-bit
            --  threshold. Different patterns expose reads from a neighbour.
            declare
               Sizes : constant Huff.Stream_Sizes := [others => Data'Length];
               Streams : Byte_Array (3 .. 2 + 4 * Data'Length);
               Scalar, Interleaved : Byte_Array (7 .. 6 + 4 * Bits);
            begin
               for J in Sizes'Range loop
                  declare
                     First : constant Natural := Streams'First + (J - 1) * Data'Length;
                     Stop : constant Natural := First + Data'Length - 1;
                     Pattern : constant Natural := (J - 1) * 16#55#;
                  begin
                     Streams (First .. Stop) := [others => Byte (Pattern)];
                     Streams (Stop) := Byte (Marker + Pattern mod Marker);
                  end;
               end loop;
               Huff.Decode_Four (Table, Streams, Sizes, Scalar, Status, Interleave => False);
               Assert (Status = Ok, "scalar literal streams" & Bits'Image);
               Huff.Decode_Four (Table, Streams, Sizes, Interleaved, Status, Interleave => True);
               Assert (Status = Ok and then Interleaved = Scalar, "interleaved literal streams" & Bits'Image);
            end;
         end;
      end loop;

      --  Weights 1 .. 11 and an implied 1 give symbol zero an 11-bit
      --  code of all zeros. Five of these consume 55 bits in one batch.
      Huff.Read_Table ([138, 16#12#, 16#34#, 16#56#, 16#78#, 16#9A#, 16#B0#], 0, Table, Used, Status);
      Assert (Status = Ok and then Used = 7, "maximum depth literal table");
      declare
         Data : constant Byte_Array (1 .. 9) := [9 => 4, others => 0];
         Output : Byte_Array (0 .. 5);
      begin
         Huff.Decode_Stream (Table, Data, Output, Status);
         Assert (Status = Ok and then Output = [0 .. 5 => 0], "maximum depth literal batch");
      end;
      --  Exactly 57 bits per stream. The batch consumes 55 zero bits,
      --  leaving two one-bit symbols for the scalar tail.
      declare
         Part : constant Byte_Array (1 .. 8) := [1 => 3, 8 => 2, others => 0];
         Streams : constant Byte_Array := Part & Part & Part & Part;
         Expected : constant Byte_Array := [0, 0, 0, 0, 0, 10, 10];
         Output : Byte_Array (1 .. 28);
      begin
         for Interleave in Boolean loop
            Huff.Decode_Four (Table, Streams, [others => 8], Output, Status, Interleave);
            Assert (Status = Ok, "maximum depth four-stream tail");
            Assert_Same (Output, Expected & Expected & Expected & Expected, "55-bit batch followed by two bits");
         end loop;
      end;
   end Test_Huffman_Words;

   procedure Test_Match_Boundary (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  4100 raw literals followed by one match at distance 4096.
      --  The match starts four bytes into the literals. Its final byte
      --  at length 4097 must come from the newly copied output.
      Header : constant Byte_Array := [40, 181, 47, 253, 0, 56, 141, 128, 0, 76, 0, 1];
      Expected : Byte_Array (1 .. 8_197);
      Status : Status_Code;
   begin
      for I in 1 .. 4_100 loop
         Expected (I) := Byte ((I - 1) mod 251);
      end loop;
      for I in 4_101 .. Expected'Last loop
         Expected (I) := Expected (I - 4_096);
      end loop;
      for Length in 4_095 .. 4_097 loop
         declare
            --  Literal, offset and match codes 31, 12 and 47. The low
            --  match bits start above the 12 literal-length bits.
            Low : constant Byte := Byte ((Length - 2_051) mod 16 * 16);
            Frame : constant Byte_Array := Header & Expected (1 .. 4_100)
              & [1, 84, 31, 12, 47, 4, Low, 255, 1, 8];
         begin
            for Fast in Boolean loop
               Assert_Same (Zstd_Decompress (Frame, Status, Options => (Use_SIMD => Fast, others => <>)),
                            Expected (1 .. 4_100 + Length), "match length" & Length'Image);
               Assert (Status = Ok, "match boundary status");
            end loop;
         end;
      end loop;
   end Test_Match_Boundary;

   procedure Test_Stream_History (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      --  Raw ABCDEFGHIJ followed by a compressed match at distance five.
      Data : constant Zlib.Byte_Array :=
        [16#28#, 16#B5#, 16#2F#, 16#FD#, 16#20#, 13, 80, 0, 0]
        & Frame_ABCDEFGHIJ (9 .. 18) & Frame_Reaches_Back (6 .. 15);
      Cursor : Natural := Data'First;
      Result : Zlib.Byte_Array (1 .. 13);
      Used : Natural := 0;

      procedure Read (Bytes : out Zlib.Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Data'Last - Cursor + 1);
         Bytes (Bytes'First .. Bytes'First + Count - 1) := Data (Cursor .. Cursor + Count - 1);
         Cursor := Cursor + Count;
      end Read;

      procedure Take (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
      begin
         Result (Used + 1 .. Used + Bytes'Length) := Bytes;
         Used := Used + Bytes'Length;
      end Take;
   begin
      Zlib.Zstd_Decompress_Stream (Read'Access, Take'Access, Max_Window_Bytes => 5);
      Assert_Same (Result, Frame_ABCDEFGHIJ (9 .. 18) & [70, 71, 72], "wrapped match history");
      Cursor := Data'First;
      Used := 0;
      begin
         Zlib.Zstd_Decompress_Stream (Read'Access, Take'Access, Max_Window_Bytes => 4);
         Assert (False, "out-of-window match accepted");
      exception
         when Zlib.Zlib_Error =>
            Assert (Used = 10, "reject match beyond retained history");
      end;
   end Test_Stream_History;

   procedure Test_Stream_Output (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Space : Zstd_Workspace;
      F : Zstd_Filter;
      Status : Status_Code;
      Used, Made : Natural;
      --  A raw block supplies the match in the following compressed block.
      History : constant Byte_Array :=
        [40, 181, 47, 253, 32, 13, 80, 0, 0] & Frame_ABCDEFGHIJ (9 .. 18) & Frame_Reaches_Back (6 .. 15);
      Repeated : constant Byte_Array := [40, 181, 47, 253, 32, 4, 35, 0, 0, 42];
      Frames : constant Byte_Array := History & Frame_ABCDEFGHIJ & Repeated;
      Expected : constant Byte_Array :=
        Frame_ABCDEFGHIJ (9 .. 18) & [70, 71, 72] & Frame_ABCDEFGHIJ (9 .. 18) & [42, 42, 42, 42];
      Result : Byte_Array (Natural'Last - (Expected'Length - 1) .. Natural'Last);
      Tail : Byte_Array (0 .. 0);
   begin
      Zstd_Prepare (Space, 131_072);
      for Fast in Boolean loop
         declare
            Options : constant Zstd_Options := (Use_SIMD => Fast, others => <>);
         begin
            Zstd_Decompress_Into (Space, Frames, Result, Made, Status, Options);
            Assert (Status = Ok and then Made = Expected'Length and then Result = Expected, "exact workspace output");
            Zstd_Init (F, Zstd_Decode, Options => Options);
            Zstd_Translate (F, Frames, Used, Result (Result'First .. Result'Last - 1), Made, Finish);
            Assert (Used = Frames'Length and then Made = Expected'Length - 1, "short final RLE destination");
            Zstd_Flush (F, Tail, Made);
            Assert (Made = 1 and then Tail (0) = 42, "drain the remaining byte");
            Result (Result'Last) := Tail (0);
            Assert (Result = Expected, "preserve preceding output and cross-block matches");
            Zstd_Flush (F, Tail, Made);
            Assert (Made = 0 and then Zstd_Stream_End (F), "finish concatenated frames");
            Zstd_Close (F);
         end;
      end loop;
      declare
         Plain : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (131_072);
         Packed : Byte_Array := Zstd_Compress (Plain, Status, Level => 1);
         Restored : Byte_Array (0 .. Plain'Length - 1);
      begin
         Assert (Status = Ok and then Packed'Length < Plain'Length, "compressed block fixture");
         Zstd_Decompress_Into (Space, Packed, Restored, Made, Status);
         Assert (Status = Ok and then Made = Plain'Length and then Restored = Plain, "full compressed block");
         Packed (Packed'Last) := Packed (Packed'Last) xor 1;
         Zstd_Decompress_Into (Space, Packed, Restored, Made, Status);
         Assert (Status = Invalid_Checksum and then Made = 0, "checksum failure reports no output");
      end;
      Zstd_Release (Space);
   end Test_Stream_Output;

   procedure Test_Filter_Fragments (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      F : Zstd_Filter;
      Output : Byte_Array (Natural'Last - 6 .. Natural'Last);
      Empty : Byte_Array (1 .. 0);
      Used, Made : Natural;
      Prefix : constant Byte_Array (Natural'Last - 2 .. Natural'Last) := Frame_ABCDEFGHIJ (0 .. 2);
   begin
      Zstd_Init (F, Zstd_Decode);
      Zstd_Translate (F, Prefix, Used, Empty, Made);
      Assert (Used = 0 and then Made = 0, "no input accepted without output space");
      Zstd_Translate (F, Prefix, Used, Output, Made);
      Assert (Used = 3 and then Made = 0, "buffer partial signature");
      Zstd_Translate (F, Frame_ABCDEFGHIJ (3 .. 18), Used, Output (Output'Last .. Output'Last), Made);
      Assert (Used = 16 and then Made = 1 and then Output (Output'Last) = 65, "start draining first frame");
      Zstd_Translate (F, Prefix, Used, Output, Made);
      Assert (Used = 0 and then Made = 7 and then Output = Frame_ABCDEFGHIJ (10 .. 16),
              "pending output precedes new input");
      Zstd_Translate (F, Prefix, Used, Output, Made);
      Assert (Used = 3 and then Made = 2
              and then Output (Output'First .. Output'First + 1) = Frame_ABCDEFGHIJ (17 .. 18),
              "resume input after last pending bytes");
      begin
         Zstd_Flush (F, Output, Made, Finish);
         Assert (False, "partial second signature must fail at finish");
      exception
         when Zlib_Error => null;
      end;
      Assert (not Zstd_Stream_End (F), "failed stream is not complete");
      Zstd_Close (F, Ignore_Error => True);
      --  The first raw block is nonfinal, so the drain reads history.
      --  Exercise overlapping four-byte moves at the highest output index.
      declare
         Frame : constant Byte_Array (1 .. 22) :=
           [40, 181, 47, 253, 32, 10, 80, 0, 0] & Frame_ABCDEFGHIJ (9 .. 18) & [1, 0, 0];
         Buffer : Byte_Array (Natural'Last - 7 .. Natural'Last);
      begin
         for Width in 4 .. 8 loop
            Zstd_Init (F, Zstd_Decode);
            Assert (not Zstd_Stream_End (F), "new stream is active");
            Zstd_Translate (F, Frame, Used, Buffer (Buffer'Last .. Buffer'Last), Made);
            Assert (Used = 19 and then Made = 1 and then Buffer (Buffer'Last) = 65, "start history drain");
            Zstd_Translate (F, Frame (20 .. 22), Used, Buffer (Buffer'Last - Width + 1 .. Buffer'Last), Made);
            Assert (Used = 0 and then Made = Width and then
                      Buffer (Buffer'Last - Width + 1 .. Buffer'Last) = Frame (11 .. 10 + Width),
                    "short history drain" & Width'Image);
            Zstd_Translate (F, Frame (20 .. 22), Used, Buffer, Made, Finish);
            Assert (Used = 3 and then Made = 9 - Width and then Zstd_Stream_End (F), "finish history drain");
            Zstd_Close (F);
            Assert (not Zstd_Stream_End (F), "closed stream is not complete");
         end loop;
         Zstd_Init (F, Zstd_Decode);
         Zstd_Translate (F, Frame, Used, Buffer, Made);
         Assert (Made = 8, "pending history before reset");
         Zstd_Init (F, Zstd_Decode);
         Zstd_Translate (F, Frame, Used, Buffer (Buffer'Last .. Buffer'Last), Made);
         Assert (Used = 19 and then Made = 1 and then Buffer (Buffer'Last) = 65, "reset discards pending history");
         Zstd_Close (F, Ignore_Error => True);
         begin
            Zstd_Translate (F, Empty, Used, Buffer, Made);
            Assert (False, "cannot drain closed history");
         exception
            when Status_Error => null;
         end;
      end;
      --  Three nonfinal raw blocks exercise a full group, a one-byte
      --  remainder and a partial stripe carried across the next copy.
      declare
         Plain : constant Byte_Array (1 .. 803) := Zlib_Zstd_Fixtures.Pattern_Plain (803);
         Hash : constant Interfaces.Unsigned_64 := Zstd_XXH64.Compute (Plain);
         Frame : constant Byte_Array :=
           [40, 181, 47, 253, 4, 0, 0, 8, 0] & Plain (1 .. 256)
           & [8, 8, 0] & Plain (257 .. 513) & [0, 8, 0] & Plain (514 .. 769)
           & [17, 1, 0] & Plain (770 .. 803)
           & [for I in 0 .. 3 => Byte (Interfaces.Shift_Right (Hash, 8 * I) and 255)];
         Dest : Byte_Array (Natural'Last - Plain'Length .. Natural'Last);
      begin
         Zstd_Init (F, Zstd_Decode);
         Zstd_Translate (F, Frame, Used, Dest, Made, Finish);
         Assert (Used = Frame'Length and then Made = Plain'Length and then Zstd_Stream_End (F),
                 "drain checksummed blocks into a single output buffer");
         Assert_Same (Dest (Dest'First .. Dest'Last - 1), Plain, "checksummed filter output");
         Zstd_Close (F);
         declare
            Split : constant Byte_Array :=
              [40, 181, 47, 253, 4, 0, 8, 24, 0] & Plain (1 .. 769) & Frame (Frame'Last - 40 .. Frame'Last);
            Cursor : Natural := Split'First;
            First : Natural := Dest'First;
            Widths : constant array (1 .. 6) of Natural := [256, 0, 1, 257, 255, 35];
         begin
            Zstd_Init (F, Zstd_Decode);
            for Width of Widths loop
               Zstd_Translate
                 (F, Split (Cursor .. Split'Last), Used, Dest (First .. First + (Width - 1)), Made, Finish);
               Assert (Made = Natural'Min (Width, Dest'Last - First),
                       "partial checksum drain length");
               First := First + Made;
               Cursor := Cursor + Used;
            end loop;
            Assert (Cursor = Split'Last + 1 and then Zstd_Stream_End (F), "finish after partial checksum drains");
            Assert_Same (Dest (Dest'First .. First - 1), Plain, "checksum across varying output sizes");
            Zstd_Close (F);
         end;
      end;
   end Test_Filter_Fragments;

   procedure Test_Zstd_Filter (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      F : Zlib.Zstd_Filter;
      Plain : constant Zlib.Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (4_097);
      Packed : Zlib.Byte_Array (10 .. 8_201);
      Used, Count, Sent, Seen : Natural := 0;
      One : Zlib.Byte_Array (23 .. 23);

      procedure Drain (Request : Zlib.Flush_Mode) is
      begin
         loop
            Zlib.Zstd_Flush (F, One, Count, Request);
            exit when Count = 0;
            Packed (10 + Used) := One (23);
            Used := Used + 1;
            exit when Zlib.Zstd_Stream_End (F);
         end loop;
      end Drain;

      procedure Send (Data : Zlib.Byte_Array) is
         Cursor : Natural := Data'First;
      begin
         while Cursor <= Data'Last loop
            Zlib.Zstd_Translate (F, Data (Cursor .. Data'Last), Sent, One, Count);
            Assert (Count + Sent > 0, "encoder makes progress");
            Cursor := Cursor + Sent;
            if Count = 1 then
               Packed (10 + Used) := One (23);
               Used := Used + 1;
            end if;
         end loop;
      end Send;
   begin
      begin
         Zlib.Zstd_Flush (F, One, Count);
         Assert (False, "flush before init");
      exception
         when Zlib.Status_Error => null;
      end;
      Zlib.Zstd_Init (F, Zlib.Zstd_Encode, Level => 1);
      Send (Plain (Plain'First .. Plain'First + 999));
      Drain (Zlib.Sync_Flush);
      Assert (Used > 6 and then not Zlib.Zstd_Stream_End (F), "partial block flushed");
      Send (Plain (Plain'First + 1_000 .. Plain'First + 2_999));
      Drain (Zlib.Full_Flush);
      Send (Plain (Plain'First + 3_000 .. Plain'Last));
      Drain (Zlib.Finish);
      Assert (Zlib.Zstd_Stream_End (F), "encoder finished");
      Zlib.Zstd_Close (F);
      Zlib.Zstd_Init (F, Zlib.Zstd_Decode, Max_Output_Bytes => Plain'Length);
      declare
         Cursor : Natural := 10;
      begin
         while not Zlib.Zstd_Stream_End (F) loop
            if Cursor < Used + 10 then
               Zlib.Zstd_Translate (F, Packed (Cursor .. Cursor), Sent, One, Count);
               Assert (Count + Sent > 0, "decoder makes progress");
               Cursor := Cursor + Sent;
            else
               Zlib.Zstd_Flush (F, One, Count);
            end if;
            if Count = 1 then
               Assert (One (23) = Plain (Plain'First + Seen), "caller-owned one-byte output");
               Seen := Seen + 1;
            end if;
         end loop;
      end;
      Assert (Seen = Plain'Length, "decoder drained every block");
      Zlib.Zstd_Close (F);

      Zlib.Zstd_Init (F, Zlib.Zstd_Decode);
      begin
         Zlib.Zstd_Translate (F, Packed (10 .. 12), Sent, One, Count, Zlib.Finish);
         Assert (False, "truncated finish");
      exception
         when Zlib.Zlib_Error => null;
      end;
      begin
         Zlib.Zstd_Flush (F, One, Count);
         Assert (False, "failed filter must be reset");
      exception
         when Zlib.Status_Error => null;
      end;
      Zlib.Zstd_Close (F, Ignore_Error => True);
      --  Grow the lazy chain and optimal plan across partial blocks.
      --  Exercise both retained history and a midstream reset.
      for Level in 6 .. 22 loop
         if Level in 6 | 10 | 16 | 22 then
            declare
               Cursor : Natural := Plain'First;
               Status : Zlib.Status_Code;
            begin
               Used := 0;
               Zlib.Zstd_Init (F, Zlib.Zstd_Encode, Level);
               for Size in 1 .. 64 loop
                  Send (Plain (Cursor .. Cursor + Size - 1));
                  Drain (if Size = 39 then Zlib.Full_Flush else Zlib.Sync_Flush);
                  Cursor := Cursor + Size;
               end loop;
               Send (Plain (Cursor .. Plain'Last));
               Drain (Zlib.Finish);
               Zlib.Zstd_Close (F);
               Assert_Same (Zlib.Zstd_Decompress (Packed (10 .. 9 + Used), Status), Plain, "flush" & Level'Image);
               Assert (Status = Zlib.Ok, "partial block status" & Level'Image);
            end;
         end if;
      end loop;
   end Test_Zstd_Filter;

   procedure Test_Zstd_Dictionaries (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Status : Zlib.Status_Code;
      Plain : constant Zlib.Byte_Array := Zlib_Zstd_Fixtures.Noise_Plain;
      Dict : constant Zlib.Byte_Array := Zlib.Zstd_Train_Dictionary (Plain, Plain'Length, Status);

      procedure Verify (Dictionary : Zlib.Byte_Array; Formatted : Boolean) is
         Encoded : constant Zlib.Byte_Array := Zlib.Zstd_Compress (Plain, Status, 22, Dictionary);
      begin
         Assert (Status = Zlib.Ok and then Encoded'Length < Plain'Length / 2, "dictionary match compressed");
         Assert_Same (Zlib.Zstd_Decompress (Encoded, Status, Dictionary => Dictionary), Plain, "dictionary");
         Assert (Status = Zlib.Ok, "dictionary decode");
         declare
            Missing : constant Zlib.Byte_Array := Zlib.Zstd_Decompress (Encoded, Status);
         begin
            Assert (Missing'Length = 0 and then Status /= Zlib.Ok, "missing history");
            if Formatted then
               Assert (Status = Zlib.Unsupported_Preset_Dictionary, "missing dictionary ID");
            end if;
         end;
      end Verify;
   begin
      Assert (Status = Zlib.Ok, "train formatted dictionary");
      Verify (Plain, False);
      Verify (Dict, True);
      declare
         Samples : constant Zlib.Byte_Array (1 .. 2_048) :=
           [for I in 1 .. 2_048 => (if I <= 1_024 then Zlib.Byte (I mod 2) else Zlib.Byte (42 + I mod 3))];
         Trained : constant Zlib.Byte_Array := Zlib.Zstd_Train_Dictionary (Samples, 512, Status);
      begin
         Assert (Status = Zlib.Ok and then Trained'Length > 512, "segmented training");
         Assert ((for all B of Trained (Trained'Last - 511 .. Trained'Last - 256) => B <= 1)
                 and then (for all B of Trained (Trained'Last - 255 .. Trained'Last) => B >= 42),
                 "coverage across both sample regions");
      end;
      declare
         Bad : constant Zlib.Byte_Array := Zlib.Zstd_Compress (Plain, Status, Dictionary => Dict (1 .. 12));
      begin
         Assert (Status = Zlib.Invalid_Header and then Bad'Length = 0, "truncated dictionary");
      end;
   end Test_Zstd_Dictionaries;

   procedure Test_Zstd_Bounds (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Plain : constant Byte_Array (Natural'Last - 31 .. Natural'Last) := [others => 33];
      Arena : aliased Byte_Array := Byte_Array'(1 .. 128 => 0);
      Packed : Byte_Array (0 .. 99);
      Status : Status_Code;
      Used : Natural;
      Restored : Byte_Array (Plain'Range);
   begin
      Zstd_Compress_Arena (Plain, Packed, Arena, Used, Status);
      Assert (Status = Ok, "arena input ends at Natural'Last");
      declare
         Tail : constant Byte_Array (Natural'Last - Used + 1 .. Natural'Last) := Packed (0 .. Used - 1);
      begin
         Zstd_Decompress_Arena (Tail, Restored, Arena, Used, Status);
         Assert (Status = Ok and then Used = Plain'Length and then Restored = Plain, "arena at Natural'Last");
      end;
      declare
         Tail : constant Byte_Array (Natural'Last - 18 .. Natural'Last) := Frame_ABCDEFGHIJ;
      begin
         Zstd_Decompress_Arena (Tail, Restored, Arena, Used, Status);
         Assert (Status = Ok and then Used = 10, "raw block at Natural'Last");
      end;
      declare
         --  No frame content size. A raw block supplies ten bytes of
         --  history for the final three-byte match.
         Frame : constant Byte_Array :=
           [40, 181, 47, 253, 0, 56, 80, 0, 0] & Frame_ABCDEFGHIJ (9 .. 18) & Frame_Reaches_Back (6 .. 15);
         Result : Byte_Array (2 .. 16);
      begin
         for Fast in Boolean loop
            for Capacity in 0 .. 13 loop
               Result := [others => 255];
               Zstd_Decompress_Arena (Frame, Result (3 .. 2 + Capacity), Arena, Used, Status,
                                      (Use_SIMD => Fast, others => <>));
               Assert (Result (2) = 255 and then Result (3 + Capacity) = 255, "arena output boundaries");
               if Capacity < 13 then
                  Assert (Status = Insufficient_Memory and then Used = 0, "short arena output");
               else
                  Assert (Status = Ok and then Used = 13, "exact arena output");
                  Assert_Same (Result (3 .. 15), Frame_ABCDEFGHIJ (9 .. 18) & [70, 71, 72], "arena match");
               end if;
            end loop;
         end loop;
      end;
      Assert (Zstd_Decompress (Packed, Status, Workers => 16,
                               Options => (Max_Memory_Bytes => 1, others => <>))'Length = 0
              and then Status = Insufficient_Memory, "worker budget before input");
   end Test_Zstd_Bounds;

   procedure Test_Zstd_Resources (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Source : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (290_000);
      Arena : aliased Byte_Array := Byte_Array'(7 .. 131_078 => 0);
      Output : Byte_Array (2 .. Source'Length + 1);
      Job : Zstd_Async;
      Status : Status_Code;
      Used : Natural;
      Report : Zstd_Training_Report;
   begin
      Assert (not Zstd_Ready (Job), "idle worker");
      declare
         Encoded : Byte_Array (3 .. Source'Length + 100);
      begin
         Zstd_Compress_Arena (Source, Encoded, Arena, Used, Status);
         Assert (Status = Ok and then Used < Source'Length, "fixed scratch compression");
         Assert_Same (Zstd_Decompress (Encoded (3 .. 2 + Used), Status), Source, "fixed scratch frame");
         Assert (Status = Ok, "fixed scratch decode");
         Zstd_Compress_Arena (Source, Encoded (3 .. 9), Arena, Used, Status);
         Assert (Status = Insufficient_Memory and then Used = 0, "fixed scratch destination");
         Zstd_Compress_Arena ([], Encoded, Arena (7 .. 22), Used, Status);
         Assert (Status = Ok and then Used > 0, "minimum scratch");
         Assert (Zstd_Decompress (Encoded (3 .. 2 + Used), Status)'Length = 0 and then Status = Ok, "empty input");
      end;
      declare
         Stream : constant Byte_Array := Zstd_Compress
           (Source, Status, Workers => 3, Options => (Single_Frame => True, Independent_Blocks => True, others => <>));
      begin
         Assert (Status = Ok, "independent blocks");
         Assert_Same (Zstd_Decompress (Stream, Status, Workers => 3), Source, "parallel blocks");
         Assert (Status = Ok, "parallel blocks status");
      end;
      Zstd_Submit (Job, Zstd_Encode, Source);
      declare
         Packed : constant Byte_Array := Zstd_Wait (Job, Status);
      begin
         Assert (Status = Ok and then Packed'Length > 0, "background compression");
         Zstd_Decompress_Arena (Packed, Output, Arena, Used, Status);
         Assert (Status = Ok and then Used = Source'Length and then Output = Source, "borrowed ring");
         Zstd_Decompress_Arena (Packed, Output, Arena, Used, Status, (Max_Memory_Bytes => 1, others => <>));
         Assert (Status = Insufficient_Memory and then Used = 0, "arena limit");
         Zstd_Submit (Job, Zstd_Decode, Packed);
         Assert_Same (Zstd_Wait (Job, Status), Source, "background decompression");
         Assert (Status = Ok and then not Zstd_Ready (Job), "collected");
      end;
      declare
         Holdout : constant Byte_Array := Source (5_001 .. 6_000);
         Dict : constant Byte_Array := Zstd_Optimize_Dictionary (Source (1 .. 5_000), Holdout, 512, Report, Status);
      begin
         Assert (Status = Ok and then Report.Baseline_Bytes > 0 and then Dict'Length > 0, "training");
         Assert (Zstd_Compress (Holdout, Status, Dictionary => Dict,
                               Options => (Strategy => Report.Strategy, others => <>))'Length = Report.Encoded_Bytes
                 and then Status = Ok, "validation score");
      end;
   end Test_Zstd_Resources;

   procedure Test_Zstd_Seekable (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Plain : constant Zlib.Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (20_001);
      Status : Zlib.Status_Code;
      Serial_Status : Zlib.Status_Code;
      Serial : constant Zlib.Byte_Array :=
        Zlib.Zstd_Compress (Plain, Serial_Status, Frame_Size => 4_000, Seekable => True);
      Packed : Zlib.Byte_Array :=
        Zlib.Zstd_Compress (Plain, Status, Workers => 3, Frame_Size => 4_000, Seekable => True);

      procedure Reject (Offset : Interfaces.Unsigned_64; Length : Natural; Expected : Zlib.Status_Code) is
         Part : constant Zlib.Byte_Array := Zlib.Zstd_Read_Range (Packed, Offset, Length, Status);
      begin
         Assert (Part'Length = 0 and then Status = Expected, "range rejection " & Status'Image);
      end Reject;
   begin
      Assert (Serial_Status = Zlib.Ok and then Status = Zlib.Ok and then Serial = Packed,
              "deterministic parallel frames");
      Assert_Same (Zlib.Zstd_Decompress (Packed, Status), Plain, "sequential seekable decode");
      Assert (Status = Zlib.Ok, "sequential status");
      Assert_Same (Zlib.Zstd_Read_Range (Packed, 3_999, 4_004, Status),
                   Plain (Plain'First + 3_999 .. Plain'First + 8_002), "three frames");
      Assert (Status = Zlib.Ok, "three frames status");
      declare
         Merged : constant Zlib.Byte_Array := Frame_ABCDEFGHIJ & Frame_ABCDEFGHIJ &
           [16#5E#, 16#2A#, 16#4D#, 16#18#, 17, 0, 0, 0, 38, 0, 0, 0, 20, 0, 0, 0,
            1, 0, 0, 0, 0, 16#B1#, 16#EA#, 16#92#, 16#8F#];
         Bad : constant Zlib.Byte_Array := Zlib.Zstd_Read_Range (Merged, 0, 20, Status);
      begin
         Assert (Status = Zlib.Invalid_Header and then Bad'Length = 0, "one frame per seek entry");
         Assert (Zlib.Zstd_Read_Range
                   (Merged, 0, 0, Status, Options => (Verify_Index => True, Stream_Workers => 2, others => <>))'Length
                 = 0 and then Status = Zlib.Invalid_Header, "verify unselected frame");
         Assert_Same (Zlib.Zstd_Read_Range
                        (Packed, 3_999, 4_004, Status,
                         Options => (Verify_Index => True, Stream_Workers => 3, others => <>)),
                      Plain (Plain'First + 3_999 .. Plain'First + 8_002), "parallel verification");
      end;
      Reject (20_001, 1, Zlib.Invalid_Header);
      Reject (Interfaces.Unsigned_64'Last, 2, Zlib.Invalid_Header);
      Reject (20_001, 0, Zlib.Ok);
      declare
         Source : constant String := "zstd_seek_source.bin";
         Index : Zlib.Zstd_Seek_Index;
         Destination : constant String := "zstd_seek_index.zst";
      begin
         Write_File (Source, Plain);
         Zlib.Zstd_File_64 (Source, Destination, 2 ** 34, Status, Workers => 2, Frame_Size => 4_000, Seekable => True);
         Assert (Status = Zlib.Ok, "write seekable file");
         Assert_Same (Zlib.Zstd_Read_File_Range (Destination, 3_900, 12_345, Status),
                      Plain (Plain'First + 3_900 .. Plain'First + 16_244), "seekable file range");
         Assert (Status = Zlib.Ok, "read seekable file");
         Zlib.Zstd_Open_Index
           (Index, Destination, Status, (Verify_Index => True, Max_Memory_Bytes => 35 * 1_048_576, others => <>));
         Assert (Status = Zlib.Insufficient_Memory, "verification and index share one budget");
         Zlib.Zstd_Open_Index
           (Index, Destination, Status, (Verify_Index => True, Max_Memory_Bytes => 37 * 1_048_576, others => <>));
         Assert (Status = Zlib.Ok, "verified index within combined budget");
         Zlib.Zstd_Close_Index (Index);
         Zlib.Zstd_Open_Index (Index, Destination, Status);
         Assert (Status = Zlib.Ok, "open index");
         for I in reverse 0 .. 4 loop
            Assert_Same (Zlib.Zstd_Read_Indexed (Index, Interfaces.Unsigned_64 (I * 4_000), 4_001, Status),
                         Plain (Plain'First + I * 4_000 .. Plain'First + I * 4_000 + 4_000), "cached lookup");
            Assert (Status = Zlib.Ok, "cached status");
         end loop;
         Assert (Zlib.Zstd_Read_Indexed
                   (Index, 0, 4_001, Status, Options => (Max_Blocks => 1, others => <>))'Length = 0
                 and then Status = Zlib.Cancelled, "block budget across indexed frames");
         Assert (Zlib.Zstd_Read_Indexed
                   (Index, 0, 1, Status, Options => (Max_CPU_Time => Duration'Small,
                     Cancel => Zlib.Wait_For_CPU_Tick'Access, others => <>))'Length = 0
                 and then Status = Zlib.Cancelled, "indexed CPU budget");
         Zlib.Zstd_Close_Index (Index);
         Ada.Directories.Delete_File (Source);
         Ada.Directories.Delete_File (Destination);
      end;
      Packed (Packed'First) := 0;
      Assert_Same (Zlib.Zstd_Read_Range (Packed, 20_000, 1, Status),
                   Plain (Plain'Last .. Plain'Last), "skip unrelated corrupted frame");
      Packed (Packed'Last - 9) := Packed (Packed'Last - 9) xor 1;
      Reject (20_000, 1, Zlib.Invalid_Checksum);
      Packed (Packed'Last - 4) := 4;
      Reject (20_000, 1, Zlib.Invalid_Header);
   end Test_Zstd_Seekable;

   procedure Test_Zstd_Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_32;
      Plain : Zlib.Byte_Array (1 .. 262_144);
      Seed : Interfaces.Unsigned_32 := 27;
      Status : Zlib.Status_Code;
      Delivered : Interfaces.Unsigned_64 := 0;
      Path : constant String := "zstd_bound_test.zst";
      Checked : Natural := 0;

      procedure Check_Chunk (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
      begin
         Assert_Same (Bytes, Plain (Checked + 1 .. Checked + Bytes'Length), "file chunk contents");
         Checked := Checked + Bytes'Length;
      end Check_Chunk;

      procedure Stop (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Bytes);
      begin
         Continue := False;
      end Stop;
   begin
      for I in 1 .. 131_072 loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         Plain (I) := Zlib.Byte (Interfaces.Shift_Right (Seed, 24));
         Plain (I + 131_072) := Plain (I);
      end loop;
      declare
         Encode_Status : Zlib.Status_Code;
         Encoded : constant Zlib.Byte_Array := Zlib.Zstd_Compress (Plain, Encode_Status);
         Cut : constant Zlib.Byte_Array := Zlib.Zstd_Decompress (Encoded, Status, 262_143);
      begin
         Assert (Encode_Status = Zlib.Ok and then Encoded'Length < 140_000,
                 "second block reuses incompressible first block");
         Assert (Status = Zlib.Insufficient_Memory and then Cut'Length = 0, "output cap is atomic");
         Assert_Same (Zlib.Zstd_Decompress (Encoded, Status, 262_144), Plain, "exact output budget");
         Write_File (Path, Encoded);
         Zlib.Zstd_File_To_Consumer_64 (Path, Encoded'Length - 1, Check_Chunk'Access, Delivered, Status);
         Assert (Status = Zlib.Input_File_Error and then Delivered = 0 and then Checked = 0,
                 "input limit checked before delivery");
         Zlib.Zstd_File_To_Consumer_64 (Path, Encoded'Length, Check_Chunk'Access, Delivered, Status);
         Assert (Status = Zlib.Ok and then Delivered = Plain'Length and then Checked = Plain'Length,
                 "exact input limit across multiple reads");
         Zlib.Zstd_File_To_Consumer_64
           (Path, 2 ** 34, Stop'Access, Delivered, Status, Max_Output_Bytes => 131_071);
         Assert (Status = Zlib.Insufficient_Memory and then Delivered = 0, "reject oversized block before delivery");
         Zlib.Zstd_File_To_Consumer_64 (Path, 2 ** 34, Stop'Access, Delivered, Status);
         Assert (Status = Zlib.Ok and then Delivered = 131_072, "64-bit helper stops after first block");
         Ada.Directories.Delete_File (Path);
      end;
      declare
         Cut : constant Zlib.Byte_Array :=
           Zlib.Zstd_Decompress (Frame_ABCDEFGHIJ & Frame_ABCDEFGHIJ, Status, 19);
      begin
         Assert (Cut'Length = 0 and then Status = Zlib.Insufficient_Memory, "budget spans concatenated frames");
      end;
   end Test_Zstd_Limits;

   function Cancel_Now return Boolean is (True);

   procedure Test_Zstd_Controls (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Status : Status_Code;
      Info : Zstd_Frame_Info;
      Prefix : constant Byte_Array := [16#28#, 16#B5#, 16#2F#, 16#FD#, 0, 0];
      Oversized : constant Byte_Array := Prefix & [11, 32, 0, 65];
      Serial : constant Byte_Array := Zstd_Compress (Frame_ABCDEFGHIJ, Status);
   begin
      Assert (Status = Ok, "known size encode");
      Zstd_Inspect (Serial (Serial'First .. Serial'First + 9), Info, Status, Header_Only => True);
      Assert (Status = Ok and then Info.Header_Size = 10 and then Info.Frame_Size = 0
              and then Info.Size_Known and then Info.Content_Size = Frame_ABCDEFGHIJ'Length, "header only");
      Zstd_Inspect (Oversized, Info, Status);
      Assert (Status = Invalid_Block_Type, "reject oversized RLE in inspection");
      Assert_Rejects (Oversized, Invalid_Block_Type, "RLE exceeds 1 KiB window");
      Assert_Rejects (Prefix & [109, 0, 0, 40, 86, 87, 88, 89, 90, 1, 84, 5, 3, 0, 0, 8],
                      Invalid_Block_Type, "unconsumed sequence byte");
      Assert_Rejects (Prefix & [101, 0, 0, 40, 86, 87, 88, 89, 90, 1, 85, 5, 3, 0, 8],
                      Invalid_Block_Type, "reserved sequence mode bit");
      Assert_Rejects (Prefix & [9, 32, 0], Invalid_Block_Type, "raw exceeds window before reading payload");
      Assert_Rejects (Prefix & [13, 32, 0], Invalid_Block_Type, "compressed size exceeds window");
      Assert (Zstd_Decompress (Prefix & [3, 32, 0, 65], Status)'Length = 1_024 and then Status = Ok,
              "RLE equal to window");
      Assert (Zstd_Compress (Serial, Status, Options => (Cancel => Cancel_Now'Access, others => <>))'Length = 0
              and then Status = Cancelled, "cancel encode");
      Assert (Zstd_Decompress (Serial, Status, Options => (Cancel => Cancel_Now'Access, others => <>))'Length = 0
              and then Status = Cancelled, "cancel decode");
      Assert (Zstd_Compress (Serial, Status, Options => (Max_Memory_Bytes => 1, others => <>))'Length = 0
              and then Status = Insufficient_Memory, "encoder memory budget");
      Assert (Zstd_Decompress (Serial, Status, Options => (Max_Memory_Bytes => 1, others => <>))'Length = 0
              and then Status = Insufficient_Memory, "decoder memory budget");
   end Test_Zstd_Controls;

   procedure Test_Prepared (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Plain : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (4_096);
      Other : constant Byte_Array := Zlib_Zstd_Fixtures.Noise_Plain;
      Status : Status_Code;
      A : constant Byte_Array := Zstd_Train_Dictionary (Plain, 1_024, Status, [1, 2_047, 2_048]);
      Options : Zstd_Options;
      Space : Zstd_Workspace;
      Wire : Byte_Array (1 .. 5_000);
      Restored : Byte_Array (1 .. 4_096);
      N, M : Natural;
   begin
      Assert (Status = Ok, "sample-aware training");
      Assert (Zstd_Train_Dictionary (Plain, 1_024, Status, [1, 2])'Length = 0
              and then Status = Invalid_Header, "sample total");
      Zstd_Add_Dictionary (Options.Dictionaries, A, Status);
      Assert (Status = Ok, "prepare first dictionary");
      Zstd_Add_Dictionary (Options.Dictionaries, A, Status, Max_Memory_Bytes => 1);
      Assert (Status = Insufficient_Memory, "dictionary set memory budget");
      Assert (Zstd_Train_Dictionary (Plain, 1_024, Status, Max_Memory_Bytes => 1)'Length = 0
              and then Status = Insufficient_Memory, "training memory budget");
      Zstd_Prepare (Space, 131_072);
      Zstd_Compress_Into (Space, Plain, Wire, N, Status, Level => 19, Options => Options);
      Assert (Status = Ok, "prepared optimal encode");
      Zstd_Decompress_Into (Space, Wire (1 .. N), Restored, M, Status, Options);
      Assert (Status = Ok and then M = Plain'Length and then Restored = Plain, "prepared decode");
      declare
         B : constant Byte_Array := Zstd_Train_Dictionary (Other, Other'Length, Status);
         Old : constant Zstd_Options := Options;
      begin
         Assert (Status = Ok, "train second dictionary");
         Zstd_Add_Dictionary (Options.Dictionaries, B, Status);
         Assert (Status = Ok, "prepare second dictionary");
         declare
            Encoded : constant Byte_Array := Zstd_Compress (Other, Status, Options => Options);
            Combined : constant Byte_Array := Encoded & Wire (1 .. N);
         begin
            Assert (Status = Ok, "second prepared encode");
            Assert (Zstd_Decompress (Encoded, Status, Options => Old)'Length = 0
                    and then Status = Unsupported_Preset_Dictionary, "snapshot excludes newer dictionary");
            Assert_Same (Zstd_Decompress (Combined, Status, Workers => 2, Options => Options),
                         Other & Plain, "select dictionary by frame ID");
            Assert (Status = Ok, "multi-dictionary decode");
         end;
      end;
   end Test_Prepared;

   procedure Test_Reserved_Stream (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Space : Zstd_Workspace;
      Plain : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (270_000);
      Wire : Byte_Array (1 .. 550_000);
      Size, Cursor, Seen : Natural := 0;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Natural'Min (700, Plain'Length - Cursor));
         Bytes (Bytes'First .. Bytes'First + Count - 1) :=
           Plain (Plain'First + Cursor .. Plain'First + Cursor + Count - 1);
         Cursor := Cursor + Count;
      end Read;
      procedure Save (Bytes : Byte_Array) is
      begin
         Wire (Size + 1 .. Size + Bytes'Length) := Bytes;
         Size := Size + Bytes'Length;
      end Save;
      procedure Feed (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Natural'Min (17, Size - Cursor));
         Bytes (Bytes'First .. Bytes'First + Count - 1) := Wire (Cursor + 1 .. Cursor + Count);
         Cursor := Cursor + Count;
      end Feed;
      procedure Check (Bytes : Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
      begin
         for B of Bytes loop
            Assert (B = Plain (Plain'First + Seen mod Plain'Length), "stream byte");
            Seen := Seen + 1;
         end loop;
      end Check;
   begin
      Zstd_Prepare (Space, 524_288, Max_Memory_Bytes => 25 * 1_048_576);
      for I in 1 .. 2 loop
         Cursor := 0;
         Zstd_Compress_Stream (Space, Read'Access, Save'Access, 22, (Window_Log => 19, others => <>));
      end loop;
      Cursor := 0;
      declare
         Low : constant Zstd_Options := (Max_Memory_Bytes => 1, others => <>);
         Used : Natural;
         Status : Status_Code;
         Dest : Byte_Array (1 .. 2 * Plain'Length);
      begin
         Zstd_Decompress_Into (Space, Wire (1 .. Size), Dest, Used, Status, Low);
         Assert (Status = Insufficient_Memory and then Used = 0, "prepared decode admission");
         begin
            Zstd_Decompress_Stream (Space, Feed'Access, Check'Access, Options => Low);
            Assert (False, "prepared stream requires sufficient budget");
         exception
            when Zlib_Error =>
               Assert (Cursor = 0 and then Seen = 0, "admission before callbacks");
         end;
      end;
      Zstd_Decompress_Stream (Space, Feed'Access, Check'Access);
      Assert (Seen = 2 * Plain'Length, "reserved callbacks");
      --  A larger reservation leaves space to decode into history.
      --  The second frame must restart at the beginning of that buffer.
      Zstd_Prepare (Space, 1_048_576);
      Cursor := 0;
      Seen := 0;
      Zstd_Decompress_Stream (Space, Feed'Access, Check'Access);
      Assert (Seen = 2 * Plain'Length, "contiguous reserved callbacks");
      Cursor := 0;
      Seen := 0;
      Zstd_Decompress_Stream (Feed'Access, Check'Access, Options => (Stream_Workers => 2, others => <>));
      Assert (Seen = 2 * Plain'Length, "parallel callbacks");
   end Test_Reserved_Stream;

   procedure Test_Options (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Plain : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (18_000);
      Status : Status_Code;
      Info : Zstd_Frame_Info;
      Opt : Zstd_Options := (Checksum => False, Magicless => True, others => <>);
      Bare : constant Byte_Array := Zstd_Compress (Plain, Status, -3, Options => Opt);
   begin
      Assert (Status = Ok, "fast encode");
      --  Format 2 declares 8,192 compressed literal bytes using bit 31.
      --  Only the header is supplied, so the payload must be reported short.
      Assert (Zstd_Decompress ([16#28#, 16#B5#, 16#2F#, 16#FD#, 0, 56, 37, 0, 0, 138, 0, 0, 128], Status)'Length = 0
              and then Status = Unexpected_End_Of_Input, "unsigned literal header");
      Zstd_Inspect (Bare, Info, Status, Magicless => True);
      Assert (Status = Ok and then not Info.Has_Checksum and then Info.Frame_Size = Bare'Length, "bare header");
      Assert_Same (Zstd_Decompress (Bare, Status, Options => Opt), Plain, "bare round trip");
      Assert (Status = Ok, "decode status");
      Assert (Zstd_Decompress (Bare, Status)'Length = 0 and then Status /= Ok, "explicit magicless only");
      Zstd_Inspect (Bare (Bare'First .. Bare'Last - 1), Info, Status, True);
      Assert (Status = Unexpected_End_Of_Input, "short frame");
      Zstd_Inspect ([16#50#, 16#2A#, 16#4D#, 16#18#, 0, 0, 0, 0], Info, Status);
      Assert (Status = Ok and then Info.Skippable and then Info.Frame_Size = 8, "skip metadata");
      Assert (Zstd_Compress_Bound (Interfaces.Unsigned_64'Last) = Interfaces.Unsigned_64'Last, "saturation");
      for Policy in Zstd_Strategy loop
         Opt := (Strategy => Policy, others => <>);
         declare
            Encoded : constant Byte_Array := Zstd_Compress (Plain, Status, 0, Options => Opt);
         begin
            Assert (Status = Ok and then Encoded'Length <= Zstd_Compress_Bound (Plain'Length), Policy'Image);
            Opt.Use_SIMD := False;
            Assert_Same (Zstd_Compress (Plain, Status, Options => Opt), Encoded, "scalar " & Policy'Image);
            Assert (Status = Ok, "scalar encode");
            Assert_Same (Zstd_Decompress (Encoded, Status), Plain, Policy'Image);
            Assert (Status = Ok, "strategy decode");
         end;
      end loop;
   end Test_Options;

   procedure Test_Workspace (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Space : Zstd_Workspace;
      Plain : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (151_111);
      Packed : Byte_Array (2 .. 152_000);
      Restored : Byte_Array (0 .. Plain'Length - 1);
      Count, Size : Natural;
      Status : Status_Code;
   begin
      Zstd_Prepare (Space, 131_072);
      Zstd_Compress_Into (Space, Plain, Packed (2 .. 4), Count, Status);
      Assert (Status = Insufficient_Memory and then Count = 0, "short compressed buffer");
      for Bare in Boolean loop
         Zstd_Compress_Into (Space, Plain, Packed, Count, Status, Magicless => Bare);
         Assert (Status = Ok and then Count < Plain'Length, "workspace encode");
         Zstd_Decompress_Into (Space, Packed (2 .. Count + 1), Restored (0 .. 99), Size, Status,
                               (Magicless => Bare, others => <>));
         Assert (Status = Insufficient_Memory and then Size = 0, "short plain buffer");
         Zstd_Decompress_Into (Space, Packed (2 .. Count + 1), Restored, Size, Status,
                               (Magicless => Bare, others => <>));
         Assert (Status = Ok and then Size = Plain'Length and then Restored = Plain, "reuse after error");
      end loop;
      declare
         General : constant Byte_Array := Zstd_Compress (Plain, Status);
      begin
         Assert (Status = Ok, "general encode");
         Zstd_Decompress_Into (Space, General, Restored, Size, Status);
      end;
      Assert (Status = Ok and then Restored = Plain, "general compressed frame");
      --  Alternate tree, chain and head-only searches without preparing
      --  a new workspace. Each frame must start with an empty index.
      declare
         Strategies : constant array (1 .. 8) of Zstd_Strategy :=
           [Zstd_Binary_Tree, Zstd_Double_Fast, Zstd_Greedy, Zstd_Fast,
            Zstd_Optimal, Zstd_Lazy, Zstd_Double_Fast, Zstd_Fast];
      begin
         for Strategy of Strategies loop
            declare
               Opt : constant Zstd_Options := (Strategy => Strategy, others => <>);
               Fresh : constant Byte_Array := Zstd_Compress (Plain, Status, Options => Opt);
            begin
               Assert (Status = Ok, "fresh encoder " & Strategy'Image);
               Zstd_Compress_Into (Space, Plain, Packed, Count, Status, Options => Opt);
               Assert (Status = Ok, "reused encoder " & Strategy'Image);
               Assert_Same (Packed (Packed'First .. Packed'First + Count - 1), Fresh,
                            "workspace strategy switch " & Strategy'Image);
            end;
         end loop;
      end;
      --  Roll back only message-dependent links. Alternate prefix
      --  widths, strategies and equal-sized raw dictionaries.
      declare
         Opt : Zstd_Options;
         Levels : constant array (1 .. 11) of Zstd_Level := [6, 6, 10, 5, 6, 3, 10, 22, 6, 11, 12];
         Message : Byte_Array (0 .. 256);
      begin
         for Pass in 1 .. 2 loop
            Zstd_Add_Dictionary (Opt.Dictionaries, Plain (Plain'First + Pass .. Plain'First + Pass + 4095), Status);
            Assert (Status = Ok, "prepared message dictionary");
            for I in Levels'Range loop
               Message := Plain (Plain'First + 33 * I .. Plain'First + 33 * I + Message'Length - 1);
               Message (0) := (if I in 3 .. 4 then 0 else Byte (I));
               declare
                  Fresh : constant Byte_Array := Zstd_Compress (Message, Status, Levels (I), Options => Opt);
               begin
                  Assert (Status = Ok, "fresh dictionary encode");
                  Zstd_Compress_Into (Space, Message, Packed, Count, Status, Level => Levels (I), Options => Opt);
                  Assert (Status = Ok, "cached dictionary encode");
                  Assert_Same (Packed (2 .. Count + 1), Fresh, "dictionary reuse" & Pass'Image & I'Image);
                  Assert_Same (Zstd_Decompress (Fresh, Status, Options => Opt), Message, "message decode");
                  Assert (Status = Ok, "message status");
               end;
            end loop;
         end loop;
      end;
      Zstd_Release (Space);
   end Test_Workspace;

   procedure Test_Parallel (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Plain : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (530_000);
      Status : Status_Code;
      Info : Zstd_Frame_Info;
      Encoded : constant Byte_Array := Zstd_Compress (Plain, Status, Workers => 3,
                                                     Options => (Single_Frame => True, others => <>));

      procedure Reject (Opt : Zstd_Options) is
         Data : constant Byte_Array := Zstd_Decompress (Encoded & Encoded, Status, Workers => 2, Options => Opt);
      begin
         Assert (Data'Length = 0 and then Status = Cancelled, "aggregate budget " & Status'Image);
      end Reject;
   begin
      Assert (Status = Ok and then Encoded'Length <= Zstd_Compress_Bound (Plain'Length, 3, Single_Frame => True),
              "single frame compression");
      Zstd_Inspect (Encoded, Info, Status);
      Assert (Status = Ok and then Info.Has_Checksum and then Info.Frame_Size = Encoded'Length
              and then Info.Block_Count >= 3, "one parallel frame");
      Assert_Same (Zstd_Decompress (Encoded, Status), Plain, "single frame");
      Assert (Status = Ok, "decode status");
      Assert_Same (Zstd_Decompress (Encoded & Encoded, Status, Workers => 2), Plain & Plain, "parallel decode");
      Assert (Status = Ok, "decode status");
      Reject ((Max_Frames => 1, others => <>));
      Reject ((Max_Blocks => Info.Block_Count, others => <>));
      Reject ((Max_CPU_Time => Duration'Small, Cancel => Zlib.Wait_For_CPU_Tick'Access, others => <>));
   end Test_Parallel;

   procedure Test_Match_Prefixes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      --  Duplicate a different prefix at every alignment, including the
      --  ends of 8-, 16- and 64-byte comparisons. Flip just one bit so
      --  that treating leading zero bits as whole bytes is observable.
      Width : constant := 161;
      Prefixes : constant := 153;
      --  An odd stride puts successive pairs at different byte alignments.
      Stride : constant := 2 * Width + 1;
      Plain : Byte_Array (1 .. Stride * Prefixes);
      Seed : Interfaces.Unsigned_32 := 39;
      Status : Status_Code;
   begin
      for N in 0 .. Prefixes - 1 loop
         declare
            Start : constant Positive := 1 + Stride * N;
            Copy : constant Positive := Start + Width;
         begin
            for I in Start .. Copy - 1 loop
               Seed := Seed * 1_664_525 + 1_013_904_223;
               Plain (I) := Byte (Interfaces.Shift_Right (Seed, 24));
            end loop;
            Plain (Copy .. Copy + Width - 1) := Plain (Start .. Copy - 1);
            Plain (Copy + N) := Plain (Copy + N) xor 2 ** (N mod 8);
            Plain (Copy + Width) := Byte (N);
         end;
      end loop;
      for Strategy in Zstd_Fast .. Zstd_Optimal loop
         declare
            Opt : Zstd_Options := (Strategy => Strategy, Use_SIMD => False, others => <>);
            Reference : constant Byte_Array := Zstd_Compress (Plain, Status, Options => Opt);
         begin
            Assert (Status = Ok, "scalar prefix compression");
            Opt.Use_SIMD := True;
            Assert_Same (Zstd_Compress (Plain, Status, Options => Opt), Reference, "prefix " & Strategy'Image);
            Assert (Status = Ok, "optimized prefix compression");
            Assert_Same (Zstd_Decompress (Reference, Status), Plain, "prefix round trip");
            Assert (Status = Ok, "prefix decoding");
         end;
      end loop;
   end Test_Match_Prefixes;

   procedure Test_Tree_Order (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  An odd stride varies alignment. Keep the three hash bytes fixed
      --  and make later bytes sort in the opposite order to the first
      --  differing byte. The second block rebuilds the history tree.
      Plain : Byte_Array (1 .. 17 * 9_000) := [others => 128];
      Status : Status_Code;
   begin
      for I in 0 .. 8_999 loop
         declare
            Start : constant Positive := 1 + I * 17;
            Pivot : constant Positive := Start + 3 + I mod 13;
            Value : constant Byte := Byte ((I * 71) mod 256);
         begin
            Plain (Pivot) := Value;
            Plain (Pivot + 1 .. Start + 16) := [others => not Value];
         end;
      end loop;
      for Strategy in Zstd_Binary_Tree .. Zstd_Optimal loop
         declare
            Opt : Zstd_Options := (Strategy => Strategy, Use_SIMD => False, others => <>);
            Reference : constant Byte_Array := Zstd_Compress (Plain, Status, Level => 10, Options => Opt);
         begin
            Assert (Status = Ok, "scalar tree compression");
            Opt.Use_SIMD := True;
            Assert_Same (Zstd_Compress (Plain, Status, Level => 10, Options => Opt), Reference,
                         "tree order " & Strategy'Image);
            Assert (Status = Ok, "optimized tree compression");
            Assert_Same (Zstd_Decompress (Reference, Status), Plain, "tree order round trip");
            Assert (Status = Ok, "tree order decoding");
         end;
      end loop;
   end Test_Tree_Order;

   procedure Test_Search_Tails (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      --  Repeated dictionary prefixes give each search several candidates.
      --  The last two dictionary positions need bytes from the new input
      --  before a three-byte hash can be formed.
      Dict : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (129);
      Status : Status_Code;
   begin
      for Strategy in Zstd_Fast .. Zstd_Optimal loop
         for Length in 1 .. 17 loop
            declare
               Plain : Byte_Array renames Dict (Dict'First .. Dict'First + Length - 1);
               Opt : Zstd_Options := (Strategy => Strategy, Use_SIMD => False, others => <>);
               Reference : constant Byte_Array := Zstd_Compress (Plain, Status, Dictionary => Dict, Options => Opt);
            begin
               Assert (Status = Ok, "scalar dictionary tail");
               Opt.Use_SIMD := True;
               Assert_Same (Zstd_Compress (Plain, Status, Dictionary => Dict, Options => Opt), Reference,
                            "search tail " & Strategy'Image & Length'Image);
               Assert (Status = Ok, "optimized dictionary tail");
               Assert_Same (Zstd_Decompress (Reference, Status, Dictionary => Dict), Plain, "dictionary tail");
               Assert (Status = Ok, "dictionary tail decoding");
            end;
         end loop;
      end loop;
      --  Adjacent repeated prefixes collide in the same four-key batch.
      --  Vary the scalar tail for both four- and five-byte local keys.
      declare
         Input : Byte_Array (17 .. 1_043) := [others => 0];
      begin
         for I in Input'Range loop
            if I mod 16 >= 8 then
               Input (I) := Byte (I mod 113);
            end if;
         end loop;
         for Width in 4 .. 5 loop
            if Width = 5 then
               for B of Input loop
                  B := B + 32;
               end loop;
            end if;
            for Level in 5 .. 10 loop
               for Tail in 0 .. 3 loop
                  declare
                     Plain : Byte_Array renames Input (Input'First .. Input'Last - Tail);
                     Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Level);
                     Label : constant String := "chain tail" & Width'Image & Level'Image & Tail'Image;
                  begin
                     Assert (Status = Ok and then Frame'Length < Plain'Length, Label & " encoding");
                     Assert_Same (Zstd_Decompress (Frame, Status), Plain, Label);
                     Assert (Status = Ok, Label & " decoding");
                  end;
               end loop;
            end loop;
         end loop;
      end;
   end Test_Search_Tails;

   procedure Test_Optimal_Costs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      Plain : Byte_Array (1 .. 17_152);
      Seed : Interfaces.Unsigned_32 := 31;
      Cursor : Positive := Plain'First;
      Status : Status_Code;
   begin
      --  Duplicate runs on both sides of the 64-byte truncation and
      --  128-byte search cutoffs. A small alphabet creates competing
      --  shorter matches whose costs depend on the observed frequencies.
      for N in 3 .. 130 loop
         for I in Cursor .. Cursor + N - 1 loop
            Seed := Seed * 1_664_525 + 1_013_904_223;
            Plain (I) := Byte (Interfaces.Shift_Right (Seed, 28));
         end loop;
         Plain (Cursor + N .. Cursor + 2 * N - 1) := Plain (Cursor .. Cursor + N - 1);
         Plain (Cursor + 2 * N) := Byte (N);
         Cursor := Cursor + 2 * N + 1;
      end loop;
      for Fast in Boolean loop
         declare
            Frame : constant Byte_Array := Zstd_Compress
              (Plain, Status, Level => 18, Options => (Window_Log => 20, Use_SIMD => Fast, others => <>));
         begin
            Assert (Status = Ok, "optimal compression");
            --  Captured with per-edge pricing before caching the costs.
            Assert (Frame'Length = 5_108 and then Zlib.Zstd_XXH64.Compute (Frame) = 16#668A_4C09_4029_2589#,
                    "optimal parse changed");
            Assert_Same (Zstd_Decompress (Frame, Status), Plain, "optimal cost round trip");
            Assert (Status = Ok, "optimal decoding");
         end;
      end loop;
      --  A second pass uses the selected path to price literal runs,
      --  repeat offsets and matches across the same length boundaries.
      for Level in 19 .. 22 loop
         declare
            Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Level);
         begin
            Assert (Status = Ok and then Frame'Length < Plain'Length / 2, "refined parse" & Level'Image);
            Assert_Same (Zstd_Decompress (Frame, Status), Plain, "refined parse round trip");
            Assert (Status = Ok, "refined parse decode");
            Assert_Same (Zstd_Compress (Plain, Status, Level, Options => (Use_SIMD => False, others => <>)),
                         Frame, "refined scalar parity");
            Assert (Status = Ok, "refined scalar status");
         end;
      end loop;
   end Test_Optimal_Costs;

   function Keep_Searching return Boolean is (False);

   procedure Test_Lazy_Lookahead (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Plain : constant Byte_Array := [for I in 1 .. 128 => Byte (I)];
      Dict : Byte_Array (1 .. 304) := [others => 0];
      Next : Positive := 1;
      Opt : Zstd_Options := (Strategy => Zstd_Lazy, Use_SIMD => False, others => <>);
      Status : Status_Code;
   begin
      --  Successive dictionary matches have lengths 3, 5, ... 33.
      --  Each one wins the lazy comparison until position 16.
      for I in 1 .. 16 loop
         Dict (Next .. Next + 2 * I) := Plain (I .. 3 * I);
         Next := Next + 2 * I + 2;
      end loop;
      declare
         Reference : constant Byte_Array := Zstd_Compress (Plain, Status, Dictionary => Dict, Options => Opt);
      begin
         --  The frame header and checksum can outweigh the match savings.
         --  Check the block type so a raw fallback cannot mask a difference.
         Assert (Status = Ok and then Reference'Length > 10
                 and then (Reference (Reference'First + 10) and 6) = 4, "lazy compressed block");
         Opt.Use_SIMD := True;
         Assert_Same (Zstd_Compress (Plain, Status, Dictionary => Dict, Options => Opt), Reference,
                      "consecutive lazy lookaheads");
         Assert (Status = Ok, "preindexed lookahead");
         Opt.Cancel := Keep_Searching'Access;
         Assert_Same (Zstd_Compress (Plain, Status, Dictionary => Dict, Options => Opt), Reference,
                      "lookahead with cancellation polling");
         Assert (Status = Ok, "incremental chain insertion");
         Assert_Same (Zstd_Decompress (Reference, Status, Dictionary => Dict), Plain, "lazy lookahead");
         Assert (Status = Ok, "lazy decompression");
      end;

      --  End a match at every byte around the first two word boundaries.
      --  A zero in the first phrase selects the binary chain. The second
      --  phrase breaks the repetition just before the final match.
      declare
         Input : Byte_Array (41 .. 186);
      begin
         for Binary in Boolean loop
            Input (41 .. 104) := Plain (1 .. 64);
            if Binary then
               Input (41) := 0;
            end if;
            Input (105 .. 167) := Input (41 .. 103);
            Input (168) := 255;
            Input (169 .. 186) := Input (57 .. 74);
            for Level in 6 .. 12 loop
               for Last in 175 .. 186 loop
                  declare
                     Part : Byte_Array renames Input (41 .. Last);
                     Frame : constant Byte_Array :=
                       Zstd_Compress (Part, Status, Level, Options => (Window_Log => 22, others => <>));
                  begin
                     Assert (Status = Ok and then Frame'Length < Part'Length, "lazy tail encode");
                     Assert_Same (Zstd_Decompress (Frame, Status), Part, "lazy tail" & Level'Image & Last'Image);
                     Assert (Status = Ok, "lazy tail decode");
                  end;
               end loop;
            end loop;
         end loop;
      end;
   end Test_Lazy_Lookahead;

   procedure Test_Fast_Levels (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      Plain : Byte_Array (1 .. 32_768);
      Seed : Interfaces.Unsigned_32 := 43;
      Status : Status_Code;

      procedure Check (Level : Zstd_Level; Strategy : Zstd_Strategy) is
         Opt : constant Zstd_Options := (Strategy => Strategy, Use_SIMD => False, others => <>);
         Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Level, Options => Opt);
      begin
         Assert (Status = Ok, "explicit strategy" & Level'Image);
         Assert_Same (Zstd_Compress (Plain, Status, Level), Frame, "automatic strategy" & Level'Image);
         Assert (Status = Ok, "automatic encode" & Level'Image);
         Assert_Same (Zstd_Decompress (Frame, Status), Plain, "fast level" & Level'Image);
         Assert (Status = Ok, "fast decode" & Level'Image);
         if Level >= 0 then
            Assert (Frame'Length < 20_000, "recover matches after skipped positions" & Level'Image);
         end if;
      end Check;
   begin
      --  An incompressible run increases the stride. Its copy is shifted
      --  by one byte so the searches must recover a misaligned match.
      for I in 1 .. 16_385 loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         Plain (I) := Byte (Interfaces.Shift_Right (Seed, 24));
      end loop;
      Plain (16_386 .. Plain'Last) := Plain (1 .. 16_383);
      Check (Zstd_Level'First, Zstd_Fast);
      Check (-3, Zstd_Fast);
      Check (0, Zstd_Double_Fast);
      Check (1, Zstd_Fast);
      Check (2, Zstd_Fast);
      Check (3, Zstd_Double_Fast);
      Check (4, Zstd_Double_Fast);
      Check (5, Zstd_Greedy);
      Check (6, Zstd_Lazy);

      --  An entropy change inside a literal-only block must preserve
      --  the last-block flag and avoid charging two raw block headers.
      for Left in Boolean loop
         for I in Plain'Range loop
            Seed := Seed * 1_664_525 + 1_013_904_223;
            Plain (I) := Byte (Interfaces.Shift_Right (Seed, (if (I <= 16_384) = Left then 28 else 24)));
         end loop;
         declare
            Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Zstd_Level'First);
         begin
            Assert (Status = Ok and then Frame'Length < 25_000, "mixed literal compression");
            Assert_Same (Zstd_Decompress (Frame, Status), Plain, "mixed literal halves");
            Assert (Status = Ok, "mixed literal decode");
         end;
      end loop;
   end Test_Fast_Levels;

   procedure Test_Group_Writes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Bits renames Zlib.Zstd_Bits;
      use Interfaces;
      Single, Grouped : Bits.Backward_Writer (4_096);
      A, B : Natural;
      Pattern : Unsigned_64 := 16#91B0_88E2_DEAD_17FA#;
   begin
      Bits.Reset (Single);
      Bits.Reset (Grouped);
      for Alignment in 0 .. 7 loop
         for Width in 0 .. 56 loop
            declare
               Value : constant Unsigned_64 := Pattern and (Shift_Left (Unsigned_64'(1), Width) - 1);
            begin
               Bits.Write_Group (Grouped, Value, Width);
               Bits.Write (Single, Unsigned_32 (Value and 16#FFFF_FFFF#), Natural'Min (32, Width));
               if Width > 32 then
                  Bits.Write (Single, Unsigned_32 (Shift_Right (Value, 32)), Width - 32);
               end if;
               Pattern := Rotate_Left (Pattern, 7);
            end;
         end loop;
         --  Each pass adds four bits modulo eight. Add one more to
         --  cover all eight starting alignments over the eight passes.
         Bits.Write_Group (Grouped, 1, 1);
         Bits.Write (Single, 1, 1);
      end loop;
      Bits.Finish (Single, A);
      Bits.Finish (Grouped, B);
      Assert (A = B, "group size");
      for I in 1 .. A loop
         Assert (Bits.Octet (Single, I) = Bits.Octet (Grouped, I), "group byte" & I'Image);
      end loop;
   end Test_Group_Writes;

   procedure Test_History_Compaction (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Space : Zstd_Workspace;
      Size : constant := 131_072;
      Plain : Byte_Array (0 .. 5 * Size + 17) := Zlib_Zstd_Fixtures.Pattern_Plain (5 * Size + 18);
      Wire : Byte_Array (1 .. 6 * Size);
      N : Natural;
      Status : Status_Code;
   begin
      --  Mix indexed and repeated blocks across two history moves.
      Plain (Size .. 2 * Size - 1) := [others => 32];
      Zstd_Prepare (Space, Size);
      for Level in 1 .. 5 loop
         declare
            Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Level);
         begin
            Assert (Status = Ok, "direct stream encode");
            Zstd_Compress_Into (Space, Plain, Wire, N, Status, Level => Level);
            Assert (Status = Ok, "fixed workspace encode");
            Assert_Same (Frame, Wire (1 .. N), "history compaction" & Level'Image);
            Assert_Same (Zstd_Decompress (Frame, Status), Plain, "history round trip" & Level'Image);
            Assert (Status = Ok, "history decode");
         end;
      end loop;
   end Test_History_Compaction;

   procedure Test_Chain_History (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      package Encoder renames Zlib.Zstd_Encoder;
      Size : constant := 131_072;
      Plain : Byte_Array (1 .. Size);
      Run : constant Byte_Array (1 .. Size) := [others => 42];
      Seed : Interfaces.Unsigned_32 := 59;

      procedure Check (Strategy : Zstd_Strategy; Log : Positive) is
         Scalar, Fast : Encoder.State;
         Opt : Zstd_Options := (Strategy => Strategy, Window_Log => Log, Use_SIMD => False, others => <>);
         Status : Status_Code;

         procedure Send (Data : Byte_Array; Flush : Flush_Mode := No_Flush) is
            Expected : constant Byte_Array := Encoder.Encode_Block (Scalar, Data, Flush, Status);
         begin
            Assert (Status = Ok, "scalar block encoding");
            Assert_Same (Encoder.Encode_Block (Fast, Data, Flush, Status), Expected,
                         "chain reuse " & Strategy'Image & Log'Image & Flush'Image);
            Assert (Status = Ok, "optimized block encoding");
         end Send;
      begin
         Encoder.Initialize (Scalar, 3, [], Status, Opt);
         Assert (Status = Ok, "scalar chain initialization");
         Opt.Use_SIMD := True;
         Encoder.Initialize (Fast, 3, [], Status, Opt);
         Assert (Status = Ok, "optimized chain initialization");
         --  Force actual index reuse. Identical blocks take the
         --  full-block match shortcut and skip insertion entirely.
         for Pass in 1 .. 4 loop
            Plain (Pass * 257) := Plain (Pass * 257) xor 1;
            Send (Plain);
         end loop;
         Send (Run);
         Send (Plain);
         Send (Plain, Full_Flush);
         Send (Plain);
         Send (Plain (1 .. 137), Sync_Flush);
         Send (Plain);
         Send (Plain (1 .. 1), Finish);
      end Check;
   begin
      for B of Plain loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         B := Byte (Interfaces.Shift_Right (Seed, 27));
      end loop;
      for Strategy in Zstd_Fast .. Zstd_Optimal loop
         Check (Strategy, 17);
         Check (Strategy, 19);
      end loop;
   end Test_Chain_History;

   procedure Test_Frame_Batches (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Status, First_Status : Status_Code;
      Plain : constant Byte_Array := Zlib_Zstd_Fixtures.Pattern_Plain (270_000);
      A : constant Byte_Array := Zstd_Compress (Plain, First_Status, 6);
      B : constant Byte_Array := Zstd_Compress (Plain (Plain'First .. Plain'First + 515), Status, 10);
      Wire : Byte_Array := A & B & B & A & B;
      Cursor, Seen : Natural := 0;
      Stop : Boolean := False;

      procedure Feed (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Wire'Length - Cursor);
         Bytes (Bytes'First .. Bytes'First + Count - 1) :=
           Wire (Wire'First + Cursor .. Wire'First + Cursor + Count - 1);
         Cursor := Cursor + Count;
      end Feed;

      procedure Check (Bytes : Byte_Array; Continue : in out Boolean) is
      begin
         Assert (Bytes'Length in 1 .. 131_072, "batch delivery size");
         for Item of Bytes loop
            declare
               Pos : constant Natural :=
                 (if Seen < Plain'Length then Seen
                  elsif Seen < Plain'Length + 1_032 then (Seen - Plain'Length) mod 516
                  else (Seen - Plain'Length - 1_032) mod Plain'Length);
            begin
               Assert (Item = Plain (Plain'First + Pos), "batch order");
            end;
            Seen := Seen + 1;
         end loop;
         Continue := not Stop;
      end Check;

      procedure Run (Workers : Zstd_Workers := 2; Budget : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last) is
      begin
         Cursor := 0;
         Seen := 0;
         Zstd_Decompress_Stream
           (Feed'Access, Check'Access,
            Options => (Stream_Workers => Workers, Max_Memory_Bytes => Budget, others => <>));
      end Run;
   begin
      Assert (First_Status = Ok and then Status = Ok, "batch frames");
      Run;
      Assert (Seen = 2 * Plain'Length + 3 * 516, "worker reuse and final partial batch");
      Run (4);
      Assert (Seen = 2 * Plain'Length + 3 * 516, "pipelined batch and final partial batch");
      Run (16);
      Assert (Seen = 2 * Plain'Length + 3 * 516, "full worker allowance");
      Run (16, 1_024_000_000);
      Assert (Seen = 2 * Plain'Length + 3 * 516, "partial worker allowance");
      --  Supply a complete frame followed by a partial skippable frame.
      --  Failure on the next read must release already dispatched workers.
      declare
         Read_Failed : exception;
         Skip : constant Byte_Array := [16#50#, 16#2A#, 16#4D#, 16#18#, 0, 0, 16, 0];
         procedure Fail_After_Frame (Bytes : out Byte_Array; Count : out Natural) is
            N : Natural;
         begin
            if Cursor >= A'Length then
               raise Read_Failed;
            end if;
            Count := Bytes'Length;
            N := Natural'Min (Count, A'Length - Cursor);
            Bytes := [others => 0];
            Bytes (Bytes'First .. Bytes'First + N - 1) := A (A'First + Cursor .. A'First + Cursor + N - 1);
            Cursor := Cursor + N;
            if Count > N then
               for J in 1 .. Natural'Min (Count - N, Skip'Length) loop
                  Bytes (Bytes'First + N + J - 1) := Skip (Skip'First + J - 1);
               end loop;
            end if;
         end Fail_After_Frame;
      begin
         Cursor := 0;
         Seen := 0;
         Zstd_Decompress_Stream (Fail_After_Frame'Access, Check'Access, Options => (Stream_Workers => 4, others => <>));
         Assert (False, "read exception lost");
      exception
         when Read_Failed => Assert (Seen = 0, "delivered incomplete batch after read failure");
      end;
      Stop := True;
      Run;
      Assert (Seen in 1 .. 131_072, "stop after one callback");
      Stop := False;
      declare
         Last : constant Natural := Wire'First + A'Length + B'Length - 1;
      begin
         Wire (Last) := Wire (Last) xor 1;
         Run (4);
         Assert (False, "bad checksum in second frame");
      exception
         when Zlib_Error =>
            Assert (Seen = 0, "no delivery from failed batch");
      end;
   end Test_Frame_Batches;

   procedure Test_Sequence_Runs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      Plain : Byte_Array (1 .. 4 * 131_072 + 97) := [others => 0];
      Seed : Interfaces.Unsigned_32 := 109;
      Status : Status_Code;
      Scalar : constant Zstd_Options := (Use_SIMD => False, others => <>);
   begin
      --  Short matches, long literal sections, ring wrap and an odd tail.
      for I in Plain'Range loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         if I > 130_000 and then I mod 101 < 49 then
            Plain (I) := Plain (I - 129_887);
         elsif I > 65 and then I mod 37 < 19 then
            Plain (I) := Plain (I - 1 - (I / 37) mod 64);
         else
            Plain (I) := Byte (Interfaces.Shift_Right (Seed, 26));
         end if;
      end loop;
      for Level in 6 .. 12 loop
         declare
            Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Level);
            Explicit : constant Zstd_Options := (Strategy => Zstd_Lazy, others => <>);
         begin
            Assert (Status = Ok and then Frame'Length < Plain'Length / 2, "lazy search" & Level'Image);
            Assert_Same (Zstd_Compress (Plain, Status, Level, Options => Explicit), Frame, "automatic lazy");
            Assert (Status = Ok, "explicit lazy encoding");
            Assert_Same (Zstd_Decompress (Frame, Status), Plain, "linear history" & Level'Image);
            Assert (Status = Ok, "fast decode");
            Assert_Same (Zstd_Decompress (Frame, Status, Options => Scalar), Plain, "scalar decode");
            Assert (Status = Ok, "scalar status");
         end;
      end loop;
      declare
         Input : Byte_Array renames Plain (1 .. 32_768);
         Frame : Byte_Array := Zstd_Compress (Input, Status, 7);
         Reference : Status_Code;
      begin
         Assert (Status = Ok, "mutation source");
         for I in 1 .. 96 loop
            declare
               J : constant Natural := Frame'First + I * (Frame'Length / 97);
            begin
               Frame (J) := Frame (J) xor 2 ** (I mod 8);
               declare
                  Expected : constant Byte_Array := Zstd_Decompress (Frame, Reference, Input'Length, Options => Scalar);
                  Actual : constant Byte_Array := Zstd_Decompress (Frame, Status, Input'Length);
               begin
                  Assert (Status = Reference and then Actual = Expected, "corrupt sequence" & I'Image);
               end;
               Frame (J) := Frame (J) xor 2 ** (I mod 8);
            end;
         end loop;
      end;
      --  Interleave short matches with copies on both sides of the
      --  64-byte fast copy limit and the 14-bit baseline limit.
      declare
         Input : Byte_Array renames Plain (1 .. 131_072);
         Lengths : constant array (1 .. 6) of Positive := [63, 64, 65, 127, 16_383, 16_385];
         Start : Positive := 65_537;
      begin
         for Distance in 1 .. 7 loop
            for Length in 8 .. 64 loop
               for I in Start .. Start + Length - 1 loop
                  Input (I) := Input (I - Distance);
               end loop;
               Start := Start + Length + 13;
            end loop;
         end loop;
         for Length of Lengths loop
            Input (Start .. Start + Length - 1) := Input (Start - 60_000 .. Start - 60_000 + Length - 1);
            Input (Start + Length) := Input (Start + Length - 60_000) xor 1;
            Start := Start + Length + 71;
         end loop;
         declare
            Frame : constant Byte_Array := Zstd_Compress (Input, Status, 9);
         begin
            Assert (Status = Ok, "mixed sequence lengths");
            Assert_Same (Zstd_Decompress (Frame, Status), Input, "direct and scalar copy transitions");
            Assert (Status = Ok, "mixed length status");
            Assert_Same (Zstd_Decompress (Frame, Status, Options => Scalar), Input, "scalar mixed lengths");
            Assert (Status = Ok, "scalar mixed length status");
         end;
      end;
   end Test_Sequence_Runs;

   procedure Test_Block_Transitions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      Size : constant := 131_072;
      Plain : Byte_Array (1 .. 5 * Size);
      Seed : Interfaces.Unsigned_32 := 71;
      Status : Status_Code;
      Levels : constant array (1 .. 5) of Zstd_Level := [3, 6, 10, 15, 22];
   begin
      --  Switch between raw, shifted copies, RLE, an exact short period
      --  and a partial period that diverges in the middle of the block.
      for I in 1 .. Size loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         Plain (I) := Byte (Interfaces.Shift_Right (Seed, 24));
         Plain (3 * Size + I) := Byte (I mod 113);
      end loop;
      Plain (Size + 1 .. 2 * Size - 1) := Plain (2 .. Size);
      Plain (2 * Size .. 3 * Size) := [others => 7];
      Plain (4 * Size + 1 .. Plain'Last) := Plain (3 * Size + 1 .. 4 * Size);
      Plain (4 * Size + Size / 2) := 255;
      for Level of Levels loop
         declare
            Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Level);
         begin
            Assert (Status = Ok and then Frame'Length < Size + 4096, "shifted history" & Level'Image);
            Assert_Same (Zstd_Decompress (Frame, Status), Plain, "block transitions" & Level'Image);
            Assert (Status = Ok, "grouped sequence decoding");
            Assert_Same (Zstd_Decompress (Frame, Status, Options => (Use_SIMD => False, others => <>)),
                         Plain, "scalar block transitions" & Level'Image);
            Assert (Status = Ok, "scalar sequence decoding");
         end;
      end loop;
      --  An exact window copy can be lost when newer hash entries
      --  displace the oldest positions before the next block starts.
      for I in Size + 1 .. 2 * Size loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         Plain (I) := Byte (Interfaces.Shift_Right (Seed, 24));
      end loop;
      Plain (2 * Size + 1 .. 4 * Size) := Plain (1 .. 2 * Size);
      declare
         Input : Byte_Array renames Plain (1 .. 4 * Size);
         Frame : constant Byte_Array := Zstd_Compress (Input, Status, Options => (Window_Log => 18, others => <>));
      begin
         Assert (Status = Ok and then Frame'Length < 2 * Size + 256, "exact window copy");
         Assert_Same (Zstd_Decompress (Frame, Status), Input, "full block match length");
         Assert (Status = Ok, "window copy decode");
      end;
   end Test_Block_Transitions;

   procedure Test_Distant (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      Plain : Byte_Array (1 .. 393_216);
      Seed : Interfaces.Unsigned_32 := 27;
      Status : Status_Code;
   begin
      for I in 1 .. 196_608 loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         Plain (I) := Byte (Interfaces.Shift_Right (Seed, 24));
         Plain (I + 196_608) := Plain (I);
      end loop;
      declare
         Encoded : constant Byte_Array := Zstd_Compress (Plain, Status, Options => (Window_Log => 19, others => <>));
      begin
         Assert (Status = Ok and then Encoded'Length < 210_000, "distant search" & Encoded'Length'Image);
         Assert_Same (Zstd_Decompress (Encoded, Status), Plain, "distant matches");
         Assert (Status = Ok, "decode status");
      end;
      --  Recent records shadow the start of older records. Permute the
      --  originals in block three so each needs its own distant match.
      declare
         Size : constant := 131_072;
         State : Interfaces.Unsigned_32 := 91;
         Opt : constant Zstd_Options := (Window_Log => 22, others => <>);
      begin
         for B of Plain (1 .. 2 * Size) loop
            State := State * 1_664_525 + 1_013_904_223;
            B := Byte (64 + Interfaces.Shift_Right (State, 26));
         end loop;
         for I in 0 .. 1_023 loop
            declare
               Pos : constant Positive := 128 * I + 1;
               Old : constant Positive := 128 * ((I * 307) mod 1_024) + 1;
            begin
               Plain (Size + Pos .. Size + Pos + 31) := Plain (Pos .. Pos + 31);
               Plain (2 * Size + Pos .. 2 * Size + Pos + 127) := Plain (Old .. Old + 127);
            end;
         end loop;
         for Level in 10 .. 12 loop
            declare
               Prefix_Status : Status_Code;
               Prefix : constant Byte_Array :=
                 Zstd_Compress (Plain (1 .. 2 * Size), Prefix_Status, Level, Options => Opt);
               Frame : constant Byte_Array := Zstd_Compress (Plain, Status, Level, Options => Opt);
            begin
               Assert (Prefix_Status = Ok and then Status = Ok, "shared prefix encode");
               Assert (Frame'Length < Prefix'Length + 3_850, "shadowed matches" & Level'Image);
               Assert_Same (Zstd_Decompress (Frame, Status), Plain, "shared prefix round trip");
               Assert (Status = Ok, "shared prefix decode");
            end;
         end loop;
         --  A block of long matches selects the wider sampling interval
         --  when block one moves into distant history. Copy one phrase
         --  at each alignment, with literals before every phrase.
         for I in 1 .. Size loop
            Plain (Size + I) := Plain (1 + I mod 1_021);
         end loop;
         for J in 0 .. 7 loop
            declare
               Source : constant Positive := 1 + J * 16_384 + J;
               Target : constant Positive := 2 * Size + 1 + J * 16_384;
            begin
               Plain (Target .. Target + 31) := [for I in 1 .. 32 => Byte (128 + (J * 37 + I * (J + 1)) mod 128)];
               Plain (Target + 32 .. Target + 16_383) := Plain (Source .. Source + 16_351);
            end;
         end loop;
         declare
            Frame : constant Byte_Array := Zstd_Compress (Plain, Status, 5, Options => Opt);
         begin
            Assert (Status = Ok and then Frame'Length < 110_000, "long-match history alignments");
            Assert_Same (Zstd_Decompress (Frame, Status), Plain, "long-match history round trip");
            Assert (Status = Ok, "long-match history decode");
         end;
         --  A repetitive first block selects rows. Vary match lengths
         --  across the skip threshold, then reuse the suffix of a long
         --  match. Repeated keys wrap the sixteen-slot tag rows.
         for I in 1_025 .. Size loop
            Plain (I) := Plain (I - 1_024);
         end loop;
         declare
            Pos : Positive := Size + 1;
            Run : Positive := 383;
         begin
            while Pos + Run <= 2 * Size loop
               Plain (Pos .. Pos + Run - 1) := Plain (1 .. Run);
               Plain (Pos + Run) := Byte (128 + Pos mod 128);
               Pos := Pos + Run + 1;
               Run := (if Run = 385 then 383 else Run + 1);
            end loop;
            Plain (Pos .. 2 * Size) := Plain (1 .. 2 * Size - Pos + 1);
         end;
         Plain (2 * Size + 1 .. 3 * Size) := Plain (386 .. Size + 385);
         for Level in 10 .. 12 loop
            declare
               Settings : Zstd_Options := (Window_Log => 22, Use_SIMD => False, others => <>);
               Scalar : constant Byte_Array := Zstd_Compress (Plain, Status, Level, Options => Settings);
            begin
               Assert (Status = Ok and then Scalar'Length < 16_384, "scalar row search" & Level'Image);
               Settings.Use_SIMD := True;
               Assert_Same (Zstd_Compress (Plain, Status, Level, Options => Settings), Scalar,
                            "row tag mask" & Level'Image);
               Assert (Status = Ok, "vector row search");
               Assert_Same (Zstd_Decompress (Scalar, Status), Plain, "row search round trip");
               Assert (Status = Ok, "row search decode");
            end;
         end loop;
         --  Each record has the same six-byte prefix and a distinct
         --  two-byte suffix. An eight-byte lookup misses the prefix.
         for J in 0 .. Size / 8 - 1 loop
            declare
               Pos : constant Positive := Size + 1 + 8 * J;
            begin
               Plain (Pos .. Pos + 7) := [33, 34, 35, 36, 37, 38, Byte (128 + J mod 128), Byte (128 + J / 128)];
            end;
         end loop;
         declare
            Input : Byte_Array renames Plain (1 .. 2 * Size);
            Frame : constant Byte_Array := Zstd_Compress (Input, Status, 10, Options => Opt);
         begin
            Assert (Status = Ok and then Frame'Length < 55_000, "short row matches" & Frame'Length'Image);
            Assert_Same (Zstd_Decompress (Frame, Status), Input, "short row match round trip");
            Assert (Status = Ok, "short row match decode");
         end;
         --  A single changing byte separates runs at the same distance.
         --  End the final record just short of, at and beyond the
         --  eight-byte repeat probe after that literal.
         for J in 0 .. Plain'Length / 24 - 1 loop
            declare
               Pos : constant Positive := 1 + J * 24;
            begin
               State := State * 1_664_525 + 1_013_904_223;
               Plain (Pos) := Byte (128 + Interfaces.Shift_Right (State, 25));
               Plain (Pos + 1 .. Pos + 23) := [for I in 1 .. 23 => Byte (32 + I)];
            end;
         end loop;
         for Tail in 7 .. 9 loop
            declare
               Input : Byte_Array renames Plain (1 .. Plain'Last - 23 + Tail);
               Frame : constant Byte_Array := Zstd_Compress (Input, Status, 10, Options => Opt);
            begin
               Assert (Status = Ok and then Frame'Length < 24_000, "repeat after literal" & Frame'Length'Image);
               Assert_Same (Zstd_Decompress (Frame, Status), Input, "repeat after literal" & Tail'Image);
               Assert (Status = Ok, "repeat after literal decode");
            end;
         end loop;
      end;
      --  The final record first finds a six-byte prefix, then a
      --  32-byte prefix. The full copy is beyond the level 10 chain
      --  budget unless the parser searches again at the new mismatch.
      declare
         Input : Byte_Array renames Plain (1 .. 131_072);
         State : Interfaces.Unsigned_32 := 11;
      begin
         for B of Input loop
            State := State * 1_664_525 + 1_013_904_223;
            B := Byte (64 + Interfaces.Shift_Right (State, 26));
         end loop;
         for Group in 0 .. 31 loop
            declare
               Start : constant Positive := 2 + Group * 4_096;
            begin
               for J in 1 .. 61 loop
                  Input (Start + J * 64 .. Start + J * 64 + 31) := Input (Start .. Start + 31);
               end loop;
               Input (Start + 62 * 64 .. Start + 62 * 64 + 5) := Input (Start .. Start + 5);
               Input (Start + 63 * 64 + 2 .. Start + 63 * 64 + 62) := Input (Start .. Start + 60);
            end;
         end loop;
         declare
            Frame : constant Byte_Array :=
              Zstd_Compress (Input, Status, 10, Options => (Window_Log => 22, others => <>));
         begin
            Assert (Status = Ok and then Frame'Length < 51_180, "nested prefix search" & Frame'Length'Image);
            Assert_Same (Zstd_Decompress (Frame, Status), Input, "nested prefix round trip");
            Assert (Status = Ok, "nested prefix decode");
         end;
      end;
      --  Independent six-bit symbols need literal coding. The last
      --  block permutes records from the first and must still find them
      --  after the encoder has skipped several blocks of indexing.
      declare
         Size : constant := 131_072;
         Input : Byte_Array (1 .. 6 * Size);
         Levels : constant array (1 .. 2) of Zstd_Level := [6, 10];
         State : Interfaces.Unsigned_32 := 91;
      begin
         for B of Input (1 .. 5 * Size) loop
            State := State * 1_664_525 + 1_013_904_223;
            B := Byte (Interfaces.Shift_Right (State, 26));
         end loop;
         for I in 0 .. 1_023 loop
            declare
               Source : constant Positive := 1 + 128 * ((I * 307) mod 1_024);
               Target : constant Positive := 1 + 5 * Size + 128 * I;
            begin
               Input (Target .. Target + 127) := Input (Source .. Source + 127);
            end;
         end loop;
         for Level of Levels loop
            declare
               Frame : constant Byte_Array :=
                 Zstd_Compress (Input, Status, Level, Options => (Window_Log => 22, others => <>));
            begin
               Assert (Status = Ok and then Frame'Length < 500_000, "literal prefix history" & Frame'Length'Image);
               Assert_Same (Zstd_Decompress (Frame, Status), Input, "literal prefix round trip");
               Assert (Status = Ok, "literal prefix decode");
            end;
         end loop;
      end;
      --  An odd distance beyond the local chain crosses multiple
      --  window slides. Reuse the same tables with a short window
      --  between two wide-window passes to expose stale positions.
      declare
         Gap : constant := 196_607;
         Input : Byte_Array (1 .. 6 * 131_072 + 73);
         Packed : Byte_Array (0 .. Input'Length + 128);
         Space : Zstd_Workspace;
         Used : Natural;
         Levels : constant array (1 .. 5) of Zstd_Level := [6, 3, 10, 12, 18];
      begin
         for I in 1 .. Gap loop
            Seed := Seed * 1_664_525 + 1_013_904_223;
            Input (I) := Byte (Interfaces.Shift_Right (Seed, 26));
         end loop;
         for I in Gap + 1 .. Input'Last loop
            Input (I) := Input (I - Gap);
            if I mod 997 = 0 then
               Input (I) := Input (I) xor 1;
            end if;
         end loop;
         Zstd_Prepare (Space, 2 ** 18);
         for Level of Levels loop
            Zstd_Compress_Into
              (Space, Input, Packed, Used, Status, Level => Level,
               Options => (Window_Log => (if Level = 3 then 17 else 18), others => <>));
            Assert (Status = Ok, "sliding workspace" & Level'Image);
            if Level /= 3 then
               Assert (Used < 220_000, "distant copies after slides" & Level'Image & Used'Image);
            end if;
            Assert_Same (Zstd_Decompress (Packed (0 .. Used - 1), Status), Input, "sliding decode" & Level'Image);
            Assert (Status = Ok, "sliding decode status");
         end loop;
         Zstd_Release (Space);
      end;
      --  A dense table that overwrites old slots too quickly loses
      --  even long strings near the beginning of a large dictionary.
      declare
         type Buffer is access Byte_Array;
         Dict : constant Buffer := new Byte_Array (1 .. 2 ** 21);
      begin
         for B of Dict.all loop
            Seed := Seed * 1_664_525 + 1_013_904_223;
            B := Byte (Interfaces.Shift_Right (Seed, 26));
         end loop;
         declare
            Input : Byte_Array renames Dict (501 .. 65_536);
            Frame : constant Byte_Array :=
              Zstd_Compress (Input, Status, 10, Dict.all, Options => (Window_Log => 21, others => <>));
         begin
            Assert (Status = Ok and then Frame'Length < 512, "old dictionary prefix" & Frame'Length'Image);
            Assert_Same (Zstd_Decompress (Frame, Status, Dictionary => Dict.all), Input, "large dictionary");
            Assert (Status = Ok, "large dictionary decode");
         end;
         --  After six literals the lazy parser can probe every other
         --  byte. Exercise every alignment of the eight-byte sampling
         --  stride, including copies that start between sampled pairs.
         for Log in 21 .. 26 loop
            for Start in 501 .. (if Log = 22 then 508 else 502) loop
               declare
                  Input : Byte_Array (1 .. 32_778);
                  Opt : constant Zstd_Options := (Window_Log => Log, others => <>);
               begin
                  Input (1 .. 10) := [for I in 1 .. 10 => Byte (128 + I)];
                  Input (11 .. Input'Last) := Dict (Start .. Start + 32_767);
                  declare
                     Level : constant Zstd_Level :=
                       (if Log > 22 and then Start = 502 then 10 else 6 + (Start - 501) mod 3);
                     Frame : constant Byte_Array := Zstd_Compress (Input, Status, Level, Dict.all, Options => Opt);
                  begin
                     Assert (Status = Ok and then Frame'Length < 512, "dictionary alignment" & Start'Image);
                     Assert_Same (Zstd_Decompress (Frame, Status, Dictionary => Dict.all), Input, "aligned copy");
                     Assert (Status = Ok, "aligned copy decode");
                  end;
               end;
            end loop;
         end loop;
         --  Pass the greedy parser's long literal threshold before
         --  an unaligned copy. The zero selects four-byte local keys.
         for Start in 501 .. 508 loop
            declare
               Input : Byte_Array (1 .. 129 + 32_768);
               Opt : constant Zstd_Options := (Window_Log => 22, others => <>);
            begin
               Input (1 .. 128) := [for I in 1 .. 128 => Byte (127 + I)];
               Input (129) := 0;
               Input (130 .. Input'Last) := Dict (Start .. Start + 32_767);
               declare
                  Frame : constant Byte_Array := Zstd_Compress (Input, Status, 5, Dict.all, Options => Opt);
               begin
                  Assert (Status = Ok and then Frame'Length < 512, "greedy dictionary alignment" & Start'Image);
                  Assert_Same (Zstd_Decompress (Frame, Status, Dictionary => Dict.all), Input, "greedy copy");
                  Assert (Status = Ok, "greedy dictionary decode");
               end;
            end;
         end loop;
         --  Removing zero bytes selects the five-byte local keys.
         for B of Dict.all loop
            B := B + 32;
         end loop;
         --  With no zero bytes, lazy search uses twelve-byte distant
         --  keys. Leave one full batch and each possible scalar tail
         --  after the first 32 KiB of distant dictionary history.
         for Log in 21 .. 23 loop
            for Tail in 0 .. 7 loop
               declare
                  Step : constant Positive := (if Log = 23 then 2 else 1);
                  Last : constant Positive := 131_072 + 32_768 + Step * (8 + Tail);
                  History : Byte_Array renames Dict (1 .. Last);
                  Input : Byte_Array renames Dict (32_769 .. 49_152);
                  Frame : constant Byte_Array :=
                    Zstd_Compress (Input, Status, Log - 11, History, Options => (Window_Log => Log, others => <>));
               begin
                  Assert (Status = Ok and then Frame'Length < 64, "extended key batch" & Log'Image & Tail'Image);
                  Assert_Same (Zstd_Decompress (Frame, Status, Dictionary => History), Input, "extended key copy");
                  Assert (Status = Ok, "extended key decode");
               end;
            end loop;
         end loop;
         --  The greedy text index samples every fourth position. After
         --  18 literals its three-byte probes must reach all alignments.
         for Start in 501 .. 504 loop
            declare
               Prefix : constant Byte_Array := [for I in 1 .. 23 => Byte (127 + I)];
               Input : constant Byte_Array := Prefix & Dict (Start .. Start + 32_767);
               Frame : constant Byte_Array :=
                 Zstd_Compress (Input, Status, 5, Dict.all, Options => (Window_Log => 22, others => <>));
            begin
               Assert (Status = Ok and then Frame'Length < 512, "greedy text history" & Start'Image);
               Assert_Same (Zstd_Decompress (Frame, Status, Dictionary => Dict.all), Input, "greedy text copy");
               Assert (Status = Ok, "greedy text decode");
            end;
         end loop;
         --  Raw blocks beyond the first MiB must remain searchable.
         --  Place an unaligned copy three blocks after its source, so the
         --  local chain alone cannot recover it.
         declare
            Size : constant := 131_072;
            Input : Byte_Array renames Dict (1 .. 15 * Size);
         begin
            for B of Input (1 .. 12 * Size) loop
               Seed := Seed * 1_664_525 + 1_013_904_223;
               B := Byte (Interfaces.Shift_Right (Seed, 24));
            end loop;
            Input (12 * Size + 1 .. 13 * Size) := Input (9 * Size + 2 .. 10 * Size + 1);
            --  The final block widens the distant table. Its source
            --  predates the resize and must be indexed again.
            Input (13 * Size + 1 .. 14 * Size) := Input (3 * Size + 4 .. 4 * Size + 3);
            Input (14 * Size + 1 .. 15 * Size) := Input (Size + 6 .. 2 * Size + 5);
            for Log in 22 .. 23 loop
               for Level in 5 .. 9 loop
                  declare
                     Frame : constant Byte_Array :=
                       Zstd_Compress (Input, Status, Level, Options => (Window_Log => Log, others => <>));
                  begin
                     Assert (Status = Ok and then Frame'Length < 12 * Size + 1024,
                             "reuse raw history" & Log'Image & Level'Image);
                     Assert (Zstd_Decompress (Frame, Status) = Input and then Status = Ok, "raw history decode");
                  end;
               end loop;
            end loop;
         end;
      end;
   end Test_Distant;

   procedure Test_Index_Reuse (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      use type Interfaces.Unsigned_32;
      Size : constant := 131_072;
      Plain : Byte_Array (1 .. 3 * Size);
      Packed : Byte_Array (1 .. Plain'Length + 128);
      Space : Zstd_Workspace;
      Options : constant Zstd_Options := (Window_Log => 22, others => <>);
      Levels : constant array (1 .. 10) of Zstd_Level := [10, 10, 6, 7, 10, 8, 9, 10, 10, 6];
      Seed : Interfaces.Unsigned_32 := 91;
      Status : Status_Code;
      Used : Natural;
   begin
      Zstd_Prepare (Space, 2 ** 22);
      --  Switch between the full table and all three compact sizes, then
      --  grow back to the full table in the same reservation.
      --  Permute the first block's records to avoid a whole-block copy.
      for Pass in Levels'Range loop
         for B of Plain (1 .. 2 * Size) loop
            Seed := Seed * 1_664_525 + 1_013_904_223;
            B := Byte (64 + Interfaces.Shift_Right (Seed, 26));
         end loop;
         if Pass mod 2 = 0 then
            Plain (1) := 0;
         end if;
         for I in 0 .. 1_023 loop
            declare
               Source : constant Positive := 128 * ((I * 307) mod 1_024) + 1;
               Target : constant Positive := 2 * Size + 128 * I + 1;
            begin
               Plain (Target .. Target + 127) := Plain (Source .. Source + 127);
            end;
         end loop;
         declare
            Fresh : constant Byte_Array := Zstd_Compress (Plain, Status, Levels (Pass), Options => Options);
         begin
            Assert (Status = Ok, "fresh index" & Pass'Image);
            Zstd_Compress_Into (Space, Plain, Packed, Used, Status, Level => Levels (Pass), Options => Options);
            Assert (Status = Ok, "reused index" & Pass'Image);
            Assert_Same (Packed (1 .. Used), Fresh, "distant index reset" & Pass'Image);
            Assert_Same (Zstd_Decompress (Packed (1 .. Used), Status), Plain, "index reuse round trip");
            Assert (Status = Ok, "index reuse decode");
         end;
      end loop;
      Zstd_Release (Space);
   end Test_Index_Reuse;

   overriding
   procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Test_Group_Writes'Access, "sequence bit groups across byte boundaries");
      Register_Routine (T, Test_History_Compaction'Access, "stream history compaction across repeated blocks");
      Register_Routine (T, Test_Zstd_Controls'Access, "window, memory, header and cancellation");
      Register_Routine (T, Test_Prepared'Access, "prepared dictionary snapshots and ID selection");
      Register_Routine (T, Test_Reserved_Stream'Access, "reserved and parallel callback streams");
      Register_Routine (T, Test_Match_Prefixes'Access, "scalar and vector prefixes at word and lane boundaries");
      Register_Routine (T, Test_Tree_Order'Access, "tree key ordering across block boundaries");
      Register_Routine (T, Test_Search_Tails'Access, "match lookup at dictionary and input boundaries");
      Register_Routine (T, Test_Optimal_Costs'Access, "optimal costs across match-length boundaries");
      Register_Routine (T, Test_Lazy_Lookahead'Access, "successive lazy matches and cancellation polling");
      Register_Routine (T, Test_Fast_Levels'Access, "automatic fast levels and adaptive skipping");
      Register_Routine (T, Test_Chain_History'Access, "hash chains across window slides, runs and flushes");
      Register_Routine (T, Test_Options'Access, "Options encoding and decoding");
      Register_Routine (T, Test_Frame_Batches'Access, "parallel frame buffers and ordered delivery");
      Register_Routine (T, Test_Sequence_Runs'Access, "lazy levels and sequence runs across history slides");
      Register_Routine (T, Test_Block_Transitions'Access, "raw, periodic and shifted history transitions");
      Register_Routine (T, Test_Distant'Access, "Distant encoding and decoding");
      Register_Routine (T, Test_Index_Reuse'Access, "reuse across compact and full distant indexes");
      Register_Routine (T, Test_Workspace'Access, "Workspace encoding and decoding");
      Register_Routine (T, Test_Parallel'Access, "Parallel encoding and decoding");
      Register_Routine (T, Test_Zstd_Filter'Access, "resumable filters and explicit flush");
      Register_Routine (T, Test_Zstd_Dictionaries'Access, "trained and raw dictionaries");
      Register_Routine (T, Test_Zstd_Bounds'Access, "high array bounds and worker budgets");
      Register_Routine (T, Test_Zstd_Resources'Access, "caller history, background jobs and training scores");
      Register_Routine (T, Test_Zstd_Seekable'Access, "parallel seekable frames and validating range reads");
      Register_Routine (T, Test_Zstd_Limits'Access, "output budgets and cross-block compression");
      Register_Routine (T, Test_Streaming'Access, "incremental compression and one-byte decoding");
      Register_Routine (T, Test_Backward_Writer'Access, "backward writer field alignments and exact capacity");
      Register_Routine (T, Test_Backward_Bits'Access, "all backward field widths and end positions");
      Register_Routine (T, Test_Highest_Bit'Access, "highest bit at power-of-two boundaries");
      Register_Routine (T, Test_FSE_Encode_Sequence'Access, "batched FSE transitions against single writes");
      Register_Routine (T, Test_Wide_Sequence'Access, "sequence extras spanning two output words");
      Register_Routine (T, Test_Sequence_Reload'Access, "sequence reload at each bit alignment");
      Register_Routine (T, Test_FSE_Entries'Access, "maximum FSE symbols, widths and states");
      Register_Routine (T, Test_Short_Sequences'Access, "zero extra length bits and literal exhaustion");
      Register_Routine (T, Test_Sequence_Lookahead'Access, "sequence lookahead at all bit alignments");
      Register_Routine (T, Test_Match_Only_Sequences'Access, "match-only sequences and trailing literals");
      Register_Routine (T, Test_Long_History_Matches'Access, "long matches after history wrap");
      Register_Routine (T, Test_Match_Spans'Access, "match crossing dictionary, ring and output");
      Register_Routine (T, Test_Huffman_Reuse'Access, "literal tree replacement and frame reset");
      Register_Routine (T, Test_Huffman_Words'Access, "Huffman word loads, end markers and short tails");
      Register_Routine (T, Test_Match_Boundary'Access, "match length around the 4096-byte copy boundary");
      Register_Routine (T, Test_Short_Match_Copies'Access, "overlapping 16-byte match copies");
      Register_Routine (T, Test_Distant_Sequences'Access, "distant matches across history wrap");
      Register_Routine (T, Test_Stream_History'Access, "bounded cross-block history");
      Register_Routine (T, Test_Stream_Output'Access, "direct and buffered Zstandard output");
      Register_Routine (T, Test_Filter_Fragments'Access, "partial input and short Zstandard drains");
      Register_Routine (T, Test_XXH64'Access,
                        "XXH64 matches the published vectors");
      Register_Routine (T, Test_Stock_Empty'Access,
                        "decodes a stock empty frame");
      Register_Routine (T, Test_Stock_Hello'Access,
                        "decodes a stock zstd frame");
      Register_Routine (T, Test_Stock_Runs'Access,
                        "decodes stock long runs");
      Register_Routine (T, Test_Stock_Noise'Access,
                        "decodes stock incompressible data");
      Register_Routine (T, Test_Stock_Level_1'Access,
                        "decodes a stock level 1 stream");
      Register_Routine (T, Test_Stock_Level_19'Access,
                        "decodes a stock level 19 stream (block splitter)");
      Register_Routine (T, Test_Round_Trips'Access,
                        "round trips through encode and decode");
      Register_Routine (T, Test_Compresses'Access,
                        "actually compresses a repeating pattern");
      Register_Routine (T, Test_Rejects_Bad_Magic'Access,
                        "rejects a corrupt magic");
      Register_Routine (T, Test_Rejects_Truncation'Access,
                        "rejects a truncated stream");
      Register_Routine (T, Test_XXH64_Streaming'Access,
                        "XXH64 fed piecewise matches the one-shot hash");
      Register_Routine (T, Test_Rejects_Oversized_Offset_Codes'Access,
                        "rejects offset codes past what a Natural holds");
      Register_Routine (T, Test_Rejects_Oversized_Skippable_Frames'Access,
                        "rejects skippable frames longer than the input");
      Register_Routine (T, Test_Rejects_Empty_Compressed_Block'Access,
                        "rejects an empty compressed block");
      Register_Routine (T, Test_Frames_Are_Independent'Access,
                        "decodes each frame independently of the one before");
      Register_Routine (T, Test_Multi_Frame_Round_Trip'Access,
                        "decodes concatenated frames, each with its checksum");
   end Register_Tests;

end Zlib_Zstd_Tests;
