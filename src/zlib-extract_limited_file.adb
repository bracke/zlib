separate (Zlib)
procedure Extract_Limited_File
  (Archive_Path, Destination_Dir, Password : String; Limits : Archive_Limits;
   Cancel : not null access function return Boolean; Status : out Status_Code)
is
   Handled : Boolean := False;
   procedure Extract_Image
     (Image : Byte_Array; Destination, Key : String;
      Stop : not null access function return Boolean; Result : out Status_Code) is
   begin
      if Interfaces.Unsigned_64 (Image'Length) > Limits.Max_Input_Bytes then
         Result := Insufficient_Memory;
         return;
      end if;
      Extract_Limited_Image (Image, Destination, Key, Limits, Stop, Result);
   end Extract_Image;
begin
   if Destination_Dir'Length = 0 then
      Status := Output_File_Error;
      return;
   end if;

   --  Prefer the seek-based ZIP reader: it streams each member from the
   --  archive file straight to its output file, so a large archive no
   --  longer has to fit in memory. Encrypted members use the image bridge.
   --  The streaming reader decrypts through the same bridge, so a password
   --  no longer forces the whole image.
   begin
      Zlib.ZIP_Streaming_Extraction.Extract_To_Directory
        (Archive_Path    => Archive_Path,
         Destination_Dir => Destination_Dir,
         Safe_Entry_Name => Safe_Entry_Path'Access,
         Password        => Password,
         Cancel          => Cancel,
         Limits          => Limits,
         Handled         => Handled,
         Status          => Status);
      if Handled then
         return;
      end if;
   end;

   --  A native 7z is catalogued from its header and then taken one member
   --  at a time, so the archive is never read whole. Each member still
   --  costs its folder, which is the format's own bound.
   declare
      List_Handled : Boolean := False;
      List_Status  : Status_Code := Ok;
      Entries      : constant Archive_Entry_Array :=
        List_Seven_Zip_File_Entries
          (Archive_Path, Password, List_Handled, List_Status);
      Pending : Archive_Metadata.Directories.Map;
      All_Handled  : Boolean := True;
      Cache : aliased Folder_Cache (Cancel);
   begin
      if List_Status = Insufficient_Memory then
         Status := List_Status;
         return;
      elsif List_Handled and then List_Status = Ok then
         if not Archive_Directory_Extraction.Within_Limits (Entries, Limits) then
            Status := Insufficient_Memory;
            return;
         end if;
         if not Archive_Directory_Extraction.Valid_Paths (Entries, Safe_Entry_Path'Access) then
            Status := Unsupported_Method;
            return;
         end if;
         Cache.Room := Limits.Max_Memory_Bytes;
         Cache.Temporary := Limits.Max_Temporary_Bytes;
         if Cache.Room /= Interfaces.Unsigned_64'Last then
            for E of Entries loop
               Cache.Room := Cache.Room - 512 - 2 *
                 (Interfaces.Unsigned_64 (US.Length (E.Name)) + Interfaces.Unsigned_64 (US.Length (E.Metadata)));
            end loop;
         end if;
         for E of Entries loop
            if Cancel.all then
               Status := Cancelled;
               return;
            end if;

            declare
               Name : constant String :=
                 Ada.Strings.Unbounded.To_String (E.Name);
               --  The path it goes to; the member is read by its name.
               Path : constant String := Entry_Path_Name (Name);
               Rel : String renames Path
                 (Path'First .. Path'Last - Boolean'Pos (Path'Length > 0 and then Path (Path'Last) = '/'));
            begin
               declare
                  Target : constant String :=
                    Archive_Directory_Extraction.Joined (Destination_Dir, Rel);
                  Folder : constant Boolean :=
                    E.Is_Directory or else Path (Path'Last) = '/';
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
                       (if Folder then Target
                        else Zlib.Native_Files.Containing_Directory (Target));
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
                     Cache.Target := US.To_Unbounded_String (Target);
                     Cache.Relative := US.To_Unbounded_String (Rel);
                     Cache.Published := False;
                     Cache.Expected := E.Uncompressed_Size;
                     declare
                        Entry_Handled : Boolean := False;
                        Entry_Kind    : Seven_Zip_Entry_Kind :=
                          Seven_Zip_File_Entry;
                        Entry_Meta    : Seven_Zip_Entry_Metadata;
                        Payload       : constant Byte_Array :=
                          Extract_Seven_Zip_File_Entry
                            (Archive_Path, Name, Password, Entry_Handled,
                             Status, Entry_Kind, Entry_Meta, Cache'Access);
                        Write_Status  : Status_Code := Ok;
                     begin
                        --  Declining is a property of the archive, not
                        --  of one member, so the whole extraction goes
                        --  back to the image path.
                        if not Entry_Handled then
                           All_Handled := False;
                           exit;
                        end if;

                        if Status /= Ok then
                           return;
                        end if;

                        if not Cache.Published and then Interfaces.Unsigned_64 (Payload'Length) /=
                          E.Uncompressed_Size
                        then
                           Status := Invalid_Header;
                           return;
                        end if;
                        if not Cache.Published then
                           if Archive_Metadata.Is_Link (E.Metadata) then
                              Archive_Metadata.Write_Link (Target, Rel, Payload, Write_Status);
                           else
                              Write_Extracted (Target, Payload, Write_Status);
                           end if;
                        end if;
                        if Write_Status /= Ok then
                           Status := Write_Status;
                           return;
                        end if;
                        Archive_Metadata.Apply (Target, E.Metadata);
                     end;
                  end if;
               end;
            end;
         end loop;

         if All_Handled then
            Staged_Output.Discard (Cache.Spool);
            Archive_Metadata.Finish (Destination_Dir, Pending);
            Status := Ok;
            return;
         end if;
      end if;
   end;

   Zlib.Archive_Directory_Extraction.Extract_File_To_Directory
     (Archive_Path, Destination_Dir, Password, Read_File'Access,
      Extract_Image'Access, Cancel, Status);
exception
   when Storage_Error =>
      Status := Insufficient_Memory;
   when others =>
      Status := Unsupported_Method;
end Extract_Limited_File;
