with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.IO_Exceptions;
with Ada.Strings.Fixed;
with GNAT.OS_Lib;
with Interfaces.C;
with System;
with Zlib_Config;
with Zlib.Native_Files;
with Zlib.Heap_Bytes;

package body Zlib.Archive_Unix is
   use type Interfaces.C.int;
   use type Native_Files.File_Kind;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   subtype U32 is Interfaces.Unsigned_32;
   subtype U64 is Interfaces.Unsigned_64;
   subtype Int is Interfaces.C.int;
   subtype Size is Interfaces.C.size_t;
   subtype Count is Interfaces.C.ptrdiff_t;
   Linux : constant Boolean := Zlib_Config.Alire_Host_OS = "linux";
   function Supported return Boolean is (Linux);
   Hex : constant String := "0123456789abcdef";
   Max_Size : constant := 65_400;

   function Allowed (Key : String) return Boolean is
     (Key in "system.posix_acl_access" | "system.posix_acl_default"
      or else (Key'Length > 5 and then Key (Key'First .. Key'First + 4) = "user."
               and then (for all C of Key => C /= ASCII.NUL)));

   function LE (Value : U64; Width : Positive) return String is
      V : U64 := Value;
   begin
      return Result : String (1 .. Width) do
         for C of Result loop
            C := Character'Val (V mod 256);
            V := V / 256;
         end loop;
      end return;
   end LE;

   function Number (Data : String; First, Width : Positive) return U32 is
      Value : U32 := 0;
   begin
      for I in reverse First .. First + Width - 1 loop
         Value := Value * 256 + Character'Pos (Data (I));
      end loop;
      return Value;
   end Number;

   procedure Append (Fields : in out US.Unbounded_String; Data : Byte_Array) is
      procedure Add (Text : String) is
      begin
         if US.Length (Fields) /= 0 then
            US.Append (Fields, ";");
         end if;
         US.Append (Fields, Text);
      end Add;
   begin
      if Data'Length not in 28 .. Max_Size then
         return;
      end if;
      declare
         Raw : String (1 .. Data'Length) with Import, Address => Data (Data'First)'Address;
      begin
         if Raw (1 .. 4) /= Magic then
            return;
         end if;
         Add ("uid=" & Ada.Strings.Fixed.Trim (Number (Raw, 5, 4)'Image, Ada.Strings.Left));
         Add ("gid=" & Ada.Strings.Fixed.Trim (Number (Raw, 9, 4)'Image, Ada.Strings.Left));
         Add ("posix=");
         for B of Data loop
            US.Append (Fields, Hex (1 + Natural (B) / 16));
            US.Append (Fields, Hex (1 + Natural (B) mod 16));
         end loop;
      end;
   end Append;

   function Capture (Path : String) return String is
   begin
      if not Linux then
         raise Ada.IO_Exceptions.Use_Error;
      end if;
      declare
         function Statx (FD : Int; Path : System.Address; Flags : Int; Mask : U32; Info : System.Address)
                         return Int with Import, Convention => C, External_Name => "statx";
         function List (Path, Buffer : System.Address; Capacity : Size) return Count
           with Import, Convention => C, External_Name => "llistxattr";
         function Get (Path, Key, Buffer : System.Address; Capacity : Size) return Count
           with Import, Convention => C, External_Name => "lgetxattr";
         Name : constant String := Path & ASCII.NUL;
         Stat : Byte_Array (0 .. 255) with Alignment => 8;
         Links : U32 with Import, Address => Stat (16)'Address;
         UID : U32 with Import, Address => Stat (20)'Address;
         GID : U32 with Import, Address => Stat (24)'Address;
         Inode : U64 with Import, Address => Stat (32)'Address;
         Major : U32 with Import, Address => Stat (136)'Address;
         Minor : U32 with Import, Address => Stat (140)'Address;
         Result : US.Unbounded_String;
         Keys, Value : Heap_Bytes.Holder;
         Last : Integer;
         Start : Positive := 1;
      begin
         if Statx (-100, Name'Address, 16#100#, 16#7FF#, Stat'Address) /= 0 then
            raise Ada.IO_Exceptions.Use_Error;
         end if;
         US.Append (Result, Magic & LE (U64 (UID), 4) & LE (U64 (GID), 4));
         if Links > 1 and then not Native_Files.Is_Link (Path)
           and then Native_Files.Kind (Path) /= Native_Files.Directory
         then
            US.Append (Result, LE (U64 (Major), 4) & LE (U64 (Minor), 4) & LE (Inode, 8));
         else
            US.Append (Result, LE (0, 16));
         end if;
         Heap_Bytes.Allocate (Keys, 65_536);
         Last := Integer (List (Name'Address, Keys.Data.all'Address, 65_536));
         if Last < 0 then
            raise Ada.IO_Exceptions.Use_Error;
         end if;
         for I in 1 .. Last loop
            if Keys.Data (I) = 0 then
               declare
                  Key : String (1 .. I - Start) with Import, Address => Keys.Data (Start)'Address;
               begin
                  if Allowed (Key) then
                     Heap_Bytes.Allocate (Value, 65_536);
                     declare
                        N : constant Integer := Integer
                          (Get (Name'Address, Keys.Data (Start)'Address, Value.Data.all'Address, 65_536));
                     begin
                        if N < 0 then
                           raise Ada.IO_Exceptions.Use_Error;
                        elsif US.Length (Result) + 4 + Key'Length + N > Max_Size then
                           raise Storage_Error;
                        end if;
                        US.Append (Result, LE (Key'Length, 2) & LE (U64 (N), 2) & Key);
                        declare
                           Bytes : String (1 .. N) with Import, Address => Value.Data.all'Address;
                        begin
                           US.Append (Result, Bytes);
                        end;
                     end;
                  end if;
               end;
               Start := I + 1;
            end if;
         end loop;
         return US.To_String (Result);
      end;
   end Capture;

   function Decode (Fields : String) return String is
      Index : constant Natural := Ada.Strings.Fixed.Index (Fields, "posix=");
      Start : constant Positive := Index + 6;
      Stop : Natural;
      function Nibble (C : Character) return Natural is
         (Ada.Strings.Fixed.Index (Hex, [1 => C]) - 1);
   begin
      if Index = 0 then
         return "";
      end if;
      Stop := Ada.Strings.Fixed.Index (Fields (Start .. Fields'Last), ";");
      if Stop = 0 then
         Stop := Fields'Last + 1;
      end if;
      if (Stop - Start) mod 2 /= 0 or else Stop - Start not in 56 .. Max_Size * 2 then
         raise Constraint_Error;
      end if;
      return Raw : String (1 .. (Stop - Start) / 2) do
         for I in Raw'Range loop
            Raw (I) := Character'Val (16 * Nibble (Fields (Start + 2 * I - 2)) + Nibble (Fields (Start + 2 * I - 1)));
         end loop;
         if Raw (1 .. 4) /= Magic then
            raise Constraint_Error;
         end if;
      end return;
   end Decode;

   procedure Restore (Root : String; Entries : Archive_Entry_Array; Status : out Status_Code) is
   begin
      Status := Unsupported_Method;
      if Linux and then Root /= "" then
         declare
            package Groups is new Ada.Containers.Indefinite_Ordered_Maps (String, String);
            Seen : Groups.Map;
            function Open (Name : System.Address; Flags : Int) return Int
              with Import, Convention => C, External_Name => "open";
            function Read (FD : Int; Buffer : System.Address; Capacity : Size) return Count
              with Import, Convention => C, External_Name => "read";
            function Link_At (From : Int; Source : System.Address; Into : Int; Target : System.Address; Flags : Int)
                              return Int with Import, Convention => C, External_Name => "linkat";
            function Owner (Name : System.Address; UID, GID : U32) return Int
              with Import, Convention => C, External_Name => "lchown";
            function Set (Name, Key, Value : System.Address; Length : Size; Flags : Int) return Int
              with Import, Convention => C, External_Name => "lsetxattr";

            procedure Relink (Source, Target : String) is
               Guard : Native_Files.Directory_Guard;
               A, B : Int := -1;
               procedure Close is
               begin
                  if A >= 0 then
                     GNAT.OS_Lib.Close (GNAT.OS_Lib.File_Descriptor (A));
                  end if;
                  if B >= 0 then
                     GNAT.OS_Lib.Close (GNAT.OS_Lib.File_Descriptor (B));
                  end if;
               end Close;
            begin
               Native_Files.Pin (Guard, Native_Files.Containing_Directory (Source));
               declare
                  Old : constant String := Native_Files.Child (Guard, Native_Files.Simple_Name (Source)) & ASCII.NUL;
                  New_Name : constant String := Target & ASCII.NUL;
                  Left, Right : Byte_Array (1 .. 4_096);
               begin
                  A := Open (Old'Address, 16#A_0800#);
                  B := Open (New_Name'Address, 16#A_0800#);
                  if A < 0 or else B < 0 then
                     raise Ada.IO_Exceptions.Use_Error;
                  end if;
                  --  A repeated group must never replace a different payload.
                  loop
                     declare
                        N : constant Integer := Integer (Read (A, Left'Address, Left'Length));
                        M : constant Integer := Integer (Read (B, Right'Address, Right'Length));
                     begin
                        if N < 0 or else N /= M or else Left (1 .. N) /= Right (1 .. M) then
                           raise Constraint_Error;
                        end if;
                        exit when N = 0;
                     end;
                  end loop;
                  declare
                     Image : constant String := A'Image;
                     File : constant String := "/proc/self/fd/" & Image (2 .. Image'Last) & ASCII.NUL;
                     Parent : constant String := Native_Files.Containing_Directory (Target);
                     Done : Boolean := False;
                  begin
                     for I in 1 .. 64 loop
                        declare
                           Temp : constant String := Parent & "/.zlib-hardlink" & I'Image;
                           C_Temp : constant String := Temp & ASCII.NUL;
                        begin
                           if Link_At (-100, File'Address, -100, C_Temp'Address, 16#400#) = 0 then
                              begin
                                 Native_Files.Replace (Temp, Target);
                                 if Native_Files.Exists (Temp) then
                                    Native_Files.Delete_File (Temp);
                                 end if;
                              exception
                                 when others =>
                                    Native_Files.Delete_File (Temp);
                                    raise;
                              end;
                              Done := True;
                              exit;
                           end if;
                        end;
                     end loop;
                     if not Done then
                        raise Ada.IO_Exceptions.Use_Error;
                     end if;
                  end;
               end;
               Close;
            exception
               when others =>
                  Close;
                  raise;
            end Relink;

            procedure Apply (Item : Archive_Entry; Raw : String) is
               Path : constant String := Entry_Path_Name (US.To_String (Item.Name));
               Rel : constant String := Path (Path'First .. Path'Last -
                 Boolean'Pos (Path'Length > 0 and then Path (Path'Last) = '/'));
               Target : constant String := Root & "/" & Rel;
               Key : constant String := Raw (Raw'First + 12 .. Raw'First + 27);
               Guard : Native_Files.Directory_Guard;
               P : Positive := Raw'First + 28;
            begin
               if not Safe_Entry_Path (Rel) then
                  raise Constraint_Error;
               end if;
               Native_Files.Pin (Guard, Native_Files.Containing_Directory (Target));
               declare
                  Dest : constant String := Native_Files.Child (Guard, Native_Files.Simple_Name (Target));
                  Name : constant String := Dest & ASCII.NUL;
                  Link : constant Boolean := US.Index (Item.Metadata, "link=1") /= 0;
               begin
                  if Native_Files.Is_Link (Dest) /= Link
                    or else (not Link and then Native_Files.Kind (Dest) /=
                             (if Item.Is_Directory then Native_Files.Directory else Native_Files.Ordinary_File))
                  then
                     raise Constraint_Error;
                  end if;
                  if Key /= LE (0, 16) then
                     if Link or else Item.Is_Directory then
                        raise Constraint_Error;
                     elsif Seen.Contains (Key) then
                        Relink (Seen.Element (Key), Dest);
                        return;
                     end if;
                     Seen.Insert (Key, Target);
                  end if;
                  declare
                     Original : Seven_Zip_Entry_Metadata;
                     Mode : Natural := 0;
                     Changed : Boolean := False;
                     procedure Reset_Mode is
                     begin
                        if Changed then
                           Native_Files.Set_Permissions (Guard, Dest, Mode);
                        end if;
                     end Reset_Mode;
                  begin
                     if not Link and then P <= Raw'Last then
                        Native_Files.Source_Attributes (Dest, Original);
                        Mode := Natural (Interfaces.Shift_Right (Original.Windows_Attributes, 16) and 8#777#);
                        if Mode / 128 mod 2 = 0 then
                           Native_Files.Set_Permissions (Guard, Dest, Mode + 128);
                           Changed := True;
                        end if;
                     end if;
                     while P <= Raw'Last loop
                        declare
                           K : constant Natural := Natural (Number (Raw, P, 2));
                           V : constant Natural := Natural (Number (Raw, P + 2, 2));
                           Field : constant String := Raw (P + 4 .. P + 3 + K);
                           C_Field : constant String := Field & ASCII.NUL;
                           Value : constant String := Raw (P + 4 + K .. P + 3 + K + V);
                        begin
                           if not Allowed (Field) then
                              raise Constraint_Error;
                           end if;
                           if Set (Name'Address, C_Field'Address, Value'Address, Size (V), 0) /= 0 then
                              raise Ada.IO_Exceptions.Use_Error;
                           end if;
                           P := P + 4 + K + V;
                        end;
                     end loop;
                     Reset_Mode;
                  exception
                     when others =>
                        Reset_Mode;
                        raise;
                  end;
                  if Owner (Name'Address, Number (Raw, Raw'First + 4, 4),
                            Number (Raw, Raw'First + 8, 4)) /= 0
                  then
                     raise Ada.IO_Exceptions.Use_Error;
                  end if;
               end;
            end Apply;
         begin
            for Directories in Boolean loop
               for Item of Entries loop
                  if Item.Is_Directory = Directories then
                     declare
                        Raw : constant String := Decode (US.To_String (Item.Metadata));
                     begin
                        if Raw /= "" then
                           Apply (Item, Raw);
                        end if;
                     end;
                  end if;
               end loop;
            end loop;
         end;
         Status := Ok;
      end if;
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when Constraint_Error => Status := Invalid_Header;
      when others => Status := Output_File_Error;
   end Restore;
end Zlib.Archive_Unix;
