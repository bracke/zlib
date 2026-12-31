with Zlib.Archive_Paths;
with Zlib.Archive_Metadata;
with Ada.Strings.Unbounded;
with Zlib.Native_Files;

package body Zlib.Archive_Directory_Extraction is

   package US renames Ada.Strings.Unbounded;

   function Joined (Directory, Name : String) return String is
   begin
      return Result : String (1 .. Directory'Length + 1 + Name'Length) do
         Result (1 .. Directory'Length) := Directory;
         Result (Directory'Length + 1) := '/';
         Result (Directory'Length + 2 .. Result'Last) := Name;
      end return;
   end Joined;

   function Within_Limits (Entries : Archive_Entry_Array; Limits : Archive_Limits) return Boolean is
      use type Interfaces.Unsigned_64;
      Remaining : Interfaces.Unsigned_64 := Limits.Max_Output_Bytes;
      Metadata : Interfaces.Unsigned_64 := Limits.Max_Metadata_Bytes;
      Room : Interfaces.Unsigned_64 := Limits.Max_Memory_Bytes;
   begin
      if Entries'Length > Limits.Max_Entries then
         return False;
      end if;
      for E of Entries loop
         declare
            Size : constant Interfaces.Unsigned_64 :=
              Interfaces.Unsigned_64 (US.Length (E.Name)) + Interfaces.Unsigned_64 (US.Length (E.Metadata));
         begin
            if Room < 512 or else Size > (Room - 512) / 2 then
               return False;
            end if;
            Room := Room - 512 - 2 * Size;
            if Size > Metadata or else E.Uncompressed_Size > Limits.Max_Entry_Bytes
              or else E.Uncompressed_Size > Remaining
            then
               return False;
            end if;
            Remaining := Remaining - E.Uncompressed_Size;
            Metadata := Metadata - Size;
         end;
      end loop;
      return True;
   end Within_Limits;

   function Valid_Paths
     (Entries : Archive_Entry_Array;
      Safe_Entry_Name : not null access function (Name : String) return Boolean) return Boolean is
      Seen : Archive_Paths.Registry;
      use type Interfaces.Unsigned_64;
   begin
      for E of Entries loop
         declare
            Path : constant String := Zlib.Entry_Path_Name (US.To_String (E.Name));
            Rel : String renames Path
              (Path'First .. Path'Last - Boolean'Pos (Path'Length > 0 and then Path (Path'Last) = '/'));
            Folder : constant Boolean := E.Is_Directory or else Rel'Length < Path'Length;
         begin
            if Rel'Length = 0 or else not Safe_Entry_Name (Rel)
              or else (Folder and then E.Uncompressed_Size /= 0)
              or else not Archive_Paths.Register (Seen, Path, Folder)
            then
               return False;
            end if;
         end;
      end loop;
      return True;
   end Valid_Paths;

   procedure Extract_File_To_Directory
     (Archive_Path    : String;
      Destination_Dir : String;
      Password        : String;
      Read_File       : not null access function
        (Path : String; Status : out Status_Code) return Byte_Array;
      Extract_Image   : not null access procedure
        (Archive_Image   : Byte_Array;
         Destination_Dir : String;
         Password        : String;
         Cancel          : not null access function return Boolean;
         Status          : out Status_Code);
      Cancel          : not null access function return Boolean;
      Status          : out Status_Code)
   is
      Read_Status : Status_Code := Ok;
   begin
      if Cancel.all then
         Status := Cancelled;
         return;
      end if;

      --  Reading the archive is done inside the handled sequence of
      --  statements, not in this subprogram's declarative part: a handler does
      --  not cover its own declarative part, so an exception raised while
      --  building the image would escape with Status left unset, breaking the
      --  documented status-code contract.
      declare
         Image : constant Byte_Array := Read_File (Archive_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return;
         end if;

         Extract_Image (Image, Destination_Dir, Password, Cancel, Status);
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_File_To_Directory;

   procedure Extract_To_Directory
     (Archive_Image     : Byte_Array;
      Destination_Dir   : String;
      Password          : String;
      Is_Seven_Zip      : Boolean;
      Limits            : Archive_Limits;
      List_Seven_Zip    : not null access function
        (Archive_Image : Byte_Array;
         Password      : String;
         Status        : out Status_Code) return Archive_Entry_Array;
      List_ZIP          : not null access function
        (Archive_Image : Byte_Array;
         Status        : out Status_Code) return Archive_Entry_Array;
      Extract_Seven_Zip : not null access function
        (Archive_Image : Byte_Array;
         Entry_Name    : String;
         Password      : String;
         Target        : String;
         Expected      : Interfaces.Unsigned_64;
         Published     : out Boolean;
         Status        : out Status_Code) return Byte_Array;
      Extract_ZIP       : not null access function
        (Archive_Image : Byte_Array;
         Entry_Name    : String;
         Status        : out Status_Code) return Byte_Array;
      Safe_Entry_Name   : not null access function
        (Entry_Name : String) return Boolean;
      Write_File        : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Release_Cache     : not null access procedure;
      Cancel            : not null access function return Boolean;
      Status            : out Status_Code)
   is
      use type Interfaces.Unsigned_64;
      List_Status : Status_Code := Ok;
   begin
      Status := Unsupported_Method;

      --  Listing runs inside the handled statements for the same reason as in
      --  Extract_File_To_Directory: an exception in a declarative part escapes
      --  past this subprogram's handler with Status left unset.
      declare
         Pending : Archive_Metadata.Directories.Map;
         Entries : constant Archive_Entry_Array :=
           (if Is_Seven_Zip
            then List_Seven_Zip (Archive_Image, Password, List_Status)
            else List_ZIP (Archive_Image, List_Status));
      begin
         if List_Status /= Ok then
            Status := List_Status;
            return;
         elsif not Within_Limits (Entries, Limits) then
            Status := Insufficient_Memory;
            return;
         end if;
         if Limits.Max_Memory_Bytes /= Interfaces.Unsigned_64'Last then
            declare
               subtype U64 is Interfaces.Unsigned_64;
               Room : U64 := Limits.Max_Memory_Bytes;
               Peak : U64 := 0;
            begin
               for E of Entries loop
                  declare
                     Cost : constant U64 := 512 + 2 * U64 (US.Length (E.Name) + US.Length (E.Metadata));
                     Scratch : constant U64 :=
                       (case E.Compression is
                           when 98 => 257 * 1_048_576,
                           when 20 | 93 => 35 * 1_048_576,
                           when 12 => 5 * 1_048_576,
                           when others => 2 * 1_048_576);
                  begin
                     if Cost > Room or else E.Uncompressed_Size > U64 (Natural'Last)
                       or else E.Compressed_Size > U64 (Natural'Last)
                     then
                        Status := Insufficient_Memory;
                        return;
                     end if;
                     Room := Room - Cost;
                     if Is_Seven_Zip then
                        if E.Uncompressed_Size > Room / 6 then
                           Status := Insufficient_Memory;
                           return;
                        end if;
                        Room := Room - 6 * E.Uncompressed_Size;
                     end if;
                     Peak := U64'Max (Peak, Scratch + 4 * (E.Compressed_Size + E.Uncompressed_Size));
                  end;
               end loop;
               if Peak > Room then
                  Status := Insufficient_Memory;
                  return;
               end if;
            end;
         end if;
         if not Valid_Paths (Entries, Safe_Entry_Name) then
            Status := Unsupported_Method;
            return;
         end if;

         for E of Entries loop
            if Cancel.all then
               Status := Cancelled;
               return;
            end if;

            declare
               Name : constant String := US.To_String (E.Name);
               --  The path it goes to; the member is read by its name.
               Path : constant String := Zlib.Entry_Path_Name (Name);
               Rel : String renames Path
                    (Path'First .. Path'Last - Boolean'Pos (Path'Length > 0 and then Path (Path'Last) = '/'));
            begin
               declare
                  Target : constant String := Joined (Destination_Dir, Rel);
                  Folder : constant Boolean := E.Is_Directory or else Path (Path'Last) = '/';
               begin
                  if not Archive_Metadata.Safe_Path (Destination_Dir, Rel)
                    or else (Folder and then Archive_Metadata.Is_Link (E.Metadata))
                  then
                     Status := Unsupported_Method;
                     return;
                  end if;
                  --  A folder that cannot be made is an output failure.
                  begin
                     Zlib.Native_Files.Create_Extraction_Path
                       (if Folder then Target else Zlib.Native_Files.Containing_Directory (Target));
                  exception
                     when Storage_Error =>
                        raise;
                     when others =>
                        Status := Output_File_Error;
                        return;
                  end;

                  if Folder then
                     if US.Length (E.Metadata) > 0 then
                        Pending.Include (Rel, E.Metadata);
                     end if;
                  else
                     declare
                        Extract_Status : Status_Code := Ok;
                        Published : Boolean := False;
                        Data           : constant Byte_Array :=
                          (if Is_Seven_Zip
                           then Extract_Seven_Zip
                             (Archive_Image, Name, Password, Target, E.Uncompressed_Size, Published, Extract_Status)
                           else Extract_ZIP (Archive_Image, Name, Extract_Status));
                        Write_Status   : Status_Code := Ok;
                     begin
                        if Extract_Status /= Ok then
                           Status := Extract_Status;
                           return;
                        end if;

                        if not Published then
                           if Interfaces.Unsigned_64 (Data'Length) /= E.Uncompressed_Size then
                              Status := Invalid_Header;
                              return;
                           end if;
                           if Archive_Metadata.Is_Link (E.Metadata) then
                              Archive_Metadata.Write_Link (Target, Rel, Data, Write_Status);
                           else
                              Write_File (Target, Data, Write_Status);
                           end if;
                           if Write_Status /= Ok then
                              Status := Write_Status;
                              return;
                           end if;
                        end if;
                        Archive_Metadata.Apply (Target, E.Metadata);
                     end;
                  end if;
               end;
            end;
         end loop;

         --  Removing a cached folder changes its parent directory's mtime.
         Release_Cache.all;
         Archive_Metadata.Finish (Destination_Dir, Pending);
         Status := Ok;
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_To_Directory;

end Zlib.Archive_Directory_Extraction;
