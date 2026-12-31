separate (Zlib)
function List_Seven_Zip_File_Entries
  (Archive_Path : String;
   Password     : String;
   Handled      : out Boolean;
   Status       : out Status_Code; Paths : Text_Array := []) return Archive_Entry_Array
is
   No   : constant Archive_Entry_Array (1 .. 0) :=
     [others => (others => <>)];
   File : SIO.File_Type;

   Map : aliased Archive_Parts.Layout;
   function Read_Region (First, Last : File_Pos) return Byte_Array is
     (Read_Seven_Zip_Range (Map'Access, File, First, Last));

begin
   Handled := False;
   Status := Unsupported_Method;

   if not Zlib.Native_Files.Exists (Archive_Path) then
      return No;
   end if;

   Archive_Parts.Open (Map, File, Archive_Path, Paths);

   declare
      File_Size : constant File_Pos := Map.Total;
   begin
      if File_Size < 32 then
         SIO.Close (File);
         return No;
      end if;

      declare
         F : constant Natural := Seven_Zip_Start (Read_Region'Access, File_Size);
         Base : constant File_Pos := File_Pos (F) + 32;
         Signature : constant Byte_Array :=
           (if F = Natural'Last then [] else Read_Region (File_Pos (F), Base - 1));
      begin
         if Signature'Length /= 32 then
            SIO.Close (File);
            return No;
         end if;

         Status := Seven_Zip_Container.Validate_Start (Signature);
         if Status /= Ok then
            Handled := True;
            SIO.Close (File);
            return No;
         end if;
         declare
            NHO : constant File_Pos := Zlib.Seven_Zip_Numbers.U64_At (Signature, F + 12);
            NHS : constant Natural :=
              Natural (Zlib.Seven_Zip_Numbers.U64_At (Signature, F + 20));
         begin
            if NHO > File_Size - Base or else File_Pos (NHS) > File_Size - Base - NHO then
               SIO.Close (File);
               Handled := True;
               Status := Invalid_Header;
               return No;
            end if;

            declare
               Next_Header : constant Byte_Array :=
                 (if NHS = 0 then [] else Read_Region (Base + NHO, Base + NHO + File_Pos (NHS) - 1));
               Listed      : constant Archive_Entry_Array :=
                 Zlib.Seven_Zip_Listing.List_From_Parts
                   (Signature                  => Signature,
                    Next_Header                => Next_Header,
                    Password                   => Password,
                    Decode_Header =>
                      Decode_Header_Payload'Access,
                    Fetch_Packed               => Read_Region'Access,
                    Status                     => Status);
            begin
               SIO.Close (File);
               Handled := True;
               return Listed;
            end;
         end;
      end;
   end;
exception
   when Storage_Error =>
      if SIO.Is_Open (File) then
         SIO.Close (File);
      end if;
      Handled := True;
      Status := Insufficient_Memory;
      return No;
   when others =>
      if SIO.Is_Open (File) then
         SIO.Close (File);
      end if;
      Handled := False;
      return No;
end List_Seven_Zip_File_Entries;
