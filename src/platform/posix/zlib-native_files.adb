with Ada.Streams.Stream_IO.C_Streams;
with Zlib_Config;
with Zlib.Join_Strings;
with Ada.IO_Exceptions;
with GNAT.OS_Lib;
with Interfaces.C;

--  POSIX hosts (Linux, macOS, the BSDs): the Ada and GNAT libraries reach the
--  system with the path as given. Native calls provide link and mode information.
package body Zlib.Native_Files is

   Linux : constant Boolean := Zlib_Config.Alire_Host_OS = "linux";
   Darwin : constant Boolean := Zlib_Config.Alire_Host_OS = "macos";
   AT_FDCWD : constant := (if Darwin then -2 else -100);
   AT_Symlink_Nofollow : constant := (if Linux then 16#100# elsif Darwin then 16#20# else 16#200#);
   --  O_CLOEXEC | O_NOFOLLOW. Add O_DIRECTORY for the component walk.
   No_Follow : constant := (if Linux then 16#A_0000# elsif Darwin then 16#100_0100# else 16#10_0100#);
   Directory_Flags : constant := No_Follow + (if Linux then 16#21_0000# elsif Darwin then 16#10_0000# else 16#2_0000#);
   function Open_At (FD : Interfaces.C.int; Name : System.Address; Flags : Interfaces.C.int)
                     return Interfaces.C.int with Import, Convention => C, External_Name => "openat";

   function Kind (Path : String) return File_Kind is
   begin
      if not Ada.Directories.Exists (Path) then
         return Missing;
      end if;
      case Ada.Directories.Kind (Path) is
         when Ada.Directories.Directory =>
            return Directory;
         when Ada.Directories.Ordinary_File =>
            return Ordinary_File;
         when Ada.Directories.Special_File =>
            return Special_File;
      end case;
   end Kind;

   function Size (Path : String) return File_Size is (Ada.Directories.Size (Path));

   function Modification_Time (Path : String) return Ada.Calendar.Time is
     (Ada.Directories.Modification_Time (Path));

   overriding procedure Finalize (Guard : in out Directory_Guard) is
   begin
      if Guard.FD >= 0 then
         GNAT.OS_Lib.Close (GNAT.OS_Lib.File_Descriptor (Guard.FD));
         Guard.FD := -1;
      end if;
   end Finalize;

   function Child (Guard : Directory_Guard; Name : String) return String is
     (Ada.Strings.Unbounded.To_String (Guard.Path) & "/" & Name);

   procedure Pin (Guard : in out Directory_Guard; Directory_Path : String; Create : Boolean := False) is
      use type Interfaces.C.int;
      function Make_At (FD : Interfaces.C.int; Name : System.Address; Mode : Interfaces.C.unsigned)
                        return Interfaces.C.int with Import, Convention => C, External_Name => "mkdirat";
      Start : Positive := Directory_Path'First;
      procedure Descend (Name : String) is
         C_Name : constant String := Name & ASCII.NUL;
         FD : constant Interfaces.C.int := (if Guard.FD < 0 then AT_FDCWD else Interfaces.C.int (Guard.FD));
         Next : Interfaces.C.int := Open_At (FD, C_Name'Address, Directory_Flags);
      begin
         if Next < 0 and then Create then
            if Make_At (FD, C_Name'Address, 8#777#) /= 0 then
               null; --  A concurrent creator may already have made the directory.
            end if;
            Next := Open_At (FD, C_Name'Address, Directory_Flags);
         end if;
         if Next < 0 then
            raise Ada.IO_Exceptions.Use_Error;
         end if;
         Finalize (Guard);
         Guard.FD := Integer (Next);
      end Descend;
   begin
      Finalize (Guard);
      Descend (if Directory_Path'Length > 0 and then Directory_Path (Start) = '/' then "/" else ".");
      for I in Directory_Path'First .. Directory_Path'Last + 1 loop
         if I > Directory_Path'Last or else Directory_Path (I) = '/' then
            if I > Start then
               if Darwin and then Start = Directory_Path'First + 1 and then Directory_Path (Directory_Path'First) = '/'
                 and then Directory_Path (Start .. I - 1) in "tmp" | "var" | "etc"
               then
                  Descend ("private");
               end if;
               Descend (Directory_Path (Start .. I - 1));
            end if;
            Start := I + 1;
         end if;
      end loop;
      declare
         Number : constant String := Guard.FD'Image;
      begin
         Guard.Path := Ada.Strings.Unbounded.To_Unbounded_String
           (if Linux then "/proc/self/fd/" & Number (2 .. Number'Last) else Directory_Path);
      end;
   end Pin;

   procedure Create_Extraction_Path (Directory_Path : String) is
      Guard : Directory_Guard;
   begin
      Pin (Guard, Directory_Path, True);
   end Create_Extraction_Path;

   function Same_File (Source : Ada.Streams.Stream_IO.File_Type; Path : String) return Boolean is
      use type Interfaces.C.int;
      package IO renames Ada.Streams.Stream_IO;
      FD : constant Interfaces.C.int := Interfaces.C.int (Interfaces.C_Streams.fileno (IO.C_Streams.C_Stream (Source)));
      Name : constant String := Join_Strings (Path, [ASCII.NUL]);
      A, B : Byte_Array (0 .. 511) with Alignment => 8;
   begin
      if not Exists (Path) then
         return False;
      elsif Linux then
         declare
            function Statx (Dir : Interfaces.C.int; File : System.Address; Flags : Interfaces.C.int;
                            Mask : Interfaces.Unsigned_32; Info : System.Address) return Interfaces.C.int
              with Import, Convention => C, External_Name => "statx";
            Empty : constant String := [1 => ASCII.NUL];
         begin
            --  AT_EMPTY_PATH queries the open descriptor. Compare inode and device major/minor.
            if Statx (FD, Empty'Address, 16#1000#, 16#100#, A'Address) /= 0
              or else Statx (AT_FDCWD, Name'Address, 0, 16#100#, B'Address) /= 0
            then
               raise Ada.IO_Exceptions.Use_Error;
            end if;
            return A (32 .. 39) = B (32 .. 39) and then A (136 .. 143) = B (136 .. 143);
         end;
      elsif Zlib_Config.Alire_Host_OS in "macos" | "freebsd" then
         declare
            Intel : constant Boolean := Zlib_Config.Alire_Host_Arch = "x86_64";
            function Fstat (File : Interfaces.C.int; Info : System.Address) return Interfaces.C.int
              with Import, Convention => C, External_Name => (if Darwin and Intel then "fstat$INODE64" else "fstat");
            function Stat (File, Info : System.Address) return Interfaces.C.int
              with Import, Convention => C, External_Name => (if Darwin and Intel then "stat$INODE64" else "stat");
            Last : constant Natural := (if Darwin then 3 else 7);
         begin
            if Fstat (FD, A'Address) /= 0 or else Stat (Name'Address, B'Address) /= 0 then
               raise Ada.IO_Exceptions.Use_Error;
            end if;
            return A (0 .. Last) = B (0 .. Last) and then A (8 .. 15) = B (8 .. 15);
         end;
      else
         return GNAT.OS_Lib.Normalize_Pathname (IO.Name (Source)) = GNAT.OS_Lib.Normalize_Pathname (Path);
      end if;
   end Same_File;

   function Is_Link (Path : String) return Boolean is (GNAT.OS_Lib.Is_Symbolic_Link (Path));

   function Link_Data (Path : String) return Byte_Array is
      function Readlink (Name, Buffer : System.Address; Size : Interfaces.C.size_t) return Interfaces.C.ptrdiff_t
        with Import, Convention => C, External_Name => "readlink";
      Name : constant String := Path & ASCII.NUL;
      Buffer : Byte_Array (1 .. 4_097);
      Count : constant Integer := Integer (Readlink (Name'Address, Buffer'Address, Buffer'Length));
   begin
      if Count not in 1 .. Buffer'Last - 1 then
         raise Ada.IO_Exceptions.Use_Error;
      end if;
      return Buffer (1 .. Count);
   end Link_Data;

   function Create_Link (Guard : Directory_Guard; Path, Target : String) return Boolean is
      use type Interfaces.C.int;
      function Symlink (Value : System.Address; FD : Interfaces.C.int; Name : System.Address) return Interfaces.C.int
        with Import, Convention => C, External_Name => "symlinkat";
      Value : constant String := Target & ASCII.NUL;
      Name : constant String := Simple_Name (Path) & ASCII.NUL;
   begin
      return Symlink (Value'Address, Interfaces.C.int (Guard.FD), Name'Address) = 0;
   end Create_Link;

   procedure Source_Attributes (Path : String; Item : in out Seven_Zip_Entry_Metadata) is
      use type Interfaces.C.int;
      use type Interfaces.Unsigned_32;
      use type Interfaces.Unsigned_64;
      subtype U32 is Interfaces.Unsigned_32;
      subtype U64 is Interfaces.Unsigned_64;
      Intel : constant Boolean := Zlib_Config.Alire_Host_Arch = "x86_64";
      Mode : U32 := 0;
      Name : constant String := Path & ASCII.NUL;
   begin
      if Linux then
         declare
            --  statx has the same layout on all Linux architectures.
            Data : Byte_Array (0 .. 255) with Alignment => 8;
            Available : U32 with Import, Address => Data'Address;
            Bits : Interfaces.Unsigned_16 with Import, Address => Data (28)'Address;
            Seconds : Long_Long_Integer with Import, Address => Data (112)'Address;
            Nanos : U32 with Import, Address => Data (120)'Address;
            function Statx (Dir : Interfaces.C.int; File : System.Address; Flags : Interfaces.C.int;
                            Mask : U32; Info : System.Address) return Interfaces.C.int
              with Import, Convention => C, External_Name => "statx";
         begin
            if Statx (AT_FDCWD, Name'Address, AT_Symlink_Nofollow, 16#43#, Data'Address) = 0 then
               Mode := U32 (Bits);
               if (Available and 16#40#) /= 0 and then Seconds in -11_644_473_600 .. 1_833_029_933_769 then
                  Item.Modification_Time := U64 (Seconds + 11_644_473_600) * 10_000_000 + U64 (Nanos / 100);
                  Item.Has_Modification_Time := True;
               end if;
            end if;
         end;
      elsif Zlib_Config.Alire_Host_OS in "macos" | "freebsd" then
         declare
            --  Native 64-bit Darwin and FreeBSD stat structures.
            Buffer : Byte_Array (0 .. 511) with Alignment => 8;
            Offset : constant Natural := (if Darwin then 4 else 24);
            Bits : Interfaces.Unsigned_16 with Import, Address => Buffer (Offset)'Address;
            Time_Offset : constant Natural := (if Darwin then 48 else 64);
            Sec : Long_Long_Integer with Import, Address => Buffer (Time_Offset)'Address;
            Nsec : Long_Long_Integer with Import, Address => Buffer (Time_Offset + 8)'Address;
            function Lstat (File, Info : System.Address) return Interfaces.C.int
              with Import, Convention => C, External_Name =>
                (if Darwin and Intel
                 then "lstat$INODE64" else "lstat");
         begin
            if Lstat (Name'Address, Buffer'Address) = 0 then
               Mode := U32 (Bits);
               if Sec in -11_644_473_600 .. 1_833_029_933_769 and then Nsec in 0 .. 999_999_999 then
                  Item.Modification_Time := U64 (Sec + 11_644_473_600) * 10_000_000 + U64 (Nsec / 100);
                  Item.Has_Modification_Time := True;
               end if;
            end if;
         end;
      end if;
      if Mode = 0 and then Is_Link (Path) then
         Mode := 8#120777#;
      end if;
      if Mode /= 0 then
         Item.Has_Windows_Attributes := True;
         Item.Windows_Attributes := (Item.Windows_Attributes and 16#FFFE#) or 16#8000#
           or Interfaces.Shift_Left (Mode and 8#170777#, 16);
         if (Mode and 8#200#) = 0 then
            Item.Windows_Attributes := Item.Windows_Attributes or 1;
         end if;
      end if;
   end Source_Attributes;

   function Is_Owner_Writable (Path : String) return Boolean is
     (GNAT.OS_Lib.Is_Owner_Writable_File (Path));

   procedure Set_Permissions (Guard : Directory_Guard; Path : String; Mode : Natural) is
      use type Interfaces.C.int;
      function Fchmod (FD : Interfaces.C.int; Mode : Interfaces.C.unsigned) return Interfaces.C.int
        with Import, Convention => C, External_Name => "fchmod";
      Name : constant String := Simple_Name (Path) & ASCII.NUL;
      FD : constant Interfaces.C.int :=
        Open_At (Interfaces.C.int (Guard.FD), Name'Address, No_Follow + (if Linux then 16#800# else 4));
      Result : Interfaces.C.int;
      pragma Unreferenced (Result);
   begin
      if FD >= 0 then
         Result := Fchmod (FD, Interfaces.C.unsigned (Mode mod 512));
         GNAT.OS_Lib.Close (GNAT.OS_Lib.File_Descriptor (FD));
      end if;
   end Set_Permissions;

   procedure Set_Modification_Time
     (Guard : Directory_Guard; Path : String; Unix_Seconds : Long_Long_Integer; Fraction : Natural := 0) is
      type Time_Value is record
         Seconds : Interfaces.C.long;
         Nanoseconds : Interfaces.C.long;
      end record with Convention => C;
      type Time_Pair is array (1 .. 2) of Time_Value with Convention => C;
      function Utimensat (Dir : Interfaces.C.int; Name, Times : System.Address; Flags : Interfaces.C.int)
                          return Interfaces.C.int
        with Import, Convention => C, External_Name => "utimensat";
      C_Name : constant String := Simple_Name (Path) & ASCII.NUL;
      Times : aliased Time_Pair;
      Result : Interfaces.C.int;
      pragma Unreferenced (Result);
      UTIME_OMIT : constant := 2 ** 30 - 2;
   begin
      Times := [others => (Interfaces.C.long (Unix_Seconds), Interfaces.C.long (Fraction * 100))];
      if Linux then
         Times (1) := (0, UTIME_OMIT);
      end if;
      Result := Utimensat (Interfaces.C.int (Guard.FD), C_Name'Address, Times'Address, AT_Symlink_Nofollow);
   exception
      when Constraint_Error => null;
   end Set_Modification_Time;

   procedure Set_Read_Only (Path : String) is
   begin
      GNAT.OS_Lib.Set_Read_Only (Path);
   end Set_Read_Only;

   procedure Open
     (File : in out Ada.Streams.Stream_IO.File_Type;
      Mode : Ada.Streams.Stream_IO.File_Mode;
      Name : String;
      Form : String := "shared=no") is
   begin
      Ada.Streams.Stream_IO.Open (File, Mode, Name, Form);
   end Open;

   procedure Create
     (File : in out Ada.Streams.Stream_IO.File_Type;
      Mode : Ada.Streams.Stream_IO.File_Mode := Ada.Streams.Stream_IO.Out_File;
      Name : String;
      Form : String := "shared=no") is
   begin
      Ada.Streams.Stream_IO.Create (File, Mode, Name, Form);
   end Create;

   function Open_Reader (Name : String) return Interfaces.C_Streams.FILEs is
      use type Interfaces.C_Streams.FILEs;
      Path : constant String := Join_Strings (Name, [ASCII.NUL]);
      Mode : constant String := "rb" & ASCII.NUL;
      Stream : Interfaces.C_Streams.FILEs;
   begin
      if (for some C of Name => C = ASCII.NUL) then
         raise Ada.IO_Exceptions.Name_Error;
      end if;
      Stream := Interfaces.C_Streams.fopen (Path'Address, Mode'Address);
      if Stream = Interfaces.C_Streams.NULL_Stream then
         raise Ada.IO_Exceptions.Use_Error;
      end if;
      return Stream;
   end Open_Reader;

   function Create_New (Guard : Directory_Guard; Name : String) return Interfaces.C_Streams.FILEs is
      use type Interfaces.C_Streams.FILEs;
      use type GNAT.OS_Lib.File_Descriptor;
      function Create_At (Dir : Interfaces.C.int; Path : System.Address; Flags : Interfaces.C.int;
                          Bits : Interfaces.C.unsigned) return Interfaces.C.int
        with Import, Convention => C_Variadic_3, External_Name => "openat";
      --  O_RDWR | O_CREAT | O_EXCL. Keep the same descriptor for replay.
      Flags : constant := No_Follow + (if Linux then 16#C2# else 16#A02#);
      Dir : constant Interfaces.C.int := (if Guard.FD < 0 then AT_FDCWD else Interfaces.C.int (Guard.FD));
      Path : constant String := Join_Strings ((if Guard.FD < 0 then Name else Simple_Name (Name)), [ASCII.NUL]);
      Mode : constant String := "w+b" & ASCII.NUL;
      FD : GNAT.OS_Lib.File_Descriptor;
      Stream : Interfaces.C_Streams.FILEs;
   begin
      if (for some C of Name => C = ASCII.NUL) then
         raise Ada.IO_Exceptions.Name_Error;
      end if;
      FD := GNAT.OS_Lib.File_Descriptor (Create_At (Dir, Path'Address, Flags, 8#666#));
      if FD = GNAT.OS_Lib.Invalid_FD then
         raise Ada.IO_Exceptions.Use_Error;
      end if;
      Stream := Interfaces.C_Streams.fdopen (Interfaces.C_Streams.int (FD), Mode'Address);
      if Stream = Interfaces.C_Streams.NULL_Stream then
         GNAT.OS_Lib.Close (FD);
         Remove_Temp (Guard, Name);
         raise Ada.IO_Exceptions.Device_Error;
      end if;
      return Stream;
   end Create_New;

   procedure Create_Directory (Path : String) is
   begin
      Ada.Directories.Create_Directory (Path);
   end Create_Directory;

   procedure Create_Path (Path : String) is
   begin
      Ada.Directories.Create_Path (Path);
   end Create_Path;

   procedure Remove_Temp (Guard : Directory_Guard; Path : String) is
      use type Interfaces.C.int;
      function Remove (FD : Interfaces.C.int; Name : System.Address; Flags : Interfaces.C.int)
                       return Interfaces.C.int with Import, Convention => C, External_Name => "unlinkat";
      Leaf : constant String := Simple_Name (Path) & ASCII.NUL;
   begin
      if Guard.FD < 0 then
         Delete_File (Path);
      elsif Remove (Interfaces.C.int (Guard.FD), Leaf'Address, 0) /= 0 then
         raise Ada.IO_Exceptions.Use_Error;
      end if;
   end Remove_Temp;

   procedure Publish_Temp (Guard : Directory_Guard; Old_Path, New_Path : String) is
      use type Interfaces.C.int;
      function Rename_At (From : Interfaces.C.int; Source : System.Address; Into : Interfaces.C.int;
                          Target : System.Address) return Interfaces.C.int
        with Import, Convention => C, External_Name => "renameat";
      Source : constant String := Simple_Name (Old_Path) & ASCII.NUL;
      Target : constant String := Simple_Name (New_Path) & ASCII.NUL;
      FD : constant Interfaces.C.int := Interfaces.C.int (Guard.FD);
   begin
      if FD < 0 then
         Replace (Old_Path, New_Path);
      elsif Rename_At (FD, Source'Address, FD, Target'Address) /= 0 then
         raise Ada.IO_Exceptions.Use_Error;
      end if;
   end Publish_Temp;

   procedure Delete_File (Path : String) is
   begin
      Ada.Directories.Delete_File (Path);
   end Delete_File;

   procedure Delete_Directory (Path : String) is
   begin
      Ada.Directories.Delete_Directory (Path);
   end Delete_Directory;

   procedure Delete_Tree (Path : String) is
   begin
      Ada.Directories.Delete_Tree (Path);
   end Delete_Tree;

   procedure Rename (Old_Path : String; New_Path : String) is
   begin
      Ada.Directories.Rename (Old_Path, New_Path);
   end Rename;

   procedure Replace (Old_Path : String; New_Path : String) is
      use type Interfaces.C.int;
      function C_Rename (Old_Name : System.Address; New_Name : System.Address) return Interfaces.C.int
        with Import => True, Convention => C, External_Name => "rename";
      Old_Name : constant String := Join_Strings (Old_Path, [1 => ASCII.NUL]);
      New_Name : constant String := Join_Strings (New_Path, [1 => ASCII.NUL]);
   begin
      if Kind (Old_Path) = Missing then
         raise Ada.IO_Exceptions.Name_Error with Join_Strings ("no such file or directory: ", Old_Path);
      end if;
      if C_Rename (Old_Name'Address, New_Name'Address) /= 0 then
         raise Ada.IO_Exceptions.Use_Error with
           Join_Strings (Join_Strings ("cannot rename ", Old_Path), Join_Strings (" to ", New_Path));
      end if;
   end Replace;

   function Containing_Directory (Path : String) return String is
     (Ada.Directories.Containing_Directory (Path));

   function Simple_Name (Path : String) return String is
     (Ada.Directories.Simple_Name (Path));

   function Colon_Is_Path_Syntax return Boolean is (False);

   package Entry_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Positive,
      Element_Type => Directory_Entry);

   function List_Directory (Path : String) return Directory_Entries is
      Search  : Ada.Directories.Search_Type;
      Item    : Ada.Directories.Directory_Entry_Type;
      Entries : Entry_Vectors.Vector;
   begin
      if Kind (Path) /= Directory then
         raise Ada.IO_Exceptions.Name_Error with Join_Strings ("not a directory: ", Path);
      end if;
      Ada.Directories.Start_Search (Search, Path, "");
      while Ada.Directories.More_Entries (Search) loop
         Ada.Directories.Get_Next_Entry (Search, Item);
         declare
            Name : constant String := Ada.Directories.Simple_Name (Item);
         begin
            if Name /= "." and then Name /= ".." then
               Entries.Append
                 (Directory_Entry'(Name => Ada.Strings.Unbounded.To_Unbounded_String (Name),
                   Kind =>
                     (case Ada.Directories.Kind (Item) is
                        when Ada.Directories.Directory     => Directory,
                        when Ada.Directories.Ordinary_File => Ordinary_File,
                        when Ada.Directories.Special_File  => Special_File)));
            end if;
         end;
      end loop;
      Ada.Directories.End_Search (Search);

      return Result : Directory_Entries (1 .. Natural (Entries.Length)) do
         for Index in Result'Range loop
            Result (Index) := Entries (Index);
         end loop;
      end return;
   exception
      when others =>
         Ada.Directories.End_Search (Search);
         raise;
   end List_Directory;

end Zlib.Native_Files;
