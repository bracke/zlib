with Zlib.LZMA2_Framing;
separate (Zlib)
procedure XZ_Recover_Tail
     (Block : Byte_Array; Output : in out Byte_Array; Written : out Natural; Status : out Status_Code;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := 67_108_864)
is
   use Zlib.LZMA2_Framing;
   subtype U64 is Interfaces.Unsigned_64;
   package Contexts is new Heap_Objects (LZMA2_Decoder.Context);
   B : Byte_Array (1 .. Block'Length) with Import, Address => Block'Address;
   Plain : Byte_Array (1 .. Output'Length) with Import, Address => Output'Address;
   Meta : XZ_Block_Metadata;
   Packed, Size : U64;
   H, P, Length, N, Used : Natural := 0;
   Info : Control_Info;
begin
   Written := 0;
   Status := Unexpected_End_Of_Input;
   if B'Length < 8 then
      return;
   end if;
   H := 4 * Natural (B (1));
   if H < 4 or else H + 4 > B'Last then
      return;
   elsif Compute_XZ_CRC32 (B (1 .. H)) /= U32_LE_At (B, H + 1) then
      Status := Invalid_Checksum;
      return;
   end if;
   Parse_XZ_Header (B (1 .. H), Meta, Packed, Size, Status);
   if Status /= Ok then
      return;
   elsif Meta.Dictionary_Bytes > Max_Dictionary_Bytes then
      Status := Insufficient_Memory;
      return;
   end if;
   P := H + 5;
   declare
      Decoder : Contexts.Holder;
   begin
      while P <= B'Last - 2 loop
         Info := Decode_Control (B (P), Used = 0);
         exit when Info.Kind in Invalid | End_Marker or else (Used = 0 and then not Info.Reset_Dict);
         if Info.Kind = Uncompressed then
            N := Natural'Min (Uncompressed_Size (B (P + 1), B (P + 2)), B'Last - P - 2);
            Length := N;
            P := P + 3;
         else
            exit when P > B'Last - 4;
            Length := Compressed_Unpacked_Size (B (P), B (P + 1), B (P + 2));
            N := Natural'Min (Packed_Size (B (P + 3), B (P + 4)) + Boolean'Pos (Info.Need_Props),
                              B'Last - P - 4);
            P := P + 5;
         end if;
         exit when N = 0;
         if Length > Plain'Length - Used then
            Status := Insufficient_Memory;
            return;
         end if;
         LZMA2_Decoder.Decode_Chunk
           (Decoder.Data.all, Info, B (P .. P + N - 1), Plain, Used, Length,
            Natural (U64'Min (Meta.Dictionary_Bytes, U64 (Natural'Last))), Status);
         exit when Status /= Ok;
         P := P + N;
      end loop;
   end;
   if Used > 0 then
      XZ_Convert (Plain (1 .. Used), Meta.Filters (1 .. Meta.Filter_Count), False);
      Written := Used;
      Status := Ok;
   elsif Status = Ok then
      Status := Unexpected_End_Of_Input;
   end if;
exception
   when Storage_Error => Status := Insufficient_Memory;
   when Constraint_Error => Status := Invalid_Header;
end XZ_Recover_Tail;
