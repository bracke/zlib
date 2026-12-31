separate (Zlib)
procedure Deflate_Raw_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code; Workers : Compression_Workers := 1; Mode : Compression_Mode := Auto;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null)
is
   type Job is limited record
      Data, History, Result : Heap_Bytes.Holder;
      Length, Produced : Natural := 0;
      Last : Boolean := False;
   end record;
   Batch : array (1 .. Workers) of Job;
   Previous : Heap_Bytes.Holder;
   EOF : Boolean := False;
   Filled, Count : Natural;

   procedure Work (Index : Positive; Status : out Status_Code) is
      use type Heap_Bytes.Byte_Array_Access;
      Item : Job renames Batch (Index);
      Filter : Compression_Filter_Type;
      Input : Stream_Element_Array (1 .. Stream_Element_Offset (Item.Length))
        with Import, Address => Item.Data.Data.all'Address;
      Taken, Last : Stream_Element_Offset;
   begin
      Deflate_Init (Filter, Raw_Deflate, Mode);
      if Item.History.Data /= null then
         Filter.Scratch.Ensure_Allocated (History => True);
         Filter.History_Count := History_Size;
         Filter.Scratch.Data.Block (1 .. History_Size) := Item.History.Data.all;
      end if;
      Heap_Bytes.Allocate (Item.Result, Deflate_Raw_Bound (Item.Length) + 8);
      declare
         Output : Stream_Element_Array (1 .. Stream_Element_Offset (Item.Result.Data'Length))
           with Import, Address => Item.Result.Data.all'Address;
      begin
         Compress (Filter, Input, Taken, Output, Last, (if Item.Last then Finish else Sync_Flush));
         if (Input'Length /= 0 and then Taken /= Input'Last) or else Last = Output'Last
           or else Compress_Stream_End (Filter) /= Item.Last
         then
            raise Status_Error;
         end if;
         Item.Produced := Natural (Last);
      end;
      Compress_Close (Filter, Ignore_Error => True);
      Status := Ok;
   exception
      when Storage_Error =>
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         Status := Insufficient_Memory;
      when others =>
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         Status := Invalid_Block_Type;
   end Work;
begin
   if Interfaces.Unsigned_64 (Workers) * 8_388_608 > Max_Memory_Bytes then
      Status := Insufficient_Memory;
      return;
   end if;
   while not EOF loop
      Filled := 0;
      for Item of Batch loop
         Heap_Bytes.Allocate (Item.Data, History_Size);
         Item.Length := 0;
         while Item.Length < History_Size loop
            if Cancel /= null and then Cancel.all then
               Status := Cancelled;
               return;
            end if;
            Read (Item.Data.Data (Item.Length + 1 .. History_Size), Count);
            if Count > History_Size - Item.Length then
               Status := Input_File_Error;
               return;
            elsif Count = 0 then
               EOF := True;
               exit;
            end if;
            Item.Length := Item.Length + Count;
         end loop;
         Item.Last := EOF;
         Heap_Bytes.Finalize (Item.History);
         Item.History.Data := Previous.Data;
         Previous.Data := null;
         if not EOF then
            Previous.Data := new Byte_Array'(Item.Data.Data.all);
         end if;
         Filled := Filled + 1;
         exit when EOF;
      end loop;
      Parallel_Jobs.Run (Filled, Work'Access, Status);
      if Status /= Ok then
         return;
      end if;
      for I in 1 .. Filled loop
         if Cancel /= null and then Cancel.all then
            Status := Cancelled;
            return;
         end if;
         Write (Batch (I).Result.Data (1 .. Batch (I).Produced));
      end loop;
   end loop;
exception
   when Storage_Error => Status := Insufficient_Memory;
end Deflate_Raw_Stream;
