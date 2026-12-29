with Ada.Real_Time;
with Zlib.LZMA2_Framing;
separate (Zlib)
procedure XZ_Process
  (Session : in out XZ_Session; Input : Byte_Array;
   Write : not null access procedure (Data : Byte_Array); Action : XZ_Action;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Failure : access Status_Code := null)
is
   subtype U64 is Interfaces.Unsigned_64;
   use type Heap_Bytes.Byte_Array_Access;

   Failed : exception;
   procedure Fail (Reason : Status_Code; Message : String) with No_Return;
   procedure Fail (Reason : Status_Code; Message : String) is
   begin
      if Failure = null then
         raise Zlib_Error with Message;
      end if;
      Failure.all := Reason;
      raise Failed;
   end Fail;

   procedure Process (S : in out XZ_Session_Data) is
      Offset : Natural := 0;
      Status : Status_Code;
      Stats : XZ_Statistics renames Session.Stats;
      function Capacity (H : Heap_Bytes.Holder) return U64 is
        (if H.Data = null then 0 else U64 (H.Data'Length));

      procedure Grow (Item : in out Heap_Bytes.Holder; Used, N : Natural) is
         Old : Heap_Bytes.Holder;
         Capacity : constant Natural := (if Item.Data = null then 0 else Item.Data'Length);
      begin
         if N > Capacity then
            Old.Data := Item.Data;
            Item.Data := null;
            Heap_Bytes.Allocate (Item, Natural'Max (N, Capacity + Natural'Min (Capacity, Natural'Last - Capacity)));
            if Used /= 0 then
               Item.Data (1 .. Used) := Old.Data (1 .. Used);
            end if;
         end if;
      end Grow;

      procedure Publish (Data : Byte_Array) is
      begin
         if U64 (Data'Length) > S.Remaining then
            Fail (Insufficient_Memory, "XZ output limit");
         end if;
         S.Remaining := S.Remaining - U64 (Data'Length);
         if Data'Length /= 0 then
            Write (Data);
            S.Output_Total := S.Output_Total + U64 (Data'Length);
         end if;
      end Publish;

      procedure Poll is
      begin
         Stats.Input_Bytes := S.Input_Total;
         Stats.Output_Bytes := S.Output_Total;
         Stats.Peak_Buffer_Bytes := U64'Max (Stats.Peak_Buffer_Bytes,
                                               S.Buffered + Capacity (S.Buffer) + Capacity (S.History));
         if Progress /= null and then not Progress (S.Input_Total, S.Output_Total) then
            Fail (Cancelled, "XZ cancelled");
         end if;
      end Poll;

      procedure Record_Block (Packed, Plain : U64) is
         Count : U64 := S.Blocks + 1;
         Bytes : U64 := 2;
      begin
         S.Blocks := Count;
         Append_VLI (S.Records, Packed);
         Append_VLI (S.Records, Plain);
         while Count >= 128 loop
            Count := Count / 128;
            Bytes := Bytes + 1;
         end loop;
         if (Bytes + S.Spilled + U64 (S.Records.Length) + 3) / 4 * 4 + 4 > U64 (S.Max_Index) then
            raise Zlib_Error with "XZ index limit";
         end if;
         if S.Spill_Threshold /= 0 and then Natural (S.Records.Length) >= S.Spill_Threshold then
            declare
               Data : constant Byte_Array := To_Byte_Array (S.Records);
               View : Stream_Element_Array (1 .. Data'Length) with Import, Address => Data'Address;
            begin
               if not SIO.Is_Open (S.Spool.File) then
                  SIO.Create (S.Spool.File, SIO.Out_File);
               end if;
               SIO.Write (S.Spool.File, View);
               S.Spilled := S.Spilled + U64 (Data'Length);
               Stats.Spilled_Bytes := Stats.Spilled_Bytes + U64 (Data'Length);
               S.Records.Clear;
            end;
         end if;
      end Record_Block;

      procedure Finish_Spilled is
         Prefix, Trailer, Footer : Byte_Vectors.Vector;
         CRC : CryptoLib.Checksums.CRC32_State;
         Length : Interfaces.Unsigned_64 := 0;
         procedure Send (Data : Byte_Array) is
         begin
            if S.Encoding then
               Publish (Data);
            else
               declare
                  View : Stream_Element_Array (1 .. Data'Length) with Import, Address => Data'Address;
               begin
                  SIO.Write (S.Comparison.File, View);
                  S.Compare_Left := S.Compare_Left + U64 (Data'Length);
               end;
            end if;
         end Send;
         procedure Emit (Data : Byte_Array) is
         begin
            for B of Data loop
               CryptoLib.Checksums.CRC32_Update (CRC, Stream_Element (B));
            end loop;
            Length := Length + Interfaces.Unsigned_64 (Data'Length);
            if Data'Length /= 0 then
               Send (Data);
            end if;
         end Emit;
      begin
         if S.Blocks = 0 then
            return;
         end if;
         Prefix.Append (0);
         Append_VLI (Prefix, S.Blocks);
         CryptoLib.Checksums.CRC32_Reset (CRC);
         Emit (To_Byte_Array (Prefix));
         if S.Spilled > 0 then
            declare
               Buffer : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 16_384);
               View : Stream_Element_Array (1 .. 16_384) with Import, Address => Buffer.Data.all'Address;
               Last : Stream_Element_Offset;
            begin
               SIO.Reset (S.Spool.File, SIO.In_File);
               while S.Spilled > 0 loop
                  Poll;
                  SIO.Read (S.Spool.File, View, Last);
                  if Last = 0 or else Interfaces.Unsigned_64 (Last) > S.Spilled then
                     raise Zlib_Error with "XZ spool error";
                  end if;
                  S.Spilled := S.Spilled - Interfaces.Unsigned_64 (Last);
                  Emit (Buffer.Data (1 .. Natural (Last)));
               end loop;
               SIO.Close (S.Spool.File);
            exception
               when SIO.Use_Error | SIO.Device_Error | SIO.End_Error | SIO.Name_Error =>
                  raise Zlib_Error with "XZ spool error";
            end;
         end if;
         Emit (To_Byte_Array (S.Records));
         while Length mod 4 /= 0 loop
            Emit ([0]);
         end loop;
         Append_U32_LE (Trailer, CryptoLib.Checksums.CRC32_Value (CRC));
         Append_U32_LE (Footer, Interfaces.Unsigned_32 (Length / 4));
         Footer.Append (0);
         Footer.Append (S.Id);
         Append_U32_LE (Trailer, Compute_CRC32 (To_Byte_Array (Footer)));
         Append_Bytes (Trailer, To_Byte_Array (Footer));
         Trailer.Append (16#59#);
         Trailer.Append (16#5A#);
         Send (To_Byte_Array (Trailer));
      end Finish_Spilled;

      procedure Pad_Stream is
         Zeros : constant Byte_Array (1 .. 1_024) := [others => 0];
         Left : Natural := S.Padding_Bytes;
      begin
         while Left > 0 loop
            Publish (Zeros (1 .. Natural'Min (Left, Zeros'Length)));
            Left := Left - Natural'Min (Left, Zeros'Length);
            Poll;
         end loop;
      end Pad_Stream;

      procedure Publish_Image (Image : Byte_Array; Length : Natural; Work : XZ_Workspace) is
      begin
         if S.Raw then
            Publish (Image (Image'First .. Image'Last - 1));
         elsif S.Single then
            declare
               Footer : constant Natural := Image'Last - 11;
               Index : constant Natural := Footer - 4 * (Natural (U32_LE_At (Image, Footer + 4)) + 1);
               Cursor : Natural := Index + 2;
               Unpadded : U64;
            begin
               if not Read_VLI (Image, Cursor, Footer - 5, Unpadded) then
                  raise Zlib_Error with "missing XZ block size";
               end if;
               Record_Block (Unpadded, U64 (Length));
               S.Id := Image (Image'First + 7);
               Publish (Image (Image'First + (if S.Sent then 12 else 0) .. Index - 1));
            end;
         else
            Publish (Image);
            Pad_Stream;
         end if;
         S.Sent := True;
         Stats.Blocks := Stats.Blocks + 1;
         if S.Observe /= null then
            S.Observe (Stats.Blocks, Work.Stats);
         end if;
      end Publish_Image;

      --  Adjust the next sample target using actual batch throughput. Keep
      --  callback and sampling time outside the measurement.
      procedure Feedback (Start : Ada.Real_Time.Time; Bytes : U64) is
         use Ada.Real_Time;
         Seconds : constant Duration := To_Duration (Clock - Start);
         Ratio : Long_Float;
      begin
         if Bytes > 0 and then Seconds > 0.0 then
            Ratio := Long_Float (S.Target_Rate) * Long_Float (Seconds) / Long_Float (Bytes);
            if S.Adaptive_Workers then
               if Ratio > 1.05 and then S.Active_Width < S.Workers then
                  S.Active_Width := S.Active_Width + 1;
               elsif Ratio < 0.6 and then S.Active_Width > 1 then
                  S.Active_Width := S.Active_Width - 1;
               end if;
            end if;
            S.Rate_Scale := Long_Float'Max (0.25, Long_Float'Min (4.0, (S.Rate_Scale + Ratio) / 2.0));
         end if;
      end Feedback;

      procedure Encode is
         Start : Ada.Real_Time.Time;
         Data : Byte_Array renames S.Buffer.Data (1 .. S.Used);
      begin
         if S.Target_Rate > 0 then
            Start := Ada.Real_Time.Clock;
         end if;
         if S.Raw and then (S.Seeded or else S.Policy /= Reset_Dictionary) and then S.Used > 0 then
            declare
               Bytes : Byte_Vectors.Vector;
               Total : constant Natural := S.Prefix + S.Used;
               procedure Emit (Part : Byte_Array) is
               begin
                  if Bytes.Is_Empty and then Part (Part'First) >= 16#C0# then
                     S.Props_Sent := True;
                  end if;
                  Append_Bytes (Bytes, Part);
               end Emit;
            begin
               Grow (S.History, S.Prefix, Total);
               S.History.Data (S.Prefix + 1 .. Total) := Data;
               XZ_Pack (S.History.Data (1 .. Total), S.Work, S.Settings, S.Tuning, Emit'Access,
                        Prefix => S.Prefix, Reset_Properties => S.Policy /= Reset_Models or else not S.Props_Sent);
               Publish_Image (To_Byte_Array (Bytes), S.Used, S.Work);
               S.Seeded := False;
               --  Rebase by a multiple of all supported position contexts.
               if Total > S.Window then
                  S.Prefix := Total - (Total - S.Window) / 16 * 16;
                  S.History.Data (1 .. S.Prefix) := S.History.Data (Total - S.Prefix + 1 .. Total);
               else
                  S.Prefix := Total;
               end if;
            end;
         else
            declare
               Image : constant Byte_Array :=
                 (if S.Raw then LZMA2_Raw_Compress (Data, Status, S.Settings, S.Tuning)
                  else XZ_LZMA2 (Data, S.Work, Status, S.Settings, S.Filters (1 .. S.Count),
                                 S.Check, S.Tuning, S.Store_Sizes, Profile => S.Profile));
            begin
               if Status /= Ok then
                  Fail (Status, Status'Image);
               end if;
               if S.Target_Rate > 0 then
                  Feedback (Start, U64 (S.Used));
               end if;
               Publish_Image (Image, S.Used, S.Work);
            end;
         end if;
         S.Used := 0;
         S.Need := (if S.Profile.Adaptive_Blocks then Positive'Min (8_192, S.Bound) else S.Bound);
      end Encode;

      procedure Drain is
         Start : Ada.Real_Time.Time;
         Batch : U64 := 0;
         procedure Run (Slot : Positive; Local : out Status_Code) is
            J : XZ_Queued_Block renames S.Queue (Slot);
            B : Byte_Array renames J.Data.Data (1 .. J.Prefix + J.Length);
            procedure Unpack (Ctx : in out LZMA2_Decoder.Context) is
               Info : constant LZMA2_Framing.Control_Info := LZMA2_Framing.Decode_Control (B (1), True);
               Used : Natural := 0;
            begin
               Heap_Bytes.Allocate (J.Result, J.Scan.Plain);
               LZMA2_Decoder.Decode_Chunk
                 (Ctx, Info, B ((if B (1) = 1 then 4 else 6) .. B'Last),
                  J.Result.Data.all, Used, J.Scan.Plain, S.Window, Local);
            end Unpack;
         begin
            if S.Raw and then not S.Encoding then
               if Slot = S.Filled then
                  Unpack (S.Decoder);
               else
                  declare
                     package Contexts is new Heap_Objects (LZMA2_Decoder.Context);
                     Temp : Contexts.Holder;
                  begin
                     Unpack (Temp.Data.all);
                  end;
               end if;
            elsif J.Prefix > 0 then
               declare
                  Bytes : Byte_Vectors.Vector;
                  procedure Emit (Part : Byte_Array) is
                  begin
                     Append_Bytes (Bytes, Part);
                  end Emit;
               begin
                  XZ_Pack (B, J.Work, J.Settings, J.Tuning, Emit'Access, Prefix => J.Prefix);
                  Heap_Bytes.Allocate (J.Result, Natural (Bytes.Length));
                  J.Result.Data.all := To_Byte_Array (Bytes);
                  Local := Ok;
               end;
            elsif S.Encoding then
               declare
                  Image : constant Byte_Array :=
                    (if S.Raw then LZMA2_Raw_Compress (B, Local, J.Settings, J.Tuning)
                     else XZ_LZMA2 (B, J.Work, Local, J.Settings, J.Filters (1 .. J.Count), S.Check,
                                    J.Tuning, S.Store_Sizes, Profile => J.Profile));
               begin
                  if Local = Ok then
                     Heap_Bytes.Allocate (J.Result, Image'Length);
                     J.Result.Data.all := Image;
                  end if;
               end;
            else
               XZ_Verify (B, S.Id, J.Scan, J.Result, Local);
            end if;
         end Run;
      begin
         if S.Filled = 0 then
            return;
         end if;
         Poll;
         if S.Target_Rate > 0 then
            for I in 1 .. S.Filled loop
               Batch := Batch + U64 (S.Queue (I).Length);
            end loop;
            Start := Ada.Real_Time.Clock;
         end if;
         XZ_Execute (S.Pool, S.Filled, Run'Unrestricted_Access, Status);
         if S.Target_Rate > 0 and then Status = Ok then
            Feedback (Start, Batch);
         end if;
         if Status /= Ok then
            Fail (Status, Status'Image);
         end if;
         if S.Filled > 1 then
            Stats.Parallel_Batches := Stats.Parallel_Batches + 1;
         end if;
         for I in 1 .. S.Filled loop
            declare
               J : XZ_Queued_Block renames S.Queue (I);
            begin
               if S.Encoding then
                  --  The preceding worker may have stored its entire block.
                  --  Decide whether properties can be reused in publication order.
                  if S.Raw and then S.Policy = Reset_Models and then J.Result.Data (1) >= 192 then
                     if J.Prefix > 0 and then S.Props_Sent then
                        J.Result.Data (2 .. 6) := J.Result.Data (1 .. 5);
                        J.Result.Data (2) := J.Result.Data (2) - 32;
                        Publish_Image (J.Result.Data (2 .. J.Result.Data'Last), J.Length, J.Work);
                     else
                        S.Props_Sent := True;
                        Publish_Image (J.Result.Data.all, J.Length, J.Work);
                     end if;
                  else
                     Publish_Image (J.Result.Data.all, J.Length, J.Work);
                  end if;
               else
                  if not S.Raw then
                     Record_Block (U64 (J.Scan.Unpadded), U64 (J.Scan.Plain));
                  elsif I = S.Filled then
                     Heap_Bytes.Finalize (S.History);
                     S.History.Data := J.Result.Data;
                     J.Result.Data := null;
                     S.Plain := J.Scan.Plain;
                  end if;
                  Stats.Blocks := Stats.Blocks + 1;
                  Stats.Decoded_Blocks := Stats.Decoded_Blocks + 1;
                  if S.Raw and then I = S.Filled then
                     Publish (S.History.Data.all);
                  else
                     Publish (J.Result.Data.all);
                  end if;
               end if;
               Heap_Bytes.Finalize (J.Data);
               Heap_Bytes.Finalize (J.Result);
               Poll;
            end;
         end loop;
         S.Filled := 0;
         S.Queued := 0;
         S.Buffered := 0;
      end Drain;

      procedure Enqueue is
         Item : XZ_Queued_Block renames S.Queue (S.Filled + 1);
      begin
         Item.Length := S.Used;
         Item.Scan := S.Scan;
         Item.Count := S.Count;
         Item.Filters (1 .. S.Count) := S.Filters (1 .. S.Count);
         Item.Tuning := S.Tuning;
         Item.Settings := S.Settings;
         Item.Profile := S.Profile;
         Item.Prefix := 0;
         if S.Raw and then S.Encoding and then S.Used > 0 and then
           (S.Seeded or else S.Policy /= Reset_Dictionary)
         then
            declare
               Total : constant Natural := S.Prefix + S.Used;
            begin
               Item.Prefix := S.Prefix;
               Heap_Bytes.Allocate (Item.Data, Total);
               if S.Prefix > 0 then
                  Item.Data.Data (1 .. S.Prefix) := S.History.Data (1 .. S.Prefix);
               end if;
               Item.Data.Data (S.Prefix + 1 .. Total) := S.Buffer.Data (1 .. S.Used);
               S.Prefix := (if Total <= S.Window then Total else Total - (Total - S.Window) / 16 * 16);
               Grow (S.History, 0, S.Prefix);
               S.History.Data (1 .. S.Prefix) := Item.Data.Data (Total - S.Prefix + 1 .. Total);
               S.Seeded := False;
            end;
         else
            Item.Data.Data := S.Buffer.Data;
            S.Buffer.Data := null;
         end if;
         S.Buffered := S.Buffered + Capacity (Item.Data);
         S.Queued := S.Queued + U64 (S.Scan.Plain);
         S.Scan := (others => 0);
         S.Used := 0;
         S.Filled := S.Filled + 1;
         if S.Encoding then
            S.Need := (if S.Profile.Adaptive_Blocks then Positive'Min (8_192, S.Bound) else S.Bound);
         else
            S.Need := 1;
            S.Phase := Block_Start;
         end if;
         if S.Filled = S.Active_Width then
            Drain;
         end if;
      end Enqueue;

      procedure Pack_Ready is
      begin
         if S.Target_Rate > 0 and then S.Used > 0 then
            if S.Trials mod U64 (S.Trial_Interval) = 0 then
               declare
                  Chain : XZ_Block_Metadata;
                  Rate : U64;
                  Target : constant Long_Float :=
                    S.Rate_Scale * Long_Float (S.Target_Rate) / Long_Float (S.Active_Width);
                  Goal : constant U64 := (if Target >= Long_Float (U64'Last) then U64'Last
                                          else U64'Max (1, U64 (Target)));
               begin
                  Poll;
                  XZ_Optimize (S.Buffer.Data (1 .. S.Used), Goal, S.Trial_Budget,
                               S.Settings, S.Tuning, Chain, Rate, Status, S.Exhaustive);
                  if Status /= Ok then
                     Fail (Status, "XZ trial budget");
                  end if;
                  S.Profile := (Adaptive_Blocks => S.Profile.Adaptive_Blocks, others => <>);
                  S.Count := Chain.Filter_Count;
                  S.Filters (1 .. S.Count) := Chain.Filters (1 .. S.Count);
                  Poll;
               end;
            end if;
            S.Trials := S.Trials + 1;
         end if;
         if S.Workers = 1 then
            Encode;
         else
            Enqueue;
         end if;
      end Pack_Ready;

      procedure Begin_Trailer is
         Index : Byte_Vectors.Vector;
      begin
         if S.Spilled > 0 then
            SIO.Create (S.Comparison.File, SIO.Out_File);
            Finish_Spilled;
            S.Records.Clear;
            SIO.Reset (S.Comparison.File, SIO.In_File);
            S.Need := Natural (U64'Min (S.Compare_Left, 4_096));
            S.Phase := Trailer;
            return;
         end if;
         Index.Append (0);
         Append_VLI (Index, S.Blocks);
         Index.Append (S.Records);
         S.Records.Clear;
         Append_XZ_Footer (S.Expected, Index, S.Id);
         S.Need := Natural (S.Expected.Length);
         if S.Need - 12 > S.Max_Index then
            raise Zlib_Error with "XZ index limit";
         end if;
         S.Phase := Trailer;
      end Begin_Trailer;

      procedure Finish_Block (Bytes : Byte_Array) is
         Pad : constant Natural := Natural ((4 - S.Packed mod 4) mod 4);
         Data : Byte_Array renames S.History.Data (1 .. S.Plain);
         Valid : Boolean;
      begin
         if (S.Declared_Plain /= U64'Last and then S.Declared_Plain /= U64 (S.Plain))
           or else (S.Declared_Packed /= U64'Last and then S.Declared_Packed /= S.Packed)
           or else (for some J in 1 .. Pad => Bytes (J) /= 0)
         then
            raise Zlib_Error with "invalid XZ block size or padding";
         end if;
         XZ_Convert (Data, S.Info.Filters (1 .. S.Info.Filter_Count), False);
         Valid := (case S.Id is
                      when 0 => True,
                      when 1 => Compute_XZ_CRC32 (Data) = U32_LE_At (Bytes, Pad + 1),
                      when 4 => Compute_XZ_CRC64 (Data) = U64_LE_At (Bytes, Pad + 1),
                      when 10 => XZ_Digest (Data) = Bytes (Pad + 1 .. Bytes'Last),
                      when others => False);
         if not Valid then
            raise Zlib_Error with "invalid XZ block check";
         end if;
         Record_Block (S.Packed + U64 (S.Header_Bytes + Check_Bytes (S.Id)), U64 (S.Plain));
         Stats.Blocks := Stats.Blocks + 1;
         Stats.Decoded_Blocks := Stats.Decoded_Blocks + 1;
         Publish (Data);
         S.Phase := Block_Start;
         S.Need := 1;
      end Finish_Block;

      procedure Decode_Chunk (B : Byte_Array) is
         use Zlib.LZMA2_Framing;
         First : constant Boolean := S.Packed = 0 and then not S.Seeded;
         Info : constant Control_Info := Decode_Control (B (1), First);
         Header, Plain, Size : Natural;
      begin
         if Info.Kind = End_Marker then
            S.Used := 0;
            if S.Raw then
               Drain;
               S.Phase := Raw_End;
            else
               S.Packed := S.Packed + 1;
               Size := Natural ((4 - S.Packed mod 4) mod 4) + Check_Bytes (S.Id);
               if Size = 0 then
                  Finish_Block ([]);
               else
                  S.Phase := Block_Check;
                  S.Need := Size;
               end if;
            end if;
            return;
         elsif Info.Kind = Invalid or else (First and then not Info.Reset_Dict) then
            Fail (Invalid_Header, "invalid LZMA2 control");
         end if;
         Header := (if Info.Kind = Uncompressed then 3 else 5);
         if B'Length < Header then
            S.Need := Header;
            return;
         end if;
         if Info.Kind = Uncompressed then
            Plain := Uncompressed_Size (B (2), B (3));
            Size := Plain;
         else
            Plain := Compressed_Unpacked_Size (B (1), B (2), B (3));
            Size := Packed_Size (B (4), B (5)) + Boolean'Pos (Info.Need_Props);
         end if;
         if U64 (Plain) > S.Remaining - S.Queued or else
           (not S.Raw and then (Plain > S.Bound - S.Plain or else U64 (S.Plain + Plain) > S.Remaining))
         then
            Fail (Insufficient_Memory, "XZ decoded size limit");
         end if;
         if B'Length < Header + Size then
            S.Need := Header + Size;
            return;
         end if;
         if S.Raw and then S.Workers > 1 then
            if Info.Reset_Dict then
               S.Scan.Plain := Plain;
               S.Packed := S.Packed + U64 (B'Length);
               Enqueue;
               S.Phase := Payload;
               return;
            end if;
            Drain;
         end if;
         --  Raw input has no block limit. Retain the dictionary plus an
         --  aligned tail so position contexts survive history compaction.
         if S.Raw then
            if Info.Reset_Dict then
               S.Plain := 0;
            elsif S.Plain > S.Window + 65_536 then
               declare
                  Drop : constant Natural := (S.Plain - S.Window) / 16 * 16;
               begin
                  S.History.Data (1 .. S.Plain - Drop) := S.History.Data (Drop + 1 .. S.Plain);
                  S.Plain := S.Plain - Drop;
               end;
            end if;
         end if;
         Grow (S.History, S.Plain, S.Plain + Plain);
         LZMA2_Decoder.Decode_Chunk (S.Decoder, Info, B (Header + 1 .. B'Last), S.History.Data.all,
                                     S.Plain, Plain, S.Window, Status);
         if Status /= Ok then
            Fail (Status, Status'Image);
         end if;
         S.Packed := S.Packed + U64 (B'Length);
         if S.Raw then
            Publish (S.History.Data (S.Plain - Plain + 1 .. S.Plain));
         end if;
         S.Used := 0;
         S.Need := 1;
      end Decode_Chunk;

      procedure Decode is
         B : Byte_Array renames S.Buffer.Data (1 .. S.Used);

      begin
         case S.Phase is
            when Signature =>
               if B (1 .. 6) /= XZ_Magic or else B (7) /= 0 or else B (8) not in 0 | 1 | 4 | 10
                 or else Compute_XZ_CRC32 (B (7 .. 8)) /= U32_LE_At (B, 9)
               then
                  raise Zlib_Error with "invalid XZ stream header";
               end if;
               S.Id := B (8);
               S.Blocks := 0;
               S.Phase := Block_Start;
               S.Need := 1;
            when Block_Start =>
               if B (1) = 0 then
                  Drain;
                  Begin_Trailer;
               else
                  S.Phase := Block_Header;
                  S.Need := (Natural (B (1)) + 1) * 4;
               end if;
               return;
            when Block_Header =>
               S.Header_Bytes := B'Length;
               if Compute_XZ_CRC32 (B (1 .. B'Last - 4)) /= U32_LE_At (B, B'Last - 3) then
                  raise Zlib_Error with "invalid XZ block header";
               end if;
               Parse_XZ_Header (B (1 .. B'Last - 4), S.Info, S.Declared_Packed, S.Declared_Plain, Status);
               if Status /= Ok or else (S.Declared_Plain /= U64'Last and then
                 S.Declared_Plain > U64'Min (S.Remaining, U64 (S.Bound)))
               then
                  raise Zlib_Error with "unsupported or oversized XZ block";
               end if;
               if S.Info.Dictionary_Bytes > S.Dictionary_Limit then
                  raise Zlib_Error with "XZ dictionary limit";
               end if;
               if S.Workers > 1 then
                  S.Phase := Packed_Block;
                  S.Need := S.Used + 1;
                  return;
               end if;
               S.Window := Natural (U64'Min (S.Info.Dictionary_Bytes, U64 (Natural'Last)));
               S.Packed := 0;
               S.Plain := 0;
               Grow (S.History, 0, 1);
               LZMA2_Decoder.Initialize (S.Decoder);
               S.Phase := Payload;
               S.Need := 1;
            when Packed_Block =>
               declare
                  More : Natural;
               begin
                  XZ_Measure (B, S.Id, Natural (U64'Min (S.Remaining - S.Queued, U64 (S.Bound))),
                              S.Scan, More, Status);
                  if More > 2 * S.Bound + 65_536 then
                     raise Zlib_Error with "XZ worker staging limit";
                  elsif More > 0 then
                     S.Need := More;
                  elsif Status = Ok then
                     Enqueue;
                  else
                     Fail (Status, Status'Image);
                  end if;
                  return;
               end;
            when Payload =>
               Decode_Chunk (B);
               return;
            when Block_Check =>
               Finish_Block (B);
            when Raw_End =>
               Fail (Invalid_Header, "trailing raw LZMA2 data");
            when Trailer =>
               if S.Compare_Left > 0 then
                  declare
                     View : Stream_Element_Array (1 .. 4_096);
                     Last : Stream_Element_Offset;
                     Expected : Byte_Array (1 .. B'Length) with Import, Address => View'Address;
                  begin
                     SIO.Read (S.Comparison.File, View (1 .. B'Length), Last);
                     if Last /= B'Length or else Expected /= B then
                        raise Zlib_Error with "invalid XZ index or footer";
                     end if;
                  end;
                  S.Compare_Left := S.Compare_Left - U64 (B'Length);
                  if S.Compare_Left > 0 then
                     S.Used := 0;
                     S.Need := Natural (U64'Min (S.Compare_Left, 4_096));
                     return;
                  end if;
                  SIO.Close (S.Comparison.File);
               else
                  for J in B'Range loop
                     if S.Expected.Element (J - 1) /= B (J) then
                        raise Zlib_Error with "invalid XZ index or footer";
                     end if;
                  end loop;
                  S.Expected.Clear;
               end if;
               S.Sent := True;
               S.Phase := Padding;
               S.Need := 4;
            when Padding =>
               if B /= [0, 0, 0, 0] then
                  S.Phase := Signature;
                  S.Need := 12;
                  return;
               end if;
         end case;
         S.Used := 0;
      end Decode;
   begin
      Poll;
      while Offset < Input'Length loop
         S.Boundary := False;
         declare
            N : constant Positive := Positive'Min (Input'Length - Offset, S.Need - S.Used);
            First : constant Natural := Input'First + Offset;
         begin
            Grow (S.Buffer, S.Used, S.Used + N);
            S.Buffer.Data (S.Used + 1 .. S.Used + N) := Input (First .. First + (N - 1));
            Offset := Offset + N;
            S.Input_Total := S.Input_Total + U64 (N);
            S.Used := S.Used + N;
         end;
         if S.Used = S.Need then
            if S.Encoding then
               if S.Profile.Adaptive_Blocks then
                  S.Need := XZ_Select_Block (S.Buffer.Data (1 .. S.Used), S.Bound);
               end if;
               if S.Need = S.Used then
                  Pack_Ready;
               end if;
            else
               Decode;
            end if;
         end if;
         Poll;
      end loop;
      if not S.Encoding and then Action /= Update_Data then
         Drain;
      end if;
      if S.Encoding and then Action /= Update_Data then
         if S.Boundary and then Action = Finish_Data then
            return;
         end if;
         if S.Used /= 0 or else (Action /= Flush_Data and then not S.Sent and then S.Filled = 0) then
            Grow (S.Buffer, S.Used, 1);
            Pack_Ready;
         end if;
         Drain;
         if Action /= Flush_Data then
            if S.Raw then
               Publish ([0]);
            elsif S.Spilled > 0 then
               Finish_Spilled;
            elsif S.Single then
               Begin_Trailer;
               Publish (To_Byte_Array (S.Expected));
            end if;
            if S.Single then
               Pad_Stream;
            end if;
            if Action = Boundary_Data then
               S.Boundary := True;
               S.Sent := False;
               S.Expected.Clear;
               S.Records.Clear;
               S.Blocks := 0;
               S.Need := (if S.Profile.Adaptive_Blocks then Positive'Min (8_192, S.Bound) else S.Bound);
            end if;
         end if;
         Poll;
      elsif Action = Finish_Data and then S.Raw then
         if S.Phase /= Raw_End or else S.Used /= 0 then
            Fail (Unexpected_End_Of_Input, "truncated raw LZMA2");
         end if;
      elsif Action = Finish_Data and then (not S.Sent or else S.Phase /= Padding or else S.Used /= 0) then
         raise Zlib_Error with "truncated XZ input";
      end if;
   end Process;
begin
   if Session.Data = null or else Session.Data.Busy then
      raise Status_Error;
   end if;
   Session.Data.Busy := True;
   begin
      Process (Session.Data.all);
   exception
      when Failed =>
         Free_Session (Session.Data);
         return;
      when others =>
         Free_Session (Session.Data);
         raise;
   end;
   Session.Data.Busy := False;
   if Action = Finish_Data then
      XZ_Close (Session);
   end if;
end XZ_Process;
