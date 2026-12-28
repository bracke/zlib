with Zlib.Zstd_Output;
with Zlib.Zstd_Bounds;
with Zlib.Zstd_Limits;
with System;
with Ada.Execution_Time;
with Ada.Real_Time;

with Zlib.Zstd_Bits;
with Zlib.Zstd_FSE;
with Zlib.Zstd_Tables;

package body Zlib.Zstd_Decoder is

   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   package Stream_Bits renames Zlib.Zstd_Bits;
   package FSE renames Zlib.Zstd_FSE;
   package Huffman renames Zlib.Zstd_Huffman;
   package Tables renames Zlib.Zstd_Tables;

   Magic          : constant Interfaces.Unsigned_32 := 16#FD2F_B528#;
   Skip_Magic_Low : constant Interfaces.Unsigned_32 := 16#184D_2A50#;

   --  The format's Block_Maximum_Size. A block's literals regenerate into at
   --  most this many bytes, so a larger count is corrupt -- and is refused
   --  before it can size a buffer.
   Block_Maximum : constant Natural := 131_072;

   --  An offset code names an offset of 2 ** Code plus Code extra bits. Code
   --  30 is the largest whose offset still fits the Natural history index.
   Max_Offset_Bits : constant Natural := 30;

   --  The largest offset code the format defines.
   Max_Offset_Symbol : constant Natural := 31;

   type Mode_Kind is (Predefined, Single, Compressed_Table, Repeat);

   function Read_LE
     (Data  : Byte_Array;
      First : Natural;
      Count : Natural) return Interfaces.Unsigned_64;

   function Read_LE
     (Data  : Byte_Array;
      First : Natural;
      Count : Natural) return Interfaces.Unsigned_64
   is
      Result : Interfaces.Unsigned_64 := 0;
   begin
      for Offset in reverse 0 .. Count - 1 loop
         Result :=
           Interfaces.Shift_Left (Result, 8)
           or Interfaces.Unsigned_64 (Data (First + Offset));
      end loop;
      return Result;
   end Read_LE;

   --  Build the three format-defined tables once. A repeat block
   --  can then use the selected table just like a transmitted table.
   function Predefined_Table
     (Counts : Tables.Count_Array; Log : Natural; Kind : FSE.Field_Kind) return FSE.Decode_Table
   is
      Result : FSE.Decode_Table;
      Status : Status_Code;
   begin
      FSE.Build_Decode (Counts, Log, Result, Status, Kind);
      pragma Assert (Status = Ok);
      return Result;
   end Predefined_Table;

   Literal_Default : constant FSE.Decode_Table :=
     Predefined_Table (Tables.Literal_Default, Tables.Literal_Log, FSE.Literal_Length);
   Match_Default : constant FSE.Decode_Table :=
     Predefined_Table (Tables.Match_Default, Tables.Match_Log, FSE.Match_Length);
   Offset_Default : constant FSE.Decode_Table :=
     Predefined_Table (Tables.Offset_Default, Tables.Offset_Log, FSE.Offset_Code);

   --  Ordinary blocks execute each sequence as soon as its fields are
   --  decoded. Only consider prefetch for large histories with a meaningful
   --  share of offset codes reaching at least about eight MiB back.
   function Distant_Offsets (Offsets : FSE.Decode_Table) return Boolean is
      States : constant Positive := FSE.State_Count (Offsets);
      Far : Natural := 0;
   begin
      for I in 0 .. States - 1 loop
         if FSE.Transition (Offsets, I).Extra >= 23 then
            Far := Far + 1;
         end if;
      end loop;
      return Far * 256 >= States * 7;
   end Distant_Offsets;

   type Instruction is record
      Pos, Lit_Start, Target, ML, Distance, Source : Natural;
   end record;

   --  Both loops need a single contiguous history slice. Leave split
   --  matches, dictionary lookups and invalid references to the checked
   --  reader. Zero is a valid array index, so use -1 for fallback.
   function History_Source (D : State; Back, Length : Positive) return Integer with Inline_Always;
   function History_Source (D : State; Back, Length : Positive) return Integer is
      Start : Natural;
   begin
      if Back < Length then
         return -1;
      elsif D.Linear then
         if Back > D.Previous_End then
            return -1;
         end if;
         Start := D.Previous_End - Back;
      else
         if Back > D.Filled then
            return -1;
         end if;
         Start := (if Back <= D.Next then D.Next - Back else D.Window - (Back - D.Next));
         if Start > D.Filled - Length then
            return -1;
         end if;
      end if;
      return D.History'First + Start;
   end History_Source;

   procedure Decode_Ordinary
     (Lookup : Zstd_Dictionaries.Tables;
      R : in out Stream_Bits.Backward_Reader; Data : Byte_Array;
      Lit_State, Mat_State, Off_State : in out Natural;
      Limit : Natural; Index : in out Positive; D : in out State;
      Lits : Byte_Array; Lit_Taken : in out Natural;
      Output : in out Byte_Array; Used : in out Natural; Prefix : Natural);
#if ZSTD_X86'Defined then
   pragma Machine_Attribute (Decode_Ordinary, "target_clones", "bmi2,default");
