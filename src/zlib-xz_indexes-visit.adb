with Ada.Real_Time;
separate (Zlib.XZ_Indexes)
procedure Visit
     (Index : in out XZ_Seek_Index; Requests : XZ_Intervals;
      Consumer : not null access procedure
        (Request : Positive; Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Diagnostic : access XZ_Diagnostic := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Verify : Natural := 0; Workers : Compression_Workers := 1; Prefetch, Amount : Natural := 0;
      Shared : Boolean := False; Read_Ahead : Natural := 0;
      Observe : access procedure (Stats : XZ_Decode_Statistics) := null;
      Failure : access procedure (Location : XZ_Diagnostic; Reason : Status_Code; Stage : XZ_Failure_Stage) := null)
is
   Locked : Boolean := False;
   Checking : constant Boolean := Verify /= 0 or else Failure /= null;
   Processed, Produced, Fixed : U64 := 0;
   Continue : Boolean := True;
   Active : Boolean := False;
   Lower, Upper : U64 := 0;
   Start, Final : Natural := Verify;
   procedure Poll is
   begin
      if Progress /= null and then not Progress (Processed, Produced) then
         raise Interrupted;
      end if;
   end Poll;

   type Job is limited record
      Counters : aliased XZ_Decode_Counters;
      Number : Positive;
      Plain : Heap_Bytes.Holder;
      Result : Status_Code := Invalid_Header;
      Elapsed : Duration := 0.0;
      Position : aliased XZ_Diagnostic;
      Produced : Natural := 0;
      Stage : aliased XZ_Failure_Stage := XZ_Source;
   end record;
   Jobs : array (1 .. Workers) of Job;
   Pending : Natural := 0;
   Reserved : U64 := 0;
   Window : Natural := Read_Ahead;
   procedure Acquire is
   begin
      if Shared then
         Index.Mutex.Lock;
         Locked := True;
      end if;
   end Acquire;
   procedure Unlock is
   begin
      if Locked then
         Locked := False;
         Index.Mutex.Unlock;
      end if;
   end Unlock;
   procedure Leave is
   begin
      if Active then
         Index.Readers := Index.Readers - 1;
         Index.Reading := Index.Readers /= 0;
      end if;
      Unlock;
   end Leave;

   procedure Decode (Slot : Positive; Result : out Status_Code) is
      use Ada.Real_Time;
      Start_Time : constant Time := Clock;
      J : Job renames Jobs (Slot);
      Item : constant XZ_Block_Info := Get_Block (Index, J.Number);
      Plain : Heap_Bytes.Holder renames J.Plain;
      Cursor : U64 := Item.Start;
      Last : constant U64 := Cursor + (Item.Packed + 3) / 4 * 4;
      Used : Natural := 0;
      Size : U64;
      History : Heap_Bytes.Holder;
      procedure Supply (B : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural (U64'Min (B'Length, Last - Cursor));
         if Count /= 0 then
            Index.Mutex.Lock;
            begin
               Fetch (Index, [], Cursor, B (B'First .. B'First + Count - 1));
            exception
               when others => Index.Mutex.Unlock; raise;
            end;
            Index.Mutex.Unlock;
            Cursor := Cursor + U64 (Count);
         end if;
      end Supply;
      procedure Store (B : Byte_Array; More : in out Boolean) is
      begin
         Plain.Data (Used + 1 .. Used + B'Length) := B;
         Used := Used + B'Length;
         J.Produced := Used;
         More := True;
      end Store;
   begin
      Result := Ok;
      Heap_Bytes.Allocate (Plain, Natural (Item.Plain));
      Heap_Bytes.Allocate (History, Natural (Item.Plain));
      J.Counters := (others => <>);
      XZ_Wide_Stream (Supply'Access, Store'Access, Item.Plain, Size, J.Result, Item.Plain,
                      History => History.Data, Expected => Item.Packed, Check_Id => Item.Check,
                      Diagnostic => J.Position'Access, Failure_Stage => J.Stage'Access,
                      Counters => (if Observe = null then null else J.Counters'Access));
      J.Elapsed := To_Duration (Clock - Start_Time);
      if J.Result = Ok and then (Size /= Item.Plain or else Size /= U64 (Used)) then
         J.Stage := XZ_Sizes;
         J.Result := Invalid_Header;
      end if;
   exception
      when File_Error => J.Stage := XZ_Source; J.Result := Input_File_Error;
      when Storage_Error => J.Result := Insufficient_Memory;
   end Decode;

   procedure Publish (Number : Positive; Hit : Natural; Plain : Byte_Array) is
      Item : constant XZ_Block_Info := Get_Block (Index, Number);
      First : constant U64 := Item.Position;
      After : constant U64 := First + Item.Plain;
      Size : constant U64 := Item.Plain;
      Slot : Compression_Workers := 1;
      Width : constant Natural := (if Index.Storage = null then 0 else Index.Storage'Length / Index.Slots);
      function Address_Of (I : Positive) return Positive is (Index.Storage'First + (I - 1) * Width);
      procedure Deliver (Data : Byte_Array) is
         B : Byte_Array renames Data;
      begin
         for J in Requests'Range loop
            declare
               R : XZ_Interval renames Requests (J);
               L : constant U64 := U64'Max (First, R.Offset);
               H : constant U64 := U64'Min (After, R.Offset + R.Length);
            begin
               if L < H then
                  Consumer (J, L, B (B'First + Natural (L - First) .. B'First + Natural (H - First) - 1), Continue);
                  Produced := Produced + H - L;
                  Index.Stats.Output_Bytes := Index.Stats.Output_Bytes + (H - L);
                  exit when not Continue;
               end if;
            end;
         end loop;
      end Deliver;
   begin
      if Hit > 0 then
         Index.Stats.Cache_Hits := Index.Stats.Cache_Hits + 1;
         if Index.Policy = Least_Recently_Used then
            Index.Clock := Index.Clock + 1;
            Index.Stamps (Hit) := Index.Clock;
         end if;
         if Index.Storage = null then
            Deliver (Index.Cache (Hit).all);
         else
            Deliver (Index.Storage (Address_Of (Hit) .. Address_Of (Hit) + Natural (Size) - 1));
         end if;
         return;
      end if;
      Processed := Processed + (Item.Packed + 3) / 4 * 4;
      Index.Stats.Input_Bytes := Index.Stats.Input_Bytes + (Item.Packed + 3) / 4 * 4;
      Index.Stats.Decoded_Blocks := Index.Stats.Decoded_Blocks + 1;
      Deliver (Plain);
      if Checking or else Size = 0 or else Size > Index.Cache_Limit or else
        (Index.Storage /= null and then Size > U64 (Width))
      then
         return;
      end if;
      if (for some Key of Index.Keys => Key = Number) then
         return;
      end if;
      loop
         Slot := 1;
         for I in 1 .. Index.Slots loop
            if Index.Keys (I) = 0 and then Index.Cached + Size <= Index.Cache_Limit then
               Slot := I;
               exit;
            elsif Index.Keys (I) /= 0 and then
              (Index.Keys (Slot) = 0 or else Index.Stamps (I) < Index.Stamps (Slot))
            then
               Slot := I;
            end if;
         end loop;
         if Index.Keys (Slot) /= 0 then
            declare
               Old : constant Natural := Index.Keys (Slot);
               Removed : constant U64 := Get_Block (Index, Old).Plain;
            begin
               Index.Cached := Index.Cached - Removed;
            end;
            Free_Buffer (Index.Cache (Slot));
            Index.Keys (Slot) := 0;
         end if;
         exit when Index.Cached + Size <= Index.Cache_Limit;
      end loop;
      if Index.Storage = null then
         Index.Cache (Slot) := new Byte_Array'(Plain);
      else
         Index.Storage (Address_Of (Slot) .. Address_Of (Slot) + Plain'Length - 1) := Plain;
      end if;
      Index.Keys (Slot) := Number;
      Index.Clock := Index.Clock + 1;
      Index.Stamps (Slot) := Index.Clock;
      Index.Cached := Index.Cached + Size;
   end Publish;

   procedure Mark (Number : Positive) is
      Item : constant XZ_Block_Info := Get_Block (Index, Number);
   begin
      if Diagnostic /= null then
         Diagnostic.all := (Index.Streams - Item.Stream + 1, Number, Item.Start - 1, Item.Position);
      end if;
   end Mark;

   procedure Report (Number : Positive; Reason : Status_Code; Stage : XZ_Failure_Stage) is
      B : constant XZ_Block_Info := Get_Block (Index, Number);
   begin
      Failure ((Index.Streams - B.Stream + 1, Number, B.Start - 1, B.Position), Reason, Stage);
   end Report;

   procedure Drain is
   begin
      if Pending = 0 then
         return;
      end if;
      Index.Stats.Peak_Buffer_Bytes :=
        U64'Max (Index.Stats.Peak_Buffer_Bytes, Index.Cached + Index.Reserved + Reserved);
      if Pending > 1 then
         Index.Stats.Parallel_Batches := Index.Stats.Parallel_Batches + 1;
      end if;
      Index.Reserved := Index.Reserved + Reserved;
      Unlock;
      begin
         Parallel_Jobs.Run (Pending, Decode'Access, Status);
      exception
         when others =>
            Acquire;
            Index.Reserved := Index.Reserved - Reserved;
            raise;
      end;
      Acquire;
      Index.Reserved := Index.Reserved - Reserved;
      for I in 1 .. Pending loop
         exit when Status /= Ok or else not Continue;
         Mark (Jobs (I).Number);
         if Observe /= null then
            declare
               J : Job renames Jobs (I);
               Item : constant XZ_Block_Info := Get_Block (Index, J.Number);
            begin
               Observe ((J.Counters, (Index.Streams - Item.Stream + 1, J.Number, Item.Start - 1, Item.Position),
                         Item.Packed, Item.Plain, U64 (J.Produced), Item.Start - 1 + J.Position.File_Offset,
                         J.Elapsed, J.Result, J.Stage));
            end;
         end if;
         if Jobs (I).Result = Ok then
            Publish (Jobs (I).Number, 0, Jobs (I).Plain.Data.all);
         elsif Failure /= null then
            Report (Jobs (I).Number, Jobs (I).Result, Jobs (I).Stage);
         else
            Status := Jobs (I).Result;
            return;
         end if;
         Heap_Bytes.Finalize (Jobs (I).Plain);
         Poll;
      end loop;
      Pending := 0;
      Reserved := 0;
   end Drain;

   procedure Block (Number : Positive) is
      Item : constant XZ_Block_Info := Get_Block (Index, Number);
      Cost : U64;
   begin
      if Item.Plain > U64 (Max_Block_Bytes) then
         if Failure /= null then
            Drain;
            Report (Number, Insufficient_Memory, XZ_Sizes);
            return;
         end if;
         Mark (Number);
         raise Over_Budget;
      end if;
      Cost := MiB + 2 * Item.Plain;
      if not Checking and then (for some K of Index.Keys => K = Number) then
         Drain;
         if Status /= Ok or else not Continue then
            return;
         end if;
         for I in Index.Keys'Range loop
            if Index.Keys (I) = Number then
               Mark (Number);
               Publish (Number, I, []);
               return;
            end if;
         end loop;
      end if;
      if Fixed + Index.Reserved + Reserved + Cost + Index.Cached > Index.Budget then
         Drain;
         if Status /= Ok or else not Continue then
            return;
         elsif Fixed + Index.Reserved + Cost > Index.Budget then
            if Failure /= null then
               Report (Number, Insufficient_Memory, XZ_Sizes);
               return;
            end if;
            Mark (Number);
            raise Over_Budget;
         elsif Fixed + Index.Reserved + Cost + Index.Cached > Index.Budget then
            Clear_Cache (Index);
         end if;
      end if;
      Pending := Pending + 1;
      Reserved := Reserved + Cost;
      Jobs (Pending).Number := Number;
      Jobs (Pending).Position := (others => <>);
      Jobs (Pending).Produced := 0;
      Jobs (Pending).Elapsed := 0.0;
      Jobs (Pending).Stage := XZ_Source;
      if Pending = Workers then
         Drain;
      end if;
   end Block;
begin
   Status := Ok;
   if Diagnostic /= null then
      Diagnostic.all := (others => <>);
   end if;
   Acquire;
   if not Index.Ready or else (Index.Reading and then (not Shared or else Index.Readers = 0))
     or else Verify > Index.Count
   then
      raise Invalid;
   end if;
   Lower := Index.Total;
   for R of Requests loop
      if R.Offset > Index.Total or else R.Length > Index.Total - R.Offset then
         raise Invalid;
      end if;
      if R.Length > 0 then
         Lower := U64'Min (Lower, R.Offset);
         Upper := U64'Max (Upper, R.Offset + R.Length);
      end if;
   end loop;
   if Failure /= null then
      Start := 1;
      Final := Index.Count;
   elsif Prefetch /= 0 then
      if Prefetch > Index.Count or else Amount > Index.Count - Prefetch + 1 or else Index.Cache_Limit = 0 then
         raise Invalid;
      end if;
      Start := Prefetch;
      Final := Prefetch + (Amount - 1);
   elsif Verify = 0 then
      Start := Locate (Index, Lower);
      Final := Index.Count;
   end if;
   Index.Readers := Index.Readers + 1;
   Index.Reading := True;
   Active := True;
   Release (Index);
   Fixed := Base;
   if Index.Blocks /= null then
      Fixed := Fixed + Record_Bytes * U64 (Index.Blocks'Length);
   end if;
   Poll;
   for I in Start .. Final loop
      exit when Prefetch = 0 and then not Checking and then Get_Block (Index, I).Position >= Upper;
      declare
         B : constant XZ_Block_Info := Get_Block (Index, I);
      begin
         if Prefetch /= 0 or else Checking or else (B.Plain > 0 and then
           (for some R of Requests => R.Length > 0 and then R.Offset < B.Position + B.Plain
            and then R.Offset + R.Length > B.Position))
         then
            Block (I);
            exit when Status /= Ok or else not Continue;
            Poll;
         end if;
      end;
   end loop;
   if Status = Ok and then Continue then
      Drain;
   end if;
   if Status = Ok and then Read_Ahead = XZ_Auto_Read_Ahead and then Upper > 0 then
      Window := (if Lower = Index.Last_End then Natural'Min (Index.Slots, Index.Ahead + 1) else 0);
      Index.Ahead := Window;
      Index.Last_End := Upper;
   end if;
   if Status = Ok and then Window > 0 and then Index.Cache_Limit > 0 and then Upper > 0 then
      declare
         First : constant Positive := Locate (Index, Upper - 1) + 1;
      begin
         --  Speculative failures never invalidate an already verified range.
         for I in First .. First - 1 + Natural'Min (Window, Index.Count - First + 1) loop
            Block (I);
            exit when Status /= Ok;
         end loop;
         if Status = Ok then
            Drain;
         end if;
         Status := Ok;
      exception
         when Over_Budget | Storage_Error | File_Error => Status := Ok;
      end;
   end if;
   Leave;
exception
   when E : others =>
      Leave;
      declare
         use Ada.Exceptions;
         Id : constant Exception_Id := Exception_Identity (E);
      begin
         if Id = Invalid'Identity or else Id = Constraint_Error'Identity then
            Status := Invalid_Header;
         elsif Id = Over_Budget'Identity or else Id = Storage_Error'Identity then
            Status := Insufficient_Memory;
         elsif Id = Corrupt'Identity then
            Status := Invalid_Checksum;
         elsif Id = File_Error'Identity then
            Status := Input_File_Error;
         elsif Id = Interrupted'Identity then
            Status := Cancelled;
         else
            raise;
         end if;
      end;
end Visit;
