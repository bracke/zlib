with Zlib.LZMA2_Framing;

separate (Zlib)
procedure XZ_Measure
  (Data : Byte_Array; Id : Byte; Limit : Natural; Scan : in out XZ_Scan_State;
   Need : out Natural; Status : out Status_Code)
is
   use Zlib.LZMA2_Framing;
   B : constant Byte_Array (1 .. Data'Length) with Import, Address => Data'Address;
   Header : constant Natural := 4 * (Natural (B (1)) + 1);
   P, N, Length : Natural;
   Info : Control_Info;
begin
   Need := 0;
   Status := Invalid_Header;
   if B (1) = 0 then
      return;
   end if;
   if Scan.Next = 0 then
      if B'Length < Header then
         Need := Header;
         return;
      elsif Compute_XZ_CRC32 (B (1 .. Header - 4)) /= U32_LE_At (B, Header - 3) then
         Status := Invalid_Checksum;
         return;
      end if;
      Scan.Next := Header + 1;
   end if;
   loop
      P := Scan.Next;
      if P > B'Length then
         Need := P;
         return;
      end if;
      Info := Decode_Control (B (P), P = Header + 1);
      if Info.Kind = End_Marker then
         Scan.Unpadded := P + Check_Bytes (Id);
         N := (Scan.Unpadded + 3) / 4 * 4;
         if N > B'Length then
            Need := N;
         else
            Status := Ok;
         end if;
         return;
      elsif Info.Kind = Invalid or else (P = Header + 1 and then not Info.Reset_Dict) then
         return;
      end if;
      N := (if Info.Kind = Uncompressed then 2 else 4);
      if B'Length - P < N then
         Need := P + N;
         return;
      end if;
      if Info.Kind = Uncompressed then
         Length := Uncompressed_Size (B (P + 1), B (P + 2));
         Scan.Next := P + 3 + Length;
      else
         Length := Compressed_Unpacked_Size (B (P), B (P + 1), B (P + 2));
         Scan.Next := P + 5 + Packed_Size (B (P + 3), B (P + 4)) + Boolean'Pos (Info.Need_Props);
      end if;
      if Length > Limit - Scan.Plain then
         Status := Insufficient_Memory;
         return;
      end if;
      Scan.Plain := Scan.Plain + Length;
   end loop;
exception
   when Constraint_Error => Need := 0; Status := Invalid_Header;
end XZ_Measure;
