with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with AUnit.Assertions; use AUnit.Assertions;
with Interfaces;
with Zlib;

package body Zlib_Cab_Tests is
   package US renames Ada.Strings.Unbounded;

   use type Interfaces.Unsigned_64;
   use type Zlib.Byte_Array;
   use type Zlib.Status_Code;

   --  ---------------------------------------------------------------------
   --  A tiny growable byte buffer used to assemble cabinet fixtures.
   --  ---------------------------------------------------------------------
   type Byte_Buffer is record
      Data : Zlib.Byte_Array (0 .. 65_535) := [others => 0];
      Len  : Natural := 0;
   end record;

   procedure Put_U8 (B : in out Byte_Buffer; Value : Natural) is
   begin
      B.Data (B.Len) := Zlib.Byte (Value mod 256);
      B.Len := B.Len + 1;
   end Put_U8;

   procedure Put_U16 (B : in out Byte_Buffer; Value : Natural) is
   begin
      Put_U8 (B, Value mod 256);
      Put_U8 (B, (Value / 256) mod 256);
   end Put_U16;

   procedure Put_U32 (B : in out Byte_Buffer; Value : Natural) is
   begin
      Put_U16 (B, Value mod 65_536);
      Put_U16 (B, (Value / 65_536) mod 65_536);
   end Put_U32;

   procedure Put_Bytes (B : in out Byte_Buffer; Bytes : Zlib.Byte_Array) is
   begin
      for Byte of Bytes loop
         B.Data (B.Len) := Byte;
         B.Len := B.Len + 1;
      end loop;
   end Put_Bytes;

   procedure Put_Name (B : in out Byte_Buffer; Name : String) is
   begin
      for C of Name loop
         Put_U8 (B, Character'Pos (C));
      end loop;
      Put_U8 (B, 0);   --  NUL terminator
   end Put_Name;

   function To_Bytes (S : String) return Zlib.Byte_Array is
      Result : Zlib.Byte_Array (0 .. S'Length - 1);
   begin
      for I in Result'Range loop
         Result (I) := Zlib.Byte (Character'Pos (S (S'First + I)));
      end loop;
      return Result;
   end To_Bytes;

   function Slice (B : Byte_Buffer) return Zlib.Byte_Array is
     (B.Data (0 .. B.Len - 1));

   --  ---------------------------------------------------------------------
   --  Assemble a single-folder cabinet with two stored/MSZIP members whose
   --  contents concatenate into one CFDATA block.
   --  ---------------------------------------------------------------------
   Name_1    : constant String := "hello.txt";
   Content_1 : constant String := "Hello, world!";
   Name_2    : constant String := "docs/readme";
   Content_2 : constant String := "cabinet";

   function Build_Cab (Use_MSZIP : Boolean; Method : Natural := 0; Part : Natural := 0) return Zlib.Byte_Array is
      Payload : constant Zlib.Byte_Array := To_Bytes (Content_1 & Content_2);

      Block_Status : Zlib.Status_Code := Zlib.Ok;
      Deflated     : constant Zlib.Byte_Array :=
        (if Use_MSZIP
         then Zlib.Deflate_Raw (Payload, Status => Block_Status)
         else [1 .. 0 => 0]);

      --  The CFDATA payload: 'CK' + raw Deflate for MSZIP, verbatim for Store.
      Block_Data : constant Zlib.Byte_Array :=
        (if Use_MSZIP
         then [Zlib.Byte (Character'Pos ('C')), Zlib.Byte (Character'Pos ('K'))]
              & Deflated
         elsif Method = 3 then
           --  LZX, no x86 translation, raw block of 20 bytes and three distances of one.
           [0, 16#30#, 16#40#, 1, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0] & Payload
         elsif Method = 2 then
           --  The upper end of each Quantum interval selects literal zero.
           [1 .. 16 => 255]
         else Payload);

      Cut : constant Natural := Block_Data'First + Block_Data'Length / 2;
      Packed : constant Zlib.Byte_Array :=
        (if Part = 1 then Block_Data (Block_Data'First .. Cut - 1)
         elsif Part = 2 then Block_Data (Cut .. Block_Data'Last) else Block_Data);
      Index : constant Natural := (if Part = 1 then 16#FFFE# elsif Part = 2 then 16#FFFD# else 0);
      Rec_1_Size : constant Natural := 16 + Name_1'Length + 1;
      Rec_2_Size : constant Natural := 16 + Name_2'Length + 1;
      Files_Off  : constant Natural := 36 + 8 + (if Part = 0 then 0 else 4);
      Data_Off   : constant Natural := Files_Off + Rec_1_Size + Rec_2_Size;
      Total      : constant Natural := Data_Off + 8 + Packed'Length;

      B : Byte_Buffer;
   begin
      pragma Assert (Block_Status = Zlib.Ok);
      --  CFHEADER (36 bytes).
      Put_U8 (B, Character'Pos ('M'));
      Put_U8 (B, Character'Pos ('S'));
      Put_U8 (B, Character'Pos ('C'));
      Put_U8 (B, Character'Pos ('F'));
      Put_U32 (B, 0);                       --  reserved1
      Put_U32 (B, Total);                   --  cbCabinet
      Put_U32 (B, 0);                       --  reserved2
      Put_U32 (B, Files_Off);               --  coffFiles
      Put_U32 (B, 0);                       --  reserved3
      Put_U8 (B, 3);                        --  versionMinor
      Put_U8 (B, 1);                        --  versionMajor
      Put_U16 (B, 1);                       --  cFolders
      Put_U16 (B, 2);                       --  cFiles
      Put_U16 (B, (if Part = 1 then 2 elsif Part = 2 then 1 else 0));
      Put_U16 (B, 0);                       --  setID
      Put_U16 (B, Boolean'Pos (Part = 2));
      if Part /= 0 then
         Put_Name (B, "x");
         Put_Name (B, "y");
      end if;

      --  CFFOLDER (8 bytes).
      Put_U32 (B, Data_Off);                --  coffCabStart
      Put_U16 (B, 1);                       --  cCFData
      Put_U16 (B, (case Method is
                      when 2 => 16#1212#,
                      when 3 => 16#0F03#,
                      when others => (if Use_MSZIP then 1 else 0)));  --  typeCompress

      --  CFFILE records.
      Put_U32 (B, Content_1'Length);        --  cbFile
      Put_U32 (B, 0);                       --  uoffFolderStart
      Put_U16 (B, Index);                   --  iFolder
      Put_U16 (B, 0);                       --  date
      Put_U16 (B, 0);                       --  time
      Put_U16 (B, 0);                       --  attribs
      Put_Name (B, Name_1);

      Put_U32 (B, Content_2'Length);        --  cbFile
      Put_U32 (B, Content_1'Length);        --  uoffFolderStart
      Put_U16 (B, Index);                   --  iFolder
      Put_U16 (B, 0);                       --  date
      Put_U16 (B, 0);                       --  time
      Put_U16 (B, 0);                       --  attribs
      Put_Name (B, Name_2);

      --  CFDATA block.
      Put_U32 (B, 0);                       --  csum (unchecked)
      Put_U16 (B, Packed'Length);       --  cbData
      Put_U16 (B, (if Part = 1 then 0 else Payload'Length));          --  cbUncomp
      Put_Bytes (B, Packed);

      return Slice (B);
   end Build_Cab;

   procedure Test_Set (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package IO renames Ada.Streams.Stream_IO;
      use type Zlib.Text_Array;
      Paths : constant Zlib.Text_Array :=
        [US.To_Unbounded_String ("first.cab"), US.To_Unbounded_String ("appendix.cab")];
      S : Zlib.Status_Code;
   begin
      for Method in 0 .. 3 loop
         for I in Paths'Range loop
            declare
               Data : constant Zlib.Byte_Array := Build_Cab (Method = 1, Method, I);
               File : IO.File_Type;
               Chunk : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Data'Length))
                 with Import, Address => Data'Address;
            begin
               IO.Create (File, IO.Out_File, US.To_String (Paths (I)));
               IO.Write (File, Chunk);
               IO.Close (File);
            end;
         end loop;
         Assert (Zlib.Discover_Archive_Volumes ("first.cab", S) = Paths and then S = Zlib.Ok,
                 "discover irregular CAB set by ID and volume index");
         Assert (Zlib.List_CAB_Entries (Paths, S)'Length = 2 and then S = Zlib.Ok, "combined CAB catalogue");
         Assert (Zlib.List_CAB_Entries (Zlib.Text_Array'[Paths (2), Paths (1)], S)'Length = 0
                 and then S = Zlib.Invalid_Header, "reject reversed cabinets");
         Assert (Zlib.Extract_CAB (Paths, Name_2, S) =
                   (if Method = 2 then [1 .. Content_2'Length => 0] else To_Bytes (Content_2))
                 and then S = Zlib.Ok, "split CAB block" & Method'Image);
         declare
            Count : Natural := 0;
            procedure Collect (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
            begin
               Count := Count + Bytes'Length;
               Continue := True;
            end Collect;
         begin
            Zlib.Extract_CAB (Paths, Name_2, Collect'Access, S);
            Assert (S = Zlib.Ok and then Count = Content_2'Length, "CAB stream length");
            Zlib.Extract_CAB (Paths, Name_2, Collect'Access, S, (Max_Output_Bytes => 1, others => <>));
            Assert (S = Zlib.Insufficient_Memory and then Count = Content_2'Length, "CAB output limit");
         end;
      end loop;
      for Path of Paths loop
         Ada.Directories.Delete_File (US.To_String (Path));
      end loop;
   end Test_Set;

   --  ---------------------------------------------------------------------
   --  Routines.
   --  ---------------------------------------------------------------------
   procedure Check_List_And_Extract (Image : Zlib.Byte_Array) is
      Status : Zlib.Status_Code := Zlib.Invalid_Header;
   begin
      declare
         Entries : constant Zlib.Archive_Entry_Array :=
           Zlib.List_CAB_Entries (Image, Status);
      begin
         Assert (Status = Zlib.Ok, "List_CAB_Entries status not Ok");
         Assert (Entries'Length = 2, "expected two catalogued members");
         Assert (US.To_String (Entries (Entries'First).Name) = Name_1,
                 "first member name mismatch");
         Assert (US.To_String (Entries (Entries'First + 1).Name) = Name_2,
                 "second member name mismatch");
         Assert
           (Entries (Entries'First).Uncompressed_Size =
              Interfaces.Unsigned_64 (Content_1'Length),
            "first member size mismatch");
         Assert
           (Entries (Entries'First + 1).Uncompressed_Size =
              Interfaces.Unsigned_64 (Content_2'Length),
            "second member size mismatch");
      end;

      declare
         S1 : Zlib.Status_Code := Zlib.Invalid_Header;
         S2 : Zlib.Status_Code := Zlib.Invalid_Header;
         B1 : constant Zlib.Byte_Array := Zlib.Extract_CAB (Image, Name_1, S1);
         B2 : constant Zlib.Byte_Array := Zlib.Extract_CAB (Image, Name_2, S2);
      begin
         Assert (S1 = Zlib.Ok, "Extract_CAB first status not Ok");
         Assert (S2 = Zlib.Ok, "Extract_CAB second status not Ok");
         Assert (B1 = To_Bytes (Content_1), "first member payload mismatch");
         Assert (B2 = To_Bytes (Content_2), "second member payload mismatch");
      end;
   end Check_List_And_Extract;

   procedure Test_Store_List_And_Extract (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_List_And_Extract (Build_Cab (Use_MSZIP => False));
   end Test_Store_List_And_Extract;

   procedure Test_LZX_Quantum (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      S : Zlib.Status_Code;
      Image : Zlib.Byte_Array := Build_Cab (False, 3);
      Zeros : constant Zlib.Byte_Array (1 .. Content_2'Length) := [others => 0];
   begin
      Check_List_And_Extract (Image);
      Assert (Zlib.Extract_CAB (Build_Cab (False, 2), Name_2, S) = Zeros and then S = Zlib.Ok, "Quantum");
      Image (Image'Last - 34) := 0;
      Assert (Zlib.Extract_CAB (Image, Name_1, S)'Length = 0 and then S = Zlib.Invalid_Header, "LZX type");
   end Test_LZX_Quantum;

   function Split_Cab (Folders : Positive) return Zlib.Byte_Array is
      B : Byte_Buffer;
      Header : constant Zlib.Byte_Array := Build_Cab (False);
      Files : constant Natural := 36 + Folders * 8;
      Start : constant Natural := Files + 34 + Name_1'Length + Name_2'Length;
      A : constant Zlib.Byte_Array := To_Bytes (Content_1);
      C : constant Zlib.Byte_Array := To_Bytes (Content_2);
      Status : Zlib.Status_Code;
      Packed : constant Zlib.Byte_Array := Zlib.Deflate_Raw (C, Status => Status);
      Second : constant Natural := Start + A'Length + 8;
   begin
      Assert (Status = Zlib.Ok, "CAB fixture");
      Put_Bytes (B, Header (0 .. 35));
      B.Data (8) := Zlib.Byte (Second + 8 + (if Folders = 1 then C'Length else Packed'Length + 2));
      B.Data (16) := Zlib.Byte (Files);
      B.Data (26) := Zlib.Byte (Folders);
      Put_U32 (B, Start);
      Put_U16 (B, 3 - Folders);
      Put_U16 (B, 0);
      if Folders = 2 then
         Put_U32 (B, Second);
         Put_U16 (B, 1);
         Put_U16 (B, 1);
      end if;
      Put_Bytes (B, Header (44 .. 44 + Start - Files - 1));
      if Folders = 2 then
         B.Data (Files + 17 + Name_1'Length + 4) := 0;
         B.Data (Files + 17 + Name_1'Length + 8) := 1;
      end if;
      Put_U32 (B, 0);
      Put_U16 (B, A'Length);
      Put_U16 (B, A'Length);
      Put_Bytes (B, A);
      Put_U32 (B, 0);
      Put_U16 (B, (if Folders = 1 then C'Length else Packed'Length + 2));
      Put_U16 (B, C'Length);
      if Folders = 2 then
         Put_Bytes (B, [16#43#, 16#4B#]);
         Put_Bytes (B, Packed);
      else
         Put_Bytes (B, C);
      end if;
      return Slice (B);
   end Split_Cab;

   procedure Test_MSZIP_List_And_Extract (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_List_And_Extract (Build_Cab (Use_MSZIP => True));
      Check_List_And_Extract (Split_Cab (1));
      Check_List_And_Extract (Split_Cab (2));
   end Test_MSZIP_List_And_Extract;

   procedure Test_Missing_Entry (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Image  : constant Zlib.Byte_Array := Build_Cab (Use_MSZIP => True);
      Status : Zlib.Status_Code := Zlib.Ok;
      Bytes  : constant Zlib.Byte_Array :=
        Zlib.Extract_CAB (Image, "no-such-file", Status);
   begin
      Assert (Bytes'Length = 0, "missing entry should yield no bytes");
      Assert (Status /= Zlib.Ok, "missing entry should not report Ok");
   end Test_Missing_Entry;

   procedure Test_Bad_Magic_Rejected (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Image  : Zlib.Byte_Array := Build_Cab (Use_MSZIP => False);
      Status : Zlib.Status_Code := Zlib.Ok;
   begin
      Image (Image'First) := 16#00#;   --  corrupt 'M' of MSCF
      declare
         Entries : constant Zlib.Archive_Entry_Array :=
           Zlib.List_CAB_Entries (Image, Status);
      begin
         Assert (Entries'Length = 0, "bad magic should yield no entries");
         Assert (Status = Zlib.Invalid_Header,
                 "bad magic should be Invalid_Header");
      end;
   end Test_Bad_Magic_Rejected;

   procedure Test_Unsupported_Layout_Rejected
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Image  : Zlib.Byte_Array := Build_Cab (Use_MSZIP => False);
      Status : Zlib.Status_Code := Zlib.Ok;
   begin
      --  cFolders lives at header offset 26; force a multi-folder cabinet.
      Image (Image'First + 26) := 2;
      declare
         Entries : constant Zlib.Archive_Entry_Array :=
           Zlib.List_CAB_Entries (Image, Status);
      begin
         Assert (Entries'Length = 0, "multi-folder should yield no entries");
         Assert (Status = Zlib.Invalid_Header,
                 "overlapping folder table must be rejected");
      end;
   end Test_Unsupported_Layout_Rejected;

   procedure Test_Truncated_Rejected (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Full   : constant Zlib.Byte_Array := Build_Cab (Use_MSZIP => True);
      Image  : constant Zlib.Byte_Array :=
        Full (Full'First .. Full'First + Full'Length / 2);
      Status : Zlib.Status_Code := Zlib.Ok;
      Bytes  : constant Zlib.Byte_Array :=
        Zlib.Extract_CAB (Image, Name_2, Status);
   begin
      Assert (Bytes'Length = 0, "truncated cabinet should yield no bytes");
      Assert (Status /= Zlib.Ok, "truncated cabinet should not report Ok");
   end Test_Truncated_Rejected;

   overriding function Name
     (T : Test_Case)
      return AUnit.Message_String
   is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib Microsoft Cabinet reader");
   end Name;

   overriding procedure Register_Tests
     (T : in out Test_Case)
   is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Test_Set'Access, "split cabinets for all four codecs");
      Register_Routine
        (T, Test_Store_List_And_Extract'Access,
         "stored cabinet catalogue and extraction");
      Register_Routine
        (T, Test_MSZIP_List_And_Extract'Access,
         "MSZIP cabinet catalogue and Deflate extraction");
      Register_Routine
        (T, Test_LZX_Quantum'Access, "LZX and Quantum folder decoding");
      Register_Routine
        (T, Test_Missing_Entry'Access,
         "extracting an absent member fails closed");
      Register_Routine
        (T, Test_Bad_Magic_Rejected'Access,
         "a non-MSCF signature is rejected");
      Register_Routine
        (T, Test_Unsupported_Layout_Rejected'Access,
         "an overlapping folder table is rejected");
      Register_Routine
        (T, Test_Truncated_Rejected'Access,
         "a truncated cabinet fails closed");
   end Register_Tests;

end Zlib_Cab_Tests;
