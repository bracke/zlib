with Ada.Finalization;
with Zlib.Zstd_Output;
with Zlib.Zstd_Limits;
with Ada.Unchecked_Deallocation;
with Ada.Streams.Stream_IO;
with Zlib.Native_Files;
with Ada.Containers.Vectors;
with Zlib.Heap_Bytes;
with Zlib.Zstd_Encoder;
with Zlib.Zstd_Decoder;
with Zlib.Zstd_XXH64;

package body Zlib.Zstd_Frames is
   subtype U64 is Interfaces.Unsigned_64;
   use type U64;
   use type Interfaces.Unsigned_32;
   Table_Magic : constant := 16#184D_2A5E#;
   Footer_Magic : constant := 16#8F92_EAB1#;

   package Vectors is new Ada.Containers.Vectors (Index_Type => Natural, Element_Type => Byte);
   function To_Array is new Heap_Bytes.Vector_To_Array (Vectors);

   procedure Put (Target : in out Vectors.Vector; Value : U64) is
   begin
      for I in 0 .. 3 loop
         Target.Append (Byte (Interfaces.Shift_Right (Value, 8 * I) and 255));
      end loop;
   end Put;

   generic
      Width : Positive;
      with procedure Execute (Slot : Positive);
   package Executors is
      procedure Launch (Slot : Positive; Job : Positive);
      procedure Wait_For (Count : Natural);
      procedure Batch (Count : Positive);
   end Executors;

   package body Executors is
      task type Worker with Storage_Size => 2 * 1_024 * 1_024 is
         entry Start (Slot : Positive);
         entry Join;
      end Worker;

      task body Worker is
         Number : Positive;
      begin
         loop
            select
               accept Start (Slot : Positive) do
                  Number := Slot;
               end Start;
            or
               terminate;
            end select;
            Execute (Number);
            --  A reader exception can unwind the master while jobs run.
            select
               accept Join;
            or
               terminate;
            end select;
         end loop;
      end Worker;

      Pool : array (2 .. Width) of Worker;

      procedure Launch (Slot : Positive; Job : Positive) is
      begin
         Pool (Slot + 1).Start (Job);
      end Launch;

      procedure Wait_For (Count : Natural) is
      begin
         for Slot in 1 .. Count loop
            Pool (Slot + 1).Join;
         end loop;
      end Wait_For;

      procedure Batch (Count : Positive) is
      begin
         for I in 2 .. Count loop
            Pool (I).Start (I);
         end loop;
         Execute (1);
         for I in 2 .. Count loop
            Pool (I).Join;
         end loop;
      end Batch;
   end Executors;

   function Parallel_Decode
     (Input : Byte_Array;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Options : Zstd_Options := (others => <>)) return Byte_Array
   is
      type Request is limited record
         Start, Size : Natural;
         Header, Used : Natural := 0;
         Limit : U64;
         Data : Heap_Bytes.Holder;
         Result : Status_Code := Invalid_Block_Type;
      end record;

      Jobs : array (1 .. Workers) of Request;
      Cursor, Frames, Blocks : Natural := 0;
      Remaining : U64 := U64'Min
        (U64'Min (Max_Output_Bytes, U64 (Natural'Last)), Zstd_Limits.Output_Limit (Options, Max_Window_Bytes, Workers));
      Output : Zstd_Output.Buffer (Natural (Remaining));

      Isolated : Boolean := False;
      Info_First : Zstd_Frame_Info;
      procedure Decode (Slot : Positive) is
         Job : Request renames Jobs (Slot);
      begin
         if Isolated then
            Heap_Bytes.Allocate (Job.Data, 131_072);
            Zstd_Decoder.Isolated_Block
              (Input (Job.Start .. Job.Start + (Job.Size - 1)), Job.Header, Info_First.Window_Size,
               Max_Window_Bytes, Options.Use_SIMD, Job.Data.Data.all, Job.Used, Job.Result);
            return;
         end if;
         declare
            Plain : constant Byte_Array := Zstd_Decoder.Decode
              (Input (Job.Start .. Job.Start + (Job.Size - 1)), Job.Result, Job.Limit,
               Max_Window_Bytes, Dictionary, Options);
         begin
            Heap_Bytes.Allocate (Job.Data, Plain'Length);
            Job.Data.Data.all := Plain;
         end;
      exception
         when Storage_Error => Job.Result := Insufficient_Memory;
         when others => Job.Result := Invalid_Block_Type;
      end Decode;

      --  Task objects are activated during elaboration, before the budget
      --  rejection below. Keep the pool empty for inadmissible requests.
      Admitted : constant Boolean :=
        Options.Max_Memory_Bytes >= Zstd_Limits.Decoder (Max_Window_Bytes) * U64 (Workers);
      package Team is new Executors ((if Admitted then Workers else 1), Decode);
      procedure Batch (Count : Positive) renames Team.Batch;

      --  Speculate only on a single, fully scanned frame. Any dependency
      --  or failure discards the batch and uses the ordinary state machine.
      function Try_Blocks return Boolean is
         Hash : Zstd_XXH64.State;
         Position : Natural := Info_First.Header_Size;
         Left : Natural := Info_First.Block_Count;
         function Field (N : Positive) return U64 is
            Value : U64 := 0;
         begin
            for I in reverse 0 .. N - 1 loop
               Value := Value * 256 + U64 (Input (Input'First + Position + I));
            end loop;
            Position := Position + N;
            return Value;
         end Field;
      begin
         Isolated := True;
         Zstd_XXH64.Reset (Hash);
         while Left > 0 loop
            declare
               Count : constant Positive := Positive'Min (Workers, Left);
            begin
               for J of Jobs (1 .. Count) loop
                  J.Header := Natural (Field (3));
                  J.Size := (if J.Header / 2 mod 4 = 1 then 1 else J.Header / 8);
                  J.Start := (if J.Size = 0 then 1 else Input'First + Position);
                  Position := Position + J.Size;
               end loop;
               Batch (Count);
               for J of Jobs (1 .. Count) loop
                  if J.Result /= Ok or else U64 (Output.Length) + U64 (J.Used) > Remaining then
                     return False;
                  end if;
                  if Info_First.Has_Checksum then
                     Zstd_XXH64.Update (Hash, J.Data.Data (1 .. J.Used));
                  end if;
                  Output.Append (J.Data.Data (1 .. J.Used));
               end loop;
               Left := Left - Count;
            end;
         end loop;
         return (not Info_First.Size_Known or else U64 (Output.Length) = Info_First.Content_Size)
           and then (not Info_First.Has_Checksum or else (Zstd_XXH64.Digest (Hash) and 16#FFFF_FFFF#) = Field (4));
      end Try_Blocks;

      Empty : constant Byte_Array := [1 .. 0 => 0];
   begin
      if not Admitted then
         Status := Insufficient_Memory;
         return Empty;
      end if;
      Status := Unexpected_End_Of_Input;
      while Cursor < Input'Length loop
         declare
            Count : Natural := 0;
            Reserved : U64 := 0;
         begin
            while Count < Workers and then Cursor < Input'Length loop
               declare
                  Info : Zstd_Frame_Info;
                  Start : constant Natural := Input'First + Cursor;
                  Ceiling : U64;
               begin
                  if Frames = Options.Max_Frames then
                     Status := Cancelled;
                     return Empty;
                  end if;
                  Zstd_Decoder.Inspect (Input (Start .. Input'Last), Info, Status, Options.Magicless);
                  if Status /= Ok then
                     return Empty;
                  elsif Info.Block_Count > Options.Max_Blocks - Blocks then
                     Status := Cancelled;
                     return Empty;
                  end if;
                  if Cursor = 0 and then Info.Frame_Size = Input'Length and then Info.Block_Count > 1
                    and then Dictionary'Length = 0 and then Options.Dictionaries.Head = null
                    and then Info.Dictionary_ID = 0 and then Options.Cancel = null
                    and then Options.Max_Memory_Bytes = U64'Last and then Options.Max_CPU_Time <= 0.0
                  then
                     Info_First := Info;
                     if Try_Blocks then
                        return Output.Result;
                     end if;
                     Output.Clear;
                     Isolated := False;
                  end if;
                  --  A frame of unknown size can expand by at most 128 KiB per
                  --  block. Shrink the batch rather than multiply a global cap.
                  Ceiling := (if Info.Size_Known then Info.Content_Size else U64 (Info.Block_Count) * 131_072);
                  exit when Count > 0 and then Ceiling > Remaining - Reserved;
                  Count := Count + 1;
                  Jobs (Count).Limit := U64'Min (Ceiling, Remaining - Reserved);
                  Reserved := Reserved + Jobs (Count).Limit;
                  Jobs (Count).Start := Start;
                  Jobs (Count).Size := Info.Frame_Size;
                  Frames := Frames + 1;
                  Blocks := Blocks + Info.Block_Count;
                  Cursor := Cursor + Info.Frame_Size;
               end;
            end loop;
            if Count = 1 then
               Decode (1);
            else
               Batch (Count);
            end if;
            for I in 1 .. Count loop
               Status := Jobs (I).Result;
               if Status /= Ok then
                  return Empty;
               end if;
               Remaining := Remaining - Jobs (I).Data.Data'Length;
               Output.Append (Jobs (I).Data.Data.all);
            end loop;
         end;
      end loop;
      return Output.Result;
   exception
      when Storage_Error | Tasking_Error =>
         Status := Insufficient_Memory;
         return Empty;
   end Parallel_Decode;

   procedure Decode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Window_Bytes : Positive;
      Status : out Status_Code;
      Max_Output_Bytes : U64;
      Dictionary : Byte_Array;
      Options : Zstd_Options)
   is
      --  Keep the original bounds for tight budgets. Larger batches
      --  let workers process independent multi-megabyte frames together.
      MiB : constant := Zstd_Limits.MiB;
      Team_Cost : constant U64 := Zstd_Limits.Decoder (Max_Window_Bytes) * U64 (Options.Stream_Workers);
      Width : constant Positive := Options.Stream_Workers;
      Input_Share : constant := 2 * MiB;
      Output_Share : constant := 8 * MiB;
      --  Grant as many shares as fit before falling back to the
      --  minimum batch. The serial guard below checks that minimum.
      function Batch_Width return Positive is
      begin
         for N in reverse 3 .. Width loop
            if Options.Max_Memory_Bytes >= Team_Cost + U64 (N) * (Input_Share + 12 * Output_Share) then
               return N;
            end if;
         end loop;
         return 2;
      end Batch_Width;
      Scale : constant Positive := Batch_Width;
      Capacity : constant Positive := Input_Share * Scale;
      Batch_Limit : constant U64 := Output_Share * U64 (Scale);
      Buffer : Heap_Bytes.Holder;
      Local : Zstd_Options := Options;
      Available, Sent : Natural := 0;
      Remaining : U64 := Max_Output_Bytes;
      EOF, Seen : Boolean := False;

      --  Replay bounded lookahead before resuming the ordinary block reader.
      procedure Replay (Bytes : out Byte_Array; Count : out Natural) is
      begin
         if Sent < Available then
            Count := Natural'Min (Available - Sent, Bytes'Length);
            Bytes (Bytes'First .. Bytes'First + Count - 1) := Buffer.Data (Sent + 1 .. Sent + Count);
            Sent := Sent + Count;
         elsif EOF then
            Count := 0;
         else
            Read (Bytes, Count);
         end if;
      end Replay;

      procedure Run_Batches is
         type Request is record
            Offset, Size, Limit, Used : Natural;
            Result : Status_Code;
         end record;
         Jobs : array (1 .. Local.Stream_Workers) of Request;
         Plain : array (Jobs'Range) of Heap_Bytes.Holder;
         More : Boolean := True;
         --  Jobs use offsets relative to the first unread byte. Move
         --  the unread suffix only when another read needs room.
         Head : Natural := 0;

         procedure Decode (Slot : Positive) is
            Job : Request renames Jobs (Slot);
         begin
            Zstd_Decoder.Decode_Frame
              (Buffer.Data (Head + Job.Offset + 1 .. Head + Job.Offset + Job.Size), Plain (Slot),
               Job.Limit, Max_Window_Bytes, Dictionary, Local, Job.Used, Job.Result);
         exception
            when Storage_Error => Job.Result := Insufficient_Memory;
            when others => Job.Result := Invalid_Block_Type;
         end Decode;
         package Team is new Executors (Local.Stream_Workers, Decode);

         procedure Deliver (Bytes : Byte_Array) is
            First : Natural := Bytes'First;
         begin
            while First <= Bytes'Last loop
               declare
                  Last : constant Natural := Natural'Min (Bytes'Last, First + 131_071);
               begin
                  Consumer (Bytes (First .. Last), More);
                  exit when not More;
                  First := Last + 1;
               end;
            end loop;
            Remaining := Remaining - Bytes'Length;
         end Deliver;
      begin
         Heap_Bytes.Allocate (Buffer, Capacity);
         Local.Max_Memory_Bytes := Options.Max_Memory_Bytes - U64 (Capacity);
         loop
            declare
               Count, Frames, Blocks, Cursor, Running : Natural := 0;
               Ceiling : U64 := 0;
               Info : Zstd_Frame_Info;
            begin
               --  Workers borrow slices of Buffer. Reclaim a mostly
               --  consumed buffer before starting any concurrent reads.
               if Head >= Capacity / 2 then
                  Buffer.Data (1 .. Available - Head) := Buffer.Data (Head + 1 .. Available);
                  Available := Available - Head;
                  Head := 0;
               end if;
               while Frames < Local.Stream_Workers loop
                  if Local.Cancel /= null and then Local.Cancel.all then
                     Status := Cancelled;
                     return;
                  end if;
                  Zstd_Decoder.Inspect (Buffer.Data (Head + Cursor + 1 .. Available), Info, Status, Local.Magicless);
                  if Status = Unexpected_End_Of_Input and then not EOF and then Available = Capacity
                    and then Head > 0
                  then
                     Buffer.Data (1 .. Available - Head) := Buffer.Data (Head + 1 .. Available);
                     Available := Available - Head;
                     Head := 0;
                  elsif Status = Unexpected_End_Of_Input and then not EOF and then Available < Capacity then
                     declare
                        Increment : constant Natural := Natural'Max (65_536, (Available - Head - Cursor) / 2);
                        Goal : constant Natural := Natural'Min (Capacity, Available + Increment);
                     begin
                        while Available < Goal loop
                           Read (Buffer.Data (Available + 1 .. Goal), Count);
                           if Count > Goal - Available then
                              raise Status_Error;
                           elsif Count = 0 then
                              EOF := True;
                              exit;
                           end if;
                           Available := Available + Count;
                        end loop;
                     end;
                  elsif Status /= Ok then
                     exit;
                  else
                     declare
                        Size : constant U64 :=
                          (if Info.Size_Known then Info.Content_Size else U64 (Info.Block_Count) * 131_072);
                     begin
                        exit when Size > Batch_Limit - Ceiling;
                        Jobs (Frames + 1) :=
                          (Cursor, Info.Frame_Size, Natural (Size), 0, Invalid_Block_Type);
                        Ceiling := Ceiling + Size;
                        Frames := Frames + 1;
                        Blocks := Blocks + Info.Block_Count;
                        Cursor := Cursor + Info.Frame_Size;
                        --  Start large independent frames as soon as
                        --  available. Head zero rules out compaction
                        --  until this batch completes. Keep one slot
                        --  for the caller when the batch fills.
                        if Head = 0 and then Local.Stream_Workers >= 4
                          and then Local.Cancel = null and then Size >= 262_144
                          and then Running = Frames - 1 and then Frames < Local.Stream_Workers
                          and then Ceiling <= Remaining and then Frames <= Local.Max_Frames
                          and then Blocks <= Local.Max_Blocks
                        then
                           Team.Launch (Frames, Frames);
                           Running := Frames;
                        end if;
                     end;
                  end if;
               end loop;
               if Frames = 0 then
                  if EOF and then Available = Head and then Seen then
                     Status := Ok;
                  else
                     Sent := Head;
                     Zstd_Decoder.Decode_Stream
                       (Replay'Access, Consumer, Max_Window_Bytes, Status, Remaining, Dictionary, Local);
                  end if;
                  return;
               end if;
               if Ceiling <= Remaining
                 and then Frames <= Local.Max_Frames and then Blocks <= Local.Max_Blocks
               then
                  --  Validate every frame before delivering this batch.
                  if Running < Frames then
                     --  Start the largest remaining frames first. Only the
                     --  dispatch order changes, never the delivery order.
                     declare
                        Order : array (Running + 1 .. Frames) of Positive := [others => 1];
                        J : Positive;
                     begin
                        for I in Order'Range loop
                           J := I;
                           while J > Order'First and then Jobs (Order (J - 1)).Size < Jobs (I).Size loop
                              Order (J) := Order (J - 1);
                              J := J - 1;
                           end loop;
                           Order (J) := I;
                        end loop;
                        for I in Order'First .. Frames - 1 loop
                           Team.Launch (I, Order (I));
                        end loop;
                        Decode (Order (Frames));
                     end;
                  end if;
                  Team.Wait_For (Natural'Max (Running, Frames - 1));
                  for Job of Jobs (1 .. Frames) loop
                     Status := Job.Result;
                     if Status /= Ok then
                        return;
                     end if;
                  end loop;
                  for I in 1 .. Frames loop
                     Deliver (Plain (I).Data (1 .. Jobs (I).Used));
                     exit when not More;
                  end loop;
                  --  Keep a batch worth of scratch, including idle slots.
                  --  A partial batch can reuse the full budget even when
                  --  more workers were requested than frames would fit.
                  declare
                     use type Heap_Bytes.Byte_Array_Access;
                     Space : Natural := Natural (Batch_Limit);
                  begin
                     for Slot of Plain loop
                        if Slot.Data /= null then
                           if Slot.Data'Length - 131_072 <= Space then
                              Space := Space - (Slot.Data'Length - 131_072);
                           else
                              Heap_Bytes.Finalize (Slot);
                           end if;
                        end if;
                     end loop;
                  end;
               else
                  Team.Wait_For (Running);
                  --  Preserve the ordinary decoder's error order
                  --  at budget boundaries.
                  declare
                     Result : constant Byte_Array := Parallel_Decode
                       (Buffer.Data (Head + 1 .. Head + Cursor), Status, Remaining, Max_Window_Bytes, Dictionary,
                        Local.Stream_Workers, Local);
                  begin
                     if Status /= Ok then
                        return;
                     end if;
                     Deliver (Result);
                  end;
               end if;
               exit when not More;
               Seen := True;
               Local.Max_Blocks := Local.Max_Blocks - Blocks;
               Local.Max_Frames := Local.Max_Frames - Frames;
               Head := Head + Cursor;
               if Head = Available then
                  Head := 0;
                  Available := 0;
               end if;
            end;
         end loop;
      end Run_Batches;
   begin
      if Options.Stream_Workers = 1 or else Options.Max_CPU_Time > 0.0
        or else Options.Max_Memory_Bytes <
          U64 (Capacity) + Team_Cost + 12 * Batch_Limit
      then
         Zstd_Decoder.Decode_Stream (Read, Consumer, Max_Window_Bytes, Status, Remaining, Dictionary, Local);
         return;
      end if;
      Run_Batches;
   end Decode_Stream;

   procedure Encode_Frames
     (Length : Interfaces.Unsigned_64;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code;
      Level : Zstd_Level;
      Dictionary : Byte_Array;
      Workers : Zstd_Workers;
      Frame_Size : Positive;
      Seekable : Boolean;
      Options : Zstd_Options := (others => <>))
   is
      Unit_Size : constant Positive := (if Options.Single_Frame then 131_072 else Frame_Size);
      Count : constant U64 := (if Length = 0 then 1 else 1 + (Length - 1) / U64 (Unit_Size));
      Hash : Zstd_XXH64.State;
      Width : constant Positive := Positive (U64'Min (U64 (Workers), Count));
      Frames : Positive;
      Index : Vectors.Vector;
      Left : U64 := Length;
      Previous : Heap_Bytes.Holder;

      type Job is limited record
         Source, Bytes, Overlap, Scratch : Heap_Bytes.Holder;
         Encoder : Zstd_Encoder.State;
         Written : Natural;
         First : Boolean;
         Size : Natural;
         Check : U64;
         Result : Status_Code;
      end record;
      Jobs : array (1 .. Width) of Job;

      --  Workers retain their allocations between batches. Source and
      --  overlap have exact bounds because they are passed as entire arrays.
      procedure Resize (Item : in out Heap_Bytes.Holder; Size : Natural) is
         use type Heap_Bytes.Byte_Array_Access;
      begin
         if Item.Data = null or else Item.Data'Length /= Size then
            Heap_Bytes.Allocate (Item, Size);
         end if;
      end Resize;

      procedure Fill (J : in out Job) is
         Taken, Got : Natural := 0;
      begin
         J.First := Left = Length;
         J.Size := Natural (U64'Min (U64 (Unit_Size), Left));
         Resize (J.Source, J.Size);
         while Taken < J.Size loop
            Read (J.Source.Data (Taken + 1 .. J.Size), Got);
            if Got = 0 or else Got > J.Size - Taken then
               raise Ada.Streams.Stream_IO.Data_Error;
            end if;
            Taken := Taken + Got;
         end loop;
         if Options.Single_Frame and then Options.Independent_Blocks then
            Resize (J.Overlap, 0);
         elsif Options.Single_Frame then
            --  Transfer ownership of the previous block to this slot.
            declare
               Spare : constant Heap_Bytes.Byte_Array_Access := J.Overlap.Data;
            begin
               J.Overlap.Data := Previous.Data;
               Previous.Data := Spare;
            end;
            if J.First then
               Resize (J.Overlap, 0);
            end if;
            Resize (Previous, J.Size);
            Previous.Data.all := J.Source.Data.all;
         end if;
         Left := Left - U64 (J.Size);
      end Fill;

      procedure Compress (Slot : Positive) is
         J : Job renames Jobs (Slot);
         Plain : Byte_Array renames J.Source.Data.all;
         Taken : Natural := 0;

         procedure Supply (Bytes : out Byte_Array; Count : out Natural) is
         begin
            Count := Natural'Min (Bytes'Length, J.Size - Taken);
            if Count > 0 then
               Bytes (Bytes'First .. Bytes'First + Count - 1) := Plain (Taken + 1 .. Taken + Count);
               Taken := Taken + Count;
            end if;
         end Supply;

         procedure Store (Bytes : Byte_Array) is
         begin
            J.Bytes.Data (J.Written + 1 .. J.Written + Bytes'Length) := Bytes;
            J.Written := J.Written + Bytes'Length;
         end Store;
      begin
         J.Written := 0;
         if Options.Single_Frame then
            Resize (J.Bytes, Unit_Size + 7);
            Zstd_Encoder.Independent_Block
              (J.Encoder, Plain, J.Result, Level, (if J.First then Dictionary else []),
               J.Overlap.Data.all, Options, J.Bytes.Data.all, J.Written);
         else
            declare
               Bound : constant U64 := Zstd_Compress_Bound (U64 (J.Size));
            begin
               if Bound > U64 (Natural'Last) then
                  J.Result := Insufficient_Memory;
                  return;
               end if;
               Resize (J.Bytes, Natural (Bound));
            end;
            Resize (J.Scratch, 131_072 + 7);
            Zstd_Encoder.Initialize (J.Encoder, Level, Dictionary, J.Result, Options);
            if J.Result = Ok then
               Zstd_Encoder.Pump
                 (J.Encoder, J.Scratch.Data.all, Supply'Access, Store'Access, U64 (J.Size), J.Result);
            end if;
         end if;
         if Seekable then
            J.Check := Zstd_XXH64.Compute (Plain) and 16#FFFF_FFFF#;
         end if;
      exception
         when Storage_Error =>
            J.Result := Insufficient_Memory;
         when others =>
            J.Result := Invalid_Block_Type;
      end Compress;

      procedure Append (J : Job) is
      begin
         Status := J.Result;
         if Status = Ok then
            if Options.Single_Frame and then Options.Checksum then
               Zstd_XXH64.Update (Hash, J.Source.Data.all);
            end if;
            Write (J.Bytes.Data (1 .. J.Written));
            if Seekable then
               Put (Index, U64 (J.Written));
               Put (Index, U64 (J.Size));
               Put (Index, J.Check);
            end if;
         end if;
      end Append;

      --  Workers own disjoint slots. Wait for each slot before publishing
      --  its result in input order or assigning it to the next batch.
      procedure Parallel is
         task type Worker with Storage_Size => 4 * 1_024 * 1_024 is
            entry Start (Slot : Positive);
            entry Wait_For_Result;
         end Worker;

         task body Worker is
            Mine : Positive;
         begin
            loop
               select
                  accept Start (Slot : Positive) do
                     Mine := Slot;
                  end Start;
               or
                  terminate;
               end select;
               Compress (Mine);
               select
                  accept Wait_For_Result;
               or
                  terminate;
               end select;
            end loop;
         end Worker;

         Pool : array (1 .. Width) of Worker;
         Done : Natural := 0;
      begin
         while Done < Frames loop
            declare
               Batch : constant Positive := Positive'Min (Width, Frames - Done);
            begin
               for I in 1 .. Batch loop
                  Fill (Jobs (I));
                  Pool (I).Start (I);
               end loop;
               for I in 1 .. Batch loop
                  Pool (I).Wait_For_Result;
                  Append (Jobs (I));
                  if Status /= Ok then
                     return;
                  end if;
               end loop;
               Done := Done + Batch;
            end;
         end loop;
      end Parallel;
   begin
      if Options.Max_Memory_Bytes <
        U64 (Width) * (Zstd_Limits.Encoder (Options) + 10 * U64 (Unit_Size))
        + (if Seekable then 64 * U64'Min (Count, U64 (Natural'Last)) else 0)
      then
         Status := Insufficient_Memory;
         return;
      end if;
      if Count > U64 (Natural'Last) or else (Seekable and then Count > (U64 (Natural'Last) - 17) / 12) then
         Status := Insufficient_Memory;
         return;
      end if;
      if Seekable and then (Options.Single_Frame or else Options.Magicless) then
         Status := Unsupported_Method;
         return;
      end if;
      if Options.Single_Frame then
         declare
            E : Zstd_Encoder.State;
         begin
            Zstd_Encoder.Initialize (E, Level, Dictionary, Status, Options);
            if Status /= Ok then
               return;
            end if;
            Write (Zstd_Encoder.Header (E, Length));
            Zstd_XXH64.Reset (Hash);
         end;
      end if;
      Frames := Positive (Count);
      if Width = 1 then
         for Number in 1 .. Frames loop
            Fill (Jobs (1));
            Compress (1);
            Append (Jobs (1));
            exit when Status /= Ok;
         end loop;
      else
         Parallel;
      end if;
      if Status = Ok and then Options.Single_Frame then
         Write ([1, 0, 0]);
         if Options.Checksum then
            Put (Index, Zstd_XXH64.Digest (Hash));
            Write (To_Array (Index));
         end if;
      elsif Status = Ok and then Seekable then
         declare
            Header : Vectors.Vector;
         begin
            Put (Header, Table_Magic);
            Put (Header, U64 (Index.Length) + 9);
            Write (To_Array (Header));
            Put (Index, U64 (Frames));
            Index.Append (16#80#);
            Put (Index, Footer_Magic);
            Write (To_Array (Index));
         end;
      end if;
   exception
      when Storage_Error | Tasking_Error =>
         Status := Insufficient_Memory;
   end Encode_Frames;

   function Zstd_Compress
     (Input : Byte_Array;
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Frame_Size : Positive := 1_048_576;
      Seekable : Boolean := False;
      Options : Zstd_Options := (others => <>)) return Byte_Array
   is
      Output : Zstd_Output.Buffer (Natural'Last);
      Taken : Natural := 0;

      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Bytes'Length;
         Bytes := Input (Input'First + Taken .. Input'First + (Taken + Count - 1));
         Taken := Taken + Count;
      end Read;

      procedure Write (Bytes : Byte_Array) is
      begin
         Output.Append (Bytes);
      end Write;
   begin
      if not Seekable and then Workers = 1 then
         return Zstd_Encoder.Encode (Input, Status, Level, Dictionary, Options);
      end if;
      declare
         Local : Zstd_Options := Options;
         Cost : constant U64 := 6 * Zstd_Compress_Bound
           (Input'Length, Workers, Frame_Size, Seekable, Options.Single_Frame);
      begin
         if Cost > Local.Max_Memory_Bytes then
            Status := Insufficient_Memory;
            return [1 .. 0 => 0];
         end if;
         Local.Max_Memory_Bytes := Local.Max_Memory_Bytes - Cost;
         Encode_Frames (Input'Length, Read'Access, Write'Access, Status, Level, Dictionary,
                        Workers, Frame_Size, Seekable, Local);
      end;
      if Status /= Ok then
         return [1 .. 0 => 0];
      end if;
      return Output.Result;
   exception
      when Storage_Error | Constraint_Error =>
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
   end Zstd_Compress;

   type Span is record
      Start, Size, Position, Plain_Size, Check : U64;
   end record;
   package Spans is new Ada.Containers.Vectors (Natural, Span);
   package IO renames Ada.Streams.Stream_IO;
   --  Stream_IO handles require an explicit Close, including on exceptions
   --  and failed index verification. Share ownership rules with one-shot reads.
   type Input_Owner is new Ada.Finalization.Limited_Controlled with record
      File : IO.File_Type;
   end record;

   overriding procedure Finalize (Input : in out Input_Owner) is
   begin
      if IO.Is_Open (Input.File) then
         IO.Close (Input.File);
      end if;
   exception
      when IO.Device_Error | IO.Use_Error => null;
   end Finalize;

   type File_Index is new Zstd_Context with record
      Input : Input_Owner;
      Entries : Spans.Vector;
      Total : U64 := 0;
      Checked, Ready : Boolean := False;
   end record;

   procedure Free is new Ada.Unchecked_Deallocation (Zstd_Context'Class, Zstd_Context_Access);

   function Read_Range
     (Source_Size : U64;
      Fetch : not null access procedure (Position : U64; Data : out Byte_Array);
      Offset : U64; Length : Natural; Status : out Status_Code;
      Max_Window_Bytes : Positive; Dictionary : Byte_Array;
      Options : Zstd_Options; Cache : access File_Index := null) return Byte_Array
   is
      Budget : aliased Zstd_Options := Options;
      Opening : constant Boolean := Cache /= null and then not Cache.Ready;
      Need_Decoder : constant Boolean := Length > 0 or else (Options.Verify_Index and then
        (Cache = null or else Opening));
      Scratch : constant U64 := (if Need_Decoder then Zstd_Limits.Decoder (Max_Window_Bytes) else 0);
      function Get (Position : U64) return U64 is
         Bytes : Byte_Array (0 .. 3);
         Value : U64 := 0;
      begin
         Fetch (Position, Bytes);
         for I in reverse 0 .. 3 loop
            Value := Value * 256 + U64 (Bytes (I));
         end loop;
         return Value;
      end Get;

      Output : Zstd_Output.Buffer (Length);
      Frame_Count, Table_Size, Total, Packed : U64 := 0;
      Table_Start, Stride : U64;
      Flags : Byte;
      Empty : constant Byte_Array (1 .. 0) := [others => 0];

      --  Avoid forming Offset + Length before the request is validated.
      procedure Keep (Position : U64; Bytes : Byte_Array) is
         Skip : constant Natural :=
           (if Position >= Offset then 0 else Natural (U64'Min (Offset - Position, Bytes'Length)));
         Count : constant Natural := Natural'Min (Length - Output.Length, Bytes'Length - Skip);
      begin
         if Count > 0 then
            Output.Append (Bytes (Bytes'First + Skip .. Bytes'First + (Skip + Count - 1)));
         end if;
      end Keep;

      --  Validate the entire selected frame, retaining only requested bytes.
      procedure Extract (Start, Size, Plain_Size, Check : U64) is
         Taken, Seen : U64 := 0;
         Hash : Zstd_XXH64.State;

         procedure Read (Bytes : out Byte_Array; Count : out Natural) is
         begin
            Count := Natural (U64'Min (Bytes'Length, Size - Taken));
            if Count > 0 then
               Fetch (Start + Taken, Bytes (Bytes'First .. Bytes'First + Count - 1));
               Taken := Taken + U64 (Count);
            end if;
         end Read;

         procedure Collect (Bytes : Byte_Array; Continue : in out Boolean) is
            pragma Unreferenced (Continue);
         begin
            if Stride = 12 then
               Zstd_XXH64.Update (Hash, Bytes);
            end if;
            Keep (Total + Seen, Bytes);
            Seen := Seen + U64 (Bytes'Length);
         end Collect;
      begin
         Zstd_XXH64.Reset (Hash);
         declare
            Current : constant Zstd_Options := Budget;
         begin
            Zstd_Decoder.Decode_Stream
              (Read'Access, Collect'Access, Max_Window_Bytes, Status, Plain_Size, Dictionary, Current, Budget'Access);
            if Status = Ok and then Current.Max_Frames - Budget.Max_Frames /= 1 then
               Status := Invalid_Header;
            end if;
         end;
         if Status = Ok then
            if Seen /= Plain_Size then
               Status := Invalid_Header;
            elsif Stride = 12 and then (Zstd_XXH64.Digest (Hash) and 16#FFFF_FFFF#) /= Check then
               Status := Invalid_Checksum;
            end if;
         end if;
      end Extract;

      --  Stage bounded frames in the calling task. File position and the
      --  output vector are never shared by workers.
      Width : constant Positive :=
        (if not Need_Decoder or else Options.Max_CPU_Time > 0.0 or else Options.Max_Memory_Bytes /= U64'Last
         or else Options.Cancel /= null then 1 else Options.Stream_Workers);
      type Job is limited record
         Item : Span;
         Source, Plain : Heap_Bytes.Holder;
         Result : Status_Code;
      end record;
      Jobs : array (1 .. Width) of Job;
      Pending : Natural := 0;

      procedure Run (Slot : Positive) is
         J : Job renames Jobs (Slot);
         Bytes : constant Byte_Array := Zstd_Decoder.Decode
           (J.Source.Data.all, J.Result, J.Item.Plain_Size, Max_Window_Bytes, Dictionary, Options);
         Hash : Zstd_XXH64.State;
      begin
         if J.Result /= Ok then
            return;
         elsif Bytes'Length /= Natural (J.Item.Plain_Size) then
            J.Result := Invalid_Header;
            return;
         end if;
         if Stride = 12 then
            Zstd_XXH64.Reset (Hash);
            Zstd_XXH64.Update (Hash, Bytes);
            if (Zstd_XXH64.Digest (Hash) and 16#FFFF_FFFF#) /= J.Item.Check then
               J.Result := Invalid_Checksum;
               return;
            end if;
         end if;
         Heap_Bytes.Allocate (J.Plain, Bytes'Length);
         J.Plain.Data.all := Bytes;
      end Run;

      procedure Safe_Run (Slot : Positive) is
      begin
         Run (Slot);
      exception
         when Storage_Error => Jobs (Slot).Result := Insufficient_Memory;
         when others => Jobs (Slot).Result := Invalid_Block_Type;
      end Safe_Run;
      package Team is new Executors (Width, Safe_Run);

      procedure Drain is
      begin
         if Pending = 0 then
            return;
         end if;
         Team.Batch (Pending);
         for J of Jobs (1 .. Pending) loop
            Status := J.Result;
            if Status /= Ok then
               return;
            end if;
            Keep (J.Item.Position, J.Plain.Data.all);
         end loop;
         Pending := 0;
      end Drain;

      procedure Schedule (Item : Span) is
         Info : Zstd_Frame_Info;
      begin
         Status := Ok;
         if Width = 1 or else Item.Size > 1_048_576 or else Item.Plain_Size > 1_048_576 then
            Drain;
            if Status = Ok then
               Extract (Item.Start, Item.Size, Item.Plain_Size, Item.Check);
            end if;
            return;
         end if;
         Pending := Pending + 1;
         declare
            J : Job renames Jobs (Pending);
         begin
            J.Item := Item;
            Heap_Bytes.Allocate (J.Source, Natural (Item.Size));
            Fetch (Item.Start, J.Source.Data.all);
            Zstd_Decoder.Inspect (J.Source.Data.all, Info, Status, Options.Magicless);
            if Status /= Ok then
               return;
            elsif Info.Frame_Size /= Natural (Item.Size) then
               Status := Invalid_Header;
               return;
            elsif Budget.Max_Frames = 0 or else Budget.Max_Blocks < Info.Block_Count then
               Status := Cancelled;
               return;
            end if;
            Budget.Max_Frames := Budget.Max_Frames - 1;
            Budget.Max_Blocks := Budget.Max_Blocks - Info.Block_Count;
         end;
         if Pending = Width then
            Drain;
         end if;
      end Schedule;
   begin
      Status := Invalid_Header;
      if Options.Max_Memory_Bytes < Scratch + 6 * U64 (Length) then
         Status := Insufficient_Memory;
         return Empty;
      end if;
      if Cache /= null and then Cache.Ready then
         if Offset > Cache.Total or else U64 (Length) > Cache.Total - Offset then
            return Empty;
         end if;
         Stride := (if Cache.Checked then 12 else 8);
         declare
            Low : Natural := 0;
            High : Natural := Natural (Cache.Entries.Length);
         begin
            while Low < High loop
               declare
                  Mid : constant Natural := Low + (High - Low) / 2;
                  Item : constant Span := Cache.Entries.Element (Mid);
               begin
                  if Item.Position + Item.Plain_Size <= Offset then
                     Low := Mid + 1;
                  else
                     High := Mid;
                  end if;
               end;
            end loop;
            while Low < Natural (Cache.Entries.Length)
              and then Cache.Entries.Element (Low).Position < Offset + U64 (Length)
              and then Length > 0
            loop
               declare
                  Item : constant Span := Cache.Entries.Element (Low);
               begin
                  Total := Item.Position;
                  Schedule (Item);
                  if Status /= Ok then
                     return Empty;
                  end if;
                  Low := Low + 1;
               end;
            end loop;
         end;
         Status := Ok;
         Drain;
         if Status /= Ok then
            return Empty;
         end if;
         return Output.Result;
      end if;
      if Source_Size < 17 or else Get (Source_Size - 4) /= Footer_Magic then
         return Empty;
      end if;
      Flags := Byte (Get (Source_Size - 5) and 255);
      if (Flags and 16#7C#) /= 0 then
         return Empty;
      end if;
      Stride := (if Flags >= 128 then 12 else 8);
      Frame_Count := Get (Source_Size - 9);
      if Cache /= null then
         if Frame_Count > U64 (Options.Max_Frames) then
            Status := Cancelled;
            return Empty;
         elsif Frame_Count * 128 + Zstd_Limits.MiB + Scratch > Options.Max_Memory_Bytes then
            Status := Insufficient_Memory;
            return Empty;
         end if;
      end if;
      Table_Size := Frame_Count * Stride + 9;
      if Table_Size + 8 > Source_Size or else Table_Size > 16#FFFF_FFFF# then
         return Empty;
      end if;
      Table_Start := Source_Size - Table_Size - 8;
      if Get (Table_Start) /= Table_Magic or else Get (Table_Start + 4) /= Table_Size then
         return Empty;
      end if;
      for Number in 1 .. Natural (Frame_Count) loop
         if Options.Cancel /= null and then Options.Cancel.all then
            Status := Cancelled;
            return Empty;
         end if;
         declare
            Pos : constant U64 := Table_Start + 8 + U64 (Number - 1) * Stride;
            Size : constant U64 := Get (Pos);
            Plain_Size : constant U64 := Get (Pos + 4);
         begin
            if Size = 0 or else Packed + Size > Table_Start then
               Status := Invalid_Header;
               return Empty;
            end if;
            if Cache /= null and then Plain_Size > 0 then
               Cache.Entries.Append
                 (Span'(Packed, Size, Total, Plain_Size, (if Stride = 12 then Get (Pos + 8) else 0)));
            end if;
            if Options.Verify_Index or else
              (Length > 0 and then Plain_Size > 0 and then Offset < Total + Plain_Size
               and then (Total <= Offset or else Total - Offset < U64 (Length)))
            then
               Schedule ((Packed, Size, Total, Plain_Size, (if Stride = 12 then Get (Pos + 8) else 0)));
               if Status /= Ok then
                  return Empty;
               end if;
            end if;
            Packed := Packed + Size;
            Total := Total + Plain_Size;
         end;
      end loop;
      Status := Ok;
      Drain;
      if Status /= Ok then
         return Empty;
      end if;
      if Packed /= Table_Start or else Offset > Total or else Output.Length /= Length then
         Status := Invalid_Header;
         return Empty;
      end if;
      if Cache /= null then
         Cache.Total := Total;
         Cache.Checked := Stride = 12;
         Cache.Ready := True;
      end if;
      Status := Ok;
      return Output.Result;
   exception
      when Storage_Error | Tasking_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when Constraint_Error =>
         Status := Invalid_Header;
         return Empty;
   end Read_Range;

   function Zstd_Read_Range
     (Input : Byte_Array;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array
   is
      procedure Fetch (Position : U64; Data : out Byte_Array) is
         Start : constant Natural := Input'First + Natural (Position);
      begin
         Data := Input (Start .. Start + (Data'Length - 1));
      end Fetch;
   begin
      return Read_Range (Input'Length, Fetch'Access, Offset, Length, Status, Max_Window_Bytes, Dictionary, Options);
   end Zstd_Read_Range;

   function File_Range
     (File : IO.File_Type; Offset : U64; Length : Natural; Status : out Status_Code;
      Max_Window_Bytes : Positive; Dictionary : Byte_Array;
      Options : Zstd_Options; Cache : access File_Index := null) return Byte_Array
   is
      use Ada.Streams;
      Buffer : Stream_Element_Array (1 .. 32_768);

      procedure Fetch (Position : U64; Data : out Byte_Array) is
         Taken : Natural := 0;
         Last : Stream_Element_Offset;
      begin
         IO.Set_Index (File, IO.Positive_Count (Position + 1));
         while Taken < Data'Length loop
            IO.Read
              (File, Buffer (1 .. Stream_Element_Offset (Natural'Min (Buffer'Length, Data'Length - Taken))), Last);
            if Last = 0 then
               raise IO.End_Error;
            end if;
            for I in 1 .. Last loop
               Data (Data'First + Taken) := Byte (Buffer (I));
               Taken := Taken + 1;
            end loop;
         end loop;
      end Fetch;
   begin
      return Read_Range
        (U64 (IO.Size (File)), Fetch'Access, Offset, Length, Status, Max_Window_Bytes, Dictionary, Options, Cache);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
      when others =>
         Status := Input_File_Error;
         return [1 .. 0 => 0];
   end File_Range;

   function Zstd_Read_File_Range
     (Input_Path : String;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array
   is
      Input : Input_Owner;
   begin
      Native_Files.Open (Input.File, IO.In_File, Input_Path);
      return File_Range (Input.File, Offset, Length, Status, Max_Window_Bytes, Dictionary, Options);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
      when others =>
         Status := Input_File_Error;
         return [1 .. 0 => 0];
   end Zstd_Read_File_Range;

   procedure Zstd_Close_Index (Index : in out Zstd_Seek_Index) is
   begin
      Free (Index.Context);
   end Zstd_Close_Index;

   procedure Zstd_Open_Index
     (Index : in out Zstd_Seek_Index; Input_Path : String; Status : out Status_Code;
      Options : Zstd_Options := (others => <>))
   is
   begin
      Free (Index.Context);
      Index.Context := new File_Index;
      declare
         Map : File_Index renames File_Index (Index.Context.all);

      begin
         Native_Files.Open (Map.Input.File, IO.In_File, Input_Path);
         if File_Range (Map.Input.File, 0, 0, Status,
                        (if Options.Verify_Index then 8 * 1_024 * 1_024 else 1), [], Options, Map'Access)'Length /= 0
         then
            Status := Invalid_Header;
         end if;
      end;
      if Status /= Ok then
         Free (Index.Context);
      end if;
   exception
      when Storage_Error =>
         Free (Index.Context);
         Status := Insufficient_Memory;
      when others =>
         Free (Index.Context);
         Status := Input_File_Error;
   end Zstd_Open_Index;

   function Zstd_Read_Indexed
     (Index : in out Zstd_Seek_Index;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array
   is
   begin
      if Index.Context = null then
         Status := Input_File_Error;
         return [1 .. 0 => 0];
      end if;
      declare
         Map : File_Index renames File_Index (Index.Context.all);
      begin
         return File_Range (Map.Input.File, Offset, Length, Status, Max_Window_Bytes, Dictionary, Options, Map'Access);
      end;
   end Zstd_Read_Indexed;
end Zlib.Zstd_Frames;
