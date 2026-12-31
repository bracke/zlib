separate (Zlib)
procedure XZ_Build_Checkpoints
     (Path, Directory : String; Spacing : Positive; Max_Output_Bytes, Max_Directory_Bytes : Interfaces.Unsigned_64;
      Status : out Status_Code; Dictionary_Log : Positive := 16; Max_Index_Bytes : Positive := 65_536;
      Cancel : access function return Boolean := null;
      Source_Read : XZ_Read_At := null; Source_Size : Interfaces.Unsigned_64 := 0;
      Directory_Write : access procedure (Data : Byte_Array) := null; Incremental : Boolean := False)
is
   subtype U64 is Interfaces.Unsigned_64;
   Source : Codec_Input;
   Target, Offsets : Staged_Output.Staged_File;
   S : XZ_Filter_State;
   A, Image, Previous : Heap_Bytes.Holder;
   Input, Output : Byte_Array (1 .. 8_192);
   View : Stream_Element_Array (1 .. Input'Length) with Import, Address => Input'Address;
   Last : Stream_Element_Offset := 0;
   Cursor, Used, Wrote, Saved : Natural := 0;
   Left : Natural := Spacing;
   Result : XZ_Step_State;
   EOF : Boolean := False;
   Footer : Byte_Array (1 .. 84) := [others => 0];
   Available, Bytes, Capacity : U64;
   Position, Records : U64 := 0;
   Remote_Pos : U64 := 0;
   Hash : CryptoLib.Hashes.SHA256_Context;
   procedure Put (P : Positive; Value : U64; Width : Positive := 8) is
   begin
      for I in 0 .. Width - 1 loop
         Footer (P + I) := Byte (Interfaces.Shift_Right (Value, 8 * I) and 255);
      end loop;
   end Put;
   procedure Append_Offsets (Data : Byte_Array) is
   begin
      Staged_Output.Write (Target, Data);
   end Append_Offsets;
   procedure Save is
      Address : Byte_Array (1 .. 8);
      Page : Byte_Array (1 .. 4_104);
      First, Used, N : Natural;
   begin
      if Available < 8 then
         raise Storage_Error;
      end if;
      XZ_Save_State (S, A.Data.all, Image.Data.all, Saved, Status);
      if Status /= Ok then
         return;
      end if;
      for K in 0 .. 7 loop
         Address (K + 1) := Byte (Interfaces.Shift_Right (Position, K * 8) and 255);
      end loop;
      Staged_Output.Write (Offsets, Address);
      Available := Available - 8;
      Records := Records + 1;
      --  Store at most seven deltas between independent anchors.
      if Incremental then
         for J in 1 .. Saved loop
            declare
               Value : constant Byte := Image.Data (J);
            begin
               if Records mod 8 /= 1 then
                  Image.Data (J) := Value xor Previous.Data (J);
               end if;
               Previous.Data (J) := Value;
            end;
         end loop;
      end if;
      --  Each 4 KiB page starts with a bitmap of nonzero 64-byte groups.
      First := 1;
      while First <= Saved loop
         Page (1 .. 8) := [others => 0];
         Used := 8;
         for K in 0 .. 63 loop
            exit when First > Saved;
            N := Natural'Min (64, Saved - First + 1);
            if (for some J in First .. First + N - 1 => Image.Data (J) /= 0) then
               Page (K / 8 + 1) := Page (K / 8 + 1) or 2 ** (K mod 8);
               Page (Used + 1 .. Used + N) := Image.Data (First .. First + N - 1);
               Used := Used + N;
            end if;
            First := First + N;
         end loop;
         if U64 (Used) > Available then
            raise Storage_Error;
         end if;
         Staged_Output.Write (Target, Page (1 .. Used));
         Available := Available - U64 (Used);
         Position := Position + U64 (Used);
      end loop;
   end Save;
begin
   Status := Invalid_Header;
   if (Source_Read = null and then Directory_Write = null and then Path = Directory)
     or else Dictionary_Log not in 12 .. 30
   then
      return;
   end if;
   if Source_Read = null then
      Native_Files.Open (Source.File, SIO.In_File, Path, Form => "shared=no");
      if Directory_Write = null and then Native_Files.Same_File (Source.File, Directory) then
         return;
      end if;
   end if;
   XZ_Filter_Start (S, False, XZ_Block_Size'Last, Max_Index_Bytes, Max_Output_Bytes,
                    Options => (3, Dictionary_Log), Early_Output => True);
   Bytes := XZ_Checkpoint_Size (S);
   Capacity := State_Space (S);
   if Max_Directory_Bytes < Footer'Length or else U64'Max (Bytes, Capacity) > U64 (Natural'Last) then
      raise Storage_Error;
   end if;
   Available := Max_Directory_Bytes - Footer'Length;
   if Available < 8 + 8 * ((Bytes + 4_095) / 4_096) then
      raise Storage_Error;
   end if;
   if Directory_Write = null then
      Staged_Output.Create (Target, Directory);
   else
      Staged_Output.Scratch (Target);
   end if;
   if Incremental then
      Heap_Bytes.Allocate (Previous, Natural (Bytes));
   end if;
   Staged_Output.Scratch (Offsets);
   CryptoLib.Hashes.Initialize_SHA256 (Hash);
   Heap_Bytes.Allocate (A, Natural (Capacity));
   Heap_Bytes.Allocate (Image, Natural (Bytes));
   XZ_Step (S, [], Output, A.Data.all, Used, Wrote, Result, Status);
   if Status /= Ok then
      return;
   end if;
   Save;
   while Status = Ok loop
      if Cancel /= null and then Cancel.all then
         Status := Cancelled;
         return;
      end if;
      if Cursor = Natural (Last) and then not EOF then
         if Source_Read = null then
            SIO.Read (Source.File, View, Last);
         elsif Remote_Pos = Source_Size then
            Last := 0;
         else
            declare
               N : constant Natural := Natural (U64'Min (Source_Size - Remote_Pos, Input'Length));
               Count : Natural;
            begin
               Source_Read (Remote_Pos, Input (1 .. N), Count);
               if Count not in 1 .. N then
                  Status := Input_File_Error;
                  return;
               end if;
               Last := Stream_Element_Offset (Count);
               Remote_Pos := Remote_Pos + U64 (Count);
            end;
         end if;
         EOF := Last = 0;
         CryptoLib.Hashes.Update (Hash, View (1 .. Last));
         Cursor := 0;
      end if;
      XZ_Step (S, Input (Cursor + 1 .. Natural (Last)), Output (1 .. Natural'Min (Left, Output'Length)),
               A.Data.all, Used, Wrote, Result, Status, Finish => EOF);
      if Status /= Ok then
         return;
      end if;
      Cursor := Cursor + Used;
      Left := Left - Wrote;
      exit when Result = Stream_Done;
      if Left = 0 then
         Save;
         Left := Spacing;
      end if;
   end loop;
   if Status = Ok then
      Staged_Output.Read_Slice (Offsets, 0, Records * 8, Append_Offsets'Access);
      Put (1, 16#5843_5044_4952_0003# + Boolean'Pos (Incremental));
      Put (9, Bytes);
      Put (17, U64 (Spacing));
      Put (25, S.Input_Total);
      Put (33, S.Output_Total);
      declare
         Digest : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (Hash);
      begin
         for I in Digest'Range loop
            Footer (40 + I) := Byte (Digest (I));
         end loop;
      end;
      Put (73, Records);
      Put (81, U64 (Compute_XZ_CRC32 (Footer (1 .. 80))), 4);
      Staged_Output.Write (Target, Footer);
      if Directory_Write = null then
         Staged_Output.Commit (Target);
      else
         Staged_Output.Read_Slice (Target, 0, Position + Records * 8 + Footer'Length, Directory_Write);
      end if;
   end if;
exception
   when Storage_Error => Status := Insufficient_Memory;
   when Staged_Output.Output_Failed => Status := Output_File_Error;
   when SIO.Device_Error | SIO.Use_Error | SIO.Name_Error | SIO.End_Error => Status := Input_File_Error;
end XZ_Build_Checkpoints;
