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
         declare
            Path : constant String := "xz-recovery-pages.xz";
            Image : constant Byte_Array :=
              XZ_LZMA2 (Source, Work, Status, (3, 16), Check => XZ_CRC64, Store_Sizes => True);
            Blocks : Natural;
            procedure Receive (Offset : U64; Bytes : Byte_Array; Continue : in out Boolean) is
               pragma Unreferenced (Continue);
            begin
               Assert (Offset = 12 and then Bytes = Source, "XZ cross-page recovery payload");
            end Receive;
            function Stop (Count, Delivered : U64) return Boolean is
               pragma Unreferenced (Count, Delivered);
            begin
               return False;
            end Stop;
         begin
            Assert (Status = Ok and then Image'Length > 131_072, "XZ recovery spans pages");
            declare
               F : XZ_Filter_State;
               R : XZ_Step_State;
               Cap : constant Positive := Natural (XZ_Filter_Size (False, Source'Length, Early_Output => True));
               Scratch : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Cap);
               Other : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Cap + 1);
               A : Byte_Array renames Other.Data (2 .. Cap + 1);
               Back : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Source'Length);
               Used, Wrote, Saved : Natural;
               In_Pos, Out_Pos : U64;
               procedure Fetch (Offset : U64; B : out Byte_Array; Count : out Natural) is
                  Start : constant Natural := Image'First + Natural (Offset);
               begin
                  Count := Natural'Min (B'Length, Image'Last + 1 - Start);
                  B (B'First .. B'First + Count - 1) := Image (Start .. Start + Count - 1);
               end Fetch;
            begin
               XZ_Filter_Start (F, False, Source'Length, Early_Output => True);
               XZ_Step (F, Image (Image'First .. Image'Last - 56), Back.Data.all, Scratch.Data.all,
                        Used, Wrote, R, Status);
               Assert (Status = Ok and then R = Need_Input and then Wrote > 0, "XZ early delivery " & Status'Image);
               declare
                  Copy : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Natural (XZ_Checkpoint_Size (F)));
                  Part : Byte_Array (2 .. 101);
               begin
                  XZ_Save_State (F, Scratch.Data.all, Copy.Data.all, Saved, Status);
                  Assert (Status = Ok and then Saved = Copy.Data'Length, "XZ save decoder");
                  XZ_Read_Checkpoint (Copy.Data.all, Fetch'Unrestricted_Access, 149_000, Part, A, Status);
                  Assert (Status = Ok and then Part = Source (149_017 .. 149_116), "XZ checkpoint " & Status'Image);
                  XZ_Restore_State (F, A, Copy.Data.all, In_Pos, Out_Pos, Status);
                  Assert (Status = Ok and then In_Pos = U64 (Used) and then Out_Pos = U64 (Wrote), "XZ restore");
                  XZ_Step (F, Image (Image'First + Natural (In_Pos) .. Image'Last),
                           Back.Data (Natural (Out_Pos) + 1 .. Source'Length), A, Used, Wrote, R, Status, True);
                  Assert (Status = Ok and then R = Stream_Done and then Back.Data.all = Source, "XZ resume CRC64");
                  Copy.Data (32) := Copy.Data (32) xor 1;
                  XZ_Restore_State (F, A, Copy.Data.all, In_Pos, Out_Pos, Status);
                  Assert (Status = Invalid_Checksum, "XZ corrupt checkpoint");
               end;
            end;
            declare
               F : XZ_Filter_State;
               R : XZ_Step_State;
               A : XZ_Decoder_Workspace;
               Filtered : constant Byte_Array :=
                 XZ_LZMA2 (Source, Work, Status, (3, 16), Check => XZ_SHA256,
                           Filters => [(XZ_Delta, 2, 0), (XZ_X86, 1, 0)]);
               Back : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Source'Length);
               Used, Wrote, Seen, Delivered : Natural := 0;
            begin
               Assert (Status = Ok, "XZ early SHA input");
               declare
                  Index : XZ_Seek_Index;
                  Scratch : constant Heap_Bytes.Holder := Heap_Bytes.Create (Filtered'First, Filtered'Last);
                  P : constant Natural := Filtered'First + 12 + 4 * (Natural (Filtered (Filtered'First + 12)) + 1);
                  Skip : constant Natural := 256 * Natural (Filtered (P + 1)) + Natural (Filtered (P + 2)) + 1;
                  Level : XZ_Confidence := Missing;
                  procedure Report (E : XZ_Fragment_Extent) is
                  begin
                     Level := E.Confidence;
                     Assert (XZ_JSON (E)'Length > 50, "XZ extent JSON");
                  end Report;
                  procedure Supply (Pos, Offset : U64; B : Byte_Array; More : in out Boolean) is
                     First : constant Natural := Source'First + Natural (Offset);
                  begin
                     More := True;
                     Assert (Pos > 12 and then B = Source (First .. First + B'Length - 1), "XZ filtered recovery");
                  end Supply;
               begin
                  XZ_Recover_Tail (Filtered (Filtered'First + 12 .. P + 302), Back.Data.all, Used, Status);
                  Assert (Status = Ok and then Used = 300 and then Back.Data (1 .. Used) = Source (17 .. 316),
                          "XZ provisional stored tail " & Status'Image);
                  Scratch.Data.all := Filtered;
                  Scratch.Data (Filtered'First + 12) := 0;
                  XZ_Open_Index (Index, Scratch.Data.all, Status);
                  XZ_Recover_Fragments (Index, 1, Supply'Access, Blocks, Status, Report => Report'Access);
                  Assert (Status = Ok and then Blocks = Source'Length and then Level = Verified,
                          "XZ size byte repair " & Status'Image);
                  XZ_Close_Index (Index);
                  Scratch.Data.all := Filtered;
                  Assert (Filtered (P) = 1 and then Filtered (P + Skip + 3) = 2, "XZ filtered chunks");
                  Scratch.Data (P) := 127;
                  Scratch.Data (P + Skip + 3) := 1;
                  XZ_Open_Index (Index, Scratch.Data.all, Status);
                  XZ_Recover_Fragments (Index, 1, Supply'Access, Blocks, Status,
                                        Known_Prefix => Source (17 .. 16 + Skip));
                  Assert (Status = Ok and then Blocks = Source'Length - Skip, "XZ filtered reset");
                  XZ_Recover_Fragments (Index, 1, Supply'Access, Blocks, Status, Report => Report'Access);
                  Assert (Status = Ok and then Blocks = Source'Length and then Level = Verified,
                          "XZ automatic Delta state recovery");
               end;
               declare
                  Table : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 4_000_000);
                  Reader : XZ_Checkpoint_Reader;
                  Last, Fetched : Natural := 0;
                  procedure Store (B : Byte_Array) is
                  begin
                     Table.Data (Last + 1 .. Last + B'Length) := B;
                     Last := Last + B'Length;
                  end Store;
                  procedure Fetch (Offset : U64; B : out Byte_Array; Count : out Natural) is
                     P : constant Natural := Filtered'First + Natural (Offset);
                  begin
                     Count := Natural'Min (811, B'Length);
                     Fetched := Fetched + Count;
                     B (B'First .. B'First + Count - 1) := Filtered (P .. P + Count - 1);
                  end Fetch;
                  procedure Directory (Offset : U64; B : out Byte_Array; Count : out Natural) is
                  begin
                     Count := Natural'Min (513, B'Length);
                     B (B'First .. B'First + Count - 1) :=
                       Table.Data (1 + Natural (Offset) .. Natural (Offset) + Count);
                  end Directory;
               begin
                  XZ_Build_Checkpoints ("", "", 15_000, Source'Length, 4_000_000, Status,
                                        Source_Read => Fetch'Unrestricted_Access, Source_Size => Filtered'Length,
                                        Directory_Write => Store'Access, Incremental => True);
                  Assert (Status = Ok and then Last > 84, "XZ remote incremental build " & Status'Image);
                  XZ_Open_Checkpoints (Reader, "", "", 40_000_000, Status, Fetch'Unrestricted_Access,
                                       Directory'Unrestricted_Access, Filtered'Length, U64 (Last));
                  Assert (Status = Ok, "XZ remote checkpoint open " & Status'Image);
                  Fetched := 0;
                  declare
                     task type Client (First : Natural) is
                        entry Result (Good : out Boolean);
                     end Client;
                     task body Client is
                        B : Byte_Array (1 .. 90);
                        Code : Status_Code;
                     begin
                        XZ_Read_Saved_Range (Reader, U64 (First), B, Code);
                        accept Result (Good : out Boolean) do
                           Good := Code = Ok and then B = Source (17 + First .. 106 + First);
                        end Result;
                     end Client;
                     One : Client (115_000);
                     Two : Client (145_000);
                     Good, Also : Boolean;
                  begin
                     One.Result (Good);
                     Two.Result (Also);
                     Assert (Good and then Also and then Fetched < Filtered'Length, "XZ shared remote checkpoint");
                  end;
                  XZ_Close_Checkpoints (Reader);
               end;
               Write_Bytes (Path, Filtered);
               XZ_Build_Checkpoints (Path, Path & ".cp", 60_000, Source'Length, 2_000_000, Status);
               Assert (Status = Ok, "XZ checkpoint directory " & Status'Image);
               XZ_Read_Saved_Range (Path, Path & ".cp", 120_001, Back.Data (1 .. 300), 12_000_000, Status);
               Assert (Status = Ok and then Back.Data (1 .. 300) = Source (120_018 .. 120_317),
                       "XZ filtered checkpoint " & Status'Image);
               declare
                  Copy : constant Heap_Bytes.Holder := Heap_Bytes.Create (Filtered'First, Filtered'Last);
               begin
                  Copy.Data.all := Filtered;
                  Copy.Data (Filtered'Last - 90) := Copy.Data (Filtered'Last - 90) xor 1;
                  Write_Bytes (Path, Copy.Data.all);
                  XZ_Read_Saved_Range (Path, Path & ".cp", 0, Back.Data (1 .. 4), 12_000_000, Status);
                  Assert (Status = Invalid_Checksum, "XZ checkpoint source fingerprint");
               end;
               Delete_If_Exists (Path & ".cp");
               XZ_Filter_Start (F, False, Source'Length, Max_Output_Bytes => Source'Length, Early_Output => True);
               loop
                  XZ_Decode_Step (F, Filtered (Filtered'First + Seen .. Filtered'Last),
                                  Back.Data (1 + Delivered .. Natural'Min (Source'Length, Delivered + 4_000)), A,
                                  Used, Wrote, R, Status, Finish => True);
                  Assert (Status = Ok, "XZ early filtered SHA " & Status'Image);
                  Seen := Seen + Used;
                  Delivered := Delivered + Wrote;
                  exit when R = Stream_Done;
                  Assert (R = Need_Output and then Wrote > 0, "XZ early filtered progress");
               end loop;
               Assert (Delivered = Source'Length and then Back.Data.all = Source, "XZ early filtered data");
            end;
            declare
               Index : XZ_Seek_Index;
               Damaged : constant Heap_Bytes.Holder := Heap_Bytes.Create (Image'First, Image'Last);
               P : constant Natural := Image'First + 12 + 4 * (Natural (Image (Image'First + 12)) + 1);
               Skip : constant Natural := 256 * Natural (Image (P + 1)) + Natural (Image (P + 2)) + 1;
               Next : Natural := Skip;
               Missing, Available : U64 := 0;
               procedure Extent (E : XZ_Fragment_Extent) is
               begin
                  Assert (E.Plain_Offset = Missing + Available, "XZ recovery continuity");
                  if E.Available then
                     Available := Available + E.Plain_Bytes;
                  else
                     Missing := Missing + E.Plain_Bytes;
                  end if;
               end Extent;
               procedure Fragment (File_Pos, Offset : U64; B : Byte_Array; More : in out Boolean) is
                  First : constant Natural := Source'First + Next;
               begin
                  Assert (File_Pos > U64 (Skip) and then Offset = U64 (Next)
                          and then B = Source (First .. First + B'Length - 1), "XZ fragment offset");
                  Next := Next + B'Length;
                  More := True;
               end Fragment;
            begin
               Damaged.Data.all := Image;
               Assert (Image (P) = 1 and then Image (P + 3 + Skip) = 2, "XZ stored recovery chunks");
               Damaged.Data (P) := 2;
               Damaged.Data (P + 3 + Skip) := 1;
               XZ_Open_Index (Index, Damaged.Data.all, Status);
               XZ_Recover_Fragments (Index, 1, Fragment'Access, Blocks, Status);
               Assert (Status = Ok and then Blocks = Source'Length - Skip and then Next = Source'Length,
                       "XZ independent reset recovery");
               XZ_Close_Index (Index);
               Next := Skip;
               Damaged.Data (P) := 127;
               XZ_Open_Index (Index, Damaged.Data.all, Status);
               XZ_Recover_Fragments (Index, 1, Fragment'Access, Blocks, Status, Report => Extent'Access);
               Assert (Status = Ok and then Missing = U64 (Skip) and then Available = U64 (Source'Length - Skip)
                       and then Next = Source'Length, "XZ chunk resync");
               XZ_Close_Index (Index);
            end;
            Assert (XZ_Select_Block (Source, 262_144) = 65_536 and then
                    XZ_Select_Block ([1 .. 512 => 0], 262_144) = 262_144, "XZ adaptive block sizing");
            declare
               Filter : XZ_Filter_State;
               R : XZ_Step_State;
               Used, Wrote : Natural;
               Scratch : constant Heap_Bytes.Holder :=
                 Heap_Bytes.Create (1, Natural (XZ_Filter_Size (False, Source'Length)));
               Back : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Source'Length);
               Cut : constant Positive := Image'Last - 56;
            begin
               XZ_Filter_Start (Filter, False, Source'Length);
               XZ_Step (Filter, Image (Image'First .. Cut), Back.Data.all, Scratch.Data.all,
                        Used, Wrote, R, Status);
               Assert (Status = Ok and then R = Need_Input and then Wrote = 0, "XZ withheld unchecked chunks");
               XZ_Step (Filter, Image (Cut + 1 .. Image'Last), Back.Data.all, Scratch.Data.all,
                        Used, Wrote, R, Status, Finish => True);
               Assert (Status = Ok and then R = Stream_Done and then Wrote = Source'Length
                       and then Back.Data.all = Source, "XZ incremental multi-chunk block");
            end;
            Write_Bytes (Path, Image);
            XZ_Recover_File (Path, Source'Length, Receive'Access, Blocks, Status, Progress => Stop'Access);
            Assert (Status = Cancelled and then Blocks = 0, "XZ recovery cancellation");
            XZ_Recover_File (Path, Source'Length, Receive'Access, Blocks, Status);
            Assert (Status = Ok and then Blocks = 1, "XZ cross-page recovery");
            declare
               Last : constant Natural := Image'Last - 12;
               Backward : constant Natural := Natural (Image (Last + 5)) + 1;
               procedure Accept_Block (Offset : U64; B : Byte_Array; More : in out Boolean) is
               begin
                  Assert (Offset = 1 and then B = Source, "XZ unaligned block contents");
                  More := True;
               end Accept_Block;
            begin
               --  Drop the header and complete index, leaving one junk byte
               --  before the first block and no stream check identifier.
               Write_Bytes (Path, Image (Image'First + 11 .. Last - 4 * Backward));
               XZ_Recover_File (Path, Source'Length, Accept_Block'Access, Blocks, Status, Byte_Scan => True);
               Assert (Status = Ok and then Blocks = 1, "XZ unaligned recovery without stream metadata");
            end;
            Delete_If_Exists (Path);
         end;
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
         --  Vary match lengths and position states across parser windows.
         --  Keep a random prefix large enough to span multiple input pages.
         for J in 10_017 .. 30_016 loop
            Source (J) := Source (17 + (J mod 97) + (J / 97 mod 7) * 131);
         end loop;
         for Level in 7 .. 9 loop
            declare
               Mixed : Byte_Array renames Source (17 .. 30_016);
               Image : constant Byte_Array :=
                 XZ_LZMA2 (Mixed, Work, Status, (Level, 16), Check => XZ_CRC64);
            begin
               Assert (Status = Ok and then Image'Length in 9_000 .. 15_000, "XZ mixed matches" & Level'Image);
               Assert (XZ (Image, Mixed'Length, Status) = Mixed and then Status = Ok,
                       "XZ mixed matches at exact limit" & Level'Image);
               Assert (XZ (Image (Image'First .. Image'First + 8_192), Status)'Length = 0
                       and then Status = Unexpected_End_Of_Input, "XZ truncated chunk" & Level'Image);
            end;
         end loop;
         Source := [others => 42];
         declare
            Index : XZ_Seek_Index;
            A : constant Byte_Array := XZ_LZMA2 (Source, Work, Status, (6, 20), Check => XZ_SHA256, Workers => 3);
         begin
            Assert (Status = Ok and then XZ (A, Status) = Source, "XZ parallel chunks " & Status'Image);
            XZ_Open_Index (Index, A, Status);
            Assert (Status = Ok and then XZ_Block_Count (Index) = 1, "XZ parallel single block");
            Assert (XZ_LZMA2 (Source, Work, Status, (6, 20), Check => XZ_SHA256, Workers => 3) = A
                    and then Status = Ok, "XZ parallel workspace reuse");
            declare
               Large : constant Byte_Array := XZ_LZMA2 (Plain, Work, Status, (3, 29));
            begin
               Assert (Status = Ok and then XZ (Large, Status) = Plain, "XZ 512 MiB dictionary");
            end;
            declare
               Path : constant String := "compressed-checkpoint.xz";
               Part : Byte_Array (2 .. 501);
            begin
               Write_Bytes (Path, A);
               XZ_Build_Checkpoints (Path, Path & ".cp", 70_000, Source'Length, 25_000_000, Status, 20);
               Assert (Status = Ok, "XZ compressed directory");
               XZ_Read_Saved_Range (Path, Path & ".cp", 120_000, Part, 14_000_000, Status);
               Assert (Status = Ok and then Part = Source (120_017 .. 120_516), "XZ compressed checkpoint");
               Delete_If_Exists (Path & ".cp");
               Delete_If_Exists (Path);
            end;
         end;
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

      procedure Check_Advanced is
         use Zlib;
         Work : XZ_Workspace;
         Session : XZ_Session;
         Options : constant XZ_Options := (9, 25);
         Tuned : constant XZ_Tuning := (2, 2, 4, Binary_Tree, 64, 128, False);
         Source : Byte_Array (17 .. 8_209);
         Storage : constant Heap_Bytes.Holder :=
           Heap_Bytes.Create (0, Natural (XZ_Arena_Size (True, Source'Length, Options, Full_Optimal, True)));
         Arena : Byte_Array renames Storage.Data (1 .. Storage.Data'Last);
         Data : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 20_000);
         Image : Byte_Array renames Data.Data.all;
         Back : Byte_Array (5 .. 8_197);
         N, M, Pos, Blocks, Received : Natural := 0;
         Index : aliased XZ_Seek_Index;
         Info : XZ_Block_Metadata;
         Path : constant String := "advanced-xz-test.xz";

         procedure Save (Bytes : Byte_Array) is
         begin
            Image (N .. N + Bytes'Length - 1) := Bytes;
            N := N + Bytes'Length;
         end Save;

         procedure Supply (Bytes : out Byte_Array; Count : out Natural) is
         begin
            Count := Natural'Min (Source'Length - Pos, Bytes'Length);
            Bytes (Bytes'First .. Bytes'First + Count - 1) :=
              Source (Source'First + Pos .. Source'First + Pos + Count - 1);
            Pos := Pos + Count;
         end Supply;

         procedure Receive (Bytes : Byte_Array) is
         begin
            Assert (Source (Source'First + Received .. Source'First + Received + Bytes'Length - 1) = Bytes,
                    "XZ push content");
            Received := Received + Bytes'Length;
         end Receive;

         procedure Salvage (Offset : Natural; Bytes : Byte_Array; Continue : in out Boolean) is
         begin
            Assert (Offset > 12 and then Received + Bytes'Length <= Source'Length, "XZ recovery offsets");
            Receive (Bytes);
            Continue := True;
         end Salvage;

         procedure Push_Decode is
         begin
            Received := 0;
            XZ_Start (Session, False, Interfaces.Unsigned_64 (Source'Length), 4_096);
            for I in 0 .. N - 1 loop
               XZ_Update (Session, Image (I .. I), Receive'Access);
            end loop;
            XZ_Flush (Session, Receive'Access);
            XZ_Finish (Session, Receive'Access);
            Assert (Received = Source'Length, "XZ push total");
         end Push_Decode;

         procedure Check_Streaming is
            Plan : XZ_Memory_Plan;
            Stream : XZ_Stream_Metadata;
            Total, Last_In, Last_Out : Interfaces.Unsigned_64 := 0;
            function Monitor (Input, Output : Interfaces.Unsigned_64) return Boolean is
            begin
               Assert (Input >= Last_In and then Output >= Last_Out, "XZ progress monotonic");
               Last_In := Input;
               Last_Out := Output;
               return True;
            end Monitor;
            function Stop (Input, Output : Interfaces.Unsigned_64) return Boolean is
               pragma Unreferenced (Input, Output);
            begin
               return False;
            end Stop;
            procedure Recover (Offset : Interfaces.Unsigned_64; Bytes : Byte_Array; Continue : in out Boolean) is
            begin
               Salvage (Natural (Offset), Bytes, Continue);
            end Recover;
         begin
            XZ_Plan_Encoding (17 * 1_048_576, Plan, Status, Options, 16_777_216, 8, Adaptive);
            Assert (Status = Ok and then Plan.Workers = 1 and then Plan.Reserved_Bytes <= 17 * 1_048_576
                    and then 2 ** Plan.Settings.Dictionary_Log <= Plan.Block_Bytes, "XZ constrained plan");
            XZ_Plan_Encoding (33 * 1_048_576, Plan, Status, Workers => 4,
                              Profile => (Extreme, True, True, 6_144));
            Assert (Status = Ok and then Plan.Workers = 2 and then Plan.Settings.Dictionary_Log = 13
                    and then Plan.Arena_Bytes = XZ_Arena_Size (True, Plan.Block_Bytes, Plan.Settings,
                                                               Full_Optimal, True), "XZ profile planning");
            XZ_Plan_Encoding (17 * 1_048_576 - 1, Plan, Status);
            Assert (Status = Insufficient_Memory, "XZ impossible plan");
            Assert (XZ_Decode_Memory (1_024, 256) = 1_048_576 + 2_048 + 6 * 256, "XZ decode estimate");
            N := 0;
            XZ_Start (Session, True, Block_Bytes => 4_096, Single_Stream => True, Store_Sizes => True,
                      Tuning => (Finder => Adaptive, others => <>), Check => XZ_CRC64);
            XZ_Update (Session, Source (17 .. 116), Save'Access, Monitor'Access);
            begin
               XZ_Set_Filters (Session, []);
               Assert (False, "XZ changed chain mid-block");
            exception
               when Status_Error => null;
            end;
            XZ_Flush (Session, Save'Access, Monitor'Access);
            XZ_Set_Filters (Session, [(XZ_Delta, 2, 0), (XZ_X86, 1, 0)]);
            XZ_Update (Session, Source (117 .. Source'Last), Save'Access, Monitor'Access);
            XZ_Finish (Session, Save'Access, Monitor'Access);
            Assert (Last_In = Source'Length and then Last_Out = Interfaces.Unsigned_64 (N)
                    and then Image (13) = 192, "XZ sized push blocks");
            Push_Decode;
            XZ_Code_Into (False, Image (0 .. N - 1), Back, Arena, M, Status);
            Assert (Status = Ok and then Back = Source, "XZ arena sized headers and changing filters");
            XZ_Open_Index (Index, Image (0 .. N - 1), Status);
            Assert (Status = Ok and then XZ_Stream_Count (Index) = 1 and then XZ_Block_Count (Index) = 3,
                    "XZ single index");
            XZ_Inspect_Block (Index, 2, Info, Status);
            Assert (Status = Ok and then Info.Filter_Count = 2 and then Info.Plain_Offset = 100, "XZ block change");
            Image (0) := 0;
            Assert (XZ_Read_Indexed (Index, 0, Source'Length, Status, 2) = Source and then Status = Ok,
                    "XZ index owns snapshot");
            XZ_Close_Index (Index);
            Image (0) := 16#FD#;
            Last_In := 0;
            Last_Out := 0;
            XZ_Verify (Image (0 .. N - 1), Source'Length, Total, Status, Progress => Monitor'Access);
            Assert (Status = Ok and then Total = Source'Length and then Last_Out = Total, "XZ verification");
            XZ_Verify (Image (0 .. N - 1), Source'Length - 1, Total, Status);
            Assert (Status = Insufficient_Memory, "XZ verification limit");
            Write_Bytes (Path, Image (0 .. N - 1));
            XZ_Verify_File (Path, Source'Length, Total, Status);
            Assert (Status = Ok and then Total = Source'Length, "XZ file verification");
            Delete_If_Exists (Path);
            Image (Natural (Info.File_Offset) - 1) := Image (Natural (Info.File_Offset) - 1) xor 1;
            Write_Bytes (Path, Image (0 .. N - 1));
            XZ_Verify_File (Path, Source'Length, Total, Status);
            Assert (Status = Invalid_Checksum, "XZ file corrupt block");
            Received := 100;
            XZ_Recover_File (Path, Source'Length, Recover'Access, Blocks, Status);
            Assert (Status = Ok and then Blocks = 2 and then Received = Source'Length, "XZ file salvage");
            Delete_If_Exists (Path);
            for Method in XZ_Match_Finder loop
               XZ_Code_Into (True, Source, Image, Arena, N, Status, Options,
                             (Finder => Method, others => <>), XZ_SHA256, Block_Bytes => 1_024,
                             Filters => [(XZ_Delta, 2, 0), (XZ_ARM64, 1, 4)]);
               Assert (Status = Ok and then Interfaces.Unsigned_64 (N) <= XZ_Compress_Bound (Source'Length, 1_024),
                       "XZ arena bound" & Method'Image);
               Assert (XZ (Image (0 .. N - 1), Status) = Source and then Status = Ok, "XZ arena filters");
            end loop;
            declare
               Pair : constant Byte_Array := Image (0 .. N - 1) & Byte_Array'[0, 0, 0, 0] & Image (0 .. N - 1);
               Both : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 2 * Source'Length - 1);
            begin
               XZ_Open_Index (Index, Pair, Status);
               Assert (Status = Ok and then XZ_Stream_Count (Index) = 2, "XZ memory streams");
               XZ_Inspect_Stream (Index, 1, Stream, Status);
               Assert (Status = Ok and then Stream.First_Block = 1 and then Stream.Block_Count = 9
                       and then Stream.Padding_Bytes = 4 and then Stream.Check = XZ_SHA256, "XZ stream one");
               XZ_Inspect_Stream (Index, 2, Stream, Status);
               Assert (Status = Ok and then Stream.First_Block = 10 and then Stream.Plain_Offset = Source'Length
                       and then Stream.File_Offset = Interfaces.Unsigned_64 (N + 4), "XZ stream two");
               XZ_Close_Index (Index);
               XZ_Code_Into (False, Pair, Both.Data.all, Arena, M, Status);
               Assert (Status = Ok and then Both.Data.all = Source & Source, "XZ arena concatenation");
            end;
            N := 0;
            XZ_Start (Session, True, Raw => True, Block_Bytes => 1_024);
            XZ_Update (Session, Source (17 .. 116), Save'Access);
            XZ_Flush (Session, Save'Access);
            XZ_Update (Session, Source (117 .. Source'Last), Save'Access);
            XZ_Finish (Session, Save'Access);
            Assert (LZMA2_Raw_Decompress (Image (0 .. N - 1), Source'Length, Status) = Source
                    and then Status = Ok, "raw streaming resets");
            Received := 0;
            XZ_Start (Session, False, Raw => True, Max_Output_Bytes => Source'Length);
            for I in 0 .. N - 2 loop
               XZ_Update (Session, Image (I .. I), Receive'Access);
            end loop;
            Assert (Received = Source'Length, "raw chunks before terminator");
            XZ_Update (Session, Image (N - 1 .. N - 1), Receive'Access);
            XZ_Finish (Session, Receive'Access);
            Assert (XZ_LZMA2 (Source, Work, Status, Progress => Stop'Access)'Length = 0 and then Status = Cancelled,
                    "XZ encode cancel");
            XZ_Code_Into (True, Source, Image, Arena, M, Status, Progress => Stop'Access);
            Assert (Status = Cancelled and then M = 0, "XZ arena cancel");
            begin
               XZ_Start (Session, True);
               XZ_Update (Session, Source, Save'Access, Stop'Access);
               Assert (False, "XZ session ignored cancellation");
            exception
               when Zlib_Error => null;
            end;
         end Check_Streaming;

         procedure Check_Filters_And_Ranges is
            subtype U64 is Interfaces.Unsigned_64;
            Filter : XZ_Filter_State;
            Workspace : XZ_Decoder_Workspace;
            Diagnostic : aliased XZ_Diagnostic;
            Seen : array (1 .. 2) of Natural := [others => 0];
            procedure Bad_Range (Request : Positive; Offset : U64; B : Byte_Array; More : in out Boolean) is
               pragma Unreferenced (Request, Offset, B, More);
            begin
               Assert (False, "published data for an invalid range batch");
            end Bad_Range;
            Total, Reservation : U64;
            Width : Compression_Workers;
            Repair : constant String := "repaired-xz-test.xz";
            Sidecar : constant String := "advanced-xz-test.xzi";
            Reports : Natural := 0;
            Calls, Details, Observed : Natural := 0;
            Checked : Natural := 0;
            procedure Track (Stats : XZ_Decode_Statistics) is
            begin
               Checked := Checked + 1;
               Assert (Stats.Counters.Literals + Stats.Counters.Stored_Bytes + Stats.Counters.Matched_Bytes
                       = Stats.Plain_Bytes and then Stats.Counters.Dictionary_Resets > 0
                       and then Stats.Counters.Peak_History > 0, "XZ symbol accounting");
               Assert (XZ_JSON (Stats)'Length > 100, "XZ stats JSON");
               Assert (Stats.Location.Block_Number = Checked and then Stats.Elapsed >= 0.0, "XZ decode statistics");
               if Stats.Result = Invalid_Checksum then
                  Assert (Stats.Detection_Offset = Stats.Location.File_Offset +
                            (Stats.Packed_Bytes + 3) / 4 * 4 - 1, "XZ checksum byte");
               end if;
            end Track;
            procedure Detail (Location : XZ_Diagnostic; Reason : Status_Code; Stage : XZ_Failure_Stage) is
            begin
               Details := Details + 1;
               Assert (Reason = Invalid_Checksum and then Location.Block_Number = Details
                       and then Stage = XZ_Integrity, "XZ failure stage " & Stage'Image);
            end Detail;
            procedure Observe (Number : U64; Stats : XZ_Block_Statistics) is
            begin
               Observed := Observed + 1;
               Assert (Number = U64 (Observed) and then Stats.Plain_Bytes > 0 and then Stats.Encoded_Bytes > 0,
                       "XZ streamed statistics");
            end Observe;
            procedure Remote (Offset : U64; B : out Byte_Array; Count : out Natural) is
            begin
               Calls := Calls + 1;
               Count := Natural'Min (7, B'Length);
               B (B'First .. B'First + Count - 1) := Image (Natural (Offset) .. Natural (Offset) + Count - 1);
            end Remote;
            procedure Failure (D : XZ_Diagnostic; Reason : Status_Code) is
            begin
               Reports := Reports + 1;
               Assert (Reason = Invalid_Checksum and then D.Block_Number = Reports, "XZ failure location");
            end Failure;
            procedure Event (E : XZ_Recovery_Event) is
            begin
               Assert (XZ_JSON (E)'Length > 50, "XZ recovery JSON");
               if E.Kind = Skipped_Block then
                  Reports := Reports + 1;
                  Assert (E.Recovered_Offset = 0 and then E.Plain_Bytes = 1_024, "XZ skipped block extent");
               end if;
            end Event;
            procedure Slice (Request : Positive; Offset : U64; B : Byte_Array; More : in out Boolean) is
               Start : constant Natural := Source'First + Natural (Offset);
            begin
               Assert (B = Source (Start .. Start + B'Length - 1), "XZ batch content");
               Seen (Request) := Seen (Request) + B'Length;
               More := True;
            end Slice;
            procedure Consume (B : Byte_Array; More : in out Boolean) is
            begin
               Receive (B);
               More := True;
            end Consume;
            procedure Steps (Managed : Boolean) is
               State : XZ_Step_State;
               In_Pos, Out_Pos, Used, Wrote, Stop : Natural := 0;
            begin
               XZ_Filter_Start (Filter, False, 1_024, 256, Source'Length);
               loop
                  Stop := Natural'Min (In_Pos + 7, N);
                  declare
                     Part : Byte_Array renames Image (In_Pos .. Stop - 1);
                     Target : Byte_Array renames Back
                       (Back'First + Out_Pos .. Natural'Min (Back'Last, Back'First + Out_Pos + 2));
                  begin
                     if Managed then
                        XZ_Decode_Step (Filter, Part, Target, Workspace, Used, Wrote, State, Status, Stop = N);
                     else
                        XZ_Step (Filter, Part, Target, Arena, Used, Wrote, State, Status, Stop = N);
                     end if;
                  end;
                  Assert (Status = Ok and then (State = Stream_Done or else Used + Wrote > 0),
                          "XZ fragmented step" & State'Image & Status'Image);
                  In_Pos := In_Pos + Used;
                  Out_Pos := Out_Pos + Wrote;
                  exit when State = Stream_Done;
               end loop;
               Assert (In_Pos = N and then Out_Pos = Back'Length and then Back = Source, "XZ fragmented decoded");
            end Steps;
         begin
            declare
               Stats : XZ_Block_Statistics;
               Used, Wrote : Natural;
               R : XZ_Step_State;
            begin
               declare
                  Pool : XZ_Worker_Pool;
                  Jobs : XZ_Batch (7 .. 8) := [(4_096, 10_000, 0, Ok), (4_097, 10_000, 0, Ok)];
               begin
                  XZ_Prepare (Pool, 2, Status);
                  Assert (Status = Ok, "XZ prepare pool");
                  XZ_Run_Batch (Pool, True, Jobs, Source, Image, Arena (1 .. 5), Status);
                  Assert (Status = Insufficient_Memory, "XZ pool short arena");
                  XZ_Run_Batch (Pool, True, Jobs, Source, Image, Arena, Status);
                  Assert (Status = Ok, "XZ batch encoding");
                  N := Jobs (7).Written;
                  M := Jobs (8).Written;
                  Image (N .. N + M - 1) := Image (10_000 .. 10_000 + M - 1);
                  Jobs := [(N, 4_096, 0, Ok), (M, 4_097, 0, Ok)];
                  XZ_Run_Batch (Pool, False, Jobs, Image (0 .. N + M - 1), Back, Arena, Status);
                  Assert (Status = Ok and then Back = Source, "XZ batch decoding");
                  declare
                     O : XZ_Options;
                     T : XZ_Tuning;
                     Chain : XZ_Block_Metadata;
                     Rate : U64;
                     Saved : XZ_Parallel_Checkpoint;
                     procedure Pause (Point : XZ_Parallel_Checkpoint; Go : in out Boolean) is
                     begin
                        Go := False;
                        Saved := Point;
                     end Pause;
                     procedure Feed (B : out Byte_Array; Count : out Natural) is
                     begin
                        Count := Natural'Min (7, Natural'Min (N - Pos, B'Length));
                        B (B'First .. B'First + Count - 1) := Image (Pos .. Pos + Count - 1);
                        Pos := Pos + Count;
                     end Feed;
                  begin
                     XZ_Optimize (Source, 1, 1, O, T, Chain, Rate, Status);
                     Assert (Status = Insufficient_Memory, "XZ optimizer budget");
                     XZ_Optimize (Source (17 .. 528), 1, 8_000_000, O, T, Chain, Rate, Status);
                     Assert (Status = Ok and then Rate > 0 and then Chain.Plain_Bytes = 512, "XZ optimizer");
                     XZ_Optimize (Source (17 .. 48), 0, 8_000_000, O, T, Chain, Rate, Status, Exhaustive => True);
                     Assert (Status = Ok and then Chain.Plain_Bytes = 32, "XZ exhaustive filter trials");
                     declare
                        Snapshot : constant Heap_Bytes.Holder :=
                          Heap_Bytes.Create (1, Natural (XZ_Parallel_Checkpoint_Size (997, 256)));
                     begin
                        Pos := 0;
                        N := 0;
                        XZ_Parallel_Stream (Pool, True, Supply'Access, Save'Access, Arena, 997, Status, 256,
                                            Checkpoint => Pause'Access, Pause_At => 1_103,
                                            Checkpoint_Data => Snapshot.Data);
                        Assert (Status = Cancelled and then Saved.Partial and then Saved.Input_Bytes = 1_103
                                and then Pos = 1_103 and then N > 12, "XZ in-block pause");
                        XZ_Parallel_Stream (Pool, True, Supply'Access, Save'Access, Arena, 997, Status, 256,
                                            Resume => Saved, Checkpoint_Data => Snapshot.Data);
                        Assert (Status = Ok, "XZ in-block resume " & Status'Image);
                        Pos := 0;
                        Received := 0;
                        XZ_Parallel_Stream (Pool, False, Feed'Access, Receive'Access, Arena, 997, Status, 256,
                                            Checkpoint => Pause'Access, Pause_At => 27,
                                            Checkpoint_Data => Snapshot.Data);
                        Assert (Status = Cancelled and then Pos = 27 and then Received = 0, "XZ pause decoder");
                        Snapshot.Data (84) := Snapshot.Data (84) xor 1;
                        XZ_Parallel_Stream (Pool, False, Feed'Access, Receive'Access, Arena, 997, Status, 256,
                                            Resume => Saved, Checkpoint_Data => Snapshot.Data);
                        Assert (Status = Invalid_Checksum, "XZ corrupted partial state");
                        Snapshot.Data (84) := Snapshot.Data (84) xor 1;
                        XZ_Parallel_Stream (Pool, False, Feed'Access, Receive'Access, Arena, 997, Status, 256,
                                            Resume => Saved, Checkpoint_Data => Snapshot.Data);
                        Assert (Status = Ok and then Received = Source'Length, "XZ resume decoder " & Status'Image);
                        Pos := 0;
                        N := 0;
                        XZ_Parallel_Stream (Pool, True, Supply'Access, Save'Access, Arena, 997, Status, 256,
                                            Raw => True);
                        Assert (Status = Ok, "XZ prepared raw encode");
                        Pos := 0;
                        Received := 0;
                        XZ_Parallel_Stream (Pool, False, Feed'Access, Receive'Access, Arena, 997, Status, 256,
                                            Raw => True);
                        Assert (Status = Ok and then Received = Source'Length, "XZ prepared raw decode");
                     end;
                     Pos := 0;
                     N := 0;
                     XZ_Parallel_Stream (Pool, True, Supply'Access, Save'Access, Arena, 997, Status, 256,
                                         Filters => [(XZ_Delta, 2, 0)], Blocks_Per_Stream => 3,
                                         Checkpoint => Pause'Access);
                     Assert (Status = Cancelled and then Saved.Encoding and then Saved.Input_Bytes = 2_991
                             and then Saved.Output_Bytes = U64 (N), "XZ parallel encoder pause");
                     Pos := Natural (Saved.Input_Bytes);
                     XZ_Parallel_Stream (Pool, True, Supply'Access, Save'Access, Arena, 997, Status, 256,
                                         Filters => [(XZ_Delta, 2, 0)], Blocks_Per_Stream => 3, Resume => Saved);
                     Assert (Status = Ok, "XZ parallel filtered " & Status'Image);
                     Pos := 0;
                     Received := 0;
                     XZ_Parallel_Stream (Pool, False, Feed'Access, Receive'Access, Arena, 997, Status, 256,
                                         Checkpoint => Pause'Access);
                     Assert (Status = Cancelled and then not Saved.Encoding and then Saved.Output_Bytes = 2_991
                             and then Saved.Input_Bytes + 4 = U64 (Pos), "XZ parallel decoder pause");
                     Pos := Natural (Saved.Input_Bytes);
                     XZ_Parallel_Stream (Pool, False, Feed'Access, Receive'Access, Arena, 997, Status, 256,
                                         Resume => Saved);
                     Assert (Status = Ok and then Received = Source'Length, "XZ parallel concatenation");
                     Pos := 0;
                     Received := 0;
                     XZ_Verified_Stream (Feed'Access, Receive'Access, Source'Length, Status);
                     Assert (Status = Ok and then Received = Source'Length, "XZ verified replay");
                     Pos := 0;
                     Received := 0;
                     XZ_Verified_Stream (Feed'Access, Receive'Access, Source'Length - 1, Status);
                     Assert (Status = Insufficient_Memory and then Received = 0, "XZ verified limit");
                     Pos := 0;
                     Image (N - 1) := Image (N - 1) xor 1;
                     XZ_Verified_Stream (Feed'Access, Receive'Access, Source'Length, Status);
                     Assert (Status /= Ok and then Received = 0, "XZ verified rejection");
                     declare
                        Space : constant Heap_Bytes.Holder :=
                          Heap_Bytes.Create (1, Natural (XZ_Filter_Size (False, 997, 256, Early_Output => True)));
                     begin
                        Pos := 0;
                        XZ_Verified_Into (Feed'Access, Receive'Access, Back, Space.Data.all, 997, Status, 256);
                        Assert (Status /= Ok and then Received = 0, "XZ arena verified rejection");
                        Image (N - 1) := Image (N - 1) xor 1;
                        Pos := 0;
                        XZ_Verified_Into (Feed'Access, Receive'Access, Back, Space.Data.all, 997, Status, 256);
                        Assert (Status = Ok and then Received = Source'Length, "XZ arena verified output");
                     end;
                  end;
                  XZ_Release (Pool);
               end;
               declare
                  Raw : constant Byte_Array := LZMA2_Raw_Compress (Source, Status, Preset => Source);
               begin
                  Assert (Status = Ok and then LZMA2_Raw_Decompress
                          (Raw, Source'Length, Status, Preset => Source) = Source and then Status = Ok,
                          "XZ raw preset " & Status'Image);
                  Assert (LZMA2_Raw_Decompress (Raw, Source'Length, Status)'Length = 0 and then Status /= Ok,
                          "XZ raw missing preset");
                  Assert (LZMA2_Raw_Decompress (Raw, Source'Length - 1, Status, Preset => Source)'Length = 0
                          and then Status = Insufficient_Memory, "XZ preset decoded limit");
                  Assert (LZMA2_Raw_Decompress (Raw (Raw'First .. Raw'Last - 1), Source'Length, Status,
                                                Preset => Source)'Length = 0
                          and then Status = Unexpected_End_Of_Input, "XZ preset missing terminator");
                  Assert (LZMA2_Raw_Decompress (Raw & Byte'(0), Source'Length, Status,
                                                Preset => Source)'Length = 0
                          and then Status = Invalid_Header, "XZ preset trailing data");
                  XZ_Code_Into (True, Source, Image, Arena, N, Status, Raw => True, Preset => Source);
                  Assert (Status = Ok, "XZ preset arena compression " & Status'Image);
                  XZ_Code_Into (False, Image (0 .. N - 1), Back, Arena, M, Status, Raw => True, Preset => Source);
                  Assert (Status = Ok and then M = Source'Length and then Back = Source, "XZ preset arena");
                  XZ_Filter_Start (Filter, True, 997, Raw => True);
                  XZ_Step (Filter, Source (17 .. 21), Image, Arena, Used, N, R, Status, Preset => Source);
                  Assert (Status = Ok and then Used = 5 and then N = 0, "XZ preset input");
                  XZ_Step (Filter, Source (22 .. Source'Last), Image, Arena, Used, N, R, Status, Finish => True);
                  Assert (Status = Ok and then LZMA2_Raw_Decompress
                          (Image (0 .. N - 1), Source'Length, Status, Preset => Source) = Source, "XZ step preset");
               end;
               XZ_Filter_Start (Filter, True, 997, Single_Stream => True);
               XZ_Step (Filter, Source (17 .. 1_305), Image, Arena, Used, N, R, Status);
               declare
                  Copy : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Natural (XZ_Checkpoint_Size (Filter)));
                  A : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, Arena'Length);
                  I, O : U64;
               begin
                  XZ_Save_State (Filter, Arena, Copy.Data.all, Wrote, Status);
                  Assert (Status = Ok, "XZ save encoder");
                  XZ_Restore_State (Filter, A.Data.all, Copy.Data.all, I, O, Status);
                  Assert (Status = Ok and then I = U64 (Used) and then O = U64 (N), "XZ restore encoder");
                  XZ_Step (Filter, Source (1_306 .. Source'Last), Image (N .. Image'Last), A.Data.all,
                           Used, Wrote, R, Status, Finish => True);
                  Assert (Status = Ok and then XZ (Image (0 .. N + Wrote - 1), Status) = Source, "XZ resume encoder");
               end;
               XZ_Analyze_Block (Source, Stats, Status, Filters => [(XZ_Delta, 2, 0)]);
               Assert (Status = Ok and then Stats.Plain_Bytes = Source'Length and then
                       Stats.Literals + Stats.Stored_Bytes + Stats.Matched_Bytes = Source'Length
                       and then Stats.Unfiltered_Bytes > 0 and then Stats.Ratio > 0.0, "XZ block statistics");
               XZ_Filter_Start (Filter, True, 997, Raw => True);
               XZ_Step (Filter, Source, Image, Arena, Used, N, R, Status, Finish => True);
               Assert (Status = Ok and then R = Stream_Done and then Used = Source'Length, "XZ raw step encode");
               XZ_Filter_Start (Filter, False, 997, Raw => True);
               XZ_Step (Filter, Image (0 .. N - 1), Back, Arena, Used, M, R, Status, Finish => True);
               Assert (Status = Ok and then Used = N and then R = Stream_Done and then Back = Source,
                       "XZ raw step decode");
               XZ_Filter_Start (Filter, True, 997, Single_Stream => True, Filters => [(XZ_Delta, 2, 0)],
                                Padding_Bytes => 8, Profile => (Favor_Speed, True, True, 6_144));
               XZ_Step (Filter, Source (17 .. 3_000), Image, Arena, Used, N, R, Status, End_Stream => True);
               Assert (Status = Ok and then R = Stream_Done, "XZ explicit step boundary");
               XZ_Step (Filter, Source (3_001 .. Source'Last), Image (N .. Image'Last), Arena,
                        Used, Wrote, R, Status, Finish => True);
               N := N + Wrote;
               Assert (Status = Ok and then R = Stream_Done and then XZ (Image (0 .. N - 1), Status) = Source
                       and then Status = Ok, "XZ single step profile");
               XZ_Open_Index (Index, Image (0 .. N - 1), Status);
               Assert (Status = Ok and then XZ_Stream_Count (Index) = 2, "XZ stream boundaries");
               XZ_Save_Index (Index, Sidecar, Status);
               Assert (Status = Ok, "XZ persist stream layout");
               XZ_Close_Index (Index);
               Calls := 0;
               XZ_Load_Index (Index, Remote'Unrestricted_Access, U64 (N), Sidecar, Status, Trusted => True);
               Assert (Status = Ok and then Calls = 0 and then XZ_Stream_Count (Index) = 2,
                       "XZ reopen without scan " & Status'Image);
               XZ_Set_Cache (Index, 4_096);
               declare
                  Request : XZ_Prefetch_Request (Index'Access);
                  function Stop_Now return Boolean is (True);
                  Local : Status_Code;
               begin
                  Request.Start (2, 3, 2);
                  XZ_Read_Shared (Index, 0, Back, M, Status, 2);
                  Request.Wait (Local);
                  Assert (Status = Ok and then Local = Ok and then M = Source'Length and then Back = Source,
                          "XZ shared remote read " & Status'Image & Local'Image);
                  Request.Start (1, 1, Cancel => Stop_Now'Unrestricted_Access);
                  Request.Wait (Local);
                  Assert (Local = Cancelled, "XZ prefetch cancellation");
               end;
               Write_Bytes (Path, Image (0 .. N - 1));
               XZ_Rebuild_Index_File (Path, Repair, Source'Length, Blocks, Status, Preserve_Layout => True);
               Assert (Status = Ok and then Read_Bytes (Repair) = Image (0 .. N - 1), "XZ preserve layout");
               XZ_Close_Index (Index);
               XZ_Load_Index (Index, Path, Sidecar, Status, Trusted => True);
               Assert (Status = Ok and then XZ_Read_Indexed (Index, 0, Source'Length, Status) = Source,
                       "XZ trusted local load");
               XZ_Close_Index (Index);
               Image (40) := Image (40) xor 1;
               Write_Bytes (Path, Image (0 .. N - 1));
               XZ_Load_Index (Index, Path, Sidecar, Status);
               Assert (Status = Invalid_Checksum, "XZ stale payload fingerprint");
               Image (40) := Image (40) xor 1;
               Image (0) := Image (0) xor 1;
               Write_Bytes (Path, Image (0 .. N - 1));
               Image (0) := Image (0) xor 1;
               XZ_Rebuild_Index_File (Path, Repair, Source'Length, Blocks, Status, Preserve_Layout => True);
               Assert (Status = Ok and then Read_Bytes (Repair) = Image (0 .. N - 1), "XZ header recovery");
               Write_Bytes (Path, Image (0 .. N - 1));
               XZ_Open_Disk_Index (Index, Path, Status);
               Assert (Status = Ok and then XZ_Read_Indexed (Index, 0, Source'Length, Status) = Source,
                       "XZ disk-backed index");
               XZ_Set_Cache (Index, 4_096);
               XZ_Read_Shared (Index, 1, Back (5 .. 104), M, Status, Read_Ahead => 2);
               Assert (Status = Ok and then Back (5 .. 104) = Source (18 .. 117), "XZ disk read-ahead");
               XZ_Read_Ranges (Index, [(100, 1_100), (500, 1_100)], Slice'Access, Status, Workers => 2, Shared => True);
               Assert (Status = Ok and then Seen = [1_100, 1_100], "XZ shared batched ranges");
               XZ_Close_Index (Index);
               XZ_Open_Disk_Index (Index, Remote'Unrestricted_Access, U64 (N), Status);
               Assert (Status = Ok, "XZ disk remote");
               XZ_Save_Index (Index, Sidecar & ".disk", Status, Disk_Backed => True);
               Assert (Status = Ok, "XZ disk save");
               XZ_Close_Index (Index);
               Calls := 0;
               XZ_Load_Index (Index, Remote'Unrestricted_Access, U64 (N), Sidecar & ".disk", Status,
                              Trusted => True, Disk_Backed => True);
               Assert (Status = Ok and then Calls = 0, "XZ remote disk reopen");
               XZ_Set_Cache (Index, 4_096);
               XZ_Read_Shared (Index, 0, Back (5 .. 104), M, Status, Read_Ahead => XZ_Auto_Read_Ahead);
               Assert (Status = Ok and then XZ_Index_Usage (Index).Decoded_Blocks = 2, "XZ adaptive read-ahead");
               XZ_Close_Index (Index);
               XZ_Load_Index (Index, Path, Sidecar & ".disk", Status, Disk_Backed => True);
               Assert (Status = Ok and then XZ_Read_Indexed (Index, 0, Source'Length, Status) = Source,
                       "XZ direct sidecar read");
               XZ_Save_Index (Index, Sidecar & ".pages", Status, Disk_Backed => True, Paged => True);
               Assert (Status = Ok, "XZ paged save");
               XZ_Close_Index (Index);
               XZ_Load_Index (Index, Path, Sidecar & ".pages", Status, Disk_Backed => True);
               Assert (Status = Ok and then XZ_Read_Indexed (Index, 0, Source'Length, Status) = Source,
                       "XZ paged read " & Status'Image);
               XZ_Close_Index (Index);
               declare
                  Copy : Byte_Array := Read_Bytes (Sidecar & ".pages");
               begin
                  Copy (Copy'Last) := Copy (Copy'Last) xor 1;
                  Write_Bytes (Sidecar & ".pages", Copy);
               end;
               XZ_Load_Index (Index, Path, Sidecar & ".pages", Status, Disk_Backed => True);
               Assert (Status = Ok, "XZ lazy page load");
               XZ_Verify_Block (Index, 1, Status);
               Assert (Status = Invalid_Checksum, "XZ lazy page CRC " & Status'Image);
               XZ_Close_Index (Index);
               Delete_If_Exists (Sidecar & ".pages");
               XZ_Close_Index (Index);
               Delete_If_Exists (Sidecar & ".disk");
               Seen := [others => 0];
               XZ_Close_Index (Index);
               declare
                  Copy : Byte_Array := Read_Bytes (Sidecar);
               begin
                  Copy (Copy'Last) := Copy (Copy'Last) xor 1;
                  Write_Bytes (Sidecar, Copy);
                  XZ_Load_Index (Index, Path, Sidecar, Status, Trusted => True);
                  Assert (Status = Invalid_Checksum, "XZ damaged sidecar CRC");
               end;
               Delete_If_Exists (Path);
               Delete_If_Exists (Repair);
               Delete_If_Exists (Sidecar);
               XZ_Close_Index (Index);
               N := 0;
               XZ_Start (Session, True, Block_Bytes => 997, Workers => 2, Single_Stream => True,
                         Padding_Bytes => 8, Observe => Observe'Unrestricted_Access);
               XZ_Update (Session, Source (17 .. 1_013), Save'Access);
               XZ_Set_Tuning (Session, (4, 16), Tuned);
               XZ_Update (Session, Source (1_014 .. 3_000), Save'Access);
               XZ_End_Stream (Session, Save'Access);
               XZ_Update (Session, Source (3_001 .. Source'Last), Save'Access);
               XZ_End_Stream (Session, Save'Access);
               XZ_Finish (Session, Save'Access);
               Assert (XZ (Image (0 .. N - 1), Status) = Source and then Status = Ok and then Observed = 9,
                       "XZ push boundary");
               N := 0;
               XZ_Start (Session, True, Block_Bytes => 997, Workers => 2, Target_Rate => 5_000_000,
                         Trial_Interval => 3);
               XZ_Update (Session, Source, Save'Access);
               XZ_Finish (Session, Save'Access);
               Assert (XZ (Image (0 .. N - 1), Status) = Source and then Status = Ok, "XZ continuous tuning");
               N := 0;
               XZ_Start (Session, True, Raw => True, Block_Bytes => 997, Workers => 3);
               XZ_Update (Session, Source, Save'Access);
               XZ_Finish (Session, Save'Access);
               Assert (LZMA2_Raw_Decompress (Image (0 .. N - 1), Source'Length, Status) = Source and then
                       Status = Ok and then XZ_Usage (Session).Parallel_Batches > 0, "XZ raw parallel");
               Received := 0;
               XZ_Start (Session, False, Raw => True, Workers => 3);
               XZ_Update (Session, Image (0 .. N - 1), Receive'Access);
               XZ_Finish (Session, Receive'Access);
               Assert (Received = Source'Length and then XZ_Usage (Session).Parallel_Batches > 0,
                       "XZ parallel raw reset decode");
               N := 0;
               XZ_Start (Session, True, Raw => True, Block_Bytes => 997, Workers => 3,
                         Raw_Reset => Reset_Models, Options => (5, 12), Preset => Source (17 .. 600));
               XZ_Update (Session, Source, Save'Access);
               XZ_Finish (Session, Save'Access);
               Assert (LZMA2_Raw_Decompress (Image (0 .. N - 1), Source'Length, Status, 12,
                                              Preset => Source (17 .. 600)) = Source
                       and then Status = Ok, "XZ parallel raw preset " & Status'Image);
               N := 0;
               XZ_Start (Session, True, Block_Bytes => 997, Workers => 3, Target_Rate => 10_000_000_000,
                         Trial_Interval => 100, Adaptive_Workers => True);
               Assert (XZ_Active_Workers (Session) = 1, "XZ adaptive initial width");
               XZ_Update (Session, Source, Save'Access);
               Assert (XZ_Active_Workers (Session) > 1, "XZ adaptive worker growth");
               XZ_Finish (Session, Save'Access);
               Assert (XZ (Image (0 .. N - 1), Status) = Source, "XZ adaptive content");
            end;
            for Policy in XZ_Reset_Policy loop
               N := 0;
               XZ_Start (Session, True, Raw => True, Raw_Reset => Policy);
               XZ_Finish (Session, Save'Access);
               Assert (N = 1 and then Image (0) = 0, "empty raw policy " & Policy'Image);
               N := 0;
               XZ_Start (Session, True, Block_Bytes => 997, Raw => True, Options => (5, 12), Raw_Reset => Policy);
               XZ_Update (Session, Source, Save'Access);
               XZ_Finish (Session, Save'Access);
               Assert (LZMA2_Raw_Decompress (Image (0 .. N - 1), Source'Length, Status, 12) = Source
                       and then Status = Ok, "XZ raw policy " & Policy'Image);
            end loop;
            declare
               Compressed : Byte_Array :=
                 XZ_LZMA2 (Source, Work, Status, (3, 30), Filters => [(XZ_Delta, 2, 0)]);
               H : constant Natural := Compressed'First + 12;
               P : constant Natural := H + 4 * (Natural (Compressed (H)) + 1);
               Extent : XZ_Confidence := Missing;
               procedure Remember (E : XZ_Fragment_Extent) is
               begin
                  Extent := E.Confidence;
               end Remember;
               procedure Receive_Block (Pos, Offset : U64; B : Byte_Array; More : in out Boolean) is
               begin
                  Assert (Pos > 12 and then Offset = 0 and then B = Source, "XZ inferred compressed history");
                  More := True;
               end Receive_Block;
            begin
               XZ_Open_Index (Index, Compressed, Status);
               XZ_Inspect_Block (Index, 1, Info, Status);
               Assert (Status = Ok and then Info.Dictionary_Bytes = 2 ** 30 and then Compressed (P) >= 224,
                       "XZ GiB dictionary");
               XZ_Close_Index (Index);
               XZ_Recover_Tail (Compressed (H .. P + 16), Back, M, Status, 2 ** 30);
               Assert (Status = Ok and then M in 1 .. Source'Length - 1 and then
                         Back (5 .. 4 + M) = Source (17 .. 16 + M), "XZ compressed tail " & Status'Image);
               Compressed (P) := 127;
               XZ_Open_Index (Index, Compressed, Status);
               XZ_Recover_Fragments (Index, 1, Receive_Block'Access, Blocks, Status, Report => Remember'Access);
               Assert (Status = Ok and then Extent = Verified and then Blocks = Source'Length,
                       "XZ recovered compressed Delta " & Status'Image);
               XZ_Close_Index (Index);
            end;
            for Goal in XZ_Goal loop
               declare
                  B : constant Byte_Array :=
                    XZ_LZMA2 (Source (17 .. 700), Work, Status,
                              Profile => (Goal, True, False, 6_144));
               begin
                  Assert (Status = Ok and then B (B'First + 16) = 1, "XZ dictionary property " & Goal'Image);
                  Assert (XZ (B, Status) = Source (17 .. 700) and then Status = Ok, "XZ profile " & Goal'Image);
               end;
            end loop;
            N := 0;
            XZ_Start (Session, True, Block_Bytes => 1_024, Workers => 3, Single_Stream => True, Store_Sizes => True,
                      Profile => (Favor_Speed, True, True, 6_144), Spill_Threshold => 3, Check => XZ_CRC64);
            for I in Source'Range loop
               XZ_Update (Session, Source (I .. I), Save'Access);
            end loop;
            XZ_Finish (Session, Save'Access);
            Assert (XZ_Usage (Session).Parallel_Batches > 0 and then XZ_Usage (Session).Spilled_Bytes > 0
                    and then XZ_Usage (Session).Blocks = 9 and then XZ_Usage (Session).Output_Bytes = U64 (N),
                    "XZ parallel spill");
            Received := 0;
            XZ_Start (Session, False, Block_Bytes => 1_024, Workers => 3,
                      Max_Dictionary_Bytes => 6_144, Spill_Threshold => 3);
            for I in 0 .. N - 1 loop
               XZ_Update (Session, Image (I .. I), Receive'Access);
            end loop;
            XZ_Finish (Session, Receive'Access);
            Assert (XZ_Usage (Session).Parallel_Batches > 0 and then Received = Source'Length
                    and then XZ_Usage (Session).Spilled_Bytes > 0, "XZ push workers");
            declare
               R : XZ_Step_State;
               Used, Wrote : Natural;
               Empty : Byte_Array (1 .. 0);
            begin
               XZ_Filter_Start (Filter, False, 1_024, 256);
               XZ_Step (Filter, Image (0 .. N - 1), Empty, Arena, Used, Wrote, R, Status, Finish => True);
               Assert (R = Need_Output and then Wrote = 0 and then Used < N, "XZ zero output backpressure");
               XZ_Filter_Start (Filter, False, 1_024, 256);
               XZ_Step (Filter, Image (0 .. N - 2), Back, Arena, Used, Wrote, R, Status, Finish => True);
               Assert (R = Step_Error and then Status = Unexpected_End_Of_Input, "XZ partial trailer");
               XZ_Filter_Start (Filter, False, 1_024, 256);
               XZ_Step (Filter, Image (0 .. N - 1), Back, Arena (1 .. 10), Used, Wrote, R, Status);
               Assert (R = Step_Error and then Status = Insufficient_Memory and then Used = 0, "XZ short scratch");
            end;
            Steps (False);
            Steps (True);
            Steps (True);
            declare
               Last : constant Natural := N;
            begin
               Pos := 0;
               N := 0;
               Compress_Stream (XZ_Stream, Supply'Access, Save'Access, Status, Workers => 2,
                                XZ_Block_Bytes => 1_024, Check => XZ_CRC64, Store_Sizes => True,
                                Profile => (Favor_Speed, True, True, 6_144));
               Assert (Status = Ok and then N = Last and then XZ (Image (0 .. N - 1), Status) = Source
                       and then Status = Ok, "XZ adaptive stream profile");
            end;
            XZ_Plan_Decoding (XZ_Decode_Memory (1_024, 256, 2), 1_024, 256, 16, Width, Reservation, Status);
            Assert (Status = Ok and then Width = 2 and then Reservation = XZ_Decode_Memory (1_024, 256, 2),
                    "XZ worker budget");
            XZ_Verify (Image (0 .. N - 1), Source'Length, Total, Status,
                       Max_Dictionary_Bytes => 6_143, Diagnostic => Diagnostic'Access);
            Assert (Status = Insufficient_Memory and then Diagnostic.Block_Number = 1
                    and then Diagnostic.Stream_Number = 1, "XZ dictionary ceiling");
            XZ_Open_Index (Index, Image (0 .. N - 1), Status);
            Assert (Status = Ok and then XZ_Block_Count (Index) = 9, "XZ batch index");
            XZ_Set_Cache (Index, 4_096);
            XZ_Read_Ranges (Index, [(100, 10), (Source'Length, 1)], Bad_Range'Access, Status);
            Assert (Status = Invalid_Header, "XZ invalid batch");
            XZ_Read_Into (Index, 0, Back, M, Status, Max_Block_Bytes => 1_023);
            Assert (Status = Insufficient_Memory and then M = 0, "XZ verified range block limit");
            XZ_Read_Ranges (Index, [(100, 1_100), (500, 1_100)], Slice'Access, Status, Workers => 3);
            Assert (Status = Ok and then Seen = [1_100, 1_100] and then XZ_Index_Usage (Index).Decoded_Blocks = 2,
                    "XZ overlapping ranges");
            XZ_Read_Into (Index, 100, Back (5 .. 1_104), M, Status);
            Assert (Status = Ok and then M = 1_100 and then Back (5 .. 1_104) = Source (117 .. 1_216)
                    and then XZ_Index_Usage (Index).Cache_Hits = 2, "XZ cached slices");
            Assert (XZ_Read_Indexed (Index, 100, 1_100, Status) = Source (117 .. 1_216)
                    and then Status = Ok and then XZ_Index_Usage (Index).Cache_Hits = 4, "XZ cache reuse");
            XZ_Verify_Block (Index, 2, Status, Diagnostic'Access);
            Assert (Status = Ok and then Diagnostic.Block_Number = 2
                    and then XZ_Index_Usage (Index).Decoded_Blocks = 3, "XZ uncached block verification");
            XZ_Inspect_Block (Index, 2, Info, Status);
            Assert (Status = Ok and then XZ_Index_Usage (Index).Parallel_Batches > 0, "XZ corruption target");
            XZ_Save_Index (Index, Sidecar, Status);
            Assert (Status = Ok, "XZ sidecar");
            XZ_Close_Index (Index);
            Write_Bytes (Path, Image (0 .. N - 1));
            XZ_Load_Index (Index, Path, Sidecar, Status);
            Assert (Status = Ok and then XZ_Read_Indexed (Index, 0, Source'Length, Status) = Source, "XZ reload");
            XZ_Close_Index (Index);
            Write_Bytes (Sidecar, [0]);
            XZ_Load_Index (Index, Path, Sidecar, Status);
            Assert (Status = Invalid_Header, "XZ sidecar truncated");
            Delete_If_Exists (Sidecar);
            Delete_If_Exists (Path);
            declare
               Table : aliased XZ_Block_Table := [1 .. 9 => <>];
               Dir : aliased XZ_Stream_Table := [1 .. 1 => <>];
               Cache : aliased Byte_Array := [4 .. 2_051 => 0];
            begin
               XZ_Open_Index (Index, Remote'Unrestricted_Access, U64 (N), Status,
                              Storage => (Table'Unchecked_Access, Dir'Unchecked_Access));
               Assert (Status = Ok, "XZ borrowed remote index");
               XZ_Set_Cache (Index, 2_048, Least_Recently_Used, Cache'Unchecked_Access, 2);
               XZ_Prefetch (Index, 1, 2, Status, Workers => 2);
               Assert (Status = Ok and then XZ_Read_Indexed (Index, 0, 100, Status, 2) = Source (17 .. 116),
                       "XZ remote prefetch");
               XZ_Prefetch (Index, 3, 1, Status);
               Assert (Status = Ok and then XZ_Read_Indexed (Index, 0, 100, Status, 2) = Source (17 .. 116)
                       and then XZ_Index_Usage (Index).Cache_Hits = 2, "XZ LRU");
               XZ_Close_Index (Index);
            end;
            XZ_Close_Index (Index);
            declare
               Last : constant Natural := Natural (Info.File_Offset) - 1;
            begin
               Image (Last) := Image (Last) xor 1;
               XZ_Open_Index (Index, Image (0 .. N - 1), Status);
               Assert (Status = Ok, "XZ metadata before corruption");
               XZ_Verify_Block (Index, 2, Status);
               Assert (Status = Ok, "XZ verify unrelated block");
               XZ_Verify_Block (Index, 1, Status, Diagnostic'Access);
               Assert (Status = Invalid_Checksum and then Diagnostic.File_Offset = 12
                       and then Diagnostic.Block_Number = 1, "XZ damage location");
               XZ_Close_Index (Index);
               declare
                  Second : constant Natural := Natural (Info.File_Offset + (Info.Unpadded_Bytes + 3) / 4 * 4) - 1;
               begin
                  Image (Second) := Image (Second) xor 1;
                  XZ_Open_Index (Index, Image (0 .. N - 1), Status);
                  XZ_Verify_All (Index, Blocks, Status, Failure'Access, Workers => 3, Detail => Detail'Access,
                                 Observe => Track'Access);
                  Assert (Details = 2 and then Checked = 9, "XZ detailed verification");
                  Assert (Status = Invalid_Checksum and then Blocks = 2 and then Reports = 2, "XZ verify all");
                  XZ_Close_Index (Index);
                  Write_Bytes (Path, Image (0 .. N - 1));
                  Reports := 0;
                  XZ_Rebuild_Index_File (Path, Repair, Source'Length, Blocks, Status, Report => Event'Access);
                  Assert (Status = Ok and then Blocks = 7 and then Reports = 2, "XZ extent reports");
                  XZ_Repair_File (Path, Repair, Source'Length, Blocks, Status, Strict => True);
                  Assert (Status = Invalid_Checksum, "XZ strict repair");
                  XZ_Open_Index (Index, Repair, Status);
                  Assert (Status = Ok and then XZ_Block_Count (Index) = 7, "XZ strict destination unchanged");
                  XZ_Close_Index (Index);
                  Delete_If_Exists (Path);
                  Delete_If_Exists (Repair);
                  Image (Second) := Image (Second) xor 1;
               end;
               Image (Last) := Image (Last) xor 1;
            end;
            Image (N - 1) := 0;
            declare
               Fixed : constant Byte_Array := XZ_Rebuild_Index (Image (0 .. N - 1), Source'Length, Blocks, Status);
            begin
               Assert (Status = Ok and then Blocks = 9 and then XZ (Fixed, Status) = Source
                       and then Status = Ok, "XZ rebuilt index");
            end;
            Write_Bytes (Path, Image (0 .. N - 1));
            XZ_Rebuild_Index_File (Path, Repair, Source'Length, Blocks, Status);
            Assert (Status = Ok and then Blocks = 9, "XZ file index reconstruction");
            XZ_Open_Index (Index, Repair, Status);
            Assert (Status = Ok and then XZ_Read_Indexed (Index, 0, Source'Length, Status) = Source,
                    "XZ rebuilt file content");
            XZ_Close_Index (Index);
            XZ_Repair_File (Path, Repair, Source'Length, Blocks, Status);
            Assert (Status = Ok and then Blocks = 9, "XZ repair");
            Received := 0;
            XZ_File_To_Consumer_64 (Repair, 2 ** 34, 2 ** 34, Consume'Access, Total, Status);
            Assert (Status = Ok and then Total = Source'Length and then Received = Source'Length, "XZ repaired file");
            Delete_If_Exists (Path);
            Delete_If_Exists (Repair);
            declare
               Unchecked : constant Byte_Array := XZ_LZMA2 (Source, Work, Status, Check => XZ_None);
            begin
               Assert (XZ_Rebuild_Index (Unchecked, Source'Length, Blocks, Status,
                                         Policy => Reject_Unchecked)'Length = 0
                       and then Status = Unsupported_Method, "XZ array reject unchecked");
               Assert (XZ_Rebuild_Index (Unchecked, Source'Length, Blocks, Status, Policy => Include_Unchecked)
                       = Unchecked and then Status = Ok, "XZ array preserve unchecked");
               Write_Bytes (Path, Unchecked);
            end;
            XZ_Rebuild_Index_File (Path, Repair, Source'Length, Blocks, Status, Policy => Reject_Unchecked);
            Assert (Status = Unsupported_Method and then Blocks = 0, "XZ reject unchecked");
            XZ_Rebuild_Index_File (Path, Repair, Source'Length, Blocks, Status, Policy => Include_Unchecked,
                                   Strict => True);
            Assert (Status = Ok and then Blocks = 1, "XZ opt into unchecked");
            Delete_If_Exists (Path);
            Delete_If_Exists (Repair);
         end Check_Filters_And_Ranges;

      begin
         for I in Source'Range loop
            Source (I) := Byte (I mod 256);
         end loop;
         for Raw in Boolean loop
            for Check in XZ_Check loop
               XZ_Code_Into (True, Source, Image, Arena, N, Status, Options, Tuned, Check, Raw);
               Assert (Status = Ok and then N < 512, "XZ arena compression");
               if Raw then
                  Assert (LZMA2_Raw_Decompress (Image (0 .. N - 1), Source'Length, Status, 25) = Source
                          and then Status = Ok, "XZ arena to raw");
                  Assert (LZMA2_Raw_Compress (Source, Status, Options, Tuned) = Image (0 .. N - 1)
                          and then Status = Ok, "XZ raw identity");
                  Assert (LZMA2_Raw_Decompress (Image (0 .. N - 1), Source'Length - 1, Status)'Length = 0
                          and then Status = Insufficient_Memory, "raw LZMA2 limit");
                  Image (N) := 0;
                  Assert (LZMA2_Raw_Decompress (Image (0 .. N), Source'Length, Status)'Length = 0
                          and then Status = Invalid_Header, "raw LZMA2 trailing bytes");
               else
                  Assert (XZ_LZMA2 (Source, Work, Status, Options, Check => Check, Tuning => Tuned)
                          = Image (0 .. N - 1) and then Status = Ok, "XZ arena identity");
               end if;
               XZ_Code_Into (False, Image (0 .. N - 1), Back, Arena, M, Status, Options, Raw => Raw);
               Assert (Status = Ok and then M = Source'Length and then Back = Source, "XZ arena decode");
               XZ_Code_Into (False, Image (0 .. N - 1), Back (6 .. Back'Last), Arena, M, Status, Options, Raw => Raw);
               Assert (Status = Insufficient_Memory and then M = 0, "XZ small destination");
            end loop;
         end loop;
         XZ_Code_Into (True, Source, Image, Arena (1 .. 128),
                       N, Status, Options, Tuned);
         Assert (Status = Insufficient_Memory and then N = 0, "XZ small arena");
         Assert (XZ_LZMA2 (Source, Work, Status, Tuning => (LC => 4, LP => 1, others => <>))'Length = 0
                 and then Status = Unsupported_Method, "XZ rejects excessive context");
         N := 0;
         XZ_Start (Session, True, Block_Bytes => 4_096, Tuning => (Auto_Filter => True, others => <>));
         XZ_Update (Session, Source (17 .. 116), Save'Access);
         Assert (N = 0, "XZ pending before flush");
         XZ_Flush (Session, Save'Access);
         Assert (N > 0 and then Image (14) = 3, "XZ automatic delta selection");
         Save ([0, 0, 0, 0]);
         XZ_Update (Session, Source (117 .. Source'Last), Save'Access);
         XZ_Finish (Session, Save'Access);
         Push_Decode;
         begin
            XZ_Finish (Session, Receive'Access);
            Assert (False, "XZ double finish");
         exception
            when Status_Error => null;
         end;
         for Check in XZ_Check loop
            N := 0;
            Pos := 0;
            Compress_Stream (XZ_Stream, Supply'Access, Save'Access, Status, Workers => 2,
                             XZ_Settings => Options, XZ_Block_Bytes => 4_096, Tuning => Tuned,
                             Filters => [(XZ_Delta, 1, 0)], Check => Check);
            Assert (Status = Ok, "XZ tuned streaming");
            Push_Decode;
         end loop;
         Write_Bytes (Path, Image (0 .. N - 1));
         XZ_Open_Index (Index, Path, Status);
         Assert (Status = Ok and then XZ_Block_Count (Index) = 3 and then XZ_Stream_Count (Index) = 1,
                 "XZ block count");
         XZ_Inspect_Block (Index, 2, Info, Status);
         Assert (Status = Ok and then Info.Stream_Number = 1 and then Info.Plain_Offset = 4_096
                 and then Info.Plain_Bytes = 4_096 and then Info.Dictionary_Bytes = 2 ** 25
                 and then Info.Check = XZ_SHA256 and then Info.Filter_Count = 1
                 and then Info.Filters (1).Kind = XZ_Delta, "XZ inspect tuned block");
         XZ_Close_Index (Index);
         Delete_If_Exists (Path);
         Image (Natural (Info.File_Offset) - 1) := Image (Natural (Info.File_Offset) - 1) xor 1;
         Received := 4_096;
         XZ_Recover (Image (0 .. N - 1), Source'Length, Salvage'Access, Blocks, Status);
         Assert (Status = Ok and then Blocks = 2 and then Received = Source'Length, "XZ salvage after checksum error");
         begin
            Push_Decode;
            Assert (False, "XZ push accepted damaged check");
         exception
            when Zlib_Error => Assert (Received = 0, "XZ no damaged output");
         end;
         XZ_Close (Session);
         Check_Streaming;
         Check_Filters_And_Ranges;
      end Check_Advanced;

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
      Check_Advanced;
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

   procedure Test_XZ_Destinations (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Path : constant String := "xz-source-preserved.xz";
      Status : Status_Code;
      Data : constant Byte_Array := XZ_LZMA2 ([1, 2, 3], Status);
      Index : XZ_Seek_Index;
      procedure Reject (Destination : String) is
      begin
         XZ_Open_Index (Index, Path, Status);
         Assert (Status = Ok, "open source");
         XZ_Save_Index (Index, Destination, Status);
         XZ_Close_Index (Index);
         Assert (Status = Invalid_Header and then Read_Bytes (Path) = Data, "index must preserve source");
         XZ_Build_Checkpoints (Path, Destination, 2, 3, 4_000_000, Status);
         Assert (Status = Invalid_Header and then Read_Bytes (Path) = Data, "checkpoints must preserve source");
      end Reject;
   begin
      Assert (Status = Ok, "create XZ source");
      Write_Bytes (Path, Data);
      Reject (Path);
      Reject ("./" & Path);
      Reject (Ada.Directories.Full_Name (Path));
      Delete_If_Exists (Path);
   end Test_XZ_Destinations;

   procedure Test_Read_Counts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Status : Status_Code;
      Total : Interfaces.Unsigned_64;
      procedure Excess (Data : out Byte_Array; Count : out Natural) is
      begin
         Data := [others => 0];
         Count := Data'Length + 1;
      end Excess;
      procedure Unexpected (Data : Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Data, Continue);
      begin
         Assert (False, "unexpected callback");
      end Unexpected;
   begin
      for Format in Stream_Format loop
         case Format is
            when LZ4_Frame => LZ4_Decompress_Stream (Excess'Access, Unexpected'Access, 32, Total, Status);
            when Brotli_Stream => Brotli_Decompress_Stream (Excess'Access, Unexpected'Access, 32, Total, Status);
            when BZip2_Stream => BZip2_Decompress_Stream (Excess'Access, Unexpected'Access, 32, Total, Status);
            when XZ_Stream => XZ_Decompress_Stream (Excess'Access, Unexpected'Access, 32, Total, Status);
         end case;
         Assert (Status = Input_File_Error and then Total = 0, Format'Image & " oversized count " & Status'Image);
      end loop;
   end Test_Read_Counts;

   procedure Test_LZ4_Delivery (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Zlib;
      Status : Status_Code;
      Total : Interfaces.Unsigned_64;
      Header_Status : Status_Code;
      Small : constant Byte_Array := LZ4_Compress ([1, 2, 3], Header_Status, (Content_Size => 3, others => <>));
      Frame : Byte_Array := LZ4_Compress ([1, 2, 3, 4], Status, (Content_Size => 4, others => <>));
      Next : Natural := Frame'First;
      Received : Natural := 0;
      procedure Read (Data : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Frame'Last - Next + 1, Data'Length);
         Data (Data'First .. Data'First + Count - 1) := Frame (Next .. Next + Count - 1);
         Next := Next + Count;
      end Read;
      procedure Consume (Data : Byte_Array; Continue : in out Boolean) is
      begin
         Received := Received + Data'Length;
         Continue := True;
      end Consume;
   begin
      Assert (Header_Status = Ok and then Status = Ok, "LZ4 fixtures");
      --  Keep a valid descriptor checksum while declaring one byte too few.
      Frame (Frame'First .. Frame'First + 14) := Small (Small'First .. Small'First + 14);
      LZ4_Decompress_Stream (Read'Access, Consume'Access, 4, Total, Status);
      Assert (Status = Invalid_Header and then Total = 0 and then Received = 0, "rejected block was counted");
   end Test_LZ4_Delivery;

   overriding procedure Register_Tests
     (T : in out Test_Case)
   is
      use AUnit.Test_Cases;
   begin
      Registration.Register_Routine (T, Test_XZ_Destinations'Access, "XZ metadata preserves the source");
      Registration.Register_Routine (T, Test_Read_Counts'Access, "decoder callback counts");
      Registration.Register_Routine (T, Test_LZ4_Delivery'Access, "LZ4 delivery accounting");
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
