separate (Zlib)
function List_ZIP_Entries
  (Archive_Image : Byte_Array;
   Status        : out Status_Code) return Archive_Entry_Array
is
   No       : constant Archive_Entry_Array (1 .. 0) :=
     [others => (others => <>)];
   CD_First : Natural := 0;
   CD_Count : Natural := 0;
   CD_End   : aliased Natural := 0;
begin
   Status := Invalid_Header;
   if not ZIP_Find_Central (Archive_Image, CD_First, CD_Count, CD_End => CD_End'Access)
     or else CD_Count > (CD_End - CD_First) / 46
   then
      return No;
   end if;

   declare
      subtype Entries is Archive_Entry_Array (1 .. CD_Count);
      package Entry_Storage is new Heap_Objects (Entries);
      Store : Entry_Storage.Holder;
      Result : Entries renames Store.Data.all;
      Pos    : Natural := CD_First;
   begin
      for I in 1 .. CD_Count loop
         if Pos < Archive_Image'First
           or else CD_End - Pos < 46
           or else ZIP_U32_At (Archive_Image, Pos) /= 16#0201_4B50#
         then
            return No;
         end if;
         declare
            Method   : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 10);
            Crc      : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 16);
            Comp_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 20);
            Unc_32   : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 24);
            Name_Len : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Cmt_Len  : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Off_32   : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 42);
            Name_First : constant Natural := Pos + 46;
            Comp, Unc, Off : Interfaces.Unsigned_64 := 0;
         begin
            if Name_Len + Extra_Len + Cmt_Len > CD_End - Name_First
            then
               return No;
            end if;
            if not Resolve_ZIP64_Central_Fields
              (Archive_Image, Name_First + Name_Len, Extra_Len,
               Comp_32, Unc_32, Off_32, Comp, Unc, Off)
            then
               Comp := Interfaces.Unsigned_64 (Comp_32);
               Unc  := Interfaces.Unsigned_64 (Unc_32);
            end if;
            declare
               subtype Name_Buffer is String (1 .. Name_Len);
               package Name_Storage is new Heap_Objects (Name_Buffer);
               Text : Name_Storage.Holder;
               Name_Str : Name_Buffer renames Text.Data.all;
            begin
               for J in 1 .. Name_Len loop
                  Name_Str (J) :=
                    Character'Val
                      (Natural (Archive_Image (Name_First + J - 1)));
               end loop;
               Result (I) :=
                 (Name              =>
                    US.To_Unbounded_String (Name_Str),
                  Is_Directory      =>
                    Name_Len > 0 and then Name_Str (Name_Len) = '/',
                  Compression       => Method,
                  Uncompressed_Size => Unc,
                  Compressed_Size   => Comp,
                  CRC_32            => Crc,
                  Metadata          => Archive_Metadata.ZIP (Archive_Image, Pos));
            end;
            Pos := Name_First + Name_Len + Extra_Len + Cmt_Len;
         end;
      end loop;
      if not ZIP_End_Records.Valid_Tail (Archive_Image (Pos .. CD_End - 1), Interfaces.Unsigned_64 (CD_End - Pos)) then
         return No;
      end if;
      Status := Ok;
      return Result;
   end;
exception
   --  A memory limit is not a data, method or file error.
   when Storage_Error =>
      Status := Insufficient_Memory;
      return No;
   when others =>
      Status := Invalid_Header;
      return No;
end List_ZIP_Entries;
