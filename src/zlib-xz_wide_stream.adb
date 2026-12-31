with Zlib.LZMA2_Framing;
separate (Zlib)
procedure XZ_Wide_Stream
  (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
   Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
   Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64;
      Status : out Status_Code;
   Max_Block_Bytes : Interfaces.Unsigned_64; Max_Index_Bytes : Natural := Natural'Last;
   History : access Byte_Array := null;
   Expected : Interfaces.Unsigned_64 := 0; Check_Id : Byte := 0;
   Workers : Compression_Workers := 1; Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null;
      Failure_Stage : access XZ_Failure_Stage := null;
      Counters : access XZ_Decode_Counters := null)
is
   Bad_Header, Truncated, Unsupported, Bad_Check, Over_Budget, Stopped : exception;
   procedure At_Stage (Value : XZ_Failure_Stage) is
   begin
      if Failure_Stage /= null then
         Failure_Stage.all := Value;
      end if;
   end At_Stage;
   Chunk : Byte_Array (1 .. 4_096);
   Pos : Natural := 1;
   Last : Natural := 0;
   Remaining : Interfaces.Unsigned_64 := Max_Output_Bytes;

   subtype U64 is Interfaces.Unsigned_64;
   type Job is limited record
      Raw : Byte_Vectors.Vector;
      Plain : Heap_Bytes.Holder;
      Size, Unpadded : U64;
      Location : XZ_Diagnostic;
      Failed : Boolean := False;
      Check : Byte;
   end record;
   Batch : array (1 .. (if Workers = 1 then 0 else Workers)) of Job;
   Filled : Natural := 0;
   Capturing : Boolean := False;
   Packed_Limit : constant U64 :=
     U64'Min (U64 (Natural'Last), 65_536 +
                2 * U64'Min (U64 (Natural'Last), U64'Min (Max_Output_Bytes, Max_Block_Bytes)));
   Interrupted : exception;

   Received : U64 := 0;
   Number : Natural := 0;
   Worker_Error : Boolean := False;
   Rewind : U64 := 1;
   procedure Compare_Check (Value : U64; Data : Byte_Array) is
   begin
      for I in 0 .. Data'Length - 1 loop
         if Byte (Interfaces.Shift_Right (Value, 8 * I) and 255) /= Data (Data'First + I) then
            Rewind := U64 (Data'Length - I);
            raise Bad_Check;
         end if;
      end loop;
   end Compare_Check;
   procedure Mark is
   begin
      if Diagnostic /= null and then not Worker_Error then
         Diagnostic.File_Offset := Received - U64 (Natural'Max (0, Last - Pos + 1));
         if Failure_Stage /= null and then Status /= Ok then
            Diagnostic.File_Offset := Diagnostic.File_Offset - U64'Min (Diagnostic.File_Offset, Rewind);
         end if;
         Diagnostic.Plain_Offset := Decoded_Size;
      end if;
   end Mark;
   procedure Poll is
   begin
      if (Cancel /= null and then Cancel.all)
        or else (Progress /= null and then not Progress (Received, Decoded_Size))
      then
         raise Interrupted;
      end if;
   end Poll;

   procedure Flush is
      Local : Status_Code;
      Continue : Boolean := True;
      procedure Decode (Slot : Positive; Result : out Status_Code) is
         Item : Job renames Batch (Slot);
         Cursor, Used : Natural := 0;
         Size : U64;
         procedure Supply (B : out Byte_Array; N : out Natural) is
         begin
            N := Natural'Min (B'Length, Natural (Item.Raw.Length) - Cursor);
            for I in 1 .. N loop
               B (B'First + (I - 1)) := Item.Raw.Element (Cursor);
               Cursor := Cursor + 1;
            end loop;
         end Supply;
         procedure Store (B : Byte_Array; More : in out Boolean) is
         begin
            Item.Plain.Data (Used + 1 .. Used + B'Length) := B;
            Used := Used + B'Length;
            More := True;
         end Store;
      begin
         Heap_Bytes.Allocate (Item.Plain, Natural (Item.Size));
         XZ_Wide_Stream (Supply'Access, Store'Access, Item.Size, Size, Result, Item.Size,
                         Expected => Item.Unpadded, Check_Id => Item.Check);
         if Result = Ok and then (Size /= Item.Size or else U64 (Used) /= Size) then
            Result := Invalid_Header;
         end if;
         Item.Failed := Result /= Ok;
      end Decode;
   begin
      if Filled = 0 then
         return;
      end if;
      Poll;
      Parallel_Jobs.Run (Filled, Decode'Access, Local);
      if Local /= Ok and then Diagnostic /= null then
         for J in 1 .. Filled loop
            if Batch (J).Failed then
               Diagnostic.all := Batch (J).Location;
               Worker_Error := True;
               exit;
            end if;
         end loop;
      end if;
      case Local is
         when Ok => null;
         when Insufficient_Memory => raise Over_Budget;
         when Invalid_Checksum => raise Bad_Check;
         when Unsupported_Method => raise Unsupported;
         when Unexpected_End_Of_Input => raise Truncated;
         when others => raise Bad_Header;
      end case;
      for I in 1 .. Filled loop
         declare
            Item : Job renames Batch (I);
            Sent : Natural := 0;
            Finish : Natural;
         begin
            while Sent < Item.Plain.Data'Length loop
               Poll;
               Finish := Sent + Natural'Min (16_384, Item.Plain.Data'Length - Sent);
               Decoded_Size := Decoded_Size + U64 (Finish - Sent);
               Consumer (Item.Plain.Data (Sent + 1 .. Finish), Continue);
               if not Continue then
                  raise Stopped;
               end if;
               Sent := Finish;
            end loop;
            Heap_Bytes.Finalize (Item.Plain);
            Item.Raw.Clear;
         end;
      end loop;
      Filled := 0;
   end Flush;

   function Available return Boolean is
   begin
      if Pos > Last then
         Poll;
         Read (Chunk, Last);
         Check_Read_Count (Last, Chunk'Length);
         Received := Received + U64 (Last);
         Pos := 1;
      end if;
      return Pos <= Last;
   end Available;

   function Get return Byte is
   begin
      if not Available then
         raise Truncated;
      end if;
      if Capturing then
         if U64 (Batch (Filled + 1).Raw.Length) >= Packed_Limit then
            raise Over_Budget;
         end if;
         Batch (Filled + 1).Raw.Append (Chunk (Pos));
      end if;
      Pos := Pos + 1;
      return Chunk (Pos - 1);
   end Get;

   --  Only the serial decoder consumes payloads here. The parallel
   --  scanner captures its own copy while determining block boundaries.
   procedure Read_Payload (Data : out Byte_Array) is
      First : Positive := Data'First;
      N : Positive;
   begin
      while First <= Data'Last loop
         if not Available then
            raise Truncated;
         end if;
         N := Positive'Min (Last - Pos + 1, Data'Last - First + 1);
         Data (First .. First + N - 1) := Chunk (Pos .. Pos + N - 1);
         Pos := Pos + N;
         First := First + N;
      end loop;
   end Read_Payload;

   procedure Fill (Data : out Byte_Array) is
   begin
      for B of Data loop
         B := Get;
      end loop;
   end Fill;

   procedure Expect (Image : Byte_Array) is
   begin
      for B of Image loop
         if Get /= B then
            raise Bad_Header;
         end if;
      end loop;
   end Expect;

   procedure Stream is
      Flags : Byte_Array (1 .. 2);
      Word : Byte_Array (1 .. 4);
      Records : Byte_Vectors.Vector;
      Blocks : Natural := 0;
      Check_Size : Natural;

      function VLI_Length (Value : Interfaces.Unsigned_64) return Positive is
         Current : Interfaces.Unsigned_64 := Value;
         Length : Positive := 1;
      begin
         while Current >= 128 loop
            Current := Interfaces.Shift_Right (Current, 7);
            Length := Length + 1;
         end loop;
         return Length;
      end VLI_Length;

      procedure Check_Index_Space (Count, Extra : Natural) is
         --  Include indicator, record count, four-byte alignment and CRC.
         Bytes : constant U64 := 1 + U64 (VLI_Length (U64 (Count))) + U64 (Records.Length) + U64 (Extra);
      begin
         if (Bytes + 3) / 4 * 4 + 4 > U64 (Max_Index_Bytes) then
            raise Over_Budget;
         end if;
      end Check_Index_Space;

      procedure Block (Code : Byte) is
         Header_Size : constant Natural := Natural (Code) * 4;
         Header : Byte_Array (1 .. Header_Size);
         Packed : Interfaces.Unsigned_64 := 0;
         CRC32 : Interfaces.Unsigned_32 := 0;
         CRC64 : Interfaces.Unsigned_64 := 0;
         SHA : CryptoLib.Hashes.SHA256_Context;
         type Stage is record
            Buffer : Byte_Array (0 .. 16_447);
            Pending : Natural := 0;
            Position : Interfaces.Unsigned_32 := 0;
            Mask : Interfaces.Unsigned_32 := 0;
            Delta_Window : Byte_Array (0 .. 255) := [others => 0];
            Next : Natural := 0;
         end record;
         type Pipeline is array (1 .. 3) of Stage;
         package Pipelines is new Heap_Objects (Pipeline);
         Stages : Pipelines.Holder;
         Size : Interfaces.Unsigned_64 := 0;
         Declared_Packed, Declared_Plain : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
         Check : Byte_Array (1 .. Check_Size);
         Filters : XZ_Filter_Array (1 .. 3);
         Count : Natural;
         Continue : Boolean := True;
         Local : Status_Code;
         Legacy : Boolean := False;
         Window : Natural := Natural'Last;

         procedure Emit (Data : Byte_Array) is
         begin
            if Data'Length = 0 then
               return;
            end if;
            case Check_Size is
               when 4 => CRC32 := Compute_XZ_CRC32 (Data, CRC32);
               when 8 => CRC64 := Compute_XZ_CRC64 (Data, CRC64);
               when 32 =>
                  declare
                     View : Stream_Element_Array (1 .. Stream_Element_Offset (Data'Length))
                       with Import, Address => Data'Address;
                  begin
                     CryptoLib.Hashes.Update (SHA, View);
                  end;
               when others => null;
            end case;
            Decoded_Size := Decoded_Size + Interfaces.Unsigned_64 (Data'Length);
            Consumer (Data, Continue);
            if not Continue then
               raise Stopped;
            end if;
         end Emit;

         procedure Feed (Index : Natural; Data : Byte_Array; Last : Boolean) is
            use Zlib.Seven_Zip_Filters;
            Arches : constant array (XZ_X86 .. XZ_ARM64) of Branch_Arch :=
              [X86, PPC, IA64, ARM, ARMT, SPARC, ARM64];
         begin
            if Index = 0 then
               Emit (Data);
               return;
            end if;
            declare
               F : XZ_Filter renames Filters (Index);
               S : Stage renames Stages.Data (Index);
               Length : constant Natural := S.Pending + Data'Length;
               Origin : constant Interfaces.Unsigned_32 := F.Start_Offset + S.Position;
               N : Natural := Length;
            begin
               S.Buffer (S.Pending .. Length - 1) := Data;
               if F.Kind = XZ_Delta then
                  for I in 0 .. Length - 1 loop
                     S.Buffer (I) := S.Buffer (I) + S.Delta_Window (S.Next);
                     S.Delta_Window (S.Next) := S.Buffer (I);
                     S.Next := (S.Next + 1) mod F.Distance;
                  end loop;
               elsif F.Kind = XZ_RISCV then
                  XZ_RISCV_Filter.Convert (S.Buffer (0 .. Length - 1), Origin, False, N);
               else
                  Convert_Prefix (Arches (F.Kind), S.Buffer (0 .. Length - 1), False, Origin, S.Mask, N);
               end if;
               if Last then
                  N := Length;
               end if;
               S.Position := S.Position + Interfaces.Unsigned_32 (N);
               Feed (Index - 1, S.Buffer (0 .. N - 1), Last);
               S.Pending := Length - N;
               S.Buffer (0 .. S.Pending - 1) := S.Buffer (N .. Length - 1);
            end;
         end Feed;

         procedure Write (Data : Byte_Array) is
         begin
            Feed (Count, Data, False);
         end Write;

         --  Determine boundaries without decoding symbols. The worker
         --  subsequently validates the entire block including its check.
         procedure Scan_Chunks is
            use Zlib.LZMA2_Framing;
            Raw : Byte_Vectors.Vector renames Batch (Filled + 1).Raw;
            Start : constant U64 := U64 (Raw.Length);
            Limit : constant U64 := U64'Min (U64 (Natural'Last), U64'Min (Remaining, Max_Block_Bytes));
            Control, Hi, Lo, Ignore : Byte;
            Info : Control_Info;
            N : Natural;
         begin
            loop
               Control := Get;
               Info := Decode_Control (Control, Size = 0);
               exit when Info.Kind = End_Marker;
               if Info.Kind = Invalid then
                  raise Bad_Header;
               end if;
               Hi := Get;
               Lo := Get;
               if Info.Kind = Uncompressed then
                  N := Uncompressed_Size (Hi, Lo);
                  Size := Size + U64 (N);
               else
                  Size := Size + U64 (Compressed_Unpacked_Size (Control, Hi, Lo));
                  Hi := Get;
                  Lo := Get;
                  N := Packed_Size (Hi, Lo) + Boolean'Pos (Info.Need_Props);
               end if;
               if Size > Limit then
                  raise Over_Budget;
               end if;
               for I in 1 .. N loop
                  Ignore := Get;
               end loop;
            end loop;
            Packed := U64 (Raw.Length) - Start;
         end Scan_Chunks;
      begin
         At_Stage (XZ_Block_Header);
         Header (1) := Code;
         Fill (Header (2 .. Header'Last));
         Fill (Word);
         --  Early development builds counted the header CRC separately,
         --  wrote the LZMA property byte and placed the check before padding.
         if Code = 1 and then Header = [1, 0, 16#21#, 1] and then Word = [93, 0, 0, 0] then
            Legacy := True;
            Fill (Word);
            if Compute_CRC32 (Header & Byte_Array'[93, 0, 0, 0]) /= U32_LE_At (Word, 1) then
               raise Bad_Check;
            end if;
            Count := 0;
         else
            Compare_Check (U64 (Compute_CRC32 (Header)), Word);
            declare
               Info : XZ_Block_Metadata;
            begin
               At_Stage (XZ_Filter_Properties);
               Parse_XZ_Header (Header, Info, Declared_Packed, Declared_Plain, Local);
               case Local is
                  when Ok => null;
                  when Unsupported_Method => raise Unsupported;
                  when others => raise Bad_Header;
               end case;
               Count := Info.Filter_Count;
               Filters := Info.Filters;
               if Info.Dictionary_Bytes > Max_Dictionary_Bytes then
                  raise Over_Budget;
               end if;
               Window := Natural (U64'Min (Info.Dictionary_Bytes, U64 (Natural'Last)));
            end;
         end if;

         if Legacy and then U64 (Window) > Max_Dictionary_Bytes then
            raise Over_Budget;
         end if;
         if Declared_Plain /= Interfaces.Unsigned_64'Last
           and then Declared_Plain > Interfaces.Unsigned_64'Min (Remaining, Max_Block_Bytes)
         then
            raise Over_Budget;
         end if;
         --  Every block requires at least two one-byte VLIs.
         Check_Index_Space (Blocks + 1, 2);
         At_Stage (XZ_Payload);
         CryptoLib.Hashes.Initialize_SHA256 (SHA);
         if Workers > 1 then
            Scan_Chunks;
         else
            LZMA2_Decoder.Decode_Stream
              (Get'Access, Write'Access, Interfaces.Unsigned_64'Min (Remaining, Max_Block_Bytes),
               Window, Packed, Size, Local, History, Read_Payload'Access, Counters);
            case Local is
               when Ok => null;
               when Insufficient_Memory => raise Over_Budget;
               when Invalid_Header => raise Bad_Header;
               when others => raise Unsupported;
            end case;
         end if;
         At_Stage (XZ_Sizes);
         if (Declared_Packed /= Interfaces.Unsigned_64'Last
             and then Declared_Packed /= Packed)
           or else (Declared_Plain /= Interfaces.Unsigned_64'Last
                    and then Declared_Plain /= Size)
         then
            raise Bad_Header;
         end if;
         if Legacy then
            Fill (Check);
         end if;
         At_Stage (XZ_Padding);
         for I in 1 .. (4 - Natural (Packed mod 4)) mod 4 loop
            if Get /= 0 then
               raise Bad_Header;
            end if;
         end loop;
         At_Stage (XZ_Integrity);
         if not Legacy then
            Fill (Check);
         end if;
         declare
            Unpadded : constant Interfaces.Unsigned_64 :=
              Interfaces.Unsigned_64 (Header_Size + (if Legacy then 8 else 4) + Check_Size) + Packed;
            Plain : constant Interfaces.Unsigned_64 := Size;
         begin
            if Expected > 0 and then Expected /= Unpadded then
               raise Bad_Header;
            end if;
            Check_Index_Space (Blocks + 1, VLI_Length (Unpadded) + VLI_Length (Plain));
            Append_VLI (Records, Unpadded);
            Append_VLI (Records, Plain);
            if Workers > 1 then
               Capturing := False;
               Filled := Filled + 1;
               Batch (Filled).Unpadded := Unpadded;
               Batch (Filled).Size := Size;
               Batch (Filled).Check := Flags (2);
               Remaining := Remaining - Size;
               Blocks := Blocks + 1;
               if Filled = Workers then
                  Flush;
               end if;
               return;
            end if;
         end;
         Blocks := Blocks + 1;
         Feed (Count, [], True);
         if Check_Size = 4 then
            Compare_Check (U64 (CRC32), Check);
         elsif Check_Size = 8 then
            Compare_Check (CRC64, Check);
         elsif Check_Size = 32 then
            declare
               Digest : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (SHA);
            begin
               for I in Digest'Range loop
                  if Byte (Digest (I)) /= Check (I) then
                     Rewind := U64 (Check'Last - I + 1);
                     raise Bad_Check;
                  end if;
               end loop;
            end;
         end if;
         Remaining := Remaining - Size;
      end Block;

      Index_CRC : CryptoLib.Checksums.CRC32_State;
      Index_Length : Natural := 0;
      Footer : Byte_Array (1 .. 6);

      procedure Match_Index_Byte (Expected : Byte) is
      begin
         if Get /= Expected then
            raise Bad_Header;
         end if;
         CryptoLib.Checksums.CRC32_Update (Index_CRC, Stream_Element (Expected));
         Index_Length := Index_Length + 1;
      end Match_Index_Byte;
   begin
      if Expected > 0 then
         Flags := [0, Check_Id];
      else
         Expect ([16#FD#, 16#37#, 16#7A#, 16#58#, 16#5A#, 0]);
         Fill (Flags);
         Fill (Word);
         if Flags (1) /= 0 or else Flags (2) > 15 then
            raise Bad_Header;
         elsif Compute_CRC32 (Flags) /= U32_LE_At (Word, 1) then
            raise Bad_Check;
         end if;
      end if;
      case Flags (2) is
         when 0 => Check_Size := 0;
         when 1 => Check_Size := 4;
         when 4 => Check_Size := 8;
         when 10 => Check_Size := 32;
         when others => raise Unsupported;
      end case;
      loop
         declare
            Code : constant Byte := Get;
         begin
            if Expected > 0 then
               if Code = 0 then
                  raise Bad_Header;
               end if;
               Block (Code);
               if Available then
                  raise Bad_Header;
               end if;
               return;
            end if;
            exit when Code = 0;
            if Diagnostic /= null then
               Number := Number + 1;
               Diagnostic.Block_Number := Number;
            end if;
            if Workers > 1 then
               Batch (Filled + 1).Failed := False;
               if Diagnostic /= null then
                  Batch (Filled + 1).Location :=
                    (Diagnostic.Stream_Number, Number, Received - U64 (Last - Pos + 2), Max_Output_Bytes - Remaining);
               end if;
               Batch (Filled + 1).Raw.Append (Code);
               Capturing := True;
            end if;
            Block (Code);
         end;
      end loop;
      if Diagnostic /= null then
         Diagnostic.Block_Number := 0;
      end if;
      --  Match canonical VLI records against the observed block boundaries.
      Check_Index_Space (Blocks, 0);
      CryptoLib.Checksums.CRC32_Reset (Index_CRC);
      CryptoLib.Checksums.CRC32_Update (Index_CRC, 0);  --  Indicator already consumed.
      Index_Length := 1;
      declare
         Prefix : Byte_Vectors.Vector;
      begin
         Append_VLI (Prefix, Interfaces.Unsigned_64 (Blocks));
         for B of Prefix loop
            Match_Index_Byte (B);
         end loop;
      end;
      for B of Records loop
         Match_Index_Byte (B);
      end loop;
      while Index_Length mod 4 /= 0 loop
         Match_Index_Byte (0);
      end loop;
      Fill (Word);
      if U32_LE_At (Word, 1) /= CryptoLib.Checksums.CRC32_Value (Index_CRC) then
         raise Bad_Check;
      end if;
      Fill (Word);
      Fill (Footer);
      if U32_LE_At (Word, 1) /= Compute_CRC32 (Footer) then
         raise Bad_Check;
      elsif Footer (5 .. 6) /= Flags
        or else U32_LE_At (Footer, 1) /= Interfaces.Unsigned_32 (Index_Length) / 4
      then
         raise Bad_Header;
      end if;
      Expect ([16#59#, 16#5A#]);
   end Stream;
begin
   Decoded_Size := 0;
   if Diagnostic /= null then
      Diagnostic.all := (others => <>);
   end if;
   loop
      if Diagnostic /= null then
         Diagnostic.Stream_Number := Diagnostic.Stream_Number + 1;
      end if;
      Stream;
      exit when Expected > 0;
      while Available and then Chunk (Pos) = 0 loop
         Expect ([0, 0, 0, 0]);
      end loop;
      exit when Pos > Last;
   end loop;
   Flush;
   Poll;
   Status := Ok;
   Mark;
exception
   when Interrupted => Status := Cancelled; Mark;
   when Stopped => Status := Ok; Mark;
   when Invalid_Read_Count => Status := Input_File_Error; Mark;
   when Bad_Header | Constraint_Error => Status := Invalid_Header; Mark;
   when Bad_Check => Status := Invalid_Checksum; Mark;
   when Unsupported => Status := Unsupported_Method; Mark;
   when Truncated => Status := Unexpected_End_Of_Input; Mark;
   when Over_Budget | Storage_Error => Status := Insufficient_Memory; Mark;
end XZ_Wide_Stream;
