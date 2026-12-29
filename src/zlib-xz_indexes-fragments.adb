with Zlib.LZMA2_Framing;
separate (Zlib.XZ_Indexes)
procedure Fragments
     (Index : in out XZ_Seek_Index; Number : Positive;
      Consumer : not null access procedure
        (File_Offset, Plain_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code;
      Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Report : access procedure (Extent : XZ_Fragment_Extent) := null; Known_Prefix : Byte_Array := [])
is
   use LZMA2_Framing;
   package Contexts is new Heap_Objects (LZMA2_Decoder.Context);
   Meta : XZ_Block_Metadata;
   Repair_Header : Boolean := False;
   procedure Walk is
      Item : constant XZ_Block_Info := Get_Block (Index, Number);
      Total : constant Natural := Natural (Item.Plain);
      Last : constant Natural := Natural (Item.Packed) - Check_Bytes (Item.Check);
      Packed : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, (Natural (Item.Packed) + 3) / 4 * 4);
      Data : Byte_Array renames Packed.Data.all;
      History : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Total);
      Plain : Byte_Array renames History.Data.all;
      Decoder : Contexts.Holder;
      Chain : XZ_Filter_Array renames Meta.Filters (1 .. Meta.Filter_Count);
      Needs_Prefix : constant Boolean := (for some F of Chain => F.Kind = XZ_Delta);
      Cursor, Start, Run, Origin, Logical, Used : Natural := 0;
      Valid, Continue : Boolean := False;
      Local : Status_Code;
      Fuel : U64 := 4 * U64 (Last);
      type Chunk is record
         Info : Control_Info;
         First, After, Length : Natural := 0;
      end record;
      Part : Chunk;

      function Parse (P : Positive; C : out Chunk) return Boolean is
         N : Natural;
      begin
         if P >= Last or else Fuel = 0 then
            return False;
         end if;
         Fuel := Fuel - 1;
         C.Info := Decode_Control (Data (P), False);
         if C.Info.Kind = Compressed and then Last - P >= 5 then
            C.Length := Compressed_Unpacked_Size (Data (P), Data (P + 1), Data (P + 2));
            C.First := P + 5;
            N := Packed_Size (Data (P + 3), Data (P + 4)) + Boolean'Pos (C.Info.Need_Props);
         elsif C.Info.Kind = Uncompressed and then Last - P >= 3 then
            C.Length := Uncompressed_Size (Data (P + 1), Data (P + 2));
            C.First := P + 3;
            N := C.Length;
         else
            return False;
         end if;
         C.After := C.First + N;
         return C.After <= Last;
      end Parse;

      --  A candidate reset must lead through complete chunks to the exact
      --  indexed terminator. Bound the total candidate parsing work.
      function Resync (Position : out Natural) return Boolean is
         C : Chunk;
         N, P : Natural;
      begin
         for I in Cursor + 1 .. Last - 1 loop
            exit when Fuel = 0;
            if Data (I) = 1 or else Data (I) >= 224 then
               P := I;
               N := 0;
               while Parse (P, C) and then C.Length <= Total - Logical - N loop
                  N := N + C.Length;
                  P := C.After;
                  if P = Last and then Data (Last) = 0 then
                     Cursor := I;
                     Position := Total - N;
                     return True;
                  end if;
               end loop;
            end if;
         end loop;
         return False;
      end Resync;

      procedure Notice (P, Stop, First, Count : Natural; Found : Boolean;
                        Confidence : XZ_Confidence := Missing) is
      begin
         if Report /= null then
            Report ((Item.Start - 1 + U64 (P - 1), U64 (Stop - P), Item.Position + U64 (First),
                     U64 (Count), Found, Confidence));
         end if;
      end Notice;

      procedure Flush is
         First : Natural := Origin;
         Filters : XZ_Filter_Array := Chain;
      begin
         if Logical = Origin then
            return;
         end if;
         if Needs_Prefix and then Origin > Known_Prefix'Length then
            Notice (Run, Cursor, Origin, Logical - Origin, False);
            return;
         end if;
         if Chain'Length > 0 then
            if Needs_Prefix and then Origin > 0 then
               Plain (1 .. Origin) := Known_Prefix (Known_Prefix'First .. Known_Prefix'First + Origin - 1);
               XZ_Convert (Plain (1 .. Origin), Filters, True);
               First := 0;
            else
               First := Origin - Origin mod 16;
               Plain (First + 1 .. Origin) := [others => 0];
               for F of Filters loop
                  F.Start_Offset := F.Start_Offset + Interfaces.Unsigned_32 (First);
               end loop;
            end if;
            XZ_Convert (Plain (First + 1 .. Logical), Filters, False);
         end if;
         Continue := True;
         Consumer (Item.Start - 1 + U64 (Run - 1), Item.Position + U64 (Origin),
                   Plain (Origin + 1 .. Logical), Continue);
         Recovered := Recovered + Logical - Origin;
         Notice (Run, Cursor, Origin, Logical - Origin, True,
                 (if Needs_Prefix and then Origin > 0 then Reconstructed else Provisional));
         if not Continue then
            raise Interrupted;
         end if;
      end Flush;
      function Checked (First : Positive) return Boolean is
         Result : Heap_Bytes.Holder;
      begin
         XZ_Verify (Data, Item.Check, (0, Total, Natural (Item.Packed)), Result, Local);
         if Local = Insufficient_Memory then
            raise Over_Budget;
         elsif Local /= Ok then
            return False;
         end if;
         Continue := True;
         Consumer (Item.Start - 1 + U64 (First - 1), Item.Position, Result.Data.all, Continue);
         Recovered := Total;
         Notice (First, Last, 0, Total, True, Verified);
         if not Continue then
            raise Interrupted;
         end if;
         Status := Ok;
         return True;
      end Checked;

      --  The index supplies the original extent and integrity method.
      --  Try a lost size byte, a single flipped header bit, then a lost CRC.
      procedure Restore_Header is
         H : Natural;
         CRC : Interfaces.Unsigned_32;
         Original : constant Byte := Data (1);
      begin
         for Units in 2 .. Natural'Min (255, (Last - 5) / 4) loop
            H := Units * 4;
            Data (1) := Byte (Units);
            if Compute_XZ_CRC32 (Data (1 .. H)) = U32_LE_At (Data, H + 1) and then Checked (H + 5) then
               return;
            end if;
         end loop;
         Data (1) := Original;
         H := Natural (Original) * 4;
         if H < 8 or else H + 4 >= Last then
            return;
         end if;
         CRC := U32_LE_At (Data, H + 1);
         for I in 2 .. H loop
            for Bit in 0 .. 7 loop
               Data (I) := Data (I) xor 2 ** Bit;
               if Compute_XZ_CRC32 (Data (1 .. H)) = CRC and then Checked (H + 5) then
                  return;
               end if;
               Data (I) := Data (I) xor 2 ** Bit;
            end loop;
         end loop;
         for Attempt in 1 .. 2 loop
            if Attempt = 2 then
               Data (2 .. H) := [others => 0];
               Data (3 .. 5) := [33, 1, XZ_Property (Total, 12)];
            end if;
            CRC := Compute_XZ_CRC32 (Data (1 .. H));
            for I in 0 .. 3 loop
               Data (H + 1 + I) := Byte (Interfaces.Shift_Right (CRC, 8 * I) and 255);
            end loop;
            exit when Checked (H + 5);
         end loop;
      end Restore_Header;

      --  A lost compressed control leaves the two length fields intact.
      --  Infer its high length bits from the indexed total and intact suffix.
      function Restore_Compressed return Boolean is
         P, Left, After, Remaining : Natural;
         C : Chunk;
         Original : Byte;
      begin
         P := Cursor;
         Left := Total;
         while P < Last and then Parse (P, C) and then C.Length <= Left and then
           (P > Cursor or else C.Info.Reset_Dict)
         loop
            Left := Left - C.Length;
            P := C.After;
         end loop;
         if P + 5 >= Last or else Data (Last) /= 0 then
            return False;
         end if;
         Original := Data (P);
         for Mode in reverse 4 .. 7 loop
            exit when P = Cursor and then Mode < 7;
            After := P + 5 + Packed_Size (Data (P + 3), Data (P + 4)) + Boolean'Pos (Mode >= 6);
            Remaining := Left;
            while After < Last and then Parse (After, C) and then C.Length < Remaining loop
               Remaining := Remaining - C.Length;
               After := C.After;
            end loop;
            if After = Last and then Remaining in 1 .. 2 ** 21 and then
              (Remaining - 1) mod 65_536 + 1 = Uncompressed_Size (Data (P + 1), Data (P + 2))
            then
               Data (P) := Byte (Mode * 32 + (Remaining - 1) / 65_536);
               if Checked (Cursor) then
                  return True;
               end if;
               Data (P) := Original;
            end if;
         end loop;
         return False;
      end Restore_Compressed;
      --  Stored chunks carry the original filtered bytes even if a control
      --  was destroyed. Rebuild their framing and require the complete check
      --  before using any inferred history. Never guess missing Delta values.
      function Restore_Stored return Boolean is
         P : Natural := Cursor;
         Left : Natural := Total;
         N : Natural;
         Changed : Boolean := False;
      begin
         if not Needs_Prefix or else Known_Prefix'Length > 0 or else Item.Check = 0 or else
           Last <= Cursor + Total or else (Last - Cursor - Total) mod 3 /= 0 or else Data (Last) /= 0 or else
           Base + Record_Bytes * U64 (Index.Blocks'Length) + MiB + 3 * Item.Plain + Item.Packed + 3 > Index.Budget
         then
            return False;
         end if;
         while P + 3 < Last and then Left > 0 loop
            N := Uncompressed_Size (Data (P + 1), Data (P + 2));
            if N > Left or else N > Last - P - 3 then
               exit;
            end if;
            if Data (P) not in 1 .. 2 or else (P = Cursor and then Data (P) = 2) then
               Data (P) := 1;
               Changed := True;
            end if;
            Left := Left - N;
            P := P + 3 + N;
         end loop;
         if Changed and then P = Last and then Left = 0 and then Checked (Cursor) then
            return True;
         end if;
         if Changed then
            Fetch (Index, [], Item.Start, Data);
         end if;
         return False;
      end Restore_Stored;
      Next : Natural;
   begin
      Fetch (Index, [], Item.Start, Data);
      Cursor := 4 * (Natural (Data (1)) + 1) + 1;
      Run := Cursor;
      if Item.Check /= 0 and then Base + Record_Bytes * U64 (Index.Blocks'Length) + MiB
        + 3 * Item.Plain + Item.Packed + 3 <= Index.Budget
      then
         if Repair_Header then
            Restore_Header;
            return;
         elsif Needs_Prefix and then Known_Prefix'Length = 0 and then
           (Restore_Stored or else Restore_Compressed)
         then
            return;
         end if;
         Fuel := 4 * U64 (Last);
      elsif Repair_Header then
         if Item.Check /= 0 then
            raise Over_Budget;
         end if;
         return;
      end if;
      while Cursor < Last loop
         Start := Cursor;
         if not Parse (Cursor, Part) or else Part.Length > Total - Logical then
            Flush;
            Valid := False;
            if not Resync (Next) then
               Notice (Start, Last, Logical, Total - Logical, False);
               raise Invalid;
            end if;
            Notice (Start, Cursor, Logical, Next - Logical, False);
            Logical := Next;
            Origin := Logical;
            Run := Cursor;
         else
            if Part.Info.Reset_Dict then
               LZMA2_Decoder.Initialize (Decoder.Data.all);
               Used := Logical;
               Valid := True;
            end if;
            if Valid then
               begin
                  LZMA2_Decoder.Decode_Chunk
                    (Decoder.Data.all, Part.Info, Data (Part.First .. Part.After - 1), Plain, Used, Part.Length,
                     Natural (U64'Min (U64 (Natural'Last), Meta.Dictionary_Bytes)), Local);
               exception
                  when Constraint_Error => Local := Invalid_Header;
               end;
               if Local = Insufficient_Memory then
                  raise Over_Budget;
               end if;
               Valid := Local = Ok;
            end if;
            if not Valid then
               Flush;
               Notice (Cursor, Part.After, Logical, Part.Length, False);
               Origin := Logical + Part.Length;
               Run := Part.After;
            end if;
            Logical := Logical + Part.Length;
            Cursor := Part.After;
         end if;
      end loop;
      Flush;
      if Logical < Total then
         Notice (Cursor, Last, Logical, Total - Logical, False);
      end if;
      if Recovered = 0 or else Logical /= Total or else Data (Last) /= 0 then
         raise Invalid;
      end if;
   end Walk;
