with Ada.Characters.Handling;

separate (Zlib)
function Discover_Archive_Volumes
     (First_Path : String; Status : out Status_Code; Max_Volumes : Positive := 65_536) return Text_Array
is
   use type Native_Files.File_Kind;
   package Lists is new Ada.Containers.Vectors (Positive, US.Unbounded_String, US."=");
   Paths : Lists.Vector;
   Name : constant String (1 .. First_Path'Length) := First_Path;
   Lower : constant String := Ada.Characters.Handling.To_Lower (Name);
   N : constant Natural := Name'Last;
   Stem : constant Natural := Natural'Max (0, N - 4);
   Ext : constant String := Lower (Stem + 1 .. N);
   Last : constant Natural := (if Ext in ".rar" | ".cab" then Stem else N);
   First : Positive := Last + 1;

   function Exists (Path : String) return Boolean is
     (Native_Files.Kind (Path) = Native_Files.Ordinary_File);

   procedure Add (Path : String) is
   begin
      if Paths.Last_Index = Max_Volumes then
         raise Storage_Error;
      end if;
      Paths.Append (US.To_Unbounded_String (Path));
   end Add;

   procedure Numbered (Prefix, Suffix : String; Start, Width : Natural) is
   begin
      for I in Start .. Natural'Last loop
         declare
            Image : constant String := I'Image;
            Pad : constant String (1 .. Width - Image'Length + 1) := [others => '0'];
            Path : constant String := Prefix & Pad & Image (2 .. Image'Last) & Suffix;
         begin
            exit when not Exists (Path);
            Add (Path);
         end;
      end loop;
   end Numbered;
   --  Cabinet numbers are independent of their names. Only examine real
   --  sibling directory entries, never a path embedded in the archive.
   procedure Cabinets is
      Directory : constant String := Native_Files.Containing_Directory (Name);
      Prefix : constant String := Name (1 .. N - Native_Files.Simple_Name (Name)'Length);
      Header : Byte_Array (0 .. 35);
      Id : Interfaces.Unsigned_16;
      Final : Natural := 0;
      function Probe (Path : String) return Boolean is
         File : SIO.File_Type;
         Good : Boolean;
      begin
         Native_Files.Open (File, SIO.In_File, Path, Form => "shared=no");
         ZIP_End_Records.Read_At (File, 0, Header, Good);
         SIO.Close (File);
         return Good and then ZIP_End_Records.U32_At (Header, 0) = 16#4643_534D#;
      exception
         when SIO.Name_Error | SIO.Use_Error | SIO.Device_Error | SIO.End_Error =>
            if SIO.Is_Open (File) then
               SIO.Close (File);
            end if;
            return False;
      end Probe;
   begin
      if not Probe (Name) or else ZIP_End_Records.U16_At (Header, 34) /= 0 then
         raise Constraint_Error;
      end if;
      Add (Name);
      if (Header (30) and 2) = 0 then
         return;
      end if;
      Id := ZIP_End_Records.U16_At (Header, 32);
      for Item of Native_Files.List_Directory (Directory) loop
         declare
            Leaf : constant String := US.To_String (Item.Name);
            Path : constant String := Prefix & Leaf;
         begin
            if Item.Kind = Native_Files.Ordinary_File and then Path /= Name and then Leaf'Length >= 4
              and then Ada.Characters.Handling.To_Lower (Leaf (Leaf'Last - 3 .. Leaf'Last)) = ".cab"
              and then Probe (Path) and then ZIP_End_Records.U16_At (Header, 32) = Id
              and then (Header (30) and 1) /= 0
            then
               declare
                  Index : constant Positive := 1 + Natural (ZIP_End_Records.U16_At (Header, 34));
               begin
                  if Index > Max_Volumes then
                     raise Storage_Error;
                  end if;
                  while Paths.Last_Index < Index loop
                     Paths.Append (US.Null_Unbounded_String);
                  end loop;
                  if US.Length (Paths (Index)) /= 0 then
                     raise Constraint_Error;
                  end if;
                  Paths.Replace_Element (Index, US.To_Unbounded_String (Path));
                  if (Header (30) and 2) = 0 then
                     if Final /= 0 then
                        raise Constraint_Error;
                     end if;
                     Final := Index;
                  end if;
               end;
            end if;
         end;
      end loop;
      if Final /= Paths.Last_Index or else (for some Path of Paths => US.Length (Path) = 0) then
         raise Constraint_Error;
      end if;
   end Cabinets;

begin
   Status := Input_File_Error;
   if not Exists (Name) then
      return [];
   end if;
   while First > 1 and then Name (First - 1) in '0' .. '9' loop
      First := First - 1;
   end loop;
   if Ext = ".cab" then
      Cabinets;
   elsif Ext in ".zip" | ".z01" then
      declare
         Base : constant String := Name (1 .. Stem);
         Upper : constant Boolean := Name (Stem + 2) = 'Z';
         Final : constant String := (if Ext = ".zip" then Name else Base & (if Upper then ".ZIP" else ".zip"));
      begin
         Numbered (Base & (if Upper then ".Z" else ".z"), "", 1, 2);
         if not Exists (Final) then
            return [];
         end if;
         Add (Final);
      end;
   elsif Ext = ".rar" and then (First < 6 or else Lower (First - 5 .. First - 1) /= ".part"
                                or else First > Last)
   then
      Add (Name);
      Letters : for Letter in Character range 'r' .. 'z' loop
         for I in 0 .. 99 loop
            declare
               Path : constant String := Name (1 .. Stem) & "."
                 & (if Name (Stem + 2) = 'R' then Ada.Characters.Handling.To_Upper (Letter) else Letter)
                 & Character'Val (48 + I / 10) & Character'Val (48 + I mod 10);
            begin
               exit Letters when not Exists (Path);
               Add (Path);
            end;
         end loop;
      end loop Letters;
      if Paths.Last_Index = 1 and then First <= Last then
         Paths.Clear;
         Numbered (Name (1 .. First - 1), Name (Last + 1 .. N), Natural'Value (Name (First .. Last)), Last - First + 1);
      end if;
   elsif First <= Last then
      Numbered (Name (1 .. First - 1), Name (Last + 1 .. N), Natural'Value (Name (First .. Last)), Last - First + 1);
   else
      Add (Name);
   end if;
   Status := Ok;
   return Result : Text_Array (1 .. Paths.Last_Index) do
      for I in Result'Range loop
         Result (I) := Paths.Element (I);
      end loop;
   end return;
exception
   when Storage_Error => Status := Insufficient_Memory; return [];
   when others => Status := Input_File_Error; return [];
end Discover_Archive_Volumes;
