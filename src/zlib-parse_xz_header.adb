separate (Zlib)
procedure Parse_XZ_Header
  (Header : Byte_Array; Info : in out XZ_Block_Metadata;
   Declared_Packed, Declared_Plain : out Interfaces.Unsigned_64; Status : out Status_Code) is
   Bad_Header, Unsupported : exception;
   Header_Size : constant Natural := Header'Length;
   Cursor : Natural := 3;
   Filters : XZ_Filter_Array renames Info.Filters;
   Count : Natural;
   function Field return Interfaces.Unsigned_64 is
      Value : Interfaces.Unsigned_64;
   begin
      if not Read_VLI (Header, Cursor, Header_Size, Value) then
         raise Bad_Header;
      end if;
      return Value;
   end Field;

begin
   Declared_Packed := Interfaces.Unsigned_64'Last;
   Declared_Plain := Interfaces.Unsigned_64'Last;
   if (Header (2) and 16#3C#) /= 0 then
      raise Bad_Header;
   end if;
   Count := Natural (Header (2) and 3);
   if (Header (2) and 64) /= 0 then
      Declared_Packed := Field;
   end if;
   if (Header (2) and 128) /= 0 then
      Declared_Plain := Field;
   end if;
   for I in 1 .. Count loop
      declare
         Id : constant Interfaces.Unsigned_64 := Field;
         Length : constant Interfaces.Unsigned_64 := Field;
      begin
         if Id = 3 and then Length = 1 and then Cursor <= Header_Size then
            Filters (I) := (XZ_Delta, Natural (Header (Cursor)) + 1, 0);
            Cursor := Cursor + 1;
         elsif Id in 4 .. 11 and then Length in 0 | 4 then
            Filters (I) := (XZ_Filter_Kind'Val (Natural (Id) - 3), 1, 0);
            if Length = 4 then
               if Cursor + 3 > Header_Size then
                  raise Bad_Header;
               end if;
               Filters (I).Start_Offset := U32_LE_At (Header, Cursor);
               if not Valid_XZ_Offset (Filters (I)) then
                  raise Unsupported;
               end if;
               Cursor := Cursor + 4;
            end if;
         else
            raise Unsupported;
         end if;
      end;
   end loop;
   if Field /= 16#21# or else Field /= 1 or else Cursor > Header_Size or else Header (Cursor) > 40 then
      raise Unsupported;
   end if;
   declare
      Prop : constant Natural := Natural (Header (Cursor));
   begin
      Info.Dictionary_Bytes :=
        (if Prop = 40 then 16#FFFF_FFFF#
         else Interfaces.Unsigned_64 (2 + Prop mod 2) * 2 ** (11 + Prop / 2));
   end;
   for I in Cursor + 1 .. Header_Size loop
      if Header (I) /= 0 then
         raise Bad_Header;
      end if;
   end loop;
   Info.Filter_Count := Count;
   Status := Ok;
exception
   when Bad_Header | Constraint_Error => Status := Invalid_Header;
   when Unsupported => Status := Unsupported_Method;
end Parse_XZ_Header;
