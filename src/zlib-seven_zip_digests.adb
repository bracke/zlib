with Zlib.Seven_Zip_Container;
with Zlib.Seven_Zip_Numbers;

package body Zlib.Seven_Zip_Digests is
   procedure Read
     (Header : Byte_Array; P : in out Natural; Count : Natural; Values : out Checks.Vector) is
      All_Defined : constant Boolean := Header (P) /= 0;
      Bits : constant Natural := P + 1;
   begin
      Values.Clear;
      if Header (P) > 1 or else Count > Header'Length then
         raise Constraint_Error;
      end if;
      P := Bits + (if All_Defined then 0 else (Count + 7) / 8);
      for I in 0 .. Count - 1 loop
         declare
            D : Digest;
         begin
            if All_Defined or else (Header (Bits + I / 8) and (128 / 2 ** (I mod 8))) /= 0 then
               if not Seven_Zip_Container.Has_Bytes (P, Header'Last, 4) then
                  raise Constraint_Error;
               end if;
               D := (True, Seven_Zip_Numbers.U32_At (Header, P));
               P := P + 4;
            end if;
            Values.Append (D);
         end;
      end loop;
   end Read;

   --  Older native Copy writers repeated the single inherited checksum.
   --  Accept only an exact match followed by both stream terminators.
   procedure Skip_Duplicate
     (Header : Byte_Array; P : in out Natural; Folder_CRC : Interfaces.Unsigned_32)
   is
      use type Interfaces.Unsigned_32;
   begin
      if Seven_Zip_Container.Has_Bytes (P, Header'Last, 7)
        and then Header (P + 4 .. P + 6) = [0, 0, 5]
        and then Seven_Zip_Numbers.U32_At (Header, P) = Folder_CRC
      then
         P := P + 4;
      end if;
   end Skip_Duplicate;
end Zlib.Seven_Zip_Digests;
