with Ada.Characters.Handling;
with Ada.Containers.Vectors;

separate (Zlib.ZIP_Streaming_Extraction)
procedure Split
  (Archive_Path, Output_Path : String; Volume_Size : Positive; Status : out Status_Code)
is
   Bad, Too_Small : exception;
   package Offsets is new Ada.Containers.Vectors (Natural, Size_64);
   Bases : Offsets.Vector;
   Source : SIO.File_Type;
   Map : aliased Layout;
   Target : Staged_Output.Staged_File;
   Directory : ZIP_End_Records.End_Record;
   Limit : constant Size_64 := Size_64 (Volume_Size);
   Cursor, Used, Total : Size_64 := 0;
   Disk, Published, Records : Natural := 0;
   Upper : constant Boolean := Output_Path'Length >= 4 and then Output_Path (Output_Path'Last - 2) = 'Z';
   Store, Scratch : Heap_Bytes.Holder;

   function Name (Index : Natural) return String is
      N : constant Positive := Index + 1;
      Image : constant String := N'Image;
   begin
      return Output_Path (Output_Path'First .. Output_Path'Last - 4)
        & (if Upper then ".Z" else ".z") & (if N < 10 then "0" else "") & Image (2 .. Image'Last);
   end Name;

   procedure Load (Offset : Size_64; Data : out Byte_Array) is
      Good : Boolean;
   begin
      ZIP_End_Records.Read_At (Source, Offset, Data, Good);
      if not Good then
         raise Bad;
      end if;
   end Load;

   procedure Put (Data : in out Byte_Array; Pos, Width : Natural; Value : Size_64) is
      V : Size_64 := Value;
   begin
      for I in Pos .. Pos + Width - 1 loop
         Data (I) := Byte (V mod 256);
         V := V / 256;
      end loop;
      if V /= 0 then
         raise Bad;
      end if;
   end Put;

   procedure Start is
   begin
      if Native_Files.Exists (Name (Disk)) then
         raise Staged_Output.Output_Failed;
      end if;
      Staged_Output.Create (Target, Name (Disk));
      Bases.Append (Total);
      Used := 0;
      Records := 0;
   end Start;

   procedure Finish is
   begin
      if Native_Files.Exists (Name (Disk)) then
         raise Staged_Output.Output_Failed;
      end if;
      Staged_Output.Commit (Target);
      Published := Published + 1;
   end Finish;

   procedure Fit (Size : Size_64) is
   begin
      if Size > Limit then
         raise Too_Small;
      elsif Size > Limit - Used then
         Finish;
         Disk := Disk + 1;
         Start;
      end if;
   end Fit;

   procedure Append (Data : Byte_Array) is
   begin
      Staged_Output.Write (Target, Data);
      Used := Used + Size_64 (Data'Length);
      Total := Total + Size_64 (Data'Length);
   end Append;

   procedure Copy_To (Stop : Size_64) is
   begin
      if Stop < Cursor or else Stop > Map.Total then
         raise Bad;
      end if;
      while Cursor < Stop loop
         Fit (1);
         declare
            N : constant Natural := Natural (Size_64'Min (Stop - Cursor, Size_64'Min (65_536, Limit - Used)));
         begin
            Load (Cursor, Scratch.Data (1 .. N));
            Append (Scratch.Data (1 .. N));
            Cursor := Cursor + Size_64 (N);
         end;
      end loop;
   end Copy_To;

   procedure Process is
      Start_Disk : Natural := 0;
      CD_Start, CD_Total : Size_64 := 0;
      Tail : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 65_632);
      End_Data : Byte_Array renames Tail.Data.all;
      Boundary : constant Size_64 := Directory.CD_Offset + Directory.CD_Size;
      ZIP64 : Boolean;
      Extension : constant Size_64 := Directory.Extension;
      Marker : constant Size_64 := (if Map.Total <= Limit then 0 else 4);
      Comment : Natural;

      type Phase is (Inspect, Collect, Copy_Headers, Emit);
      package Sorting is new Offsets.Generic_Sorting;
      Positions : Offsets.Vector;
      Ordered : Boolean := True;

      procedure Copy_Local (Offset : Size_64) is
         Header : Byte_Array (0 .. 29);
      begin
         Copy_To (Offset);
         Load (Cursor, Header);
         if U32_At (Header, 0) /= Local_Signature then
            raise Bad;
         end if;
         declare
            N : constant Size_64 := 30 + Size_64 (U16_At (Header, 26)) + Size_64 (U16_At (Header, 28));
         begin
            Fit (N);
            Copy_To (Offset + N);
         end;
      end Copy_Local;

      procedure Scan (Mode : Phase) is
         Buffer : Byte_Array renames Store.Data.all;
         State : Window;
         P, Index : Natural := 0;
         Previous : Size_64 := 0;
      begin
         for I in 1 .. Directory.Count loop
            if not Next_Record (Map'Access, Source, Directory.CD_Offset, Directory.CD_Size,
                                State, Buffer (0 .. Max_Record - 1), P)
            then
               raise Bad;
            end if;
            declare
               Extra : constant Natural := P + 46 + Natural (U16_At (Buffer, P + 28));
               E : constant Natural := Extra + Natural (U16_At (Buffer, P + 30));
               Last : Natural := E + Natural (U16_At (Buffer, P + 32)) - 1;
               Field : Natural := P + 42;
               Width : Natural := 4;
               Offset : Size_64 := Size_64 (U32_At (Buffer, Field));
               Tag : Natural := Extra;
               Extended : Boolean := False;
               After : Natural := E;
            begin
               if U16_At (Buffer, P + 34) /= 0 then
                  raise Bad;
               end if;
               while Tag + 4 <= E loop
                  After := Tag + 4 + Natural (U16_At (Buffer, Tag + 2));
                  if After > E then
                     raise Bad;
                  end if;
                  if U16_At (Buffer, Tag) = 1 then
                     Extended := True;
                     exit;
                  end if;
                  Tag := After;
               end loop;
               if Offset = 16#FFFF_FFFF# then
                  Field := Tag + 4 + 8 * Boolean'Pos (U32_At (Buffer, P + 24) = 16#FFFF_FFFF#)
                    + 8 * Boolean'Pos (U32_At (Buffer, P + 20) = 16#FFFF_FFFF#);
                  if not Extended or else Field + 8 > After then
                     raise Bad;
                  end if;
                  Width := 8;
                  Offset := U64_At (Buffer, Field);
               end if;
               if Offset >= Directory.CD_Offset - Directory.Prefix then
                  raise Bad;
               end if;
               Offset := Offset + Directory.Prefix;
               if Mode = Inspect then
                  if I > 1 and then Offset <= Previous then
                     Ordered := False;
                  end if;
                  Previous := Offset;
               elsif Mode = Collect then
                  Positions.Append (Offset);
               elsif Mode = Copy_Headers then
                  Copy_Local (Offset);
               else
                  Offset := Offset + Marker;
                  declare
                     High : Natural := Bases.Last_Index;
                  begin
                     Index := 0;
                     while Index < High loop
                        declare
                           Mid : constant Natural := Index + (High - Index + 1) / 2;
                        begin
                           if Bases (Mid) <= Offset then
                              Index := Mid;
                           else
                              High := Mid - 1;
                           end if;
                        end;
                     end loop;
                  end;
                  Put (Buffer, Field, Width, Offset - Bases (Index));
                  Put (Buffer, P + 34, 2, Size_64 (Natural'Min (Index, 65_535)));
                  if Index >= 65_535 then
                     declare
                        Added : constant Natural := (if Extended then 4 else 8);
                        Cut : constant Natural := (if Extended then After else E);
                     begin
                        if E - Extra + Added > 65_535 then
                           raise Bad;
                        end if;
                        --  Inserting an extra field would overwrite the next buffered record.
                        Buffer (Cut + Added .. Last + Added) := Buffer (Cut .. Last);
                        if Extended then
                           Put (Buffer, Tag + 2, 2, Size_64 (After - Tag));
                        else
                           Put (Buffer, Cut, 4, 16#00040001#);
                        end if;
                        Put (Buffer, Cut + Added - 4, 4, Size_64 (Index));
                        Put (Buffer, P + 30, 2, Size_64 (E - Extra + Added));
                        Last := Last + Added;
                        State.Valid := 0;
                        State.Base := State.Next;
                     end;
                  end if;
                  Fit (Size_64 (Last - P + 1));
                  if I = 1 then
                     Start_Disk := Disk;
                     CD_Start := Used;
                  end if;
                  Append (Buffer (P .. Last));
                  CD_Total := CD_Total + Size_64 (Last - P + 1);
                  Records := Records + 1;
               end if;
            end;
         end loop;
         if State.Next /= Directory.CD_Size then
            raise Bad;
         end if;
      end Scan;
   begin
      if Extension > Map.Total - Boundary or else Map.Total - Boundary - Extension not in 22 .. 65_633 then
         raise Bad;
      end if;
      Load (Boundary, End_Data (0 .. 3));
      ZIP64 := U32_At (End_Data, 0) = 16#06064B50#;
      declare
         P : constant Natural := (if ZIP64 then 76 else 0);
         Tail_Size : constant Natural := Natural (Map.Total - Boundary - Extension);
      begin
         if Tail_Size < P + 22 then
            raise Bad;
         end if;
         if ZIP64 then
            Load (Boundary, End_Data (0 .. 55));
            Load (Boundary + 56 + Extension, End_Data (56 .. Tail_Size - 1));
            if U64_At (End_Data, 4) /= 44 + Extension or else U32_At (End_Data, 56) /= 16#07064B50# then
               raise Bad;
            end if;
         else
            Load (Boundary, End_Data (0 .. Tail_Size - 1));
         end if;
         if U32_At (End_Data, P) /= 16#06054B50# then
            raise Bad;
         end if;
         Comment := Natural (U16_At (End_Data, P + 20));
         if Tail_Size /= P + 22 + Comment then
            raise Bad;
         end if;
         End_Data (98 .. 97 + Comment) := End_Data (P + 22 .. P + 21 + Comment);
      end;
      if Marker /= 0 then
         Fit (4);
         Append (Byte_Array'[80, 75, 7, 8]);
      end if;
      Scan (Inspect);
      if Ordered then
         Scan (Copy_Headers);
      else
         Scan (Collect);
         Sorting.Sort (Positions);
         for I in Positions.First_Index .. Positions.Last_Index loop
            if I = 0 or else Positions (I) /= Positions (I - 1) then
               Copy_Local (Positions (I));
            end if;
         end loop;
      end if;
      Copy_To (Directory.CD_Offset);
      Scan (Emit);
      ZIP64 := ZIP64 or else Disk >= 65_534 or else CD_Total >= 16#FFFF_FFFF# or else Directory.Count >= 65_535;
      Fit (Size_64 ((if ZIP64 then 98 else 22) + Comment) + Extension);
      if Directory.Count = 0 then
         Start_Disk := Disk;
         CD_Start := Used;
      end if;
      if Extension = 0 then
         End_Data (0 .. 97) := [others => 0];
      end if;
      if ZIP64 then
         Put (End_Data, 0, 4, 16#06064B50#);
         Put (End_Data, 4, 8, 44 + Extension);
         if Extension = 0 then
            Put (End_Data, 12, 2, 45);
            Put (End_Data, 14, 2, 45);
         end if;
         Put (End_Data, 16, 4, Size_64 (Disk));
         Put (End_Data, 20, 4, Size_64 (Start_Disk));
         Put (End_Data, 24, 8, Size_64 (Records));
         Put (End_Data, 32, 8, Size_64 (Directory.Count));
         Put (End_Data, 40, 8, CD_Total);
         Put (End_Data, 48, 8, CD_Start);
         Put (End_Data, 56, 4, 16#07064B50#);
         Put (End_Data, 60, 4, Size_64 (Disk));
         Put (End_Data, 64, 8, Used);
         Put (End_Data, 72, 4, Size_64 (Disk + 1));
      end if;
      Put (End_Data, 76, 4, 16#06054B50#);
      Put (End_Data, 80, 2, Size_64 (Natural'Min (Disk, 65_535)));
      Put (End_Data, 82, 2, Size_64 (Natural'Min (Start_Disk, 65_535)));
      Put (End_Data, 84, 2, Size_64 (Natural'Min (Records, 65_535)));
      Put (End_Data, 86, 2, Size_64 (Natural'Min (Directory.Count, 65_535)));
      Put (End_Data, 88, 4, Size_64'Min (CD_Total, 16#FFFF_FFFF#));
      Put (End_Data, 92, 4, CD_Start);
      Put (End_Data, 96, 2, Size_64 (Comment));
      if ZIP64 then
         Append (End_Data (0 .. 55));
         Cursor := Boundary + 56;
         Copy_To (Cursor + Extension);
         Append (End_Data (56 .. 75));
      end if;
      Append (End_Data (76 .. 97 + Comment));
   end Process;

   procedure Clean is
   begin
      if SIO.Is_Open (Source) then
         SIO.Close (Source);
      end if;
      for I in 1 .. Published loop
         Native_Files.Delete_File (Name (I - 1));
      end loop;
   end Clean;
begin
   if Output_Path'Length < 5
     or else Ada.Characters.Handling.To_Lower (Output_Path (Output_Path'Last - 3 .. Output_Path'Last)) /= ".zip"
     or else Native_Files.Exists (Output_Path)
   then
      Status := Output_File_Error;
      return;
   end if;
   Store.Data := new Byte_Array (0 .. Max_Record + 7);
   Heap_Bytes.Allocate (Scratch, 65_536);
   Open (Map, Source, Archive_Path, []);
   ZIP_End_Records.Locate (Source, Map.Total, Directory);
   if not Directory.Found or else Directory.Capped
     or else Directory.CD_Offset > Map.Total or else Directory.Prefix > Map.Total - Directory.CD_Offset
     or else Directory.CD_Size > Map.Total - Directory.CD_Offset - Directory.Prefix
   then
      raise Bad;
   end if;
   Directory.CD_Offset := Directory.CD_Offset + Directory.Prefix;
   Start;
   if Map.Total <= Limit and then Directory.Prefix = 0 then
      Copy_To (Map.Total);
   else
      Process;
   end if;
   SIO.Close (Source);
   Finish;
   Native_Files.Rename (Name (Disk), Output_Path);
   Status := Ok;
exception
   when Bad | Constraint_Error => Clean; Status := Invalid_Header;
   when Too_Small => Clean; Status := Unsupported_Method;
   when Storage_Error => Clean; Status := Insufficient_Memory;
   when Staged_Output.Output_Failed => Clean; Status := Output_File_Error;
   when others => Clean; Status := Input_File_Error;
end Split;
