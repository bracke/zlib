with Zlib.Join_Strings;
with Ada.Characters.Handling;
with Zlib.Native_Files;

package body Zlib.Archive_Paths is
   function Matches_Kind (Name : String; Directory : Boolean) return Boolean is
     (Name'Length > 0 and then
        (Directory or else
           (Name (Name'Last) /= '/' and then
              (Name (Name'Last) /= '\' or else (for some C of Name => C = '/')))));

   function Register (Seen : in out Registry; Name : String; Directory : Boolean) return Boolean is
      Path : String := Entry_Path_Name (Name);
      Last : constant Natural := Path'Last - Boolean'Pos (Path'Length > 0 and then Path (Path'Last) = '/');
      Key : String renames Path (Path'First .. Last);
      Position : Paths.Cursor;
      Inserted : Boolean;
   begin
      if Key'Length = 0 or else not Matches_Kind (Name, Directory) then
         return False;
      end if;
      --  Fold only ASCII letters on Windows. The remaining bytes encode UTF-8.
      if Native_Files.Colon_Is_Path_Syntax then
         for C of Key loop
            if C in 'A' .. 'Z' then
               C := Ada.Characters.Handling.To_Lower (C);
            end if;
         end loop;
      end if;
      for I in Key'Range loop
         if Key (I) = '/' then
            Position := Seen.Items.Find (Key (Key'First .. I - 1));
            if Paths.Has_Element (Position) and then not Paths.Element (Position) then
               return False;
            end if;
         end if;
      end loop;
      if not Directory then
         declare
            Prefix : constant String := Join_Strings (Key, "/");
         begin
            Position := Seen.Items.Ceiling (Prefix);
            if Paths.Has_Element (Position) then
               declare
                  Child : constant String := Paths.Key (Position);
               begin
                  if Child'Length >= Prefix'Length
                    and then Child (Child'First .. Child'First + Prefix'Length - 1) = Prefix
                  then
                     return False;
                  end if;
               end;
            end if;
         end;
      end if;
      Seen.Items.Insert (Key, Directory, Position, Inserted);
      return Inserted;
   end Register;
end Zlib.Archive_Paths;
