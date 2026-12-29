separate (Zlib)
procedure Spool_Folder
  (Fetch : not null access function (First, Last : File_Pos) return Byte_Array;
   First, Length, Expected : File_Pos; Method : Seven_Zip_Coder_Method;
   Props : Seven_Zip_LZMA_Props; Order : Positive; Memory : Interfaces.Unsigned_32;
   Check_Packed : Boolean; Packed_CRC : Interfaces.Unsigned_32;
   Check_Plain : Boolean; Plain_CRC : Interfaces.Unsigned_32;
   Cache : in out Folder_Cache; Status : out Status_Code)
is
   Input_CRC, Output_CRC : CryptoLib.Checksums.CRC32_State;
   Cursor, Produced : File_Pos := 0;
   Aborted : exception;
   Result : Status_Code := Ok;
   Header : Byte_Array (1 .. 13);
   Pending : Boolean := False;

   procedure Fail (Reason : Status_Code) is
   begin
      Result := Reason;
      raise Aborted;
   end Fail;

   procedure Read (Data : out Byte_Array; Count : out Natural) is
   begin
      if Cache.Cancel.all then
         Fail (Cancelled);
      end if;
      if Pending then
         Count := Header'Length;
         Data (Data'First .. Data'First + Count - 1) := Header;
         Pending := False;
         return;
      end if;
      Count := Natural (File_Pos'Min (Data'Length, Length - Cursor));
      if Count /= 0 then
         declare
            B : constant Byte_Array := Fetch (First + Cursor, First + Cursor + File_Pos (Count) - 1);
         begin
            if B'Length /= Count then
               Fail (Unexpected_End_Of_Input);
            end if;
            Data (Data'First .. Data'First + Count - 1) := B;
            Cursor := Cursor + File_Pos (Count);
            for Item of B loop
               CryptoLib.Checksums.CRC32_Update (Input_CRC, Stream_Element (Item));
            end loop;
         end;
      end if;
   end Read;

   procedure Emit (Data : Byte_Array) is
   begin
      if Cache.Cancel.all then
         Fail (Cancelled);
      elsif Data'Length > Expected - Produced then
         Fail (Invalid_Checksum);
      end if;
      for B of Data loop
         CryptoLib.Checksums.CRC32_Update (Output_CRC, Stream_Element (B));
      end loop;
      Staged_Output.Write (Cache.Spool, Data);
      Produced := Produced + Data'Length;
   exception
      when Staged_Output.Output_Failed => Fail (Output_File_Error);
   end Emit;

   --  Filters consume only complete instructions. The suffix, instruction
   --  address and x86 mask carry over even across member boundaries.
   type Stage is record
      Suffix : Byte_Array (0 .. 255);
      Pending, Next : Natural := 0;
      Window : Byte_Array (0 .. 255) := [others => 0];
      Position, Mask : Interfaces.Unsigned_32 := 0;
   end record;
   type Pipeline is array (1 .. Cache.Transform_Count) of Stage;
   package Pipelines is new Heap_Objects (Pipeline);
   Stages : Pipelines.Holder;
   --  Reuse one chunk across all filters. Each can retain at most one
   --  incomplete instruction, so allow room for all suffixes on flush.
   Chunks : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 16_383 + 256 * Cache.Transform_Count);
   procedure Feed (Data : Byte_Array; Last : Boolean) is
      Buffer : Byte_Array renames Chunks.Data.all;
      Count : Natural := Data'Length;
   begin
      Buffer (0 .. Count - 1) := Data;
      for Index in 1 .. Cache.Transform_Count loop
         declare
            F : constant Folder_Transform := Cache.Transforms.Element (Index);
            S : Stage renames Stages.Data (Index);
            Length : constant Natural := S.Pending + Count;
            Used : Natural := Length;
         begin
            if S.Pending > 0 then
               Buffer (S.Pending .. Length - 1) := Buffer (0 .. Count - 1);
               Buffer (0 .. S.Pending - 1) := S.Suffix (0 .. S.Pending - 1);
            end if;
            if F.Method = Seven_Zip_Delta_Method then
               for I in 0 .. Length - 1 loop
                  Buffer (I) := Buffer (I) + S.Window (S.Next);
                  S.Window (S.Next) := Buffer (I);
                  S.Next := (S.Next + 1) mod F.Distance;
               end loop;
            elsif F.Method in Swap_Method then
               Seven_Zip_Filters.Swap_Prefix (Buffer (0 .. Length - 1), Word_Size (F.Method), Used);
            elsif Length > 0 then
               Seven_Zip_Filters.Convert_Prefix
                 ((if F.Method = Seven_Zip_BCJ_X86_Method then Seven_Zip_Filters.X86 else Branch_Arch_Of (F.Method)),
                  Buffer (0 .. Length - 1), False, S.Position, S.Mask, Used);
            end if;
            if Last then
               Used := Length;
            end if;
            S.Position := S.Position + Interfaces.Unsigned_32 (Used);
            S.Pending := Length - Used;
            S.Suffix (0 .. S.Pending - 1) := Buffer (Used .. Length - 1);
            Count := Used;
         end;
      end loop;
      if Count /= 0 then
         Emit (Buffer (0 .. Count - 1));
      end if;
   end Feed;
   procedure Write (Data : Byte_Array) is
      Start : Natural := Data'First;
   begin
      if Cache.Transform_Count = 0 then
         Emit (Data);
         return;
      end if;
      while Start <= Data'Last loop
         declare
            Count : constant Natural := Natural'Min (16_384, Data'Last - Start + 1);
         begin
            Feed (Data (Start .. Start + Count - 1), False);
            Start := Start + Count;
         end;
      end loop;
   end Write;

   procedure Consume (Data : Byte_Array; Continue : in out Boolean) is
   begin
      Write (Data);
      Continue := True;
   end Consume;

   Room : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 65_536);
   Data : Byte_Array renames Room.Data.all;
   N, Next : Natural := 0;
   Delivered : Interfaces.Unsigned_64;
   Size : File_Pos;

   function Get return Byte is
   begin
      if Next = N then
         Read (Data, N);
         if N = 0 then
            Fail (Unexpected_End_Of_Input);
         end if;
         Next := 0;
      end if;
      Next := Next + 1;
      return Data (Next);
   end Get;

   procedure Inflate_Data is
      Filter : Filter_Type;
      Input : Stream_Element_Array (1 .. Data'Length) with Import, Address => Data'Address;
      Buffer : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (65_536);
      Out_Data : Byte_Array (1 .. 65_536) with Import, Address => Buffer.Data.all'Address;
      Used, Last, Pos : Stream_Element_Offset;
   begin
      Inflate_Init (Filter, Raw_Deflate);
      while not Stream_End (Filter) loop
         Read (Data, N);
         Pos := 1;
         loop
            Translate (Filter, Input (Pos .. Stream_Element_Offset (N)), Used, Buffer.Data.all, Last, No_Flush);
            if Last > 0 then
               Write (Out_Data (1 .. Natural (Last)));
            end if;
            if Stream_End (Filter) then
               if Used < Stream_Element_Offset (N) then
                  Fail (Invalid_Header);
               end if;
               exit;
            elsif Last = 0 and then Used < Pos then
               Fail (Unexpected_End_Of_Input);
            end if;
            Pos := Used + 1;
            exit when Pos > Stream_Element_Offset (N);
         end loop;
      end loop;
      Close (Filter);
   exception
      when others =>
         Close (Filter, Ignore_Error => True);
         raise;
   end Inflate_Data;
begin
   CryptoLib.Checksums.CRC32_Reset (Input_CRC);
   CryptoLib.Checksums.CRC32_Reset (Output_CRC);
   Staged_Output.Discard (Cache.Spool);
   if US.Length (Cache.Target) = 0 then
      Staged_Output.Scratch (Cache.Spool);
   else
      Staged_Output.Create (Cache.Spool, US.To_String (Cache.Target), True);
   end if;
   Status := Ok;
   case Method is
      when Seven_Zip_Copy =>
         loop
            Read (Data, N);
            exit when N = 0;
            Write (Data (1 .. N));
         end loop;
      when Seven_Zip_LZMA2_Method =>
         declare
            Prop : constant Natural := Natural (Props (1));
            Window : constant Natural := (if Prop >= 38 then Natural'Last else (2 + Prop mod 2) * 2 ** (11 + Prop / 2));
         begin
            LZMA2_Decoder.Decode_Stream (Get'Access, Write'Access, Expected, Window, Delivered, Size, Status);
            if Status = Ok and then Delivered /= Length then
               Status := Invalid_Header;
            end if;
         end;
      when Seven_Zip_LZMA_Method =>
         Header (1 .. 5) := Byte_Array (Props);
         Size := Expected;
         for I in 6 .. 13 loop
            Header (I) := Byte (Size mod 256);
            Size := Size / 256;
         end loop;
         Pending := True;
         LZMA_Decoder.Decode_Wide_Stream (Read'Access, Consume'Access, Expected, Delivered, Status);
      when Seven_Zip_BZip2_Method =>
         BZip2_Decoder.Decode_Wide_Stream (Read'Access, Consume'Access, Expected, Delivered, Status);
      when Seven_Zip_PPMd_Method =>
         PPMd7.Stream (Read'Access, Write'Access, False, Expected, Order, Memory, Status);
      when Seven_Zip_Deflate64_Method =>
         Deflate64.Decode (Read'Access, Write'Access, Expected, Status);
      when Seven_Zip_Deflate_Method => Inflate_Data;
      when others => Status := Unsupported_Method;
   end case;
   if Status = Ok and then Result = Ok and then Cache.Transform_Count > 0 then
      Feed ([], True);
   end if;
   if Result /= Ok then
      Status := Result;
   elsif Status = Ok and then
     (Produced /= Expected or else Cursor /= Length
      or else (Check_Packed and then CryptoLib.Checksums.CRC32_Value (Input_CRC) /= Packed_CRC)
      or else (Check_Plain and then CryptoLib.Checksums.CRC32_Value (Output_CRC) /= Plain_CRC))
   then
      Status := Invalid_Checksum;
   end if;
exception
   when Aborted => Status := Result;
   when Storage_Error => Status := Insufficient_Memory;
   when Staged_Output.Output_Failed => Status := Output_File_Error;
   when Zlib_Error | Status_Error => Status := Invalid_Block_Type;
end Spool_Folder;
