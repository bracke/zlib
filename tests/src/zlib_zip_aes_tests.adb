with Ada.Strings.Unbounded;
with Ada.Directories;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with AUnit.Assertions; use AUnit.Assertions;
with CryptoLib.Ciphers;
with CryptoLib.Checksums;
with CryptoLib.Errors;
with CryptoLib.Macs;
with Interfaces;
with Zlib;

--  The independent AE-1 fixture writer tests all key sizes. The public
--  AE-2 writer is also exercised for each codec, including tamper rejection.
package body Zlib_ZIP_AES_Tests is

   use type Ada.Streams.Stream_Element_Offset;
   use type CryptoLib.Errors.Status;
   use type Zlib.Byte_Array;
   use type Zlib.Status_Code;

   Entry_Name : constant String := "large.bin";

   ---------------------------------------------------------------------------
   --  Little-endian writers over a 0-based offset into a Byte_Array.
   ---------------------------------------------------------------------------

   procedure Put16 (Bytes : in out Zlib.Byte_Array; Offset : Natural;
                    Value : Natural) is
   begin
      Bytes (Bytes'First + Offset) := Zlib.Byte (Value mod 256);
      Bytes (Bytes'First + Offset + 1) := Zlib.Byte ((Value / 256) mod 256);
   end Put16;

   procedure Put32 (Bytes : in out Zlib.Byte_Array; Offset : Natural;
                    Value : Interfaces.Unsigned_32) is
      use type Interfaces.Unsigned_32;
   begin
      for I in 0 .. 3 loop
         Bytes (Bytes'First + Offset + I) :=
           Zlib.Byte
             (Interfaces.Shift_Right (Value, 8 * I) and 16#FF#);
      end loop;
   end Put32;

   procedure Put_Text (Bytes : in out Zlib.Byte_Array; Offset : Natural;
                       Text : String) is
   begin
      for I in Text'Range loop
         Bytes (Bytes'First + Offset + (I - Text'First)) :=
           Zlib.Byte (Character'Pos (Text (I)));
      end loop;
   end Put_Text;

   ---------------------------------------------------------------------------
   --  Byte_Array <-> Stream_Element_Array bridges.
   ---------------------------------------------------------------------------

   function To_Stream
     (Bytes : Zlib.Byte_Array) return Ada.Streams.Stream_Element_Array
   is
      Result : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Bytes'Length));
   begin
      for I in Bytes'Range loop
         Result (Ada.Streams.Stream_Element_Offset (I - Bytes'First + 1)) :=
           Ada.Streams.Stream_Element (Bytes (I));
      end loop;
      return Result;
   end To_Stream;

   function To_Bytes
     (Bytes : Ada.Streams.Stream_Element_Array) return Zlib.Byte_Array
   is
      Result : Zlib.Byte_Array (1 .. Natural (Bytes'Length));
   begin
      for I in Result'Range loop
         Result (I) :=
           Zlib.Byte
             (Bytes
                (Bytes'First
                 + Ada.Streams.Stream_Element_Offset (I - Result'First)));
      end loop;
      return Result;
   end To_Bytes;

   function Password_Stream
     (Password : String) return Ada.Streams.Stream_Element_Array
   is
      Result : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Password'Length));
   begin
      for I in Password'Range loop
         Result (Ada.Streams.Stream_Element_Offset (I - Password'First + 1)) :=
           Ada.Streams.Stream_Element (Character'Pos (Password (I)));
      end loop;
      return Result;
   end Password_Stream;

   ---------------------------------------------------------------------------
   --  Strength-derived sizes and cryptolib algorithm name.
   ---------------------------------------------------------------------------

   function Salt_Length (Strength : Natural) return Natural is
     (case Strength is when 1 => 8, when 2 => 12, when others => 16);

   function Key_Length (Strength : Natural) return Natural is
     (case Strength is when 1 => 16, when 2 => 24, when others => 32);

   function Algorithm (Strength : Natural) return String is
     (case Strength is when 1 => "aes128", when 2 => "aes192",
        when others => "aes256");

   function CRC32 (Data : Zlib.Byte_Array) return Interfaces.Unsigned_32 is
      State : CryptoLib.Checksums.CRC32_State;
   begin
      CryptoLib.Checksums.CRC32_Reset (State);
      for B of Data loop
         CryptoLib.Checksums.CRC32_Update
           (State, Ada.Streams.Stream_Element (B));
      end loop;
      return CryptoLib.Checksums.CRC32_Value (State);
   end CRC32;

   ---------------------------------------------------------------------------
   --  Encrypt one compressed payload into a WinZip-AES wire:
   --    salt | 2-byte verifier | ciphertext | 10-byte truncated HMAC-SHA1.
   ---------------------------------------------------------------------------

   function AES_Wire
     (Compressed : Zlib.Byte_Array;
      Strength   : Natural;
      Password   : String) return Zlib.Byte_Array
   is
      Salt_Len : constant Natural := Salt_Length (Strength);
      Key_Len  : constant Natural := Key_Length (Strength);
      Salt : Zlib.Byte_Array (1 .. Salt_Len);
      Password_Data : constant Ada.Streams.Stream_Element_Array :=
        Password_Stream (Password);
   begin
      for I in Salt'Range loop
         Salt (I) := Zlib.Byte ((16#11# * I) mod 256);
      end loop;

      declare
         Derived : constant Ada.Streams.Stream_Element_Array :=
           CryptoLib.Macs.PBKDF2_HMAC_SHA1
             (Password_Data, To_Stream (Salt), 1_000, Key_Len * 2 + 2);
         Ciphertext : Ada.Streams.Stream_Element_Array
           (1 .. Ada.Streams.Stream_Element_Offset (Compressed'Length));
         Cipher_Status : CryptoLib.Errors.Status;
      begin
         Cipher_Status :=
           CryptoLib.Ciphers.Apply_ZIP_AES_CTR
             (Algorithm (Strength),
              Derived
                (Derived'First
                 .. Derived'First
                    + Ada.Streams.Stream_Element_Offset (Key_Len - 1)),
              To_Stream (Compressed),
              Ciphertext);
         Assert (Cipher_Status = CryptoLib.Errors.Ok,
                 "zip aes fixture encryption succeeds");

         declare
            Auth : constant CryptoLib.Macs.HMAC_SHA1_Digest :=
              CryptoLib.Macs.HMAC_SHA1
                (Derived
                   (Derived'First
                    + Ada.Streams.Stream_Element_Offset (Key_Len)
                    .. Derived'First
                       + Ada.Streams.Stream_Element_Offset (Key_Len * 2 - 1)),
                 Ciphertext);
            Cipher_Bytes : constant Zlib.Byte_Array := To_Bytes (Ciphertext);
            Result : Zlib.Byte_Array
              (1 .. Salt_Len + 2 + Cipher_Bytes'Length + 10);
            Cursor : Natural := Result'First;
         begin
            for I in Salt'Range loop
               Result (Cursor) := Salt (I);
               Cursor := Cursor + 1;
            end loop;
            Result (Cursor) := Zlib.Byte (Derived (Derived'Last - 1));
            Result (Cursor + 1) := Zlib.Byte (Derived (Derived'Last));
            Cursor := Cursor + 2;
            for I in Cipher_Bytes'Range loop
               Result (Cursor) := Cipher_Bytes (I);
               Cursor := Cursor + 1;
            end loop;
            for I in 1 .. 10 loop
               Result (Cursor) := Zlib.Byte (Auth (I));
               Cursor := Cursor + 1;
            end loop;
            return Result;
         end;
      end;
   end AES_Wire;

   ---------------------------------------------------------------------------
   --  Assemble a single-entry WinZip-AES ZIP around a payload, encrypting it
   --  under the given strength and (real) compression method (0 or 8).
   ---------------------------------------------------------------------------

   function AES_Zip
     (Payload  : Zlib.Byte_Array;
      Method   : Natural;
      Strength : Natural;
      Password : String) return Zlib.Byte_Array
   is
      CRC : constant Interfaces.Unsigned_32 := CRC32 (Payload);

      function Compressed return Zlib.Byte_Array is
         Status : Zlib.Status_Code;
      begin
         if Method = 0 then
            return Payload;
         end if;
         declare
            Deflated : constant Zlib.Byte_Array :=
              Zlib.Deflate_Raw (Payload, Zlib.Fixed, Status);
         begin
            Assert (Status = Zlib.Ok, "zip aes fixture deflate succeeds");
            return Deflated;
         end;
      end Compressed;

      Wire : constant Zlib.Byte_Array :=
        AES_Wire (Compressed, Strength, Password);

      Extra_Len      : constant Natural := 11;
      Central_Offset : constant Natural :=
        30 + Entry_Name'Length + Extra_Len + Wire'Length;
      Central_Size   : constant Natural := 46 + Entry_Name'Length + Extra_Len;
      EOCD_Offset    : constant Natural := Central_Offset + Central_Size;
      Bytes          : Zlib.Byte_Array (1 .. EOCD_Offset + 22) :=
        [others => 0];

      procedure Put_AES_Extra (Offset : Natural) is
      begin
         Put16 (Bytes, Offset, 16#9901#);
         Put16 (Bytes, Offset + 2, 7);
         Put16 (Bytes, Offset + 4, 1);                --  AE-1
         Put_Text (Bytes, Offset + 6, "AE");
         Bytes (Bytes'First + Offset + 8) := Zlib.Byte (Strength);
         Put16 (Bytes, Offset + 9, Method);           --  real method
      end Put_AES_Extra;
   begin
      --  Local header (method 99, encryption flag set, 0x9901 extra).
      Put32 (Bytes, 0, 16#0403_4B50#);
      Put16 (Bytes, 6, 1);
      Put16 (Bytes, 8, 99);
      Put32 (Bytes, 14, CRC);
      Put32 (Bytes, 18, Interfaces.Unsigned_32 (Wire'Length));
      Put32 (Bytes, 22, Interfaces.Unsigned_32 (Payload'Length));
      Put16 (Bytes, 26, Entry_Name'Length);
      Put16 (Bytes, 28, Extra_Len);
      Put_Text (Bytes, 30, Entry_Name);
      Put_AES_Extra (30 + Entry_Name'Length);
      for I in Wire'Range loop
         Bytes
           (Bytes'First + 30 + Entry_Name'Length + Extra_Len
            + (I - Wire'First)) := Wire (I);
      end loop;

      --  Central directory record (mirrors the local header).
      Put32 (Bytes, Central_Offset, 16#0201_4B50#);
      Put16 (Bytes, Central_Offset + 8, 1);
      Put16 (Bytes, Central_Offset + 10, 99);
      Put32 (Bytes, Central_Offset + 16, CRC);
      Put32 (Bytes, Central_Offset + 20, Interfaces.Unsigned_32 (Wire'Length));
      Put32 (Bytes, Central_Offset + 24,
             Interfaces.Unsigned_32 (Payload'Length));
      Put16 (Bytes, Central_Offset + 28, Entry_Name'Length);
      Put16 (Bytes, Central_Offset + 30, Extra_Len);
      Put32 (Bytes, Central_Offset + 42, 0);
      Put_Text (Bytes, Central_Offset + 46, Entry_Name);
      Put_AES_Extra (Central_Offset + 46 + Entry_Name'Length);

      --  End of central directory.
      Put32 (Bytes, EOCD_Offset, 16#0605_4B50#);
      Put16 (Bytes, EOCD_Offset + 8, 1);
      Put16 (Bytes, EOCD_Offset + 10, 1);
      Put32 (Bytes, EOCD_Offset + 12, Interfaces.Unsigned_32 (Central_Size));
      Put32 (Bytes, EOCD_Offset + 16, Interfaces.Unsigned_32 (Central_Offset));
      return Bytes;
   end AES_Zip;

   ---------------------------------------------------------------------------
   --  A payload big enough to exercise a multi-block AES-CTR keystream and a
   --  non-trivial Deflate stream.
   ---------------------------------------------------------------------------

   function Sample_Payload return Zlib.Byte_Array is
      Result : Zlib.Byte_Array (1 .. 5_000);
   begin
      for I in Result'Range loop
         Result (I) := Zlib.Byte ((I * 37 + I / 3) mod 256);
      end loop;
      return Result;
   end Sample_Payload;

   Password : constant String := "correct horse battery staple";

   ---------------------------------------------------------------------------
   --  Tests.
   ---------------------------------------------------------------------------

   Methods : constant array (1 .. 2) of Natural := [0, 8];

   procedure Test_Writer (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Zlib.Byte;
      Payload : constant Zlib.Byte_Array := Sample_Payload;
      Status : Zlib.Status_Code;
   begin
      for Method in Zlib.ZIP_Method loop
         declare
            Image : Zlib.Byte_Array := Zlib.ZIP (Payload, Entry_Name, Method, Status, Password);
         begin
            Assert (Status = Zlib.Ok and then Image (Image'First + 8) = 99, "AES header");
            Assert (Zlib.Extract_ZIP_External_Entry (Image, Entry_Name, Password, Status) = Payload
                    and then Status = Zlib.Ok, "AE-2 " & Method'Image);
            Assert (Zlib.Extract_ZIP_External_Entry (Image, Entry_Name, "wrong", Status)'Length = 0
                    and then Status in Zlib.Invalid_Password | Zlib.Invalid_Checksum, "AE-2 wrong password");
            Image (Image'First + 59 + Entry_Name'Length) := Image (Image'First + 59 + Entry_Name'Length) xor 1;
            Assert (Zlib.Extract_ZIP_External_Entry (Image, Entry_Name, Password, Status)'Length = 0
                    and then Status = Zlib.Invalid_Checksum, "AE-2 ciphertext tampering");
         end;
      end loop;
      declare
         Empty : constant Zlib.Byte_Array := Zlib.ZIP ([], Entry_Name, Zlib.ZIP_Store, Status, Password);
      begin
         Assert (Status = Zlib.Ok and then Empty /= Zlib.ZIP ([], Entry_Name, Zlib.ZIP_Store, Status, Password)
                 and then Status = Zlib.Ok, "independent AES salts");
         Assert (Zlib.Extract_ZIP_External_Entry (Empty, Entry_Name, Password, Status)'Length = 0
                 and then Status = Zlib.Ok, "encrypted empty entry");
      end;
   end Test_Writer;

   procedure Test_Round_Trip (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Payload : constant Zlib.Byte_Array := Sample_Payload;
   begin
      for Strength in 1 .. 3 loop
         for M in Methods'Range loop
            declare
               Method : constant Natural := Methods (M);
               Image : constant Zlib.Byte_Array :=
                 AES_Zip (Payload, Method, Strength, Password);
               Status : Zlib.Status_Code := Zlib.Ok;
               Decoded : constant Zlib.Byte_Array :=
                 Zlib.Extract_ZIP_External_Entry
                   (Image, Entry_Name, Password, Status);
               Label : constant String :=
                 "strength" & Strength'Image & " method" & Method'Image;
            begin
               Assert (Status = Zlib.Ok,
                       "aes decrypt Ok for " & Label);
               Assert (Decoded = Payload,
                       "aes plaintext byte-exact for " & Label);
            end;
         end loop;
      end loop;
   end Test_Round_Trip;

   procedure Test_Wrong_Password
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Payload : constant Zlib.Byte_Array := Sample_Payload;
      Image : constant Zlib.Byte_Array :=
        AES_Zip (Payload, 8, 3, Password);
      Status : Zlib.Status_Code := Zlib.Ok;
      Decoded : constant Zlib.Byte_Array :=
        Zlib.Extract_ZIP_External_Entry
          (Image, Entry_Name, "wrong password", Status);
   begin
      Assert (Status /= Zlib.Ok,
              "a wrong password must not report Ok");
      Assert (Status = Zlib.Invalid_Password
                or else Status = Zlib.Invalid_Checksum,
              "a wrong password is Invalid_Password or Invalid_Checksum");
      Assert (Decoded'Length = 0, "a wrong password yields no bytes");
   end Test_Wrong_Password;

   procedure Test_No_Password_Needs_One
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Payload : constant Zlib.Byte_Array := Sample_Payload;
      Image : constant Zlib.Byte_Array :=
        AES_Zip (Payload, 0, 3, Password);
      Status : Zlib.Status_Code := Zlib.Ok;
      Decoded : constant Zlib.Byte_Array :=
        Zlib.Extract_ZIP_External_Entry (Image, Entry_Name, "", Status);
   begin
      Assert (Status = Zlib.Password_Required,
              "an AES entry with no password reports Password_Required");
      Assert (Decoded'Length = 0, "no password yields no bytes");
   end Test_No_Password_Needs_One;

   procedure Test_Truncated_Fails_Closed
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Payload : constant Zlib.Byte_Array := Sample_Payload;
      Full  : constant Zlib.Byte_Array := AES_Zip (Payload, 8, 3, Password);
      --  Chop bytes out of the middle of the encrypted body so the central
      --  directory still parses but the authentication code cannot match.
      Cut   : constant Zlib.Byte_Array :=
        Full (Full'First .. Full'First + 60)
        & Full (Full'First + 90 .. Full'Last);
      Status : Zlib.Status_Code := Zlib.Ok;
      Decoded : constant Zlib.Byte_Array :=
        Zlib.Extract_ZIP_External_Entry (Cut, Entry_Name, Password, Status);
   begin
      Assert (Status /= Zlib.Ok, "a mangled AES body must not report Ok");
      Assert (Decoded'Length = 0, "a mangled AES body yields no bytes");
   end Test_Truncated_Fails_Closed;

   procedure Test_Missing_Entry
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Payload : constant Zlib.Byte_Array := Sample_Payload;
      Image : constant Zlib.Byte_Array :=
        AES_Zip (Payload, 0, 3, Password);
      Status : Zlib.Status_Code := Zlib.Ok;
      Decoded : constant Zlib.Byte_Array :=
        Zlib.Extract_ZIP_External_Entry
          (Image, "absent.bin", Password, Status);
   begin
      Assert (Status /= Zlib.Ok, "an absent entry must not report Ok");
      Assert (Decoded'Length = 0, "an absent entry yields no bytes");
   end Test_Missing_Entry;

   procedure Write_File (Path : String; Data : Zlib.Byte_Array) is
      File : Ada.Streams.Stream_IO.File_Type;
      Raw  : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Data'Length));
   begin
      for I in Data'Range loop
         Raw (Ada.Streams.Stream_Element_Offset (I - Data'First + 1)) :=
           Ada.Streams.Stream_Element (Data (I));
      end loop;
      Ada.Streams.Stream_IO.Create
        (File, Ada.Streams.Stream_IO.Out_File, Path);
      Ada.Streams.Stream_IO.Write (File, Raw);
      Ada.Streams.Stream_IO.Close (File);
   end Write_File;

   function Read_File (Path : String) return Zlib.Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
      Size : constant Natural := Natural (Ada.Directories.Size (Path));
      Raw  : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Size));
      Last : Ada.Streams.Stream_Element_Offset := 0;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      Ada.Streams.Stream_IO.Read (File, Raw, Last);
      Ada.Streams.Stream_IO.Close (File);
      return Result : Zlib.Byte_Array (1 .. Natural (Last)) do
         for I in Result'Range loop
            Result (I) :=
              Zlib.Byte (Raw (Ada.Streams.Stream_Element_Offset (I)));
         end loop;
      end return;
   end Read_File;

   --  Exercise the streaming *file* API, which rebuilds a foreign member as a
   --  single-entry image: this proves the 0x9901 extra field survives that
   --  rebuild so the codec bridge can decrypt an AES member read from a file.
   procedure Test_Shifted (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Strings.Unbounded;
      Path : constant String := "obj/prefix.zip";
      Source : constant String := "obj/prefix.source";
      Dest : constant String := "obj/extended.zip";
      Data : constant Zlib.Byte_Array := [1 .. 98_304 => 7];
      Stub : constant Zlib.Byte_Array := [77, 90, 1, 2, 3, 4, 5, 6, 7];
      --  A 64 KiB value puts the ZIP64 record outside the tail window.
      Extension : constant Zlib.Byte_Array (1 .. 65_542) :=
        [1 => 254, 2 => 202, 3 .. 4 => 0, 5 => 1, 6 => 0, others => 42];
      S : Zlib.Status_Code;
   begin
      Write_File (Source, Data);
      for Wide in Boolean loop
         Zlib.ZIP_Files ([To_Unbounded_String (Source)], Path, [To_Unbounded_String ("a")], S, [Zlib.ZIP_Store],
                         Force_ZIP64 => Wide);
         Assert (S = Zlib.Ok, "create archive before inserting prefix");
         declare
            Image : Zlib.Byte_Array := Read_File (Path);
            Cut : constant Natural := Image'Last - 41;
         begin
            if Wide then
               Put32 (Image, Image'Length - 94, Interfaces.Unsigned_32 (44 + Extension'Length));
               Write_File (Path, Stub & Image (1 .. Cut - 1) & Extension & Image (Cut .. Image'Last));
            else
               Write_File (Path, Stub & Image);
            end if;
         end;
         declare
            View : constant Zlib.Byte_Array := Read_File (Path);
         begin
            Assert (Zlib.Extract_ZIP (View, "a", S) = Data and then S = Zlib.Ok, "direct prefixed ZIP image");
            Assert (Zlib.List_Archive_File_Entries (Path, "", S)'Length = 1 and then S = Zlib.Ok,
                    "direct prefixed ZIP listing");
            Zlib.Extract_Archive_File_Entry_To_File (Path, "a", Source, "", S);
            Assert (S = Zlib.Ok and then Read_File (Source) = Data, "direct prefixed ZIP file " & S'Image);
         end;
         if Wide then
            Zlib.Split_ZIP_File (Path, Dest, 65_536, S);
            Assert (S = Zlib.Unsupported_Method and then not Ada.Directories.Exists ("obj/extended.z01"),
                    "oversized ZIP64 end records leave no disks");
         end if;
         Zlib.Split_ZIP_File (Path, Dest, 90_000, S);
         Assert (S = Zlib.Ok, "split prefixed ZIP " & Wide'Image & S'Image);
         declare
            Parts : constant Zlib.Text_Array := Zlib.Discover_Archive_Volumes (Dest, S);
            Last : constant Zlib.Byte_Array := Read_File (Dest);
         begin
            Assert (S = Zlib.Ok and then Parts'Length = 2, "discover prefixed disks");
            Assert (Read_File (To_String (Parts (1))) (5 .. 4 + Stub'Length) = Stub, "preserve prefix");
            if Wide then
               Assert (Last (Last'Last - 41 - Extension'Length .. Last'Last - 42) = Extension,
                       "preserve ZIP64 extension");
            end if;
            Zlib.Extract_ZIP_File_Entry_To_File (Parts, "a", Source, S);
            Assert (S = Zlib.Ok and then Read_File (Source) = Data, "extract shifted member " & S'Image);
            for Part of Parts loop
               Ada.Directories.Delete_File (To_String (Part));
            end loop;
         end;
      end loop;
      Ada.Directories.Delete_File (Path);
      Ada.Directories.Delete_File (Source);
   end Test_Shifted;

   procedure Test_Reordered (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Strings.Unbounded;
      Path : constant String := "obj/order.zip";
      Source : constant String := "obj/order.source";
      Dest : constant String := "obj/small.zip";
      Data : constant Zlib.Byte_Array := [1 .. 380 => 3];
      S : Zlib.Status_Code;
   begin
      Write_File (Source, Data);
      Zlib.ZIP_Files ([1 .. 2 => To_Unbounded_String (Source)], Path,
                      [To_Unbounded_String ("a"), To_Unbounded_String ("b")], S, [1 .. 2 => Zlib.ZIP_Store]);
      Assert (S = Zlib.Ok, "create two stored entries");
      declare
         Bytes : Zlib.Byte_Array := Read_File (Path);
         First, Second : Natural := 0;
      begin
         for I in Bytes'First .. Bytes'Last - 3 loop
            if Bytes (I .. I + 3) = [80, 75, 1, 2] then
               Second := First;
               First := I;
            end if;
         end loop;
         Bytes (Second .. Bytes'Last - 22) := Bytes (First .. Bytes'Last - 22) & Bytes (Second .. First - 1);
         Write_File (Path, Bytes);
      end;
      Zlib.Split_ZIP_File (Path, Dest, 16, S);
      Assert (S = Zlib.Unsupported_Method and then not Ada.Directories.Exists ("obj/small.z01"), "tiny cleanup");
      Zlib.Split_ZIP_File (Path, Dest, 256, S);
      Assert (S = Zlib.Ok, "small reordered disks " & S'Image);
      declare
         Parts : constant Zlib.Text_Array := Zlib.Discover_Archive_Volumes (Dest, S);
         Discovery : constant Zlib.Status_Code := S;
         Items : constant Zlib.Archive_Entry_Array := Zlib.List_ZIP_File_Entries (Parts, S);
      begin
         Assert (Discovery = Zlib.Ok and then Parts'Length > 1, "discover small disks");
         Assert (S = Zlib.Ok and then Items'Length = 2 and then To_String (Items (1).Name) = "b", "order");
         for Item of Items loop
            Zlib.Extract_ZIP_File_Entry_To_File (Parts, To_String (Item.Name), Source, S);
            Assert (S = Zlib.Ok and then Read_File (Source) = Data, "reordered entry");
         end loop;
         for Part of Parts loop
            Ada.Directories.Delete_File (To_String (Part));
         end loop;
      end;
      Ada.Directories.Delete_File (Path);
      Ada.Directories.Delete_File (Source);
   end Test_Reordered;

   procedure Test_Disks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Strings.Unbounded;
      use type Zlib.Text_Array;
      Path : constant String := "obj/disks.zip";
      Source : constant String := "obj/disks.source";
      Dest : constant String := "obj/disks";
      Target : constant String := Dest & "/" & Entry_Name;
      Parts : constant Zlib.Text_Array :=
        [To_Unbounded_String (Path & ".001"), To_Unbounded_String (Path & ".002"), To_Unbounded_String (Path & ".003")];
      Data : constant Zlib.Byte_Array := [1 .. 131_075 => 21];
      S : Zlib.Status_Code;
   begin
      Write_File (Source, Data);
      Zlib.ZIP_Files ([To_Unbounded_String (Source)], Path, [To_Unbounded_String (Entry_Name)], S,
                      [Zlib.ZIP_Store], Force_ZIP64 => True, Password => Password);
      Assert (S = Zlib.Ok, "create forced ZIP64");
      Zlib.Split_ZIP_File (Path, "obj/created.zip", 65_536, S);
      Assert (S = Zlib.Ok, "split forced ZIP64 " & S'Image);
      declare
         Created : constant Zlib.Text_Array := Zlib.Discover_Archive_Volumes ("obj/created.zip", S);
      begin
         Assert (S = Zlib.Ok and then Created'Length = 3, "discover created disks");
         Zlib.Split_ZIP_File (Path, "obj/created.zip", 65_536, S);
         Assert (S = Zlib.Output_File_Error, "refuse to overwrite created disks");
         Zlib.Extract_ZIP_File_Entry_To_File (Created, Entry_Name, "obj/created.out", S, Password);
         Assert (S = Zlib.Ok and then Read_File ("obj/created.out") = Data, "read split AES ZIP64");
         Ada.Directories.Delete_File ("obj/created.out");
         for Part of Created loop
            Ada.Directories.Delete_File (To_String (Part));
         end loop;
      end;
      declare
         Image : constant Zlib.Byte_Array := Read_File (Path);
      begin
         Write_File (To_String (Parts (1)), Image (1 .. 512));
         Write_File (To_String (Parts (2)), Image (513 .. Image'Last - 12));
         Write_File (To_String (Parts (3)), Image (Image'Last - 11 .. Image'Last));
      end;
      Assert (Zlib.Discover_Archive_Volumes (Path & ".001", S) = Parts and then S = Zlib.Ok, "discover segments");
      Assert (Zlib.Discover_Archive_Volumes (Path & ".001", S, 2)'Length = 0
              and then S = Zlib.Insufficient_Memory, "volume count limit");
      Assert (Zlib.List_ZIP_File_Entries (Parts, S)'Length = 1 and then S = Zlib.Ok, "segmented ZIP64");
      Assert (Zlib.List_ZIP_File_Entries (Parts (2 .. 3), S)'Length = 0 and then S /= Zlib.Ok, "missing segment");
      Ada.Directories.Create_Path (Dest);
      Zlib.Extract_ZIP_File_To_Directory (Parts, Dest, S, Password, (Max_Input_Bytes => 10, others => <>));
      Assert (S = Zlib.Insufficient_Memory and then not Ada.Directories.Exists (Target), "combined size");
      Zlib.Extract_ZIP_File_To_Directory (Parts, Dest, S, Password);
      Assert (S = Zlib.Ok and then Read_File (Target) = Data, "segmented encrypted payload " & S'Image);
      for Part of Parts loop
         Ada.Directories.Delete_File (To_String (Part));
      end loop;
      Ada.Directories.Delete_File (Path);
      Ada.Directories.Delete_File (Source);
      Ada.Directories.Delete_File (Target);
      Ada.Directories.Delete_Directory (Dest);
   end Test_Disks;

   procedure Test_Spool (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Zlib.Byte;
      use type Zlib.ZIP_Method;
      use type Interfaces.Unsigned_64;
      Source : constant String := "obj/spool-test.zip";
      Dest : constant String := "obj/spool-test";
      Target : constant String := Dest & "/" & Entry_Name;
      Data : constant Zlib.Byte_Array := [1 .. 131_075 => 42];
      Status : Zlib.Status_Code;
   begin
      Ada.Directories.Create_Path (Dest);
      declare
         use Ada.Strings.Unbounded;
         Paths : constant Zlib.Text_Array := [To_Unbounded_String (Target)];
         Names : constant Zlib.Text_Array := [To_Unbounded_String (Entry_Name)];
         Limit : constant Zlib.Archive_Limits := (Max_Temporary_Bytes => 0, others => <>);
      begin
         Write_File (Target, [42, 43]);
         Write_File (Source, [17]);
         Zlib.ZIP_Files (Paths, Source, Names, Status, [Zlib.ZIP_Store], Limits => Limit);
         Assert (Status = Zlib.Insufficient_Memory and then Read_File (Source) = [17], "ZIP writer spool limit");
         Zlib.Seven_Zip_Files (Paths, Source, Names, Zlib.Seven_Zip_Codec_Deflate, Status, Limits => Limit);
         Assert (Status = Zlib.Insufficient_Memory and then Read_File (Source) = [17], "7z writer spool limit");
      end;
      for Method in Zlib.ZIP_Method loop
         declare
            --  Store forces multiple full encrypted chunks and a partial tail.
            Plain : Zlib.Byte_Array renames Data (1 .. (if Method = Zlib.ZIP_Store then Data'Last else 5_000));
            Image : Zlib.Byte_Array := Zlib.ZIP (Plain, Entry_Name, Method, Status, Password);
         begin
            Assert (Status = Zlib.Ok, "encrypted writer");
            Write_File (Source, Image);
            Write_File (Target, [1]);
            Zlib.Extract_Archive_File_To_Directory (Source, Dest, Password, (Max_Temporary_Bytes => 0,
                                                                            others => <>), Status);
            Assert (Status = Zlib.Insufficient_Memory and then Read_File (Target) = [1], "ZIP spool limit");
            Zlib.Extract_Archive_File_To_Directory
              (Source, Dest, Password, (Max_Memory_Bytes => (if Method = Zlib.ZIP_PPMd then 270 else 48)
                                         * 1_048_576, others => <>), Status);
            Assert (Status = Zlib.Ok and then Read_File (Target) = Plain, "ZIP spool " & Method'Image & Status'Image);
            Image (Image'First + 59 + Entry_Name'Length) := Image (Image'First + 59 + Entry_Name'Length) xor 1;
            Write_File (Source, Image);
            Write_File (Target, [2]);
            Zlib.Extract_Archive_File_Entry_To_File (Source, Entry_Name, Target, Password, Status);
            Assert (Status = Zlib.Invalid_Checksum and then Read_File (Target) = [2], "tampered spool");
         end;
      end loop;
      Write_File (Source, Zlib.Seven_Zip_Stored (Data, Entry_Name, Status));
      Assert (Status = Zlib.Ok, "create stored 7z");
      Zlib.Extract_Archive_File_To_Directory (Source, Dest, "", (Max_Temporary_Bytes => 1, others => <>), Status);
      Assert (Status = Zlib.Insufficient_Memory and then Read_File (Target) = [2], "7z spool limit");
      Zlib.Extract_Archive_File_To_Directory (Source, Dest, "", (Max_Temporary_Bytes => Data'Length,
                                                                others => <>), Status);
      Assert (Status = Zlib.Ok and then Read_File (Target) = Data, "exact 7z spool budget");
      Ada.Directories.Delete_File (Source);
      Ada.Directories.Delete_File (Target);
      Ada.Directories.Delete_Directory (Dest);
   end Test_Spool;

   procedure Test_File_API_Streaming
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Payload   : constant Zlib.Byte_Array := Sample_Payload;
      Zip_Path  : constant String := "obj/zlib-aes-stream.zip";
      Out_Path  : constant String := "obj/zlib-aes-stream.out";
   begin
      Ada.Directories.Create_Path ("obj");
      for Strength in 1 .. 3 loop
         for M in Methods'Range loop
            declare
               Method : constant Natural := Methods (M);
               Status : Zlib.Status_Code := Zlib.Ok;
               Label  : constant String :=
                 "strength" & Strength'Image & " method" & Method'Image;
            begin
               Write_File
                 (Zip_Path, AES_Zip (Payload, Method, Strength, Password));
               Zlib.Extract_Archive_File_Entry_To_File
                 (Zip_Path, Entry_Name, Out_Path, Password, Status);
               Assert (Status = Zlib.Ok,
                       "file-API aes decrypt Ok for " & Label);
               Assert (Read_File (Out_Path) = Payload,
                       "file-API aes plaintext byte-exact for " & Label);
            end;
         end loop;
      end loop;
   end Test_File_API_Streaming;

   overriding function Name
     (T : Test_Case)
      return AUnit.Message_String
   is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib WinZip-AES ZIP reader");
   end Name;

   overriding procedure Register_Tests
     (T : in out Test_Case)
   is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Test_Shifted'Access, "split prefixed ZIP and extensible ZIP64");
      Register_Routine (T, Test_Reordered'Access, "small split ZIP with reversed catalogue");
      Register_Routine (T, Test_Disks'Access, "encrypted ZIP64 spanning three segments");
      Register_Routine (T, Test_Spool'Access, "encrypted streaming and temporary file quotas");
      Register_Routine
        (T, Test_Writer'Access, "WinZip AE-2 writer and authenticated extraction");
      Register_Routine
        (T, Test_Round_Trip'Access,
         "AES-128/192/256 over Stored and Deflate round-trips byte-exact");
      Register_Routine
        (T, Test_Wrong_Password'Access,
         "a wrong password fails closed deterministically");
      Register_Routine
        (T, Test_No_Password_Needs_One'Access,
         "an AES entry with no password reports Password_Required");
      Register_Routine
        (T, Test_Truncated_Fails_Closed'Access,
         "a mangled AES body fails the authentication check");
      Register_Routine
        (T, Test_Missing_Entry'Access,
         "extracting an absent member fails closed");
      Register_Routine
        (T, Test_File_API_Streaming'Access,
         "AES members decrypt through the streaming file API");
   end Register_Tests;

end Zlib_ZIP_AES_Tests;