#end if;
   procedure Decode_Ordinary
     (Lookup : Zstd_Dictionaries.Tables;
      R : in out Stream_Bits.Backward_Reader; Data : Byte_Array;
      Lit_State, Mat_State, Off_State : in out Natural;
      Limit : Natural; Index : in out Positive; D : in out State;
      Lits : Byte_Array; Lit_Taken : in out Natural;
      Output : in out Byte_Array; Used : in out Natural; Prefix : Natural)
   is
      use Interfaces;
      --  All positions are relative to one normalized block. The FSE
      --  builder guarantees that each transition stays inside its table.
      --  Check source, destination and bit bounds before committing any
      --  state so the checked reader can resume at the same sequence.
      pragma Suppress (Index_Check);
      pragma Suppress (Range_Check);
      pragma Suppress (Overflow_Check);
      subtype U32 is Unsigned_32;
      Status : Status_Code;
      Initial : constant Natural := Stream_Bits.Remaining_Bits (R);
      --  Bytes and Padding describe the last committed cursor. Reload
      --  and Extra only change tentative state until the match is valid.
      Bytes : Natural := (Initial + 7) / 8;
      Padding : U32 := (-U32 (Initial)) and 7;
      A : Natural := D.Repeats (1);
      B : Natural := D.Repeats (2);
      C : Natural := D.Repeats (3);
      Position : Natural := Prefix + Used;
      Window : constant Natural := D.Window;
      Word : Unsigned_64;
      Consumed : U32;

      --  The top byte includes up to seven already consumed bits.
      --  At least 57 bits remain at every reload.
      procedure Reload (Remaining : Natural) with Inline_Always;
      procedure Reload (Remaining : Natural) is
         First : constant Natural := Data'First + (Remaining - 8);
      begin
         Word := Stream_Bits.Load_LE64 (Data (First .. First + 7), First);
         Consumed := Consumed and 7;
      end Reload;

      --  Extra fields are nonempty. Transitions may consume zero bits.
      function Extra (Width : Positive) return Natural with Inline_Always;
      function Extra (Width : Positive) return Natural is
         Value : constant Unsigned_64 := Shift_Left (Word, Natural (Consumed and 63));
      begin
         Consumed := Consumed + U32 (Width);
         return Natural (Shift_Right (Value, (64 - Width) mod 64));
      end Extra;

      function Advance (Item : FSE.Entry_Record) return Natural with Inline_Always;
      function Advance (Item : FSE.Entry_Record) return Natural is
         Shift : constant Natural := Natural (Consumed and 63);
      begin
         Consumed := Consumed + U32 (Item.Bits);
         return Item.Next_State + Natural (Shift_Right (Shift_Left (Word, Shift), 64 - Item.Bits));
      end Advance;

      procedure Copy (Item : Instruction; Short_Literals : Boolean) with Inline_Always;
      procedure Copy (Item : Instruction; Short_Literals : Boolean) is
         Pos : constant Natural := Item.Pos;
         Lit_Start : constant Natural := Item.Lit_Start;
         Target : constant Natural := Item.Target;
         LL : constant Natural := Target - Pos;
         ML : constant Natural := Item.ML;
         Distance : constant Natural := Item.Distance;
         Source : constant Natural := Item.Source;
      begin
         if Short_Literals then
            if LL > 0 then
               Output (Pos + 1 .. Target) := Lits (Lit_Start .. Lit_Start + LL - 1);
            end if;
         else
            Output (Pos + 1 .. Pos + 16) := Lits (Lit_Start .. Lit_Start + 15);
            if LL > 16 then
               Output (Pos + 17 .. Target) := Lits (Lit_Start + 16 .. Lit_Start + LL - 1);
            end if;
         end if;
         if Distance > Target then
            Output (Target + 1 .. Target + ML) := D.History (Source .. Source + ML - 1);
         elsif Distance >= 16 or else Distance >= ML then
            --  The first 16 bytes cover most matches. Two ordered moves
            --  per iteration allow the second to depend on the first.
            Output (Target + 1 .. Target + 16) := Output (Target - Distance + 1 .. Target - Distance + 16);
            if ML > 16 then
               for I in 0 .. (ML - 17) / 32 loop
                  declare
                     Dest : constant Natural := Target + 16 + 32 * I;
                     From : constant Natural := Dest - Distance;
                  begin
                     Output (Dest + 1 .. Dest + 16) := Output (From + 1 .. From + 16);
                     Output (Dest + 17 .. Dest + 32) := Output (From + 17 .. From + 32);
                  end;
               end loop;
            end if;
         else
            --  Expand the first period to eight bytes, then use an
            --  equivalent distance large enough for disjoint moves.
            declare
               Adjust : constant array (1 .. 7) of Natural := [0, 0, 1, 0, 4, 4, 4];
               Step : constant array (1 .. 7) of Positive := [8, 8, 9, 8, 10, 12, 14];
               Back : Natural := Target - Distance;
            begin
               if Distance >= 8 then
                  Output (Target + 1 .. Target + 8) := Output (Back + 1 .. Back + 8);
                  Back := Back + 8;
               else
                  for J in 1 .. 4 loop
                     Output (Target + J) := Output (Back + J);
                  end loop;
                  Back := Back + Adjust (Distance);
                  Output (Target + 5 .. Target + 8) := Output (Back + 1 .. Back + 4);
                  Back := Target + 8 - Step (Distance);
               end if;
               if ML > 8 then
                  for I in 0 .. (ML - 9) / 8 loop
                     Output (Target + 8 * I + 9 .. Target + 8 * I + 16) :=
                       Output (Back + 8 * I + 1 .. Back + 8 * I + 8);
                  end loop;
               end if;
            end;
         end if;
      end Copy;

      Literal_State : Natural := Lit_State;
      Match_State : Natural := Mat_State;
      Offset_State : Natural := Off_State;
      Sequence_Index : Natural := Index;
      Literal_Index : Natural := Lit_Taken;

      generic
         Short_Literals : Boolean;
      procedure Run with Inline_Always;
      procedure Run is
      begin
         while Sequence_Index < Limit and then Bytes >= 8
           and then (Short_Literals or else Literal_Index <= Lits'Last - 15)
         loop
            declare
               L : constant FSE.Entry_Record := FSE.Transition (Lookup.Literal, Literal_State);
               M : constant FSE.Entry_Record := FSE.Transition (Lookup.Match, Match_State);
               O : constant FSE.Entry_Record := FSE.Transition (Lookup.Offset, Offset_State);
               LL : Natural := L.Base;
               ML : Natural := M.Base;
               Distance, Target : Natural;
               Second : Natural := A;
               Third : Natural := B;
               Source : Integer := 0;
               Remaining : Natural := Bytes;
            begin
               Consumed := Padding;
               Reload (Remaining);
               --  A new distance rotates the three repeats. For repeat
               --  codes a zero literal length selects the next slot.
               if O.Extra > 1 then
                  exit when O.Extra > Max_Offset_Bits;
                  Distance := O.Base + Extra (O.Extra);
               elsif O.Extra = 0 then
                  Third := C;
                  if LL = 0 then
                     Distance := B;
                  else
                     Distance := A;
                     Second := B;
                  end if;
               else
                  case Boolean'Pos (LL = 0) + Extra (1) is
                     when 0 =>
                        Distance := B;
                        Third := C;
                     when 1 => Distance := C;
                     when others => Distance := A - 1;
                  end case;
               end if;
               if M.Extra + L.Extra > 0 then
                  if M.Extra > 0 then
                     ML := ML + Extra (M.Extra);
                  end if;
                  --  A wide sequence may need two loads. Reserve up to
                  --  nine bits for each transition, including offset tables
                  --  accepted by the checked reader with a nine-bit log.
                  if O.Extra + M.Extra + L.Extra >= 57 - 3 * FSE.Max_Log then
                     Remaining := Bytes - Natural (Shift_Right (Consumed, 3));
                     exit when Remaining < 8;
                     Reload (Remaining);
                  end if;
                  if L.Extra > 0 then
                     LL := LL + Extra (L.Extra);
                  end if;
               end if;

               --  Reserve 32 bytes of uncommitted output for the final
               --  pair of vector copies. Split matches and the last
               --  sequence are handled by the checked reader.
               Target := Position + LL;
               exit when Literal_Index + LL > Lits'Last + 1 or else Target + ML > Prefix + Block_Maximum - 32;
               exit when U32 (Distance) - 1 >= U32 (Window);
               if Distance > Target then
                  Source := History_Source (D, Distance - Target, ML);
                  exit when Source < 0;
               end if;

               Literal_State := Advance (L);
               Match_State := Advance (M);
               Offset_State := Advance (O);
               Bytes := Remaining - Natural (Shift_Right (Consumed, 3));
               Padding := Consumed and 7;
               Copy ((Position, Literal_Index, Target, ML, Distance, Source), Short_Literals);
               C := Third;
               B := Second;
               A := Distance;
               Position := Target + ML;
               Literal_Index := Literal_Index + LL;
               Sequence_Index := Sequence_Index + 1;
            end;
         end loop;
      end Run;
      procedure Immediate is new Run (Short_Literals => False);
      procedure Literal_Tail is new Run (Short_Literals => True);
   begin
      --  All output positions count bytes from the start of this buffer.
      pragma Assert (Output'First = 1);
      if Literal_Index > Lits'Last - 15 then
         Literal_Tail;
      else
         Immediate;
      end if;
      Lit_State := Literal_State;
      Mat_State := Match_State;
      Off_State := Offset_State;
      Index := Sequence_Index;
      Lit_Taken := Literal_Index;
      Used := Position - Prefix;
      Stream_Bits.Skip (R, Initial - (Bytes * 8 - Natural (Padding)), Status);
      pragma Assert (Status = Ok);
      D.Repeats := [A, B, C];
   end Decode_Ordinary;

   --  An action holds four byte-sized bit counts, a 16-bit length
   --  baseline, a nine-bit successor, three unused bits and a four-bit
   --  transition width. The high nibble gives the mask width directly.
   --  The low bytes of L + M + O give the cumulative bit positions
   --  after the extra fields, literal, match and offset transitions.
   --  A valid byte sums to at most 30 + 16 + 16 + 3 * 9 = 89.
   --  An unsupported entry contributes 64 to the last byte, forcing
   --  the scalar reader to handle the sequence. Even three such entries
   --  cannot carry into another byte. Only the low half of the sum is used.
   subtype Action is Interfaces.Unsigned_64;
   type Actions is array (Action range 0 .. Action (FSE.Max_Table - 1)) of Action;
   --  Address all three transition tables from one base in the sequence loop.
   type Action_Tables is limited record
      Literal, Match, Offset : Actions;
      Stage_Copies : Boolean;
   end record;
   subtype Sequence_Kind is FSE.Field_Kind range FSE.Literal_Length .. FSE.Offset_Code;
   Base_Start : constant := 32;
   State_Start : constant := 48;
   Width_Start : constant := 60;

   --  Extra widths and length baselines depend only on the symbol.
   --  Fold those fields once, leaving the successor and transition
   --  width for the per-block pass. Unsupported symbols keep the
   --  scalar sentinel even after adding the transition width.
   type Symbol_Actions is array (Sequence_Kind, 0 .. FSE.Max_Symbol) of Action;

   function Build_Symbol_Actions return Symbol_Actions is
      use Interfaces;
      Result : Symbol_Actions := [others => [others => 16#4000_0000#]];

      function Fields (Width, Base : Natural) return Action is
        (if Base >= 2 ** 16 then 16#4000_0000#
         else Action (Width) * 16#0101_0101# or Shift_Left (Action (Base), Base_Start));
   begin
      for I in Tables.Literal_Baseline'Range loop
         Result (FSE.Literal_Length, I) := Fields (Tables.Literal_Extra_Bits (I), Tables.Literal_Baseline (I));
      end loop;
      for I in Tables.Match_Baseline'Range loop
         Result (FSE.Match_Length, I) := Fields (Tables.Match_Extra_Bits (I), Tables.Match_Baseline (I));
      end loop;
      for I in 0 .. Max_Offset_Bits loop
         Result (FSE.Offset_Code, I) := Fields (I, 0);
      end loop;
      return Result;
   end Build_Symbol_Actions;

   Symbol_Fields : constant Symbol_Actions := Build_Symbol_Actions;

   procedure Prepare_Actions (Table : FSE.Decode_Table; Kind : Sequence_Kind; Result : out Actions) is
      use Interfaces;
      use type FSE.Field_Kind;
      Stride : constant Action :=
        (case Kind is
            when FSE.Literal_Length => 16#0101_0100#,
            when FSE.Match_Length   => 16#0101_0000#,
            when FSE.Offset_Code    => 16#0100_0000#);
   begin
      for I in 0 .. FSE.State_Count (Table) - 1 loop
         declare
            E : constant FSE.Entry_Record := FSE.Transition (Table, I);
         begin
            Result (Action (I)) := Symbol_Fields (Kind, FSE.Symbol (Table, I))
              + Action (E.Bits) * (Stride + 2 ** Width_Start)
              + Shift_Left (Action (E.Next_State), State_Start);
         end;
      end loop;
   end Prepare_Actions;

   procedure Decode_Packed
     (Lookup : Action_Tables;
      R : in out Stream_Bits.Backward_Reader; Data : Byte_Array;
      Lit_State, Mat_State, Off_State : in out Natural;
      Limit : Natural; Index : in out Positive; D : in out State;
      Lits : Byte_Array; Lit_Taken : in out Natural;
      Output : in out Byte_Array; Used : in out Natural; Prefix : Natural);
#if ZSTD_X86'Defined then
   pragma Machine_Attribute (Decode_Packed, "target_clones", "bmi2,default");
#end if;
   procedure Decode_Packed
     (Lookup : Action_Tables;
      R : in out Stream_Bits.Backward_Reader; Data : Byte_Array;
      Lit_State, Mat_State, Off_State : in out Natural;
      Limit : Natural; Index : in out Positive; D : in out State;
      Lits : Byte_Array; Lit_Taken : in out Natural;
      Output : in out Byte_Array; Used : in out Natural; Prefix : Natural)
   is
      use Interfaces;
      --  All positions are relative to one normalized block. Valid
      --  transitions fit nine bits and the largest offset code is 30.
      --  Reserve 64 output bytes per sequence and 32 spare at the end.
      --  When fewer than 16 input literals remain, copy only the exact
      --  count. Many matches can still follow the last literal.
      --  Longer runs check their exact bounds separately. A failed
      --  probe leaves the bit cursor and committed output unchanged.
      pragma Suppress (Index_Check);
      pragma Suppress (Range_Check);
      pragma Suppress (Overflow_Check);
      subtype U32 is Unsigned_32;
      Off_Index : Action := Action (Off_State);
      Mat_Index : Action := Action (Mat_State);
      Lit_Index : Action := Action (Lit_State);
      Word : Unsigned_64;
      Status : Status_Code;
      Literal_Index : Natural := Lit_Taken;
      Remaining : Natural := Limit - Index;
      Last_Literal : constant Natural := Lits'Last;
      First_Byte : constant Natural := Data'First;
      Initial : constant Natural := Stream_Bits.Remaining_Bits (R);
      Left : U32 := U32 (Initial);
      A : Natural := D.Repeats (1);
      B : Natural := D.Repeats (2);
      C : Natural := D.Repeats (3);
      Position : Natural := Prefix + Used;
      Window : constant Natural := D.Window;

      function Field (Last : U32; Width : Natural) return Natural with Inline_Always;
      function Field (Last : U32; Width : Natural) return Natural is
        (Natural (Shift_Right (Word, Natural ((-Last) and 63))
                  and (Shift_Left (Action'(1), Width mod 32) - 1)));

      function Advance (Item : Action; Amount : U32) return Action with Inline_Always;
      function Advance (Item : Action; Amount : U32) return Action is
        ((Shift_Right (Item, State_Start) and Action (FSE.Max_Table - 1))
         + (Shift_Right (Word, Natural (Amount and 63))
            and (Shift_Left (Action'(1), Natural (Shift_Right (Item, Width_Start))) - 1)));

      procedure Prefetch (Location : System.Address)
        with Import, Convention => Intrinsic, External_Name => "__builtin_prefetch";

      procedure Copy (Item : Instruction; Short_Literals, Local : Boolean) with Inline_Always;
      procedure Copy (Item : Instruction; Short_Literals, Local : Boolean) is
         Pos : constant Natural := Item.Pos;
         Lit_Start : constant Natural := Item.Lit_Start;
         Target : constant Natural := Item.Target;
         LL : constant Natural := Target - Pos;
         ML : constant Natural := Item.ML;
         Distance : constant Natural := Item.Distance;
         Source : constant Natural := Item.Source;
      begin
         if not Short_Literals and then LL <= 16 then
            Output (Pos + 1 .. Pos + 16) := Lits (Lit_Start .. Lit_Start + 15);
         elsif LL > 0 then
            Output (Pos + 1 .. Target) := Lits (Lit_Start .. Lit_Start + LL - 1);
         end if;
         --  A move commits at most Distance bytes. When ML fits
         --  within Distance, any overlapping part of the 16-byte
         --  slice lies entirely in the uncommitted block tail.
         --  Most matches fit in the first move. Later moves can
         --  depend on the bytes just written.
         if not Local and then Distance > Target then
            --  In linear mode the previous segment shares Output. The
            --  backward distance beyond Target bounds the bytes still
            --  readable there, even when ML is shorter than the move.
            if ML <= 16 and then D.Linear and then Distance - Target >= 16 then
               Output (Target + 1 .. Target + 16) := Output (Source .. Source + 15);
            else
               Output (Target + 1 .. Target + ML) := D.History (Source .. Source + ML - 1);
            end if;
         elsif Distance >= 16 or else Distance >= ML then
            Output (Target + 1 .. Target + 16) := Output (Target - Distance + 1 .. Target - Distance + 16);
            if ML > 16 then
               for I in 1 .. (ML - 1) / 16 loop
                  declare
                     Dest : constant Natural := Target + 16 * I;
                     From : constant Natural := Dest - Distance;
                  begin
                     Output (Dest + 1 .. Dest + 16) := Output (From + 1 .. From + 16);
                  end;
               end loop;
            end if;
         elsif Distance = 1 and then ML > 64 then
            Output (Target + 1 .. Target + ML) := [others => Output (Target)];
         else
            declare
               --  After four individual bytes, read the next four at
               --  the first multiple of Distance >= 4. After eight,
               --  use the first multiple >= 8 for disjoint word moves.
               Step : constant array (1 .. 7) of Positive := [8, 8, 9, 8, 10, 12, 14];
               Head : constant array (1 .. 7) of Positive := [4, 4, 6, 4, 5, 6, 7];
               Gap : Natural := Distance;
            begin
               if Distance < 8 then
                  for J in 1 .. 4 loop
                     Output (Target + J) := Output (Target - Distance + J);
                  end loop;
                  Gap := Head (Distance);
                  Output (Target + 5 .. Target + 8) := Output (Target - Gap + 5 .. Target - Gap + 8);
                  Gap := Step (Distance);
               else
                  Output (Target + 1 .. Target + 8) := Output (Target - Gap + 1 .. Target - Gap + 8);
               end if;
               Output (Target + 9 .. Target + 16) := Output (Target - Gap + 9 .. Target - Gap + 16);
               if ML > 16 then
                  for I in 1 .. (ML - 1) / 16 loop
                     declare
                        Dest : constant Natural := Target + 16 * I;
                        From : constant Natural := Dest - Gap;
                     begin
                        Output (Dest + 1 .. Dest + 8) := Output (From + 1 .. From + 8);
                        Output (Dest + 9 .. Dest + 16) := Output (From + 9 .. From + 16);
                     end;
                  end loop;
               end if;
            end;
         end if;
      end Copy;

      --  Decode a batch before replaying its copies when distant
      --  reads are common. In the Local instance, all match sources
      --  must be in Output. A reference before its start falls back
      --  to the checked reader, which also handles dictionaries.
      generic
         Queued, Short_Literals : Boolean;
         Local, Last_Word, Full_Window : Boolean := False;
      procedure Run with Inline_Always;
      procedure Run is
         L : Action := Lookup.Literal (Lit_Index);
         M : Action := Lookup.Match (Mat_Index);
         O : Action := Lookup.Offset (Off_Index);
         Items : array (1 .. 64) of Instruction;
         Pending : Natural := 0;
         K : Natural := 0;
      begin
         --  K counts uncommitted sequences in this batch. Each one can
         --  spend 57 bits, 16 literals and 64 output bytes without a
         --  further check. Longer lengths must leave the other K - 1
         --  reservations intact. Short literal and bit tails instead
         --  check their exact consumption on each iteration.
         Batches : while Remaining > 0 and then Position <= Prefix + Block_Maximum - 96
           and then (Short_Literals or else Literal_Index <= Last_Literal - 15)
           and then (Last_Word or else Left >= 57)
         loop
            declare
               Capacity : Natural := Natural'Min (Remaining, (Prefix + Block_Maximum - Position - 32) / 64);
            begin
               if not Short_Literals then
                  Capacity := Natural'Min (Capacity, (Last_Literal - Literal_Index + 1) / 16);
               end if;
               if not Last_Word then
                  Capacity := Natural'Min (Capacity, Natural (Left) / 57);
               end if;
               Remaining := Remaining - Capacity;
               K := Capacity;
               while K > 0 loop
                  if Last_Word then
                     --  Align the remaining low bits of the first word.
                     --  The Total check below excludes any padded bits.
                     Word := Shift_Left (Stream_Bits.Load_LE64 (Data (First_Byte .. First_Byte + 7), First_Byte),
                                         64 - Natural (Left));
                  else
                     declare
                        First : constant Natural := First_Byte + Natural ((Left - 57) / 8);
                     begin
                        Word := Shift_Left
                          (Stream_Bits.Load_LE64 (Data (First .. First + 7), First), Natural ((-Left) and 7));
                     end;
                  end if;
                  declare
                     Shifts : constant Action := L + M + O;
                     --  Convert all transition positions to right shifts together.
                     --  For Total <= 57 each low byte is at most 57, so subtraction
                     --  cannot borrow across the four byte fields.
                     Ends : constant U32 := 16#4040_4040# - U32 (Shifts and 16#FFFF_FFFF#);
                     Extras : constant U32 := U32 (Shifts and 255);
                     Total : constant U32 := U32 (Shift_Right (Shifts, 24) and 255);
                     LW : constant Natural := Natural (L and 255);
                     MW : constant Natural := Natural (M and 255);
                     OW : constant Natural := Natural (O and 255);
                     LL, ML, Code, Distance, Slot, Target : Natural;
                     Next_Mat_Index, Next_M : Action;
                     Next_Off_Index, Next_O : Action;
                  begin
                     exit Batches when Total > (if Last_Word then Left else 57);
                     --  Without extra bits, LL <= 15 and ML <= 34. Both fit
                     --  the space reserved by the loop guard. A single zero-width
                     --  field contributes zero through its empty mask.
                     LL := Natural (Shift_Right (L, Base_Start) and 16#FFFF#);
                     ML := Natural (Shift_Right (M, Base_Start) and 16#FFFF#);
                     --  Extras sums LW, MW and OW without overflow.
                     if Extras /= U32 (OW) then
                        LL := LL + Field (Extras, LW);
                        ML := ML + Field (Extras - U32 (LW), MW);
                        exit Batches when LL + ML > Prefix + Block_Maximum - Position - 32 - (K - 1) * 64;
                        exit Batches when not Short_Literals
                          and then LL > Last_Literal - Literal_Index + 1 - (K - 1) * 16;
                     end if;

                     exit Batches when Short_Literals and then LL > Last_Literal - Literal_Index + 1;
                     --  Fetch the next match and offset while resolving the current
                     --  distance. Total bounds both transitions. Keep their indices
                     --  private until the distance and history checks succeed.
                     Next_Mat_Index := Advance (M, Shift_Right (Ends, 16));
                     Next_M := Lookup.Match (Next_Mat_Index);
                     Next_Off_Index := Advance (O, Shift_Right (Ends, 24));
                     Next_O := Lookup.Offset (Next_Off_Index);
                     if OW = 0 then
                        Slot := 1 + Boolean'Pos (LL = 0);
                        Distance := (if LL = 0 then B else A);
                     elsif OW > 1 then
                        --  A new distance rotates all three repeats, just like
                        --  selecting the third repeat distance.
                        Slot := 3;
                        --  Prefix the offset bits with the implicit leading one,
                        --  then remove the three values reserved for repeat codes.
                        Distance := Natural (Shift_Right (Shift_Right (Word, 1) or 2 ** 63, 63 - (OW mod 64))) - 3;
                     else
                        Code := 2 + Natural (Shift_Right (Word, 63));
                        Slot := Code + Boolean'Pos (LL = 0);
                        Distance := (case Slot is when 2 => B, when 3 => C, when others => A - 1);
                     end if;
                     --  Zero wraps to U32'Last, outside any supported window.
                     Target := Position + LL;
                     exit Batches when U32 (Distance) - 1 >=
                       (if Full_Window or else not Local then U32 (Window) else U32 (Target));
                     declare
                        Source : Integer := 0;
                     begin
                        if not Local and then Distance > Target then
                           Source := History_Source (D, Distance - Target, ML);
                           exit Batches when Source < 0;
                           --  The previous segment can be far from the
                           --  write cursor. Start fetching it before the
                           --  literal transition, even for an immediate copy.
                           Prefetch (D.History (Source)'Address);
                        elsif Queued then
                           Prefetch (Output (Target - Distance + 1)'Address);
                        end if;
                        --  All fallback checks have passed. Rotate the repeat
                        --  distances and commit all three transitions together.
                        if Slot > 2 then
                           C := B;
                        end if;
                        if Slot /= 1 then
                           B := A;
                        end if;
                        A := Distance;
                        Lit_Index := Advance (L, Shift_Right (Ends, 8));
                        L := Lookup.Literal (Lit_Index);
                        Mat_Index := Next_Mat_Index;
                        M := Next_M;
                        Off_Index := Next_Off_Index;
                        O := Next_O;
                        if Queued then
                           Pending := Pending + 1;
                           Items (Pending) := (Position, Literal_Index, Target, ML, Distance, Source);
                           if Pending = Items'Length then
                              for Item of Items loop
                                 Copy (Item, Short_Literals, Local);
                              end loop;
                              Pending := 0;
                           end if;
                        else
                           Copy ((Position, Literal_Index, Target, ML, Distance, Source), Short_Literals, Local);
                        end if;
                     end;
                     Position := Target + ML;
                     Literal_Index := Literal_Index + LL;
                     Left := Left - Total;
                     K := K - 1;
                  end;
               end loop;
            end;
         end loop Batches;
         Remaining := Remaining + K;
         --  A failed probe leaves its bits and states untouched. Commit
         --  all earlier copies before the scalar reader sees the output.
         for I in 1 .. Pending loop
            Copy (Items (I), Short_Literals, Local);
         end loop;
      end Run;
      procedure Finish_Word is new Run (Queued => False, Short_Literals => True, Last_Word => True);
      procedure Immediate is new Run (Queued => False, Short_Literals => False);
      procedure Linear is new Run (Queued => False, Short_Literals => False, Local => True);
      procedure In_Window is new Run (Queued => False, Short_Literals => False, Local => True, Full_Window => True);
      procedure Ahead is new Run (Queued => True, Short_Literals => False);
      procedure Literal_Tail is new Run (Queued => False, Short_Literals => True);
   begin
      --  All output positions count bytes from the start of this buffer.
      pragma Assert (Output'First = 1);
      if Left < 57 then
         Finish_Word;
      elsif Literal_Index > Last_Literal - 15 then
         Literal_Tail;
      elsif D.Linear and then Position >= Window and then not Lookup.Stage_Copies then
         --  The prefix covers the whole window. The window check also
         --  proves that the source is in the contiguous output.
         In_Window;
      elsif D.Linear and then (D.Previous_End = 0 or else Index = 1) and then Prefix + Block_Maximum <= Window
        and then not Lookup.Stage_Copies
      then
         --  Every target in this block is within Window. Checking the
         --  distance against Target suffices. After a wrap, try this
         --  path once and switch to Immediate on a cross-buffer match.
         Linear;
      elsif Lookup.Stage_Copies then
         Ahead;
      else
         Immediate;
      end if;
      Lit_State := Natural (Lit_Index);
      Mat_State := Natural (Mat_Index);
      Off_State := Natural (Off_Index);
      Lit_Taken := Literal_Index;
      Index := Limit - Remaining;
      Used := Position - Prefix;
      Stream_Bits.Skip (R, Initial - Natural (Left), Status);
      pragma Assert (Status = Ok);
      D.Repeats := [A, B, C];
   end Decode_Packed;

   procedure Restart (D : in out State; Limit : Interfaces.Unsigned_64; Options : Zstd_Options) is
   begin
      D.Stage := (if Options.Magicless then Descriptor else Signature);
      D.Need := (if Options.Magicless then 1 else 4);
      D.Seen := False;
      D.Remaining := Limit;
      D.Options := Options;
      D.Frames_Left := Options.Max_Frames;
      D.Blocks_Left := Options.Max_Blocks;
      D.CPU_Left := Options.Max_CPU_Time;
   end Restart;

   procedure Prepare (D : in out State; Capacity : Positive; Spare_Blocks : Boolean := False) is
   begin
      D.Limit := Capacity;
      --  Keep the advertised limit independent of scratch space.
      Heap_Bytes.Allocate (D.Owned, Capacity + (if Spare_Blocks then 2 * Block_Maximum else 0));
      Heap_Bytes.Allocate (D.Literal_Scratch, Block_Maximum);
      D.History := D.Owned.Data;
      Heap_Bytes.Finalize (D.Dict);
   end Prepare;

   procedure Initialize
     (D : in out State; Max_Window_Bytes : Positive; Max_Output_Bytes : Interfaces.Unsigned_64;
      Dictionary : Byte_Array; Status : out Status_Code;
      Options : Zstd_Options := (others => <>))
   is
   begin
      if Options.Max_Memory_Bytes < Zstd_Limits.Decoder (Max_Window_Bytes) then
         Status := Insufficient_Memory;
         return;
      end if;
      D.Explicit := Dictionary'Length > 0;
      D.Limit := Max_Window_Bytes;
      Restart (D, Max_Output_Bytes, Options);
      Zstd_Dictionaries.Parse (Dictionary, D.Info, Status);
      if Status /= Ok then
         return;
      end if;
      if Dictionary'Length > D.Info.Header then
         Heap_Bytes.Allocate (D.Dict, Natural'Min (D.Limit, Dictionary'Length - D.Info.Header));
         D.Dict.Data.all := Dictionary (Dictionary'Last - D.Dict.Data'Length + 1 .. Dictionary'Last);
      else
         Heap_Bytes.Finalize (D.Dict);
      end if;
   end Initialize;

   function Complete (D : State) return Boolean is
     (D.Seen and then D.Stage = (if D.Options.Magicless then Descriptor else Signature));

   procedure Process_Normalized
     (D : in out State; Data : Byte_Array; Output : out Byte_Array;
      Used : out Natural; Status : out Status_Code; Defer_Checksum : Boolean := False)
   is
      use type Heap_Bytes.Byte_Array_Access;
      use Ada.Execution_Time;
      Started : constant CPU_Time := (if D.Options.Max_CPU_Time > 0.0 then Clock else CPU_Time_First);
      function Stop_Now return Boolean is
        ((D.Options.Cancel /= null and then D.Options.Cancel.all)
         or else (D.Options.Max_CPU_Time > 0.0 and then Ada.Real_Time.To_Duration (Clock - Started) >= D.CPU_Left));
      Window renames D.Window;
      Next renames D.Next;
      Repeat_1 renames D.Repeats (1);
      Repeat_2 renames D.Repeats (2);
      Repeat_3 renames D.Repeats (3);
      Seq_Prev renames D.Seq_Prev;
      Huff_Prev renames D.Huff_Prev;
      Have_Huff renames D.Have_Huff;
      Oversized_Block, Short_Output : exception;
      --  Only the arena decoder can supply a partial destination for a
      --  compressed block. Speculative copies require a full block.
      Capacity : constant Natural := Natural'Min (Block_Maximum, Output'Length);

      procedure Emit (Bytes : Byte_Array) is
      begin
         if Bytes'Length > Block_Maximum - Used then
            raise Oversized_Block;
         elsif Bytes'Length > Capacity - Used then
            raise Short_Output;
         end if;
         Output (Used + 1 .. Used + Bytes'Length) := Bytes;
         Used := Used + Bytes'Length;
      end Emit;

      --  A single match can span a dictionary suffix, both sides of
      --  the history ring and a repeated pattern in the current block.
      procedure Copy_Match (Offset, Length : Positive; From_Dict : Natural; Result : in out Status_Code) is
         Left : Natural := Length;
         Dict_Left : Natural := From_Dict;
         Count, Start : Natural;
      begin
         if Length > Block_Maximum - Used then
            raise Oversized_Block;
         elsif Length > Capacity - Used then
            raise Short_Output;
         end if;
         --  A match contained entirely in the current block's existing
         --  output needs one copy. Keep the 4096-byte cancellation interval.
         if D.Options.Use_SIMD and then Offset <= Used and then Length <= Offset and then Length <= 4096 then
            Start := Used - Offset;
            Output (Used + 1 .. Used + Length) := Output (Start + 1 .. Start + Length);
            Used := Used + Length;
            return;
         end if;
         while Left > 0 loop
            if Left /= Length and then Stop_Now then
               Result := Cancelled;
               return;
            end if;
            Count := Natural'Min (Left, 4096);
            if Dict_Left > 0 then
               Count := Natural'Min (Count, Dict_Left);
               Start := D.Active'Last - Dict_Left + 1;
               Emit (D.Active (Start .. Start + (Count - 1)));
               Dict_Left := Dict_Left - Count;
            elsif Offset > Used then
               --  After the dictionary suffix the source is at most one
               --  window behind Next, so at most one wrap is needed.
               declare
                  Back : constant Positive := Offset - Used;
               begin
                  if Back > Next then
                     Start := (if D.Linear then D.Previous_End else Window) - (Back - Next);
                     Count := Natural'Min (Count, Back - Next);
                  else
                     Start := Next - Back;
                     Count := Natural'Min (Count, Back);
                  end if;
               end;
               Start := D.History'First + Start;
               Emit (D.History (Start .. Start + (Count - 1)));
            else
               if D.Options.Use_SIMD and then Count >= 16 then
                  Zstd_Bounds.Expand (Output, Used, Offset, Count);
               else
                  for I in 1 .. Count loop
                     Output (Used + I) := Output (Used - Offset + I);
                  end loop;
               end if;
               Used := Used + Count;
            end if;
            Left := Left - Count;
         end loop;
      end Copy_Match;

      procedure Decode_Block (Payload : Byte_Array; Status : out Status_Code);
      procedure Decode_Sequences
        (Data   : Byte_Array;
         Lits   : Byte_Array;
         Status : out Status_Code);

      ------------------------------------------------------------------------

      procedure Decode_Sequences
        (Data   : Byte_Array;
         Lits   : Byte_Array;
         Status : out Status_Code)
      is
         Cursor    : Natural := Data'First;
         Count     : Natural := 0;
         Lit_Taken : Natural := Lits'First;
      begin
         Status := Ok;

         if Data'Length = 0 then
            --  No sequences section at all: the literals are the whole block.
            Emit (Lits);
            return;
         end if;

         declare
            First : constant Natural := Natural (Data (Cursor));
         begin
            if First = 0 then
               Cursor := Cursor + 1;
               Emit (Lits);
               if Cursor <= Data'Last then
                  Status := Invalid_Block_Type;
               end if;
               return;

            elsif First < 128 then
               Count := First;
               Cursor := Cursor + 1;

            elsif First < 255 then
               if Cursor + 1 > Data'Last then
                  Status := Unexpected_End_Of_Input;
                  return;
               end if;
               Count :=
                 (First - 128) * 256 + Natural (Data (Cursor + 1));
               Cursor := Cursor + 2;

            else
               if Cursor + 2 > Data'Last then
                  Status := Unexpected_End_Of_Input;
                  return;
               end if;
               Count :=
                 Natural (Data (Cursor + 1))
                 + Natural (Data (Cursor + 2)) * 256
                 + 16#7F00#;
               Cursor := Cursor + 3;
            end if;
         end;

         if Cursor > Data'Last then
            Status := Unexpected_End_Of_Input;
            return;
         end if;

         --  One byte selects how each of the three symbol tables is described.
         declare
            Modes    : constant Natural := Natural (Data (Cursor));
            Lit_Mode : constant Mode_Kind :=
              Mode_Kind'Val ((Modes / 64) mod 4);
            Off_Mode : constant Mode_Kind :=
              Mode_Kind'Val ((Modes / 16) mod 4);
            Mat_Mode : constant Mode_Kind :=
              Mode_Kind'Val ((Modes / 4) mod 4);

            Current : Zstd_Dictionaries.Tables renames Seq_Prev;

            procedure Load
              (Mode        : Mode_Kind;
               Kind        : FSE.Field_Kind;
               Default     : FSE.Decode_Table;
               Max_Code    : Natural;
               Table       : in out FSE.Decode_Table;
               Status      : out Status_Code);

            procedure Load
              (Mode        : Mode_Kind;
               Kind        : FSE.Field_Kind;
               Default     : FSE.Decode_Table;
               Max_Code    : Natural;
               Table       : in out FSE.Decode_Table;
               Status      : out Status_Code) is
            begin
               Status := Ok;

               case Mode is
                  when Predefined =>
                     Table := Default;

                  when Single =>
                     --  A single symbol, given literally; every state emits it.
                     if Cursor > Data'Last then
                        Status := Unexpected_End_Of_Input;
                        return;
                     end if;
                     declare
                        Only   : constant Natural := Natural (Data (Cursor));
                        Counts : Tables.Count_Array (0 .. Max_Code) :=
                          [others => 0];
                     begin
                        if Only > Max_Code then
                           Status := Invalid_Huffman_Code;
                           return;
                        end if;
                        Counts (Only) := 1;
                        Cursor := Cursor + 1;
                        FSE.Build_Decode (Counts, 0, Table, Status, Kind);
                     end;

                  when Compressed_Table =>
                     declare
                        Counts    : Tables.Count_Array (0 .. Max_Code) :=
                          [others => 0];
                        Log       : Natural;
                        Last_Code : Natural;
                        Used      : Natural;
                     begin
                        FSE.Read_Counts
                          (Data      => Data,
                           First     => Cursor,
                           Max_Code  => Max_Code,
                           Counts    => Counts,
                           Log       => Log,
                           Last_Code => Last_Code,
                           Used      => Used,
                           Status    => Status);
                        if Status /= Ok then
                           return;
                        end if;
                        Cursor := Cursor + Used;
                        FSE.Build_Decode (Counts, Log, Table, Status, Kind);
                     end;

                  when Repeat =>
                     if not Current.Have then
                        Status := Invalid_Huffman_Code;
                     end if;
               end case;
            end Load;

         begin
            if Modes mod 4 /= 0 then
               Status := Invalid_Block_Type;
               return;
            end if;
            Cursor := Cursor + 1;

            Load (Lit_Mode, FSE.Literal_Length, Literal_Default, Tables.Max_Literal_Code, Current.Literal, Status);
            if Status /= Ok then
               return;
            end if;

            --  A described offset table may name codes up to 31, past the
            --  predefined table's 28; the codes that overflow are refused per
            --  sequence below.
            Load (Off_Mode, FSE.Offset_Code, Offset_Default, Max_Offset_Symbol, Current.Offset, Status);
            if Status /= Ok then
               return;
            end if;

            Load (Mat_Mode, FSE.Match_Length, Match_Default, Tables.Max_Match_Code, Current.Match, Status);
            if Status /= Ok then
               return;
            end if;

            Current.Have := True;

            if Cursor > Data'Last then
               Status := Unexpected_End_Of_Input;
               return;
            end if;

            --  The sequence bitstream runs to the end of the section.
            declare
               Stream : Byte_Array renames Data (Cursor .. Data'Last);
               R      : Stream_Bits.Backward_Reader;

               Lit_State : Natural;
               Off_State : Natural;
               Mat_State : Natural;
               Grouped : constant Boolean := D.Options.Use_SIMD and then Count >= 8
                 and then Capacity = Block_Maximum
                 and then not D.Isolated and then D.Options.Cancel = null and then D.Options.Max_CPU_Time = 0.0;
               --  Repacking costs one pass over the tables. Keep the
               --  ordinary loop when there are few sequences per state.
               Packed : constant Boolean := Grouped and then Count > 256
                 and then Count > FSE.State_Count (Current.Literal) + FSE.State_Count (Current.Match)
                   + FSE.State_Count (Current.Offset);
               Lookup : Action_Tables;
               Index : Positive := 1;
            begin
               Stream_Bits.Start (R, Stream, Status);
               if Status /= Ok then
                  return;
               end if;

               --  States are initialised literal, offset, match -- in that
               --  order, which is not the order they are then updated in.
               FSE.Init_Decode (Current.Literal, R, Stream, Lit_State, Status);
               if Status /= Ok then
                  return;
               end if;
               FSE.Init_Decode (Current.Offset, R, Stream, Off_State, Status);
               if Status /= Ok then
                  return;
               end if;
               FSE.Init_Decode (Current.Match, R, Stream, Mat_State, Status);
               if Status /= Ok then
                  return;
               end if;

               if Packed then
                  Prepare_Actions (Current.Literal, FSE.Literal_Length, Lookup.Literal);
                  Prepare_Actions (Current.Match, FSE.Match_Length, Lookup.Match);
                  Prepare_Actions (Current.Offset, FSE.Offset_Code, Lookup.Offset);
                  Lookup.Stage_Copies := D.Filled > 16 * 1_048_576 and then Distant_Offsets (Current.Offset);
               end if;
               while Index <= Count loop
                  if Index mod 256 = 0 and then Stop_Now then
                     Status := Cancelled;
                     return;
                  end if;
                  if Packed then
                     --  Low-bit-rate streams can still have many sequences
                     --  in their last word. Only load it when all eight
                     --  bytes belong to this stream.
                     if Stream_Bits.Remaining_Bits (R) >= 57
                       or else (Count - Index >= 32 and then Stream'Length >= 8)
                     then
                        if D.Linear then
                           Decode_Packed (Lookup, R, Stream, Lit_State, Mat_State, Off_State,
                                          Count, Index, D, Lits, Lit_Taken, D.History.all, Used, Next);
                        else
                           Decode_Packed (Lookup, R, Stream, Lit_State, Mat_State, Off_State,
                                          Count, Index, D, Lits, Lit_Taken, Output, Used, 0);
                        end if;
                     end if;
                  elsif Grouped then
                     if D.Linear then
                        Decode_Ordinary (Current, R, Stream, Lit_State, Mat_State, Off_State,
                                       Count, Index, D, Lits, Lit_Taken, D.History.all, Used, Next);
                     else
                        Decode_Ordinary (Current, R, Stream, Lit_State, Mat_State, Off_State,
                                       Count, Index, D, Lits, Lit_Taken, Output, Used, 0);
                     end if;
                  end if;
                  declare
                     Offset_Value, Match_Length, Lit_Length, Offset : Natural;
                     Lit_Code : constant Natural := FSE.Symbol (Current.Literal, Lit_State);
                     Off_Code : constant Natural := FSE.Symbol (Current.Offset, Off_State);
                     Mat_Code : constant Natural := FSE.Symbol (Current.Match, Mat_State);
                  begin
                     if Lit_Code > Tables.Max_Literal_Code
                       or else Mat_Code > Tables.Max_Match_Code
                       or else Off_Code > Max_Offset_Symbol
                     then
                        Status := Invalid_Huffman_Code;
                        return;
                     end if;

                     --  2 ** 31 overflows a Natural; no output reaches that
                     --  far back in any case.
                     if Off_Code > Max_Offset_Bits then
                        Status := Invalid_Distance;
                        return;
                     end if;

                     --  Extra bits are read offset first, then match, then
                     --  literal -- the reverse of how the codes were listed.
                     declare
                        Off_Extra, Mat_Extra, Lit_Extra : Natural;
                     begin
                        Stream_Bits.Read_Fields
                          (R, Stream, Off_Code, Tables.Match_Extra_Bits (Mat_Code),
                           Tables.Literal_Extra_Bits (Lit_Code), Off_Extra, Mat_Extra, Lit_Extra, Status);
                        if Status /= Ok then
                           return;
                        end if;
                        Offset_Value := 2 ** Off_Code + Off_Extra;
                        Match_Length := Tables.Match_Baseline (Mat_Code) + Mat_Extra;
                        Lit_Length := Tables.Literal_Baseline (Lit_Code) + Lit_Extra;
                     end;

                     --  Offsets 1 .. 3 name one of the three remembered
                     --  offsets rather than a literal distance, and a zero
                     --  literal length shifts which one they name.
                     if D.Isolated and then Offset_Value <= 3 then
                        Status := Invalid_Distance;
                        return;
                     end if;
                     if Offset_Value > 3 then
                        Offset := Offset_Value - 3;
                        Repeat_3 := Repeat_2;
                        Repeat_2 := Repeat_1;
                        Repeat_1 := Offset;
                     else
                        declare
                           Slot : Natural := Offset_Value;
                        begin
                           if Lit_Length = 0 then
                              Slot := Slot + 1;
                           end if;

                           case Slot is
                              when 1 =>
                                 Offset := Repeat_1;
                              when 2 =>
                                 Offset := Repeat_2;
                                 Repeat_2 := Repeat_1;
                                 Repeat_1 := Offset;
                              when 3 =>
                                 Offset := Repeat_3;
                                 Repeat_3 := Repeat_2;
                                 Repeat_2 := Repeat_1;
                                 Repeat_1 := Offset;
                              when 4 =>
                                 if Repeat_1 = 1 then
                                    Status := Invalid_Distance;
                                    return;
                                 end if;
                                 Offset := Repeat_1 - 1;
                                 Repeat_3 := Repeat_2;
                                 Repeat_2 := Repeat_1;
                                 Repeat_1 := Offset;
                              when others =>
                                 Status := Invalid_Distance;
                                 return;
                           end case;
                        end;
                     end if;

                     if Lit_Taken + Lit_Length - 1 > Lits'Last then
                        Status := Unexpected_End_Of_Input;
                        return;
                     end if;

                     --  The literals land first: a match may legitimately reach
                     --  back into them, so the offset can only be checked once
                     --  they are in place.
                     if Lit_Length > 0 then
                        if Lit_Length <= 8 and then Lit_Taken <= Lits'Last - 7 and then Used <= Capacity - 8 then
                           --  Only the declared literal prefix is committed.
                           Output (Used + 1 .. Used + 8) := Lits (Lit_Taken .. Lit_Taken + 7);
                           Used := Used + Lit_Length;
                        else
                           Emit (Lits (Lit_Taken .. Lit_Taken + Lit_Length - 1));
                        end if;
                        Lit_Taken := Lit_Taken + Lit_Length;
                     end if;

                     --  A match reaches back only into this frame's output:
                     --  an earlier frame is no part of its window.
                     --  Until the window fills, matches can start in the
                     --  dictionary, continue through history and overlap the
                     --  bytes just emitted. Dictionary positions precede zero.
                     if Offset = 0 or else Offset > D.Limit then
                        Status := Invalid_Distance;
                        return;
                     end if;
                     declare
                        Back : constant Integer := Offset - Used;
                        From_Dict : Natural := 0;
                     begin
                        if Back > D.Filled then
                           if D.Total + Interfaces.Unsigned_64 (Used) > D.Window_Size
                             or else D.Total /= Interfaces.Unsigned_64 (D.Filled)
                           then
                              Status := Invalid_Distance;
                              return;
                           end if;
                           From_Dict := Back - D.Filled;
                           if D.Active = null or else From_Dict > D.Active'Length then
                              Status := Invalid_Distance;
                              return;
                           end if;
                        elsif Offset > Window then
                           Status := Invalid_Distance;
                           return;
                        end if;
                        if D.Options.Use_SIMD and then Match_Length <= 16 and then Offset >= 16
                          and then Back <= 0 and then Used <= Capacity - 16
                        then
                           Output (Used + 1 .. Used + 16) := Output (1 - Back .. 16 - Back);
                           Used := Used + Match_Length;
                        else
                           Copy_Match (Offset, Match_Length, From_Dict, Status);
                        end if;
                        if Status /= Ok then
                           return;
                        end if;
                     end;

                     if Index < Count then
                        --  Updated literal, match, offset -- a different order
                        --  again from the initialisation.
                        FSE.Advance_Sequence
                          (Current.Literal, Current.Match, Current.Offset, R, Stream,
                           Lit_State, Mat_State, Off_State, Status);
                        if Status /= Ok then
                           return;
                        end if;
                     end if;
                  end;
                  Index := Index + 1;
               end loop;
               if not Stream_Bits.Exhausted (R) then
                  Status := Invalid_Block_Type;
                  return;
               end if;
            end;
         end;

         --  Whatever literals the sequences did not consume trail the block.
         Emit (Lits (Lit_Taken .. Lits'Last));
      end Decode_Sequences;

      ------------------------------------------------------------------------

      procedure Decode_Block (Payload : Byte_Array; Status : out Status_Code) is
         Size   : constant Natural := Payload'Length;
         Cursor : Natural := Payload'First;
         Stop   : constant Natural := Payload'Last;
      begin
         Status := Ok;

         --  A compressed block holds at least its literals header; an empty one
         --  is corrupt, and would otherwise be read past its end.
         if Size = 0 then
            Status := Invalid_Block_Type;
            return;
         end if;

         --  Literals section.
         declare
            Header    : constant Natural := Natural (Payload (Cursor));
            Kind      : constant Natural := Header mod 4;
            Format    : constant Natural := (Header / 4) mod 4;
            Regen     : Natural := 0;
            Comp_Size : Natural := 0;
            Streams   : Natural := 1;

            procedure Decode_Literals (Lits : out Byte_Array) is
               Section : Byte_Array renames
                 Payload (Cursor .. Cursor + Comp_Size - 1);
               Used    : Natural := 0;
            begin
               if Kind = 1 then
                  Lits := [others => Payload (Cursor)];
                  Decode_Sequences (Payload (Cursor + 1 .. Stop), Lits, Status);
                  return;
               end if;
               if Kind = 2 then
                  Huffman.Read_Table
                    (Section, Section'First, Huff_Prev, Used, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  Have_Huff := True;
               elsif not Have_Huff then
                  Status := Invalid_Huffman_Code;
                  return;
               end if;

               declare
                  Body_First : constant Natural :=
                    Section'First + Used;
               begin
                  if Body_First > Section'Last then
                     Status := Unexpected_End_Of_Input;
                     return;
                  end if;

                  if Streams = 1 then
                     Huffman.Decode_Stream
                       (Huff_Prev,
                        Section (Body_First .. Section'Last),
                        Lits, Status);
                     if Status /= Ok then
                        return;
                     end if;
                  else
                     --  Four streams, preceded by a jump table giving the
                     --  first three compressed sizes.
                     if Body_First + 5 > Section'Last then
                        Status := Unexpected_End_Of_Input;
                        return;
                     end if;

                     declare
                        S1 : constant Natural :=
                          Natural (Read_LE (Section, Body_First, 2));
                        S2 : constant Natural :=
                          Natural (Read_LE (Section, Body_First + 2, 2));
                        S3 : constant Natural :=
                          Natural (Read_LE (Section, Body_First + 4, 2));
                        Start : constant Natural := Body_First + 6;
                        Total : constant Natural :=
                          Section'Last - Start + 1;
                        S4    : Integer;

                     begin
                        S4 := Total - S1 - S2 - S3;
                        if S4 < 0 then
                           Status := Unexpected_End_Of_Input;
                           return;
                        end if;

                        Huffman.Decode_Four
                          (Huff_Prev, Section (Start .. Section'Last), [S1, S2, S3, S4], Lits, Status,
                           D.Options.Use_SIMD);
                        if Status /= Ok then
                           return;
                        end if;
                     end;
                  end if;
               end;

               Cursor := Cursor + Comp_Size;
               Decode_Sequences
                 (Payload (Cursor .. Stop), Lits, Status);
            end Decode_Literals;

            --  The arena contract forbids allocation. Isolate its bounded
            --  block scratch so ordinary decoding never reserves this frame.
            procedure Arena_Literals with No_Inline;
            procedure Arena_Literals is
               Lits : Byte_Array (1 .. Regen);
            begin
               Decode_Literals (Lits);
            end Arena_Literals;

            procedure With_Literals is
               subtype Literal_Buffer is Byte_Array (1 .. Regen);
               procedure Borrow (Bytes : out Literal_Buffer) is
               begin
                  Decode_Literals (Bytes);
               end Borrow;
            begin
               if D.Arena_Mode then
                  --  The history ring grows from its first byte. A free
                  --  suffix remains untouched until this block commits.
                  if Regen > 0 and then Regen <= D.History'Length - D.Filled then
                     Borrow (D.History (D.History'Last - (Regen - 1) .. D.History'Last));
                  else
                     Arena_Literals;
                  end if;
               else
                  if D.Literal_Scratch.Data = null then
                     Heap_Bytes.Allocate (D.Literal_Scratch, Block_Maximum);
                  end if;
                  Decode_Literals (D.Literal_Scratch.Data (1 .. Regen));
               end if;
            end With_Literals;
         begin
            case Kind is
               when 0 | 1 =>
                  --  Raw or single-byte-run literals.
                  case Format is
                     when 0 | 2 =>
                        Regen := Header / 8;
                        Cursor := Cursor + 1;
                     when 1 =>
                        if Cursor + 1 > Stop then
                           Status := Unexpected_End_Of_Input;
                           return;
                        end if;
                        Regen :=
                          (Header / 16)
                          + Natural (Payload (Cursor + 1)) * 16;
                        Cursor := Cursor + 2;
                     when others =>
                        if Cursor + 2 > Stop then
                           Status := Unexpected_End_Of_Input;
                           return;
                        end if;
                        Regen :=
                          (Header / 16)
                          + Natural (Payload (Cursor + 1)) * 16
                          + Natural (Payload (Cursor + 2)) * 4_096;
                        Cursor := Cursor + 3;
                  end case;

                  if Regen > Block_Maximum then
                     Status := Invalid_Block_Type;
                     return;
                  end if;

                  if Kind = 0 then
                     if Cursor + Regen - 1 > Stop then
                        Status := Unexpected_End_Of_Input;
                        return;
                     end if;
                     Decode_Sequences
                       (Payload (Cursor + Regen .. Stop), Payload (Cursor .. Cursor + Regen - 1), Status);
                  else
                     if Cursor > Stop then
                        Status := Unexpected_End_Of_Input;
                        return;
                     end if;
                     With_Literals;
                  end if;
                  return;

               when 2 | 3 =>
                  --  Huffman-coded literals; kind 3 reuses the previous tree.
                  case Format is
                     when 0 | 1 =>
                        if Cursor + 2 > Stop then
                           Status := Unexpected_End_Of_Input;
                           return;
                        end if;
                        declare
                           Raw : constant Natural :=
                             Natural (Read_LE (Payload, Cursor, 3));
                        begin
                           Regen := (Raw / 16) mod 1_024;
                           Comp_Size := (Raw / 16_384) mod 1_024;
                        end;
                        Streams := (if Format = 0 then 1 else 4);
                        Cursor := Cursor + 3;

                     when 2 =>
                        if Cursor + 3 > Stop then
                           Status := Unexpected_End_Of_Input;
                           return;
                        end if;
                        declare
                           --  Bit 31 belongs to the compressed size.
                           Raw : constant Interfaces.Unsigned_64 := Read_LE (Payload, Cursor, 4);
                        begin
                           Regen := Natural ((Raw / 16) mod 16_384);
                           Comp_Size := Natural (Raw / 262_144);
                        end;
                        Streams := 4;
                        Cursor := Cursor + 4;

                     when others =>
                        if Cursor + 4 > Stop then
                           Status := Unexpected_End_Of_Input;
                           return;
                        end if;
                        declare
                           Raw : constant Interfaces.Unsigned_64 :=
                             Read_LE (Payload, Cursor, 5);
                        begin
                           Regen :=
                             Natural
                               (Interfaces.Shift_Right (Raw, 4)
                                mod 262_144);
                           Comp_Size :=
                             Natural
                               (Interfaces.Shift_Right (Raw, 22)
                                mod 262_144);
                        end;
                        Streams := 4;
                        Cursor := Cursor + 5;
                  end case;

                  if Regen > Block_Maximum then
                     Status := Invalid_Block_Type;
                     return;
                  end if;

                  if Cursor + Comp_Size - 1 > Stop then
                     Status := Unexpected_End_Of_Input;
                     return;
                  end if;

                  With_Literals;

               when others =>
                  Status := Invalid_Block_Type;
                  return;
            end case;
         end;
      end Decode_Block;

      procedure Await_Field (Stage : Phase; Size : Natural) is
      begin
         D.Stage := Stage;
         D.Need := Size;
      end Await_Field;

      procedure Skip_Next is
      begin
         if D.Skip = 0 then
            Await_Field (Signature, 4);
         else
            Await_Field (Skip_Data, Natural (Interfaces.Unsigned_64'Min (D.Skip, 131_072)));
         end if;
      end Skip_Next;

      Cursor : Natural := Data'First;

      function Field (Width : Natural) return Interfaces.Unsigned_64 is
         Value : constant Interfaces.Unsigned_64 := Read_LE (Data, Cursor, Width);
      begin
         Cursor := Cursor + Width;
         return Value;
      end Field;
   begin
      Used := 0;
      Status := Ok;
      if D.Options.Cancel /= null and then D.Options.Cancel.all then
         Status := Cancelled;
         return;
      end if;
      if D.Stage = Signature or else (D.Options.Magicless and then D.Stage = Descriptor) then
         if D.Frames_Left = 0 then
            Status := Cancelled;
            return;
         end if;
         D.Frames_Left := D.Frames_Left - 1;
         D.Seen := True;
      elsif D.Stage = Block_Header then
         if D.Blocks_Left = 0 then
            Status := Cancelled;
            return;
         end if;
         D.Blocks_Left := D.Blocks_Left - 1;
      end if;
      case D.Stage is
         when Signature =>
            declare
               Code : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Field (4));
            begin
               if (Code and 16#FFFF_FFF0#) = Skip_Magic_Low then
                  Await_Field (Skip_Size, 4);
               elsif Code = Magic then
                  Await_Field (Descriptor, 1);
               else
                  Status := Invalid_Header;
               end if;
            end;
         when Skip_Size =>
            D.Skip := Field (4);
            Skip_Next;
         when Skip_Data =>
            D.Skip := D.Skip - Interfaces.Unsigned_64 (Data'Length);
            Skip_Next;
         when Descriptor =>
            declare
               Code : constant Natural := Natural (Field (1));
            begin
               if (Code / 8) mod 2 = 1 then
                  Status := Invalid_Header;
                  return;
               end if;
               D.Single := (Code / 32) mod 2 = 1;
               D.Check := (Code / 4) mod 2 = 1;
               D.Width := (if Code < 64 then Boolean'Pos (D.Single) else 2 ** (Code / 64));
               D.ID_Size := (case Code mod 4 is when 3 => 4, when others => Code mod 4);
               Await_Field (Frame_Header, Boolean'Pos (not D.Single) + D.Width + D.ID_Size);
            end;
         when Frame_Header =>
            if not D.Single then
               declare
                  Code : constant Natural := Natural (Field (1));
                  Base : constant Interfaces.Unsigned_64 := 2 ** (10 + Code / 8);
               begin
                  D.Window_Size := Base + Base / 8 * Interfaces.Unsigned_64 (Code mod 8);
               end;
            end if;
            declare
               ID : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Field (D.ID_Size));
            begin
               D.Active := D.Dict.Data;
               if not D.Explicit then
                  if D.Options.Dictionaries.Head /= null then
                     Zstd_Dictionaries.Resolve (D.Options.Dictionaries, ID, False, D.Info, D.Active);
                     if D.Info.ID /= ID then
                        Status := Unsupported_Preset_Dictionary;
                        return;
                     elsif ID = 0 and then not D.Info.Sequences.Have then
                        declare

                        begin
                           if D.Active = null then
                              D.Active := D.Dict.Data;
                           end if;
                        end;
                     end if;
                  else
                     D.Info := (others => <>);
                  end if;
               end if;
               if ID /= 0 and then ID /= D.Info.ID then
                  Status := Unsupported_Preset_Dictionary;
                  return;
               end if;
            end;
            D.Expected := Field (D.Width);
            if D.Width = 2 then
               D.Expected := D.Expected + 256;
            end if;
            if D.Expected > D.Remaining then
               Status := Insufficient_Memory;
               return;
            end if;
            if D.Single then
               D.Window_Size := D.Expected;
            end if;
            Window := Natural (Interfaces.Unsigned_64'Min (D.Window_Size, Interfaces.Unsigned_64 (D.Limit)));
            D.Filled := 0;
            Next := 0;
            D.Previous_End := 0;
            D.Total := 0;
            D.Repeats := D.Info.Repeats;
            Seq_Prev := D.Info.Sequences;
            Have_Huff := Seq_Prev.Have;
            if Have_Huff then
               Huff_Prev := D.Info.Literals;
            end if;
            Zstd_XXH64.Reset (D.Hash);
            Await_Field (Block_Header, 3);
         when Block_Header =>
            declare
               Header : constant Natural := Natural (Field (3));
            begin
               D.Last := Header mod 2 = 1;
               D.Kind := (Header / 2) mod 4;
               D.Size := Header / 8;
               if D.Size > Block_Maximum or else Interfaces.Unsigned_64 (D.Size) > D.Window_Size
                 or else D.Kind = 3
               then
                  Status := Invalid_Block_Type;
                  return;
               end if;
               Await_Field (Block_Data, (if D.Kind = 1 then 1 else D.Size)
                            + (if D.Last and then D.Check then 4 else 0));
            end;
         when Block_Data =>
            if D.Kind /= 2 and then D.Size > Capacity then
               Status := Insufficient_Memory;
               return;
            end if;
            case D.Kind is
               when 0 =>
                  Output (1 .. D.Size) := Data (Cursor .. Cursor + D.Size - 1);
                  Used := D.Size;
               when 1 =>
                  Output (1 .. D.Size) := [others => Data (Cursor)];
                  Used := D.Size;
               when others =>
                  Decode_Block (Data (Cursor .. Cursor + D.Size - 1), Status);
                  if Status /= Ok then
                     return;
                  end if;
            end case;
            if Interfaces.Unsigned_64 (Used) > D.Window_Size then
               Status := Invalid_Block_Type;
               return;
            end if;
            if Interfaces.Unsigned_64 (Used) > D.Remaining then
               Status := Insufficient_Memory;
               return;
            end if;
            D.Remaining := D.Remaining - Interfaces.Unsigned_64 (Used);
            D.Total := D.Total + Interfaces.Unsigned_64 (Used);
            if D.Width > 0 and then (D.Total > D.Expected or else (D.Last and then D.Total /= D.Expected)) then
               Status := Invalid_Block_Type;
               return;
            end if;
            pragma Assert (not Defer_Checksum or else (D.Check and then not D.Last));
            if D.Check and then not Defer_Checksum then
               Zstd_XXH64.Update (D.Hash, Output (1 .. Used));
               if D.Last and then Read_LE (Data, Data'Last - 3, 4) /=
                 (Zstd_XXH64.Digest (D.Hash) and 16#FFFF_FFFF#)
               then
                  Status := Invalid_Checksum;
                  return;
               end if;
            end if;
            if D.Last then
               if D.Options.Magicless then
                  Await_Field (Descriptor, 1);
               else
                  Await_Field (Signature, 4);
               end if;
            else
               if D.Linear then
                  Next := Next + Used;
                  D.Filled := Natural'Min (D.Filled + Used, Window);
               elsif Used > 0 and then Window > 0 then
                  declare
                     Keep : constant Positive := Positive'Min (Used, Window);
                     Required : constant Natural := Zstd_Bounds.Filled_After (D.Filled, Keep, Window);
                     First : constant Positive := Positive'Min (Window - Next, Keep);
                  begin
                     if D.History = null or else D.History'Length < Required then
                        declare
                           Old : Heap_Bytes.Holder;
                        begin
                           Old.Data := D.Owned.Data;
                           D.Owned.Data := null;
                           D.History := null;
                           Heap_Bytes.Allocate
                             (D.Owned, Natural'Max
                                (Required, D.Filled +
                                   Natural'Min (Window - D.Filled, Natural'Max (D.Filled, 524_288))));
                           D.History := D.Owned.Data;
                           if D.Filled > 0 then
                              D.History (1 .. D.Filled) := Old.Data (1 .. D.Filled);
                           end if;
                        end;
                     end if;
                     declare
                        Base : constant Natural := D.History'First;
                     begin
                        D.History (Base + Next .. Base + (Next + First - 1)) :=
                          Output (Used - Keep + 1 .. Used - Keep + First);
                        if First < Keep then
                           D.History (Base .. Base + (Keep - First - 1)) := Output (Used - Keep + First + 1 .. Used);
                        end if;
                     end;
                     D.Filled := Required;
                     Next := Zstd_Bounds.Advance (Next, Keep, Window);
                  end;
               end if;
               Await_Field (Block_Header, 3);
            end if;
      end case;
   exception
      when Short_Output =>
         Status := Insufficient_Memory;
      when Oversized_Block | Constraint_Error =>
         Status := Invalid_Block_Type;
   end Process_Normalized;

   --  Slide the input view to 1-based indices without copying the field.
   --  Payload readers may advance their cursor one byte past the last byte.
   procedure Process_Field
     (D : in out State; Data : Byte_Array; Output : out Byte_Array;
      Used : out Natural; Status : out Status_Code; Defer_Checksum : Boolean := False)
   is
      subtype Field_Bytes is Byte_Array (1 .. Data'Length);
      procedure Apply (Bytes : Field_Bytes) is
      begin
         Process_Normalized (D, Bytes, Output, Used, Status, Defer_Checksum);
      end Apply;
   begin
      Apply (Data);
   end Process_Field;

   procedure Step
     (D : in out State; Data : Byte_Array; Output : out Byte_Array;
      Used : out Natural; Status : out Status_Code)
   is
      use Ada.Execution_Time;
      Started : CPU_Time;
   begin
      if D.Options.Max_CPU_Time > 0.0 then
         Started := Clock;
      end if;
      Process_Field (D, Data, Output, Used, Status);
      if D.Options.Max_CPU_Time > 0.0 then
         D.CPU_Left := D.CPU_Left - Ada.Real_Time.To_Duration (Clock - Started);
         if D.CPU_Left <= 0.0 then
            Status := Cancelled;
         end if;
      end if;
   end Step;

   --  Use contiguous history for a complete frame or stay on the
   --  ring for that frame. Prepared workspaces must never grow here.
   function Block_Start (D : in out State; Grow : Boolean) return Natural is
   begin
      D.Linear := False;
      if D.Stage /= Block_Data or else not D.Options.Use_SIMD or else (D.Last and then D.Filled = 0)
        or else D.Window > 8 * 1_048_576
        or else (D.Window > 4 * 1_048_576 and then D.Expected < Interfaces.Unsigned_64 (D.Window))
      then
         return 0;
      end if;
      declare
         Capacity : constant Positive := D.Window + 2 * Block_Maximum;
      begin
         if D.History = null or else D.History'Length < Capacity then
            if not Grow then
               return 0;
            end if;
            Heap_Bytes.Allocate (D.Owned, Capacity);
            D.History := D.Owned.Data;
         end if;
      end;
      --  Keep the active span tied to this frame's window even in
      --  a larger workspace. One spare block protects old sources
      --  from speculative copies, the other fits the next block.
      if D.Next > D.Window + Block_Maximum then
         pragma Assert (D.Next >= D.Window + Block_Maximum);
         D.Previous_End := D.Next;
         D.Next := 0;
      end if;
      D.Linear := True;
      return D.Next + 1;
   end Block_Start;

   procedure Output_Step
     (D : in out State; Data : Byte_Array; Fallback : out Byte_Array;
      Output : in out Byte_Array; Written : in out Natural;
      Start, Pending : out Natural; Status : out Status_Code; Hash_On_Drain : access Boolean := null)
   is
      --  Compressed sequences can use the entire block for speculative
      --  copies. Raw and repeated-byte blocks write exactly Size bytes.
      Capacity : constant Natural := (if D.Kind = 2 then Block_Maximum else D.Size);
      subtype Block_Buffer is Byte_Array (1 .. Capacity);
      procedure Decode_Into (Buffer : out Block_Buffer) is
      begin
         Step (D, Data, Buffer, Pending, Status);
      end Decode_Into;
   begin
      if Hash_On_Drain /= null then
         Hash_On_Drain.all := False;
      end if;
      --  A final raw or repeated-byte block neither reads nor extends
      --  history. All other blocks keep the frame's history layout.
      if D.Stage = Block_Data and then D.Last and then D.Kind /= 2 then
         D.Linear := False;
         Start := 0;
      else
         Start := Block_Start (D, False);
      end if;
      if Start > 0 then
         --  For nonfinal blocks, combine the hash and output copy.
         --  Keep tiny drains on the inline path by hashing up front.
         --  Final blocks must pass checksum validation before delivery.
         --  Keep timed decoding in Step so its budget covers the hash.
         if D.Check and then not D.Last and then D.Options.Max_CPU_Time = 0.0
           and then Capacity > 0
           and then (Capacity <= Output'Length - Written
                     or else (Hash_On_Drain /= null and then Output'Length - Written >= 256))
         then
            Process_Field (D, Data, Block_Buffer (D.History (Start .. Start + (Capacity - 1))), Pending, Status,
                           Defer_Checksum => True);
            if Status = Ok and then Pending > Output'Length - Written then
               Hash_On_Drain.all := True;
            elsif Status = Ok and then Pending > 0 then
               Zstd_XXH64.Update_Copy
                 (D.Hash, D.History (Start .. Start + (Pending - 1)),
                  Output (Output'First + Written .. Output'First + (Written + Pending - 1)));
               Written := Written + Pending;
               Pending := 0;
            end if;
         else
            Decode_Into (D.History (Start .. Start + (Capacity - 1)));
         end if;
      elsif D.Stage = Block_Data and then Capacity > 0 and then Capacity <= Output'Length - Written
        and then Interfaces.Unsigned_64 (Capacity) <= D.Remaining
      then
         Decode_Into (Output (Output'First + Written .. Output'First + (Written + Capacity - 1)));
         if Status = Ok then
            Written := Written + Pending;
         end if;
         Pending := 0;
      else
         Step (D, Data, Fallback, Pending, Status);
      end if;
   end Output_Step;

   procedure Drain_Checked (D : in out State; First : Positive; Part : out Byte_Array) is
   begin
      Zstd_XXH64.Update_Copy (D.Hash, D.History (First .. First + (Part'Length - 1)), Part);
   end Drain_Checked;

   procedure Stream_Step
     (D : in out State; Data : Byte_Array; Fallback : out Byte_Array;
      Start, Used : out Natural; Status : out Status_Code)
   is
      Empty : Byte_Array (1 .. 0);
      Written : Natural := 0;
   begin
      Output_Step (D, Data, Fallback, Empty, Written, Start, Used, Status);
   end Stream_Step;

   procedure Isolated_Block
     (Source : Byte_Array; Header : Natural; Window : Interfaces.Unsigned_64; Limit : Positive;
      SIMD : Boolean; Plain : out Byte_Array; Used : out Natural; Status : out Status_Code)
   is
      D : State;
   begin
      --  No previous tables, offsets, dictionary or history are available.
      D.Isolated := True;
      D.Stage := Block_Data;
      D.Kind := Header / 2 mod 4;
      D.Size := Header / 8;
      D.Options.Use_SIMD := SIMD;
      D.Last := True;
      D.Window_Size := Window;
      D.Window := Natural (Interfaces.Unsigned_64'Min (Window, Interfaces.Unsigned_64 (Limit)));
      D.Limit := Limit;
      D.Remaining := Interfaces.Unsigned_64 (Block_Maximum);
      Process_Field (D, Source, Plain, Used, Status);
   end Isolated_Block;

   procedure Inspect
     (Input : Byte_Array;
      Info : out Zstd_Frame_Info;
      Status : out Status_Code;
      Magicless : Boolean := False;
      Header_Only : Boolean := False)
   is
      subtype U64 is Interfaces.Unsigned_64;
      Cursor : Natural := 0;
      Truncated : exception;

      procedure Skip_Bytes (Count : U64) is
      begin
         if Count > U64 (Input'Length - Cursor) then
            raise Truncated;
         end if;
         Cursor := Cursor + Natural (Count);
      end Skip_Bytes;

      function Take (Count : Natural) return U64 is
         Start : constant Natural := Cursor;
      begin
         Skip_Bytes (U64 (Count));
         return (if Count = 0 then 0 else Read_LE (Input, Input'First + Start, Count));
      end Take;

      Code, Width : Natural;
      Single : Boolean;
   begin
      Info := (others => <>);
      Status := Invalid_Header;
      if not Magicless then
         declare
            ID : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Take (4));
         begin
            if (ID and 16#FFFF_FFF0#) = Skip_Magic_Low then
               Info.Header_Size := 8;
               Info.Skippable := True;
               Info.Size_Known := True;
               declare
                  Size : constant U64 := Take (4);
               begin
                  if Header_Only then
                     Status := Ok;
                     return;
                  end if;
                  Skip_Bytes (Size);
               end;
               Info.Frame_Size := Cursor;
               Status := Ok;
               return;
            elsif ID /= Magic then
               return;
            end if;
         end;
      end if;
      Code := Natural (Take (1));
      if Code / 8 mod 2 /= 0 then
         return;
      end if;
      Single := Code / 32 mod 2 = 1;
      Info.Has_Checksum := Code / 4 mod 2 = 1;
      Width := (if Code < 64 then Boolean'Pos (Single) else 2 ** (Code / 64));
      if not Single then
         declare
            W : constant Natural := Natural (Take (1));
            Base : constant U64 := 2 ** (10 + W / 8);
         begin
            Info.Window_Size := Base + Base / 8 * U64 (W mod 8);
         end;
      end if;
      Info.Dictionary_ID := Interfaces.Unsigned_32 (Take (if Code mod 4 = 3 then 4 else Code mod 4));
      Info.Size_Known := Width > 0;
      Info.Content_Size := Take (Width) + (if Width = 2 then 256 else 0);
      if Single then
         Info.Window_Size := Info.Content_Size;
      end if;
      Info.Header_Size := Cursor;
      if Header_Only then
         Status := Ok;
         return;
      end if;
      loop
         declare
            Header : constant Natural := Natural (Take (3));
            Kind : constant Natural := Header / 2 mod 4;
         begin
            if Kind = 3 or else Header / 8 > Block_Maximum or else U64 (Header / 8) > Info.Window_Size
              or else (Kind = 2 and then Header / 8 = 0)
            then
               Status := Invalid_Block_Type;
               return;
            end if;
            Skip_Bytes (if Kind = 1 then 1 else U64 (Header / 8));
            Info.Block_Count := Info.Block_Count + 1;
            exit when Header mod 2 = 1;
         end;
      end loop;
      if Info.Has_Checksum then
         Skip_Bytes (4);
      end if;
      Info.Frame_Size := Cursor;
      Status := Ok;
   exception
      when Truncated =>
         Status := Unexpected_End_Of_Input;
   end Inspect;

   procedure Decode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Window_Bytes : Positive;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>);
      Budget : access Zstd_Options := null;
      Coverage : access Edge_Set := null)
   is
      D : State;
      use type Heap_Bytes.Byte_Array_Access;
      Source, Target : Heap_Bytes.Holder;
      Taken, Count, Used : Natural;
      Continue : Boolean := True;
      Start : Natural;
      subtype Block_Buffer is Byte_Array (1 .. Block_Maximum);
      procedure Decode_Into (Buffer : out Block_Buffer) is
      begin
         Step (D, Source.Data (1 .. Taken), Buffer, Used, Status);
      end Decode_Into;
   begin
      Initialize (D, Max_Window_Bytes, Max_Output_Bytes, Dictionary, Status, Options);
      if Status /= Ok then
         return;
      end if;
      Heap_Bytes.Allocate (Source, Block_Maximum + 4);
      loop
         Taken := 0;
         while Taken < D.Need loop
            Read (Source.Data (Taken + 1 .. D.Need), Count);
            if Count > D.Need - Taken then
               raise Status_Error with "Zstandard read exceeds buffer";
            elsif Count = 0 then
               if Taken /= 0 or else not Complete (D) then
                  Status := Unexpected_End_Of_Input;
               end if;
               return;
            end if;
            Taken := Taken + Count;
         end loop;
         declare
            Before : constant Phase := D.Stage;
         begin
            Start := Block_Start (D, True);
            if Start > 0 then
               Decode_Into (D.History (Start .. Start + Block_Maximum - 1));
            elsif Before = Block_Data then
               if Target.Data = null then
                  Heap_Bytes.Allocate (Target, Block_Maximum);
               end if;
               Step (D, Source.Data (1 .. Taken), Target.Data.all, Used, Status);
            else
               --  Headers and skippable fields never produce output.
               declare
                  Empty : Byte_Array (1 .. 0);
               begin
                  Step (D, Source.Data (1 .. Taken), Empty, Used, Status);
               end;
            end if;
            if Coverage /= null then
               --  Track state transitions, error exits and block branches
               --  separately, including table reuse in compressed blocks.
               Coverage (Phase'Pos (Before) * 8 + Phase'Pos (D.Stage)) := True;
               Coverage (64 + Phase'Pos (Before) * 128 + Status_Code'Pos (Status)) := True;
               if Before = Block_Data then
                  Coverage (1024 + D.Kind * 128 + Status_Code'Pos (Status)) := True;
                  Coverage (1536 + Boolean'Pos (D.Last) * 8 + Boolean'Pos (D.Have_Huff) * 4
                            + Boolean'Pos (D.Seq_Prev.Have) * 2 + Boolean'Pos (D.Check)) := True;
               end if;
            end if;
         end;
         if Budget /= null then
            Budget.Max_Blocks := D.Blocks_Left;
            Budget.Max_Frames := D.Frames_Left;
            Budget.Max_CPU_Time := D.CPU_Left;
         end if;
         exit when Status /= Ok;
         if Used > 0 then
            if D.Linear then
               Consumer (D.History (Start .. Start + Used - 1), Continue);
            else
               Consumer (Target.Data (1 .. Used), Continue);
            end if;
            exit when not Continue;
         end if;
      end loop;
   end Decode_Stream;

   procedure Decode_Frame
     (Input : Byte_Array; Output : in out Heap_Bytes.Holder;
      Limit, Max_Window_Bytes : Natural; Dictionary : Byte_Array; Options : Zstd_Options;
      Written : out Natural; Status : out Status_Code)
   is
      use type Heap_Bytes.Byte_Array_Access;
      D : State;
      Taken, Used : Natural := 0;
      subtype Block_Buffer is Byte_Array (1 .. Block_Maximum);

      procedure Apply (Field : Byte_Array; Block : out Block_Buffer) is
      begin
         Step (D, Field, Block, Used, Status);
      end Apply;
   begin
      Written := 0;
      Initialize (D, Max_Window_Bytes, Interfaces.Unsigned_64 (Limit), Dictionary, Status, Options);
      if Status /= Ok then
         return;
      end if;
      if Output.Data = null or else Output.Data'Length < Limit + Block_Maximum then
         Heap_Bytes.Allocate (Output, Limit + Block_Maximum);
      end if;
      D.History := Output.Data;
      D.Linear := True;
      loop
         declare
            N : constant Natural := Needed (D);
         begin
            if N > Input'Length - Taken then
               Status := Unexpected_End_Of_Input;
               return;
            end if;
            Apply (Input (Input'First + Taken .. Input'First + Taken + N - 1),
                   Output.Data (Written + 1 .. Written + Block_Maximum));
            if Status /= Ok then
               return;
            end if;
            Taken := Taken + N;
            Written := Written + Used;
            exit when Complete (D);
         end;
      end loop;
      if Taken /= Input'Length then
         Status := Invalid_Block_Type;
      end if;
   end Decode_Frame;

   function Decode
     (Payload : Byte_Array;
      Status  : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Window_Bytes : Positive := Natural'Last;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>);
      Coverage : access Edge_Set := null) return Byte_Array
   is
      subtype U64 is Interfaces.Unsigned_64;
      Limit : constant U64 := U64'Min
        (U64'Min (Max_Output_Bytes, U64 (Natural'Last)), Zstd_Limits.Output_Limit (Options, Max_Window_Bytes, 1));
      Output : Zstd_Output.Buffer (Natural (Limit));
      Taken  : Natural := 0;

      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Payload'Length - Taken);
         if Count > 0 then
            Bytes (Bytes'First .. Bytes'First + Count - 1) :=
              Payload (Payload'First + Taken .. Payload'First + (Taken + Count - 1));
            Taken := Taken + Count;
         end if;
      end Read;

      procedure Collect (Bytes : Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
      begin
         Output.Append (Bytes);
      end Collect;
   begin
      Decode_Stream (Read'Access, Collect'Access, Max_Window_Bytes, Status, Limit,
                     Dictionary, Options, Coverage => Coverage);
      if Status /= Ok then
         return [1 .. 0 => 0];
      end if;
      return Output.Result;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
   end Decode;

   procedure Zstd_Decompress_Arena
     (Input : Byte_Array; Output : out Byte_Array; Arena : aliased in out Byte_Array;
      Produced : out Natural; Status : out Status_Code; Options : Zstd_Options := (others => <>))
   is
      D : State;
      Taken, Written, Used : Natural := 0;
      subtype U64 is Interfaces.Unsigned_64;

      procedure Apply (Field : Byte_Array) is
         Capacity : constant Natural :=
           (if D.Stage /= Block_Data then 0
            else Natural'Min (Output'Length - Written, (if D.Kind = 2 then Block_Maximum else D.Size)));
         subtype Block_Buffer is Byte_Array (1 .. Capacity);
         procedure Direct (Block : out Block_Buffer) is
         begin
            Step (D, Field, Block, Used, Status);
         end Direct;
         Empty : Byte_Array (1 .. 0);
      begin
         if Capacity = 0 then
            Step (D, Field, Empty, Used, Status);
         else
            Direct (Output (Output'First + Written .. Output'First + (Written + Capacity - 1)));
         end if;
      end Apply;
   begin
      Produced := 0;
      if Arena'Length = 0 or else U64 (Arena'Length) + U64 (D'Size / 8 + Block_Maximum) > Options.Max_Memory_Bytes then
         Status := Insufficient_Memory;
         return;
      end if;
      D.Limit := Arena'Length;
      --  D is local to this call and does not escape.
      D.Arena_Mode := True;
      D.History := Arena'Unchecked_Access;
      Restart (D, Output'Length, Options);
      loop
         declare
            N : constant Natural := Needed (D);
         begin
            if N > Input'Length - Taken then
               Status := Unexpected_End_Of_Input;
               return;
            elsif N = 0 then
               Apply ([]);
            else
               Apply (Input (Input'First + Taken .. Input'First + (Taken + N - 1)));
            end if;
            if Status /= Ok then
               return;
            end if;
            Taken := Taken + N;
            Written := Written + Used;
            exit when Taken = Input'Length and then Complete (D);
         end;
      end loop;
      Produced := Written;
   end Zstd_Decompress_Arena;
end Zlib.Zstd_Decoder;
