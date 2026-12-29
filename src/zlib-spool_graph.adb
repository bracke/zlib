separate (Zlib)
procedure Spool_Graph
  (Fetch : not null access function (First, Last : File_Pos) return Byte_Array;
   Packs : Graph_Packs; Inputs : Seven_Zip_Folder_Decoding.Input_Map;
   Coders : Seven_Zip_Folder_Decoding.Folder_Coder_Array; Final : Positive;
   Password : String; Verify : Boolean; CRC : Interfaces.Unsigned_32;
   Cache : in out Folder_Cache; Status : out Status_Code)
is
   --  A 7z bind pair has one producer and one consumer. Release the
   --  intermediate spool as soon as its sole consumer has finished.
   subtype Stage is Folder_Cache (Cache.Cancel);
   type Stage_Array is array (-Packs'Length .. Coders'Last) of Stage;
   type Node is record
      Size : File_Pos := 0;
      Busy : Boolean := False;
      Consumer : Integer := 0;
      First, Pending, Last : Natural := 0;
   end record;
   type Node_Array is array (Stage_Array'Range) of Node;
   package Stage_Storage is new Heap_Objects (Stage_Array);
   package Node_Storage is new Heap_Objects (Node_Array);
   Stages : Stage_Storage.Holder;
   Nodes : Node_Storage.Holder;
   Work : Stage_Array renames Stages.Data.all;
   Info : Node_Array renames Nodes.Data.all;
   Room : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 65_536);
   Buffer : Byte_Array renames Room.Data.all;
   Space : Interfaces.Unsigned_64 := Cache.Temporary;
   Failed : exception;
   Result : Status_Code := Invalid_Header;

   procedure Fail (Reason : Status_Code) is
   begin
      Result := Reason;
      raise Failed;
   end Fail;

   procedure Reserve (Size : File_Pos) is
   begin
      if Size > Space then
         Fail (Insufficient_Memory);
      end if;
      Space := Space - Size;
   end Reserve;

   procedure Merge (Index : Positive; Expected : File_Pos; Dest : in out Folder_Cache) is
      type Reader is record
         Source : Integer;
         Consumed : File_Pos := 0;
         Used, Last : Natural := 0;
      end record;
      Readers : array (1 .. 4) of Reader;
      Chunks : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 4 * 16_384);
      Acc : CryptoLib.Checksums.CRC32_State;
      Count : Natural := 0;
      function Read (Stream : Positive) return Byte is
         R : Reader renames Readers (Stream);
         Base : constant Natural := (Stream - 1) * 16_384;
         procedure Load (Data : Byte_Array) is
         begin
            Chunks.Data (Base + R.Last + 1 .. Base + R.Last + Data'Length) := Data;
            R.Last := R.Last + Data'Length;
         end Load;
      begin
         if R.Used = R.Last then
            if R.Consumed = Info (R.Source).Size then
               Fail (Unexpected_End_Of_Input);
            elsif Cache.Cancel.all then
               Fail (Cancelled);
            end if;
            R.Used := 0;
            R.Last := 0;
            Staged_Output.Read_Slice
              (Work (R.Source).Spool, R.Consumed,
               File_Pos'Min (16_384, Info (R.Source).Size - R.Consumed), Load'Access);
         end if;
         R.Used := R.Used + 1;
         R.Consumed := R.Consumed + 1;
         return Chunks.Data (Base + R.Used);
      end Read;
      procedure Flush is
      begin
         Staged_Output.Write (Dest.Spool, Buffer (1 .. Count));
         Count := 0;
      end Flush;
      procedure Write (B : Byte) is
      begin
         Count := Count + 1;
         Buffer (Count) := B;
         CryptoLib.Checksums.CRC32_Update (Acc, Stream_Element (B));
         if Count = Buffer'Length then
            Flush;
         end if;
      end Write;
   begin
      for I in Readers'Range loop
         Readers (I).Source := Inputs (Info (Index).First + I - 1);
      end loop;
      Reserve (Expected);
      CryptoLib.Checksums.CRC32_Reset (Acc);
      Staged_Output.Discard (Dest.Spool);
      if US.Length (Cache.Target) = 0 then
         Staged_Output.Scratch (Dest.Spool);
      else
         Staged_Output.Create (Dest.Spool, US.To_String (Cache.Target), True);
      end if;
      Seven_Zip_Filters.Merge_BCJ2 (Read'Access, Write'Access, Expected, Result);
      if Result /= Ok then
         raise Failed;
      end if;
      Flush;
      for I in 1 .. 3 loop
         if Readers (I).Consumed /= Info (Readers (I).Source).Size then
            Fail (Invalid_Checksum);
         end if;
      end loop;
      for R of Readers loop
         Staged_Output.Discard (Work (R.Source).Spool);
         Space := Space + Info (R.Source).Size;
      end loop;
      if Index = Final and then Verify and then CryptoLib.Checksums.CRC32_Value (Acc) /= CRC then
         Fail (Invalid_Checksum);
      end if;
   end Merge;

   procedure Execute (Index : Integer; Dest : in out Folder_Cache) is
      Source : Integer := 0;
      function Read (First, Last : File_Pos) return Byte_Array is
         Cursor : Natural := 0;
         procedure Save (Data : Byte_Array) is
         begin
            Buffer (Cursor + 1 .. Cursor + Data'Length) := Data;
            Cursor := Cursor + Data'Length;
         end Save;
      begin
         if Last < First or else Last - First >= Buffer'Length then
            Fail (Invalid_Header);
         end if;
         Staged_Output.Read_Slice (Work (Source).Spool, First, Last - First + 1, Save'Access);
         return Buffer (1 .. Cursor);
      end Read;
   begin
      Dest.Target := Cache.Target;
      Dest.Transforms.Clear;
      Dest.Transform_Count := 0;
      if Index < 0 then
         declare
            P : Graph_Pack renames Packs (-Index);
         begin
            Reserve (P.Size);
            Info (Index).Size := P.Size;
            Spool_Folder (Fetch, P.Base, P.Size, P.Size, Seven_Zip_Copy, [others => 0], 1, 0,
                          P.Check, P.CRC, False, 0, Dest, Result);
         end;
      else
         declare
            C : Seven_Zip_Folder_Decoding.Folder_Coder_Info renames Coders (Index);
            Method : Seven_Zip_Coder_Method := C.Method;
         begin
            Info (Index).Size := C.Expected_Size;
            if Method = Seven_Zip_BCJ2_Method then
               Merge (Index, C.Expected_Size, Dest);
               return;
            end if;
            Source := Inputs (Info (Index).First);
            Reserve (C.Expected_Size);
            if Method = Seven_Zip_AES_Method then
               if Password = "" then
                  Fail (Password_Required);
               elsif Info (Source).Size mod 16 /= 0 or else Info (Source).Size - C.Expected_Size not in 0 .. 15 then
                  Fail (Invalid_Header);
               end if;
               declare
                  Key : constant Byte_Array :=
                    Seven_Zip_AES.Derive_Key (Password, C.AES_Salt (1 .. C.AES_Salt_Len), C.AES_Cycles);
                  IV : Byte_Array (1 .. 16) := C.AES_IV;
                  function Decrypt (First, Last : File_Pos) return Byte_Array is
                     Raw : constant Byte_Array := Read (First, Last / 16 * 16 + 15);
                     Plain : constant Byte_Array := Seven_Zip_AES.Decrypt_CBC (Key, IV, Raw);
                  begin
                     IV := Raw (Raw'Last - 15 .. Raw'Last);
                     return Plain (Plain'First .. Plain'First + Natural (Last - First));
                  end Decrypt;
               begin
                  Spool_Folder (Decrypt'Access, 0, C.Expected_Size, C.Expected_Size, Seven_Zip_Copy,
                                [others => 0], 1, 0, False, 0, Index = Final and then Verify,
                                CRC, Dest, Result);
               end;
            else
               if Method in Seven_Zip_Delta_Method | Seven_Zip_BCJ_X86_Method | Swap_Method
                 or else Is_Branch_Converter (Method)
               then
                  Dest.Transform_Count := 1;
                  Dest.Transforms.Append (Folder_Transform'(Method, C.Delta_Distance));
                  Method := Seven_Zip_Copy;
               end if;
               Spool_Folder
                 (Read'Access, 0, Info (Source).Size, C.Expected_Size, Method, Seven_Zip_LZMA_Props (C.LZMA_Props),
                  Natural'Max (C.PPMd_Order, 1), C.PPMd_Memory, False, 0, Index = Final and then Verify,
                  CRC, Dest, Result);
            end if;
            Staged_Output.Discard (Work (Source).Spool);
            Space := Space + Info (Source).Size;
         end;
      end if;
      if Result /= Ok then
         raise Failed;
      end if;
   end Execute;
begin
   --  Iterative postorder keeps nested merges off the task stack.
   declare
      Port : Positive := 1;
      Current : Integer := Final;
   begin
      for I in Coders'Range loop
         Info (I).First := Port;
         Info (I).Pending := Port;
         Port := Port + (if Coders (I).Method = Seven_Zip_BCJ2_Method then 4 else 1);
         Info (I).Last := Port - 1;
      end loop;
      Info (Final).Busy := True;
      while Current /= 0 loop
         declare
            N : Node renames Info (Current);
         begin
            if Current > 0 and then N.Pending <= N.Last then
               declare
                  Source : constant Integer := Inputs (N.Pending);
               begin
                  if Source not in Info'Range or else Source = 0 or else Info (Source).Busy then
                     Fail (Invalid_Header);
                  end if;
                  N.Pending := N.Pending + 1;
                  Info (Source).Busy := True;
                  Info (Source).Consumer := Current;
                  Current := Source;
               end;
            else
               if Current = Final then
                  Execute (Current, Cache);
               else
                  Execute (Current, Work (Current));
               end if;
               Current := N.Consumer;
            end if;
         end;
      end loop;
   end;
   Status := Ok;
exception
   when Failed => Status := Result;
   when Constraint_Error => Status := Invalid_Header;
   when Storage_Error => Status := Insufficient_Memory;
   when Staged_Output.Output_Failed => Status := Output_File_Error;
end Spool_Graph;
