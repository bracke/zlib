with Ada.Command_Line;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Text_IO;
with Heap_Meter;
with Interfaces;
with Zlib; use Zlib;
with Zlib.PPMd7;

procedure Measure_Heap is
   package CLI renames Ada.Command_Line;
   package Meter renames Heap_Meter;
   use type Interfaces.Unsigned_32, Meter.Bytes;
   type Codec is (Zlib_Stream, Stored, Gzip_Stream, Deflate_Stream, Zstd, Zstd_Filtered,
                  Zstd_Prepared, Zstd_Arena, Zip_File, Bzip2, Lzma, Lzma2, Alone, Ppmd);
   type Direction is (Encode, Decode);
   Kind : constant Codec := Codec'Value (CLI.Argument (1));
   Mode : constant Direction := Direction'Value (CLI.Argument (2));
   Size : constant Positive := Positive'Value (CLI.Argument (3));
   Refuse : constant Natural := Natural'Value (CLI.Argument (4));
   Seed : Interfaces.Unsigned_32 := 1;
   type Buffer is access Byte_Array;
   Plain : constant Buffer := new Byte_Array (1 .. Size);
   Packed : Buffer;
   Arena : constant Buffer := new Byte_Array (1 .. 131_072);
   Dest : constant Buffer := new Byte_Array (1 .. 2 * Size + 65_536);
   Status : Status_Code := Ok;
   Made : Natural := 0;
   type Outcome is (Incomplete, Returned, Out_Of_Memory, Stream_Error, Unexpected);
   Result : Outcome := Incomplete;
   Prepared : Meter.Bytes := 0;

   function Compress_Input return Byte_Array is
   begin
      case Kind is
         when Zlib_Stream | Deflate_Stream => return Deflate (Plain.all, Status => Status);
         when Stored => return Deflate_Stored (Plain.all, Status);
         when Gzip_Stream => return GZip (Plain.all, Status => Status);
         when Zstd | Zstd_Filtered | Zstd_Prepared => return Zstd_Compress (Plain.all, Status);
         when Zstd_Arena =>
            Zstd_Compress_Arena (Plain.all, Dest.all, Arena.all, Made, Status);
            return Dest (1 .. Made);
         when Zip_File => return ZIP (Plain.all, "data", Auto, Status);
         when Bzip2 => return Seven_Zip_BZip2 (Plain.all, "data", Status);
         when Lzma => return Seven_Zip_LZMA (Plain.all, "data", Status);
         when Lzma2 => return Seven_Zip_LZMA2 (Plain.all, "data", Status);
         when Alone => return LZMA_Alone_Compress (Plain.all, Status);
         when Ppmd => return Zlib.PPMd7.Compress (Plain.all, 6, 1_048_576);
      end case;
   end Compress_Input;

   function Restore (Data : Byte_Array) return Byte_Array is
   begin
      case Kind is
         when Zlib_Stream | Deflate_Stream | Stored | Gzip_Stream => return Inflate (Data, Status);
         when Zstd | Zstd_Filtered | Zstd_Prepared | Zstd_Arena => return Zstd_Decompress (Data, Status);
         when Zip_File => return Extract_ZIP (Data, "data", Status);
         when Bzip2 | Lzma | Lzma2 => return Extract_Seven_Zip (Data, "data", Status);
         when Alone => return LZMA_Alone (Data, Status, Size);
         when Ppmd => return Zlib.PPMd7.Decompress (Data, Size, 6, 1_048_576, Status);
      end case;
   end Restore;

   procedure Save (Data : Byte_Array) is
   begin
      Made := Data'Length;
      Dest (1 .. Made) := Data;
   end Save;

   procedure Filter (Source : Byte_Array) is
      use Ada.Streams;
      Input : constant Stream_Element_Array (1 .. Stream_Element_Offset (Source'Length))
        with Import, Address => Source'Address;
      Output : Stream_Element_Array (1 .. Stream_Element_Offset (Dest'Length))
        with Import, Address => Dest.all'Address;
      Taken, Written : Stream_Element_Offset := 0;
      Encoder : Compression_Filter_Type;
      Decoder : Filter_Type;
   begin
      if Mode = Encode then
         Deflate_Init (Encoder);
         Compress (Encoder, Input, Taken, Output, Written, Finish);
         Compress_Close (Encoder);
      else
         Inflate_Init (Decoder);
         Translate (Decoder, Input, Taken, Output, Written, Finish);
         Close (Decoder);
      end if;
      pragma Assert (Taken = Input'Last);
      Made := Natural (Written);
   exception
      when others =>
         Close (Decoder, Ignore_Error => True);
         raise;
   end Filter;

   procedure Measure is
      Source : constant Buffer := (if Mode = Encode then Plain else Packed);
      Space : Zstd_Workspace;
      F : Zstd_Filter;
      Taken, Used, Count : Natural := 0;
   begin
      case Kind is
         when Deflate_Stream => Filter (Source.all);
         when Zstd_Prepared =>
            Zstd_Prepare (Space);
            Prepared := Meter.Live;
            if Mode = Encode then
               Zstd_Compress_Into (Space, Source.all, Dest.all, Made, Status);
            else
               Zstd_Decompress_Into (Space, Source.all, Dest.all, Made, Status);
            end if;
            Zstd_Release (Space);
         when Zstd_Filtered =>
            Zstd_Init (F, (if Mode = Encode then Zstd_Encode else Zstd_Decode));
            while not Zstd_Stream_End (F) loop
               Zstd_Translate (F, Source (Source'First + Taken .. Source'Last), Used,
                               Dest (Made + 1 .. Natural'Min (Made + 4096, Dest'Last)), Count, Finish);
               Taken := Taken + Used;
               Made := Made + Count;
               pragma Assert (Used + Count > 0 or else Zstd_Stream_End (F));
            end loop;
            Zstd_Close (F);
         when Zstd_Arena =>
            if Mode = Encode then
               Zstd_Compress_Arena (Source.all, Dest.all, Arena.all, Made, Status);
            else
               Zstd_Decompress_Arena (Source.all, Dest.all, Arena.all, Made, Status);
            end if;
         when others =>
            if Mode = Encode then
               Save (Compress_Input);
            else
               Save (Restore (Packed.all));
            end if;
      end case;
   end Measure;
begin
   for Value of Plain.all loop
      Seed := Seed * 1_664_525 + 1_013_904_223;
      Value := Byte (Interfaces.Shift_Right (Seed, 26));
   end loop;
   if Mode = Decode then
      Packed := new Byte_Array'(Compress_Input);
      pragma Assert (Status = Ok);
      Made := 0;
   end if;
   declare
      task Runner with Storage_Size => 8 * 1_024 * 1_024;
      task body Runner is
      begin
         Meter.Start (Refuse);
         Measure;
         Meter.Stop;
         Result := Returned;
      exception
         when Storage_Error =>
            Meter.Stop;
            Result := Out_Of_Memory;
         when Zlib_Error =>
            Meter.Stop;
            Result := Stream_Error;
         when E : others =>
            Meter.Stop;
            Result := Unexpected;
            Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Ada.Exceptions.Exception_Information (E));
      end Runner;
   begin
      null;
   end;
   Ada.Text_IO.Put_Line
     (Kind'Image & "," & Mode'Image & "," & Size'Image & "," & Refuse'Image & "," & Meter.Calls'Image
      & "," & Meter.Peak'Image & "," & Prepared'Image
      & "," & Meter.Live'Image & "," & Result'Image & "," & Status'Image);
   if Result = Returned and then Status = Ok then
      if Mode = Encode then
         pragma Assert (Restore (Dest (1 .. Made)) = Plain.all and then Status = Ok);
      else
         pragma Assert (Dest (1 .. Made) = Plain.all);
      end if;
   elsif not Meter.Refused then
      CLI.Set_Exit_Status (CLI.Failure);
   elsif Result = Returned then
      if Status /= Insufficient_Memory or else Made /= 0 then
         CLI.Set_Exit_Status (CLI.Failure);
      end if;
   elsif Kind not in Deflate_Stream | Zstd_Filtered | Zstd_Prepared | Ppmd
     or else Result not in Out_Of_Memory | Stream_Error
   then
      CLI.Set_Exit_Status (CLI.Failure);
   end if;
   if Meter.Overflowed or else (Kind = Zstd_Arena and then Meter.Calls /= 0)
     or else Meter.Live /= 0 or else (Refuse > 0 and then not Meter.Refused) then
      CLI.Set_Exit_Status (CLI.Failure);
   end if;
end Measure_Heap;
