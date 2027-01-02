with Zlib.Archive_Paths;
with Zlib.Archive_Metadata;
with Zlib.Heap_Objects;
with Ada.Strings.Unbounded;
with Zlib.Seven_Zip_Paths;
with Zlib.Seven_Zip_Properties;
with Zlib.Native_Files;

package body Zlib.Seven_Zip_File_Extraction is

   use type Zlib.Native_Files.File_Kind;

   package US renames Ada.Strings.Unbounded;

   function Extract_Metadata
     (Archive_Image  : Byte_Array;
      Entry_Name     : String;
      Extract_Entry  : not null access function
        (Archive      : Byte_Array;
         Entry_Name   : String;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status         : out Status_Code) return Seven_Zip_Entry_Metadata
   is
      Is_Directory : Boolean := False;
      Metadata     : Seven_Zip_Entry_Metadata := No_Seven_Zip_Entry_Metadata;
      Payload      : constant Byte_Array :=
        Extract_Entry (Archive_Image, Entry_Name, Status, Is_Directory, Metadata);
      pragma Unreferenced (Payload);
   begin
      if Status /= Ok then
         return No_Seven_Zip_Entry_Metadata;
      end if;

      Metadata.Is_Directory := Is_Directory;
      return Metadata;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return No_Seven_Zip_Entry_Metadata;
      when others =>
         Status := Unsupported_Method;
         return No_Seven_Zip_Entry_Metadata;
   end Extract_Metadata;

   --  Create a directory. Status is Ok or the reason it was refused.
   procedure Make_Directory (Path : String; Status : out Status_Code) is
   begin
      Zlib.Native_Files.Create_Extraction_Path (Path);
      Status := Ok;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error => Status := Insufficient_Memory;
      when others => Status := Output_File_Error;
   end Make_Directory;

   --  Write a checked member to Path, whose parent exists.
   procedure Write_Entry
     (Entry_Name, Path, Relative : String;
      Write_File    : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Extract_Entry : not null access function
        (Entry_Name   : String;
         Target       : String;
         Relative     : String;
         Published    : out Boolean;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status        : out Status_Code)
   is
      Is_Directory, Published : Boolean := False;
      Metadata : Seven_Zip_Entry_Metadata;
      Payload  : constant Byte_Array :=
        Extract_Entry (Entry_Name, Path, Relative, Published, Status, Is_Directory, Metadata);
   begin
      if Status /= Ok then
         return;
      elsif Is_Directory then
         --  It was a file when it was checked.
         Status := Invalid_Header;
         return;
      elsif not Published then
         if Archive_Metadata.Is_Link (Archive_Metadata.Seven (Metadata)) then
            Archive_Metadata.Write_Link (Path, Relative, Payload, Status);
         else
            Write_File (Path, Payload, Status);
         end if;
      end if;
      if Status = Ok then
         Zlib.Seven_Zip_Properties.Apply_Metadata (Path, Metadata);
      end if;
   end Write_Entry;

   procedure Extract_File
     (Output_Path   : String;
      Entry_Name    : String;
      Write_File    : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Extract_Entry : not null access function
        (Entry_Name   : String;
         Target       : String;
         Relative     : String;
         Published    : out Boolean;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status        : out Status_Code)
   is
      Is_Directory, Published : Boolean := False;
      Metadata : Seven_Zip_Entry_Metadata;
   begin
      Status := Unsupported_Method;

      if not Zlib.Seven_Zip_Paths.Entry_Name_Valid (Entry_Name) then
         return;
      end if;

      if not Zlib.Seven_Zip_Paths.Output_File_Writable (Output_Path) then
         Status := Output_File_Error;
         return;
      end if;

      declare
         Ignored : constant Byte_Array :=
           Extract_Entry (Entry_Name, "", "", Published, Status, Is_Directory, Metadata);
         pragma Unreferenced (Ignored);
      begin
         if Status /= Ok then
            return;
         end if;
      end;

      if Native_Files.Is_Link (Output_Path) then
         Status := Output_File_Error;
         return;
      end if;

      Make_Directory (Zlib.Native_Files.Containing_Directory (Output_Path), Status);
      if Status /= Ok then
         return;
      elsif Is_Directory then
         Make_Directory (Output_Path, Status);
         if Status = Ok then
            Zlib.Seven_Zip_Properties.Apply_Metadata (Output_Path, Metadata);
         end if;
         return;
      end if;

      Write_Entry (Entry_Name, Output_Path, "", Write_File, Extract_Entry, Status);
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Output_File_Error;
   end Extract_File;

   procedure Extract_Files
     (Output_Dir    : String;
      Entry_Names   : Text_Array;
      Write_File    : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Extract_Entry : not null access function
        (Entry_Name   : String;
         Target       : String;
         Relative     : String;
         Published    : out Boolean;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status        : out Status_Code)
   is
      type Boolean_Array is array (Positive range <>) of Boolean;
   begin
      Status := Unsupported_Method;

      if Output_Dir'Length = 0 or else Entry_Names'Length = 0 then
         return;
      end if;

      for Offset in 0 .. Entry_Names'Length - 1 loop
         declare
            Entry_Name : constant String :=
              US.To_String (Entry_Names (Entry_Names'First + Offset));
         begin
            if not Zlib.Seven_Zip_Paths.Safe_Output_Name (Entry_Name) then
               return;
            end if;

            if Offset > 0 then
               for Previous_Offset in 0 .. Offset - 1 loop
                  if Entry_Name =
                    US.To_String
                      (Entry_Names (Entry_Names'First + Previous_Offset))
                  then
                     return;
                  end if;
               end loop;
            end if;
         end;
      end loop;

      if not Zlib.Seven_Zip_Paths.Output_Directory_Writable (Output_Dir) then
         Status := Output_File_Error;
         return;
      end if;

      declare
         type Flags is record
            Directory : Boolean_Array (1 .. Entry_Names'Length) := [others => False];
         end record;
         package Flag_Storage is new Heap_Objects (Flags);
         Kinds        : Flag_Storage.Holder;
         Is_Directory : Boolean_Array renames Kinds.Data.Directory;
         Pending      : Archive_Metadata.Directories.Map;
         Folders      : Archive_Metadata.Directories.Map;
         Seen         : Archive_Paths.Registry;

         function Name_At (Index : Positive) return String is
           (US.To_String (Entry_Names (Entry_Names'First + Index - 1)));
      begin
         for Index in Is_Directory'Range loop
            declare
               Published : Boolean;
               Metadata  : Seven_Zip_Entry_Metadata;
               Ignored   : constant Byte_Array :=
                 Extract_Entry
                   (Name_At (Index), "", "", Published, Status, Is_Directory (Index), Metadata);
               pragma Unreferenced (Ignored);
            begin
               if Status /= Ok then
                  return;
               end if;
               if not Archive_Paths.Register (Seen, Name_At (Index), Is_Directory (Index)) then
                  Status := Unsupported_Method;
                  return;
               end if;
               if Is_Directory (Index) then
                  Folders.Include (Name_At (Index), Archive_Metadata.Seven (Metadata));
               end if;
            end;
         end loop;

         Make_Directory (Output_Dir, Status);
         if Status /= Ok then
            return;
         end if;

         for Index in Is_Directory'Range loop
            declare
               Output_Path : constant String :=
                 Zlib.Seven_Zip_Paths.Output_Path (Output_Dir, Name_At (Index));
               Parent_Path : constant String :=
                 Zlib.Native_Files.Containing_Directory (Output_Path);
            begin
               if (Zlib.Native_Files.Exists (Output_Path)
                   and then Zlib.Native_Files.Kind (Output_Path) = Zlib.Native_Files.Directory
                   and then not Is_Directory (Index))
                 or else
                   (Zlib.Native_Files.Exists (Parent_Path)
                    and then Zlib.Native_Files.Kind (Parent_Path) /= Zlib.Native_Files.Directory)
               then
                  Status := Output_File_Error;
                  return;
               end if;
            end;
         end loop;

         for Index in Is_Directory'Range loop
            declare
               Entry_Name  : constant String := Name_At (Index);
               Output_Path : constant String :=
                 Zlib.Seven_Zip_Paths.Output_Path (Output_Dir, Entry_Name);
            begin
               if not Archive_Metadata.Safe_Path (Output_Dir, Entry_Name) then
                  Status := Unsupported_Method;
                  return;
               end if;
               if Is_Directory (Index) then
                  Make_Directory (Output_Path, Status);
                  Pending.Include (Entry_Name, Folders.Element (Entry_Name));
               else
                  Make_Directory (Zlib.Native_Files.Containing_Directory (Output_Path), Status);
                  if Status = Ok then
                     Write_Entry (Entry_Name, Output_Path, Entry_Name, Write_File, Extract_Entry, Status);
                  end if;
               end if;
               if Status /= Ok then
                  return;
               end if;
            end;
         end loop;
         Archive_Metadata.Finish (Output_Dir, Pending);
      end;

      Status := Ok;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Output_File_Error;
   end Extract_Files;

end Zlib.Seven_Zip_File_Extraction;
