with Zlib.LZ4_Decoder;
with Zlib.Check_Parallel_Jobs;
with Zlib.Heap_Bytes;
with Ada.Strings.Unbounded;
with Ada.Directories;
with Interfaces;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with AUnit.Assertions; use AUnit.Assertions;
with Zlib;

package body Zlib_Streaming_File_Tests is
   use type Zlib.Byte;
   use type Zlib.XZ_Filter_Kind;
   use type Zlib.Status_Code;
   use type Interfaces.Unsigned_64;

   package SIO renames Ada.Streams.Stream_IO;

   overriding function Name
     (T : Test_Case)
      return AUnit.Message_String
   is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib streaming file API");
   end Name;

   procedure Delete_If_Exists
     (Path : String)
   is
   begin
      if Ada.Directories.Exists (Path) then
         Ada.Directories.Delete_File (Path);
      end if;
   end Delete_If_Exists;

   procedure Delete_Directory_If_Exists
     (Path : String)
   is
   begin
      if Ada.Directories.Exists (Path) then
         Ada.Directories.Delete_Directory (Path);
      end if;
   exception
      when others =>
         null;
   end Delete_Directory_If_Exists;

   procedure Write_Bytes
     (Path : String;
      Data : Zlib.Byte_Array)
   is
      File : SIO.File_Type;
   begin
      SIO.Create (File, SIO.Out_File, Path);

      if Data'Length > 0 then
         declare
            Buffer : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Data'Length));
         begin
            for I in Data'Range loop
               Buffer
                 (Ada.Streams.Stream_Element_Offset (I - Data'First + 1)) :=
                   Ada.Streams.Stream_Element (Data (I));
            end loop;

            SIO.Write (File, Buffer);
         end;
      end if;

      SIO.Close (File);
   end Write_Bytes;

   function Read_Bytes
     (Path : String)
      return Zlib.Byte_Array
   is
      File : SIO.File_Type;
   begin
      SIO.Open (File, SIO.In_File, Path);

      declare
         Size : constant Natural := Natural (SIO.Size (File));
      begin
         if Size = 0 then
            SIO.Close (File);

            declare
               Empty : constant Zlib.Byte_Array (1 .. 0) := [others => 0];
            begin
               return Empty;
            end;
         end if;

         declare
            Buffer : Ada.Streams.Stream_Element_Array
              (1 .. Ada.Streams.Stream_Element_Offset (Size));
            Last   : Ada.Streams.Stream_Element_Offset;
         begin
            SIO.Read (File, Buffer, Last);
            SIO.Close (File);

            declare
               Result : Zlib.Byte_Array (1 .. Size);
            begin
               for I in Result'Range loop
                  Result (I) :=
                    Zlib.Byte (Buffer (Ada.Streams.Stream_Element_Offset (I)));
               end loop;

               return Result;
            end;
         end;
      end;
   end Read_Bytes;

   function Pattern_Data
     (Length : Positive)
      return Zlib.Byte_Array
   is
      Result : Zlib.Byte_Array (1 .. Length);
   begin
      for I in Result'Range loop
         Result (I) := Zlib.Byte ((I * 37 + I / 3) mod 256);
      end loop;

      return Result;
   end Pattern_Data;

   function Binary_Data
      return Zlib.Byte_Array
   is
   begin
      return Zlib.Byte_Array'
        (1  => 0,
         2  => 1,
         3  => 2,
         4  => 127,
         5  => 128,
         6  => 200,
         7  => 255,
         8  => 0,
         9  => 42,
         10 => 254,
         11 => 16#80#,
         12 => 16#FF#);
   end Binary_Data;

   procedure Assert_Equal
     (Actual   : Zlib.Byte_Array;
      Expected : Zlib.Byte_Array;
      Message  : String)
   is
   begin
      Assert
        (Actual'Length = Expected'Length,
         Message & ": byte length mismatch");

      for I in Expected'Range loop
         Assert
           (Actual (Actual'First + I - Expected'First) = Expected (I),
            Message & ": byte mismatch");
      end loop;
   end Assert_Equal;

   procedure Test_Zlib_Streaming_File_Roundtrip (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Plain_Path      : constant String := "zlib_streaming_file_plain.bin";
      Compressed_Path : constant String := "zlib_streaming_file_plain.z";
      Inflated_Path   : constant String := "zlib_streaming_file_plain.out";
      Input           : constant Zlib.Byte_Array := Pattern_Data (70_000);
      Status          : Zlib.Status_Code;
   begin
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
      Write_Bytes (Plain_Path, Input);

      Zlib.Deflate_File_Streaming
        (Input_Path  => Plain_Path,
         Output_Path => Compressed_Path,
         Header      => Zlib.Zlib_Header,
         Mode        => Zlib.Auto,
         Status      => Status);
      Assert (Status = Zlib.Ok, "Deflate_File_Streaming zlib must succeed");

      Zlib.Inflate_File_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Inflated_Path,
         Header      => Zlib.Zlib_Header,
         Status      => Status);
      Assert (Status = Zlib.Ok, "Inflate_File_Streaming zlib must succeed");

      Assert_Equal (Read_Bytes (Inflated_Path), Input, "zlib streaming file roundtrip");

      --  Held open elsewhere in the program -- another task reading it --
      --  the input is read all the same: the run time refuses a second
      --  open of a file under its default form.
      declare
         Held : Ada.Streams.Stream_IO.File_Type;
      begin
         Delete_If_Exists (Inflated_Path);
         Ada.Streams.Stream_IO.Open (Held, Ada.Streams.Stream_IO.In_File, Compressed_Path);
         Zlib.Inflate_File_Streaming
           (Input_Path  => Compressed_Path,
            Output_Path => Inflated_Path,
            Header      => Zlib.Zlib_Header,
            Status      => Status);
         Ada.Streams.Stream_IO.Close (Held);
         Assert (Status = Zlib.Ok, "Inflate_File_Streaming must read an input held open elsewhere");
      end;
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
   end Test_Zlib_Streaming_File_Roundtrip;

   procedure Test_GZip_Streaming_File_Roundtrip (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Plain_Path      : constant String := "zlib_streaming_file_gzip_plain.bin";
      Compressed_Path : constant String := "zlib_streaming_file_plain.gz";
      Inflated_Path   : constant String := "zlib_streaming_file_gzip_plain.out";
      Input           : constant Zlib.Byte_Array := Binary_Data;
      Status          : Zlib.Status_Code;
   begin
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
      Write_Bytes (Plain_Path, Input);

      Zlib.GZip_File_Streaming
        (Input_Path  => Plain_Path,
         Output_Path => Compressed_Path,
         Mode        => Zlib.Fixed,
         Status      => Status);
      Assert (Status = Zlib.Ok, "GZip_File_Streaming must succeed");

      Zlib.Inflate_File_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Inflated_Path,
         Header      => Zlib.GZip,
         Status      => Status);
      Assert (Status = Zlib.Ok, "Inflate_File_Streaming gzip must succeed");

      Assert_Equal (Read_Bytes (Inflated_Path), Input, "gzip streaming file roundtrip");
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
   end Test_GZip_Streaming_File_Roundtrip;

   procedure Test_Raw_Streaming_File_Roundtrip (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Plain_Path      : constant String := "zlib_streaming_file_raw_plain.bin";
      Compressed_Path : constant String := "zlib_streaming_file_plain.raw";
      Inflated_Path   : constant String := "zlib_streaming_file_raw_plain.out";
      Input           : constant Zlib.Byte_Array := Pattern_Data (4_096);
      Status          : Zlib.Status_Code;
   begin
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
      Write_Bytes (Plain_Path, Input);

      Zlib.Deflate_Raw_File_Streaming
        (Input_Path  => Plain_Path,
         Output_Path => Compressed_Path,
         Mode        => Zlib.Dynamic,
         Status      => Status);
      Assert (Status = Zlib.Ok, "Deflate_Raw_File_Streaming must succeed");

      Zlib.Inflate_File_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Inflated_Path,
         Header      => Zlib.Raw_Deflate,
         Status      => Status);
      Assert (Status = Zlib.Ok, "Inflate_File_Streaming raw must succeed");

      Assert_Equal (Read_Bytes (Inflated_Path), Input, "raw streaming file roundtrip");
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
   end Test_Raw_Streaming_File_Roundtrip;

   function Dictionary_Data
      return Zlib.Byte_Array
   is
   begin
      return [104, 101, 108, 108, 111, 32, 119, 111, 114, 108, 100,
              32, 112, 114, 101, 102, 105, 120, 45, 115, 117, 102,
              102, 105, 120];
   end Dictionary_Data;

   function Dictionary_Payload
      return Zlib.Byte_Array
   is
   begin
      return [104, 101, 108, 108, 111, 45, 104, 101, 108, 108, 111,
              45, 119, 111, 114, 108, 100];
   end Dictionary_Payload;

   procedure Test_Dictionary_Streaming_File_Roundtrip
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Plain_Path      : constant String := "zlib_streaming_dict_plain.bin";
      Compressed_Path : constant String := "zlib_streaming_dict.z";
      Inflated_Path   : constant String := "zlib_streaming_dict.out";
      Input           : constant Zlib.Byte_Array := Dictionary_Payload;
      Dict            : constant Zlib.Byte_Array := Dictionary_Data;
      Status          : Zlib.Status_Code;
   begin
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
      Write_Bytes (Plain_Path, Input);

      Zlib.Deflate_File_With_Dictionary_Streaming
        (Input_Path  => Plain_Path,
         Output_Path => Compressed_Path,
         Dictionary  => Dict,
         Mode        => Zlib.Auto,
         Status      => Status);
      Assert
        (Status = Zlib.Ok,
         "Deflate_File_With_Dictionary_Streaming must succeed");

      Zlib.Inflate_File_With_Dictionary_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Inflated_Path,
         Dictionary  => Dict,
         Status      => Status);
      Assert
        (Status = Zlib.Ok,
         "Inflate_File_With_Dictionary_Streaming must succeed");

      Assert_Equal
        (Read_Bytes (Inflated_Path), Input,
         "dictionary streaming file roundtrip");
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
   end Test_Dictionary_Streaming_File_Roundtrip;

   procedure Test_Dictionary_Streaming_File_Wrong_Dictionary
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Plain_Path      : constant String := "zlib_streaming_dict_wrong_plain.bin";
      Compressed_Path : constant String := "zlib_streaming_dict_wrong.z";
      Inflated_Path   : constant String := "zlib_streaming_dict_wrong.out";
      Input           : constant Zlib.Byte_Array := Dictionary_Payload;
      Dict            : constant Zlib.Byte_Array := Dictionary_Data;
      Wrong           : constant Zlib.Byte_Array := [1 => 1, 2 => 2, 3 => 3];
      Status          : Zlib.Status_Code;
   begin
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
      Write_Bytes (Plain_Path, Input);

      Zlib.Deflate_File_With_Dictionary_Streaming
        (Input_Path  => Plain_Path,
         Output_Path => Compressed_Path,
         Dictionary  => Dict,
         Mode        => Zlib.Fixed,
         Status      => Status);
      Assert
        (Status = Zlib.Ok,
         "dictionary streaming compression fixture must succeed");

      Zlib.Inflate_File_With_Dictionary_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Inflated_Path,
         Dictionary  => Wrong,
         Status      => Status);
      Assert
        (Status = Zlib.Invalid_Checksum,
         "wrong streaming file dictionary must fail deterministically");

      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
   end Test_Dictionary_Streaming_File_Wrong_Dictionary;

   procedure Test_Inflate_Streaming_Zlib_Fixture (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Compressed_Path : constant String := "zlib_streaming_file_fixture.z";
      Inflated_Path   : constant String := "zlib_streaming_file_fixture_zlib.out";
      Input           : constant Zlib.Byte_Array := Pattern_Data (333);
      Status          : Zlib.Status_Code;
      Compressed      : constant Zlib.Byte_Array := Zlib.Deflate (Input, Zlib.Dynamic, Status);
   begin
      Assert (Status = Zlib.Ok, "one-shot zlib fixture creation must succeed");
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
      Write_Bytes (Compressed_Path, Compressed);

      Zlib.Inflate_File_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Inflated_Path,
         Header      => Zlib.Zlib_Header,
         Status      => Status);
      Assert (Status = Zlib.Ok, "Inflate_File_Streaming zlib fixture must succeed");
      Assert_Equal (Read_Bytes (Inflated_Path), Input, "zlib streaming fixture inflate");
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
   end Test_Inflate_Streaming_Zlib_Fixture;

   procedure Test_Inflate_Streaming_Raw_Fixture (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Compressed_Path : constant String := "zlib_streaming_file_fixture.raw";
      Inflated_Path   : constant String := "zlib_streaming_file_fixture_raw.out";
      Input           : constant Zlib.Byte_Array := Pattern_Data (333);
      Status          : Zlib.Status_Code;
      Compressed      : constant Zlib.Byte_Array := Zlib.Deflate_Raw (Input, Zlib.Fixed, Status);
   begin
      Assert (Status = Zlib.Ok, "one-shot raw fixture creation must succeed");
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
      Write_Bytes (Compressed_Path, Compressed);

      Zlib.Inflate_File_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Inflated_Path,
         Header      => Zlib.Raw_Deflate,
         Status      => Status);
      Assert (Status = Zlib.Ok, "Inflate_File_Streaming raw fixture must succeed");
      Assert_Equal (Read_Bytes (Inflated_Path), Input, "raw streaming fixture inflate");
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
   end Test_Inflate_Streaming_Raw_Fixture;

   procedure Test_Inflate_Streaming_GZip_Fixture (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Compressed_Path : constant String := "zlib_streaming_file_fixture.gz";
      Inflated_Path   : constant String := "zlib_streaming_file_fixture.out";
      Input           : constant Zlib.Byte_Array := Pattern_Data (257);
      Status          : Zlib.Status_Code;
      Compressed      : constant Zlib.Byte_Array := Zlib.GZip (Input, Zlib.Stored, Status);
   begin
      Assert (Status = Zlib.Ok, "one-shot gzip fixture creation must succeed");
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
      Write_Bytes (Compressed_Path, Compressed);

      Zlib.Inflate_File_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Inflated_Path,
         Header      => Zlib.GZip,
         Status      => Status);
      Assert (Status = Zlib.Ok, "Inflate_File_Streaming gzip fixture must succeed");
      Assert_Equal (Read_Bytes (Inflated_Path), Input, "gzip streaming fixture inflate");
      Delete_If_Exists (Compressed_Path);
      Delete_If_Exists (Inflated_Path);
   end Test_Inflate_Streaming_GZip_Fixture;

   procedure Test_Streaming_File_Missing_Input (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Status : Zlib.Status_Code;
   begin
      Delete_If_Exists ("zlib_streaming_missing_input.z");
      Delete_If_Exists ("zlib_streaming_missing_output.bin");

      Zlib.Inflate_File_Streaming
        (Input_Path  => "zlib_streaming_missing_input.z",
         Output_Path => "zlib_streaming_missing_output.bin",
         Header      => Zlib.Zlib_Header,
         Status      => Status);
      Assert (Status = Zlib.Input_File_Error, "missing streaming inflate input must map to Input_File_Error");

      Zlib.Deflate_File_Streaming
        (Input_Path  => "zlib_streaming_missing_input.z",
         Output_Path => "zlib_streaming_missing_output.bin",
         Header      => Zlib.Zlib_Header,
         Status      => Status);
      Assert (Status = Zlib.Input_File_Error, "missing streaming compression input must map to Input_File_Error");
   end Test_Streaming_File_Missing_Input;

   procedure Test_Streaming_File_Output_Create_Failure (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Plain_Path      : constant String := "zlib_streaming_output_failure_plain.bin";
      Compressed_Path : constant String := "zlib_streaming_output_failure.z";
      Output_Dir      : constant String := "zlib_streaming_output_failure_dir";
      Input           : constant Zlib.Byte_Array := Binary_Data;
      Status          : Zlib.Status_Code;
      Compressed      : constant Zlib.Byte_Array := Zlib.Deflate (Input, Zlib.Stored, Status);
   begin
      Assert (Status = Zlib.Ok, "output failure fixture compression must succeed");
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
      Delete_Directory_If_Exists (Output_Dir);

      Write_Bytes (Plain_Path, Input);
      Write_Bytes (Compressed_Path, Compressed);
      Ada.Directories.Create_Directory (Output_Dir);

      Zlib.Deflate_File_Streaming
        (Input_Path  => Plain_Path,
         Output_Path => Output_Dir,
         Header      => Zlib.Zlib_Header,
         Status      => Status);
      Assert (Status = Zlib.Output_File_Error, "streaming compression output directory must map to Output_File_Error");

      Zlib.Inflate_File_Streaming
        (Input_Path  => Compressed_Path,
         Output_Path => Output_Dir,
         Header      => Zlib.Zlib_Header,
         Status      => Status);
      Assert (Status = Zlib.Output_File_Error, "streaming inflate output directory must map to Output_File_Error");

      Delete_Directory_If_Exists (Output_Dir);
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Compressed_Path);
   end Test_Streaming_File_Output_Create_Failure;

   procedure Test_Streaming_File_Invalid_Input (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Bad_Path : constant String := "zlib_streaming_invalid.z";
      Out_Path : constant String := "zlib_streaming_invalid.out";
      Bad      : constant Zlib.Byte_Array := [1 => 1, 2 => 2, 3 => 3, 4 => 4];
      Status   : Zlib.Status_Code;
   begin
      Delete_If_Exists (Bad_Path);
      Delete_If_Exists (Out_Path);
      Write_Bytes (Bad_Path, Bad);

      Zlib.Inflate_File_Streaming
        (Input_Path  => Bad_Path,
         Output_Path => Out_Path,
         Header      => Zlib.Zlib_Header,
         Status      => Status);
      Assert (Status /= Zlib.Ok, "invalid streaming compressed input must not return Ok");
      Delete_If_Exists (Bad_Path);
      Delete_If_Exists (Out_Path);
   end Test_Streaming_File_Invalid_Input;

   procedure Test_Standalone_Codec_File_To_Consumer
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Input       : constant Zlib.Byte_Array := Binary_Data;
      Plain_Path  : constant String := "zlib_streaming_consumer.plain";
      Bz_Path     : constant String := "zlib_streaming_consumer.bz2";
      Zst_Path    : constant String := "zlib_streaming_consumer.zst";
      Xz_Path     : constant String := "zlib_streaming_consumer.xz";
      Status      : Zlib.Status_Code;
      Decoded     : Interfaces.Unsigned_64;
      Output      : Zlib.Byte_Array (1 .. 64) := [others => 0];
      Output_Last : Natural := 0;

      procedure Reset_Output is
      begin
         Output := [others => 0];
         Output_Last := 0;
      end Reset_Output;

      procedure Capture
        (Bytes    : Zlib.Byte_Array;
         Continue : in out Boolean)
      is
      begin
         for B of Bytes loop
            Output_Last := Output_Last + 1;
            Output (Output_Last) := B;
         end loop;
         Continue := True;
      end Capture;

      procedure Check_Output (Label : String) is
      begin
         Assert (Status = Zlib.Ok, Label & " status");
         Assert
           (Decoded = Interfaces.Unsigned_64 (Input'Length),
            Label & " decoded size");
         Assert_Equal
           (Output (Output'First .. Output'First + Input'Length - 1),
            Input,
            Label & " payload");
      end Check_Output;

   begin
      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Bz_Path);
      Delete_If_Exists (Zst_Path);
      Delete_If_Exists (Xz_Path);
      Write_Bytes (Plain_Path, Input);

      Zlib.BZip2_File (Plain_Path, Bz_Path, 1_024, Status);
      Assert (Status = Zlib.Ok, "bzip2 file encode");

      Zlib.Zstd_File (Plain_Path, Zst_Path, 1_024, Status);
      Assert (Status = Zlib.Ok, "zstd file encode");

      Zlib.XZ_LZMA2_File (Plain_Path, Xz_Path, 1_024, Status);
      Assert (Status = Zlib.Ok, "xz file encode");

      Reset_Output;
      Zlib.BZip2_File_To_Consumer
        (Bz_Path, 1_024, Capture'Access, Decoded, Status);
      Check_Output ("bzip2 file-to-consumer");

      Reset_Output;
      Zlib.Zstd_File_To_Consumer
        (Zst_Path, 1_024, Capture'Access, Decoded, Status);
      Check_Output ("zstd file-to-consumer");

      Reset_Output;
      Zlib.XZ_File_To_Consumer
        (Xz_Path, 1_024, Capture'Access, Decoded, Status);
      Check_Output ("xz file-to-consumer");
      Reset_Output;
      Zlib.BZip2_File_To_Consumer (Bz_Path, 1_024, 1, Capture'Access, Decoded, Status);
      Assert (Status = Zlib.Insufficient_Memory and then Decoded = 0, "bzip2 output limit");
      Zlib.XZ_File_To_Consumer (Xz_Path, 1_024, 1, Capture'Access, Decoded, Status);
      Assert (Status = Zlib.Insufficient_Memory and then Decoded = 0, "xz output limit");

      Reset_Output;
      Zlib.BZip2_File_To_Consumer
        (Bz_Path, 1, Capture'Access, Decoded, Status);
      Assert
        (Status = Zlib.Input_File_Error and then Decoded = 0,
         "bzip2 file-to-consumer rejects input over cap");

      Zlib.Zstd_File (Plain_Path, Zst_Path, 1, Status);
      Assert
        (Status = Zlib.Input_File_Error,
         "zstd file encoder rejects input over cap");

      Delete_If_Exists (Plain_Path);
      Delete_If_Exists (Bz_Path);
      Delete_If_Exists (Zst_Path);
      Delete_If_Exists (Xz_Path);
   end Test_Standalone_Codec_File_To_Consumer;

   procedure Test_XZ_Streams (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Zlib.Byte_Array;
      Plain : constant Zlib.Byte_Array (0 .. 4) := [2, 4, 6, 8, 10];
      Status : Zlib.Status_Code;

      procedure Check_Indexed is
         use Zlib;
         subtype U64 is Interfaces.Unsigned_64;
         Work : XZ_Workspace;
         Data : constant Heap_Bytes.Holder := Heap_Bytes.Create (17, 150_123);
         Source : Byte_Array renames Data.Data.all;
         use type Interfaces.Unsigned_32;
         Seed : Interfaces.Unsigned_32 := 1;
      begin
         for B of Source loop
            Seed := Seed * 1_664_525 + 1_013_904_223;
            B := Byte (Interfaces.Shift_Right (Seed, 24));
         end loop;
         for Level in 1 .. 9 loop
            declare
               Last : constant Natural := (if Level = 9 then Source'Last else 10_000);
               Options : constant XZ_Options := (Level, 11 + Level);
               Image : constant Byte_Array := XZ_LZMA2 (Source (17 .. Last), Work, Status, Options);
            begin
               Assert (Status = Ok and then Image (Image'First + 16) = Byte (2 * (Level - 1)), "XZ dictionary");
               Assert (XZ (Image, Status) = Source (17 .. Last) and then Status = Ok, "XZ random" & Level'Image);
            end;
         end loop;
         Source (75_017 .. 150_016) := Source (17 .. 75_016);
         declare
            Image : constant Byte_Array := XZ_LZMA2 (Source, Work, Status, (7, 24));
         begin
            Assert (Status = Ok and then Image'Length < 80_000, "XZ history across stored chunks");
            Assert (XZ (Image, Status) = Source and then Status = Ok, "XZ distant repeats");
         end;
         Source := [others => 42];
         declare
            A : constant Byte_Array := XZ_LZMA2 (Source, Work, Status, (6, 20), Check => XZ_SHA256);
            B : constant Byte_Array := XZ_LZMA2 (Plain, Work, Status, Check => XZ_CRC64);
            Image : Byte_Array := A & Byte_Array'[0, 0, 0, 0] & B;
            N : constant Natural := Source'Length;
         begin
            Assert (Status = Ok and then A'Length < 256, "XZ long repetition across 64 KiB");
            Assert (XZ (Image, N + 5, Status, 2) = Source & Plain and then Status = Ok, "XZ parallel");
            Assert (XZ (Image, N + 4, Status, 2)'Length = 0 and then Status = Insufficient_Memory, "XZ full cap");
            Assert (XZ_Read_Range (Image, U64 (N - 2), 5, Status, 2, N) = [42, 42, 2, 4, 6]
                    and then Status = Ok, "XZ range across padding");
            Assert (XZ_Read_Range (Image, U64 (N), 5, Status, 2, 5) = Plain and then Status = Ok, "XZ skip");
            Assert (XZ_Read_Range (Image, 1, 1, Status, 1, N - 1)'Length = 0
                    and then Status = Insufficient_Memory, "XZ block limit");
            Assert (XZ_Read_Range (Image, U64 (N + 5), 0, Status)'Length = 0 and then Status = Ok, "XZ EOF");
            Assert (XZ_Read_Range (Image, U64'Last, 1, Status)'Length = 0
                    and then Status = Invalid_Header, "XZ offset overflow");
            declare
               Path : constant String := "indexed-xz-test.xz";
               Table : XZ_Seek_Index;
               function Stop return Boolean is (True);
            begin
               Write_Bytes (Path, Image);
               Assert (XZ_Read_File_Range (Path, U64 (N), 5, Status) = Plain and then Status = Ok, "XZ file");
               XZ_Open_Index (Table, Path, Status, 32);
               Assert (Status = Insufficient_Memory, "XZ index budget");
               XZ_Open_Index (Table, Path, Status, 4_194_304);
               Assert (Status = Ok and then XZ_Indexed_Size (Table) = U64 (N + 5), "XZ open");
               for J in 1 .. 3 loop
                  Assert (XZ_Read_Indexed (Table, U64 (N - 1), 3, Status, 2) = [42, 2, 4]
                          and then Status = Ok, "XZ repeat read");
               end loop;
               Assert (XZ_Read_Indexed (Table, 0, 1, Status, Cancel => Stop'Access)'Length = 0
                       and then Status = Cancelled, "XZ indexed cancel");
               XZ_Close_Index (Table);
               XZ_Close_Index (Table);
               Assert (XZ_Read_Indexed (Table, 0, 0, Status)'Length = 0
                       and then Status = Invalid_Header, "XZ closed");
               Delete_If_Exists (Path);
               Assert (XZ_Read_Range (Image, 0, 1, Status, Max_Memory_Bytes => 100_000)'Length = 0
                       and then Status = Insufficient_Memory, "XZ history budget");
            end;
            Image (Image'First + 24) := 0;
            Assert (XZ_Read_Range (Image, U64 (N), 5, Status) = Plain and then Status = Ok, "XZ skip damaged block");
            Assert (XZ (Image, N + 5, Status, 2)'Length = 0 and then Status /= Ok, "XZ reject damaged block");
            Image (Image'Last - 12) := Image (Image'Last - 12) xor 1;
            Assert (XZ_Read_Range (Image, 0, 0, Status)'Length = 0 and then Status = Invalid_Checksum, "XZ index");
         end;
      end Check_Indexed;

      procedure Check_Quotas is
         Image : Zlib.Byte_Array := Zlib.XZ_LZMA2 (Plain, Zlib.XZ_None, Status);
         First : constant Natural := Image'First + 12;
         Cursor, Received : Natural;
         Total : Interfaces.Unsigned_64;

         procedure Supply (B : out Zlib.Byte_Array; Count : out Natural) is
         begin
            Count := 0;
            if Cursor <= Image'Last then
               B (B'First) := Image (Cursor);
               Cursor := Cursor + 1;
               Count := 1;
            end if;
         end Supply;

         procedure Consume (B : Zlib.Byte_Array; Continue : in out Boolean) is
         begin
            Received := Received + B'Length;
            Continue := True;
         end Consume;

         procedure Run (Block, Index : Natural; Expected : Zlib.Status_Code) is
         begin
            Cursor := Image'First;
            Received := 0;
            Zlib.XZ_Decompress_Stream (Supply'Access, Consume'Access, 5, Total, Status, Block, Index);
            Assert (Status = Expected, "XZ quota status " & Status'Image);
            if Expected = Zlib.Ok then
               Assert (Total = 5 and then Received = 5, "XZ exact quotas");
            else
               Assert (Cursor = First + 12 and then Received = 0 and then Total = 0,
                       "XZ must stop before fetching the first LZMA2 byte");
            end if;
         end Run;
      begin
         Assert (Status = Zlib.Ok, "XZ quota fixture");
         --  Insert an optional decoded size in the existing header padding.
         --  Gzip's trailer gives the little-endian CRC32 of the changed header.
         Image (First .. First + 7) := [2, 128, 5, 16#21#, 1, 22, 0, 0];
         declare
            GZ : constant Zlib.Byte_Array := Zlib.GZip (Image (First .. First + 7), Status => Status);
         begin
            Assert (Status = Zlib.Ok, "XZ header CRC");
            Image (First + 8 .. First + 11) := GZ (GZ'Last - 7 .. GZ'Last - 4);
         end;
         Run (5, 8, Zlib.Ok);
         Run (4, 8, Zlib.Insufficient_Memory);
         Run (5, 7, Zlib.Insufficient_Memory);
      end Check_Quotas;
   begin
      Check_Quotas;
      Check_Indexed;
      for Check in Zlib.XZ_Check loop
         declare
            Packed : constant Zlib.Byte_Array := Zlib.XZ_LZMA2 (Plain, Check, Status);
            Image : constant Zlib.Byte_Array := Packed & Zlib.Byte_Array'[0, 0, 0, 0] & Packed;
         begin
            Assert (Status = Zlib.Ok, "XZ encode");
            Assert (Zlib.XZ (Image, 10, Status) = Plain & Plain and then Status = Zlib.Ok,
                    "XZ combined " & Check'Image);
            Assert (Zlib.XZ (Image, 9, Status)'Length = 0 and then Status = Zlib.Insufficient_Memory, "XZ limit");
         end;
      end loop;
      declare
         Code : constant Zlib.Byte_Array := [16#E8#, 1, 0, 0, 0, 16#E8#, 2, 0, 0, 0];
         Filters : constant Zlib.XZ_Filter_Array (3 .. 4) :=
           [(Zlib.XZ_X86, 1, 16#FFFF_FFFC#), (Zlib.XZ_Delta, 2, 0)];
         Image : constant Zlib.Byte_Array := Zlib.XZ_LZMA2 (Code, Filters, Zlib.XZ_CRC64, Status);
      begin
         Assert (Status = Zlib.Ok, "offset encoding");
         Assert (Zlib.XZ (Image, Code'Length, Status) = Code and then Status = Zlib.Ok, "offset filter chain");
         for Kind in Zlib.XZ_Filter_Kind loop
            if Kind /= Zlib.XZ_X86 then
               Assert (Zlib.XZ_LZMA2 (Code, [(Kind, 1, 1)], Zlib.XZ_None, Status)'Length = 0
                       and then Status = Zlib.Unsupported_Method, "invalid origin " & Kind'Image);
            end if;
         end loop;
      end;
      declare
         --  JAL, AUIPC/JALR, a synthetic converted pair and a short tail.
         Code : constant Zlib.Byte_Array (5 .. 28) :=
           [16#EF#, 0, 0, 0, 16#97#, 0, 0, 0, 16#E7#, 16#80#, 0, 0,
            16#17#, 16#31#, 0, 8, 1, 2, 3, 4, 16#EF#, 0, 0, 0];
      begin
         for Kind in Zlib.XZ_Filter_Kind loop
            declare
               Filters : constant Zlib.XZ_Filter_Array :=
                 [(Zlib.XZ_RISCV, 1, 16#FFFF_FFF0#), (Kind, 1, 0), (Zlib.XZ_Delta, 3, 0)];
               Image : constant Zlib.Byte_Array := Zlib.XZ_LZMA2 (Code, Filters, Zlib.XZ_CRC64, Status);
            begin
               Assert (Status = Zlib.Ok, "RISC-V chain encode " & Kind'Image);
               Assert (Zlib.XZ (Image, Code'Length, Status) = Code and then Status = Zlib.Ok,
                       "RISC-V chain decode " & Kind'Image);
            end;
         end loop;
      end;
   end Test_XZ_Streams;

   procedure Test_Codec_Writers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Zlib.Byte_Array;
      use Ada.Strings.Unbounded;
      Status : Zlib.Status_Code;
      Store : constant Zlib.Heap_Bytes.Holder := Zlib.Heap_Bytes.Create (0, 131_075);
      Plain : Zlib.Byte_Array renames Store.Data.all;
      File : constant String := "codec-writer.input";
      Serial : constant String := "codec-writer.zip";
      Parallel : constant String := "codec-worker.zip";
      Names : constant Zlib.Text_Array := [To_Unbounded_String ("a"), To_Unbounded_String ("b")];
      Paths : constant Zlib.Text_Array := [1 .. 2 => To_Unbounded_String (File)];
      Methods : constant Zlib.ZIP_Method_Array (4 .. 5) := [Zlib.ZIP_Zstandard, Zlib.ZIP_BZip2];

      procedure Check_LZ4_Preset is
         ID : constant Interfaces.Unsigned_32 := 16#FA31_B007#;
         Seed : Zlib.Byte_Array (12 .. 1_035);
         State : Interfaces.Unsigned_32 := 23;
         use type Interfaces.Unsigned_32;
      begin
         for B of Seed loop
            State := 1_664_525 * State + 1_013_904_223;
            B := Zlib.Byte (Interfaces.Shift_Right (State, 24));
         end loop;
         for Linked in Boolean loop
            declare
               Options : constant Zlib.LZ4_Options := (Linked, True, True, Seed'Length);
               Frame : constant Zlib.Byte_Array := Zlib.LZ4_Compress (Seed, Status, Options, Seed, ID);
               Wrong : Zlib.Byte_Array := Seed;
            begin
               Assert (Status = Zlib.Ok and then Frame'Length < 100, "LZ4 must reference preset");
               Assert (Zlib.LZ4 (Frame, Status, Seed'Length, Seed, ID) = Seed and then Status = Zlib.Ok,
                       "LZ4 preset round trip");
               Assert (Zlib.LZ4 (Frame, Status)'Length = 0 and then Status = Zlib.Unsupported_Preset_Dictionary,
                       "missing LZ4 dictionary");
               Assert (Zlib.LZ4 (Frame, Status, Seed'Length, Seed, ID + 1)'Length = 0
                       and then Status = Zlib.Unsupported_Preset_Dictionary, "wrong LZ4 ID");
               Wrong (Wrong'First) := Wrong (Wrong'First) xor 1;
               Assert (Zlib.LZ4 (Frame, Status, Seed'Length, Wrong, ID)'Length = 0
                       and then Status = Zlib.Invalid_Checksum, "wrong dictionary content");
            end;
         end loop;
      end Check_LZ4_Preset;

      procedure Check_Stream (Image : Zlib.Byte_Array; Brotli, Stop : Boolean) is
         Cursor : Natural := Image'First;
         Offset : Natural := 0;
         Count : Interfaces.Unsigned_64;
         Calls : Natural := 0;
         procedure Read (Bytes : out Zlib.Byte_Array; Count : out Natural) is
         begin
            Count := Boolean'Pos (Cursor <= Image'Last);
            if Count = 1 then
               Bytes (Bytes'First) := Image (Cursor);
               Cursor := Cursor + 1;
            end if;
         end Read;
         procedure Consume (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
         begin
            Assert (Bytes = Plain (Offset .. Offset + Bytes'Length - 1), "stream chunk mismatch");
            Offset := Offset + Bytes'Length;
            Calls := Calls + 1;
            Continue := not Stop;
         end Consume;
      begin
         if Brotli then
            Zlib.Brotli_Decompress_Stream (Read'Access, Consume'Access, Plain'Length, Count, Status);
         else
            Zlib.LZ4_Decompress_Stream (Read'Access, Consume'Access, Plain'Length, Count, Status);
         end if;
         Assert (Status = Zlib.Ok and then Count = Interfaces.Unsigned_64 (Offset), "stream byte accounting");
         if Stop then
            Assert (Calls = 1 and then Cursor <= Image'Last, "stopped before input ended");
         else
            Assert (Calls > 1 and then Offset = Plain'Length, "incremental delivery");
         end if;
      end Check_Stream;

      function Abort_Job return Boolean is (True);

      procedure Check_Raw (Mode : Zlib.Compression_Mode; Workers : Zlib.Compression_Workers) is
         Room : constant Zlib.Heap_Bytes.Holder := Zlib.Heap_Bytes.Create (1, Zlib.Deflate_Raw_Bound (Plain'Length));
         Sent, Used : Natural := 0;
         procedure Read (B : out Zlib.Byte_Array; Count : out Natural) is
         begin
            Count := Natural'Min (Natural'Min (B'Length, 19), Plain'Length - Sent);
            B (B'First .. B'First + Count - 1) := Plain (Sent .. Sent + Count - 1);
            Sent := Sent + Count;
         end Read;
         procedure Write (B : Zlib.Byte_Array) is
         begin
            Room.Data (Used + 1 .. Used + B'Length) := B;
            Used := Used + B'Length;
         end Write;
      begin
         Zlib.Deflate_Raw_Stream (Read'Access, Write'Access, Status, Workers, Mode,
                                  Max_Memory_Bytes => Interfaces.Unsigned_64 (Workers) * 8_388_608 - 1);
         Assert (Status = Zlib.Insufficient_Memory and then Sent = 0, "raw budget before reading");
         Zlib.Deflate_Raw_Stream (Read'Access, Write'Access, Status, Workers, Mode, Cancel => Abort_Job'Access);
         Assert (Status = Zlib.Cancelled and then Sent = 0, "raw cancel before reading");
         Zlib.Deflate_Raw_Stream (Read'Access, Write'Access, Status, Workers, Mode,
                                  Max_Memory_Bytes => Interfaces.Unsigned_64 (Workers) * 8_388_608);
         Assert (Status = Zlib.Ok, "parallel raw encode " & Mode'Image);
         Assert (Zlib.Inflate_Raw (Room.Data (1 .. Used), Status) = Plain and then Status = Zlib.Ok,
                 "parallel raw history " & Mode'Image);
      end Check_Raw;

      procedure Check_Parallel (Format : Zlib.Stream_Format) is
         Buffer : constant Zlib.Heap_Bytes.Holder := Zlib.Heap_Bytes.Create (1, 2 * Plain'Length);
         Used, Sent, Received, Cursor : Natural := 0;
         Count : Interfaces.Unsigned_64;
         procedure Read (Bytes : out Zlib.Byte_Array; Count : out Natural) is
         begin
            Count := Natural'Min (Natural'Min (Bytes'Length, 257), Plain'Length - Sent);
            Bytes (Bytes'First .. Bytes'First + Count - 1) := Plain (Sent .. Sent + Count - 1);
            Sent := Sent + Count;
         end Read;
         procedure Write (Bytes : Zlib.Byte_Array) is
         begin
            Buffer.Data (Used + 1 .. Used + Bytes'Length) := Bytes;
            Used := Used + Bytes'Length;
         end Write;
         procedure Supply (Bytes : out Zlib.Byte_Array; Count : out Natural) is
         begin
            Count := Natural'Min (Natural'Min (Bytes'Length, 7), Used - Cursor);
            Bytes (Bytes'First .. Bytes'First + Count - 1) := Buffer.Data (Cursor + 1 .. Cursor + Count);
            Cursor := Cursor + Count;
         end Supply;
         procedure Consume (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
         begin
            Assert (Bytes = Plain (Received .. Received + Bytes'Length - 1), "ordered " & Format'Image);
            Received := Received + Bytes'Length;
            Continue := True;
         end Consume;
      begin
         Zlib.Compress_Stream (Format, Read'Access, Write'Access, Status, Workers => 2,
                               XZ_Settings => (8, 21), XZ_Block_Bytes => 32_768);
         Assert (Status = Zlib.Ok, "parallel output " & Format'Image);
         case Format is
            when Zlib.LZ4_Frame =>
               Zlib.LZ4_Decompress_Stream (Supply'Access, Consume'Access, Plain'Length, Count, Status);
            when Zlib.Brotli_Stream =>
               Zlib.Brotli_Decompress_Stream (Supply'Access, Consume'Access, Plain'Length, Count, Status);
            when Zlib.BZip2_Stream =>
               Zlib.BZip2_Decompress_Stream (Supply'Access, Consume'Access, Plain'Length, Count, Status);
            when Zlib.XZ_Stream =>
               declare
                  --  This small index fits in a one-byte backward size.
                  Index : constant Natural := Used - 11 - 4 * (Natural (Buffer.Data (Used - 7)) + 1);
               begin
                  Assert (Buffer.Data (Index .. Index + 1) =
                            [0, Zlib.Byte ((Plain'Length + 32_767) / 32_768)], "XZ custom blocks");
               end;
               Zlib.XZ_Decompress_Stream (Supply'Access, Consume'Access, Plain'Length, Count, Status,
                                          32_768, 64, 2, Max_Memory_Bytes => 1);
               Assert (Status = Zlib.Insufficient_Memory and then Cursor = 0, "XZ stream budget");
               Zlib.XZ_Decompress_Stream (Supply'Access, Consume'Access, Plain'Length, Count, Status,
                                          32_768, 64, 2, Cancel => Abort_Job'Access);
               Assert (Status = Zlib.Cancelled and then Cursor = 0, "XZ stream cancellation");
               Zlib.XZ_Decompress_Stream (Supply'Access, Consume'Access, Plain'Length, Count, Status,
                                          32_768, 64, 2);
         end case;
         Assert (Status = Zlib.Ok and then Received = Plain'Length
                 and then Count = Interfaces.Unsigned_64 (Received), "decoded " & Format'Image);
      end Check_Parallel;

      procedure Check_Limits (Format : Zlib.Stream_Format) is
         use type Interfaces.Unsigned_32, Zlib.Stream_Format;
         subtype U64 is Interfaces.Unsigned_64;
         Limits : Zlib.Codec_Limits := (Max_Block_Bytes => 65_536, Max_Index_Bytes => 128, others => <>);
         Usage : Zlib.Codec_Usage;
         Frame : Zlib.Byte_Array (1 .. 8_192);
         Length : Natural := 0;
         Encoding : Boolean := True;
         Stop, Abort_Now : Boolean := False;
         Cursor, Received : Natural;
         function Poll return Boolean is (Abort_Now and then Cursor > 0);
         procedure Supply (B : out Zlib.Byte_Array; Count : out Natural) is
         begin
            Count := 0;
            if Cursor < (if Encoding then 2_048 else Length) then
               B (B'First) := (if Encoding then Plain (Cursor) else Frame (Cursor + 1));
               Cursor := Cursor + 1;
               Count := 1;
            end if;
         end Supply;
         procedure Sink (B : Zlib.Byte_Array; Continue : in out Boolean) is
         begin
            for Item of B loop
               if Encoding then
                  Frame (Received + 1) := Item;
               else
                  Assert (Item = Plain (Received), "decoded byte " & Format'Image);
               end if;
               Received := Received + 1;
            end loop;
            Continue := not Stop;
         end Sink;
         procedure Run (Expected : Zlib.Status_Code) is
         begin
            Cursor := 0;
            Received := 0;
            Zlib.Process_Stream
              (Format, Encoding, Supply'Access, Sink'Access, Limits, Usage, Status,
               Workers => 2, Cancel => Poll'Access);
            Assert (Status = Expected, Format'Image & " expected " & Expected'Image & " got " & Status'Image);
            Assert (Usage.Reserved_Bytes = 0 and then Usage.Output_Bytes = U64 (Received), "released workspace");
         end Run;
      begin
         Run (Zlib.Ok);
         Length := Received;
         Limits.Max_Memory_Bytes := Usage.Peak_Reserved_Bytes;
         Run (Zlib.Ok);
         Assert (Usage.Input_Bytes = 2_048 and then Received = Length, "exact worker budget and counts");
         Limits.Max_Memory_Bytes := Usage.Peak_Reserved_Bytes - 1;
         Run (Zlib.Insufficient_Memory);
         Assert (Cursor = 0, "preflight workers");
         Limits.Max_Memory_Bytes := U64'Last;
         Encoding := False;
         Limits.Max_Input_Bytes := U64 (Length);
         Limits.Max_Output_Bytes := 2_048;
         Run (Zlib.Ok);
         Assert (Received = 2_048 and then Usage.Input_Bytes = U64 (Length), "exact limits");
         Limits.Max_Memory_Bytes := Usage.Peak_Reserved_Bytes;
         Run (Zlib.Ok);
         Stop := True;
         Run (Zlib.Ok);
         Stop := False;
         Abort_Now := True;
         Run (Zlib.Cancelled);
         Abort_Now := False;
         Limits.Max_Input_Bytes := U64 (Length - 1);
         Run (Zlib.Insufficient_Memory);
         Limits.Max_Input_Bytes := U64 (Length);
         Limits.Max_Output_Bytes := 2_047;
         Run (Zlib.Insufficient_Memory);
         Limits.Max_Output_Bytes := 2_048;
         Length := Length - 1;
         Cursor := 0;
         Received := 0;
         Zlib.Process_Stream (Format, False, Supply'Access, Sink'Access, Limits, Usage, Status);
         Assert (Status /= Zlib.Ok and then Usage.Reserved_Bytes = 0, "truncated " & Format'Image);
         if Format = Zlib.LZ4_Frame then
            --  A valid header declaring 2 GiB, with no blocks following it.
            --  At the exact limit the decoder must continue reading.
            Length := 15;
            Frame (1 .. Length) := [4, 34, 77, 24, 104, 64, 0, 0, 0, 128, 0, 0, 0, 0, 0];
            Frame (15) := Zlib.Byte
              (Interfaces.Shift_Right (Zlib.LZ4_Decoder.XXH32 (Frame (5 .. 14)), 8) mod 256);
            Limits.Max_Input_Bytes := U64 (Length);
            Limits.Max_Output_Bytes := 2 ** 31 - 1;
            Run (Zlib.Insufficient_Memory);
            Limits.Max_Output_Bytes := 2 ** 31;
            Run (Zlib.Unexpected_End_Of_Input);
         end if;
      end Check_Limits;
   begin
      Check_LZ4_Preset;
      for I in Plain'Range loop
         Plain (I) := Zlib.Byte (I mod 251);
      end loop;
      declare
         Frame : constant Zlib.Byte_Array := Zlib.LZ4_Compress (Plain, Status);
         Br_Status : Zlib.Status_Code;
         Br : constant Zlib.Byte_Array := Zlib.Brotli_Compress (Plain, Br_Status);
      begin
         Assert (Status = Zlib.Ok and then Br_Status = Zlib.Ok, "encode status");
         for Linked in Boolean loop
            declare
               Options : constant Zlib.LZ4_Options := (Linked, False, True, Plain'Length);
               Image : Zlib.Byte_Array := Zlib.LZ4_Compress (Plain, Status, Options);
            begin
               Assert (Status = Zlib.Ok, "configured LZ4 encode");
               Assert (Zlib.LZ4 (Image, Status) = Plain and then Status = Zlib.Ok, "configured LZ4 decode");
               Image (Image'Last) := Image (Image'Last) xor 1;
               Assert (Zlib.LZ4 (Image, Status)'Length = 0 and then Status /= Zlib.Ok, "LZ4 content checksum");
            end;
         end loop;
         for Stop in Boolean loop
            Check_Stream (Frame, False, Stop);
            Check_Stream (Br, True, Stop);
         end loop;
         Assert (Frame'Length < Plain'Length and then Br'Length < Plain'Length, "compressed blocks");
         Assert (Zlib.LZ4 (Frame, Status) = Plain and then Status = Zlib.Ok, "multi-block LZ4 frame roundtrip");
         Assert (Zlib.Brotli (Br, Status) = Plain and then Status = Zlib.Ok, "Brotli roundtrip");
      end;
      declare
         Text : constant String := "Document.getElementById(";
         Word : Zlib.Byte_Array (Text'Range);
      begin
         for I in Text'Range loop
            Word (I) := Character'Pos (Text (I));
         end loop;
         declare
            Encoded : constant Zlib.Byte_Array := Zlib.Brotli_Compress (Word, Status);
         begin
            Assert (Status = Zlib.Ok and then Encoded'Length < Word'Length, "Brotli uppercase transform");
            Assert (Zlib.Brotli (Encoded, Status) = Word and then Status = Zlib.Ok, "Brotli transformed word");
         end;
      end;
      Zlib.Check_Parallel_Jobs;
      for Format in Zlib.Stream_Format loop
         Check_Parallel (Format);
         Check_Limits (Format);
      end loop;
      for Mode in Zlib.Compression_Mode loop
         Check_Raw (Mode, 3);
      end loop;
      for Method in Zlib.ZIP_Method loop
         declare
            use type Zlib.ZIP_Method;
            Image : Zlib.Byte_Array := Zlib.ZIP (Binary_Data, "member", Method, Status);
         begin
            Assert (Status = Zlib.Ok, "ZIP encode " & Method'Image);
            Assert (Zlib.Extract_ZIP (Image, "member", Status) = Binary_Data and then Status = Zlib.Ok,
                    "ZIP decode " & Method'Image);
            if Method = Zlib.ZIP_PPMd then
               declare
                  --  The small model never fills, so both restoration rules
                  --  produce the same symbols from this range-coded stream.
                  Prop : constant Natural := Image'First + 31 + 6 + Natural (Image (Image'First + 28))
                    + 256 * Natural (Image (Image'First + 29));
               begin
                  Image (Prop) := Image (Prop) or 16#10#;
                  Assert (Zlib.Extract_ZIP (Image, "member", Status) = Binary_Data and then Status = Zlib.Ok,
                          "ZIP PPMd cut-off");
               end;
            end if;
         end;
      end loop;
      Write_Bytes (File, Binary_Data);
      Zlib.ZIP_Files (Paths, Serial, Names, Status, Methods, Force_ZIP64 => True);
      Assert (Status = Zlib.Ok, "serial ZIP64");
      Zlib.ZIP_Files (Paths, Parallel, Names, Status, Methods, Force_ZIP64 => True, Workers => 2);
      Assert (Status = Zlib.Ok, "parallel ZIP64");
      declare
         Image : constant Zlib.Byte_Array := Read_Bytes (Serial);
      begin
         Assert (Image = Read_Bytes (Parallel), "worker order");
         Zlib.ZIP_Files (Paths, Parallel, Names, Status, Methods, Workers => 2, Cancel => Abort_Job'Access);
         Assert (Status = Zlib.Cancelled and then Image = Read_Bytes (Parallel), "cancel ZIP");
         Zlib.ZIP_Files (Paths, Parallel, Names, Status, Methods, Workers => 2,
                         Limits => (Max_Memory_Bytes => 0, others => <>));
         Assert (Status = Zlib.Insufficient_Memory and then Image = Read_Bytes (Parallel), "ZIP memory");
         Zlib.ZIP_Files ([Paths (1), To_Unbounded_String (File & ".absent")], Parallel, Names,
                         Status, Methods, Workers => 2);
         Assert (Status /= Zlib.Ok and then Image = Read_Bytes (Parallel), "ZIP worker failure");
         for Name of Names loop
            Assert (Zlib.Extract_ZIP (Image, To_String (Name), Status) = Binary_Data, "mixed ZIP method");
            Assert (Status = Zlib.Ok, "mixed ZIP status");
         end loop;
         Zlib.Extract_Archive_To_Directory
           (Image, "codec-limit-output", "",
            (Max_Output_Bytes => Interfaces.Unsigned_64 (Binary_Data'Length), others => <>), Status);
         Assert (Status = Zlib.Insufficient_Memory, "archive cumulative limit");
         Zlib.Extract_Archive_File_To_Directory
           (Serial, "codec-limit-output", "", (Max_Output_Bytes => Binary_Data'Length, others => <>), Status);
         Assert (Status = Zlib.Insufficient_Memory, "file ZIP aggregate limit");
         Assert (not Ada.Directories.Exists ("codec-limit-output"), "preflight before writes");
      end;
      for Codec in Zlib.Seven_Zip_Codec_Method loop
         Zlib.Seven_Zip_Files (Paths, Serial, Names, Codec, Status);
         Assert (Status = Zlib.Ok, "serial 7z " & Codec'Image);
         Zlib.Seven_Zip_Files (Paths, Parallel, Names, Codec, Status, Workers => 2);
         Assert (Status = Zlib.Ok, "parallel 7z " & Codec'Image);
         Assert (Read_Bytes (Serial) = Read_Bytes (Parallel), "7z worker order " & Codec'Image);
         Zlib.Seven_Zip_Files (Paths, Parallel, Names, Codec, Status, Workers => 2,
                               Limits => (Max_Memory_Bytes => 0, others => <>));
         Assert (Status = Zlib.Insufficient_Memory and then Read_Bytes (Serial) = Read_Bytes (Parallel),
                 "7z worker budget");
         Zlib.Seven_Zip_Files (Paths, Parallel, Names, Codec, Status, Workers => 2, Cancel => Abort_Job'Access);
         Assert (Status = Zlib.Cancelled and then Read_Bytes (Serial) = Read_Bytes (Parallel), "7z cancellation");
         Zlib.Extract_Archive_File_To_Directory
           (Serial, "codec-limit-output", "", (Max_Entries => 1, others => <>), Status);
         Assert (Status = Zlib.Insufficient_Memory, "file 7z count limit");
         Assert (not Ada.Directories.Exists ("codec-limit-output"), "7z preflight before writes");
      end loop;
      Delete_If_Exists (File);
      Delete_If_Exists (Serial);
      Delete_If_Exists (Parallel);
   end Test_Codec_Writers;

   overriding procedure Register_Tests
     (T : in out Test_Case)
   is
      use AUnit.Test_Cases;
   begin
      Registration.Register_Routine (T, Test_Codec_Writers'Access, "codec writers and parallel ZIP");
      Registration.Register_Routine (T, Test_XZ_Streams'Access, "XZ checks and concatenation");
      Registration.Register_Routine
        (T,
         Test_Zlib_Streaming_File_Roundtrip'Access,
         "Deflate_File_Streaming zlib roundtrip larger than chunk size");

      Registration.Register_Routine
        (T,
         Test_GZip_Streaming_File_Roundtrip'Access,
         "GZip_File_Streaming binary roundtrip");

      Registration.Register_Routine
        (T,
         Test_Raw_Streaming_File_Roundtrip'Access,
         "Deflate_Raw_File_Streaming raw roundtrip");

      Registration.Register_Routine
        (T,
         Test_Dictionary_Streaming_File_Roundtrip'Access,
         "dictionary streaming file roundtrip");

      Registration.Register_Routine
        (T,
         Test_Dictionary_Streaming_File_Wrong_Dictionary'Access,
         "dictionary streaming file wrong dictionary fails");

      Registration.Register_Routine
        (T,
         Test_Inflate_Streaming_Zlib_Fixture'Access,
         "Inflate_File_Streaming zlib fixture");

      Registration.Register_Routine
        (T,
         Test_Inflate_Streaming_Raw_Fixture'Access,
         "Inflate_File_Streaming raw fixture");

      Registration.Register_Routine
        (T,
         Test_Inflate_Streaming_GZip_Fixture'Access,
         "Inflate_File_Streaming gzip fixture");

      Registration.Register_Routine
        (T,
         Test_Streaming_File_Missing_Input'Access,
         "streaming file APIs missing input returns Input_File_Error");

      Registration.Register_Routine
        (T,
         Test_Streaming_File_Output_Create_Failure'Access,
         "streaming file APIs output create failure returns Output_File_Error");

      Registration.Register_Routine
        (T,
         Test_Streaming_File_Invalid_Input'Access,
         "Inflate_File_Streaming invalid input returns non-Ok status");

      Registration.Register_Routine
        (T,
         Test_Standalone_Codec_File_To_Consumer'Access,
         "standalone codec file-to-consumer helpers decode and enforce input caps");
   end Register_Tests;

end Zlib_Streaming_File_Tests;
