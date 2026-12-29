with CryptoLib.Ciphers;
with CryptoLib.Errors;
with CryptoLib.Macs;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with AUnit.Assertions; use AUnit.Assertions;
with CryptoLib.Checksums;
with Interfaces;
with Zlib;

package body Zlib_Rar_Tests is
   package SIO renames Ada.Streams.Stream_IO;
   package US renames Ada.Strings.Unbounded;

   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Zlib.Status_Code;

   Fixture_Path : constant String := "zlib_rar_test_fixture.rar";

   File_Name : constant String := "hi.txt";
   Content   : constant String := "RAR data!";       --  9 bytes

   Method_Store : constant := 16#30#;

   --  ---------------------------------------------------------------------
   --  A tiny growable byte buffer used to assemble a RAR4 fixture on disk.
   --  ---------------------------------------------------------------------
   type Byte_Buffer is record
      Data : Zlib.Byte_Array (0 .. 1_023) := [others => 0];
      Len  : Natural := 0;
   end record;

   procedure Put_U8 (B : in out Byte_Buffer; Value : Natural) is
   begin
      B.Data (B.Len) := Zlib.Byte (Value mod 256);
      B.Len := B.Len + 1;
   end Put_U8;

   procedure Put_U16_LE (B : in out Byte_Buffer; Value : Natural) is
   begin
      Put_U8 (B, Value mod 256);
      Put_U8 (B, (Value / 256) mod 256);
   end Put_U16_LE;

   procedure Put_U32_LE (B : in out Byte_Buffer; Value : Interfaces.Unsigned_32)
   is
      V : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Value);
   begin
      Put_U8 (B, Natural (V mod 256));
      Put_U8 (B, Natural ((V / 256) mod 256));
      Put_U8 (B, Natural ((V / 65_536) mod 256));
      Put_U8 (B, Natural ((V / 16_777_216) mod 256));
   end Put_U32_LE;

   procedure Put_String (B : in out Byte_Buffer; S : String) is
   begin
      for C of S loop
         Put_U8 (B, Character'Pos (C));
      end loop;
   end Put_String;

   function CRC_Of (S : String) return Interfaces.Unsigned_32 is
      Data : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (S'Length));
   begin
      for I in S'Range loop
         Data (Ada.Streams.Stream_Element_Offset (I - S'First + 1)) :=
           Ada.Streams.Stream_Element (Character'Pos (S (I)));
      end loop;
      return CryptoLib.Checksums.CRC32 (Data);
   end CRC_Of;

   --  Build a single-file RAR4 archive: marker, one file header, its data, and
   --  an End_Of_Archive block.
   function Build_Rar
     (Method   : Natural := Method_Store;
      Good_CRC : Boolean := True; Part : Natural := 0)
      return Zlib.Byte_Array
   is
      B         : Byte_Buffer;
      Fragment : constant String :=
        (case Part is when 1 => Content (1 .. 4), when 2 => Content (5 .. 9), when others => Content);
      Name_Len  : constant Natural := File_Name'Length;
      Body_Size : constant Natural := 25 + Name_Len;
      Head_Size : constant Natural := 7 + Body_Size;
      CRC       : constant Interfaces.Unsigned_32 :=
        (if Part = 1 then CRC_Of (Fragment) elsif Good_CRC then CRC_Of (Content) else CRC_Of (Content) + 1);
   begin
      --  Marker: "Rar!" 1A 07 00
      Put_U8 (B, 16#52#); Put_U8 (B, 16#61#); Put_U8 (B, 16#72#);
      Put_U8 (B, 16#21#); Put_U8 (B, 16#1A#); Put_U8 (B, 16#07#);
      Put_U8 (B, 16#00#);

      if Part > 0 then
         Put_U16_LE (B, 0);
         Put_U8 (B, 16#73#);
         Put_U16_LE (B, (if Part = 1 then 257 else 1));
         Put_U16_LE (B, 13);
         Put_U16_LE (B, 0);
         Put_U32_LE (B, 0);
      end if;
      Put_U16_LE (B, 0);                    --  HEAD_CRC (unchecked)
      Put_U8 (B, 16#74#);                   --  HEAD_TYPE
      Put_U16_LE (B, (if Part = 1 then 2 elsif Part = 2 then 1 else 0));
      Put_U16_LE (B, Head_Size);            --  HEAD_SIZE
      --  file header body (relative offsets the reader expects)
      Put_U32_LE (B, Interfaces.Unsigned_32 (Fragment'Length));  --  PACK_SIZE
      Put_U32_LE (B, Interfaces.Unsigned_32 (Content'Length));   --  UNP_SIZE
      Put_U8 (B, 0);                        --  HOST_OS
      Put_U32_LE (B, CRC);                  --  FILE_CRC
      Put_U32_LE (B, 0);                    --  FTIME
      Put_U8 (B, 20);                       --  UNP_VER
      Put_U8 (B, Method);                   --  METHOD
      Put_U16_LE (B, Name_Len);             --  NAME_SIZE
      Put_U32_LE (B, 0);                    --  ATTR
      Put_String (B, File_Name);            --  NAME
      Put_String (B, Fragment);             --  packed data (stored)

      --  End_Of_Archive block (type 0x7B).
      Put_U16_LE (B, 0);                    --  HEAD_CRC
      Put_U8 (B, 16#7B#);                   --  HEAD_TYPE
      Put_U16_LE (B, Boolean'Pos (Part = 1));
      Put_U16_LE (B, 7);                    --  HEAD_SIZE

      return B.Data (0 .. B.Len - 1);
   end Build_Rar;

   --  Build an archive whose first member is an (empty) directory header and
   --  whose second is the stored file, to exercise the directory flag.
   function Build_Rar_With_Dir return Zlib.Byte_Array is
      B         : Byte_Buffer;
      Dir_Name  : constant String := "subdir";
      Dir_Body  : constant Natural := 25 + Dir_Name'Length;
      Name_Len  : constant Natural := File_Name'Length;
      Body_Size : constant Natural := 25 + Name_Len;
   begin
      Put_U8 (B, 16#52#); Put_U8 (B, 16#61#); Put_U8 (B, 16#72#);
      Put_U8 (B, 16#21#); Put_U8 (B, 16#1A#); Put_U8 (B, 16#07#);
      Put_U8 (B, 16#00#);

      --  Directory header: flags 0x00E0, no data (PACK_SIZE 0).
      Put_U16_LE (B, 0);
      Put_U8 (B, 16#74#);
      Put_U16_LE (B, 16#00E0#);
      Put_U16_LE (B, 7 + Dir_Body);
      Put_U32_LE (B, 0);                    --  PACK_SIZE
      Put_U32_LE (B, 0);                    --  UNP_SIZE
      Put_U8 (B, 0);
      Put_U32_LE (B, 0);                    --  FILE_CRC
      Put_U32_LE (B, 0);
      Put_U8 (B, 20);
      Put_U8 (B, Method_Store);
      Put_U16_LE (B, Dir_Name'Length);
      Put_U32_LE (B, 16#10#);               --  ATTR (directory)
      Put_String (B, Dir_Name);

      --  Stored file header.
      Put_U16_LE (B, 0);
      Put_U8 (B, 16#74#);
      Put_U16_LE (B, 0);
      Put_U16_LE (B, 7 + Body_Size);
      Put_U32_LE (B, Interfaces.Unsigned_32 (Content'Length));
      Put_U32_LE (B, Interfaces.Unsigned_32 (Content'Length));
      Put_U8 (B, 0);
      Put_U32_LE (B, CRC_Of (Content));
      Put_U32_LE (B, 0);
      Put_U8 (B, 20);
      Put_U8 (B, Method_Store);
      Put_U16_LE (B, Name_Len);
      Put_U32_LE (B, 0);
      Put_String (B, File_Name);
      Put_String (B, Content);

      --  End_Of_Archive.
      Put_U16_LE (B, 0);
      Put_U8 (B, 16#7B#);
      Put_U16_LE (B, 0);
      Put_U16_LE (B, 7);

      return B.Data (0 .. B.Len - 1);
   end Build_Rar_With_Dir;

   procedure Write_Fixture (Data : Zlib.Byte_Array; Path : String := Fixture_Path) is
      File   : SIO.File_Type;
      Buffer : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Data'Length));
   begin
      for I in Data'Range loop
         Buffer (Ada.Streams.Stream_Element_Offset (I - Data'First + 1)) :=
           Ada.Streams.Stream_Element (Data (I));
      end loop;
      SIO.Create (File, SIO.Out_File, Path);
      SIO.Write (File, Buffer);
      SIO.Close (File);
   end Write_Fixture;

   procedure Delete_Fixture is
   begin
      if Ada.Directories.Exists (Fixture_Path) then
         Ada.Directories.Delete_File (Fixture_Path);
      end if;
   end Delete_Fixture;

   function Contains (Haystack, Needle : String) return Boolean is
     (Ada.Strings.Fixed.Index (Haystack, Needle) /= 0);

   Collected : US.Unbounded_String;

   procedure Collect (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
   begin
      Continue := True;
      for B of Bytes loop
         US.Append (Collected, Character'Val (Natural (B)));
      end loop;
   end Collect;

   function Extract (Name : String; Status : out Zlib.Status_Code; Password : String := "") return String is
   begin
      Collected := US.Null_Unbounded_String;
      Zlib.Extract_Rar_File_Entry (Fixture_Path, Name, Collect'Access, Status, Password);
      return US.To_String (Collected);
   end Extract;

   --  ---------------------------------------------------------------------
   --  Routines.
   --  ---------------------------------------------------------------------
   procedure Test_List (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Status : Zlib.Status_Code := Zlib.Invalid_Header;
   begin
      Write_Fixture (Build_Rar);
      declare
         Entries : constant Zlib.Archive_Entry_Array :=
           Zlib.List_Rar_File_Entries (Fixture_Path, Status);
      begin
         Assert (Status = Zlib.Ok, "List_Rar_File_Entries status not Ok");
         Assert (Entries'Length = 1, "expected one file header");
         Assert (US.To_String (Entries (Entries'First).Name) = File_Name,
                 "member name mismatch");
         Assert (Entries (Entries'First).Compression = 0,
                 "stored member should report Compression 0");
         Assert
           (Entries (Entries'First).Uncompressed_Size =
              Interfaces.Unsigned_64 (Content'Length),
            "member size mismatch");
         Assert (Entries (Entries'First).CRC_32 = CRC_Of (Content),
                 "member CRC mismatch");
         Assert
           (Contains (US.To_String (Entries (Entries'First).Metadata),
                      "rar.method=0x30"),
            "rar.method token missing");
      end;
      Delete_Fixture;
   end Test_List;

   function Build_Rar5
     (Compressed, Encrypted : Boolean := False; Link : Natural := 0; Destination : String := File_Name;
      Extended : Boolean := False; No_CRC : Boolean := False)
      return Zlib.Byte_Array is
      B, H : Byte_Buffer;
      procedure Header is
         Raw : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (H.Len))
           with Import, Address => H.Data'Address;
      begin
         H.Data (0) := Zlib.Byte (H.Len - 1);
         Put_U32_LE (B, CryptoLib.Checksums.CRC32 (Raw));
         for I in 0 .. H.Len - 1 loop
            Put_U8 (B, Natural (H.Data (I)));
         end loop;
         H.Len := 1;
      end Header;
   begin
      Put_String (B, "Rar!" & Character'Val (26) & Character'Val (7) & Character'Val (1) & Character'Val (0));
      H.Len := 1;
      Put_U8 (H, 1);
      Put_U8 (H, 0);
      Put_U8 (H, 0);
      Header;
      Put_U8 (H, 2);
      Put_U8 (H, (if Encrypted then 3 else 2));
      if Encrypted then
         Put_U8 (H, 37);
      end if;
      Put_U8 (H, (if Encrypted then 16 elsif Extended then 78 elsif Compressed then 76 else Content'Length));
      Put_U8 (H, (if No_CRC then 0 else 4));
      Put_U8 (H, Content'Length);
      Put_U8 (H, 32);
      if not No_CRC then
         Put_U32_LE (H, CRC_Of (Content));
      end if;
      if Compressed then
         Put_U8 (H, (if Extended then 129 else 128));
         Put_U8 (H, 1);
      else
         Put_U8 (H, 0);
      end if;
      Put_U8 (H, 0);
      Put_U8 (H, File_Name'Length);
      Put_String (H, File_Name);
      if Encrypted then
         Put_U8 (H, 36);
         Put_U8 (H, 1);
         Put_U8 (H, 0);
         Put_U8 (H, 0);
         Put_U8 (H, 10);
         for I in 1 .. 32 loop
            Put_U8 (H, 0);
         end loop;
      end if;
      Header;
      if Encrypted then
         declare
            use type CryptoLib.Errors.Status;
            subtype Block is Ada.Streams.Stream_Element_Array (1 .. 16);
            Salt : constant Block := [others => 0];
            Key : constant Ada.Streams.Stream_Element_Array :=
              CryptoLib.Macs.PBKDF2_HMAC_SHA256 ([97, 98, 99], Salt, 1024, 32);
            Plain : Block := [others => 0];
            Cipher : Block;
         begin
            for I in Content'Range loop
               Plain (Ada.Streams.Stream_Element_Offset (I)) := Character'Pos (Content (I));
            end loop;
            Assert (CryptoLib.Ciphers.Encrypt_CBC_Raw ("aes256-cbc", Key, Salt, Plain, Cipher) =
                      CryptoLib.Errors.Ok, "RAR5 encrypted fixture");
            for C of Cipher loop
               Put_U8 (B, Natural (C));
            end loop;
         end;
      elsif Compressed then
         --  Final block, 73 data bytes with six significant bits in the last.
         --  Two one-bit symbols encode lengths 0 and 8. The first 256
         --  symbols are eight-bit literals and the other 174 are unused.
         Put_U8 (B, 16#C5#);
         Put_U8 (B, (if Extended then 16#D4# else 16#D6#));
         Put_U8 (B, (if Extended then 75 else 73));
         for I in 0 .. 9 loop
            Put_U8 (B, (if I in 0 | 4 then 16 else 0));
         end loop;
         for I in 1 .. 32 loop
            Put_U8 (B, 255);
         end loop;
         for I in 1 .. (if Extended then 23 else 21) loop
            Put_U8 (B, 0);
         end loop;
         declare
            Carry : Natural := 0;
         begin
            for C of Content loop
               Put_U8 (B, Carry + Character'Pos (C) / 64);
               Carry := Character'Pos (C) mod 64 * 4;
            end loop;
            Put_U8 (B, Carry);
         end;
      else
         Put_String (B, Content);
      end if;
      if Link /= 0 then
         Put_U8 (H, 2);
         Put_U8 (H, 1);
         Put_U8 (H, 5 + Destination'Length);
         for I in 1 .. 5 loop
            Put_U8 (H, 0);
         end loop;
         Put_U8 (H, 4);
         Put_String (H, "link");
         Put_U8 (H, 4 + Destination'Length);
         Put_U8 (H, 5);
         Put_U8 (H, Link);
         Put_U8 (H, 0);
         Put_U8 (H, Destination'Length);
         Put_String (H, Destination);
         Header;
      end if;
      Put_U8 (H, 5);
      Put_U8 (H, 0);
      Put_U8 (H, 0);
      Header;
      return B.Data (0 .. B.Len - 1);
   end Build_Rar5;

   procedure Test_Stacked_Delta (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      --  Standard Delta identifier bytes from libarchive's test_read_format_rar_filter.rar.
      Program : constant Zlib.Byte_Array :=
        [47, 1, 154, 65, 128, 236, 39, 72, 47, 9, 118, 109, 211, 234, 65, 91,
         89, 68, 232, 23, 92, 225, 108, 145, 76, 78, 63, 119, 0];
      Plain : constant String := Character'Val (1) & Character'Val (3) & Character'Val (6) & Character'Val (10);
      S : Zlib.Status_Code;
      Template : constant Zlib.Byte_Array := Build_Rar (Method => 16#31#);
      First : constant Natural := Template'Length - Content'Length - 7;
      B : Byte_Buffer;
      Bit : Natural := 0;
      procedure Bits (Value, Width : Natural) is
      begin
         for J in reverse 0 .. Width - 1 loop
            if Bit mod 8 = 0 then
               Put_U8 (B, 0);
            end if;
            B.Data (B.Len - 1) := Zlib.Byte (Natural (B.Data (B.Len - 1)) * 2 + Value / 2 ** J mod 2);
            Bit := Bit + 1;
         end loop;
      end Bits;
   begin
      B.Data (0 .. First - 1) := Template (0 .. First - 1);
      B.Len := First;
      Bits (0, 2);
      for I in 0 .. 19 loop
         Bits (Boolean'Pos (I in 0 | 2), 4);
      end loop;
      for I in 0 .. 403 loop
         Bits (Boolean'Pos (I in 0 | 1 | 256 | 257), 1);
      end loop;
      for Pass in 1 .. 2 loop
         Bits (3, 2);  --  Filter marker
         Bits ((if Pass = 1 then 16#36# else 16#33#), 8);
         if Pass = 1 then
            Bits (27, 8);  --  34-byte descriptor
         end if;
         Bits (0, 6);
         Bits (4, 6);
         Bits (1, 7);
         Bits (1, 6);
         if Pass = 1 then
            Bits (256 + Program'Length, 10);
            for Item of Program loop
               Bits (Natural (Item), 8);
            end loop;
            Bits (0, 5);
         else
            Bits (0, 7);
         end if;
      end loop;
      Bits (16#55#, 8);  --  Four literal ones
      Bits (8, 4);       --  End of file
      Bits (0, (8 - Bit mod 8) mod 8);
      declare
         Last : constant Natural := B.Len;
      begin
         B.Len := 14;
         Put_U32_LE (B, Interfaces.Unsigned_32 (Last - First));
         Put_U32_LE (B, 4);
         B.Len := 23;
         Put_U32_LE (B, CRC_Of (Plain));
         B.Data (31) := 29;
         B.Data (Last .. Last + 6) := Template (Template'Last - 6 .. Template'Last);
         Write_Fixture (B.Data (0 .. Last + 6));
      end;
      Assert (Extract (File_Name, S) = Plain and then S = Zlib.Ok, "stacked standard Delta filters");
      Delete_Fixture;
   end Test_Stacked_Delta;

   procedure Test_Volumes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Other : constant String := Fixture_Path & ".part2";
      Paths : constant Zlib.Text_Array (3 .. 4) :=
        [US.To_Unbounded_String (Fixture_Path), US.To_Unbounded_String (Other)];
      S : Zlib.Status_Code;
      Broken : Zlib.Byte_Array := Build_Rar (Part => 1);
   begin
      Write_Fixture (Broken);
      Write_Fixture (Build_Rar (Part => 2), Other);
      Assert (Zlib.List_Rar_File_Entries (Fixture_Path, S)'Length = 0 and then S = Zlib.Unexpected_End_Of_Input,
              "missing volume");
      Assert (Zlib.List_Rar_File_Entries (Paths, S)'Length = 1 and then S = Zlib.Ok, "combined catalogue");
      Collected := US.Null_Unbounded_String;
      Zlib.Extract_Rar_File_Entry (Paths, File_Name, Collect'Access, S);
      Assert (S = Zlib.Ok and then US.To_String (Collected) = Content, "split member data");
      Broken (Broken'Last - 7) := 0;
      Write_Fixture (Broken);
      Zlib.Extract_Rar_File_Entry (Paths, File_Name, Collect'Access, S);
      Assert (S = Zlib.Invalid_Checksum, "intermediate packed CRC");
      Ada.Directories.Delete_File (Other);
      for Link in 1 .. 5 loop
         Write_Fixture (Build_Rar5 (Link => Link));
         Assert (Extract ("link", S) = (if Link <= 3 then File_Name else Content) and then S = Zlib.Ok,
                 "RAR5 redirect" & Link'Image);
      end loop;
      Write_Fixture (Build_Rar5 (Link => 5, Destination => "link"));
      Assert (Extract ("link", S) = "" and then S = Zlib.Invalid_Header, "self reference");
      Delete_Fixture;
   end Test_Volumes;

   procedure Test_Extract (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Status : Zlib.Status_Code := Zlib.Invalid_Header;
   begin
      Write_Fixture (Build_Rar);
      declare
         Bytes : constant String := Extract (File_Name, Status);
      begin
         Assert (Status = Zlib.Ok, "extract status not Ok");
         Assert (Bytes = Content, "member payload mismatch: " & Bytes);
      end;
      Delete_Fixture;
      declare
         Image : Zlib.Byte_Array := Build_Rar5;
      begin
         Write_Fixture (Image);
         Assert (Zlib.List_Rar_File_Entries (Fixture_Path, Status)'Length = 1 and then Status = Zlib.Ok,
                 "RAR5 listing");
         Assert (Extract (File_Name, Status) = Content and then Status = Zlib.Ok, "RAR5 extraction");
         Delete_Fixture;
         Image (8) := Zlib.Byte (255 - Natural (Image (8)));
         Write_Fixture (Image);
         Assert (Zlib.List_Rar_File_Entries (Fixture_Path, Status)'Length = 0 and then Status = Zlib.Invalid_Checksum,
                 "RAR5 header CRC");
         Delete_Fixture;
      end;
      declare
         use type SIO.Count;
         Header : Zlib.Byte_Array := Build_Rar;
         File : SIO.File_Type;
         End_Marker : constant Ada.Streams.Stream_Element_Array (1 .. 7) := [0, 0, 123, 0, 0, 7, 0];
         Seen : Boolean := False;
         procedure Stop (Data : Zlib.Byte_Array; Continue : in out Boolean) is
         begin
            Seen := Data'Length > 0;
            Continue := False;
         end Stop;
      begin
         Header (17) := 128;
         Header (21) := 128;
         Write_Fixture (Header (0 .. Header'Last - 7));
         SIO.Open (File, SIO.Append_File, Fixture_Path);
         SIO.Set_Index (File, SIO.Size (File) + 2 ** 31 + 1);
         SIO.Write (File, End_Marker);
         SIO.Close (File);
         Assert (Zlib.List_Rar_File_Entries (Fixture_Path, Status) (1).Uncompressed_Size = 2 ** 31 + Content'Length
                 and then Status = Zlib.Ok, "large RAR offsets");
         Zlib.Extract_Rar_File_Entry (Fixture_Path, File_Name, Stop'Access, Status);
         Assert (Seen and then Status = Zlib.Ok, "large RAR early stop");
         Delete_Fixture;
      end;
      Write_Fixture (Build_Rar5 (True));
      Assert (Extract (File_Name, Status) = Content and then Status = Zlib.Ok, "RAR5 compressed block");
      Delete_Fixture;
      Write_Fixture (Build_Rar5 (True, Extended => True));
      Assert (Extract (File_Name, Status) = Content and then Status = Zlib.Ok, "RAR7 extended alphabet");
      Zlib.Extract_Rar_File_Entry (Fixture_Path, File_Name, Collect'Access, Status,
                                   Limits => (Max_Output_Bytes => 1, others => <>));
      Assert (Status = Zlib.Insufficient_Memory, "RAR output limit");
      Assert (Zlib.List_Rar_File_Entries (Fixture_Path, Status, Limits => (Max_Entries => 0, others => <>))'Length = 0
              and then Status = Zlib.Insufficient_Memory, "RAR catalogue limit");
      Delete_Fixture;
   end Test_Extract;

   procedure Test_Encrypted (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      S : Zlib.Status_Code;
   begin
      Write_Fixture (Build_Rar5 (Encrypted => True));
      Assert (Extract (File_Name, S) = "" and then S = Zlib.Password_Required, "missing RAR password");
      Assert (Extract (File_Name, S, "bad") = "" and then S = Zlib.Invalid_Checksum, "reject before delivery");
      Collected := US.Null_Unbounded_String;
      Zlib.Extract_Rar_File_Entry (Fixture_Path, File_Name, Collect'Access, S, "abc", 8);
      Assert (S = Zlib.Insufficient_Memory and then US.Length (Collected) = 0, "RAR temporary budget");
      Assert (Extract (File_Name, S, "abc") = Content and then S = Zlib.Ok, "encrypted RAR5");
      Collected := US.Null_Unbounded_String;
      Zlib.Extract_Rar_File_Entry (Fixture_Path, File_Name, Collect'Access, S, "bad", Allow_Unverified => True);
      Assert (S = Zlib.Invalid_Checksum and then US.Length (Collected) = 0, "cannot bypass existing CRC");
      Write_Fixture (Build_Rar5 (Encrypted => True, No_CRC => True));
      Assert (Extract (File_Name, S, "abc") = "" and then S = Zlib.Unsupported_Method, "unchecked default");
      Zlib.Extract_Rar_File_Entry (Fixture_Path, File_Name, Collect'Access, S, "abc", Allow_Unverified => True);
      Assert (S = Zlib.Ok and then US.To_String (Collected) = Content, "explicit unchecked RAR " & S'Image);
      Delete_Fixture;
   end Test_Encrypted;

   procedure Test_CRC_Mismatch (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Status : Zlib.Status_Code := Zlib.Ok;
   begin
      Write_Fixture (Build_Rar (Good_CRC => False));
      declare
         Bytes : constant String := Extract (File_Name, Status);
      begin
         Assert (Bytes = Content,
                 "payload still streams before the checksum is checked");
         Assert (Status = Zlib.Invalid_Checksum,
                 "a wrong header CRC should be Invalid_Checksum");
      end;
      Delete_Fixture;
   end Test_CRC_Mismatch;

   procedure Test_Compressed_Not_Streamable
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Status : Zlib.Status_Code := Zlib.Ok;
   begin
      Write_Fixture (Build_Rar (Method => 16#33#));
      declare
         Bytes : constant String := Extract (File_Name, Status);
      begin
         Assert (Bytes'Length = 0, "a version 20 compressed member yields no bytes");
         Assert (Status = Zlib.Unsupported_Method,
                 "a version 20 compressed member should be Unsupported_Method");
      end;
      Delete_Fixture;
   end Test_Compressed_Not_Streamable;

   procedure Test_Directory_Flag (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Status : Zlib.Status_Code := Zlib.Invalid_Header;
   begin
      Write_Fixture (Build_Rar_With_Dir);
      declare
         Entries : constant Zlib.Archive_Entry_Array :=
           Zlib.List_Rar_File_Entries (Fixture_Path, Status);
      begin
         Assert (Status = Zlib.Ok, "status not Ok");
         Assert (Entries'Length = 2, "expected a directory and a file");
         Assert (US.To_String (Entries (Entries'First).Name) = "subdir",
                 "first member should be the directory");
         Assert (Entries (Entries'First).Is_Directory,
                 "the 0x00E0 flag should mark a directory");
         Assert (not Entries (Entries'First + 1).Is_Directory,
                 "the stored file is not a directory");
      end;
      Delete_Fixture;
   end Test_Directory_Flag;

   procedure Test_Missing (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Status : Zlib.Status_Code := Zlib.Ok;
   begin
      Write_Fixture (Build_Rar);
      declare
         Absent : constant String := Extract ("no-such-member", Status);
      begin
         Assert (Absent'Length = 0, "absent member should yield no bytes");
         Assert (Status = Zlib.Invalid_Header,
                 "absent member should be Invalid_Header");
      end;
      Delete_Fixture;
   end Test_Missing;

   procedure Test_Bad_Marker (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Image  : Zlib.Byte_Array := Build_Rar;
      Status : Zlib.Status_Code := Zlib.Ok;
   begin
      Image (Image'First) := 16#00#;   --  corrupt the 'R' of the marker
      Write_Fixture (Image);
      declare
         Entries : constant Zlib.Archive_Entry_Array :=
           Zlib.List_Rar_File_Entries (Fixture_Path, Status);
      begin
         Assert (Entries'Length = 0, "bad marker should yield no entries");
         Assert (Status = Zlib.Unsupported_Method,
                 "a non-RAR4 marker should be Unsupported_Method");
      end;
      Delete_Fixture;
   end Test_Bad_Marker;

   overriding function Name
     (T : Test_Case)
      return AUnit.Message_String
   is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib RAR reader");
   end Name;

   overriding procedure Register_Tests
     (T : in out Test_Case)
   is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Test_Stacked_Delta'Access, "two RAR Delta filters share one range");
      Register_Routine (T, Test_Volumes'Access, "split RAR and RAR5 redirections");
      Register_Routine
        (T, Test_List'Access,
         "RAR catalogue lists a stored file with its CRC");
      Register_Routine
        (T, Test_Extract'Access,
         "RAR stored member payload streams out and verifies");
      Register_Routine
        (T, Test_Encrypted'Access, "encrypted RAR5 data and password failures");
      Register_Routine
        (T, Test_CRC_Mismatch'Access,
         "a wrong RAR header CRC reports Invalid_Checksum");
      Register_Routine
        (T, Test_Compressed_Not_Streamable'Access,
         "a version 20 compressed RAR member reports Unsupported_Method");
      Register_Routine
        (T, Test_Directory_Flag'Access,
         "a RAR directory header is flagged as a directory");
      Register_Routine
        (T, Test_Missing'Access,
         "extracting an absent RAR member fails closed");
      Register_Routine
        (T, Test_Bad_Marker'Access,
         "a non-RAR4 marker is rejected as unsupported");
   end Register_Tests;

end Zlib_Rar_Tests;
