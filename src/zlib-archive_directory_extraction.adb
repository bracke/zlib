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

   function Valid_Paths
     (Entries : Archive_Entry_Array;
      Safe_Entry_Name : not null access function (Name : String) return Boolean) return Boolean is
   begin
      for E of Entries loop
         declare
            Path : constant String := Zlib.Entry_Path_Name (US.To_String (E.Name));
            Rel : String renames Path
              (Path'First .. Path'Last - Boolean'Pos (Path'Length > 0 and then Path (Path'Last) = '/'));
         begin
            if Rel'Length = 0 or else not Safe_Entry_Name (Rel) then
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
         Status        : out Status_Code) return Byte_Array;
      Extract_ZIP       : not null access function
        (Archive_Image : Byte_Array;
         Entry_Name    : String;
         Status        : out Status_Code) return Byte_Array;
      Safe_Entry_Name   : not null access function
        (Entry_Name : String) return Boolean;
      Write_File        : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Cancel            : not null access function return Boolean;
      Status            : out Status_Code)
   is
      List_Status : Status_Code := Ok;
   begin
      Status := Unsupported_Method;

      --  Listing runs inside the handled statements for the same reason as in
      --  Extract_File_To_Directory: an exception in a declarative part escapes
      --  past this subprogram's handler with Status left unset.
      declare
         Entries : constant Archive_Entry_Array :=
           (if Is_Seven_Zip
            then List_Seven_Zip (Archive_Image, Password, List_Status)
            else List_ZIP (Archive_Image, List_Status));
      begin
         if List_Status /= Ok then
            Status := List_Status;
            return;
         elsif not Valid_Paths (Entries, Safe_Entry_Name) then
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
                  --  A folder that cannot be made is an output failure.
                  begin
                     Zlib.Native_Files.Create_Path
                       (if Folder then Target else Zlib.Native_Files.Containing_Directory (Target));
                  exception
                     when Storage_Error =>
                        raise;
                     when others =>
                        Status := Output_File_Error;
                        return;
                  end;

                  if not Folder then
                     declare
                        Extract_Status : Status_Code := Ok;
                        Data           : constant Byte_Array :=
                          (if Is_Seven_Zip
                           then Extract_Seven_Zip
                             (Archive_Image, Name, Password, Extract_Status)
                           else Extract_ZIP (Archive_Image, Name, Extract_Status));
                        Write_Status   : Status_Code := Ok;
                     begin
                        if Extract_Status /= Ok then
                           Status := Extract_Status;
                           return;
                        end if;

                        Write_File (Target, Data, Write_Status);
                        if Write_Status /= Ok then
                           Status := Write_Status;
                           return;
                        end if;
                     end;
                  end if;
               end;
            end;
         end loop;

         Status := Ok;
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_To_Directory;

end Zlib.Archive_Directory_Extraction;
