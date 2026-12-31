separate (Zlib)
procedure XZ_Salvage
  (Input : Byte_Array; Max_Output_Bytes : Natural;
   Consumer : not null access procedure
        (File_Offset : Natural; Data : Byte_Array; Code : Byte; Unpadded : Natural; Continue : in out Boolean);
   Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only)
is
   Data : constant Byte_Array (1 .. Input'Length) with Import, Address => Input'Address;
   P : Natural := 1;
   Remaining : Natural := Max_Output_Bytes;
   Id : Byte := 255;
   Checks : constant Byte_Array := [1, 4, 10, 0];
   Continue : Boolean := True;
   Limited_Block : Boolean := False;
begin
   Recovered := 0;
   Status := Invalid_Header;
   while P <= Data'Length - 7 loop
      if Progress /= null and then not Progress
        (Interfaces.Unsigned_64 (P - 1), Interfaces.Unsigned_64 (Max_Output_Bytes - Remaining))
      then
         Status := Cancelled;
         return;
      end if;
      if P <= Data'Length - 11 and then Data (P .. P + 5) = XZ_Magic and then Data (P + 6) = 0
        and then Compute_XZ_CRC32 (Data (P + 6 .. P + 7)) = U32_LE_At (Data, P + 8)
      then
         Id := Data (P + 7);
         if Id = 0 and then Policy = Reject_Unchecked then
            Status := Unsupported_Method;
            return;
         end if;
         P := P + 12;
      else
         declare
            Skip : Positive := 4;
         begin
            for Code of Checks loop
               if Data (P) /= 0 and then
                 (if Code = 0 then Id = 0 and then Policy = Include_Unchecked else Id = 255 or else Code = Id)
               then
                  declare
                     Scan : XZ_Scan_State;
                     Need, N : Natural;
                     Plain : Heap_Bytes.Holder;
                     Local : Status_Code;
                  begin
                     XZ_Measure (Data (P .. Data'Last), Code, Natural'Min (Remaining, Max_Block_Bytes),
                                 Scan, Need, Local);
                     if Local = Insufficient_Memory then
                        Limited_Block := True;
                     elsif Local = Ok then
                        N := (Scan.Unpadded + 3) / 4 * 4;
                        XZ_Verify (Data (P .. P - 1 + N), Code, Scan, Plain, Local);
                        if Local = Insufficient_Memory then
                           Status := Local;
                           return;
                        elsif Local = Ok then
                           Consumer (P - 1, Plain.Data.all, Code, Scan.Unpadded, Continue);
                           Remaining := Remaining - Scan.Plain;
                           Recovered := Recovered + 1;
                           Skip := N;
                           exit;
                        end if;
                     end if;
                  end;
               end if;
            end loop;
            P := P + Skip;
         end;
         exit when not Continue;
      end if;
   end loop;
   Status := (if Limited_Block then Insufficient_Memory elsif Recovered > 0 then Ok else Invalid_Header);
exception
   when Storage_Error => Status := Insufficient_Memory;
end XZ_Salvage;
