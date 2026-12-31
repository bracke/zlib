with Zlib.Archive_Unix;
with Ada.Calendar.Formatting;
with Ada.Strings.Fixed;
with Interfaces;
with Zlib.Native_Files;
with Zlib.ZIP_End_Records;

package body Zlib.Archive_Metadata is
   use type Ada.Calendar.Time;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   subtype U32 is Interfaces.Unsigned_32;
   subtype U64 is Interfaces.Unsigned_64;
   subtype Seconds is Long_Long_Integer;
   Ticks : constant U64 := 10_000_000;
   Epoch : constant Seconds := 11_644_473_600;

   procedure Add (Fields : in out US.Unbounded_String; Name : String; Value : Seconds) is
   begin
      if US.Length (Fields) > 0 then
         US.Append (Fields, ";");
      end if;
      US.Append (Fields, Name & "=" & Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Left));
   end Add;

   procedure Add_Time (Fields : in out US.Unbounded_String; Stamp : U64) is
   begin
      Add (Fields, "mtime", Seconds (Stamp / Ticks) - Epoch);
      if Stamp mod Ticks /= 0 then
         Add (Fields, "ticks", Seconds (Stamp mod Ticks));
      end if;
   end Add_Time;

   procedure Attributes (Fields : in out US.Unbounded_String; Value : U32; Unix : Boolean) is
      Mode : constant U32 := Interfaces.Shift_Right (Value, 16);
   begin
      --  Never turn a special member into an executable regular file.
      if Unix and then (Mode and 8#170000#) = 8#120000# then
         Add (Fields, "link", 1);
      elsif Unix and then Mode /= 0 and then (Mode and 8#170000#) in 0 | 8#040000# | 8#100000# then
         Add (Fields, "mode", Seconds (Mode and 8#777#));
      elsif (Value and 1) /= 0 then
         Add (Fields, "readonly", 1);
      end if;
   end Attributes;

   function Seven (Item : Seven_Zip_Entry_Metadata) return US.Unbounded_String is
      Fields : US.Unbounded_String;
   begin
      if Item.Has_Modification_Time then
         Add_Time (Fields, Item.Modification_Time);
      end if;
      if Item.Has_Windows_Attributes then
         Attributes (Fields, Item.Windows_Attributes, (Item.Windows_Attributes and 16#8000#) /= 0);
      end if;
      return Fields;
   end Seven;

   function ZIP (Central : Byte_Array; Pos : Natural) return US.Unbounded_String is
      function Short (P : Natural) return Natural is (Natural (ZIP_End_Records.U16_At (Central, P)));
      Fields : US.Unbounded_String;
      P : Natural := Pos + 46 + Short (Pos + 28);
      Stop : constant Natural := P + Short (Pos + 30);
      Priority : Natural := 0;
      Stamp : U64 := 0;
      Owner : Byte_Array (1 .. 28) := [1 => 65, 2 => 90, 3 => 80, 4 => 49, others => 0];
      Has_Owner : Boolean := False;

      procedure Unix_Time (Offset : Natural; Rank : Positive) is
         Raw : constant U32 := ZIP_End_Records.U32_At (Central, Offset);
         Value : constant Seconds := Seconds (Raw) - (if Raw >= 2 ** 31 then 2 ** 32 else 0);
      begin
         if Priority < Rank then
            Priority := Rank;
            Stamp := U64 (Value + Epoch) * Ticks;
         end if;
      end Unix_Time;

      procedure DOS_Time is
         Date : constant Natural := Short (Pos + 14);
         Time : constant Natural := Short (Pos + 12);
         Origin : constant Ada.Calendar.Time :=
           Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0);
      begin
         --  DOS dates are local wall time, with two-second resolution.
         if Date mod 32 > 0 and then Date / 32 mod 16 in 1 .. 12 and then Time / 2048 < 24
           and then Time / 32 mod 64 < 60 and then Time mod 32 < 30
         then
            Add (Fields, "mtime", Seconds
              (Ada.Calendar.Time_Of
                 (1980 + Date / 512, Date / 32 mod 16, Date mod 32,
                  Duration (3600 * (Time / 2048) + 60 * (Time / 32 mod 64) + 2 * (Time mod 32))) - Origin));
         end if;
      exception
         when Ada.Calendar.Time_Error | Constraint_Error => null;
      end DOS_Time;
   begin
      while Stop - P >= 4 loop
         declare
            Id : constant Natural := Short (P);
            Size : constant Natural := Short (P + 2);
         begin
            P := P + 4;
            exit when Size > Stop - P;
            if Id = Archive_Unix.ZIP_Tag and then US.Length (Fields) = 0 then
               Archive_Unix.Append (Fields, Central (P .. P + Size - 1));
            elsif Id = 16#7875# and then Size >= 5 and then Central (P) = 1 then
               --  Info-ZIP version 1 stores variable-width little-endian IDs.
               declare
                  U : constant Natural := Natural (Central (P + 1));
               begin
                  if U in 1 .. 4 and then U + 3 < Size and then Size - U - 3 in 1 .. 4
                    and then Natural (Central (P + 2 + U)) = Size - U - 3
                  then
                     Owner (5 .. 12) := [others => 0];
                     Owner (5 .. 4 + U) := Central (P + 2 .. P + 1 + U);
                     Owner (9 .. 8 + Size - U - 3) := Central (P + U + 3 .. P + Size - 1);
                     Has_Owner := True;
                  end if;
               end;
            elsif Id = 16#000A# and then Size >= 8 then
               declare
                  Q : Natural := P + 4;
                  Last : constant Natural := P + Size;
               begin
                  while Last - Q >= 4 loop
                     declare
                        Tag : constant Natural := Short (Q);
                        N : constant Natural := Short (Q + 2);
                     begin
                        Q := Q + 4;
                        exit when N > Last - Q;
                        if Tag = 1 and then N >= 8 then
                           Stamp := ZIP_End_Records.U64_At (Central, Q);
                           Priority := 3;
                           exit;
                        end if;
                        Q := Q + N;
                     end;
                  end loop;
               end;
            elsif Id = 16#5455# and then Size >= 5 and then Central (P) mod 2 = 1 then
               Unix_Time (P + 1, 2);
            elsif Id in 16#5855# | 16#000D# and then Size >= 8 then
               Unix_Time (P + 4, 1);
            end if;
            P := P + Size;
         end;
      end loop;
      if Has_Owner and then US.Length (Fields) = 0 then
         Archive_Unix.Append (Fields, Owner);
      end if;
      if Priority = 0 then
         DOS_Time;
      else
         Add_Time (Fields, Stamp);
      end if;
      Attributes (Fields, ZIP_End_Records.U32_At (Central, Pos + 38), Central (Pos + 5) in 3 | 19);
      return Fields;
   end ZIP;

   function Is_Link (Fields : US.Unbounded_String) return Boolean is
     (US.Index (Fields, "link=1") /= 0);

   function Safe_Path (Root, Relative : String) return Boolean is
      Start : Positive := Relative'First;
      Last : Natural := Root'Last;
   begin
      while Last > Root'First and then
        (Root (Last) = '/' or else (Root (Last) = '\' and then Native_Files.Colon_Is_Path_Syntax))
      loop
         Last := Last - 1;
      end loop;
      if Native_Files.Is_Link (Root (Root'First .. Last)) then
         return False;
      end if;
      for I in Relative'First .. Relative'Last + 1 loop
         if I > Relative'Last or else Relative (I) in '/' | '\' then
            if Relative (Start .. I - 1) = ".."
              or else (Native_Files.Colon_Is_Path_Syntax and then I > Start
                       and then Relative (I - 1) in ' ' | '.' and then Relative (Start .. I - 1) /= ".")
              or else Native_Files.Is_Link (Root & "/" & Relative (Relative'First .. I - 1))
            then
               return False;
            end if;
            Start := I + 1;
         end if;
      end loop;
      return True;
   end Safe_Path;

   --  Resolve each intermediate link against its own parent. A newly
   --  created link may point at a later member, so never allow parent
   --  steps following an unresolved filename.
   function Safe_Target (Root, Relative, Text : String) return Boolean is
      use US;
      Prefix, Rest : Unbounded_String;
      Steps : Natural := 0;
      procedure Expand (Target : String) is
         Start : Positive := Target'First;
         Suffix : Positive := Start;
         Descending : Boolean := False;
      begin
         if Target'Length not in 1 .. 4_096 or else Target (Start) = '/'
           or else (for some C of Target => C in ASCII.NUL | '\' | ':')
         then
            raise Constraint_Error;
         end if;
         for I in Target'First .. Target'Last + 1 loop
            if I > Target'Last or else Target (I) = '/' then
               if Target (Start .. I - 1) = ".." then
                  if Descending or else Length (Prefix) = 0 then
                     raise Constraint_Error;
                  end if;
                  Delete (Prefix, Length (Prefix), Length (Prefix));
                  Delete (Prefix, Index (Prefix, "/", Ada.Strings.Backward) + 1, Length (Prefix));
                  Suffix := I + 1;
               elsif I > Start and then Target (Start .. I - 1) /= "." then
                  Descending := True;
               end if;
               Start := I + 1;
            end if;
         end loop;
         if Suffix <= Target'Last then
            Rest := Target (Suffix .. Target'Last) & "/" & Rest;
         end if;
      end Expand;
   begin
      for I in reverse Relative'Range loop
         if Relative (I) = '/' then
            Prefix := To_Unbounded_String (Relative (Relative'First .. I));
            exit;
         end if;
      end loop;
      Expand (Text);
      while Length (Rest) > 0 loop
         declare
            Stop : constant Positive := Index (Rest, "/");
            Part : constant String := Slice (Rest, 1, Stop - 1);
            Name : constant String := To_String (Prefix) & Part;
            Path : constant String := Root & "/" & Name;
         begin
            Delete (Rest, 1, Stop);
            if Part = "" or else Part = "." then
               null;
            elsif Name = Relative or else Part = ".."
              or else (Native_Files.Colon_Is_Path_Syntax and then Part (Part'Last) in ' ' | '.')
            then
               return False;
            elsif Native_Files.Is_Link (Path) then
               Steps := Steps + 1;
               if Steps > 40 then
                  return False;
               end if;
               declare
                  Bytes : constant Byte_Array := Native_Files.Link_Data (Path);
                  Value : String (1 .. Bytes'Length) with Import, Address => Bytes (Bytes'First)'Address;
               begin
                  Expand (Value);
               end;
            else
               Append (Prefix, Part & "/");
            end if;
         end;
      end loop;
      return True;
   exception
      when Storage_Error => raise;
      when others => return False;
   end Safe_Target;

   procedure Write_Link (Path, Relative : String; Data : Byte_Array; Status : out Status_Code) is
      Guard : Native_Files.Directory_Guard;
   begin
      Status := Unsupported_Method;
      if Data'Length not in 1 .. 4_096 then
         return;
      end if;
      declare
         Target : String (1 .. Data'Length) with Import, Address => Data (Data'First)'Address;
         Root : constant String :=
           (if Relative = "" then Native_Files.Containing_Directory (Path)
            else Path (Path'First .. Path'Last - Relative'Length));
      begin
         if not Safe_Target (Root, (if Relative = "" then Native_Files.Simple_Name (Path) else Relative), Target)
         then
            return;
         end if;
         Native_Files.Pin (Guard, Native_Files.Containing_Directory (Path));
         Status := (if Native_Files.Create_Link (Guard, Path, Target)
                    then Ok else Output_File_Error);
      end;
   exception
      when Storage_Error => raise;
      when others => Status := Output_File_Error;
   end Write_Link;

   procedure Publish
     (Output : in out Staged_Output.Staged_File; Path, Relative : String;
      Link : Boolean; Size : Interfaces.Unsigned_64; Status : out Status_Code)
   is
      Data : Byte_Array (1 .. 4_096);
      Last : Natural := 0;
      procedure Append (Chunk : Byte_Array) is
      begin
         Data (Last + 1 .. Last + Chunk'Length) := Chunk;
         Last := Last + Chunk'Length;
      end Append;
   begin
      if not Link then
         Staged_Output.Commit (Output);
         Status := Ok;
      elsif Size not in 1 .. 4_096 then
         Staged_Output.Discard (Output);
         Status := Unsupported_Method;
      else
         Staged_Output.Read_Slice (Output, 0, Size, Append'Access);
         Staged_Output.Discard (Output);
         Write_Link (Path, Relative, Data (1 .. Last), Status);
      end if;
   end Publish;

   procedure Apply (Path : String; Fields : US.Unbounded_String) is
      Text : constant String := US.To_String (Fields);
      P : Positive := 1;
      Has_Time, Read_Only : Boolean := False;
      Time : Seconds := 0;
      Fraction : Natural := 0;
      Mode : Integer := -1;
   begin
      if Text = "" then
         return;
      end if;
      while P <= Text'Last loop
         declare
            Eq : constant Natural := Ada.Strings.Fixed.Index (Text (P .. Text'Last), "=");
            Next : constant Natural := Ada.Strings.Fixed.Index (Text (P .. Text'Last), ";");
            Last : constant Natural := (if Next = 0 then Text'Last else Next - 1);
            Key : String renames Text (P .. Eq - 1);
            Value : constant Seconds :=
              (if Key = "posix" then 0 else Seconds'Value (Text (Eq + 1 .. Last)));
         begin
            if Key = "mtime" then
               Has_Time := True;
               Time := Value;
            elsif Key = "ticks" then
               Fraction := Natural (Value);
            elsif Key = "mode" then
               Mode := Natural (Value);
            elsif Key = "readonly" then
               Read_Only := True;
            end if;
            P := Last + 2;
         end;
      end loop;
      declare
         Guard : Native_Files.Directory_Guard;
      begin
         Native_Files.Pin (Guard, Native_Files.Containing_Directory (Path));
         declare
            Name : constant String := Native_Files.Child (Guard, Native_Files.Simple_Name (Path));
         begin
            if Has_Time then
               Native_Files.Set_Modification_Time (Guard, Name, Time, Fraction);
            end if;
            if not Is_Link (Fields) and then not Native_Files.Is_Link (Name) then
               if Mode >= 0 then
                  Native_Files.Set_Permissions (Guard, Name, Mode);
               elsif Read_Only then
                  declare
                     Current : Seven_Zip_Entry_Metadata;
                  begin
                     Native_Files.Source_Attributes (Name, Current);
                     if (Current.Windows_Attributes and 16#8000#) /= 0 then
                        Native_Files.Set_Permissions
                          (Guard, Name, Natural (Interfaces.Shift_Right (Current.Windows_Attributes, 16) and 8#555#));
                     elsif Native_Files.Colon_Is_Path_Syntax then
                        Native_Files.Set_Read_Only (Name);
                     end if;
                  end;
               end if;
            end if;
         end;
      end;
   exception
      when Storage_Error => raise;
      when others => null; --  Ordinary file attributes are best effort.
   end Apply;

   procedure Finish (Root : String; Pending : Directories.Map) is
   begin
      for I in reverse Pending.Iterate loop
         if Safe_Path (Root, Directories.Key (I)) then
            Apply (Root & "/" & Directories.Key (I), Directories.Element (I));
         end if;
      end loop;
   end Finish;
end Zlib.Archive_Metadata;
