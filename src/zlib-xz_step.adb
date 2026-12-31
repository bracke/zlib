with System.Storage_Elements;
with Zlib.LZMA2_Framing;
separate (Zlib)
procedure XZ_Step
     (State : in out XZ_Filter_State; Input : Byte_Array; Output, Arena : in out Byte_Array;
      Consumed, Written : out Natural; Result : out XZ_Step_State; Status : out Status_Code;
      Finish : Boolean := False; End_Stream : Boolean := False; Preset : Byte_Array := [])
is
   subtype U64 is Interfaces.Unsigned_64;
   S : XZ_Filter_State renames State;
   Encoding : constant Boolean := S.Phase = Compressing;
   Limit, Bad, Check_Failed, Failed : exception;

   procedure Process is
      A : Byte_Array (1 .. Arena'Length) with Import, Address => Arena'Address;
      use System.Storage_Elements;
      N : constant Positive := (if Encoding then S.Block_Size + S.Seed_Length else 65_542);
      Last : constant Positive := N +
        (if Encoding then Natural (XZ_Compress_Bound (S.Block_Size))
         elsif S.Raw or else S.Early then 2 ** S.Settings.Dictionary_Log + 2 ** 21 + 16 else S.Block_Size);
      Converted : constant Natural := (if S.Early then Chunk_Space else 0);
      Shift : constant Natural := (if Encoding then S.Seed_Length else 0);
      Data : Byte_Array renames A (1 .. N);
      Plain : Byte_Array (1 .. Last - N + Converted) with Import, Address => A (N + 1)'Address;
      Records : Byte_Array (1 .. S.Index_Size + 32) with Import, Address => A (Last + Converted + 1)'Address;
      Work : Byte_Array renames A (Last + Converted + Records'Length + 1 .. A'Last);

      Base : constant System.Address :=
        Work'Address + Storage_Offset ((-To_Integer (Work'Address)) mod 16);
      Decoder : LZMA2_Decoder.Context with Import, Address => Base;

      procedure Put (B : Byte) is
      begin
         if S.Records = Records'Length then
            raise Limit;
         end if;
         S.Records := S.Records + 1;
         Records (S.Records) := B;
      end Put;

      procedure Field (Value : Natural) is
         V : Natural := Value;
      begin
         loop
            Put (Byte (V mod 128 + (if V >= 128 then 128 else 0)));
            V := V / 128;
            exit when V = 0;
         end loop;
      end Field;

      procedure Word (V : Interfaces.Unsigned_32) is
      begin
         for J in 0 .. 3 loop
            Put (Byte (Interfaces.Shift_Right (V, 8 * J) and 255));
         end loop;
      end Word;

      procedure Trailer is
         Tail : constant Natural := S.Records - 6;
         Back : Natural;
      begin
         S.Records := 0;
         Put (0);
         Field (S.Count);
         Records (S.Records + 1 .. S.Records + Tail) := Records (7 .. 6 + Tail);
         S.Records := S.Records + Tail;
         while S.Records mod 4 /= 0 loop
            Put (0);
         end loop;
         if S.Records + 4 > S.Index_Size then
            raise Limit;
         end if;
         Back := S.Records / 4;
         Word (Compute_XZ_CRC32 (Records (1 .. S.Records)));
         S.Records := S.Records + 4;
         Word (Interfaces.Unsigned_32 (Back));
         Put (0);
         Put (S.Id);
         declare
            E : constant Natural := S.Records;
         begin
            S.Records := E - 10;
            Word (Compute_XZ_CRC32 (Records (E - 5 .. E)));
            S.Records := E;
         end;
         Put (89);
         Put (90);
         if not Encoding then
            S.Phase := Index_Data;
         end if;
         S.Need := 1;
      end Trailer;

      procedure Convert (B : Byte_Array; Final : Boolean) is
         C : XZ_Incremental_Check with Import, Address => Base + Storage_Offset (Decoder_Space);
         P : Natural := 0;
         procedure Emit (Data : Byte_Array) is
            View : Stream_Element_Array (1 .. Data'Length) with Import, Address => Data'Address;
         begin
            if Data'Length = 0 then
               return;
            end if;
            case S.Check is
               when XZ_CRC32 => C.CRC32 := Compute_XZ_CRC32 (Data, C.CRC32);
               when XZ_CRC64 => C.CRC64 := Compute_XZ_CRC64 (Data, C.CRC64);
               when XZ_SHA256 => CryptoLib.Hashes.Update (C.SHA, View);
               when XZ_None => null;
            end case;
            Plain (S.First + S.Pending .. S.First + S.Pending + Data'Length - 1) := Data;
            S.Pending := S.Pending + Data'Length;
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
               F : XZ_Filter renames S.Filters (Index);
               Lane : Stage renames C.Stages (Index);
               Length : constant Natural := Lane.Pending + Data'Length;
               Origin : constant Interfaces.Unsigned_32 := F.Start_Offset + Lane.Position;
               N : Natural := Length;
            begin
               Lane.Buffer (Lane.Pending .. Length - 1) := Data;
               if F.Kind = XZ_Delta then
                  for I in 0 .. Length - 1 loop
                     Lane.Buffer (I) := Lane.Buffer (I) + Lane.Delta_Window (Lane.Next);
                     Lane.Delta_Window (Lane.Next) := Lane.Buffer (I);
                     Lane.Next := (Lane.Next + 1) mod F.Distance;
                  end loop;
               elsif F.Kind = XZ_RISCV then
                  XZ_RISCV_Filter.Convert (Lane.Buffer (0 .. Length - 1), Origin, False, N);
               else
                  Convert_Prefix (Arches (F.Kind), Lane.Buffer (0 .. Length - 1), False, Origin, Lane.Mask, N);
               end if;
               if Last then
                  N := Length;
               end if;
               Lane.Position := Lane.Position + Interfaces.Unsigned_32 (N);
               Feed (Index - 1, Lane.Buffer (0 .. N - 1), Last);
               Lane.Pending := Length - N;
               Lane.Buffer (0 .. Lane.Pending - 1) := Lane.Buffer (N .. Length - 1);
            end;
         end Feed;

      begin
         S.First := Last - N + 1;
         S.Pending := 0;
         if Final then
            Feed (S.Filter_Count, [], True);
         else
            while P < B'Length loop
               declare
                  Take : constant Natural := Natural'Min (16_384, B'Length - P);
               begin
                  Feed (S.Filter_Count, B (B'First + P .. B'First + P + Take - 1), False);
                  P := P + Take;
               end;
            end loop;
         end if;
      end Convert;

      procedure Check_Early (Pad : Natural) is
         C : XZ_Incremental_Check with Import, Address => Base + Storage_Offset (Decoder_Space);
      begin
         Convert ([], True);
         case S.Check is
            when XZ_CRC32 =>
               if C.CRC32 /= U32_LE_At (Data, Pad + 1) then
                  raise Check_Failed;
               end if;
            when XZ_CRC64 =>
               if C.CRC64 /= U64_LE_At (Data, Pad + 1) then
                  raise Check_Failed;
               end if;
            when XZ_SHA256 =>
               declare
                  Digest : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (C.SHA);
               begin
                  if (for some J in Digest'Range => Byte (Digest (J)) /= Data (Pad + J)) then
                     raise Check_Failed;
                  end if;
               end;
            when XZ_None => null;
         end case;
      end Check_Early;

      procedure Complete_Block is
         Pad : constant Natural := Natural ((4 - S.Packed mod 4) mod 4);
         Size : constant Natural := Natural (S.Decoded);
         B : Byte_Array renames Plain (1 .. S.Scan.Plain);
      begin
         if (S.Expected_Packed /= U64'Last and then S.Expected_Packed /= S.Packed)
           or else (S.Expected_Plain /= U64'Last and then S.Expected_Plain /= U64 (Size))
           or else (for some J in 1 .. Pad => Data (J) /= 0)
         then
            raise Bad;
         end if;
         if S.Early then
            Check_Early (Pad);
         else
            XZ_Convert (B, S.Filters (1 .. S.Filter_Count), False);
            if (case S.Check is
                   when XZ_None => False,
                   when XZ_CRC32 => Compute_XZ_CRC32 (B) /= U32_LE_At (Data, Pad + 1),
                   when XZ_CRC64 => Compute_XZ_CRC64 (B) /= U64_LE_At (Data, Pad + 1),
                   when XZ_SHA256 => XZ_Digest (B) /= Data (Pad + 1 .. Pad + 32))
            then
               raise Check_Failed;
            end if;
            S.Pending := Size;
         end if;
         Field (Natural (S.Packed) + S.Header_Size + Check_Bytes (S.Id));
         Field (Size);
         S.Count := S.Count + 1;
         S.Phase := Block_Data;
         S.Need := 1;
      end Complete_Block;

      procedure Chunk is
         use Zlib.LZMA2_Framing;
         Info : constant Control_Info := Decode_Control (Data (1), S.Packed = 0 and then S.Seed_Length = 0);
         H, L, K : Natural;
      begin
         if Info.Kind = End_Marker then
            S.Packed := S.Packed + 1;
            S.Used := 0;
            if S.Raw then
               S.Phase := Raw_Done;
            else
               S.Need := Natural ((4 - S.Packed mod 4) mod 4) + Check_Bytes (S.Id);
               S.Phase := Check_Data;
               if S.Need = 0 then
                  Complete_Block;
               end if;
            end if;
            return;
         elsif Info.Kind = Invalid or else (S.Packed = 0 and then S.Seed_Length = 0 and then not Info.Reset_Dict) then
            raise Bad;
         end if;
         H := (if Info.Kind = Uncompressed then 3 else 5);
         if S.Used < H then
            S.Need := H;
            return;
         end if;
         if Info.Kind = Uncompressed then
            L := Uncompressed_Size (Data (2), Data (3));
            K := L;
         else
            L := Compressed_Unpacked_Size (Data (1), Data (2), Data (3));
            K := Packed_Size (Data (4), Data (5)) + Boolean'Pos (Info.Need_Props);
         end if;
         if U64 (L) > S.Remaining or else (not S.Raw and then
           (U64 (L) > U64 (S.Block_Size) - S.Decoded or else
            (not S.Early and then S.Decoded + U64 (L) > S.Remaining)))
         then
            raise Limit;
         end if;
         if S.Used < H + K then
            S.Need := H + K;
            return;
         end if;
         if S.Packed = 0 and then S.Seed_Length = 0 then
            LZMA2_Decoder.Initialize (Decoder);
         end if;
         if S.Raw or else S.Early then
            if Info.Reset_Dict then
               S.Scan.Plain := 0;
            elsif S.Scan.Plain > S.Window + 15 then
               declare
                  Drop : constant Natural := (S.Scan.Plain - S.Window) / 16 * 16;
               begin
                  Plain (1 .. S.Scan.Plain - Drop) := Plain (Drop + 1 .. S.Scan.Plain);
                  S.Scan.Plain := S.Scan.Plain - Drop;
               end;
            end if;
            S.First := S.Scan.Plain + 1;
            S.Pending := L;
         end if;
         LZMA2_Decoder.Decode_Chunk (Decoder, Info, Data (H + 1 .. H + K), Plain, S.Scan.Plain, L, S.Window, Status);
         if Status /= Ok then
            raise Failed;
         end if;
         if not S.Raw then
            S.Decoded := S.Decoded + U64 (L);
            if S.Early then
               Convert (Plain (S.Scan.Plain - L + 1 .. S.Scan.Plain), False);
            end if;
         end if;
         S.Packed := S.Packed + U64 (S.Used);
         S.Need := 1;
         S.Used := 0;
      end Chunk;

      procedure Encode is
         B : Byte_Array renames Data (Shift + 1 .. Shift + S.Used);
         O : XZ_Options := S.Settings;
         T : XZ_Tuning := S.Tuning;
         Scan : XZ_Scan_State;
         More : Natural;
      begin
         if S.Profile.Adaptive_Blocks and then S.Used = 8_192 then
            S.Need := XZ_Select_Block (B, S.Block_Size);
            if S.Need > S.Used and then Consumed < Input'Length then
               return;
            end if;
            if S.Need > S.Used and then not (Finish or End_Stream) then
               return;
            end if;
         end if;
         XZ_Select_Settings (B, S.Profile, O, T);
         if S.Count = 0 and then S.Seed_Length > 0 then
            XZ_Buffer_Code (True, A (1 .. S.Seed_Length + S.Used), Plain, Work, S.Pending, Status,
                            O, T, S.Check, True, Prefix => S.Seed_Length);
         else
            XZ_Buffer_Code (True, B, Plain, Work, S.Pending, Status, O, T, S.Check, S.Raw,
                            S.Filters (1 .. S.Filter_Count), Dictionary => S.Profile.Dictionary_Bytes);
         end if;
         if Status /= Ok then
            raise Failed;
         end if;
         S.First := 1;
         if S.Raw then
            S.Pending := S.Pending - 1;
         elsif S.Single then
            XZ_Measure (Plain (13 .. S.Pending), S.Id, S.Block_Size, Scan, More, Status);
            if Status /= Ok or else More /= 0 then
               raise Bad;
            end if;
            Field (Scan.Unpadded);
            Field (Scan.Plain);
            S.First := (if S.Count = 0 then 1 else 13);
            S.Pending := (Scan.Unpadded + 3) / 4 * 4 + (if S.Count = 0 then 12 else 0);
         else
            S.Zeros := S.Padding;
         end if;
         S.Count := S.Count + 1;
         S.Need := (if S.Profile.Adaptive_Blocks then Positive'Min (8_192, S.Block_Size) else S.Block_Size);
         S.Used := 0;
      end Encode;

      procedure Transform is
         Info : XZ_Block_Metadata;
         H : Natural;
      begin
         case S.Phase is
            when Header =>
               if Data (1 .. 6) /= XZ_Magic or else Data (7) /= 0 then
                  raise Bad;
               elsif Compute_XZ_CRC32 (Data (7 .. 8)) /= U32_LE_At (Data, 9) then
                  raise Check_Failed;
               end if;
               S.Id := Data (8);
               S.Check := (case S.Id is when 0 => XZ_None, when 1 => XZ_CRC32, when 4 => XZ_CRC64,
                           when 10 => XZ_SHA256, when others => raise Bad);
               S.Records := 6;
               S.Count := 0;
               S.Phase := Block_Data;
               S.Need := 1;
               S.Used := 0;
            when Block_Data =>
               if Data (1) = 0 then
                  Trailer;
                  S.Used := 1;
                  return;
               end if;
               H := Natural (Data (1)) * 4;
               if S.Used < H + 4 then
                  S.Need := H + 4;
                  return;
               end if;
               if Compute_XZ_CRC32 (Data (1 .. H)) /= U32_LE_At (Data, H + 1) then
                  raise Check_Failed;
               end if;
               Parse_XZ_Header (Data (1 .. H), Info, S.Expected_Packed, S.Expected_Plain, Status);
               if Status /= Ok then
                  raise Failed;
               elsif Info.Dictionary_Bytes > S.Dictionary_Limit or else
                 (S.Expected_Plain /= U64'Last and then S.Expected_Plain > U64'Min (S.Remaining, U64 (S.Block_Size)))
               then
                  raise Limit;
               end if;
               S.Window := Natural (U64'Min (U64 (Natural'Last), Info.Dictionary_Bytes));
               S.Decoded := 0;
               if S.Early then
                  if Natural'Min (S.Block_Size, S.Window) > 2 ** S.Settings.Dictionary_Log then
                     raise Limit;
                  end if;
                  declare
                     C : XZ_Incremental_Check with Import, Address => Base + Storage_Offset (Decoder_Space);
                  begin
                     C.CRC32 := 0;
                     C.CRC64 := 0;
                     CryptoLib.Hashes.Initialize_SHA256 (C.SHA);
                     for Lane of C.Stages loop
                        Lane.Pending := 0;
                        Lane.Position := 0;
                        Lane.Mask := 0;
                        Lane.Next := 0;
                        Lane.Delta_Window := [others => 0];
                     end loop;
                  end;
               end if;
               S.Filters := Info.Filters;
               S.Filter_Count := Info.Filter_Count;
               S.Phase := Chunk_Data;
               S.Header_Size := H + 4;
               S.Packed := 0;
               S.Used := 0;
               S.Scan := (others => 0);
               S.Need := 1;
            when Chunk_Data => Chunk;
            when Check_Data =>
               Complete_Block;
               S.Used := 0;
            when Raw_Done => raise Bad;
            when Between_Streams =>
               if Data (1 .. 4) /= [0, 0, 0, 0] then
                  S.Phase := Header;
                  S.Need := 12;
                  return;
               end if;
               S.Used := 0;
            when Compressing => Encode;
            when others => raise Bad;
         end case;
         if U64 (S.Pending) > S.Remaining then
            raise Limit;
         end if;
         S.Remaining := S.Remaining - U64 (S.Pending);
      end Transform;
   begin
      S.Alignment_Skip := Natural (Base - Work'Address);
      if Preset'Length > 0 then
         if Encoding then
            A (1 .. S.Seed_Length) := Preset (Preset'Last - (S.Seed_Length - 1) .. Preset'Last);
         else
            S.Scan.Plain := S.Seed_Length;
            Plain (1 .. S.Seed_Length) := Preset (Preset'Last - (S.Seed_Length - 1) .. Preset'Last);
            LZMA2_Decoder.Seed (Decoder, Preset (Preset'Last));
         end if;
      end if;
      loop
         if S.Pending > S.Sent then
            declare
               Take : constant Natural := Natural'Min (S.Pending - S.Sent, Output'Length - Written);
            begin
               if Take /= 0 then
                  if S.Index_Output then
                     Output (Output'First + Written .. Output'First + (Written + Take - 1)) :=
                       Records (S.Sent + 1 .. S.Sent + Take);
                  else
                     Output (Output'First + Written .. Output'First + (Written + Take - 1)) :=
                       Plain (S.First + S.Sent .. S.First + S.Sent + Take - 1);
                  end if;
                  S.Sent := S.Sent + Take;
                  Written := Written + Take;
               end if;
               if S.Sent < S.Pending then
                  Result := Need_Output;
                  return;
               end if;
               S.Pending := 0;
               S.Sent := 0;
            end;
         elsif S.Zeros > 0 then
            declare
               Take : constant Natural := Natural'Min (S.Zeros, Output'Length - Written);
            begin
               if Take = 0 then
                  Result := Need_Output;
                  return;
               elsif U64 (Take) > S.Remaining then
                  raise Limit;
               end if;
               Output (Output'First + Written .. Output'First + (Written + Take - 1)) := [others => 0];
               Written := Written + Take;
               S.Zeros := S.Zeros - Take;
               S.Remaining := S.Remaining - U64 (Take);
            end;
         elsif S.Closing then
            S.Closing := False;
            S.Boundary := True;
            S.Need := (if S.Profile.Adaptive_Blocks then Positive'Min (8_192, S.Block_Size) else S.Block_Size);
            S.Index_Output := False;
            S.Count := 0;
            S.Records := (if S.Single then 6 else 0);
            if Finish then
               S.Phase := Inactive;
            end if;
            Result := Stream_Done;
            return;
         elsif Consumed = Input'Length then
            if not Finish and then not End_Stream then
               Result := Need_Input;
               return;
            elsif Encoding and then Finish and then S.Boundary then
               S.Phase := Inactive;
               Result := Stream_Done;
               return;
            elsif Encoding and then (S.Used > 0 or else S.Count = 0) then
               Transform;
            elsif Encoding then
               S.Closing := True;
               if S.Single then
                  Trailer;
                  S.Pending := S.Records;
                  S.Index_Output := True;
                  S.Zeros := S.Padding;
               elsif S.Raw then
                  Plain (1) := 0;
                  S.Pending := 1;
               end if;
               if U64 (S.Pending) > S.Remaining then
                  raise Limit;
               end if;
               S.Remaining := S.Remaining - U64 (S.Pending);
            elsif S.Phase in Between_Streams | Raw_Done and then S.Used = 0 then
               S.Phase := Inactive;
               Result := Stream_Done;
               return;
            else
               Status := Unexpected_End_Of_Input;
               raise Failed;
            end if;
         elsif S.Phase = Index_Data then
            S.Used := S.Used + 1;
            if Input (Input'First + Consumed) /= Records (S.Used) then
               raise Check_Failed;
            end if;
            Consumed := Consumed + 1;
            if S.Used = S.Records then
               S.Phase := Between_Streams;
               S.Used := 0;
               S.Need := 4;
            end if;
         else
            declare
               Take : constant Positive := Positive'Min (S.Need - S.Used, Input'Length - Consumed);
            begin
               S.Boundary := False;
               Data (Shift + S.Used + 1 .. Shift + S.Used + Take) :=
                 Input (Input'First + Consumed .. Input'First + (Consumed + Take - 1));
               Consumed := Consumed + Take;
               S.Used := S.Used + Take;
               if S.Used = S.Need then
                  Transform;
               end if;
            end;
         end if;
      end loop;
   end Process;
begin
   Consumed := 0;
   Written := 0;
   Status := Ok;
   Result := Step_Error;
   if (End_Stream and then (not Encoding or else Finish or else S.Raw)) or else
     S.Phase = Inactive or else (S.Base /= System.Null_Address and then S.Base /= Arena'Address)
   then
      raise Status_Error;
   end if;
   if Preset'Length /= 0 then
      if not S.Raw or else S.Base /= System.Null_Address then
         raise Status_Error;
      end if;
      S.Seed_Length := Natural'Min (Preset'Length, S.Window);
   end if;
   if U64 (Arena'Length) < XZ_Filter_Size (Encoding, S.Block_Size, S.Index_Size, S.Settings,
                                            S.Tuning, S.Raw, Encoding and then S.Filter_Count > 0,
                                            S.Profile, S.Early, S.Seed_Length)
   then
      raise Limit;
   end if;
   if S.Base = System.Null_Address and then not Encoding then
      declare
         P : constant Natural := Arena'First + Natural (Prefix_Space (S));
         Bytes : constant Natural :=
           (if S.Early then Decoder_Space + Pipeline_Space else LZMA2_Decoder.Context'Object_Size / 8);
         use System.Storage_Elements;
         Start : constant Natural := P + Natural ((-To_Integer (Arena (P)'Address)) mod 16);
      begin
         Arena (Start .. Start + Bytes - 1) := [others => 0];
      end;
   end if;
   S.Base := Arena'Address;
   Process;
   S.Input_Total := S.Input_Total + U64 (Consumed);
   S.Output_Total := S.Output_Total + U64 (Written);
exception
   when Limit | Storage_Error => S.Phase := Inactive; Status := Insufficient_Memory;
   when Bad | Constraint_Error => S.Phase := Inactive; Status := Invalid_Header;
   when Check_Failed => S.Phase := Inactive; Status := Invalid_Checksum;
   when Failed => S.Phase := Inactive;
end XZ_Step;