begin
   Recovered := 0;
   Inspect (Index, Number, Meta, Status);
   if Status in Invalid_Checksum | Invalid_Header and then Index.Ready and then not Index.Reading
     and then Number <= Index.Count
   then
      declare
         Item : constant XZ_Block_Info := Get_Block (Index, Number);
      begin
         Meta.Plain_Bytes := Item.Plain;
         Meta.Unpadded_Bytes := Item.Packed;
         Repair_Header := True;
      end;
   elsif Status /= Ok then
      return;
   end if;
   if Meta.Plain_Bytes > U64 (Max_Block_Bytes)
     or else Meta.Unpadded_Bytes > 2 * U64 (Max_Block_Bytes) + 65_536
     or else Base + Record_Bytes * U64 (Index.Blocks'Length) + MiB
       + Meta.Plain_Bytes + Meta.Unpadded_Bytes + 3 > Index.Budget
   then
      Status := Insufficient_Memory;
      return;
   end if;
   Clear_Cache (Index);
   Release (Index);
   Index.Reading := True;
   begin
      Walk;
   exception
      when others =>
         Index.Reading := False;
         raise;
   end;
   Index.Reading := False;
exception
   when Invalid | Constraint_Error => Status := Invalid_Header;
   when Corrupt => Status := Invalid_Checksum;
   when Interrupted => Status := Cancelled;
   when File_Error => Status := Input_File_Error;
   when Over_Budget | Storage_Error => Status := Insufficient_Memory;
end Fragments;
