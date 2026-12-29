separate (Zlib)
procedure Extract_Limited_Image
  (Archive_Image   : Byte_Array;
   Destination_Dir : String;
   Password        : String;
   Limits          : Archive_Limits;
   Cancel          : not null access function return Boolean;
   Status          : out Status_Code)
is
   Is_7z : constant Boolean :=
     Is_Seven_Zip_Image (Archive_Image);

   function List_Seven_Zip_With_Password
     (Image       : Byte_Array;
      Password_In : String;
      Status      : out Status_Code) return Archive_Entry_Array
   is
      No : constant Archive_Entry_Array (1 .. 0) :=
        [others => (others => <>)];
   begin
      return List_Seven_Zip_Entries_With_Password (Image, Password_In, Status);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return No;
      when others =>
         Status := Unsupported_Method;
         return No;
   end List_Seven_Zip_With_Password;

   Cache : aliased Folder_Cache (Cancel);
   function Extract_Seven_Zip_With_Password
     (Image : Byte_Array; Entry_Name, Password_In, Target : String; Expected : Interfaces.Unsigned_64;
      Published : out Boolean; Status : out Status_Code) return Byte_Array
   is
      Kind : Seven_Zip_Entry_Kind;
      Meta : Seven_Zip_Entry_Metadata;
      function Fetch (First, Last : File_Pos) return Byte_Array is
        (Image (Natural (First) .. Natural (Last)));
   begin
      Cache.Target := US.To_Unbounded_String (Target);
      Cache.Relative := US.To_Unbounded_String (Entry_Path_Name (Entry_Name));
      Cache.Expected := Expected;
      Cache.Published := False;
      return Data : constant Byte_Array :=
        Extract_Seven_Zip_Entry
          (Image, Entry_Name, Password_In, Image, Fetch'Access, False, (others => <>),
           Status, Kind, Meta, Cache'Access)
      do
         Published := Cache.Published;
      end return;
   end Extract_Seven_Zip_With_Password;

   --  Extract_ZIP has no password of its own, so an encrypted member would
   --  fail however the caller was called. The traditional-encryption entry
   --  point handles both, and falls back to the plain one when there is no
   --  password to apply.
   function Extract_ZIP_With_Password
     (Image      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      if Password'Length = 0 then
         return Extract_ZIP (Image, Entry_Name, Status);
      end if;

      return Extract_ZIP_External_Entry
        (Image, Entry_Name, Password, Status);
   end Extract_ZIP_With_Password;

   procedure Release_Cache is
   begin
      Staged_Output.Discard (Cache.Spool);
   end Release_Cache;
begin
   if Destination_Dir'Length = 0 then
      Status := Output_File_Error;
      return;
   end if;

   Cache.Room := Limits.Max_Memory_Bytes;
   Cache.Temporary := Limits.Max_Temporary_Bytes;
   Zlib.Archive_Directory_Extraction.Extract_To_Directory
     (Archive_Image       => Archive_Image,
      Destination_Dir     => Destination_Dir,
      Password            => Password,
      Is_Seven_Zip        => Is_7z,
      Limits              => Limits,
      List_Seven_Zip      => List_Seven_Zip_With_Password'Access,
      List_ZIP            => List_ZIP_Entries'Access,
      Extract_Seven_Zip   => Extract_Seven_Zip_With_Password'Access,
      Extract_ZIP         => Extract_ZIP_With_Password'Access,
      Safe_Entry_Name     => Safe_Entry_Path'Access,
      Write_File          => Write_Extracted'Access,
      Release_Cache       => Release_Cache'Access,
      Cancel              => Cancel,
      Status              => Status);
exception
   --  A memory limit is not a data, method or file error.
   when Storage_Error =>
      Status := Insufficient_Memory;
   when others =>
      Status := Unsupported_Method;
end Extract_Limited_Image;
