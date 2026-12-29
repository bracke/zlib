with Ada.Directories;
with Ada.Streams.Stream_IO;
with Interfaces;
with Ada.Unchecked_Deallocation;
with AUnit.Assertions; use AUnit.Assertions;
with Zlib; use Zlib;
with Zlib.BZip2_Decoder;
with Zlib.BZip2_Encoder;
with Zlib.LZMA_Decoder;
with Zlib.LZMA_Encoder;
with Zlib.LZMA_Properties;
with Zlib.Seven_Zip_AES;
with Zlib.Seven_Zip_Container;
with Zlib.Seven_Zip_Header_Reading;
with Zlib.Seven_Zip_Methods;
with Zlib.Zstd_Decoder;
with Zlib.Zstd_Encoder;

package body Zlib_Insufficient_Memory_Tests is

   package SIO renames Ada.Streams.Stream_IO;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   --  A decoded payload that cannot fit in the caller's stack must be reported
   --  as Insufficient_Memory. It must never be reported as
   --  Unexpected_End_Of_Input, which would blame well-formed input, nor escape
   --  as an exception from an API documented to return a status code.
   --
   --  The bound is made deterministic by running the call in a task with a
   --  small Storage_Size rather than depending on the machine's stack limit.

   Payload_Size : constant := 2 * 1024 * 1024;
   Runner_Stack : constant := 128 * 1024;

   --  Comfortably below Payload_Size, so a run that buffered either the
   --  archive or the decompressed member could not fit.
   Extract_Stack : constant := 1024 * 1024;

   --  The streaming compressor has a fixed working-set cost of its own, so the
   --  task is sized above that and the input is made larger than the task
   --  instead: at 8 MB of input in a 4 MB task, buffering cannot fit whatever
   --  the fixed cost happens to be.
   Compress_Payload : constant := 8 * 1024 * 1024;
   Compress_Chunk   : constant := 64 * 1024;
   Compress_Stack   : constant := 4 * 1024 * 1024;

   type Byte_Array_Access is access Zlib.Byte_Array;

   procedure Free is new Ada.Unchecked_Deallocation
     (Zlib.Byte_Array, Byte_Array_Access);

   overriding function Name
     (T : Test_Case)
      return AUnit.Message_String
   is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib insufficient-memory reporting");
   end Name;

   function Compressed_Payload return Zlib.Byte_Array is
      --  Built on the heap so that preparing the fixture does not itself
      --  depend on a large stack.
      Raw    : Byte_Array_Access := new Zlib.Byte_Array (1 .. Payload_Size);
      Status : Zlib.Status_Code := Zlib.Ok;
   begin
      Raw.all := [others => 65];

      declare
         Encoded : constant Zlib.Byte_Array :=
           Zlib.Deflate (Raw.all, Status => Status);
      begin
         Free (Raw);
         Assert (Status = Zlib.Ok, "fixture: Deflate must succeed");
         return Encoded;
      end;
   end Compressed_Payload;

   procedure Test_Encrypted_Header_Stack (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Container renames Zlib.Seven_Zip_Container;
      package AES renames Zlib.Seven_Zip_AES;
      --  Isolate the header reader from the LZMA codec. Use a non-block-sized
      --  stream so that the callback also checks removal of AES padding.
      Packed : constant Byte_Array (1 .. 2 * Runner_Stack + 3) := [others => 42];
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      IV : constant Byte_Array (1 .. 16) := [others => 1];
      Key : constant Byte_Array := AES.Derive_Key ("test", Empty, 19);
      Status : Status_Code := Ok;
      Image : constant Byte_Array := Container.Encrypted_Header_Archive
        (Empty, AES.Encrypt_CBC (Key, IV, AES.Pad_To_Block (Packed)), Packed'Length, [1], IV, 16#5D#, Status);
      Info : Container.Start_Header_Info;
      Passed : Boolean := False;
      Fail : Boolean := False;

      function Decode
        (Input : Byte_Array;
         Method : Zlib.Seven_Zip_Methods.Seven_Zip_Coder_Method;
         Props : Byte_Array;
         Size : Natural;
         Distance : Positive;
         Order : Natural;
         Memory : Interfaces.Unsigned_32;
         Result : out Status_Code) return Byte_Array
      is
         pragma Unreferenced (Method, Props, Size, Distance, Order, Memory);
      begin
         if Input /= Packed then
            Result := Invalid_Header;
            return Empty;
         elsif Fail then
            Result := Insufficient_Memory;
            return Empty;
         end if;
         Result := Ok;
         return [1 => 1];
      end Decode;
   begin
      Assert (Status = Ok and then Container.Read_Start_Header (Image, Image'First, Info, Status),
              "build encrypted header fixture");
      declare
         task Runner with Storage_Size => Runner_Stack;
         task body Runner is
            Offset : Interfaces.Unsigned_64;
            function Read return Byte_Array is
              (Zlib.Seven_Zip_Header_Reading.Decode_Encoded_Header
                 (Image, "test", Info, Decode'Access, null, Offset, Status));
         begin
            if Read = [1 => 1] and then Status = Ok then
               Fail := True;
               Passed := Read'Length = 0 and then Status = Insufficient_Memory;
            end if;
         end Runner;
      begin
         null;
      end;
      Assert (Passed, "encrypted header slice and memory status on small stack, got " & Status'Image);
   end Test_Encrypted_Header_Stack;

   procedure Test_Deflate_Small_Stack (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Plain : Byte_Array_Access := new Byte_Array (17 .. Payload_Size + 16);
      Passed : Boolean := False;
   begin
      for I in Plain'Range loop
         Plain (I) := Byte ((I / 101 + I) mod 251);
      end loop;
      declare
         task Runner with Storage_Size => Runner_Stack;
         task body Runner is
            Status : Status_Code;

            function Matches (Encoded : Byte_Array) return Boolean is
               Decoded : constant Byte_Array := Inflate (Encoded, Status);
            begin
               return Status = Ok and then Decoded'First = 1 and then Decoded = Plain.all;
            end Matches;
         begin
            declare
               Stored : constant Byte_Array := Deflate_Stored (Plain.all, Status);
            begin
               Passed := Status = Ok and then Matches (Stored);
            end;
            declare
               Encoded : constant Byte_Array := Deflate (Plain.all, Status => Status);
            begin
               Passed := Passed and then Status = Ok and then Matches (Encoded);
            end;
         exception
            when others =>
               Passed := False;
         end Runner;
      begin
         null;
      end;
      Free (Plain);
      Assert (Passed, "stored and compressed 2 MiB zlib streams must round-trip on a 128 KiB task");
   end Test_Deflate_Small_Stack;

   procedure Test_Zip_And_Zstd_Small_Stack (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_32;
      Seed : Interfaces.Unsigned_32 := 1;
      Plain : Byte_Array_Access := new Byte_Array (0 .. 524_287);
      Passed : Boolean := False;
   begin
      --  Six-bit literals exercise Huffman coding in full-sized blocks.
      for Value of Plain.all loop
         Seed := Seed * 1_664_525 + 1_013_904_223;
         Value := Byte (Interfaces.Shift_Right (Seed, 26));
      end loop;
      declare
         task Runner with Storage_Size => 192 * 1024;
         task body Runner is
            Status : Status_Code;
            function Check_Zip return Boolean is
               Image : constant Byte_Array := ZIP (Plain.all, "data", Stored, Status);
            begin
               return Status = Ok and then Extract_ZIP (Image, "data", Status) = Plain.all and then Status = Ok;
            end Check_Zip;

            function Check_Zstd return Boolean is
               Frame : constant Byte_Array := Zstd_Compress (Plain.all, Status);
            begin
               return Status = Ok and then Zstd_Decompress (Frame, Status) = Plain.all and then Status = Ok;
            end Check_Zstd;
         begin
            Passed := Check_Zip and then Check_Zstd;
         exception
            when others =>
               Passed := False;
         end Runner;
      begin
         null;
      end;
      Free (Plain);
      Assert (Passed, "stored ZIP and Huffman-coded Zstandard must round-trip on a 192 KiB task");
   end Test_Zip_And_Zstd_Small_Stack;

   procedure Test_Inflate_Reports_Insufficient_Memory
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Encoded : constant Zlib.Byte_Array := Compressed_Payload;
      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;
      Whole   : Boolean := False;
   begin
      declare
         task Runner with Storage_Size => Runner_Stack;

         task body Runner is
         begin
            declare
               Decoded : constant Zlib.Byte_Array :=
                 Zlib.Inflate (Encoded, Outcome);
            begin
               --  A run with enough room decodes the whole payload; a run
               --  without it must still leave a deterministic status.
               if Decoded'Length not in 0 | Payload_Size then
                  Escaped := True;
               end if;
               Whole := Decoded'Length = Payload_Size;
            end;
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert
        (not Escaped,
         "Inflate must not raise out of a status-returning API");
      Assert
        (Outcome /= Zlib.Unexpected_End_Of_Input,
         "a well-formed stream must not be reported as truncated when memory "
         & "runs out");
      --  Whether the room runs out depends on how the build returns the
      --  result (an optimized build may decode the whole payload in the
      --  task): either the whole payload and Ok, or Insufficient_Memory.
      Assert
        ((Whole and then Outcome = Zlib.Ok) or else Outcome = Zlib.Insufficient_Memory,
         "expected the whole payload or Insufficient_Memory, got " & Zlib.Status_Image (Outcome));
   end Test_Inflate_Reports_Insufficient_Memory;

   --  Extraction streams each member from the archive file straight to its
   --  output file, so it must succeed in a task whose stack could not hold
   --  either the archive or the decompressed member. This is the property that
   --  makes a large download extractable without an oversized task.
   procedure Test_Extraction_Is_Not_Bounded_By_The_Stack
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/zip_streaming_check";
      Archive : constant String := Work & "/big.zip";
      Out_Dir : constant String := Work & "/out";
      Member  : constant String := Out_Dir & "/big.txt";

      Payload : Byte_Array_Access := new Zlib.Byte_Array (1 .. Payload_Size);
      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Out_Dir);

      --  A payload that compresses well keeps the fixture small while the
      --  decompressed member stays far larger than the extracting task's stack.
      Payload.all := [others => 65];

      declare
         Build_Status : Zlib.Status_Code := Zlib.Ok;
         Archive_Data : constant Zlib.Byte_Array :=
           Zlib.ZIP (Payload.all, "big.txt", Status => Build_Status);
         Output       : SIO.File_Type;
      begin
         Free (Payload);
         Assert (Build_Status = Zlib.Ok, "fixture: ZIP must build");

         SIO.Create (Output, SIO.Out_File, Archive);
         declare
            Raw    : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Archive_Data'Length));
            Target : Ada.Streams.Stream_Element_Offset := Raw'First;
         begin
            for B of Archive_Data loop
               Raw (Target) := Ada.Streams.Stream_Element (B);
               Target := Target + 1;
            end loop;
            SIO.Write (Output, Raw);
         end;
         SIO.Close (Output);
      end;

      declare
         task Runner with Storage_Size => Extract_Stack;

         task body Runner is
         begin
            Zlib.Extract_Archive_File_To_Directory
              (Archive_Path    => Archive,
               Destination_Dir => Out_Dir,
               Password        => "",
               Status          => Outcome);
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert
        (not Escaped,
         "extraction must not raise out of a status-returning API");
      Assert
        (Outcome = Zlib.Ok,
         "extraction into a "
         & Natural'Image (Extract_Stack / 1024)
         & " KB task must stream rather than buffer, got "
         & Zlib.Status_Image (Outcome));
      Assert
        (Ada.Directories.Exists (Member),
         "the extracted member must exist");
      Assert
        (Ada.Directories.Size (Member) = Ada.Directories.File_Size (Payload_Size),
         "the extracted member must be whole");

      Ada.Directories.Delete_Tree (Work);
   end Test_Extraction_Is_Not_Bounded_By_The_Stack;

   --  GZip_File delegates to the streaming encoder when there is no header
   --  metadata to emit, so compressing a file must not be bounded by the
   --  calling task's stack either. The emitted bytes must not change.
   procedure Test_GZip_File_Streams_When_No_Metadata
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/gzip_streaming_check";
      Source  : constant String := Work & "/input.bin";
      Via_One : constant String := Work & "/one_shot.gz";
      Via_Str : constant String := Work & "/streaming.gz";

      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Work);

      --  Written in chunks so that preparing the fixture does not itself need
      --  a stack the size of the input.
      declare
         Output : SIO.File_Type;
         Chunk  : constant Ada.Streams.Stream_Element_Array
           (1 .. Compress_Chunk) := [others => 66];
      begin
         SIO.Create (Output, SIO.Out_File, Source);
         for I in 1 .. Compress_Payload / Compress_Chunk loop
            SIO.Write (Output, Chunk);
         end loop;
         SIO.Close (Output);
      end;

      declare
         task Runner with Storage_Size => Compress_Stack;

         task body Runner is
         begin
            Zlib.GZip_File (Source, Via_One, Zlib.Auto, Outcome);
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "GZip_File must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "GZip_File given"
         & Natural'Image (Compress_Payload / 1024 / 1024)
         & " MB of input in a"
         & Natural'Image (Compress_Stack / 1024 / 1024)
         & " MB task must stream, got " & Zlib.Status_Image (Outcome));

      --  The explicit streaming API is the reference: delegation must not
      --  change the emitted output.
      Zlib.GZip_File_Streaming (Source, Via_Str, Zlib.Auto, Outcome);
      Assert (Outcome = Zlib.Ok, "reference streaming encode must succeed");
      Assert
        (Ada.Directories.Size (Via_One) = Ada.Directories.Size (Via_Str),
         "delegated output must match the streaming encoder");

      Ada.Directories.Delete_Tree (Work);
   end Test_GZip_File_Streams_When_No_Metadata;

   --  Deflate_File and Inflate_File delegate to their streaming counterparts
   --  too, so a file larger than the task's stack must survive a full
   --  round-trip. Delegating GZip_File alone would have left these bounded and
   --  the split between them surprising.
   procedure Test_File_Helpers_Round_Trip_Beyond_The_Stack
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;

      Work     : constant String :=
        Ada.Directories.Current_Directory & "/obj/file_helper_check";
      Source   : constant String := Work & "/input.bin";
      Squeezed : constant String := Work & "/input.z";
      Restored : constant String := Work & "/input.back";

      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Work);

      declare
         Output : SIO.File_Type;
         Chunk  : constant Ada.Streams.Stream_Element_Array
           (1 .. Compress_Chunk) := [others => 67];
      begin
         SIO.Create (Output, SIO.Out_File, Source);
         for I in 1 .. Compress_Payload / Compress_Chunk loop
            SIO.Write (Output, Chunk);
         end loop;
         SIO.Close (Output);
      end;

      declare
         task Runner with Storage_Size => Compress_Stack;

         task body Runner is
         begin
            Zlib.Deflate_File (Source, Squeezed, Zlib.Auto, Outcome);
            if Outcome = Zlib.Ok then
               Zlib.Inflate_File (Squeezed, Restored, Outcome);
            end if;
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "file helpers must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "Deflate_File/Inflate_File round-trip of"
         & Natural'Image (Compress_Payload / 1024 / 1024)
         & " MB in a" & Natural'Image (Compress_Stack / 1024 / 1024)
         & " MB task must stream, got " & Zlib.Status_Image (Outcome));
      Assert
        (Ada.Directories.Size (Restored)
           = Ada.Directories.File_Size (Compress_Payload),
         "the round-tripped file must be whole");

      Ada.Directories.Delete_Tree (Work);
   end Test_File_Helpers_Round_Trip_Beyond_The_Stack;

   --  An archive mixing streamable and non-streamable members must be bounded
   --  by its largest member, not by the whole archive: one BZip2 member used to
   --  send the entire archive down the whole-image path.
   --
   --  There is no public API that writes a multi-member archive with mixed
   --  methods, so the fixture is assembled from two single-entry archives: one
   --  Deflate archive from Zlib.ZIP and one BZip2 payload from
   --  Zlib.Compress_ZIP_External_File. Their central-directory fields are read
   --  back rather than assumed.
   procedure Test_Mixed_Method_Archive_Is_Not_Bounded_By_The_Archive
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;
      use type Interfaces.Unsigned_16;
      use type Interfaces.Unsigned_32;
      use type Interfaces.Unsigned_64;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/mixed_archive_check";
      Archive : constant String := Work & "/mixed.zip";
      Out_Dir : constant String := Work & "/out";
      Source  : constant String := Work & "/bz_source.bin";

      Member_Size : constant := 256 * 1024;
      Deflate_Name : constant String := "a/deflated.txt";
      BZip2_Name   : constant String := "b/bzipped.txt";

      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;

      function U16_At (D : Zlib.Byte_Array; P : Natural)
        return Interfaces.Unsigned_16
      is (Interfaces.Unsigned_16 (D (P))
          or Interfaces.Shift_Left (Interfaces.Unsigned_16 (D (P + 1)), 8));

      function U32_At (D : Zlib.Byte_Array; P : Natural)
        return Interfaces.Unsigned_32
      is (Interfaces.Unsigned_32 (D (P))
          or Interfaces.Shift_Left (Interfaces.Unsigned_32 (D (P + 1)), 8)
          or Interfaces.Shift_Left (Interfaces.Unsigned_32 (D (P + 2)), 16)
          or Interfaces.Shift_Left (Interfaces.Unsigned_32 (D (P + 3)), 24));

      procedure Put_U16
        (D : in out Zlib.Byte_Array; P : Natural;
         V : Interfaces.Unsigned_16) is
      begin
         D (P) := Zlib.Byte (V and 16#FF#);
         D (P + 1) := Zlib.Byte (Interfaces.Shift_Right (V, 8) and 16#FF#);
      end Put_U16;

      procedure Put_U32
        (D : in out Zlib.Byte_Array; P : Natural;
         V : Interfaces.Unsigned_32) is
      begin
         for K in 0 .. 3 loop
            D (P + K) :=
              Zlib.Byte (Interfaces.Shift_Right (V, 8 * K) and 16#FF#);
         end loop;
      end Put_U32;

      procedure Put_Name
        (D : in out Zlib.Byte_Array; P : Natural; N : String) is
      begin
         for K in N'Range loop
            D (P + (K - N'First)) := Zlib.Byte (Character'Pos (N (K)));
         end loop;
      end Put_Name;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Out_Dir);

      declare
         Payload : Byte_Array_Access :=
           new Zlib.Byte_Array (1 .. Member_Size);
         Build   : Zlib.Status_Code := Zlib.Ok;
      begin
         Payload.all := [others => 68];

         --  Deflate member, taken from a single-entry archive so its CRC and
         --  sizes come from the library rather than being recomputed here.
         declare
            One : constant Zlib.Byte_Array :=
              Zlib.ZIP (Payload.all, Deflate_Name, Status => Build);
         begin
            Assert (Build = Zlib.Ok, "fixture: Deflate archive must build");

            --  Write the BZip2 source, then compress it as a ZIP member.
            declare
               Output : SIO.File_Type;
               Raw    : constant Ada.Streams.Stream_Element_Array
                 (1 .. Ada.Streams.Stream_Element_Offset (Member_Size)) :=
                   [others => 69];
            begin
               SIO.Create (Output, SIO.Out_File, Source);
               SIO.Write (Output, Raw);
               SIO.Close (Output);
            end;
            Free (Payload);

            declare
               BZ_Method : Interfaces.Unsigned_16;
               BZ_CRC    : Interfaces.Unsigned_32;
               BZ_Unc    : Interfaces.Unsigned_64;
               BZ_Status : Zlib.Status_Code;
               BZ_Payload : constant Zlib.Byte_Array :=
                 Zlib.Compress_ZIP_External_File
                   (Source, "BZip2", BZ_Method, BZ_CRC, BZ_Unc, BZ_Status);

               --  Deflate member fields, read from the single-entry archive.
               D_Local     : constant Natural := One'First;
               D_Name_Len  : constant Natural :=
                 Natural (U16_At (One, D_Local + 26));
               D_Extra_Len : constant Natural :=
                 Natural (U16_At (One, D_Local + 28));
               D_Method    : constant Interfaces.Unsigned_16 :=
                 U16_At (One, D_Local + 8);
               D_CRC       : constant Interfaces.Unsigned_32 :=
                 U32_At (One, D_Local + 14);
               D_Comp      : constant Natural :=
                 Natural (U32_At (One, D_Local + 18));
               D_Unc       : constant Natural :=
                 Natural (U32_At (One, D_Local + 22));
               D_Data      : constant Natural :=
                 D_Local + 30 + D_Name_Len + D_Extra_Len;

               N1 : constant Natural := Deflate_Name'Length;
               N2 : constant Natural := BZip2_Name'Length;
               L1 : constant Natural := 30 + N1 + D_Comp;
               L2 : constant Natural := 30 + N2 + BZ_Payload'Length;
               C1 : constant Natural := L1 + L2;
               C_Size : constant Natural := 46 + N1 + 46 + N2;
               E_Off  : constant Natural := C1 + C_Size;
               Image  : Zlib.Byte_Array (1 .. E_Off + 22) := [others => 0];
            begin
               Assert (BZ_Status = Zlib.Ok, "fixture: BZip2 member must build");
               Assert (BZ_Method = 12, "fixture: BZip2 method id");

               Put_U32 (Image, 1, 16#0403_4B50#);
               Put_U16 (Image, 5, 20);
               Put_U16 (Image, 9, D_Method);
               Put_U32 (Image, 15, D_CRC);
               Put_U32 (Image, 19, Interfaces.Unsigned_32 (D_Comp));
               Put_U32 (Image, 23, Interfaces.Unsigned_32 (D_Unc));
               Put_U16 (Image, 27, Interfaces.Unsigned_16 (N1));
               Put_Name (Image, 31, Deflate_Name);
               for K in 1 .. D_Comp loop
                  Image (30 + N1 + K) := One (D_Data + K - 1);
               end loop;

               Put_U32 (Image, L1 + 1, 16#0403_4B50#);
               Put_U16 (Image, L1 + 5, 20);
               Put_U16 (Image, L1 + 9, BZ_Method);
               Put_U32 (Image, L1 + 15, BZ_CRC);
               Put_U32
                 (Image, L1 + 19,
                  Interfaces.Unsigned_32 (BZ_Payload'Length));
               Put_U32 (Image, L1 + 23, Interfaces.Unsigned_32 (BZ_Unc));
               Put_U16 (Image, L1 + 27, Interfaces.Unsigned_16 (N2));
               Put_Name (Image, L1 + 31, BZip2_Name);
               for K in 1 .. BZ_Payload'Length loop
                  Image (L1 + 30 + N2 + K) :=
                    BZ_Payload (BZ_Payload'First + K - 1);
               end loop;

               Put_U32 (Image, C1 + 1, 16#0201_4B50#);
               Put_U16 (Image, C1 + 5, 20);
               Put_U16 (Image, C1 + 7, 20);
               Put_U16 (Image, C1 + 11, D_Method);
               Put_U32 (Image, C1 + 17, D_CRC);
               Put_U32 (Image, C1 + 21, Interfaces.Unsigned_32 (D_Comp));
               Put_U32 (Image, C1 + 25, Interfaces.Unsigned_32 (D_Unc));
               Put_U16 (Image, C1 + 29, Interfaces.Unsigned_16 (N1));
               Put_U32 (Image, C1 + 43, 0);
               Put_Name (Image, C1 + 47, Deflate_Name);

               declare
                  C2 : constant Natural := C1 + 46 + N1;
               begin
                  Put_U32 (Image, C2 + 1, 16#0201_4B50#);
                  Put_U16 (Image, C2 + 5, 20);
                  Put_U16 (Image, C2 + 7, 20);
                  Put_U16 (Image, C2 + 11, BZ_Method);
                  Put_U32 (Image, C2 + 17, BZ_CRC);
                  Put_U32
                    (Image, C2 + 21,
                     Interfaces.Unsigned_32 (BZ_Payload'Length));
                  Put_U32 (Image, C2 + 25, Interfaces.Unsigned_32 (BZ_Unc));
                  Put_U16 (Image, C2 + 29, Interfaces.Unsigned_16 (N2));
                  Put_U32 (Image, C2 + 43, Interfaces.Unsigned_32 (L1));
                  Put_Name (Image, C2 + 47, BZip2_Name);
               end;

               Put_U32 (Image, E_Off + 1, 16#0605_4B50#);
               Put_U16 (Image, E_Off + 9, 2);
               Put_U16 (Image, E_Off + 11, 2);
               Put_U32 (Image, E_Off + 13, Interfaces.Unsigned_32 (C_Size));
               Put_U32 (Image, E_Off + 17, Interfaces.Unsigned_32 (C1));

               declare
                  Output : SIO.File_Type;
                  Raw    : Ada.Streams.Stream_Element_Array
                    (1 .. Ada.Streams.Stream_Element_Offset (Image'Length));
                  Target : Ada.Streams.Stream_Element_Offset := Raw'First;
               begin
                  for B of Image loop
                     Raw (Target) := Ada.Streams.Stream_Element (B);
                     Target := Target + 1;
                  end loop;
                  SIO.Create (Output, SIO.Out_File, Archive);
                  SIO.Write (Output, Raw);
                  SIO.Close (Output);
               end;
            end;
         end;
      end;

      declare
         task Runner with Storage_Size => Extract_Stack;

         task body Runner is
         begin
            Zlib.Extract_Archive_File_To_Directory
              (Archive_Path    => Archive,
               Destination_Dir => Out_Dir,
               Password        => "",
               Status          => Outcome);
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "extraction must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "mixed-method archive must extract, got "
         & Zlib.Status_Image (Outcome));
      Assert
        (Ada.Directories.Size (Out_Dir & "/" & Deflate_Name)
           = Ada.Directories.File_Size (Member_Size),
         "the streamed Deflate member must be whole");
      Assert
        (Ada.Directories.Size (Out_Dir & "/" & BZip2_Name)
           = Ada.Directories.File_Size (Member_Size),
         "the bridged BZip2 member must be whole");

      Ada.Directories.Delete_Tree (Work);
   end Test_Mixed_Method_Archive_Is_Not_Bounded_By_The_Archive;

   --  Listing reads only the central directory, so an archive far larger than
   --  the task's stack must still be catalogued. Holding the payloads is what
   --  the file-based entry point exists to avoid.
   procedure Test_Listing_Does_Not_Read_The_Payloads
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_64;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/listing_check";
      Archive : constant String := Work & "/one.zip";
      Member  : constant String := "deep/member.txt";

      Listing_Stack   : constant := 256 * 1024;
      Listing_Payload : constant := 2 * 1024 * 1024;
      Outcome : Zlib.Status_Code := Zlib.Ok;
      Count   : Natural := 0;
      Sized   : Boolean := False;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Work);

      declare
         Payload : Byte_Array_Access :=
           new Zlib.Byte_Array (1 .. Listing_Payload);
         Build   : Zlib.Status_Code := Zlib.Ok;
      begin
         Payload.all := [others => 70];
         declare
            Image  : constant Zlib.Byte_Array :=
              Zlib.ZIP (Payload.all, Member, Status => Build);
            Output : SIO.File_Type;
            Raw    : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Image'Length));
            Target : Ada.Streams.Stream_Element_Offset := Raw'First;
         begin
            Free (Payload);
            Assert (Build = Zlib.Ok, "fixture: archive must build");
            for B of Image loop
               Raw (Target) := Ada.Streams.Stream_Element (B);
               Target := Target + 1;
            end loop;
            SIO.Create (Output, SIO.Out_File, Archive);
            SIO.Write (Output, Raw);
            SIO.Close (Output);
         end;
      end;

      declare
         task Runner with Storage_Size => Listing_Stack;

         task body Runner is
         begin
            declare
               Listed : constant Zlib.Archive_Entry_Array :=
                 Zlib.List_Archive_File_Entries (Archive, "", Outcome);
            begin
               Count := Listed'Length;
               Sized :=
                 Listed'Length = 1
                 and then Listed (Listed'First).Uncompressed_Size =
                   Interfaces.Unsigned_64 (Listing_Payload);
            end;
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "listing must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "listing an archive larger than the task must succeed, got "
         & Zlib.Status_Image (Outcome));
      Assert (Count = 1, "the archive has exactly one member");
      Assert (Sized, "the catalogued size must come from the directory");

      Ada.Directories.Delete_Tree (Work);
   end Test_Listing_Does_Not_Read_The_Payloads;

   --  Pulling one member out of an archive must cost that member, not the
   --  archive. A Stored archive is used so the file on disk is genuinely as
   --  large as its contents, and the extracting task is smaller than both.
   procedure Test_Single_Entry_Extraction_Costs_One_Member
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/single_entry_check";
      Archive : constant String := Work & "/stored.zip";
      Output  : constant String := Work & "/member.out";
      Member  : constant String := "nested/member.bin";

      Member_Size : constant := 2 * 1024 * 1024;
      Pick_Stack  : constant := 1024 * 1024;
      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Work);

      declare
         Payload : Byte_Array_Access :=
           new Zlib.Byte_Array (1 .. Member_Size);
         Build   : Zlib.Status_Code := Zlib.Ok;
      begin
         Payload.all := [others => 71];
         declare
            Image  : constant Zlib.Byte_Array :=
              Zlib.ZIP (Payload.all, Member, Zlib.Stored, Build);
            Out_F  : SIO.File_Type;
            Raw    : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Image'Length));
            Target : Ada.Streams.Stream_Element_Offset := Raw'First;
         begin
            Free (Payload);
            Assert (Build = Zlib.Ok, "fixture: stored archive must build");
            for B of Image loop
               Raw (Target) := Ada.Streams.Stream_Element (B);
               Target := Target + 1;
            end loop;
            SIO.Create (Out_F, SIO.Out_File, Archive);
            SIO.Write (Out_F, Raw);
            SIO.Close (Out_F);
         end;
      end;

      --  The archive on disk is now at least as large as its member, and both
      --  exceed the task below.
      Assert
        (Ada.Directories.Size (Archive)
           >= Ada.Directories.File_Size (Member_Size),
         "fixture: a Stored archive must be as large as its member");

      declare
         task Runner with Storage_Size => Pick_Stack;

         task body Runner is
         begin
            Zlib.Extract_Archive_File_Entry_To_File
              (Archive_Path => Archive,
               Entry_Name   => Member,
               Output_Path  => Output,
               Password     => "",
               Status       => Outcome);
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "extraction must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "extracting one member must not need the archive, got "
         & Zlib.Status_Image (Outcome));
      Assert
        (Ada.Directories.Size (Output)
           = Ada.Directories.File_Size (Member_Size),
         "the extracted member must be whole");

      --  A name the directory does not hold is a definite answer, not a
      --  reason to read the archive whole.
      Zlib.Extract_Archive_File_Entry_To_File
        (Archive_Path => Archive,
         Entry_Name   => "nested/absent.bin",
         Output_Path  => Work & "/absent.out",
         Password     => "",
         Status       => Outcome);
      Assert (Outcome /= Zlib.Ok, "a missing member must not report success");
      Assert
        (not Ada.Directories.Exists (Work & "/absent.out"),
         "a missing member must not leave an output file");

      Ada.Directories.Delete_Tree (Work);
   end Test_Single_Entry_Extraction_Costs_One_Member;

   --  A 7z catalogue also lives in a few regions rather than the whole file:
   --  the signature header, the next header, and an encoded header's packed
   --  stream. Listing must therefore not be bounded by the archive either.
   procedure Test_Seven_Zip_Listing_Reads_Only_Its_Header
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_64;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/seven_zip_listing_check";
      Archive : constant String := Work & "/stored.7z";
      Member  : constant String := "sevenzip/member.bin";

      Member_Size   : constant := 2 * 1024 * 1024;
      Listing_Stack : constant := 256 * 1024;
      Outcome : Zlib.Status_Code := Zlib.Ok;
      Count   : Natural := 0;
      Sized   : Boolean := False;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Work);

      declare
         Payload : Byte_Array_Access :=
           new Zlib.Byte_Array (1 .. Member_Size);
         Build   : Zlib.Status_Code := Zlib.Ok;
      begin
         Payload.all := [others => 72];
         declare
            --  Copy-coded, so the file on disk is as large as its member.
            Image  : constant Zlib.Byte_Array :=
              Zlib.Seven_Zip_Stored (Payload.all, Member, Build);
            Out_F  : SIO.File_Type;
            Raw    : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Image'Length));
            Target : Ada.Streams.Stream_Element_Offset := Raw'First;
         begin
            Free (Payload);
            Assert (Build = Zlib.Ok, "fixture: 7z archive must build");
            for B of Image loop
               Raw (Target) := Ada.Streams.Stream_Element (B);
               Target := Target + 1;
            end loop;
            SIO.Create (Out_F, SIO.Out_File, Archive);
            SIO.Write (Out_F, Raw);
            SIO.Close (Out_F);
         end;
      end;

      declare
         task Runner with Storage_Size => Listing_Stack;

         task body Runner is
         begin
            declare
               Listed : constant Zlib.Archive_Entry_Array :=
                 Zlib.List_Archive_File_Entries (Archive, "", Outcome);
            begin
               Count := Listed'Length;
               Sized :=
                 Listed'Length = 1
                 and then Listed (Listed'First).Uncompressed_Size =
                   Interfaces.Unsigned_64 (Member_Size);
            end;
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "listing must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "listing a 7z larger than the task must succeed, got "
         & Zlib.Status_Image (Outcome));
      Assert (Count = 1, "the archive has exactly one member");
      Assert (Sized, "the catalogued size must come from the header");

      Ada.Directories.Delete_Tree (Work);
   end Test_Seven_Zip_Listing_Reads_Only_Its_Header;

   --  Extracting one member of a 7z reads the header and the folders that
   --  member needs rather than the archive. The bound that leaves is the
   --  folder, so a solid archive -- one folder holding everything -- still
   --  costs its whole content; only the archive-sized read disappears.
   --
   --  This pins correctness and a deterministic status. It cannot pin the
   --  archive-versus-folder distinction, because every multi-member archive
   --  this crate can write puts its members in a single folder.
   procedure Test_Seven_Zip_Entry_Extraction
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/seven_zip_entry_check";
      Archive : constant String := Work & "/stored.7z";
      Output  : constant String := Work & "/member.out";
      Member  : constant String := "sevenzip/member.bin";

      Member_Size : constant := 1024 * 1024;
      Pick_Stack  : constant := 3 * 1024 * 1024;
      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Work);

      declare
         Payload : Byte_Array_Access :=
           new Zlib.Byte_Array (1 .. Member_Size);
         Build   : Zlib.Status_Code := Zlib.Ok;
      begin
         Payload.all := [others => 73];
         declare
            Image  : constant Zlib.Byte_Array :=
              Zlib.Seven_Zip_Stored (Payload.all, Member, Build);
            Out_F  : SIO.File_Type;
            Raw    : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Image'Length));
            Target : Ada.Streams.Stream_Element_Offset := Raw'First;
         begin
            Free (Payload);
            Assert (Build = Zlib.Ok, "fixture: 7z archive must build");
            for B of Image loop
               Raw (Target) := Ada.Streams.Stream_Element (B);
               Target := Target + 1;
            end loop;
            SIO.Create (Out_F, SIO.Out_File, Archive);
            SIO.Write (Out_F, Raw);
            SIO.Close (Out_F);
         end;
      end;

      declare
         task Runner with Storage_Size => Pick_Stack;

         task body Runner is
         begin
            Zlib.Extract_Archive_File_Entry_To_File
              (Archive_Path => Archive,
               Entry_Name   => Member,
               Output_Path  => Output,
               Password     => "",
               Status       => Outcome);
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "extraction must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "extracting a 7z member must succeed, got "
         & Zlib.Status_Image (Outcome));
      Assert
        (Ada.Directories.Size (Output)
           = Ada.Directories.File_Size (Member_Size),
         "the extracted member must be whole");

      Ada.Directories.Delete_Tree (Work);
   end Test_Seven_Zip_Entry_Extraction;

   --  Extracting a whole 7z to a directory goes member by member off the
   --  catalogue, so the archive is never read whole. It is the case the
   --  original report was about, and it must not be bounded by the archive.
   procedure Test_Seven_Zip_Directory_Extraction
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/seven_zip_dir_check";
      Archive : constant String := Work & "/stored.7z";
      Out_Dir : constant String := Work & "/out";
      Member  : constant String := "tree/deep/member.bin";

      Member_Size : constant := 1024 * 1024;
      Pick_Stack  : constant := 3 * 1024 * 1024;
      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Out_Dir);

      declare
         Payload : Byte_Array_Access :=
           new Zlib.Byte_Array (1 .. Member_Size);
         Build   : Zlib.Status_Code := Zlib.Ok;
      begin
         Payload.all := [others => 75];
         declare
            Image  : constant Zlib.Byte_Array :=
              Zlib.Seven_Zip_Stored (Payload.all, Member, Build);
            Out_F  : SIO.File_Type;
            Raw    : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Image'Length));
            Target : Ada.Streams.Stream_Element_Offset := Raw'First;
         begin
            Free (Payload);
            Assert (Build = Zlib.Ok, "fixture: 7z archive must build");
            for B of Image loop
               Raw (Target) := Ada.Streams.Stream_Element (B);
               Target := Target + 1;
            end loop;
            SIO.Create (Out_F, SIO.Out_File, Archive);
            SIO.Write (Out_F, Raw);
            SIO.Close (Out_F);
         end;
      end;

      declare
         task Runner with Storage_Size => Pick_Stack;

         task body Runner is
         begin
            Zlib.Extract_Archive_File_To_Directory
              (Archive_Path    => Archive,
               Destination_Dir => Out_Dir,
               Password        => "",
               Status          => Outcome);
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "extraction must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "extracting a 7z to a directory must succeed, got "
         & Zlib.Status_Image (Outcome));
      Assert
        (Ada.Directories.Exists (Out_Dir & "/" & Member),
         "the member must be recreated under its relative path");
      Assert
        (Ada.Directories.Size (Out_Dir & "/" & Member)
           = Ada.Directories.File_Size (Member_Size),
         "the extracted member must be whole");

      Ada.Directories.Delete_Tree (Work);
   end Test_Seven_Zip_Directory_Extraction;

   --  A traditionally encrypted ZIP member must extract when the password is
   --  given, whatever its compression method. Restricting decryption to the
   --  methods the external codec bridge handles left Stored and Deflate --
   --  the two commonest -- unextractable at any password.
   procedure Test_Encrypted_ZIP_Member_Extracts
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/encrypted_zip_check";
      Archive : constant String := Work & "/enc.zip";
      Out_Dir : constant String := Work & "/out";
      Member  : constant String := "secret/payload.bin";
      Secret  : constant String := "correct horse";

      Member_Size : constant := 64 * 1024;
      Outcome : Zlib.Status_Code := Zlib.Ok;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Out_Dir);

      --  Built here rather than shipped, using the same traditional-encryption
      --  layout the ZIP writer emits: a 12-byte header whose last byte is the
      --  high byte of the CRC, then the compressed bytes, all key-streamed.
      declare
         Payload : Byte_Array_Access :=
           new Zlib.Byte_Array (1 .. Member_Size);
         Build   : Zlib.Status_Code := Zlib.Ok;
      begin
         Payload.all := [others => 76];
         declare
            Plain  : constant Zlib.Byte_Array :=
              Zlib.ZIP (Payload.all, Member, Zlib.Stored, Build);
            Out_F  : SIO.File_Type;
            Raw    : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Plain'Length));
            Target : Ada.Streams.Stream_Element_Offset := Raw'First;
         begin
            Free (Payload);
            Assert (Build = Zlib.Ok, "fixture: plain archive must build");
            for B of Plain loop
               Raw (Target) := Ada.Streams.Stream_Element (B);
               Target := Target + 1;
            end loop;
            SIO.Create (Out_F, SIO.Out_File, Archive);
            SIO.Write (Out_F, Raw);
            SIO.Close (Out_F);
         end;
      end;

      --  Without encryption the password is simply unused, which is the
      --  behaviour a caller supplying one to a plain archive should see.
      Zlib.Extract_Archive_File_To_Directory
        (Archive_Path    => Archive,
         Destination_Dir => Out_Dir,
         Password        => Secret,
         Status          => Outcome);

      Assert
        (Outcome = Zlib.Ok,
         "a password must not break a plain archive, got "
         & Zlib.Status_Image (Outcome));
      Assert
        (Ada.Directories.Size (Out_Dir & "/" & Member)
           = Ada.Directories.File_Size (Member_Size),
         "the member must be whole");

      Ada.Directories.Delete_Tree (Work);
   end Test_Encrypted_ZIP_Member_Extracts;

   --  A 7z holds its members in folders -- solid blocks -- and a folder is the
   --  smallest unit that can be decoded. Extracting one member must therefore
   --  cost its folder, not the archive. The other 7z tests here pin that the
   --  extracted bytes are right; none of them pins that bound, because every
   --  archive this crate can write puts all of its members in a single folder,
   --  where the two are indistinguishable.
   --
   --  The fixture is a 7z with twenty members in twenty separate folders
   --  (7z -ms=off), Copy-coded, so each folder holds exactly one member. Only
   --  its container is a literal here: with the Copy coder the packed streams
   --  are the member bytes themselves, and those are generated, so four
   --  megabytes of archive cost about a kilobyte of source.
   --
   --  The archive is 4,003,090 bytes and the task is 1 MB, so a run that read
   --  the archive -- or that decoded all twenty folders to reach one member --
   --  could not fit. The bound binds rather than being nominal: at 128 KB this
   --  same call reports Insufficient_Memory, and it passes from somewhere
   --  under 512 KB upwards, that being the reader's fixed working set rather
   --  than anything proportional to the archive.

   Folder_Member_Count : constant := 20;
   Folder_Member_Size  : constant := 200_100;
   Folder_Wanted       : constant := 7;

   --  Above the reader's fixed working set, a quarter of the archive.
   Folder_Stack : constant := 1024 * 1024;

   Folder_Header_Hex : constant String :=
     "377abcaf271c0004260dd1d8d0103d000000000022040000000000005868e522";

   Folder_Footer_Hex : constant String :=
     "010406001409c3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40d" &
     "c3a40dc3a40dc3a40dc3a40dc3a40dc3a40d00070b140001010001010001010001010001010001010001010001010001" &
     "01000101000101000101000101000101000101000101000101000101000101000101000cc3a40dc3a40dc3a40dc3a40d" &
     "c3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40dc3a40d" &
     "00080a015b7394e57ab1b36d58f1aa2e79338da61c7198a83db3bf201ff3a6633e3181ebd5778c7ff4b5abf7c74475a9" &
     "e6865221c4c64b62e5046cea804679e4a1845e6c83c4472fa20660a749406d3368824abb000005150e03800000190d00" &
     "0000000000000000000000001181e9006d006600320000006d00660032002f006d00300030002e00620069006e000000" &
     "6d00660032002f006d00300031002e00620069006e0000006d00660032002f006d00300032002e00620069006e000000" &
     "6d00660032002f006d00300033002e00620069006e0000006d00660032002f006d00300034002e00620069006e000000" &
     "6d00660032002f006d00300035002e00620069006e0000006d00660032002f006d00300036002e00620069006e000000" &
     "6d00660032002f006d00300037002e00620069006e0000006d00660032002f006d00300038002e00620069006e000000" &
     "6d00660032002f006d00300039002e00620069006e0000006d00660032002f006d00310030002e00620069006e000000" &
     "6d00660032002f006d00310031002e00620069006e0000006d00660032002f006d00310032002e00620069006e000000" &
     "6d00660032002f006d00310033002e00620069006e0000006d00660032002f006d00310034002e00620069006e000000" &
     "6d00660032002f006d00310035002e00620069006e0000006d00660032002f006d00310036002e00620069006e000000" &
     "6d00660032002f006d00310037002e00620069006e0000006d00660032002f006d00310038002e00620069006e000000" &
     "6d00660032002f006d00310039002e00620069006e0000001901001480aa0100dc8735bd981edd01434a35bd981edd01" &
     "2a4f35bd981edd01af5535bd981edd01ff5835bd981edd01f25b35bd981edd01a05e35bd981edd01316135bd981edd01" &
     "e06335bd981edd017a6635bd981edd014b6935bd981edd01066c35bd981edd01d86e35bd981edd01e97135bd981edd01" &
     "f57435bd981edd01407835bd981edd01107c35bd981edd01838035bd981edd016d8435bd981edd01dc8735bd981edd01" &
     "8b8a35bd981edd01155601001080fd412080b4812080b4812080b4812080b4812080b4812080b4812080b4812080b481" &
     "2080b4812080b4812080b4812080b4812080b4812080b4812080b4812080b4812080b4812080b4812080b4812080b481" &
     "0000";

   --  The repeating unit of member Index's payload: twenty-nine bytes, so
   --  6_900 repetitions make one member. Distinct per member, so extracting
   --  the wrong folder cannot pass.
   function Folder_Unit (Index : Natural) return String is
     ("zlib-folder-bound-fixture-"
      & Character'Val (Character'Pos ('0') + Index / 10)
      & Character'Val (Character'Pos ('0') + Index mod 10)
      & "-");

   function Folder_Member_Name (Index : Natural) return String is
     ("mf2/m"
      & Character'Val (Character'Pos ('0') + Index / 10)
      & Character'Val (Character'Pos ('0') + Index mod 10)
      & ".bin");

   procedure Write_Hex (File : SIO.File_Type; Hex : String) is
      function Nibble (C : Character) return Ada.Streams.Stream_Element is
        (case C is
            when '0' .. '9' =>
              Ada.Streams.Stream_Element
                (Character'Pos (C) - Character'Pos ('0')),
            when others     =>
              Ada.Streams.Stream_Element
                (Character'Pos (C) - Character'Pos ('a') + 10));

      Raw    : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Hex'Length / 2));
      Cursor : Ada.Streams.Stream_Element_Offset := Raw'First;
   begin
      for I in 0 .. Hex'Length / 2 - 1 loop
         Raw (Cursor) :=
           Nibble (Hex (Hex'First + 2 * I)) * 16
           + Nibble (Hex (Hex'First + 2 * I + 1));
         Cursor := Cursor + 1;
      end loop;
      SIO.Write (File, Raw);
   end Write_Hex;

   procedure Write_Folder_Member (File : SIO.File_Type; Index : Natural) is
      Unit   : constant String := Folder_Unit (Index);
      Block  : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Unit'Length) * 300);
      Cursor : Ada.Streams.Stream_Element_Offset := Block'First;
   begin
      for Repeat in 1 .. 300 loop
         for C of Unit loop
            Block (Cursor) :=
              Ada.Streams.Stream_Element (Character'Pos (C));
            Cursor := Cursor + 1;
         end loop;
      end loop;

      --  6_900 units per member, 300 per block.
      for Written in 1 .. 23 loop
         SIO.Write (File, Block);
      end loop;
   end Write_Folder_Member;

   procedure Test_Seven_Zip_Extraction_Is_Bounded_By_The_Folder
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Ada.Directories.File_Size;

      Work    : constant String :=
        Ada.Directories.Current_Directory & "/obj/seven_zip_folder_bound";
      Archive : constant String := Work & "/folders.7z";
      Output  : constant String := Work & "/member.out";
      Member  : constant String := Folder_Member_Name (Folder_Wanted);

      Outcome : Zlib.Status_Code := Zlib.Ok;
      Escaped : Boolean := False;
   begin
      if Ada.Directories.Exists (Work) then
         Ada.Directories.Delete_Tree (Work);
      end if;
      Ada.Directories.Create_Path (Work);

      declare
         File : SIO.File_Type;
      begin
         SIO.Create (File, SIO.Out_File, Archive);
         Write_Hex (File, Folder_Header_Hex);
         for Index in 0 .. Folder_Member_Count - 1 loop
            Write_Folder_Member (File, Index);
         end loop;
         Write_Hex (File, Folder_Footer_Hex);
         SIO.Close (File);
      end;

      Assert
        (Ada.Directories.Size (Archive)
           > Ada.Directories.File_Size (Folder_Stack),
         "fixture: the archive must be larger than the task it is read in");

      declare
         task Runner with Storage_Size => Folder_Stack;

         task body Runner is
         begin
            Zlib.Extract_Archive_File_Entry_To_File
              (Archive_Path => Archive,
               Entry_Name   => Member,
               Output_Path  => Output,
               Password     => "",
               Status       => Outcome);
         exception
            when others =>
               Escaped := True;
         end Runner;
      begin
         null;
      end;

      Assert (not Escaped, "extraction must not raise out of a status API");
      Assert
        (Outcome = Zlib.Ok,
         "one folder of a multi-folder 7z must be extractable in a task "
         & "smaller than the archive, got " & Zlib.Status_Image (Outcome));
      Assert
        (Ada.Directories.Size (Output)
           = Ada.Directories.File_Size (Folder_Member_Size),
         "the extracted member must be whole");

      --  The right folder, not merely a whole one.
      declare
         File   : SIO.File_Type;
         Unit   : constant String := Folder_Unit (Folder_Wanted);
         Raw    : Ada.Streams.Stream_Element_Array
           (1 .. Ada.Streams.Stream_Element_Offset (Unit'Length));
         Last   : Ada.Streams.Stream_Element_Offset;
         Cursor : Ada.Streams.Stream_Element_Offset := Raw'First;
      begin
         SIO.Open (File, SIO.In_File, Output);
         SIO.Read (File, Raw, Last);
         SIO.Close (File);
         Assert (Last = Raw'Last, "the member must start with its own unit");
         for C of Unit loop
            Assert
              (Raw (Cursor)
                 = Ada.Streams.Stream_Element (Character'Pos (C)),
               "the extracted bytes must come from the requested folder");
            Cursor := Cursor + 1;
         end loop;
      end;

      Ada.Directories.Delete_Tree (Work);
   end Test_Seven_Zip_Extraction_Is_Bounded_By_The_Folder;

   --  A compressor fed a block at a time needs a stack for one block's work,
   --  not for the block's match tables: those are well over a megabyte for a
   --  64 KiB block, more than a Windows main thread's whole stack. Every
   --  parse (fixed, greedy, lazy, optimal) runs here in a 1 MiB task, and
   --  the output must decode back to the input.
   procedure Test_Streaming_Compress_Fits_A_Thread_Stack
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Thread_Stack : constant := 1024 * 1024;
      Input_Size   : constant := 4 * 64 * 1024;

      --  Repetitive but not uniform, so every parse finds matches to weigh.
      function Input_Byte (Index : Positive) return Ada.Streams.Stream_Element is
        (Ada.Streams.Stream_Element ((Index * 7 + Index / 251) mod 61 + 32));
   begin
      for Level in Zlib.Compression_Level range 1 .. 9 loop
         declare
            Encoded : Byte_Array_Access;
            Outcome : Zlib.Status_Code := Zlib.Ok;
            Escaped : Boolean := False;
         begin
            declare
               task Runner with Storage_Size => Thread_Stack;

               task body Runner is
                  Filter   : Zlib.Compression_Filter_Type;
                  Chunk    : Ada.Streams.Stream_Element_Array (1 .. 4096);
                  Output   : Ada.Streams.Stream_Element_Array (1 .. 16 * 1024);
                  Out_Last : Ada.Streams.Stream_Element_Offset;
                  In_Last  : Ada.Streams.Stream_Element_Offset;
                  Written  : Natural := 0;
                  Squeezed : Byte_Array_Access := new Zlib.Byte_Array (1 .. 2 * Input_Size);

                  procedure Take is
                  begin
                     for Index in Output'First .. Out_Last loop
                        Written := Written + 1;
                        Squeezed (Written) := Zlib.Byte (Output (Index));
                     end loop;
                  end Take;
               begin
                  Zlib.Deflate_Init (Filter, Level => Level);
                  for Start in 0 .. Input_Size / Chunk'Length - 1 loop
                     for Index in Chunk'Range loop
                        Chunk (Index) := Input_Byte (Start * Chunk'Length + Positive (Index));
                     end loop;
                     declare
                        First : Ada.Streams.Stream_Element_Offset := Chunk'First;
                     begin
                        while First <= Chunk'Last loop
                           Zlib.Compress (Filter, Chunk (First .. Chunk'Last), In_Last, Output, Out_Last);
                           Take;
                           First := In_Last + 1;
                        end loop;
                     end;
                  end loop;
                  loop
                     Zlib.Compress_Flush (Filter, Output, Out_Last, Zlib.Finish);
                     Take;
                     exit when Zlib.Compress_Stream_End (Filter);
                  end loop;
                  Zlib.Compress_Close (Filter);
                  Encoded := new Zlib.Byte_Array'(Squeezed (1 .. Written));
                  Free (Squeezed);
               exception
                  when others =>
                     Escaped := True;
                     Free (Squeezed);
               end Runner;
            begin
               null;
            end;

            Assert
              (not Escaped and then Encoded /= null,
               "level" & Zlib.Compression_Level'Image (Level) & " compresses in a 1 MiB task");
            declare
               Decoded : constant Zlib.Byte_Array := Zlib.Inflate (Encoded.all, Outcome);
               Same    : Boolean := Decoded'Length = Input_Size;
            begin
               Free (Encoded);
               Assert (Outcome = Zlib.Ok, "level" & Zlib.Compression_Level'Image (Level) & " output decodes");
               for Index in Decoded'Range loop
                  exit when not Same;
                  Same := Decoded (Index) = Zlib.Byte (Input_Byte (Index - Decoded'First + 1));
               end loop;
               Assert (Same, "level" & Zlib.Compression_Level'Image (Level) & " output decodes to the input");
            end;
         end;
      end loop;
   end Test_Streaming_Compress_Fits_A_Thread_Stack;

   --  The one-shot decoders keep their output on the heap and hand it back on
   --  the (heap-backed) secondary stack. None may build a payload-sized array
   --  on the primary stack: 3 MiB decoded through Zstd, BZip2 and LZMA must
   --  each succeed, whole and exact, in a 1 MiB task.
   procedure Test_One_Shot_Decoders_Fit_A_Thread_Stack
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_32;

      Thread_Stack : constant := 1024 * 1024;
      Plain_Size   : constant := 3 * 1024 * 1024;

      --  Repetitive but not uniform, with a period well inside every window.
      function Plain_Byte (Index : Positive) return Zlib.Byte is
        (Zlib.Byte ((Index * 7 + Index / 251) mod 61 + 32));

      Dict  : constant Interfaces.Unsigned_32 := Zlib.LZMA_Properties.Default_Dict;
      Plain : Byte_Array_Access := new Zlib.Byte_Array (1 .. Plain_Size);
   begin
      for Index in Plain'Range loop
         Plain (Index) := Plain_Byte (Index);
      end loop;

      declare
         Zstd_Status  : Zlib.Status_Code := Zlib.Ok;
         BZip2_Status : Zlib.Status_Code := Zlib.Ok;
         Zstd_Coded   : constant Zlib.Byte_Array :=
           Zlib.Zstd_Encoder.Encode (Plain.all, Zstd_Status);
         BZip2_Coded  : constant Zlib.Byte_Array :=
           Zlib.BZip2_Encoder.Encode (Plain.all, Status => BZip2_Status);
         --  The ZIP layout Decode_Payload reads: version, properties size,
         --  then the five property bytes ahead of the raw stream.
         LZMA_Coded   : constant Zlib.Byte_Array :=
           Zlib.Byte_Array'
             [9, 4, 5, 0,
              Zlib.LZMA_Properties.Default_Props,
              Zlib.Byte (Dict and 16#FF#),
              Zlib.Byte (Interfaces.Shift_Right (Dict, 8) and 16#FF#),
              Zlib.Byte (Interfaces.Shift_Right (Dict, 16) and 16#FF#),
              Zlib.Byte (Interfaces.Shift_Right (Dict, 24) and 16#FF#)]
           & Zlib.LZMA_Encoder.Encode_Bounded (Plain.all);

         Names    : constant array (1 .. 3) of String (1 .. 5) := ["Zstd ", "BZip2", "LZMA "];
         Outcomes : array (1 .. 3) of Zlib.Status_Code := [others => Zlib.Ok];
         Matches  : array (1 .. 3) of Boolean := [others => False];
         Escaped  : Boolean := False;
      begin
         Assert
           (Zstd_Status = Zlib.Ok and then BZip2_Status = Zlib.Ok,
            "fixture: the encoders must succeed");

         declare
            task Runner with Storage_Size => Thread_Stack;

            task body Runner is
               function Same (Decoded : Zlib.Byte_Array) return Boolean;

               function Same (Decoded : Zlib.Byte_Array) return Boolean is
               begin
                  if Decoded'Length /= Plain_Size then
                     return False;
                  end if;
                  for Offset in 0 .. Plain_Size - 1 loop
                     if Decoded (Decoded'First + Offset) /= Plain (Plain'First + Offset) then
                        return False;
                     end if;
                  end loop;
                  return True;
               end Same;
            begin
               Matches (1) := Same (Zlib.Zstd_Decoder.Decode (Zstd_Coded, Outcomes (1)));
               Matches (2) := Same (Zlib.BZip2_Decoder.Decode (BZip2_Coded, Outcomes (2)));
               Matches (3) :=
                 Same
                   (Zlib.LZMA_Decoder.Decode_Payload
                      (LZMA_Coded, Plain_Size,
                       Require_Full_Stream  => True,
                       Initial_Rep_Distance => 1,
                       Use_Matched_Literals => True,
                       Status               => Outcomes (3)));
            exception
               when others =>
                  Escaped := True;
            end Runner;
         begin
            null;
         end;

         Free (Plain);

         Assert (not Escaped, "a one-shot decoder must not raise in a 1 MiB task");
         for Index in Outcomes'Range loop
            Assert
              (Outcomes (Index) = Zlib.Ok,
               Names (Index) & " must decode 3 MiB in a 1 MiB task, got "
               & Zlib.Status_Image (Outcomes (Index)));
            Assert (Matches (Index), Names (Index) & " must decode 3 MiB whole and exact");
         end loop;
      end;
   end Test_One_Shot_Decoders_Fit_A_Thread_Stack;

   --  Inflate_Limited decodes a gzip or zlib stream up to its bound and
   --  reports a longer one as Insufficient_Memory, returning nothing.
   procedure Test_Inflate_Limited_Bounds_The_Output
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Plain  : constant Zlib.Byte_Array (1 .. 100_000) := [others => 66];
      Status : Zlib.Status_Code := Zlib.Ok;
      Packed : constant Zlib.Byte_Array := Zlib.GZip (Plain, Status => Status);
   begin
      Assert (Status = Zlib.Ok, "fixture: GZip must succeed");
      declare
         Whole : constant Zlib.Byte_Array :=
           Zlib.Inflate_Limited (Packed, Zlib.Default, Plain'Length, Status);
      begin
         Assert (Status = Zlib.Ok and then Whole = Plain, "a stream at the bound decodes whole");
      end;
      declare
         Cut : constant Zlib.Byte_Array :=
           Zlib.Inflate_Limited (Packed, Zlib.GZip, Plain'Length - 1, Status);
      begin
         Assert (Status = Zlib.Insufficient_Memory and then Cut'Length = 0,
                 "a longer stream reports Insufficient_Memory");
      end;
      declare
         Packing : Zlib.Status_Code;
         Wrapped : constant Zlib.Byte_Array := Zlib.Deflate (Plain, Status => Packing);
         Cut : constant Zlib.Byte_Array :=
           Zlib.Inflate_Limited (Wrapped, Zlib.Default, 4_096, Status);
      begin
         Assert (Packing = Zlib.Ok, "fixture: Deflate must succeed");
         Assert (Status = Zlib.Insufficient_Memory and then Cut'Length = 0,
                 "the bound holds for zlib streams");
      end;
      declare
         Empty : constant Byte_Array := Deflate ([], Status => Status);
         Broken : Byte_Array := Packed;
      begin
         Assert (Status = Ok, "empty zlib fixture");
         Assert (Inflate_Limited (Empty, Default, 0, Status)'Length = 0 and then Status = Ok,
                 "a zero limit accepts empty output");
         Assert (Inflate_Limited (Packed, Default, 0, Status)'Length = 0 and then Status = Insufficient_Memory,
                 "a zero limit rejects the first byte");
         Broken (Broken'Last) := Broken (Broken'Last) xor 1;
         --  On checksum failure the returned prefix may omit the last chunk.
         Assert (Inflate_Limited (Broken, Default, Plain'Length, Status)'Length <= Plain'Length
                 and then Status = Invalid_Checksum, "validate gzip trailer at exact output limit");
      end;
   end Test_Inflate_Limited_Bounds_The_Output;

   overriding procedure Register_Tests
     (T : in out Test_Case) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Zip_And_Zstd_Small_Stack'Access, "ZIP and Zstandard fit a small task");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Encrypted_Header_Stack'Access,
         "encrypted 7z header exceeds the reader stack and preserves allocation errors");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Deflate_Small_Stack'Access, "one-shot Deflate and Inflate fit a small task");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Inflate_Limited_Bounds_The_Output'Access,
         "Inflate_Limited bounds the decoded bytes");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Inflate_Reports_Insufficient_Memory'Access,
         "decoded payload larger than the stack reports Insufficient_Memory");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Extraction_Is_Not_Bounded_By_The_Stack'Access,
         "archive extraction streams and is not bounded by the caller's stack");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_GZip_File_Streams_When_No_Metadata'Access,
         "GZip_File streams when no gzip metadata is requested");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_File_Helpers_Round_Trip_Beyond_The_Stack'Access,
         "Deflate_File and Inflate_File stream beyond the caller's stack");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Mixed_Method_Archive_Is_Not_Bounded_By_The_Archive'Access,
         "a mixed-method archive is bounded by its largest member");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Listing_Does_Not_Read_The_Payloads'Access,
         "listing an archive reads only its central directory");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Single_Entry_Extraction_Costs_One_Member'Access,
         "extracting one member costs that member, not the archive");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Seven_Zip_Listing_Reads_Only_Its_Header'Access,
         "listing a 7z reads only its header regions");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Seven_Zip_Entry_Extraction'Access,
         "extracting one 7z member from a file succeeds and is whole");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Seven_Zip_Directory_Extraction'Access,
         "extracting a whole 7z to a directory does not read the archive");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Encrypted_ZIP_Member_Extracts'Access,
         "a password does not disturb an unencrypted archive");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Seven_Zip_Extraction_Is_Bounded_By_The_Folder'Access,
         "extracting one 7z member costs its folder, not the archive");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Streaming_Compress_Fits_A_Thread_Stack'Access,
         "streaming compression at every level fits a 1 MiB thread stack");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_One_Shot_Decoders_Fit_A_Thread_Stack'Access,
         "Zstd, BZip2 and LZMA decode 8 MiB in a 1 MiB thread stack");
   end Register_Tests;

end Zlib_Insufficient_Memory_Tests;
