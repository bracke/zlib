with Ada.Command_Line;
with Ada.Exceptions;
with Ada.Streams;
with Ada.Text_IO;
with GNAT.Task_Stack_Usage;
with Interfaces;
with System.Secondary_Stack;
with Zlib; use Zlib;

--  Run one operation per process. Keep caller buffers and fixture creation
--  outside the measured task. GNAT's -u binder option paints the task stack.
procedure Measure_Stack is
   package CLI renames Ada.Command_Line;
   package IO renames Ada.Text_IO;
   type Operation is
     (Idle, Alone_Encode, Alone_Decode,
      Deflate_One, Deflate_Store, Inflate_One, Gzip_One, Gunzip_One, Raw_One, Deflate_Filter, Inflate_Filter,
      Deflate_Chunked, Inflate_Chunked, Zstd_One, Unzstd_One, Zstd_Callback, Unzstd_Callback,
      Zstd_Resumable, Unzstd_Resumable,
      Zstd_Into, Unzstd_Into, Zstd_Arena, Unzstd_Arena, Unzstd_Arena_Exact);
   Op : constant Operation := Operation'Value (CLI.Argument (1));
   subtype Sample_Size is Positive range 1 .. 1_048_576;
   Size : constant Sample_Size := Sample_Size'Value (CLI.Argument (2));
   type Pattern is (Repeated, Six_Bit);
   Data_Kind : constant Pattern := (if CLI.Argument_Count > 3 then Pattern'Value (CLI.Argument (4)) else Repeated);
   use type Interfaces.Unsigned_32;
   Seed : Interfaces.Unsigned_32 := 1;
   Level : constant Zstd_Level := (if CLI.Argument_Count > 2 then Zstd_Level'Value (CLI.Argument (3)) else 3);
   type Buffer is access Byte_Array;
   Plain : constant Buffer := new Byte_Array (1 .. Size);
   Source : Buffer := Plain;
   Dest : constant Buffer := new Byte_Array (1 .. 2 * Size + 65_536);
   Arena : constant Buffer := new Byte_Array (1 .. 131_072);
   Space : Zstd_Workspace;
   Status : Status_Code := Ok;
   Made, Taken : Natural := 0;
   Success : Boolean := False;

   procedure Read (Bytes : out Byte_Array; Count : out Natural) is
   begin
      Count := Natural'Min (Source'Length - Taken, Bytes'Length);
      Bytes (Bytes'First .. Bytes'First + Count - 1) :=
        Source (Source'First + Taken .. Source'First + Taken + Count - 1);
      Taken := Taken + Count;
   end Read;

   procedure Write (Bytes : Byte_Array) is
   begin
      Dest (Made + 1 .. Made + Bytes'Length) := Bytes;
      Made := Made + Bytes'Length;
   end Write;

   procedure Consume (Bytes : Byte_Array; Continue : in out Boolean) is
   begin
      Write (Bytes);
      Continue := True;
   end Consume;

   procedure Resumable (Mode : Zstd_Mode) with No_Inline;
   procedure Resumable (Mode : Zstd_Mode) is
      F : Zstd_Filter;
      Used, Count : Natural;
   begin
      Zstd_Init (F, Mode, Level);
      while not Zstd_Stream_End (F) loop
         Zstd_Translate (F, Source (Source'First + Taken .. Source'Last), Used,
                         Dest (Made + 1 .. Natural'Min (Made + 4_096, Dest'Last)), Count, Finish);
         Taken := Taken + Used;
         Made := Made + Count;
         pragma Assert (Used + Count > 0 or else Zstd_Stream_End (F));
      end loop;
      Zstd_Close (F);
   end Resumable;

   use Ada.Streams;
   type Stream_Buffer is access Stream_Element_Array;
   Input : Stream_Buffer;
   Output : constant Stream_Buffer := new Stream_Element_Array (1 .. Stream_Element_Offset (Dest'Length));
   Last_In, Last_Out : Stream_Element_Offset := 0;

   Limit : constant Stream_Element_Offset :=
     (if Op in Deflate_Chunked | Inflate_Chunked then 4_096 else Output'Length);

   procedure Encode_Filter with No_Inline;
   procedure Encode_Filter is
      F : Compression_Filter_Type;
   begin
      Deflate_Init (F);
      while not Compress_Stream_End (F) loop
         declare
            Before : constant Stream_Element_Offset := Last_In + Last_Out;
            In_End : constant Stream_Element_Offset := Stream_Element_Offset'Min (Last_In + Limit, Input'Last);
            Out_End : constant Stream_Element_Offset := Stream_Element_Offset'Min (Last_Out + Limit, Output'Last);
         begin
            Compress (F, Input (Last_In + 1 .. In_End), Last_In, Output (Last_Out + 1 .. Out_End),
                        Last_Out, (if In_End = Input'Last then Finish else No_Flush));
            pragma Assert (Last_In + Last_Out > Before or else Compress_Stream_End (F));
         end;
      end loop;
      Compress_Close (F);
   end Encode_Filter;

   procedure Decode_Filter with No_Inline;
   procedure Decode_Filter is
      F : Filter_Type;
   begin
      Inflate_Init (F);
      while not Stream_End (F) loop
         declare
            Before : constant Stream_Element_Offset := Last_In + Last_Out;
            In_End : constant Stream_Element_Offset := Stream_Element_Offset'Min (Last_In + Limit, Input'Last);
            Out_End : constant Stream_Element_Offset := Stream_Element_Offset'Min (Last_Out + Limit, Output'Last);
         begin
            Translate (F, Input (Last_In + 1 .. In_End), Last_In, Output (Last_Out + 1 .. Out_End),
                        Last_Out, (if In_End = Input'Last then Finish else No_Flush));
            pragma Assert (Last_In + Last_Out > Before or else Stream_End (F));
         end;
      end loop;
      Close (F);
   end Decode_Filter;

   procedure Measure with No_Inline;
   procedure Measure is
   begin
      case Op is
         when Idle => null;
         when Alone_Encode => Write (LZMA_Alone_Compress (Plain.all, Status));
         when Alone_Decode => Write (LZMA_Alone (Source.all, Status, Size));
         when Deflate_One => Write (Deflate (Plain.all, Status => Status));
         when Deflate_Store => Write (Deflate_Stored (Plain.all, Status));
         when Gzip_One => Write (GZip (Plain.all, Status => Status));
         when Inflate_One | Gunzip_One => Write (Inflate (Source.all, Status));
         when Raw_One => Write (Inflate_Raw (Source.all, Status));
         when Deflate_Filter | Deflate_Chunked => Encode_Filter;
         when Inflate_Filter | Inflate_Chunked => Decode_Filter;
         when Zstd_One => Write (Zstd_Compress (Plain.all, Status, Level));
         when Unzstd_One => Write (Zstd_Decompress (Source.all, Status));
         when Zstd_Callback => Zstd_Compress_Stream (Read'Access, Write'Access, Level);
         when Unzstd_Callback => Zstd_Decompress_Stream (Read'Access, Consume'Access);
         when Zstd_Resumable => Resumable (Zstd_Encode);
         when Unzstd_Resumable => Resumable (Zstd_Decode);
         when Zstd_Into => Zstd_Compress_Into (Space, Plain.all, Dest.all, Made, Status, Level => Level);
         when Unzstd_Into => Zstd_Decompress_Into (Space, Source.all, Dest.all, Made, Status);
         when Zstd_Arena => Zstd_Compress_Arena (Plain.all, Dest.all, Arena.all, Made, Status);
         when Unzstd_Arena_Exact =>
            Zstd_Decompress_Arena (Source.all, Dest (1 .. Size), Arena.all, Made, Status);
         when Unzstd_Arena => Zstd_Decompress_Arena (Source.all, Dest.all, Arena.all, Made, Status);
      end case;
   end Measure;

   Primary : Natural;
   Secondary : Long_Long_Integer;
begin
   for I in Plain'Range loop
      if Data_Kind = Repeated then
         Plain (I) := Byte (((I mod 251) * 13 + I / 1_024) mod 73);
      else
         Seed := Seed * 1_664_525 + 1_013_904_223;
         Plain (I) := Byte (Interfaces.Shift_Right (Seed, 26));
      end if;
   end loop;
   case Op is
      when Inflate_One | Inflate_Filter | Inflate_Chunked =>
         Source := new Byte_Array'(Deflate (Plain.all, Status => Status));
      when Alone_Decode => Source := new Byte_Array'(LZMA_Alone_Compress (Plain.all, Status));
      when Gunzip_One => Source := new Byte_Array'(GZip (Plain.all, Status => Status));
      when Raw_One => Source := new Byte_Array'(Deflate_Raw (Plain.all, Status => Status));
      when Unzstd_One | Unzstd_Callback | Unzstd_Resumable | Unzstd_Into | Unzstd_Arena_Exact =>
         Source := new Byte_Array'(Zstd_Compress (Plain.all, Status, Level));
      when Unzstd_Arena =>
         Zstd_Compress_Arena (Plain.all, Dest.all, Arena.all, Made, Status);
         Source := new Byte_Array'(Dest (1 .. Made));
         Made := 0;
      when others => null;
   end case;
   pragma Assert (Status = Ok);
   if Op in Deflate_Filter .. Inflate_Chunked then
      Input := new Stream_Element_Array (1 .. Stream_Element_Offset (Source'Length));
      for I in Input'Range loop
         Input (I) := Stream_Element (Source (Source'First + Natural (I) - 1));
      end loop;
   elsif Op in Zstd_Into | Unzstd_Into then
      Zstd_Prepare (Space);
   end if;
   declare
      task Runner with Storage_Size => 8 * 1_024 * 1_024;
      task body Runner is
      begin
         Measure;
         Secondary := System.Secondary_Stack.SS_Get_Max;
         Primary := GNAT.Task_Stack_Usage.Get_Current_Task_Usage.Value;
         Success := True;
      exception
         when E : others => IO.Put_Line (IO.Standard_Error, Ada.Exceptions.Exception_Information (E));
      end Runner;
   begin
      null;
   end;
   pragma Assert (Success and then Status = Ok);
   if Op in Deflate_Filter .. Inflate_Chunked then
      Made := Natural (Last_Out);
      for I in 1 .. Made loop
         Dest (I) := Byte (Output (Stream_Element_Offset (I)));
      end loop;
   end if;
   case Op is
      when Idle => null;
      when Alone_Encode => pragma Assert (LZMA_Alone (Dest (1 .. Made), Status, Size) = Plain.all);
      when Deflate_One | Deflate_Filter | Deflate_Chunked | Deflate_Store | Gzip_One =>
         pragma Assert (Inflate (Dest (1 .. Made), Status) = Plain.all);
      when Zstd_One | Zstd_Callback | Zstd_Resumable | Zstd_Into | Zstd_Arena =>
         pragma Assert (Zstd_Decompress (Dest (1 .. Made), Status) = Plain.all);
      when others => pragma Assert (Dest (1 .. Made) = Plain.all);
   end case;
   pragma Assert (Status = Ok);
   IO.Put_Line (Op'Image & "," & Data_Kind'Image & "," & Size'Image & "," & Level'Image
                & "," & Primary'Image & "," & Secondary'Image);
end Measure_Stack;
