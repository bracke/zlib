with Ada.Command_Line; use Ada.Command_Line;
with Ada.Exceptions;
with Ada.Real_Time; use Ada.Real_Time;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Task_Termination;
with Ada.Text_IO;
with GNAT.Task_Stack_Usage;
with Heap_Meter;
with Interfaces;
with System.Secondary_Stack;
with Worker_Stacks;
with Zlib; use Zlib;

--  One process per observation. Archive runs use a fresh working directory.
procedure Measure_Workers is
   package IO renames Ada.Streams.Stream_IO;
   package Meter renames Heap_Meter;
   use type Interfaces.Unsigned_32, Interfaces.Unsigned_64, Meter.Bytes;
   type Method is (Wrapped, Gz, Raw, Zstd, LZ4_Frame, Brotli_Stream, BZip2_Stream, XZ_Stream, Alone, PK, Seven);
   type Corpus is (Text, Repeated, Random, Binary_V1);
   Kind : constant Method := Method'Value (Argument (1));
   Pattern : constant Corpus := Corpus'Value (Argument (2));
   Width : constant Compression_Workers := Compression_Workers'Value (Argument (3));
   Size : constant Positive := Positive'Value (Argument (4));
   Action : constant String := Argument (5);
   Audit : constant Boolean := Action /= "time";
   Refuse : constant Natural := (if Action = "setup" then 1 else 0);
   type Buffer is access Byte_Array;
   Plain : constant Buffer := new Byte_Array (1 .. Size);
   Packed : constant Buffer := new Byte_Array (1 .. Size * 2 + 65_536);
   Original : constant Buffer := new Byte_Array (1 .. Size);
   Seed : Interfaces.Unsigned_32 := 1;
   Phrase : constant String := "Ordered compression preserves the sequence of input blocks." & ASCII.LF;
   Taken, Made, Recovered : Natural := 0;
   Status : Status_Code := Ok;
   Usage : Codec_Usage;
   Primary : Natural := 0;
   Secondary : Long_Long_Integer := 0;
   Started : Time;
   Encode_Time, Decode_Time : Duration := 0.0;
   Completed : Boolean := False;
   Paths : Text_Array (1 .. Width + 1);
   function Member_Size (I : Positive) return Positive is (Size - (I - 1));
   Names : Text_Array (Paths'Range);
   Target : constant String := (if Kind = PK then "output.zip" else "output.7z");
   Format : constant Stream_Format :=
     (if Kind in LZ4_Frame .. XZ_Stream then Stream_Format'Value (Kind'Image) else Zlib.LZ4_Frame);
   procedure Read (B : out Byte_Array; Count : out Natural) is
   begin
      Count := Natural'Min (Size - Taken, B'Length);
      B (B'First .. B'First + Count - 1) := Plain (Taken + 1 .. Taken + Count);
      Taken := Taken + Count;
   end Read;
   procedure Write (B : Byte_Array) is
   begin
      if Action = "delivery" and then Taken > 0 then
         raise Storage_Error;
      elsif Action = "slow" then
         delay 0.001;
      end if;
      Packed (Made + 1 .. Made + B'Length) := B;
      Made := Made + B'Length;
   end Write;
   procedure Consume (B : Byte_Array; Continue : in out Boolean) is
   begin
      Write (B);
      Continue := True;
   end Consume;
   procedure Supply (B : out Byte_Array; Count : out Natural) is
   begin
      Count := Natural'Min (Made - Taken, B'Length);
      B (B'First .. B'First + Count - 1) := Packed (Taken + 1 .. Taken + Count);
      Taken := Taken + Count;
   end Supply;
   procedure Save (B : Byte_Array) is
   begin
      Original (Recovered + 1 .. Recovered + B'Length) := B;
      Recovered := Recovered + B'Length;
   end Save;
   procedure Restore (B : Byte_Array; Continue : in out Boolean) is
   begin
      Save (B);
      Continue := True;
   end Restore;
   function Cancel return Boolean is (Action = "cancel" and then Taken > 0);
   procedure Encode is
   begin
      case Kind is
         when Wrapped => Write (Deflate (Plain.all, Status => Status));
         when Gz => Write (GZip (Plain.all, Status => Status));
         when Raw => Deflate_Raw_Stream (Read'Access, Write'Access, Status, Width, Cancel => Cancel'Access);
         when Zstd => Write (Zstd_Compress (Plain.all, Status, Workers => Width, Frame_Size => 65_536));
         when Alone => Write (LZMA_Alone_Compress (Plain.all, Status));
         when LZ4_Frame .. XZ_Stream =>
            Process_Stream (Format, True, Read'Access, Consume'Access, (others => <>), Usage, Status, Width,
                            Cancel => Cancel'Access);
            if Status = Ok then
               pragma Assert (Usage.Input_Bytes = Interfaces.Unsigned_64 (Size)
                              and Usage.Output_Bytes = Interfaces.Unsigned_64 (Made));
            end if;
         when PK => ZIP_Files (Paths, Target, Names, Status, [Paths'Range => ZIP_Deflate], Workers => Width);
         when Seven => Seven_Zip_Files (Paths, Target, Names, Seven_Zip_Codec_Deflate, Status, Width);
      end case;
   end Encode;
   procedure Decode is
      B : Byte_Array renames Packed (1 .. Made);
   begin
      Taken := 0;
      case Kind is
         when Wrapped | Gz => Save (Inflate (B, Status));
         when Raw => Save (Inflate_Raw (B, Status));
         when Zstd => Save (Zstd_Decompress (B, Status, Workers => Width));
         when Alone => Save (LZMA_Alone (B, Status, Size));
         when LZ4_Frame .. XZ_Stream =>
            Process_Stream (Format, False, Supply'Access, Restore'Access,
                            (Max_Output_Bytes => Interfaces.Unsigned_64 (Size), others => <>), Usage, Status);
         when PK | Seven =>
            declare
               Catalogue : constant Archive_Entry_Array := List_Archive_File_Entries (Target, "", Status);
            begin
               pragma Assert (Status = Ok and then Catalogue'Length = Names'Length);
               for I in Names'Range loop
                  declare
                     Item : Archive_Entry renames Catalogue (Catalogue'First + (I - Names'First));
                  begin
                     pragma Assert (Item.Name = Names (I)
                                    and then Item.Uncompressed_Size = Interfaces.Unsigned_64 (Member_Size (I)));
                  end;
               end loop;
            end;
            for I in Names'Range loop
               Extract_Archive_File_Entry_To_File (Target, To_String (Names (I)), "recovered", "", Status);
               pragma Assert (Status = Ok);
               declare
                  F : IO.File_Type;
                  Data : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Size))
                    with Import, Address => Original.all'Address;
                  Last : Ada.Streams.Stream_Element_Offset;
               begin
                  IO.Open (F, IO.In_File, "recovered");
                  IO.Read (F, Data, Last);
                  Recovered := Natural (Last);
                  Plain (1) := Byte (I);
                  pragma Assert (Recovered = Member_Size (I) and then IO.End_Of_File (F)
                                 and then Original (1 .. Recovered) = Plain (1 .. Recovered));
                  IO.Close (F);
               end;
            end loop;
      end case;
   end Decode;
begin
   for I in Plain'Range loop
      Seed := Seed * 1_664_525 + 1_013_904_223;
      Plain (I) := (case Pattern is
         when Text => Character'Pos (Phrase ((I - 1) mod Phrase'Length + 1)),
         when Repeated => 65,
         when Random => Byte (Interfaces.Shift_Right (Seed, 24)),
         when Binary_V1 => Byte (Interfaces.Shift_Right (Interfaces.Unsigned_32 ((I - 1) / 4),
                                                        8 * ((I - 1) mod 4)) and 255));
   end loop;
   if Kind in PK | Seven then
      declare
         F : IO.File_Type;
         Data : constant Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Size))
           with Import, Address => Plain.all'Address;
      begin
         for I in Names'Range loop
            Paths (I) := To_Unbounded_String ("source" & I'Image);
            Plain (1) := Byte (I);
            IO.Create (F, IO.Out_File, To_String (Paths (I)));
            IO.Write (F, Data (1 .. Ada.Streams.Stream_Element_Offset (Member_Size (I))));
            IO.Close (F);
            Names (I) := To_Unbounded_String ("member" & I'Image);
         end loop;
      end;
   end if;
   declare
      task Runner with Storage_Size => 8 * 1_024 * 1_024;
      task body Runner is
      begin
         if Audit then
            Ada.Task_Termination.Set_Dependents_Fallback_Handler (Worker_Stacks.Samples.Finish'Access);
            Meter.Start (Refuse, Action = "worker");
         end if;
         Started := Clock;
         Encode;
         Encode_Time := To_Duration (Clock - Started);
         Meter.Stop;
         if Audit then
            Primary := GNAT.Task_Stack_Usage.Get_Current_Task_Usage.Value;
            Secondary := System.Secondary_Stack.SS_Get_Max;
         end if;
         Completed := True;
      exception
         when E : others =>
            Meter.Stop;
            Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, Ada.Exceptions.Exception_Information (E));
      end Runner;
   begin
      null;
   end;
   pragma Assert (Completed and then not Meter.Overflowed);
   if Status = Ok then
      Started := Clock;
      Decode;
      Decode_Time := To_Duration (Clock - Started);
      pragma Assert (Status = Ok and then
                     (Kind in PK | Seven or else (Recovered = Size and then Original.all = Plain.all)));
   end if;
   Ada.Text_IO.Put_Line
     (Kind'Image & "," & Pattern'Image & "," & Width'Image & "," & Size'Image & "," & Action & "," & Status'Image
      & "," & Made'Image & "," & Encode_Time'Image & "," & Decode_Time'Image & "," & Primary'Image
      & "," & Secondary'Image & "," & Worker_Stacks.Samples.Count'Image & "," & Worker_Stacks.Samples.Primary'Image
      & "," & Worker_Stacks.Samples.Secondary'Image & "," & Meter.Peak'Image & "," & Meter.Live'Image);
   pragma Assert (Meter.Live = 0 and then (Meter.Refused = (Action in "setup" | "worker")));
   pragma Assert (Status = (if Action in "setup" | "worker" | "delivery" then Insufficient_Memory
                            elsif Action = "cancel" then Cancelled else Ok));
end Measure_Workers;
