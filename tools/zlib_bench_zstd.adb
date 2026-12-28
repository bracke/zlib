with Interfaces;
with Ada.Command_Line;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Real_Time; use Ada.Real_Time;
with Ada.Text_IO;
with Zlib;
with Zlib_Bench_Support; use Zlib_Bench_Support;

procedure Zlib_Bench_Zstd is
   package CLI renames Ada.Command_Line;
   use type Zlib.Status_Code;
   use type Zlib.Byte_Array;
   Decode_Only : constant Boolean := CLI.Argument_Count > 0 and then CLI.Argument (1) = "decode";
   Size : constant Positive :=
     (if Decode_Only or else CLI.Argument_Count = 0 then 1_048_576 else Positive'Value (CLI.Argument (1)));
   Runs : constant Positive := (if CLI.Argument_Count > 1 then Positive'Value (CLI.Argument (2)) else 3);
   Levels : constant array (1 .. 6) of Zlib.Zstd_Level := [-3, 1, 3, 6, 10, 22];

   Options : Zlib.Zstd_Options;
   Custom_Window : constant Boolean := Ada.Environment_Variables.Exists ("ZSTD_WINDOW_LOG");
   Window_Header : constant String := (if Custom_Window then ",window_log" else "");

   function Window_Column return String is
     (if Custom_Window then "," & Options.Window_Log'Image else "");

   function Payload (Pattern : Pattern_Kind) return Zlib.Byte_Array is
      use type Interfaces.Unsigned_32;
      Seed : Interfaces.Unsigned_32 := 1;
   begin
      if Pattern /= Pattern_Randomish then
         return Synthetic_Data (Pattern, Size);
      end if;
      return Data : Zlib.Byte_Array (1 .. Size) do
         for Item of Data loop
            Seed := Seed * 1_664_525 + 1_013_904_223;
            Item := Zlib.Byte (Interfaces.Shift_Right (Seed, 24));
         end loop;
      end return;
   end Payload;

   procedure Measure (Pattern : Pattern_Kind; Plain : Zlib.Byte_Array; Level : Zlib.Zstd_Level) is
      Encode_Time, Decode_Time : Duration := 0.0;
      Bytes : Natural := 0;
      Status : Zlib.Status_Code;
   begin
      for I in 1 .. Runs loop
         declare
            Start : constant Time := Clock;
            Packed : constant Zlib.Byte_Array := Zlib.Zstd_Compress (Plain, Status, Level, Options => Options);
            Encoded : constant Time := Clock;
         begin
            if Status /= Zlib.Ok then
               raise Zlib.Zlib_Error with Status'Image;
            end if;
            declare
               Copy : constant Zlib.Byte_Array := Zlib.Zstd_Decompress (Packed, Status, Plain'Length);
               Stop : constant Time := Clock;
            begin
               if Status /= Zlib.Ok or else Copy /= Plain then
                  raise Zlib.Zlib_Error with "Zstandard verification failed";
               end if;
               Bytes := Packed'Length;
               Encode_Time := Encode_Time + To_Duration (Encoded - Start);
               Decode_Time := Decode_Time + To_Duration (Stop - Encoded);
            end;
         end;
      end loop;
      Ada.Text_IO.Put_Line
        (Pattern'Image & "," & Level'Image & "," & Size'Image & "," & Bytes'Image & "," &
         Ratio (Bytes, Size)'Image & "," & Throughput_MiB_S (Size, Encode_Time / Runs)'Image & "," &
         Throughput_MiB_S (Size, Decode_Time / Runs)'Image & Window_Column);
   end Measure;

   type Model is (Callbacks, Workspace, Filter);
   Chunk : constant Positive := (if CLI.Argument_Count >= 3 then Positive'Value (CLI.Argument (3)) else 32_768);
   Scratch : Zlib.Zstd_Workspace;
   Flush : Zlib.Flush_Mode := Zlib.No_Flush;
   Training : constant Boolean := CLI.Argument_Count >= 6 and then CLI.Argument (6) /= "-";

   procedure Streams
     (Name : String; Plain : Zlib.Byte_Array; Level : Zlib.Zstd_Level; Frame : Zlib.Byte_Array := []) is
      use Zlib;
      Bound : constant Natural :=
        (if Decode_Only then 0 else Natural (Zstd_Compress_Bound (Plain'Length)))
        + (if Flush = No_Flush then 0 else 3 * (Plain'Length / Chunk));
      --  Keep corpus-sized scratch off the task stack. The local
      --  access type's collection is finalized on leaving Streams.
      type Buffer_Access is access Byte_Array;
      Wire : constant Buffer_Access := new Byte_Array (1 .. Bound);
      Restored_Data : constant Buffer_Access := new Byte_Array (1 .. Plain'Length);
      Packed : Byte_Array renames Wire.all;
      Copy : Byte_Array renames Restored_Data.all;
      Bytes : Natural;

      procedure Transfer
        (Kind : Model; Mode : Zstd_Mode; Source : Byte_Array; Target : out Byte_Array; Written : out Natural)
      is
         Taken : Natural := 0;
         procedure Read (Data : out Byte_Array; Count : out Natural) is
         begin
            Count := Natural'Min (Chunk, Natural'Min (Data'Length, Source'Length - Taken));
            if Count > 0 then
               Data (Data'First .. Data'First + Count - 1) :=
                 Source (Source'First + Taken .. Source'First + Taken + Count - 1);
               Taken := Taken + Count;
            end if;
         end Read;
         procedure Write (Data : Byte_Array) is
         begin
            if Data'Length > Target'Length - Written then
               raise Zlib_Error with "stream exceeds expected output size";
            end if;
            Target (Written + 1 .. Written + Data'Length) := Data;
            Written := Written + Data'Length;
         end Write;
         procedure Consume (Data : Byte_Array; Continue : in out Boolean) is
         begin
            Write (Data);
            Continue := True;
         end Consume;
      begin
         Written := 0;
         if Kind = Filter then
            declare
               F : Zstd_Filter;
               Used, Made, Last : Natural;
               Buffer : Byte_Array (1 .. Natural'Min (Chunk, 131_079));
            begin
               Zstd_Init (F, Mode, Level, Options => Options);
               while not Zstd_Stream_End (F) loop
                  Last := Taken + Natural'Min (Chunk, Source'Length - Taken);
                  Zstd_Translate
                    (F, Source (Source'First + Taken .. Source'First + Last - 1), Used, Buffer, Made,
                     (if Last = Source'Length then Finish elsif Mode = Zstd_Encode then Flush else No_Flush));
                  Taken := Taken + Used;
                  Write (Buffer (1 .. Made));
                  if Used + Made = 0 and then not Zstd_Stream_End (F) then
                     raise Zlib_Error with "filter stalled";
                  end if;
               end loop;
               Zstd_Close (F);
            end;
         elsif Kind = Workspace then
            if Mode = Zstd_Encode then
               Zstd_Compress_Stream (Scratch, Read'Access, Write'Access, Level, Options => Options);
            else
               Zstd_Decompress_Stream (Scratch, Read'Access, Consume'Access, Options => Options);
            end if;
         elsif Mode = Zstd_Encode then
            Zstd_Compress_Stream (Read'Access, Write'Access, Level, Options => Options);
         else
            Zstd_Decompress_Stream (Read'Access, Consume'Access, Options => Options);
         end if;
         if Taken /= Source'Length then
            raise Zlib_Error with "unconsumed input";
         end if;
      end Transfer;

      procedure Measure_Decode (Kind : Model) is
         Elapsed : Duration := 0.0;
         Start, Stop : Time;
         Restored : Natural;
      begin
         --  Touch the output pages and check the supplied frame before timing.
         for I in 0 .. Runs loop
            Start := Clock;
            Transfer (Kind, Zstd_Decode, Frame, Copy, Restored);
            Stop := Clock;
            if Restored /= Plain'Length or else Copy /= Plain then
               raise Zlib_Error with "stream verification failed";
            end if;
            if I > 0 then
               Elapsed := Elapsed + To_Duration (Stop - Start);
            end if;
         end loop;
         Ada.Text_IO.Put_Line
           (Kind'Image & "," & Plain'Length'Image & "," & Frame'Length'Image & "," & Chunk'Image & "," &
            Runs'Image & "," & Throughput_MiB_S (Plain'Length, Elapsed / Runs)'Image & Window_Column);
      end Measure_Decode;
   begin
      if Decode_Only then
         for Kind in Model loop
            Measure_Decode (Kind);
         end loop;
         return;
      end if;
      for Kind in Model loop
         declare
            Start, Encoded, Stop : Time;
            Encode_Time, Decode_Time : Duration := 0.0;
            Restored : Natural;
         begin
            for I in 1 .. Runs loop
               Start := Clock;
               Transfer (Kind, Zstd_Encode, Plain, Packed, Bytes);
               Encoded := Clock;
               Transfer (Kind, Zstd_Decode, Packed (1 .. Bytes), Copy, Restored);
               Stop := Clock;
               if Restored /= Plain'Length or else Copy /= Plain then
                  raise Zlib_Error with "stream verification failed";
               end if;
               Encode_Time := Encode_Time + To_Duration (Encoded - Start);
               Decode_Time := Decode_Time + To_Duration (Stop - Encoded);
            end loop;
            Ada.Text_IO.Put_Line
              (Name & "," & Level'Image & "," & Plain'Length'Image & "," & Bytes'Image & "," &
               Ratio (Bytes, Plain'Length)'Image & "," & Throughput_MiB_S (Plain'Length, Encode_Time / Runs)'Image &
               "," & Throughput_MiB_S (Plain'Length, Decode_Time / Runs)'Image & "," & Kind'Image & "," & Chunk'Image &
               (if CLI.Argument_Count < 6 then "" else "," & Training'Image & "," &
                  (if Kind = Filter then Flush'Image else No_Flush'Image)) & Window_Column);
         end;
      end loop;
   end Streams;

   procedure Run (Name : String; Plain : Zlib.Byte_Array) is
   begin
      if CLI.Argument_Count >= 5 then
         if CLI.Argument (5) = "all" then
            Streams (Name, Plain, Zlib.Zstd_Level'First);
            Streams (Name, Plain, -3);
            for Level in -1 .. Zlib.Zstd_Level'Last loop
               Streams (Name, Plain, Level);
            end loop;
         else
            Streams (Name, Plain, Zlib.Zstd_Level'Value (CLI.Argument (5)));
         end if;
      else
         for Level of Levels loop
            Streams (Name, Plain, Level);
         end loop;
      end if;
   end Run;

   function Corpus (Name : String) return Zlib.Byte_Array is
      package IO renames Ada.Streams.Stream_IO;
      File : IO.File_Type;
   begin
      IO.Open (File, IO.In_File, Name);
      return Result : Zlib.Byte_Array (1 .. Natural (IO.Size (File))) do
         if Result'Length = 0 then
            raise Zlib.Zlib_Error with "expected a nonempty corpus file";
         end if;
         declare
            use Ada.Streams;
            pragma Compile_Time_Error
              (Zlib.Byte_Array'Component_Size /= Stream_Element_Array'Component_Size
               or else Zlib.Byte_Array'Alignment < Stream_Element_Array'Alignment,
               "incompatible byte and stream element arrays");
            Data : Stream_Element_Array (1 .. Result'Length) with Import, Address => Result'Address;
            Last : Stream_Element_Offset;
         begin
            IO.Read (File, Data, Last);
            if Last /= Data'Last then
               raise Zlib.Zlib_Error with "short corpus read";
            end if;
         end;
         IO.Close (File);
      end return;
   end Corpus;

   Header : constant String := "pattern,level,input_bytes,compressed_bytes,ratio_percent,encode_MiB_s,decode_MiB_s";
begin
   if Custom_Window then
      declare
         Value : constant String := Ada.Environment_Variables.Value ("ZSTD_WINDOW_LOG");
      begin
         if Value not in "17" | "18" | "19" | "20" | "21" | "22" | "23" then
            raise Zlib.Zlib_Error with "ZSTD_WINDOW_LOG must be 17 through 23";
         end if;
         Options.Window_Log := Positive'Value (Value);
      end;
   end if;
   if Decode_Only then
      if CLI.Argument_Count /= 5 then
         raise Zlib.Zlib_Error with "expected decode runs chunk plain_file compressed_file";
      end if;
      if not Custom_Window then
         --  Match the default decoder limit when the frame comes from another encoder.
         Options.Window_Log := 23;
      end if;
      Ada.Text_IO.Put_Line ("model,input_bytes,compressed_bytes,chunk_bytes,runs,decode_MiB_s" & Window_Header);
      Zlib.Zstd_Prepare (Scratch, 2 ** Options.Window_Log);
      Streams ("FILE", Corpus (CLI.Argument (4)), 3, Corpus (CLI.Argument (5)));
      Zlib.Zstd_Release (Scratch);
      return;
   end if;
   if CLI.Argument_Count >= 3 then
      if CLI.Argument_Count > 7 then
         raise Zlib.Zlib_Error with "expected bytes runs chunk [file|- [level|all [training|- [sync|full]]]]";
      elsif CLI.Argument_Count = 7 then
         if CLI.Argument (7) = "sync" then
            Flush := Zlib.Sync_Flush;
         elsif CLI.Argument (7) = "full" then
            Flush := Zlib.Full_Flush;
         else
            raise Zlib.Zlib_Error with "expected sync or full";
         end if;
      end if;
      if Training then
         declare
            Samples : constant Zlib.Byte_Array := Corpus (CLI.Argument (6));
            Status : Zlib.Status_Code;
            Dict : constant Zlib.Byte_Array :=
              Zlib.Zstd_Train_Dictionary (Samples, Positive'Min (Samples'Length, 16_384), Status);
         begin
            if Status /= Zlib.Ok then
               raise Zlib.Zlib_Error with "dictionary training failed " & Status'Image;
            end if;
            Zlib.Zstd_Add_Dictionary (Options.Dictionaries, Dict, Status);
            if Status /= Zlib.Ok then
               raise Zlib.Zlib_Error with "dictionary preparation failed " & Status'Image;
            end if;
         end;
      end if;
      Ada.Text_IO.Put_Line (Header & ",model,chunk_bytes" &
        (if CLI.Argument_Count < 6 then "" else ",dictionary,flush") & Window_Header);
      Zlib.Zstd_Prepare (Scratch, 2 ** Options.Window_Log);
      if CLI.Argument_Count >= 4 and then CLI.Argument (4) /= "-" then
         Run ("FILE", Corpus (CLI.Argument (4)));
      else
         for Pattern in Pattern_Kind loop
            Run (Pattern'Image, Payload (Pattern));
         end loop;
      end if;
      Zlib.Zstd_Release (Scratch);
      return;
   end if;
   Ada.Text_IO.Put_Line (Header & Window_Header);
   for Pattern in Pattern_Kind loop
      declare
         Plain : constant Zlib.Byte_Array := Payload (Pattern);
      begin
         for Level of Levels loop
            Measure (Pattern, Plain, Level);
         end loop;
      end;
   end loop;
end Zlib_Bench_Zstd;
