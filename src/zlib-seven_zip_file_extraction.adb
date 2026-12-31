with Zlib.Archive_Paths;
with Zlib.Archive_Metadata;
with Zlib.Heap_Objects;
with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Zlib.Seven_Zip_Paths;
with Zlib.Seven_Zip_Properties;
with Zlib.Native_Files;
with Zlib.Heap_Bytes;

package body Zlib.Seven_Zip_File_Extraction is

   use type Zlib.Native_Files.File_Kind;

   package Byte_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Positive,
      Element_Type => Byte);
   package US renames Ada.Strings.Unbounded;

   function To_Byte_Array is new Zlib.Heap_Bytes.Vector_To_Array (Byte_Vectors);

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

   procedure Extract_File
     (Input_Path    : String;
      Output_Path   : String;
      Entry_Name    : String;
      Read_File     : not null access function
        (Path : String; Status : out Status_Code) return Byte_Array;
      Write_File    : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Extract_Entry : not null access function
        (Archive      : Byte_Array;
         Entry_Name   : String;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status        : out Status_Code)
   is
      Read_Status  : Status_Code := Ok;
      Write_Status : Status_Code := Ok;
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
         Archive : constant Byte_Array := Read_File (Input_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return;
         end if;

         declare
            Is_Directory : Boolean := False;
            Metadata     : Seven_Zip_Entry_Metadata;
            Payload      : constant Byte_Array :=
              Extract_Entry (Archive, Entry_Name, Status, Is_Directory, Metadata);
         begin
            if Status /= Ok then
               return;
            end if;

            if Native_Files.Is_Link (Output_Path) then
               Status := Output_File_Error;
               return;
            end if;
            if Is_Directory then
               begin
                  Zlib.Native_Files.Create_Extraction_Path
                    (Zlib.Native_Files.Containing_Directory (Output_Path));
                  Zlib.Native_Files.Create_Extraction_Path (Output_Path);
               exception
                  --  A memory limit is not a data, method or file error.
                  when Storage_Error =>
                     Status := Insufficient_Memory;
                     return;
                  when others =>
                     Status := Output_File_Error;
                     return;
               end;

               Zlib.Seven_Zip_Properties.Apply_Metadata (Output_Path, Metadata);
               Status := Ok;
               return;
            end if;

            begin
               Zlib.Native_Files.Create_Extraction_Path
                 (Zlib.Native_Files.Containing_Directory (Output_Path));
            exception
               --  A memory limit is not a data, method or file error.
               when Storage_Error =>
                  Status := Insufficient_Memory;
                  return;
               when others =>
                  Status := Output_File_Error;
                  return;
            end;

            if Archive_Metadata.Is_Link (Archive_Metadata.Seven (Metadata)) then
               Archive_Metadata.Write_Link (Output_Path, "", Payload, Status);
               if Status = Ok then
                  Seven_Zip_Properties.Apply_Metadata (Output_Path, Metadata);
               end if;
               return;
            end if;
            Write_File (Output_Path, Payload, Write_Status);
            if Write_Status /= Ok then
               Status := Write_Status;
               return;
            end if;

            Zlib.Seven_Zip_Properties.Apply_Metadata (Output_Path, Metadata);
            Status := Ok;
         end;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Output_File_Error;
   end Extract_File;

   procedure Extract_Files
     (Input_Path    : String;
      Output_Dir    : String;
      Entry_Names   : Text_Array;
      Read_File     : not null access function
        (Path : String; Status : out Status_Code) return Byte_Array;
      Write_File    : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Extract_Entry : not null access function
        (Archive      : Byte_Array;
         Entry_Name   : String;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status        : out Status_Code)
   is
      Read_Status  : Status_Code := Ok;
      Write_Status : Status_Code := Ok;
      type Payload_Vector_Array is array (Positive range <>) of Byte_Vectors.Vector;
      type Boolean_Array is array (Positive range <>) of Boolean;
      type Metadata_Array is array (Positive range <>) of Seven_Zip_Entry_Metadata;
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
         Archive : constant Byte_Array := Read_File (Input_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return;
         end if;

         declare
            type File_Tables is record
               Payloads : Payload_Vector_Array (1 .. Entry_Names'Length);
               Is_Directory : Boolean_Array (1 .. Entry_Names'Length) := [others => False];
               Metadata : Metadata_Array (1 .. Entry_Names'Length) := [others => No_Seven_Zip_Entry_Metadata];
            end record;
            package File_Storage is new Heap_Objects (File_Tables);
            Files : File_Storage.Holder;
            Payloads : Payload_Vector_Array renames Files.Data.Payloads;
            Is_Directory : Boolean_Array renames Files.Data.Is_Directory;
            Pending : Archive_Metadata.Directories.Map;
            Entry_Metadata : Metadata_Array renames Files.Data.Metadata;
            Seen : Archive_Paths.Registry;
         begin
            for Offset in 0 .. Entry_Names'Length - 1 loop
               declare
                  Entry_Name : constant String :=
                    US.To_String (Entry_Names (Entry_Names'First + Offset));
                  Directory_Entry : Boolean := False;
                  Metadata : Seven_Zip_Entry_Metadata;
                  Payload : constant Byte_Array :=
                    Extract_Entry
                      (Archive, Entry_Name, Status, Directory_Entry, Metadata);
               begin
                  if Status /= Ok then
                     return;
                  end if;

                  if not Archive_Paths.Register (Seen, Entry_Name, Directory_Entry) then
                     Status := Unsupported_Method;
                     return;
                  end if;
                  Is_Directory (Offset + 1) := Directory_Entry;
                  Entry_Metadata (Offset + 1) := Metadata;
                  for B of Payload loop
                     Payloads (Offset + 1).Append (B);
                  end loop;
               end;
            end loop;

            begin
               Zlib.Native_Files.Create_Extraction_Path (Output_Dir);
            exception
               --  A memory limit is not a data, method or file error.
               when Storage_Error =>
                  Status := Insufficient_Memory;
                  return;
               when others =>
                  Status := Output_File_Error;
                  return;
            end;

            for Offset in 0 .. Entry_Names'Length - 1 loop
               declare
                  Entry_Name : constant String :=
                    US.To_String (Entry_Names (Entry_Names'First + Offset));
                  Output_Path : constant String :=
                    Zlib.Seven_Zip_Paths.Output_Path (Output_Dir, Entry_Name);
                  Parent_Path : constant String :=
                    Zlib.Native_Files.Containing_Directory (Output_Path);
               begin
                  begin
                     if Zlib.Native_Files.Exists (Output_Path)
                       and then
                        Zlib.Native_Files.Kind (Output_Path) =
                           Zlib.Native_Files.Directory
                       and then not Is_Directory (Offset + 1)
                     then
                        Status := Output_File_Error;
                        return;
                     end if;

                     if Zlib.Native_Files.Exists (Parent_Path)
                       and then
                         Zlib.Native_Files.Kind (Parent_Path) /=
                           Zlib.Native_Files.Directory
                     then
                        Status := Output_File_Error;
                        return;
                     end if;
                  exception
                     --  A memory limit is not a data, method or file error.
                     when Storage_Error =>
                        Status := Insufficient_Memory;
                        return;
                     when others =>
                        Status := Output_File_Error;
                        return;
                  end;
               end;
            end loop;

            for Offset in 0 .. Entry_Names'Length - 1 loop
               declare
                  Entry_Name : constant String :=
                    US.To_String (Entry_Names (Entry_Names'First + Offset));
                  Output_Path : constant String :=
                    Zlib.Seven_Zip_Paths.Output_Path (Output_Dir, Entry_Name);
                  Payload : constant Byte_Array :=
                    To_Byte_Array (Payloads (Offset + 1));
                  Fields : constant US.Unbounded_String := Archive_Metadata.Seven (Entry_Metadata (Offset + 1));
               begin
                  if not Archive_Metadata.Safe_Path (Output_Dir, Entry_Name) then
                     Status := Unsupported_Method;
                     return;
                  end if;
                  if Is_Directory (Offset + 1) then
                     begin
                        Zlib.Native_Files.Create_Extraction_Path (Output_Path);
                     exception
                        --  A memory limit is not a data, method or file error.
                        when Storage_Error =>
                           Status := Insufficient_Memory;
                           return;
                        when others =>
                           Status := Output_File_Error;
                           return;
                     end;
                     Pending.Include (Entry_Name, Fields);
                  else
                     begin
                        Zlib.Native_Files.Create_Extraction_Path
                          (Zlib.Native_Files.Containing_Directory (Output_Path));
                     exception
                        --  A memory limit is not a data, method or file error.
                        when Storage_Error =>
                           Status := Insufficient_Memory;
                           return;
                        when others =>
                           Status := Output_File_Error;
                           return;
                     end;

                     if Archive_Metadata.Is_Link (Fields) then
                        Archive_Metadata.Write_Link (Output_Path, Entry_Name, Payload, Write_Status);
                     else
                        Write_File (Output_Path, Payload, Write_Status);
                     end if;
                     if Write_Status /= Ok then
                        Status := Write_Status;
                        return;
                     end if;

                     Zlib.Seven_Zip_Properties.Apply_Metadata
                       (Output_Path, Entry_Metadata (Offset + 1));
                  end if;
               end;
            end loop;
            Archive_Metadata.Finish (Output_Dir, Pending);
         end;

         Status := Ok;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Output_File_Error;
   end Extract_Files;

end Zlib.Seven_Zip_File_Extraction;
