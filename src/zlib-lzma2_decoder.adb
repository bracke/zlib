with Zlib.Heap_Objects;
with Zlib.Heap_Bytes;
with Zlib.LZMA_Range_Decoders;

package body Zlib.LZMA2_Decoder is
   use type Zlib.LZMA2_Framing.Control_Kind;

   subtype U64 is Interfaces.Unsigned_64;
   use type U64;
   procedure Transfer
     (Ctx : in out Context; Loading : Boolean;
      Word : not null access procedure (V : in out Interfaces.Unsigned_32))
   is
      procedure Scalar (N : in out Natural) is
         V : Interfaces.Unsigned_32 := 0;
      begin
         if not Loading then
            V := Interfaces.Unsigned_32 (N);
         end if;
         Word (V);
         if Loading then
            N := Natural (V);
         end if;
      end Scalar;
      procedure Flag (B : in out Boolean) is
         V : Natural := (if Loading then 0 else Boolean'Pos (B));
      begin
         Scalar (V);
         if Loading then
            B := Boolean'Val (V);
         end if;
      end Flag;
      procedure Table (Values : in out LZMA_Core.Prob_Array) is
      begin
         for V of Values loop
            Word (V);
         end loop;
      end Table;
      procedure Length (L : in out LZMA_Core.Len_Encoder) is
      begin
         Table (L.Choice);
         Table (L.Low);
         Table (L.Mid);
         Table (L.High);
      end Length;
      Prev : Natural := (if Loading then 0 else Natural (Ctx.Prev));
   begin
      Scalar (Ctx.LC);
      Scalar (Ctx.LP);
      Scalar (Ctx.PB);
      Flag (Ctx.Need_Reset);
      Flag (Ctx.Props_Seen);
      Scalar (Ctx.Dict_Base);
      Scalar (Ctx.Window);
      Scalar (Ctx.State);
      Scalar (Prev);
      if Loading then
         Ctx.Prev := Byte (Prev);
      end if;
      Scalar (Ctx.Rep0);
      Scalar (Ctx.Rep1);
      Scalar (Ctx.Rep2);
      Scalar (Ctx.Rep3);
      Table (Ctx.Is_Match);
      Table (Ctx.Is_Rep);
      Table (Ctx.Is_Rep_G0);
      Table (Ctx.Is_Rep_G1);
      Table (Ctx.Is_Rep_G2);
      Table (Ctx.Is_Rep0_Long);
      Length (Ctx.Match_Len);
      Length (Ctx.Rep_Len);
      Table (Ctx.Pos_Slot);
      Table (Ctx.Pos_Special);
      Table (Ctx.Pos_Align);
      Table (Ctx.Literals);
   end Transfer;

   procedure Initialize (Ctx : out Context) is
   begin
      --  An out parameter initializes the defaulted scalar fields, including
      --  Need_Reset. Probability arrays are initialized on the first reset.
      Ctx.Need_Reset := True;
      Ctx.Props_Seen := False;
   end Initialize;

   procedure Seed (Ctx : out Context; Previous : Byte) is
   begin
      Initialize (Ctx);
      Ctx.Prev := Previous;
   end Seed;

   function Set_Properties
     (Ctx   : in out Context;
      Props : Byte) return Boolean
   is
      Decoded : constant Zlib.LZMA_Core.Property_Decode_Result :=
        Zlib.LZMA_Core.Decode_Properties (Props);
   begin
      if not Decoded.Valid then
         return False;
      end if;

      Ctx.LC := Decoded.Settings.LC;
      Ctx.LP := Decoded.Settings.LP;
      Ctx.PB := Decoded.Settings.PB;
      Ctx.Props_Seen := True;
      return True;
   end Set_Properties;

   function Properties_Seen (Ctx : Context) return Boolean is
     (Ctx.Props_Seen)
     with SPARK_Mode => On;

   procedure Reset_Dictionary
     (Ctx     : in out Context;
      Out_Pos : Natural)
     with SPARK_Mode => On
   is
   begin
      Ctx.Dict_Base := Out_Pos;
      Ctx.Prev := 0;
      Ctx.Props_Seen := False;
   end Reset_Dictionary;

   procedure Reset_State (Ctx : in out Context) is
   begin
      Ctx.State := 0;
      --  Standard LZMA initial reps: 0-based 0 == distance 1 (our 1-based
      --  convention). Only used by an early rep before any normal match.
      Ctx.Rep0 := 1;
      Ctx.Rep1 := 1;
      Ctx.Rep2 := 1;
      Ctx.Rep3 := 1;
      Zlib.LZMA_Core.Init_Probs (Ctx.Is_Match);
      Zlib.LZMA_Core.Init_Probs (Ctx.Is_Rep);
      Zlib.LZMA_Core.Init_Probs (Ctx.Is_Rep_G0);
      Zlib.LZMA_Core.Init_Probs (Ctx.Is_Rep_G1);
      Zlib.LZMA_Core.Init_Probs (Ctx.Is_Rep_G2);
      Zlib.LZMA_Core.Init_Probs (Ctx.Is_Rep0_Long);
      Zlib.LZMA_Core.Init_Len (Ctx.Match_Len);
      Zlib.LZMA_Core.Init_Len (Ctx.Rep_Len);
      Zlib.LZMA_Core.Init_Probs (Ctx.Pos_Slot);
      Zlib.LZMA_Core.Init_Probs (Ctx.Pos_Special);
      Zlib.LZMA_Core.Init_Probs (Ctx.Pos_Align);
      Zlib.LZMA_Core.Init_Probs (Ctx.Literals);
   end Reset_State;

   procedure Decode_Compressed_Chunk
     (Ctx       : in out Context;
      Stream    : Byte_Array;
      Plain     : in out Byte_Array;
      Out_Pos   : in out Natural;
      Chunk_Len : Natural;
      Status    : in out Status_Code;
      Counters : access XZ_Decode_Counters := null)
   is
      D          : Zlib.LZMA_Range_Decoders.Decoder;
      Target_Pos : constant Natural := Out_Pos + Chunk_Len;
      use type Interfaces.Unsigned_32;
      subtype Word is Interfaces.Unsigned_32;
      Pos_Mask : constant Word := 2 ** Ctx.PB - 1;
      Literal_Mask : constant Word := 2 ** Ctx.LP - 1;

      --  LZMA2 payloads are complete slices. Keep the direct input path
      --  in the hot loop without testing for a stream callback on each bit.
      function Bit (P : in out Word) return Natural with Inline_Always;
      function Bit (P : in out Word) return Natural is
         Bound : constant Word := Interfaces.Shift_Right (D.Range_Code, 11) * P;
         Result : Natural;
      begin
         if D.Code < Bound then
            D.Range_Code := Bound;
            P := P + Interfaces.Shift_Right (LZMA_Core.Bit_Model_Total - P, LZMA_Core.Move_Bits);
            Result := 0;
         else
            D.Code := D.Code - Bound;
            D.Range_Code := D.Range_Code - Bound;
            P := P - Interfaces.Shift_Right (P, LZMA_Core.Move_Bits);
            Result := 1;
         end if;
         if D.Range_Code < LZMA_Core.Top_Value then
            if D.Pos = Stream'Length then
               Status := Unexpected_End_Of_Input;
               return 0;
            end if;
            D.Range_Code := Interfaces.Shift_Left (D.Range_Code, 8);
            D.Code := Interfaces.Shift_Left (D.Code, 8) or Word (Stream (Stream'First + D.Pos));
            D.Pos := D.Pos + 1;
         end if;
         return Result;
      end Bit;

      procedure Copy_Match (Distance, Length : Positive) is
         Start : constant Natural := Out_Pos + 1;
         Done : Natural := Natural'Min (Distance, Length);
         N : Natural;
      begin
         if Counters /= null then
            Counters.Matched_Bytes := Counters.Matched_Bytes + U64 (Length);
            Counters.Maximum_Distance := U64'Max (Counters.Maximum_Distance, U64 (Distance));
         end if;
         if Distance = 1 then
            Plain (Start .. Start + Length - 1) := [others => Plain (Out_Pos)];
         else
            --  Copy a disjoint prefix, then double it for overlapping matches.
            Plain (Start .. Start + Done - 1) := Plain (Start - Distance .. Start - Distance + Done - 1);
            while Done < Length loop
               N := Natural'Min (Done, Length - Done);
               Plain (Start + Done .. Start + Done + N - 1) := Plain (Start .. Start + N - 1);
               Done := Done + N;
            end loop;
         end if;
         Out_Pos := Out_Pos + Length;
      end Copy_Match;
   begin
      if Status /= Ok then
         return;
      end if;

      if not Ctx.Props_Seen or else Stream'Length < 5 then
         Status := Unexpected_End_Of_Input;
         return;
      end if;

      Zlib.LZMA_Range_Decoders.Init (D, Stream, Status);

      while Status = Ok and then Out_Pos < Target_Pos loop
         declare
            Position : constant Word := Word (Out_Pos - Ctx.Dict_Base);
            Pos_State : constant Natural := Natural (Position and Pos_Mask);
            Match_Bit : constant Natural :=
              Bit (Ctx.Is_Match (Ctx.State * Zlib.LZMA_Core.Num_Pos_States_Max
                               + Pos_State));
         begin
            if Status /= Ok then
               exit;
            end if;

            if Match_Bit = 0 then
               declare
                  Context_Index : constant Natural :=
                    Natural (Interfaces.Shift_Left (Position and Literal_Mask, Ctx.LC)
                             or Interfaces.Shift_Right (Word (Ctx.Prev), 8 - Ctx.LC));
                  Symbol        : Natural := 1;
               begin
                  if Ctx.State >= 7
                    and then Ctx.Rep0 > 0
                    and then Ctx.Rep0 <= Out_Pos - Ctx.Dict_Base
                  then
                     --  Matched literal (standard LZMA): decode bits against
                     --  the byte Rep0 back until they diverge.
                     declare
                        Match_Byte : Natural :=
                          Natural (Plain (Out_Pos - Ctx.Rep0 + 1));
                     begin
                        while Symbol < 16#100# loop
                           Match_Byte := Match_Byte * 2;
                           declare
                              Match_Bit_Literal : constant Natural :=
                                ((Match_Byte / 16#100#) mod 2) * 16#100#;
                              Decoded_Bit : constant Natural :=
                                Bit (Ctx.Literals
                                     (Context_Index * Zlib.LZMA_Core.Literal_Probs
                                      + 16#100# + Match_Bit_Literal + Symbol));
                           begin
                              Symbol := Symbol * 2 + Decoded_Bit;
                              exit when Status /= Ok
                                or else Match_Bit_Literal /=
                                  Decoded_Bit * 16#100#;
                           end;
                        end loop;
                     end;
                  end if;

                  while Symbol < 16#100# loop
                     Symbol :=
                       Symbol * 2
                       + Bit (Ctx.Literals
                            (Context_Index * Zlib.LZMA_Core.Literal_Probs + Symbol));
                     exit when Status /= Ok;
                  end loop;

                  if Status /= Ok then
                     exit;
                  end if;

                  Out_Pos := Out_Pos + 1;
                  Plain (Out_Pos) := Byte (Symbol - 16#100#);
                  if Counters /= null then
                     Counters.Literals := Counters.Literals + 1;
                  end if;
                  Ctx.Prev := Plain (Out_Pos);
                  Ctx.State := Zlib.LZMA_Core.Literal_State_After (Ctx.State);
               end;
            else
               if Bit (Ctx.Is_Rep (Ctx.State)) /= 0
               then
                  declare
                     Distance : Natural := Ctx.Rep0;
                     Len      : Natural := Zlib.LZMA_Core.Min_Match_Length;
                  begin
                     if Bit (Ctx.Is_Rep_G0 (Ctx.State)) = 0
                     then
                        if Bit (Ctx.Is_Rep0_Long
                             (Ctx.State * Zlib.LZMA_Core.Num_Pos_States_Max
                              + Pos_State)) = 0
                        then
                           Len := 1;
                           Ctx.State := Zlib.LZMA_Core.Short_Rep_State_After (Ctx.State);
                        else
                           Len :=
                             Zlib.LZMA_Range_Decoders.Decode_Len
                               (D, Stream, Ctx.Rep_Len, Pos_State, Status)
                             + Zlib.LZMA_Core.Min_Match_Length;
                           Ctx.State := Zlib.LZMA_Core.Rep_State_After (Ctx.State);
                        end if;
                     else
                        if Bit (Ctx.Is_Rep_G1 (Ctx.State)) = 0
                        then
                           Distance := Ctx.Rep1;
                        else
                           if Bit (Ctx.Is_Rep_G2 (Ctx.State)) = 0
                           then
                              Distance := Ctx.Rep2;
                           else
                              Distance := Ctx.Rep3;
                              Ctx.Rep3 := Ctx.Rep2;
                           end if;
                           Ctx.Rep2 := Ctx.Rep1;
                        end if;
                        Ctx.Rep1 := Ctx.Rep0;
                        Ctx.Rep0 := Distance;
                        Len :=
                          Zlib.LZMA_Range_Decoders.Decode_Len
                            (D, Stream, Ctx.Rep_Len, Pos_State, Status)
                          + Zlib.LZMA_Core.Min_Match_Length;
                        Ctx.State := Zlib.LZMA_Core.Rep_State_After (Ctx.State);
                     end if;

                     if Status /= Ok then
                        exit;
                     end if;

                     if Distance = 0
                       or else Distance > Natural'Min (Ctx.Window, Out_Pos - Ctx.Dict_Base)
                       or else Len > Target_Pos - Out_Pos
                     then
                        Status := Unsupported_Method;
                        return;
                     end if;

                     if Counters /= null then
                        Counters.Repetitions := Counters.Repetitions + 1;
                        Counters.Short_Reps := Counters.Short_Reps + Boolean'Pos (Len = 1);
                     end if;
                     Copy_Match (Distance, Len);

                     Ctx.Prev := Plain (Out_Pos);
                  end;
               else
                  declare
                     Len_Symbol : constant Natural :=
                       Zlib.LZMA_Range_Decoders.Decode_Len
                         (D, Stream, Ctx.Match_Len, Pos_State, Status);
                     Len        : constant Natural :=
                       Len_Symbol + Zlib.LZMA_Core.Min_Match_Length;
                     Distance   : constant Natural :=
                       Zlib.LZMA_Range_Decoders.Decode_Distance
                         (D, Stream, Ctx.Pos_Slot, Ctx.Pos_Special,
                          Ctx.Pos_Align, Len, Status);
                  begin
                     if Status /= Ok then
                        exit;
                     end if;

                     if Distance > Natural'Min (Ctx.Window, Out_Pos - Ctx.Dict_Base)
                       or else Len > Target_Pos - Out_Pos
                     then
                        Status := Unsupported_Method;
                        return;
                     end if;

                     if Counters /= null then
                        Counters.Matches := Counters.Matches + 1;
                     end if;
                     Copy_Match (Distance, Len);

                     Ctx.Rep3 := Ctx.Rep2;
                     Ctx.Rep2 := Ctx.Rep1;
                     Ctx.Rep1 := Ctx.Rep0;
                     Ctx.Rep0 := Distance;
                     Ctx.Prev := Plain (Out_Pos);
                     Ctx.State := Zlib.LZMA_Core.Match_State_After (Ctx.State);
                  end;
               end if;
            end if;
         end;
      end loop;

      if Status = Ok and then D.Pos /= Stream'Length then
         Status := Unsupported_Method;
      end if;
   end Decode_Compressed_Chunk;

   procedure Decode_Chunk
     (Ctx : in out Context; Info : LZMA2_Framing.Control_Info;
      Payload : Byte_Array; Plain : in out Byte_Array; Used : in out Natural;
      Length, Window : Natural; Status : out Status_Code;
      Counters : access XZ_Decode_Counters := null)
   is
      Start : Natural := Payload'First;
   begin
      Ctx.Window := Window;
      if Info.Reset_Dict then
         Reset_Dictionary (Ctx, Used);
      end if;
      if Counters /= null then
         Counters.Dictionary_Resets := Counters.Dictionary_Resets + Boolean'Pos (Info.Reset_Dict);
         Counters.Peak_History := U64'Max
           (Counters.Peak_History, U64 (Natural'Min (Window, Used - Ctx.Dict_Base + Length)));
         if Info.Kind = LZMA2_Framing.Uncompressed then
            Counters.Stored_Bytes := Counters.Stored_Bytes + U64 (Length);
         end if;
      end if;
      if Info.Kind = LZMA2_Framing.Uncompressed then
         Plain (Used + 1 .. Used + Length) := Payload;
         Used := Used + Length;
         Ctx.Prev := Plain (Used);
         Ctx.Need_Reset := True;
         Status := Ok;
         return;
      end if;
      if Ctx.Need_Reset and then not Info.Reset_State then
         Status := Invalid_Header;
         return;
      end if;
      Ctx.Need_Reset := False;
      if Info.Reset_State then
         Reset_State (Ctx);
      end if;
      if Info.Need_Props then
         if not Set_Properties (Ctx, Payload (Start)) then
            Status := Unsupported_Method;
            return;
         end if;
         Start := Start + 1;
      elsif not Properties_Seen (Ctx) then
         Status := Unsupported_Method;
         return;
      end if;
      Status := Ok;
      Decode_Compressed_Chunk (Ctx, Payload (Start .. Payload'Last), Plain, Used, Length, Status, Counters);
   end Decode_Chunk;

   procedure Decode_Stream
     (Get : not null access function return Byte;
      Write : not null access procedure (Data : Byte_Array);
      Limit : Interfaces.Unsigned_64; Window : Natural; Packed : out Interfaces.Unsigned_64;
      Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Scratch : access Byte_Array := null;
      Read_Payload : access procedure (Data : out Byte_Array) := null;
      Counters : access XZ_Decode_Counters := null)
   is
      package Framing renames LZMA2_Framing;
      First : Boolean := True;
      Local : Status_Code;
      Bad_Header, Over_Budget, Unsupported : exception;
      Payload : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 65_537);
      History : Heap_Bytes.Holder;
      Capacity, Used : Natural := 0;
      Buffer : access Byte_Array := Scratch;
      package Contexts is new Heap_Objects (Context);
      Decoder : Contexts.Holder;
      function Take return Byte is
         B : constant Byte := Get.all;
      begin
         Packed := Packed + 1;
         return B;
      end Take;
      procedure Reserve (Length : Positive; Reset : Boolean) is
      begin
         if Scratch /= null then
            if Reset then
               Used := 0;
            end if;
            if Length > Scratch'Length - Used then
               raise Over_Budget;
            end if;
            return;
         end if;
         if Reset then
            Used := 0;
         elsif Capacity - Used < Length and then Used > Window then
            --  Position contexts use the low four bits since dictionary reset.
            declare
               Drop : constant Natural := (Used - Window) / 16 * 16;
            begin
               Used := Used - Drop;
               History.Data (1 .. Used) := History.Data (Drop + 1 .. Drop + Used);
            end;
         end if;
         if Capacity - Used < Length then
            declare
               Old : Heap_Bytes.Holder;
            begin
               Old.Data := History.Data;
               History.Data := null;
               --  Retain at most the dictionary, one chunk and an alignment
               --  tail, even when the folder is much larger than its window.
               declare
                  Ceiling : constant Natural :=
                    Natural (Interfaces.Unsigned_64'Min
                      (Limit, Interfaces.Unsigned_64'Min (Interfaces.Unsigned_64 (Natural'Last),
                         Interfaces.Unsigned_64 (Window) + 2_097_152 + 15)));
               begin
                  Capacity := Natural'Max (Used + Length, Capacity + Natural'Min (Capacity, Ceiling - Capacity));
               end;
               Heap_Bytes.Allocate (History, Capacity);
               if Used > 0 then
                  History.Data (1 .. Used) := Old.Data (1 .. Used);
               end if;
            end;
         end if;
      end Reserve;
   begin
      Packed := 0;
      Size := 0;
      --  Parse chunk sizes before growing the block or allocating output.
      loop
         declare
            Control : constant Byte := Take;
            Info : constant Framing.Control_Info := Framing.Decode_Control (Control, First);
            Hi, Lo : Byte;
            Plain, Encoded : Natural;
         begin
            exit when Info.Kind = Framing.End_Marker;
            if Info.Kind = Framing.Invalid or else (First and then not Info.Reset_Dict) then
               raise Bad_Header;
            end if;
            Hi := Take;
            Lo := Take;
            if Info.Kind = Framing.Uncompressed then
               Plain := Framing.Uncompressed_Size (Hi, Lo);
               Encoded := Plain;
            else
               Plain := Framing.Compressed_Unpacked_Size (Control, Hi, Lo);
               Hi := Take;
               Lo := Take;
               Encoded := Framing.Packed_Size (Hi, Lo) + Boolean'Pos (Info.Need_Props);
            end if;
            if Interfaces.Unsigned_64 (Plain) > Limit - Size then
               raise Over_Budget;
            end if;
            Size := Size + Interfaces.Unsigned_64 (Plain);
            Reserve (Plain, Info.Reset_Dict);
            if Scratch = null then
               Buffer := History.Data;
            end if;
            if Read_Payload /= null then
               Read_Payload (Payload.Data (1 .. Encoded));
            else
               for J in 1 .. Encoded loop
                  Payload.Data (J) := Get.all;
               end loop;
            end if;
            Packed := Packed + Interfaces.Unsigned_64 (Encoded);
            LZMA2_Decoder.Decode_Chunk
              (Decoder.Data.all, Info, Payload.Data (1 .. Encoded), Buffer.all, Used, Plain, Window, Local, Counters);
            if Local = Insufficient_Memory then
               raise Over_Budget;
            elsif Local /= Ok then
               raise Unsupported;
            end if;
            while Plain > 0 loop
               declare
                  N : constant Natural := Natural'Min (Plain, 16_384);
               begin
                  Write (Buffer (Used - Plain + 1 .. Used - Plain + N));
                  Plain := Plain - N;
               end;
            end loop;
            First := False;
         end;
      end loop;
      Status := Ok;
   exception
      when Over_Budget | Storage_Error => Status := Insufficient_Memory;
      when Bad_Header => Status := Invalid_Header;
      when Unsupported => Status := Unsupported_Method;
   end Decode_Stream;

   function Decode
     (Payload   : Byte_Array;
      Plain_Len : Natural;
      Status    : out Status_Code) return Byte_Array is
     (Decode (Payload, Plain_Len, Status, Natural'Last));

   function Decode
     (Payload   : Byte_Array;
      Plain_Len : Natural;
      Status    : out Status_Code;
      Window    : Natural) return Byte_Array
   is
      Empty   : constant Byte_Array (1 .. 0) := [others => 0];
      Plain_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Natural'Max (1, Plain_Len));
      Plain : Byte_Array renames Plain_Store.Data.all;
      Pos     : Natural := Payload'First;
      Out_Pos : Natural := 0;
      First   : Boolean := True;
      Ctx     : Context;
   begin
      loop
         if Pos > Payload'Last then
            Status := Unexpected_End_Of_Input;
            return Empty;
         end if;
         declare
            Control : constant Byte := Payload (Pos);
            Info : constant LZMA2_Framing.Control_Info := LZMA2_Framing.Decode_Control (Control, First);
            Size, Packed : Natural;
         begin
            Pos := Pos + 1;
            exit when Info.Kind = LZMA2_Framing.End_Marker;
            if Info.Kind = LZMA2_Framing.Invalid then
               Status := Unsupported_Method;
               return Empty;
            elsif First and then not Info.Reset_Dict then
               Status := Invalid_Header;
               return Empty;
            elsif Info.Kind = LZMA2_Framing.Uncompressed then
               if Pos >= Payload'Last then
                  Status := Unsupported_Method;
                  return Empty;
               end if;
               Size := LZMA2_Framing.Uncompressed_Size (Payload (Pos), Payload (Pos + 1));
               Packed := Size;
               Pos := Pos + 2;
            else
               if Payload'Last - Pos < 3 then
                  Status := Unexpected_End_Of_Input;
                  return Empty;
               end if;
               Size := LZMA2_Framing.Compressed_Unpacked_Size (Control, Payload (Pos), Payload (Pos + 1));
               Packed := LZMA2_Framing.Packed_Size (Payload (Pos + 2), Payload (Pos + 3))
                 + Boolean'Pos (Info.Need_Props);
               Pos := Pos + 4;
            end if;
            if Size > Plain_Len - Out_Pos or else Packed > Payload'Last - Pos + 1 then
               Status := Unexpected_End_Of_Input;
               return Empty;
            end if;
            Decode_Chunk (Ctx, Info, Payload (Pos .. Pos + Packed - 1), Plain, Out_Pos, Size, Window, Status);
            if Status /= Ok then
               return Empty;
            end if;
            Pos := Pos + Packed;
            First := False;
         end;
      end loop;

      if Out_Pos /= Plain_Len or else Pos /= Payload'Last + 1 then
         Status := Unsupported_Method;
         return Empty;
      end if;

      Status := Ok;
      if Plain_Len = 0 then
         return Empty;
      end if;
      return Plain (1 .. Plain_Len);
   exception
      when Constraint_Error =>
         Status := Unexpected_End_Of_Input;
         return Empty;
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Decode;

end Zlib.LZMA2_Decoder;
