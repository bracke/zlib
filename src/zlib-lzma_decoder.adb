with Ada.Finalization;
with Ada.Unchecked_Deallocation;

with Zlib.Heap_Bytes;
with Zlib.LZMA_Core;
with Zlib.LZMA_Range_Decoders;

package body Zlib.LZMA_Decoder is
   use type Interfaces.Unsigned_64;
   subtype Wide is Interfaces.Unsigned_64;

   --  The decoded output and the literal probabilities live on the heap. The
   --  output is as long as the header says, and the literal table grows with
   --  lc + lp: 786 KB at lc + lp = 8. Either would overflow a thread's stack.
   type Prob_Array_Access is access Zlib.LZMA_Core.Prob_Array;
   procedure Free is new Ada.Unchecked_Deallocation
     (Zlib.LZMA_Core.Prob_Array, Prob_Array_Access);

   type Prob_Holder is new Ada.Finalization.Limited_Controlled with record
      Data : Prob_Array_Access;
   end record;
   --  Owns Data; finalization frees it.

   overriding procedure Finalize (Item : in out Prob_Holder);

   overriding procedure Finalize (Item : in out Prob_Holder) is
   begin
      Free (Item.Data);
   end Finalize;

   function Run
     (Payload              : Byte_Array;
      Plain_Len            : Wide;
      Require_Full_Stream  : Boolean;
      Initial_Rep_Distance : Natural;
      Use_Matched_Literals : Boolean;
      Status               : out Status_Code;
      Allow_End_Marker     : Boolean;
      Supply : access procedure (Value : out Byte; Success : out Boolean);
      Consumer : access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Window : Natural; Delivered : out Interfaces.Unsigned_64) return Byte_Array
   is
      Stop, Too_Large : exception;
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
   begin
      Delivered := 0;
      Status := Unsupported_Method;

      if Payload'Length < 9 then
         Status := Unexpected_End_Of_Input;
         return Empty;
      end if;

      declare
         Props_Size  : constant Natural :=
           Natural (Payload (Payload'First + 2))
           + 256 * Natural (Payload (Payload'First + 3));
         Props_First : constant Natural := Payload'First + 4;
         Stream_First : constant Natural := Props_First + Props_Size;
      begin
         if Props_Size /= 5
           or else Stream_First > Payload'Last + 1
         then
            Status := Unsupported_Method;
            return Empty;
         end if;

         declare
            Props0 : constant Byte := Payload (Props_First);
            Props  : constant Zlib.LZMA_Core.Property_Decode_Result :=
              Zlib.LZMA_Core.Decode_Properties (Props0);
         begin
            if not Props.Valid then
               Status := Unsupported_Method;
               return Empty;
            end if;

            declare
               --  A view of the input, not a copy of it.
               Stream : Byte_Array renames
                 Payload (Stream_First .. Payload'Last);
               Pos_States   : constant Natural := 2 ** Props.Settings.PB;
               Literal_Ctxs : constant Natural :=
                 2 ** (Props.Settings.LC + Props.Settings.LP);
               Is_Match     : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Num_States
                       * Zlib.LZMA_Core.Num_Pos_States_Max - 1);
               Is_Rep       : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Num_States - 1);
               Is_Rep_G0    : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Num_States - 1);
               Is_Rep_G1    : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Num_States - 1);
               Is_Rep_G2    : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Num_States - 1);
               Is_Rep0_Long : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Num_States
                       * Zlib.LZMA_Core.Num_Pos_States_Max - 1);
               Match_Len    : Zlib.LZMA_Core.Len_Encoder;
               Rep_Len      : Zlib.LZMA_Core.Len_Encoder;
               Pos_Slot     : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Num_Len_To_Pos_States * 64 - 1);
               Pos_Special  : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Num_Full_Distances
                       - Zlib.LZMA_Core.End_Pos_Model_Index - 1);
               Pos_Align    : Zlib.LZMA_Core.Prob_Array
                 (0 .. Zlib.LZMA_Core.Align_Table_Size - 1);
               Literal_Store : Prob_Holder;  --  Literals, allocated below
               D            : Zlib.LZMA_Range_Decoders.Decoder (Supply);
               State        : Natural := 0;
               Prev         : Byte := 0;
               Rep0         : Natural := Initial_Rep_Distance;
               Rep1         : Natural := Initial_Rep_Distance;
               Rep2         : Natural := Initial_Rep_Distance;
               Rep3         : Natural := Initial_Rep_Distance;
               Plain_Store  : Zlib.Heap_Bytes.Holder;
               Out_Pos      : Wide := 0;
               Local_Status : Status_Code := Ok;
               End_Reached  : Boolean := False;
            begin
               if Supply = null and then Stream'Length < 5 then
                  Status := Unexpected_End_Of_Input;
                  return Empty;
               end if;

               Literal_Store.Data := new Zlib.LZMA_Core.Prob_Array
                 (0 .. Literal_Ctxs * Zlib.LZMA_Core.Literal_Probs - 1);
               Zlib.Heap_Bytes.Allocate
                 (Plain_Store, (if Consumer = null then Natural (Plain_Len) else Natural'Min (Window, 65_536)));

               declare
                  Literals : Zlib.LZMA_Core.Prob_Array renames
                    Literal_Store.Data.all;
                  Plain : Heap_Bytes.Byte_Array_Access renames Plain_Store.Data;
                  procedure Free_Bytes is new Ada.Unchecked_Deallocation (Byte_Array, Heap_Bytes.Byte_Array_Access);
                  Pending : Natural := 0;

                  function Slot (Index : Wide) return Positive is
                    (Positive ((Index - 1) mod Wide (Window) + 1));

                  procedure Drain is
                     Continue : Boolean := True;
                  begin
                     if Pending > 0 then
                        Consumer (Plain (Slot (Out_Pos - Wide (Pending) + 1) .. Slot (Out_Pos)), Continue);
                        Pending := 0;
                        Delivered := Out_Pos;
                        if not Continue then
                           raise Stop;
                        end if;
                     end if;
                  end Drain;

                  procedure Emit (Value : Byte) is
                  begin
                     if Out_Pos >= Plain_Len then
                        raise Too_Large;
                     end if;
                     if Out_Pos = Plain'Length and then Out_Pos < Wide (Window) then
                        declare
                           Old : Heap_Bytes.Byte_Array_Access := Plain;
                           Next_Size : constant Natural := Natural (Wide'Min (2 * Out_Pos, Wide (Window)));
                        begin
                           Plain := new Byte_Array (1 .. Next_Size);
                           Plain (1 .. Natural (Out_Pos)) := Old.all;
                           Free_Bytes (Old);
                        end;
                     end if;
                     Out_Pos := Out_Pos + 1;
                     Plain (Slot (Out_Pos)) := Value;
                     Prev := Value;
                     if Consumer /= null then
                        Pending := Pending + 1;
                        if Pending = 32_768 or else Slot (Out_Pos) = Plain'Last then
                           Drain;
                        end if;
                     end if;
                  end Emit;
               begin
                  Zlib.LZMA_Core.Init_Probs (Is_Match);
                  Zlib.LZMA_Core.Init_Probs (Is_Rep);
                  Zlib.LZMA_Core.Init_Probs (Is_Rep_G0);
                  Zlib.LZMA_Core.Init_Probs (Is_Rep_G1);
                  Zlib.LZMA_Core.Init_Probs (Is_Rep_G2);
                  Zlib.LZMA_Core.Init_Probs (Is_Rep0_Long);
                  Zlib.LZMA_Core.Init_Len (Match_Len);
                  Zlib.LZMA_Core.Init_Len (Rep_Len);
                  Zlib.LZMA_Core.Init_Probs (Pos_Slot);
                  Zlib.LZMA_Core.Init_Probs (Pos_Special);
                  Zlib.LZMA_Core.Init_Probs (Pos_Align);
                  Zlib.LZMA_Core.Init_Probs (Literals);
                  Zlib.LZMA_Range_Decoders.Init (D, Stream, Local_Status);

                  Decode_Loop : while Local_Status = Ok and then (Out_Pos < Plain_Len or else Allow_End_Marker) loop
                     declare
                        Pos_State : constant Natural := Natural (Out_Pos mod Wide (Pos_States));
                        Match_Bit : constant Natural :=
                          Zlib.LZMA_Range_Decoders.Decode_Bit
                            (D, Stream,
                             Is_Match
                               (State * Zlib.LZMA_Core.Num_Pos_States_Max
                                + Pos_State),
                             Local_Status);
                     begin
                        if Local_Status /= Ok then
                           exit Decode_Loop;
                        end if;

                        if Match_Bit = 0 then
                           declare
                              Context : constant Natural :=
                                Zlib.LZMA_Core.Literal_Context
                                  (Props.Settings.LC, Props.Settings.LP,
                                   Natural (Out_Pos mod 16), Prev);
                              Symbol  : Natural := 1;
                           begin
                              if Use_Matched_Literals
                                and then State >= 7
                                and then Rep0 > 0
                                and then Rep0 <= Natural (Wide'Min (Out_Pos, Wide (Window)))
                              then
                                 declare
                                    Match_Byte : Natural :=
                                      Natural (Plain (Slot (Out_Pos - Wide (Rep0) + 1)));
                                 begin
                                    while Symbol < 16#100# loop
                                       Match_Byte := Match_Byte * 2;
                                       declare
                                          Match_Bit_Literal : constant Natural :=
                                            ((Match_Byte / 16#100#) mod 2)
                                            * 16#100#;
                                          Decoded_Bit : constant Natural :=
                                            Zlib.LZMA_Range_Decoders.Decode_Bit
                                              (D, Stream,
                                               Literals
                                                 (Context
                                                  * Zlib.LZMA_Core.Literal_Probs
                                                  + 16#100# + Match_Bit_Literal
                                                  + Symbol),
                                               Local_Status);
                                       begin
                                          Symbol := Symbol * 2 + Decoded_Bit;
                                          exit when Local_Status /= Ok
                                            or else Match_Bit_Literal /=
                                              Decoded_Bit * 16#100#;
                                       end;
                                    end loop;
                                 end;
                              end if;

                              while Symbol < 16#100# loop
                                 Symbol :=
                                   Symbol * 2
                                   + Zlib.LZMA_Range_Decoders.Decode_Bit
                                     (D, Stream,
                                      Literals
                                        (Context * Zlib.LZMA_Core.Literal_Probs
                                         + Symbol),
                                      Local_Status);
                                 exit when Local_Status /= Ok;
                              end loop;

                              if Local_Status /= Ok then
                                 exit Decode_Loop;
                              end if;

                              Emit (Byte (Symbol - 16#100#));
                              State := Zlib.LZMA_Core.Literal_State_After (State);
                           end;
                        else
                           if Zlib.LZMA_Range_Decoders.Decode_Bit
                             (D, Stream, Is_Rep (State), Local_Status) /= 0
                           then
                              declare
                                 Distance : Natural := Rep0;
                                 Len      : Natural :=
                                   Zlib.LZMA_Core.Min_Match_Length;
                              begin
                                 if Zlib.LZMA_Range_Decoders.Decode_Bit
                                   (D, Stream, Is_Rep_G0 (State),
                                    Local_Status) = 0
                                 then
                                    if Zlib.LZMA_Range_Decoders.Decode_Bit
                                      (D, Stream,
                                       Is_Rep0_Long
                                         (State
                                          * Zlib.LZMA_Core.Num_Pos_States_Max
                                          + Pos_State),
                                       Local_Status) = 0
                                    then
                                       Len := 1;
                                       State :=
                                         Zlib.LZMA_Core.Short_Rep_State_After
                                           (State);
                                    else
                                       Len :=
                                         Zlib.LZMA_Range_Decoders.Decode_Len
                                           (D, Stream, Rep_Len, Pos_State,
                                            Local_Status)
                                         + Zlib.LZMA_Core.Min_Match_Length;
                                       State :=
                                         Zlib.LZMA_Core.Rep_State_After (State);
                                    end if;
                                 else
                                    if Zlib.LZMA_Range_Decoders.Decode_Bit
                                      (D, Stream, Is_Rep_G1 (State),
                                       Local_Status) = 0
                                    then
                                       Distance := Rep1;
                                    else
                                       if Zlib.LZMA_Range_Decoders.Decode_Bit
                                         (D, Stream, Is_Rep_G2 (State),
                                          Local_Status) = 0
                                       then
                                          Distance := Rep2;
                                       else
                                          Distance := Rep3;
                                          Rep3 := Rep2;
                                       end if;
                                       Rep2 := Rep1;
                                    end if;
                                    Rep1 := Rep0;
                                    Rep0 := Distance;
                                    Len :=
                                      Zlib.LZMA_Range_Decoders.Decode_Len
                                        (D, Stream, Rep_Len, Pos_State,
                                         Local_Status)
                                      + Zlib.LZMA_Core.Min_Match_Length;
                                    State := Zlib.LZMA_Core.Rep_State_After
                                      (State);
                                 end if;

                                 if Local_Status /= Ok then
                                    exit Decode_Loop;
                                 end if;

                                 if Distance = 0
                                   or else Distance > Natural (Wide'Min (Out_Pos, Wide (Window)))
                                   or else (not Allow_End_Marker and then Wide (Len) > Plain_Len - Out_Pos)
                                 then
                                    Status := Unsupported_Method;
                                    return Empty;
                                 end if;

                                 for I in 1 .. Len loop
                                    Emit (Plain (Slot (Out_Pos - Wide (Distance) + 1)));
                                 end loop;

                              end;
                           else
                              declare
                                 Len_Symbol : constant Natural :=
                                   Zlib.LZMA_Range_Decoders.Decode_Len
                                     (D, Stream, Match_Len, Pos_State,
                                      Local_Status);
                                 Len        : constant Natural :=
                                   Len_Symbol
                                   + Zlib.LZMA_Core.Min_Match_Length;
                                 Distance_Wide : constant Interfaces.Unsigned_64 :=
                                   Zlib.LZMA_Range_Decoders.Decode_Distance_Wide
                                     (D, Stream, Pos_Slot, Pos_Special, Pos_Align,
                                      Len, Local_Status);
                              begin
                                 if Local_Status /= Ok then
                                    exit Decode_Loop;
                                 end if;

                                 if Allow_End_Marker
                                   and then Distance_Wide = 16#1_0000_0000#
                                 then
                                    End_Reached := True;
                                    exit Decode_Loop;
                                 elsif Distance_Wide > Interfaces.Unsigned_64 (Natural'Last) then
                                    Status := Unsupported_Method;
                                    return Empty;
                                 end if;

                                 declare
                                    Distance : constant Natural := Natural (Distance_Wide);
                                 begin
                                    if Distance > Natural (Wide'Min (Out_Pos, Wide (Window)))
                                      or else (not Allow_End_Marker and then Wide (Len) > Plain_Len - Out_Pos)
                                    then
                                       Status := Unsupported_Method;
                                       return Empty;
                                    end if;

                                    for I in 1 .. Len loop
                                       Emit (Plain (Slot (Out_Pos - Wide (Distance) + 1)));
                                    end loop;

                                    Rep3 := Rep2;
                                    Rep2 := Rep1;
                                    Rep1 := Rep0;
                                    Rep0 := Distance;
                                    State :=
                                      Zlib.LZMA_Core.Match_State_After (State);
                                 end;
                              end;
                           end if;
                        end if;
                     end;
                  end loop Decode_Loop;

                  if Local_Status /= Ok then
                     Status := Local_Status;
                     return Empty;
                  end if;

                  if Allow_End_Marker and then not End_Reached then
                     Status := Insufficient_Memory;
                     return Empty;
                  elsif Require_Full_Stream and then Supply = null and then D.Pos /= Stream'Length then
                     Status := Unsupported_Method;
                     return Empty;
                  end if;

                  if Consumer /= null then
                     if Allow_End_Marker then
                        declare
                           Extra : Byte;
                           More : Boolean;
                        begin
                           Supply (Extra, More);
                           if More then
                              Status := Invalid_Header;
                              return Empty;
                           end if;
                        end;
                     end if;
                     Drain;
                     Status := Ok;
                     return Empty;
                  elsif Plain_Len = 0 then
                     Status := Ok;
                     return Empty;
                  end if;

                  Status := Ok;
                  return Plain (1 .. Natural (Out_Pos));
               end;
            end;
         end;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Stop =>
         Status := Ok;
         return Empty;
      when Too_Large | Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Run;

   function Decode_Payload
     (Payload              : Byte_Array;
      Plain_Len            : Natural;
      Require_Full_Stream  : Boolean;
      Initial_Rep_Distance : Natural;
      Use_Matched_Literals : Boolean;
      Status               : out Status_Code;
      Allow_End_Marker     : Boolean := False) return Byte_Array
   is
      Delivered : Interfaces.Unsigned_64;
   begin
      return Run (Payload, Wide (Plain_Len), Require_Full_Stream, Initial_Rep_Distance, Use_Matched_Literals,
                  Status, Allow_End_Marker, null, null, Plain_Len, Delivered);
   end Decode_Payload;

   procedure Decode_Alone_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Window_Bytes : Natural := Natural'Last) is
   begin
      Decode_Wide_Stream (Read, Consumer, Wide (Max_Output_Bytes), Decoded_Size, Status, Max_Window_Bytes);
   end Decode_Alone_Stream;

   procedure Decode_Wide_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Window_Bytes : Natural := Natural'Last) is
      Buffer : Byte_Array (1 .. 4_096);
      Last : Natural := 0;
      Next : Natural := 1;
      Header : Byte_Array (1 .. 13);
      Size, Dictionary : Interfaces.Unsigned_64 := 0;
      Unknown : Boolean;

      procedure Supply (Value : out Byte; Success : out Boolean) is
      begin
         if Next > Last then
            Read (Buffer, Last);
            if Last > Buffer'Length then
               raise Constraint_Error;
            end if;
            Next := 1;
         end if;
         Success := Next <= Last;
         Value := (if Success then Buffer (Next) else 0);
         Next := Next + 1;
      end Supply;
      Success : Boolean;
   begin
      Decoded_Size := 0;
      for B of Header loop
         Supply (B, Success);
         if not Success then
            Status := Unexpected_End_Of_Input;
            return;
         end if;
      end loop;
      for I in reverse 2 .. 5 loop
         Dictionary := Dictionary * 256 + Interfaces.Unsigned_64 (Header (I));
      end loop;
      for I in reverse 6 .. 13 loop
         Size := Size * 256 + Interfaces.Unsigned_64 (Header (I));
      end loop;
      Unknown := Size = Interfaces.Unsigned_64'Last;
      if Unknown then
         Size := Max_Output_Bytes;
      end if;
      Dictionary := Interfaces.Unsigned_64'Min (Size, Interfaces.Unsigned_64'Max (4_096, Dictionary));
      if Size > Max_Output_Bytes or else Dictionary > Interfaces.Unsigned_64 (Max_Window_Bytes)
      then
         Status := Insufficient_Memory;
         return;
      end if;
      declare
         Prefix : constant Byte_Array := Byte_Array'[0, 0, 5, 0] & Header (1 .. 5);
         Ignored : constant Byte_Array :=
           Run (Prefix, Size, False, 1, True, Status, Unknown,
                Supply'Access, Consumer, Natural (Dictionary), Decoded_Size);
         pragma Unreferenced (Ignored);
      begin
         null;
      end;
   end Decode_Wide_Stream;

end Zlib.LZMA_Decoder;
