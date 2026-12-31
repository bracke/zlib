with GNAT.OS_Lib;
with Ada.Environment_Variables;
with Ada.Directories;
with Ada.Unchecked_Deallocation;
with Ada.Strings.Unbounded;
with Ada.Command_Line;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with Interfaces;
with Zlib;

procedure Codec_Interop_Check is
   use Zlib;
   use type Ada.Streams.Stream_Element_Offset;
   package IO renames Ada.Streams.Stream_IO;
   Status : Status_Code;

   Include_RISCV : constant Boolean := Ada.Environment_Variables.Value ("ZLIB_CHECK_RISCV", "1") /= "0";

   procedure Check is
   begin
      if Status /= Ok then
         raise Program_Error with Status'Image;
      end if;
   end Check;

   function Read (Path : String) return Byte_Array is
      File : IO.File_Type;
   begin
      IO.Open (File, IO.In_File, Path);
      return Data : Byte_Array (1 .. Natural (IO.Size (File))) do
         declare
            Bytes : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Data'Length))
              with Import, Address => Data'Address;
            Last : Ada.Streams.Stream_Element_Offset;
         begin
            IO.Read (File, Bytes, Last);
            IO.Close (File);
            if Last /= Bytes'Last then
               raise Program_Error;
            end if;
         end;
      end return;
   end Read;

   --  One 5 GiB RAR7 dictionary, used to copy the first five bytes from
   --  2**32 + 2 bytes back. Only the decoder needs a large buffer.
   procedure Large_RAR (Path : String) is
      use type Interfaces.Unsigned_32;
      use type Interfaces.Unsigned_64;
      subtype U64 is Interfaces.Unsigned_64;
      subtype U32 is Interfaces.Unsigned_32;
      type Image is access Byte_Array;
      procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Image);
      Block : Image := new Byte_Array'(1 .. 270_000 => 0);
      Bits : Natural := 0;
      File : IO.File_Type;
      H : Byte_Array (1 .. 80);
      P : Positive := 2;
      Count : U64 := 0;
      procedure Verify (Data : Byte_Array; Continue : in out Boolean) is
      begin
         for B of Data loop
            if B /= (if Count = 0 or else Count = 2 ** 32 + 2 then 65 else 0) then
               raise Program_Error with "RAR7 mismatch at" & Count'Image;
            end if;
            Count := Count + 1;
         end loop;
         Continue := True;
      end Verify;
      procedure Write (Data : Byte_Array) is
         Raw : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Data'Length))
           with Import, Address => Data'Address;
      begin
         IO.Write (File, Raw);
      end Write;
      procedure Vint (Value : U64) is
         V : U64 := Value;
      begin
         loop
            H (P) := Byte (V mod 128 + (if V >= 128 then 128 else 0));
            V := V / 128;
            P := P + 1;
            exit when V = 0;
         end loop;
      end Vint;
      procedure Header is
         CRC : U32 := U32'Last;
      begin
         H (1) := Byte (P - 2);
         for B of H (1 .. P - 1) loop
            CRC := CRC xor U32 (B);
            for I in 1 .. 8 loop
               CRC := Interfaces.Shift_Right (CRC, 1) xor (if (CRC and 1) = 1 then 16#EDB88320# else 0);
            end loop;
         end loop;
         for I in 1 .. 4 loop
            Write ([Byte ((not CRC) and 255)]);
            CRC := Interfaces.Shift_Right (CRC, 8);
         end loop;
         Write (H (1 .. P - 1));
         P := 2;
      end Header;
      procedure Put (Value, Width : Natural) is
      begin
         for I in reverse 0 .. Width - 1 loop
            if Value / 2 ** I mod 2 = 1 then
               Block (Bits / 8 + 1) := Block (Bits / 8 + 1) or Byte (128 / 2 ** (Bits mod 8));
            end if;
            Bits := Bits + 1;
         end loop;
      end Put;
   begin
      for I in 0 .. 19 loop
         Put ((if I < 4 then 2 else 0), 4);
      end loop;
      for I in 0 .. 445 loop
         Put ((case I is
                  when 0 | 65 | 257 => 2,
                  when 262 | 305 => 3,
                  when 306 | 370 | 386 | 387 => 1,
                  when others => 0), 2);
      end loop;
      Put (1, 2);
      Put (0, 2);
      Put (7, 3);
      Put (510, 9);
      Put (0, 1);
      for I in 2 .. 2 ** 20 loop
         Put (2, 2);
      end loop;
      Put (6, 3);
      Put (1, 1);
      Put (0, 27);
      Put (1, 1);
      declare
         Size : constant Natural := (Bits + 7) / 8;
         Flags : constant Byte := Byte (16#D0# + (Bits - 1) mod 8);
         B1 : constant Byte := Byte (Size mod 256);
         B2 : constant Byte := Byte (Size / 256 mod 256);
         B3 : constant Byte := Byte (Size / 65_536);
      begin
         IO.Create (File, IO.Out_File, Path);
         Write ([82, 97, 114, 33, 26, 7, 1, 0]);
         Vint (1);
         Vint (0);
         Vint (0);
         Header;
         Vint (2);
         Vint (2);
         Vint (U64 (Size + 5));
         Vint (4);
         Vint (2 ** 32 + 7);
         Vint (32);
         H (P .. P + 3) := [16#E3#, 16#6C#, 16#86#, 16#E5#];
         P := P + 4;
         Vint (1 + 128 + 15 * 1024 + 8 * 32_768);
         Vint (0);
         Vint (1);
         Vint (120);
         Header;
         Write ([Flags, 16#5A# xor Flags xor B1 xor B2 xor B3, B1, B2, B3]);
         Write (Block (1 .. Size));
         Vint (5);
         Vint (0);
         Vint (0);
         Header;
         IO.Close (File);
      end;
      Free (Block);
      Extract_Rar_File_Entry (Path, "x", Verify'Access, Status);
      Check;
      if Count /= 2 ** 32 + 7 then
         raise Program_Error with "RAR7 length";
      end if;
      Ada.Text_IO.Put_Line ("RAR7 match beyond 4 GiB passed");
   end Large_RAR;

   procedure Check_Volumes is
      use Ada.Command_Line;
      Multiple : constant Boolean := Argument (1) /= "--rar";
      Skip : constant Natural := (if Argument (1) = "--rar-secure" then 4 else 3);
      Paths : Text_Array (1 .. (if Multiple then Argument_Count - Skip else 1));
      Name : constant String := Argument (if Multiple then 2 else 3);
      Expected : constant Byte_Array := Read (Argument (if Multiple then 3 else 4));
      Password : constant String := (if Skip = 4 then Argument (4)
                                     elsif not Multiple and then Argument_Count = 5 then Argument (5) else "");
      Offset : Natural := 0;
      procedure Compare (Data : Byte_Array; Continue : in out Boolean) is
      begin
         if Data'Length > Expected'Length - Offset
           or else Data /= Expected (Offset + 1 .. Offset + Data'Length)
         then
            raise Program_Error with "RAR output mismatch";
         end if;
         Offset := Offset + Data'Length;
         Continue := True;
      end Compare;
   begin
      for I in Paths'Range loop
         Paths (I) := Ada.Strings.Unbounded.To_Unbounded_String (Argument (if Multiple then I + Skip else 2));
      end loop;
      if Argument (1) = "--zip-parts" then
         declare
            Target : constant String := Argument (3) & ".out";
         begin
            if Paths'Length = 1 and then Extract_ZIP (Read (Argument (4)), Name, Status) /= Expected then
               raise Program_Error with "in-memory ZIP bytes " & Status'Image;
            end if;
            if Discover_Archive_Volumes (Argument (4), Status) /= Paths then
               raise Program_Error with "ZIP volume discovery";
            end if;
            Check;
            if List_ZIP_File_Entries (Paths, Status)'Length = 0 then
               raise Program_Error with "ZIP catalogue " & Status'Image;
            end if;
            Check;
            Extract_ZIP_File_Entry_To_File (Paths, Name, Target, Status);
            Check;
            if Read (Target) /= Expected then
               raise Program_Error with "split ZIP bytes";
            end if;
         end;
         return;
      elsif Argument (1) = "--cab-parts" then
         if List_CAB_Entries (Paths, Status)'Length = 0 then
            raise Program_Error with "CAB listing " & Status'Image;
         end if;
         Check;
         if Extract_CAB (Paths, Name, Status) /= Expected then
            raise Program_Error with "CAB output mismatch " & Status'Image;
         end if;
         Check;
         return;
      end if;
      if List_Rar_File_Entries (Paths, Status, Password)'Length = 0 then
         raise Program_Error with "RAR listing " & Status'Image;
      end if;
      Check;
      Extract_Rar_File_Entry (Paths, Name, Compare'Access, Status, Password);
      Check;
      if Offset /= Expected'Length then
         raise Program_Error with "RAR output size";
      elsif Password /= "" then
         Offset := 0;
         Extract_Rar_File_Entry (Paths, Name, Compare'Access, Status, "intentionally wrong");
         if Status = Ok or else Offset /= 0 then
            raise Program_Error with "RAR accepted incorrect password";
         end if;
      end if;
   end Check_Volumes;

   procedure Check_Count (Target : String) is
      use Ada.Strings.Unbounded;
      type Name_List is access Text_Array;
      procedure Free is new Ada.Unchecked_Deallocation (Text_Array, Name_List);
      Names : Name_List := new Text_Array (1 .. 65_536);
      Count : Natural;
      Capped : Boolean;

      function Has_ZIP64_Locator return Boolean is
         use type IO.Count;
         use type Ada.Streams.Stream_Element_Array;
         File : IO.File_Type;
         Signature : Ada.Streams.Stream_Element_Array (1 .. 4);
         Last : Ada.Streams.Stream_Element_Offset;
      begin
         --  These archives have no comment. A ZIP64 locator, when present,
         --  occupies the 20 bytes preceding the 22-byte classic end record.
         IO.Open (File, IO.In_File, Target);
         IO.Read (File, Signature, Last, From => IO.Size (File) - 41);
         IO.Close (File);
         return Last = Signature'Last and then Signature = [16#50#, 16#4B#, 6, 7];
      end Has_ZIP64_Locator;
   begin
      for I in Names'Range loop
         Names (I) := To_Unbounded_String ("folder" & I'Image);
      end loop;
      for Size in 65_534 .. 65_536 loop
         ZIP_Files ([], Target, [], Status, Methods => [], Directory_Names => Names (1 .. Size),
                    Limits => (Max_Entries => Size, others => <>));
         Check;
         Count_ZIP_File_Entries (Target, Count, Capped, Status);
         Check;
         if Size = 65_536 and then List_ZIP_File_Entries ([To_Unbounded_String (Target)], Status)'Length /= Size then
            raise Program_Error with "ZIP64 windowed listing";
         end if;
         Check;
         if Capped or else Count /= Size or else Has_ZIP64_Locator /= (Size >= 65_535) then
            raise Program_Error with "ZIP64 count transition" & Size'Image;
         end if;
      end loop;
      Free (Names);
   exception
      when others =>
         Free (Names);
         raise;
   end Check_Count;

   procedure Check_Backpressure (Format : Stream_Format) is
      use type Interfaces.Unsigned_64;
      Size : constant := 131_087;
      Position, Delivered : Natural := 0;
      Usage : Codec_Usage;
      Stop, Fail : Boolean := False;
      procedure Read_Part (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Size - Position, Natural'Min (Bytes'Length, 1 + Position mod 509));
         for I in 1 .. Count loop
            Bytes (Bytes'First + I - 1) := Byte (Position mod 251);
            Position := Position + 1;
         end loop;
      end Read_Part;
      procedure Sink (Bytes : Byte_Array; Continue : in out Boolean) is
         Before : constant Natural := Position;
      begin
         if Position > 0 and then Delivered < 64 then
            delay 0.001;
            if Before /= Position or else Position >= Size then
               raise Program_Error with "input read ahead during callback " & Format'Image;
            end if;
            if Fail then
               raise Storage_Error;
            end if;
            Stop := True;
         end if;
         Delivered := Delivered + Bytes'Length;
         Continue := True;
      end Sink;
      function Cancel return Boolean is (Stop);
   begin
      for Inject in Boolean loop
         Position := 0;
         Delivered := 0;
         Stop := False;
         Fail := Inject;
         Process_Stream (Format, True, Read_Part'Access, Sink'Access, (Max_Input_Bytes => Size, others => <>),
                         Usage, Status, Workers => 2, Cancel => Cancel'Access);
         if Status /= (if Inject then Insufficient_Memory else Cancelled)
           or else Usage.Reserved_Bytes /= 0 or else Position >= Size
           or else Usage.Output_Bytes /= Interfaces.Unsigned_64 (Delivered)
         then
            raise Program_Error with "worker cleanup " & Format'Image & " " & Status'Image;
         end if;
      end loop;
   end Check_Backpressure;

   procedure Check_Boundaries is
      use type Interfaces.Unsigned_32;
      State : Interfaces.Unsigned_32 := 16#49A3_83C1#;
      Sizes : constant array (Positive range <>) of Natural :=
        [0, 1, 4, 11, 12, 15, 16, 20, 255, 256, 257, 65_535, 65_536, 65_537, 131_073];
   begin
      for Size of Sizes loop
         declare
            function Generate return Byte_Array is
            begin
               return Data : Byte_Array (17 .. 16 + Size) do
                  for B of Data loop
                     State := State * 1_664_525 + 1_013_904_223;
                     B := Byte (Interfaces.Shift_Right (State, 24));
                  end loop;
               end return;
            end Generate;
            Input : constant Byte_Array := Generate;
         begin
            for Empty in Boolean loop
               declare
                  Dict : constant Byte_Array := (if Empty then [] else Input);
                  Packed : constant Byte_Array := Deflate_With_Dictionary (Input, Dict, Auto, Status);
               begin
                  Check;
                  if Packed'Length > Deflate_Bound (Size) then
                     raise Program_Error with "dictionary bound" & Size'Image;
                  end if;
                  if Inflate_With_Dictionary (Packed, Dict, Status) /= Input then
                     raise Program_Error with "dictionary round trip" & Size'Image;
                  end if;
                  Check;
               end;
            end loop;
            for Linked in Boolean loop
               declare
                  Image : constant Byte_Array := LZ4_Compress
                    (Input, Status, (Linked, not Linked, True, Interfaces.Unsigned_64 (Size)));
               begin
                  Check;
                  if LZ4 (Image, Status, Size) /= Input then
                     raise Program_Error with "LZ4 boundary" & Size'Image;
                  end if;
                  Check;
                  if Size > 0 and then LZ4 (Image, Status, Size - 1)'Length /= 0 then
                     raise Program_Error with "LZ4 limit" & Size'Image;
                  end if;
               end;
            end loop;
            declare
               Image : constant Byte_Array := Brotli_Compress (Input, Status);
            begin
               Check;
               if Brotli (Image, Status, Size) /= Input then
                  raise Program_Error with "Brotli boundary" & Size'Image;
               end if;
               Check;
               if Size > 0 and then Brotli (Image, Status, Size - 1)'Length /= 0 then
                  raise Program_Error with "Brotli limit" & Size'Image;
               end if;
            end;
         end;
      end loop;
   end Check_Boundaries;

   procedure Check_Brotli (Prefix : String) is
      use type Interfaces.Unsigned_32;
      State : Interfaces.Unsigned_32 := 122;
      Data : Byte_Array (1 .. 4_096) := [others => 0];
      File : IO.File_Type;
      procedure Save (Name : String; B : Byte_Array) is
         View : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (B'Length))
           with Import, Address => B'Address;
      begin
         IO.Create (File, IO.Out_File, Prefix & Name);
         IO.Write (File, View);
         IO.Close (File);
      end Save;
   begin
      for I in Data'Range loop
         State := State * 1_664_525 + 1_013_904_223;
         Data (I) := Byte (Natural (Interfaces.Shift_Right (State, 30))
                             + 4 * (if I = 1 then 0 else Natural (Data (I - 1) and 1)));
      end loop;
      declare
         Text : constant String := "document.getElementById(";
         Word : Byte_Array (Text'Range);
      begin
         for I in Text'Range loop
            Word (I) := Character'Pos (Text (I));
         end loop;
         declare
            Encoded : constant Byte_Array := Brotli_Compress (Word, Status);
         begin
            Check;
            if Encoded'Length >= Word'Length or else Brotli (Encoded, Status, Word'Length) /= Word then
               raise Program_Error with "Brotli static dictionary";
            end if;
            Check;
            Save ("word", Word);
            Save ("word.br", Encoded);
         end;
      end;
      Save ("context", Data);
      for Window in Brotli_Window_Log loop
         declare
            Encoded : constant Byte_Array := Brotli_Compress (Data, Status, Window);
         begin
            Check;
            if Encoded'Length >= Data'Length or else Brotli (Encoded, Status, Data'Length) /= Data then
               raise Program_Error with "Brotli context window" & Window'Image;
            end if;
            Check;
            Save ("context.br" & Window'Image, Encoded);
         end;
      end loop;
   end Check_Brotli;

   procedure Check_XZ_Errors is
      use Interfaces;
      Plain : constant Byte_Array := [1, 2, 3, 4];
      Filter : constant XZ_Filter_Kind := (if Include_RISCV then XZ_RISCV else XZ_Thumb);
      Image : constant Byte_Array := XZ_LZMA2 (Plain, [(Filter, 1, 2)], XZ_CRC32, Status);
      Block : constant Natural := Image'First + 12;
      Footer : constant Natural := Image'Last - 11;
      Data : Byte_Array := Image;

      --  Repair checksums independently so each test reaches the intended field.
      procedure Repair (First, Last, Target : Natural) is
         CRC : Unsigned_32 := Unsigned_32'Last;
      begin
         for B of Data (First .. Last) loop
            CRC := CRC xor Unsigned_32 (B);
            for Bit in 1 .. 8 loop
               CRC := Shift_Right (CRC, 1) xor (if (CRC and 1) = 0 then 0 else 16#EDB8_8320#);
            end loop;
         end loop;
         for I in 0 .. 3 loop
            Data (Target + I) := Byte (Shift_Right (not CRC, 8 * I) and 255);
         end loop;
      end Repair;

      procedure Reject (Expected : Status_Code; Label : String) is
      begin
         if XZ (Data, Plain'Length, Status)'Length /= 0 or else Status /= Expected then
            raise Program_Error with Label & " returned " & Status'Image;
         end if;
         Data := Image;
      end Reject;

      procedure Reject_Header (Offset : Natural; Value : Byte; Expected : Status_Code) is
         End_Pos : constant Natural := Block + 4 * Natural (Image (Block));
      begin
         Data (Block + Offset) := Value;
         Repair (Block, End_Pos - 1, End_Pos);
         Reject (Expected, "XZ block header field" & Offset'Image);
      end Reject_Header;
   begin
      Check;
      Reject_Header (1, 5, Invalid_Header);           --  Reserved flag
      Reject_Header (2, 12, Unsupported_Method);      --  Unknown filter
      Reject_Header (2, 16#21#, Unsupported_Method); --  LZMA2 before last filter
      Reject_Header (3, 3, Unsupported_Method);       --  Invalid BCJ property size
      Reject_Header (4, 1, Unsupported_Method);       --  Misaligned BCJ origin
      Reject_Header (10, 41, Unsupported_Method);     --  Reserved dictionary size
      Reject_Header (11, 1, Invalid_Header);          --  Nonzero padding
      Data (Block + 3) := 0;
      Reject_Header (2, 16#8B#, Invalid_Header);      --  Overlong filter ID
      Data (Footer - 7) := Data (Footer - 7) xor 1;
      Repair (Footer - 8, Footer - 5, Footer - 4);
      Reject (Invalid_Header, "XZ index count");
      Data (Footer + 4) := 0;
      Repair (Footer + 4, Footer + 9, Footer);
      Reject (Invalid_Header, "XZ backward size");
      Data (Footer + 9) := 4;
      Repair (Footer + 4, Footer + 9, Footer);
      Reject (Invalid_Header, "XZ footer flags");
      Data (Footer) := Data (Footer) xor 1;
      Reject (Invalid_Checksum, "XZ footer checksum");
   end Check_XZ_Errors;

   procedure Check_Chain is
      use Ada.Command_Line;
      Plain : constant Byte_Array := Read (Argument (2));
      Expected : constant Byte_Array := Plain & Plain & Plain & Plain;
      Reference : constant Byte_Array := Read (Argument (3));
      Filters : XZ_Filter_Array (1 .. Argument_Count - 4);
      File : IO.File_Type;
   begin
      if XZ (Reference, Expected'Length, Status) /= Expected then
         raise Program_Error with "reference chain mismatch " & Status'Image;
      end if;
      Check;
      for I in Filters'Range loop
         Filters (I) := (Kind => XZ_Filter_Kind'Value (Argument (4 + I)), others => <>);
      end loop;
      IO.Create (File, IO.Out_File, Argument (4));
      for Integrity in XZ_Check loop
         declare
            Encoded : constant Byte_Array := XZ_LZMA2 (Plain, Filters, Integrity, Status);
            Bytes : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Encoded'Length))
              with Import, Address => Encoded'Address;
         begin
            Check;
            IO.Write (File, Bytes);
         end;
      end loop;
      IO.Close (File);
   end Check_Chain;

   procedure Check_XZ_Batch (Image, Plain : Byte_Array) is
      Cursor, Received : Natural := 0;
      Total : Interfaces.Unsigned_64;
      procedure Supply (Data : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Data'Length, Image'Length - Cursor);
         Data (Data'First .. Data'First + Count - 1) := Image (Cursor + 1 .. Cursor + Count);
         Cursor := Cursor + Count;
      end Supply;
      procedure Consume (Data : Byte_Array; Continue : in out Boolean) is
      begin
         if Plain (Received + 1 .. Received + Data'Length) /= Data then
            raise Program_Error with "parallel XZ callback mismatch";
         end if;
         Received := Received + Data'Length;
         Continue := True;
      end Consume;
   begin
      XZ_Decompress_Stream (Supply'Access, Consume'Access, Plain'Length, Total, Status, Workers => 3);
      Check;
      if Received /= Plain'Length or else Natural (Total) /= Received then
         raise Program_Error with "parallel XZ output size";
      end if;
   end Check_XZ_Batch;

   procedure Check_Files is
      Source : constant String := Ada.Command_Line.Argument (1);
      Target : constant String := Ada.Command_Line.Argument (2);
      Plain : constant Byte_Array := Read (Source);
   begin
      if Ada.Command_Line.Argument_Count = 3 then
         declare
            Path : constant String := Ada.Command_Line.Argument (3);
            Image : constant Byte_Array := Read (Path);
         begin
            if Path'Length >= 5 and then Path (Path'Last - 4 .. Path'Last) = ".lzma" then
               if LZMA_Alone (Image, Status, Plain'Length) /= Plain then
                  raise Program_Error with "reference LZMA mismatch " & Status'Image;
               end if;
            elsif Path'Length >= 4 and then Path (Path'Last - 3 .. Path'Last) = ".zip" then
               if Extract_ZIP (Image, "data", Status) /= Plain then
                  raise Program_Error with "reference ZIP mismatch " & Status'Image;
               end if;
            elsif XZ_Read_File_Range (Path, 0, Plain'Length, Status, Workers => 2) /= Plain or else Status /= Ok then
               raise Program_Error with "XZ file range mismatch " & Status'Image;
            elsif XZ (Image, Plain'Length, Status, Workers => 2) /= Plain then
               raise Program_Error with "indexed XZ mismatch " & Status'Image;
            elsif XZ_Read_Range (Image, 0, Plain'Length, Status, Workers => 2) /= Plain then
               raise Program_Error with "XZ range mismatch " & Status'Image;
            elsif XZ (Image, Plain'Length, Status) /= Plain then
               raise Program_Error with "reference XZ mismatch " & Status'Image;
            else
               Check;
               Check_XZ_Batch (Image, Plain);
            end if;
            Check;
         end;
         return;
      end if;
      declare
         Encoded : constant Byte_Array := LZMA_Alone_Compress (Plain, Status);
         Bytes : constant Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Encoded'Length))
           with Import, Address => Encoded'Address;
         File : IO.File_Type;
      begin
         Check;
         IO.Create (File, IO.Out_File, Target & "native.lzma");
         IO.Write (File, Bytes);
         IO.Close (File);
      end;
      declare
         File : IO.File_Type;
         Offset : Natural := 0;
         procedure Supply (B : out Byte_Array; N : out Natural) is
         begin
            N := Natural'Min (B'Length, Plain'Length - Offset);
            B (B'First .. B'First + N - 1) := Plain (1 + Offset .. Offset + N);
            Offset := Offset + N;
         end Supply;
         procedure Save (B : Byte_Array) is
            Bytes : constant Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (B'Length))
              with Import, Address => B'Address;
         begin
            IO.Write (File, Bytes);
         end Save;
      begin
         IO.Create (File, IO.Out_File, Target & "stream.lzma");
         LZMA_Alone_Compress_Stream (Supply'Access, Save'Access, Status);
         Check;
         IO.Close (File);
         IO.Create (File, IO.Out_File, Target & "graph.7z");
         Save (Seven_Zip_Compress_Graph
           (Plain, "data", [(Seven_Zip_Graph_LZMA2, 1), (Seven_Zip_Graph_BCJ2, 1)], [(1, 0)], Status));
         Check;
         IO.Close (File);
      end;
      Check_Brotli (Target);
      Deflate_File_With_Dictionary_Streaming (Source, Target & "dictionary.z", 1 & Plain, Auto, Status);
      Check;
      for Format in Stream_Format loop
         Compress_File (Format, Source, Target & Format'Image, Interfaces.Unsigned_64 (Plain'Length), Status);
         Check;
      end loop;
      Compress_File
        (LZ4_Frame, Source, Target & "LZ4_LINKED", Interfaces.Unsigned_64 (Plain'Length), Status,
         Options => (True, False, True, Interfaces.Unsigned_64 (Plain'Length)));
      Check;
      for Kind in XZ_Filter_Kind when Include_RISCV or else Kind /= XZ_RISCV loop
         declare
            Offset : constant Interfaces.Unsigned_32 := (if Kind = XZ_Delta then 0 else 16#1234_5000#);
            Encoded : constant Byte_Array := XZ_LZMA2 (Plain, [(Kind, 4, Offset)], XZ_SHA256, Status);
            Bytes : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Encoded'Length))
              with Import, Address => Encoded'Address;
            File : IO.File_Type;
         begin
            Check;
            if XZ (Encoded, Plain'Length, Status) /= Plain then
               raise Program_Error with Kind'Image & " round trip";
            end if;
            Check;
            IO.Create (File, IO.Out_File, Target & Kind'Image & ".xz");
            IO.Write (File, Bytes);
            IO.Close (File);
         end;
      end loop;
      for Method in ZIP_Method loop
         ZIP_File (Source, Target & "aes-" & Method'Image & ".zip", "data", Method, Status, "validation");
         Check;
         Extract_Archive_File_Entry_To_File
           (Target & "aes-" & Method'Image & ".zip", "data", Target & "out", "validation", Status);
         Check;
         if Read (Target & "out") /= Plain then
            raise Program_Error with Method'Image & " encrypted extraction";
         end if;
         ZIP_File (Source, Target & Method'Image & ".zip", "data", Method, Status);
         if Status /= Ok then
            raise Program_Error with Method'Image & " write " & Status'Image;
         end if;
         Extract_Archive_File_Entry_To_File (Target & Method'Image & ".zip", "data", Target & "out", "", Status);
         if Status /= Ok or else Read (Target & "out") /= Plain then
            raise Program_Error with Method'Image & " streamed extraction " & Status'Image;
         end if;
         if Extract_ZIP (Read (Target & Method'Image & ".zip"), "data", Status) /= Plain then
            raise Program_Error with Method'Image & Status'Image;
         end if;
         Check;
      end loop;
      declare
         use Ada.Strings.Unbounded;
         Paths : constant Text_Array := [1 .. 2 => To_Unbounded_String (Source)];
         Names : constant Text_Array := [To_Unbounded_String ("one"), To_Unbounded_String ("two")];
      begin
         ZIP_Files (Paths, Target & "aes-mixed.zip", Names, Status, [ZIP_Deflate, ZIP_BZip2],
                    Force_ZIP64 => True, Workers => 2, Password => "validation");
         Check;
         for Codec in Seven_Zip_Codec_Method loop
            Seven_Zip_Files (Paths, Target & Codec'Image & ".7z", Names, Codec, Status, Workers => 2);
            Check;
         end loop;
         Seven_Zip_LZMA_Solid_Files (Paths, Target & "solid-lzma.7z", Names, Status);
         Check;
         Seven_Zip_LZMA2_Solid_Files (Paths, Target & "solid-lzma2.7z", Names, Status);
         Check;
         Seven_Zip_PPMd_Solid_Files (Paths, Target & "solid-ppmd.7z", Names, Status);
         Check;
      end;
      Ada.Text_IO.Put_Line ("Native archive checks passed.");
   end Check_Files;
begin
   if Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "--rar7" then
      Large_RAR (Ada.Command_Line.Argument (2));
      return;
   elsif Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) = "--encrypted" then
      Extract_Archive_File_To_Directory
        (Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3), Ada.Command_Line.Argument (4), Status);
      Check;
      return;
   elsif Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) in "--swap2" | "--swap4" then
      declare
         Filter : constant Seven_Zip_Filter_Method :=
           (if Ada.Command_Line.Argument (1) = "--swap2" then Seven_Zip_Filter_Swap2 else Seven_Zip_Filter_Swap4);
         Archive : constant Byte_Array := Seven_Zip_Filtered
           (Read (Ada.Command_Line.Argument (2)), Ada.Command_Line.Argument (4), Filter, Seven_Zip_Codec_LZMA2, Status);
         View : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Archive'Length))
           with Import, Address => Archive'Address;
         File : IO.File_Type;
      begin
         Check;
         IO.Create (File, IO.Out_File, Ada.Command_Line.Argument (3));
         IO.Write (File, View);
         IO.Close (File);
      end;
      return;
   elsif Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) = "--write-encrypted" then
      declare
         Password : constant String := Ada.Command_Line.Argument (4);
         Data : constant Byte_Array :=
           Seven_Zip_LZMA_Encrypted (Read (Ada.Command_Line.Argument (2)), "tail", Password, Status);
      begin
         Check;
         declare
            Archive : constant Byte_Array := Encrypt_Seven_Zip_Header (Data, Password, Status);
            View : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Archive'Length))
              with Import, Address => Archive'Address;
            File : IO.File_Type;
         begin
            Check;
            IO.Create (File, IO.Out_File, Ada.Command_Line.Argument (3));
            IO.Write (File, View);
            IO.Close (File);
         end;
      end;
      return;
   elsif Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "--link-chain" then
      declare
         use Ada.Strings.Unbounded;
         Paths : constant Text_Array :=
           [To_Unbounded_String ("earlier"), To_Unbounded_String ("file"),
            To_Unbounded_String ("first"), To_Unbounded_String ("second")];
      begin
         Seven_Zip_Files (Paths, Ada.Command_Line.Argument (2), Paths, Seven_Zip_Codec_LZMA2, Status);
         Check;
      end;
      return;
   elsif Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "--rename-parent" then
      declare
         Moved : Boolean := False;
         function Change_Parent return Boolean is
         begin
            if not Moved and then Ada.Directories.Exists ("out/sub") then
               Ada.Directories.Rename ("out/sub", "out/original");
               Ada.Directories.Rename ("out/replacement", "out/sub");
               Moved := True;
            end if;
            return False;
         end Change_Parent;
      begin
         Extract_Archive_File_To_Directory (Ada.Command_Line.Argument (2), "out", "", Change_Parent'Access, Status);
         Check;
         if not Moved then
            raise Program_Error with "output parent was never changed";
         end if;
      end;
      return;
   elsif Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) in "--posix-zip" | "--posix-7z"
   then
      declare
         use Ada.Strings.Unbounded;
         Root : constant String := Ada.Command_Line.Argument (2);
         Target : constant String := Ada.Command_Line.Argument (3);
         Dest : constant String := Ada.Command_Line.Argument (4);
         Names : constant Text_Array := [To_Unbounded_String ("file"), To_Unbounded_String ("other")];
         Paths : constant Text_Array :=
           [To_Unbounded_String (Root & "/file"), To_Unbounded_String (Root & "/other")];
      begin
         if Ada.Command_Line.Argument (1) = "--posix-zip" then
            ZIP_Files (Paths, Target, Names, Status, [1 .. 2 => ZIP_Deflate], Preserve_POSIX => True);
         else
            Seven_Zip_Files (Paths, Target, Names, Seven_Zip_Codec_LZMA2, Status, Preserve_POSIX => True);
         end if;
         Check;
         Extract_Archive_File_To_Directory (Target, Dest, "", Status);
         Check;
         declare
            Items : constant Archive_Entry_Array := List_Archive_File_Entries (Target, "", Status);
            Image : constant Archive_Entry_Array := List_Archive_Entries (Read (Target), "", Status);
         begin
            Check;
            if Items /= Image or else Items'Length /= 2 or else Index (Items (1).Metadata, "posix=") = 0 then
               raise Program_Error with "missing or inconsistent POSIX metadata";
            end if;
            Restore_POSIX_Attributes (Dest, Items, Status);
            Check;
         end;
      end;
      return;
   elsif Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) = "--entry" then
      Extract_Archive_File_Entry_To_File
        (Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3), Ada.Command_Line.Argument (4), "", Status);
      Check;
      return;
   elsif Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) = "--write-zip" then
      ZIP_File (Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3),
                Ada.Command_Line.Argument (4), ZIP_Deflate, Status);
      Check;
      return;
   elsif Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) = "--group-7z" then
      Seven_Zip_Files
        ([Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (2))],
         Ada.Command_Line.Argument (3), [Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (4))],
         Seven_Zip_Codec_LZMA2, Status);
      Check;
      return;
   elsif Ada.Command_Line.Argument_Count = 4 and then Ada.Command_Line.Argument (1) = "--write-7z" then
      Seven_Zip_LZMA_File (Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3),
                           Ada.Command_Line.Argument (4), Status);
      Check;
      return;
   elsif Ada.Command_Line.Argument_Count = 3 and then Ada.Command_Line.Argument (1) = "--split" then
      Split_ZIP_File (Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3), 65_536, Status);
      Check;
      return;
   elsif Ada.Command_Line.Argument_Count = 3 and then Ada.Command_Line.Argument (1) = "--window" then
      Extract_ZIP_File_To_Directory
        ([Ada.Strings.Unbounded.To_Unbounded_String (Ada.Command_Line.Argument (2))],
         Ada.Command_Line.Argument (3), Status, "",
         (Max_Memory_Bytes => 3_000_000, others => <>));
      Check;
      return;
   elsif Ada.Command_Line.Argument_Count = 3 and then Ada.Command_Line.Argument (1) = "--many-7z" then
      declare
         Path : constant String := Ada.Command_Line.Argument (2);
         Parts : constant Text_Array := Discover_Archive_Volumes (Path, Status);
         Entries : constant Archive_Entry_Array := List_Seven_Zip_Volumes (Parts, "", Status);
         Target : constant String := Ada.Command_Line.Argument (3);
      begin
         Check;
         if Entries'Length /= 4100 then
            raise Program_Error with "7z catalogue length" & Entries'Length'Image;
         end if;
         Extract_Seven_Zip_Volumes_To_File (Parts, "f4100", Target, "", Status);
         Check;
         if Extract_Seven_Zip_Volumes (Path, "f4100", "", Status) /= Read (Target) then
            raise Program_Error with "7z multipart extraction";
         end if;
         Check;
      end;
      return;
   end if;
   if Ada.Command_Line.Argument_Count = 3 and then Ada.Command_Line.Argument (1) = "--large-7z" then
      declare
         use type Interfaces.Unsigned_64;
         Path : constant String := Ada.Command_Line.Argument (2);
         Target : constant String := Ada.Command_Line.Argument (3);
         Entries : constant Archive_Entry_Array := List_Archive_File_Entries (Path, "", Status);
      begin
         Check;
         if Entries'Length /= 2 or else Entries (1).Uncompressed_Size < 2 ** 31 then
            raise Program_Error with "large 7z catalogue";
         end if;
         Extract_Archive_File_Entry_To_File (Path, "z", Target, "", Status);
         Check;
      end;
      return;
   end if;
   if Ada.Command_Line.Argument_Count >= 4
     and then Ada.Command_Line.Argument (1) in "--rar-parts" | "--cab-parts" | "--zip-parts" | "--rar-secure"
   then
      Check_Volumes;
      return;
   end if;
   if Ada.Command_Line.Argument_Count = 4
     and then Ada.Command_Line.Argument (1) in "--xz-encode" | "--xz-decode" | "--xz-tree"
       | "--xz-extreme" | "--xz-tuned" | "--raw-lzma2" | "--decode-lzma2"
   then
      declare
         use Ada.Command_Line;
         Work : XZ_Workspace;
         Input : constant Byte_Array := Read (Argument (2));
         Value : constant Natural := Natural'Value (Argument (4));
         Output : constant Byte_Array :=
           (if Argument (1) = "--xz-encode"
            then XZ_LZMA2 (Input, Work, Status, (Level => Value, Dictionary_Log => 16))
            elsif Argument (1) = "--xz-tree" then
               XZ_LZMA2 (Input, Work, Status, (Value, 16), Tuning => (Finder => Binary_Tree, others => <>))
            elsif Argument (1) = "--xz-extreme" then
               XZ_LZMA2 (Input, Work, Status, (Value, 16), Check => XZ_CRC64, Store_Sizes => True,
                         Profile => (Extreme, True, False, 98_304))
            elsif Argument (1) = "--xz-tuned" then
               XZ_LZMA2 (Input, Work, Status, (Value, 25), Check => XZ_CRC64,
                         Tuning => (2, 2, 3, Binary_Tree_4, 64, 96, True), Store_Sizes => True)
            elsif Argument (1) = "--raw-lzma2" then
               LZMA2_Raw_Compress (Input, Status, (Value, 16), (2, 2, 3, Binary_Tree, 64, 96, False))
            elsif Argument (1) = "--decode-lzma2" then
               LZMA2_Raw_Decompress (Input, Value, Status)
            else XZ (Input, Value, Status, Workers => 1));
         View : constant Ada.Streams.Stream_Element_Array (1 .. Output'Length)
           with Import, Address => Output'Address;
         File : IO.File_Type;
      begin
         Check;
         if Ada.Directories.Exists (Argument (3)) then
            raise Program_Error with "choose a new output file";
         end if;
         IO.Create (File, IO.Out_File, Argument (3));
         IO.Write (File, View);
         IO.Close (File);
      end;
      --  Match zstd_file timing once all files are closed and owners finalized.
      GNAT.OS_Lib.OS_Exit (0);
   end if;
   case Ada.Command_Line.Argument_Count is
      when 0 =>
         Check_XZ_Errors;
         Check_Boundaries;
         for Format in Stream_Format loop
            Check_Backpressure (Format);
         end loop;
         Ada.Text_IO.Put_Line ("Codec boundary checks passed.");
      when 2 | 3 =>
         if Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "--zip-count" then
            Check_Count (Ada.Command_Line.Argument (2));
         elsif Ada.Command_Line.Argument_Count = 3 and then Ada.Command_Line.Argument (1) = "--image" then
            Extract_Archive_To_Directory
              (Read (Ada.Command_Line.Argument (2)), Ada.Command_Line.Argument (3), "", Status);
            Check;
         elsif Ada.Command_Line.Argument_Count = 3 and then Ada.Command_Line.Argument (1) = "--graph" then
            if Extract_Seven_Zip (Read (Ada.Command_Line.Argument (2)), "program", "validation", Status)
              /= Read (Ada.Command_Line.Argument (3))
            then
               raise Program_Error with "BCJ2 image " & Status'Image;
            end if;
            Check;
         elsif Ada.Command_Line.Argument_Count = 3 and then
           Ada.Command_Line.Argument (1) in "--directory" | "--encrypted"
         then
            Extract_Archive_File_To_Directory
              (Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3),
               (if Ada.Command_Line.Argument (1) = "--encrypted" then "validation" else ""), Status);
            Check;
         elsif Ada.Command_Line.Argument_Count = 3 and then
           Ada.Command_Line.Argument (1) in "--xz-blocks" | "--bz-blocks"
         then
            Compress_File ((if Ada.Command_Line.Argument (1) = "--xz-blocks" then XZ_Stream else BZip2_Stream),
                           Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3),
                           Interfaces.Unsigned_64'Last, Status, Workers => 2,
                           XZ_Settings => (7, 20), XZ_Block_Bytes => 98_304);
            Check;
         else
            Check_Files;
         end if;
      when 4 .. 7 =>
         if Ada.Command_Line.Argument (1) = "--rar" and then Ada.Command_Line.Argument_Count in 4 .. 5 then
            Check_Volumes;
            return;
         elsif Ada.Command_Line.Argument (1) /= "--xz-chain" then
            raise Program_Error with "expected --xz-chain SOURCE REFERENCE OUTPUT [FILTER ...]";
         end if;
         Check_Chain;
      when others =>
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "Usage: codec_interop_check [SOURCE PREFIX [REFERENCE]]");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end case;
end Codec_Interop_Check;
