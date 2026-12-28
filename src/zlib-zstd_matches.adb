with System;
with Ada.Unchecked_Conversion;
with Ada.Unchecked_Deallocation;

package body Zlib.Zstd_Matches is
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   --  GNAT lowers the 128-bit vector XOR to SIMD where available. Copies
   --  from byte slices permit unaligned loads, including overlapping ones.
   subtype Chunk is Byte_Array (1 .. 16);
   type Lanes is array (0 .. 15) of Byte with Alignment => 16;
   pragma Machine_Attribute (Lanes, "vector_type");
   type Pair is array (1 .. 2) of Interfaces.Unsigned_64;
   function Load is new Ada.Unchecked_Conversion (Chunk, Lanes);
   function Words is new Ada.Unchecked_Conversion (Lanes, Pair);

   function Difference (A, B : Lanes) return Pair with Inline_Always;
   function Difference (A, B : Lanes) return Pair is
      Result : Lanes;
   begin
      for I in Lanes'Range loop
         Result (I) := A (I) xor B (I);
      end loop;
      return Words (Result);
   end Difference;

   --  Compare eight words per iteration. GCC selects a clone once on
   --  Linux x86-64. AArch64 can use its baseline Advanced SIMD instructions.
   function Wide_Prefix (Data : Byte_Array; Left, Right, Limit : Natural) return Natural;
#if ZSTD_X86'Defined then
   pragma Machine_Attribute (Wide_Prefix, "target_clones", "avx512f,avx2,default");
#end if;
   function Wide_Prefix (Data : Byte_Array; Left, Right, Limit : Natural) return Natural is
      subtype Block is Byte_Array (1 .. 64);
      type Octet is array (1 .. 8) of Interfaces.Unsigned_64;
      function Read is new Ada.Unchecked_Conversion (Block, Octet);
      N : Natural := 0;
   begin
      while N + 64 <= Limit loop
         declare
            A : constant Octet := Read (Data (Left + N .. Left + N + 63));
            B : constant Octet := Read (Data (Right + N .. Right + N + 63));
            Mask : Interfaces.Unsigned_64 := 0;
         begin
            for I in Octet'Range loop
               Mask := Mask or (A (I) xor B (I));
            end loop;
            exit when Mask /= 0;
         end;
         N := N + 64;
      end loop;
      return N;
   end Wide_Prefix;

   subtype Eight_Bytes is Byte_Array (1 .. 8);
   function Load_Word is new Ada.Unchecked_Conversion (Eight_Bytes, Interfaces.Unsigned_64);

   function First_Difference (Mask : Interfaces.Unsigned_64) return Natural with Inline_Always;
   function First_Difference (Mask : Interfaces.Unsigned_64) return Natural is
      use type System.Bit_Order;
      function Leading_Zeros (Value : Interfaces.Unsigned_64) return Integer
        with Import, Convention => Intrinsic, External_Name => "__builtin_clzll";
      function Trailing_Zeros (Value : Interfaces.Unsigned_64) return Integer
        with Import, Convention => Intrinsic, External_Name => "__builtin_ctzll";
   begin
      --  Both intrinsics require a nonzero argument. The first byte in
      --  memory is the least significant byte on little-endian targets.
      if System.Default_Bit_Order = System.Low_Order_First then
         return Trailing_Zeros (Mask) / 8;
      else
         return Leading_Zeros (Mask) / 8;
      end if;
   end First_Difference;

   function Common (Data : Byte_Array; Left, Right, Limit : Natural; SIMD : Boolean) return Natural is
      N : Natural := 0;
   begin
      if SIMD and then Limit >= 8 then
         --  Most candidates diverge in the first two words. Check them
         --  before paying for the wide comparison and its larger loads.
         for Part in 0 .. 1 loop
            exit when Limit < N + 8;
            declare
               Mask : constant Interfaces.Unsigned_64 :=
                 Load_Word (Data (Left + N .. Left + N + 7)) xor Load_Word (Data (Right + N .. Right + N + 7));
            begin
               if Mask /= 0 then
                  return N + First_Difference (Mask);
               end if;
               N := N + 8;
            end;
         end loop;
         if Limit >= N + 64 then
            N := N + Wide_Prefix (Data, Left + N, Right + N, Limit - N);
         end if;
         while N + 16 <= Limit loop
            declare
               A : constant Lanes := Load (Data (Left + N .. Left + N + 15));
               B : constant Lanes := Load (Data (Right + N .. Right + N + 15));
               Diff : constant Pair := Difference (A, B);
            begin
               if Diff (1) /= 0 then
                  return N + First_Difference (Diff (1));
               elsif Diff (2) /= 0 then
                  return N + 8 + First_Difference (Diff (2));
               end if;
               N := N + 16;
            end;
         end loop;
      end if;
      while N < Limit and then Data (Left + N) = Data (Right + N) loop
         N := N + 1;
      end loop;
      return N;
   end Common;

   procedure Free is new Ada.Unchecked_Deallocation (Slots, Slot_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Link_Array, Links);
   procedure Free is new Ada.Unchecked_Deallocation (Path_Array, Path);
   procedure Free is new Ada.Unchecked_Deallocation (Candidate_Array, Candidate_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Sequence_Block, Block_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Far_Slots, Far_Access);

   procedure Reserve_Block (Index : in out History_Index) is
   begin
      if Index.Storage = null then
         Index.Storage := new Sequence_Block;
      end if;
   end Reserve_Block;

   function Scratch (Index : History_Index) return not null access Sequence_Block is (Index.Storage);

   overriding procedure Finalize (Index : in out History_Index) is
   begin
      Free (Index.Storage);
      Free (Index.Far);
      Free (Index.Heads);
      Free (Index.Children);
      Free (Index.Plan);
      Free (Index.Choices);
   end Finalize;

   procedure Reserve_Links (Index : in out History_Index; Link_Count : Natural) is
   begin
      if Link_Count > 0 and then (Index.Children = null or else Index.Children'Length < Link_Count) then
         Index.Chain_First := 0;
         Index.Partial_End := 0;
         Index.Saved_First := 0;
         Free (Index.Children);
         Index.Children := new Link_Array (0 .. Link_Count - 1);
      end if;
   end Reserve_Links;

   procedure Reserve
     (Index : in out History_Index; Optimize, Long : Boolean; Link_Count : Natural := 524_288;
      Plan_Count : Positive := 131_073; Two_Pass : Boolean := True; Far_Log : Index_Bits := Index_Bits'Last) is
   begin
      Reserve_Block (Index);
      if Index.Heads = null then
         Index.Heads := new Slots;
      end if;
      Reserve_Links (Index, Link_Count);
      if Optimize and then (Index.Plan = null or else Index.Plan'Length < Plan_Count) then
         Free (Index.Plan);
         Index.Plan := new Path_Array (1 .. Plan_Count);
      end if;
      if Optimize and then Two_Pass and then (Index.Choices = null or else Index.Choices'Length < Plan_Count) then
         Free (Index.Choices);
         Index.Choices := new Candidate_Array (1 .. Plan_Count);
      end if;
      if Long and then (Index.Far = null or else Index.Far'Length < 2 ** Far_Log) then
         --  Search effort is fixed for the duration of a frame.
         pragma Assert (Index.Far_Count = 0);
         Free (Index.Far);
         --  Parse clears the active range before the first lookup.
         Index.Far := new Far_Slots (0 .. 2 ** Far_Log - 1);
      end if;
   end Reserve;

   procedure Reset (Index : in out History_Index; Same_Dictionary : Boolean := False) is
   begin
      Reserve_Block (Index);
      Index.Far_Count := 0;
      Index.Rows := False;
      Index.Literal_Prefix := False;
      if not Same_Dictionary then
         Index.Saved_First := 0;
      end if;
      Index.Hash_Shift := 0;
      Index.Next := 1;
      Index.Origin := 0;
      Index.Fast_Size := 0;
      Index.Chain_First := 0;
      Index.Long_Matches := False;
      Index.Partial_End := 0;
   end Reset;

   procedure Slide (Index : in out History_Index; Dropped : Natural; Indexed : Boolean) is
   begin
      if not Indexed then
         Index.Chain_First := 0;
      end if;
      if not Indexed or else Dropped > 0 then
         Index.Partial_End := 0;
      end if;
      if Dropped > 0 and then (Index.Fast_Size > 0 or else Index.Far_Count /= 0) then
         Index.Origin := Index.Origin + Dropped;
         --  A distant slot packs four tag bits below its position.
         --  Rebase before the displacement plus a 64 MiB window and
         --  a full block can exceed the remaining 28 position bits.
         if Index.Origin >= (if Index.Fast_Size > 0 then Natural'Last / 2 else 2 ** 27) then
            if Index.Fast_Size > 0 then
               for I in 0 .. Index.Fast_Size - 1 loop
                  Index.Children (I) := Integer'Max (0, Index.Children (I) - Index.Origin);
               end loop;
            elsif Index.Rows then
               for Code of Index.Far (0 .. Index.Far_Count - 1) loop
                  Code := (if Code > Interfaces.Unsigned_32 (Index.Origin) then
                             Code - Interfaces.Unsigned_32 (Index.Origin) else 0);
               end loop;
            elsif Index.Far_Count /= 0 then
               declare
                  --  Subtract in the packed representation so retained
                  --  positions keep their tags. Discard expired entries
                  --  before unsigned subtraction can wrap.
                  Bias : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Index.Origin) * Tags;
               begin
                  for Code of Index.Far (0 .. Index.Far_Count - 1) loop
                     Code := (if Code / Tags > Interfaces.Unsigned_32 (Index.Origin) then Code - Bias else 0);
                  end loop;
               end;
            end if;
            Index.Origin := 0;
         end if;
      end if;
      Index.Next := Integer'Max (1, Index.Next - Dropped);
   end Slide;

   --  A zero literal length shifts the three repeat codes by one slot.
   --  Update the tentative offsets only. A raw block discards its matches.
   function Wire_Offset
     (R : in out Zstd_Dictionaries.Offsets; Distance : Positive; Literals : Natural) return Natural
   is
      Shift : constant Natural := Boolean'Pos (Literals = 0);
      Code : Natural := Distance + 3;
   begin
      if Shift = 0 and then Distance = R (1) then
         return 1;
      elsif Distance = R (2) then
         R (2) := R (1);
         R (1) := Distance;
         return 2 - Shift;
      elsif Distance = R (3) then
         Code := 3 - Shift;
      elsif Shift = 1 and then Distance = R (1) - 1 then
         Code := 3;
      end if;
      R := [Distance, R (1), R (2)];
      return Code;
   end Wire_Offset;

   --  Lengths below the first power-of-two bucket need no search.
   type Codes is array (Natural range <>) of Natural;
   Short_Literal : constant Codes (0 .. 63) :=
     [for I in 0 .. 63 => Zstd_Tables.Literal_Code (I)];
   Short_Match : constant Codes (3 .. 130) :=
     [for I in 3 .. 130 => Zstd_Tables.Match_Code (I)];

   --  Classify once at match time. The reverse entropy pass needs only
   --  the three symbols and the low bits that follow their transitions.
   procedure Record_Match
     (Block : in out Sequence_Block; Data : Byte_Array; Start, Distance, Length : Positive) with Inline_Always;
   procedure Record_Match
     (Block : in out Sequence_Block; Data : Byte_Array; Start, Distance, Length : Positive)
   is
      package T renames Zstd_Tables;
      subtype U64 is Interfaces.Unsigned_64;
      --  All positions are within a 64 MiB history plus a 128 KiB
      --  block. Counts and literal lengths cannot exceed the block.
      pragma Suppress (Overflow_Check);
      pragma Suppress (Range_Check);
      Run : constant Natural := Start - Block.Cursor;
      Offset : constant Positive :=
        (if Block.Independent then Distance + 3 else Wire_Offset (Block.Repeats, Distance, Run));
      function Leading_Zeros (Word : Interfaces.Unsigned_32) return Integer
        with Import, Convention => Intrinsic, External_Name => "__builtin_clz";
      function Log2 (Value : Positive) return Natural is
        (31 - Leading_Zeros (Interfaces.Unsigned_32 (Value)));
      Off : constant Natural := Log2 (Offset);
      Extra : constant U64 := U64 (Offset) xor Interfaces.Shift_Left (U64'(1), Off);
      --  From 64 literals or 128 match bytes beyond the minimum,
      --  each power of two advances the code by one.
      Lit : constant Natural :=
        (if Run < 64 then Short_Literal (Run) else 25 + (Log2 (Run) - 6));
      Mat : constant Natural :=
        (if Length < 131 then Short_Match (Length) else 43 + (Log2 (Length - 3) - 7));
   begin
      --  Copy a fixed word for short runs, including any following
      --  match bytes as padding. Only Run bytes are ever published.
      if Run <= 8 and then Block.Cursor <= Data'Last - 7 and then Block.Used <= Block_Max - 8 then
         Block.Literals (Block.Used + 1 .. Block.Used + 8) := Data (Block.Cursor .. Block.Cursor + 7);
         Block.Used := Block.Used + Run;
      elsif Run > 0 then
         Block.Literals (Block.Used + 1 .. Block.Used + Run) := Data (Block.Cursor .. Start - 1);
         Block.Used := Block.Used + Run;
      end if;
      --  Short literal and match lengths are represented directly.
      --  Only the offset contributes extra bits in this common case.
      if Run < 16 and then Length <= 34 then
         Block.Items (Block.Count) := (Extra, Off, Lit, Mat, Off);
      else
         declare
            L : constant Natural := T.Literal_Extra_Bits (Lit);
            M : constant Natural := T.Match_Extra_Bits (Mat);
            Packed : constant U64 :=
              U64 (Run - T.Literal_Baseline (Lit))
              or Interfaces.Shift_Left (U64 (Length - T.Match_Baseline (Mat)), L)
              or Interfaces.Shift_Left (Extra, L + M);
         begin
            Block.Items (Block.Count) := (Packed, L + M + Off, Lit, Mat, Off);
         end;
      end if;
      Block.Count := Block.Count + 1;
      Block.Lit_Freq (Lit) := Block.Lit_Freq (Lit) + 1;
      Block.Mat_Freq (Mat) := Block.Mat_Freq (Mat) + 1;
      Block.Off_Freq (Off) := Block.Off_Freq (Off) + 1;
      Block.Cursor := Start + Length;
   end Record_Match;

   --  Fast search keeps one position per prefix. Double-fast adds a
   --  separate table for full words. Both tables fit in the existing
   --  workspace link storage, which is unused by these strategies.
   generic
      Short_Log, Width : Positive;
      Long_Log : Natural := 0;
      Sparse : Boolean := False;
   procedure Fast_Search
     (Index : in out History_Index; Data : Byte_Array; First : Positive;
      Effort : Integer; Options : Zstd_Options;
      Block : in out Sequence_Block);

   procedure Fast_Search
     (Index : in out History_Index; Data : Byte_Array; First : Positive;
      Effort : Integer; Options : Zstd_Options;
      Block : in out Sequence_Block)
   is
      subtype U64 is Interfaces.Unsigned_64;
      --  Slide rebases Origin before 2**30. The positions added to it
      --  are bounded by the maximum window plus a block and one stride.
      pragma Suppress (Overflow_Check);
      pragma Suppress (Range_Check);
      Dual : constant Boolean := Long_Log /= 0;
      Short_Size : constant Positive := 2 ** Short_Log;
      Size : constant Positive := Short_Size + (if Dual then 2 ** Long_Log else 0);
      Stride : constant Positive := Integer'Max (1, -Effort);
      Window : constant Positive := 2 ** Options.Window_Log;
      Last : constant Integer := Data'Last - 7;
      --  Check the backing slice once. The high bits of each hash
      --  select a slot within its own statically sized subrange.
      subtype Slot is Natural range 0 .. Size - 1;
      function Prepare return not null Links is
      begin
         if Index.Fast_Size /= Size then
            Reserve_Links (Index, Size);
            Index.Children (Slot) := [others => 0];
            Index.Fast_Size := Size;
         end if;
         return Index.Children;
      end Prepare;
      Storage : constant not null Links := Prepare;
      Slots : Link_Array renames Storage (Slot);
      Origin : constant Natural := Index.Origin;
      Anchor : Positive := First;
      Recent : Positive := 1;
      Pos : Positive := First;
      Polls : Natural := 0;

      procedure Poll with Inline_Always;
      procedure Poll is
      begin
         if Options.Cancel /= null then
            Polls := Polls + 1;
            if Polls mod 256 = 0 and then Options.Cancel.all then
               raise Interrupted;
            end if;
         end if;
      end Poll;

      function Word (I : Positive) return U64 with Inline_Always;
      function Word (I : Positive) return U64 is
         --  Every probe and insertion ends at Last or earlier. Stored
         --  positions precede their probes, and the window test excludes
         --  expired positions and empty slots before any candidate load.
         pragma Suppress (Index_Check);
         use type System.Bit_Order;
         function Swap (Value : U64) return U64
           with Import, Convention => Intrinsic, External_Name => "__builtin_bswap64";
         V : constant U64 := Load_Word (Data (I .. I + 7));
      begin
         return (if System.Default_Bit_Order = System.Low_Order_First then V else Swap (V));
      end Word;

      function Short_Key (V : U64) return Slot is
        (Natural (Interfaces.Shift_Right
           (Interfaces.Shift_Left (V, 64 - Width * 8) * 16#9E37_79B1_85EB_CA87#, 64 - Short_Log)));
      function Long_Key (V : U64) return Slot is
        (if Dual then Short_Size + Natural (Interfaces.Shift_Right (V * 16#9E37_79B1_85EB_CA87#, 64 - Long_Log))
         else 0);

      procedure Insert (I : Positive) with Inline_Always;
      procedure Insert (I : Positive) is
         V : constant U64 := Word (I);
      begin
         Slots (Short_Key (V)) := Origin + I;
         if Dual then
            Slots (Long_Key (V)) := Origin + I;
         end if;
      end Insert;

      --  Read each candidate before inserting its own position.
      type Lookup is record
         Value : U64;
         Key : Slot;
         Source : Natural;
         Wide_Key : Slot;
         Wide_Source : Natural;
      end record;

      function Fetch (I : Positive) return Lookup with Inline_Always;
      function Fetch (I : Positive) return Lookup is
         V : constant U64 := Word (I);
         K : constant Slot := Short_Key (V);
         W : constant Slot := Long_Key (V);
      begin
         return (V, K, Slots (K), W, (if Dual then Slots (W) else 0));
      end Fetch;

      Current, Ahead : Lookup;
      Next, Source, Length : Natural;
      Mask : U64;
      function Trailing_Zeros (Value : U64) return Integer
        with Import, Convention => Intrinsic, External_Name => "__builtin_ctzll";
      function Prefix_Matches (I : Positive) return Boolean with Inline_Always;
      function Prefix_Matches (I : Positive) return Boolean is
      begin
         Mask := Word (I) xor Current.Value;
         return (Mask and 16#FFFF_FFFF#) = 0;
      end Prefix_Matches;
   begin
      --  Include dictionary history, skipped RLE blocks and the final
      --  seven positions that needed bytes from this block.
      for I in Index.Next .. Integer'Min (First - 1, Last) loop
         Poll;
         Insert (I);
      end loop;
      Index.Next := Integer'Max (1, Last + 1);

      if Pos > Last then
         return;
      end if;
      Current := Fetch (Pos);
      loop
         if not Dual then
            --  Fetch adjacent eight-byte keys as a pair. The second
            --  position is inside the match even if the first wins.
            loop
               Poll;
               Slots (Current.Key) := Origin + Pos;
               if Pos < Last then
                  Ahead := Fetch (Pos + 1);
                  Slots (Ahead.Key) := Origin + Pos + 1;
               end if;
               if Current.Source >= Origin + Integer'Max (Data'First, Pos - Window)
                 and then Word (Current.Source - Origin) = Current.Value
               then
                  Source := Current.Source - Origin;
                  Mask := 0;
                  exit;
               end if;
               if Pos = Last then
                  return;
               end if;
               Poll;
               Next := Pos + Integer'Max (Stride + 2, Integer'Min (64, 3 + (Pos - Anchor) / 32));
               if Next <= Last then
                  Current := Fetch (Next);
               end if;
               if Ahead.Source >= Origin + Integer'Max (Data'First, Pos + 1 - Window)
                 and then Word (Ahead.Source - Origin) = Ahead.Value
               then
                  Source := Ahead.Source - Origin;
                  Mask := 0;
                  Pos := Pos + 1;
                  exit;
               end if;
               if Next > Last then
                  return;
               end if;
               Pos := Next;
            end loop;
         else
            loop
               Poll;
               Slots (Current.Key) := Origin + Pos;
               Slots (Current.Wide_Key) := Origin + Pos;
               --  Increase the gap through long literal runs. Reset it on
               --  every match and keep the negative level as a lower bound.
               Next := Pos + Integer'Max (Stride, Integer'Min (32, 1 + (Pos - Anchor) / 64));
               if Next <= Last then
                  Ahead := Fetch (Next);
               end if;
               declare
                  Low : constant Natural := Origin + Integer'Max (Data'First, Pos - Window);
               begin
                  Source := 0;
                  if Current.Wide_Source >= Low
                    and then Word (Current.Wide_Source - Origin) = Current.Value
                  then
                     Source := Current.Wide_Source - Origin;
                     Mask := 0;
                  elsif Pos >= Data'First + Recent
                    and then Prefix_Matches (Pos - Recent)
                  then
                     Source := Pos - Recent;
                  elsif Current.Source >= Low
                    and then Prefix_Matches (Current.Source - Origin)
                  then
                     Source := Current.Source - Origin;
                     --  A long match one byte later can beat a short prefix.
                     if Next = Pos + 1 and then Next <= Last
                       and then Ahead.Wide_Source >= Origin + Integer'Max (Data'First, Next - Window)
                       and then Word (Ahead.Wide_Source - Origin) = Ahead.Value
                     then
                        Source := Ahead.Wide_Source - Origin;
                        Mask := 0;
                        Pos := Next;
                        Slots (Ahead.Key) := Origin + Pos;
                        Slots (Ahead.Wide_Key) := Origin + Pos;
                     end if;
                  end if;
               end;
               exit when Source /= 0;
               if Next > Last then
                  return;
               end if;
               Pos := Next;
               Current := Ahead;
            end loop;
         end if;

         --  Word returns little-endian values, so the first difference
         --  is always at the low end regardless of native byte order.
         if not Options.Use_SIMD then
            Length := 4 + Common (Data, Source + 4, Pos + 4, Data'Last - Pos - 3, False);
         elsif Mask /= 0 then
            Length := Trailing_Zeros (Mask) / 8;
         else
            Length := 8;
            while Pos + Length <= Last loop
               Mask := Word (Pos + Length) xor Word (Source + Length);
               exit when Mask /= 0;
               Length := Length + 8;
            end loop;
            if Mask /= 0 then
               Length := Length + Trailing_Zeros (Mask) / 8;
            else
               while Pos + Length <= Data'Last
                 and then Data (Pos + Length) = Data (Source + Length)
               loop
                  Length := Length + 1;
               end loop;
            end if;
         end if;
         --  Recover skipped bytes, without crossing the preceding token.
         while Pos > Anchor and then Source > Data'First
           and then Data (Pos - 1) = Data (Source - 1)
         loop
            Pos := Pos - 1;
            Source := Source - 1;
            Length := Length + 1;
         end loop;
         Recent := Pos - Source;
         Anchor := Pos + Length;
         if Anchor <= Last then
            --  Negative levels only index the end of a matched run.
            if not Sparse then
               Insert (Pos + 2);
            end if;
            if Dual then
               Insert (Anchor - 2);
            end if;
            Insert (Anchor - 1);
            Current := Fetch (Anchor);
         end if;
         Record_Match (Block, Data, Pos, Recent, Length);
         exit when Anchor > Last;
         Pos := Anchor;
      end loop;
   end Fast_Search;

   procedure Accelerated is new Fast_Search (13, 8, Sparse => True);
   procedure Fast_One is new Fast_Search (15, 8);
   procedure Fast_Two is new Fast_Search (16, 8);
   procedure Double_Three is new Fast_Search (15, 5, 16);
   procedure Double_Four is new Fast_Search (17, 5, 17);

   function Classify
     (Index : in out History_Index; Data : Byte_Array; First : Positive; Allow_Literals : Boolean) return Block_Mode
   is
      --  A flat byte histogram alone cannot distinguish random input
      --  from a second copy of random input. Check sampled four-byte
      --  prefixes both within the block and against recent history.
      Frequency : array (Byte) of Natural := [others => 0];
      Score, Symbols : Natural := 0;
      Narrow : Boolean := False;
      Pos : Natural;
      Samples : Sample_Table renames Index.Storage.Samples;
      subtype Four is Byte_Array (1 .. 4);
      function Load is new Ada.Unchecked_Conversion (Four, Interfaces.Unsigned_32);
      --  A 128 KiB block has at most 4096 samples. Pack their one-based
      --  numbers into 13 bits (zero means empty), leaving 18 bits for a
      --  tag. Reject unrelated slots before reading the sampled bytes.
      Stride : constant := 32;
      Scale : constant := 2 ** 13;
      pragma Assert (Block_Max / Stride < Scale);
      function Fingerprint (I : Natural) return Interfaces.Unsigned_32 is
        (Load (Data (I .. I + 3)) * 16#9E37_79B1#);
      function Key (H : Interfaces.Unsigned_32) return Natural is
        (Natural (Interfaces.Shift_Right (H, 19)));
      function Tag (H : Interfaces.Unsigned_32) return Natural is
        (Natural (H and 16#3_FFFF#));
      function Found (I : Natural) return Boolean with Inline_Always;
      function Found (I : Natural) return Boolean is
         H : constant Interfaces.Unsigned_32 := Fingerprint (I);
         Code : constant Natural := Samples (Key (H));
      begin
         if Code / Scale /= Tag (H) or else Code = 0 then
            return False;
         end if;
         declare
            Other : constant Natural := First + (Code mod Scale - 1) * Stride;
         begin
            --  In long histories a chance four-byte collision can trigger
            --  a full search. Confirm distant hits with the eight bytes
            --  used by the distant index. Keep shorter local matches.
            return Other /= I and then Data (I .. I + 3) = Data (Other .. Other + 3)
              and then ((not Narrow and then (First - Data'First <= 2 ** 20 or else I >= First - Block_Max))
                        or else I > Data'Last - 7
                        or else Other > Data'Last - 7
                        or else Data (I + 4 .. I + 7) = Data (Other + 4 .. Other + 7));
         end;
      end Found;
   begin
      if Data'Last - First < 32_767 then
         return Search_Matches;
      end if;
      --  Take 64 small slices across the block. For 4096 independent
      --  uniform bytes the sum of squared counts is about 69,616.
      for Part in 0 .. 63 loop
         Pos := First + Part * ((Data'Last - First + 1) / 64);
         for I in Pos .. Pos + 63 loop
            Frequency (Data (I)) := Frequency (Data (I)) + 1;
         end loop;
         if Part = 3 then
            for N of Frequency loop
               if N > (if Allow_Literals then 18 else 10) then
                  return Search_Matches;
               end if;
            end loop;
         end if;
      end loop;
      for N of Frequency loop
         Symbols := Symbols + Boolean'Pos (N /= 0);
         Score := Score + N * N;
      end loop;
      if Score > 71_000 then
         --  With equally likely symbols the minimum sum of squares is
         --  4096**2 / Symbols. Leave room for sampling noise, but keep
         --  searching structured inputs with a skewed distribution.
         if not Allow_Literals or else Symbols not in 32 .. 192
           or else Score > 4_096 ** 2 / Symbols + 6_144
         then
            return Search_Matches;
         end if;
         Narrow := True;
      end if;
      Samples := [others => 0];
      Pos := First;
      while Pos <= Data'Last - 3 loop
         if Found (Pos) then
            return Search_Matches;
         end if;
         declare
            H : constant Interfaces.Unsigned_32 := Fingerprint (Pos);
         begin
            Samples (Key (H)) := Tag (H) * Scale + (Pos - First) / Stride + 1;
         end;
         Pos := Pos + Stride;
      end loop;
      --  Coprime strides catch shifted copies as well as aligned ones.
      Pos := Data'Last - 3;
      while Pos >= Data'First loop
         if Found (Pos) then
            return Search_Matches;
         end if;
         exit when Pos < Data'First + 31;
         Pos := Pos - 31;
      end loop;
      Index.Chain_First := 0;
      Index.Partial_End := 0;
      Index.Literal_Prefix := Narrow;
      return (if Narrow then Literal_Block else Raw_Block);
   end Classify;

   function Block_Distance (Data : Byte_Array; First : Positive) return Natural is
      Last : constant Natural := Data'Last;
      Start : constant Interfaces.Unsigned_64 := Load_Word (Data (First .. First + 7));
      Size : constant Positive := Last - First + 1;
      History : constant Natural := First - Data'First;
   begin
      for Gap in 2 .. 256 loop
         if Load_Word (Data (First + Gap .. First + Gap + 7)) = Start
           and then Data (First .. First + 255) = Data (First + Gap .. First + Gap + 255)
         then
            if Data (First .. Last - Gap) = Data (First + Gap .. Last) then
               return Gap;
            end if;
            exit;
         end if;
      end loop;
      --  Check the previous block and the oldest retained position
      --  directly. Hash collisions can evict both on repeated binary data.
      if History >= Block_Max
        and then Data (First - Block_Max .. Last - Block_Max) = Data (First .. Last)
      then
         return Block_Max;
      elsif History >= Size and then History /= Block_Max
        and then Data (Data'First .. Data'First + Size - 1) = Data (First .. Last)
      then
         return History;
      end if;
      return 0;
   end Block_Distance;

   procedure Parse
     (Index : in out History_Index; Data : Byte_Array; First : Positive;
      Level : Zstd_Level; Options : Zstd_Options;
      Block : in out Sequence_Block; Save_Prefix : Boolean := False)
   is
      Effort : constant Integer := (if Level = 0 then 3 else Level);
      Policy : constant Zstd_Strategy range Zstd_Fast .. Zstd_Optimal :=
        (if Options.Strategy /= Zstd_Auto then Options.Strategy
         elsif Effort <= 2 then Zstd_Fast
         elsif Effort <= 4 then Zstd_Double_Fast
         elsif Effort = 5 then Zstd_Greedy
         elsif Effort <= 12 then Zstd_Lazy
         elsif Effort <= 15 then Zstd_Binary_Tree
         else Zstd_Optimal);
      Tree : constant Boolean := Policy in Zstd_Binary_Tree | Zstd_Optimal;
      Preindex : constant Boolean := Tree and then Options.Use_SIMD;
      Link_Width : constant Positive := (if Tree then 2 else 1);
      Greedy : constant Boolean := Effort = 5 and then Policy = Zstd_Greedy;
      Word_Hash : constant Boolean := Policy /= Zstd_Optimal and then Effort >= 5;
      Shift_Bits : Natural;
      Depth : constant Positive :=
        (if Greedy then 8
         elsif Policy = Zstd_Binary_Tree and then Effort in 11 .. 12 then 10 + 4 * (Effort - 11)
         elsif Policy = Zstd_Lazy and then Effort >= 6 then 12 * (Effort - 5)
         else 4 + Natural'Max (1, Effort) ** 2);
      Window : constant Natural := 2 ** Options.Window_Log;
      Chain : constant Boolean := Policy in Zstd_Greedy | Zstd_Lazy;
      Block_Size : constant := Block_Max;
      Base : constant Positive := Integer'Max (Data'First, First - Block_Size);
      --  Keep the per-position cancellation polls when a token is supplied.
      Cache_Chain : constant Boolean := Options.Cancel = null and then Chain;
      Cache_Index : constant Boolean := Tree or else Cache_Chain;
      Sparse_Chain : constant Boolean :=
        Cache_Chain and then (Greedy or else (Policy = Zstd_Lazy and then Effort in 6 .. 9)) and then Window >= 2 ** 21;
      Stop : constant Natural := Data'Last;
      Heads : Slot_Access renames Index.Heads;
      Binary_Lazy, Compact_Text, Long_Text : Boolean;
      Sample_Prefix : Boolean;
      Paired : Boolean := False;
      Sparse_Pairs : constant Boolean := Sparse_Chain and then Effort <= 8 and then Window = 2 ** 22;
      Dense_Log : constant Index_Bits := 19;
      Compact_Log : Index_Bits := (if Sparse_Chain then Dense_Log - 1 else Dense_Log);
      Far_Log : constant Index_Bits := History_Bits (Window, Effort >= 11);
      Active_Log : Index_Bits := Far_Log;
      Nearest : Natural := 0;
      Distant : Far_Access renames Index.Far;
      Children : Links renames Index.Children;
      Plan : Path renames Index.Plan;
      Cursor : Positive := First;
      Probes : Natural := 0;

      Hash_Prime : constant := 16#9E37_79B1_85EB_CA87#;
      function Little_Endian (V : Interfaces.Unsigned_64) return Interfaces.Unsigned_64 with Inline_Always;
      function Little_Endian (V : Interfaces.Unsigned_64) return Interfaces.Unsigned_64 is
         use type System.Bit_Order;
         function Swap (V : Interfaces.Unsigned_64) return Interfaces.Unsigned_64
           with Import, Convention => Intrinsic, External_Name => "__builtin_bswap64";
      begin
         return (if System.Default_Bit_Order = System.Low_Order_First then V else Swap (V));
      end Little_Endian;

      function Read_Key (I : Natural) return Interfaces.Unsigned_64 is
        (Little_Endian (Load_Word (Data (I .. I + 7)))) with Inline_Always;

      --  All local word hashes use the top 16 bits of the product.
      function Local_Key (I, Shift : Natural) return Natural is
        (Natural (Interfaces.Shift_Right (Interfaces.Shift_Left (Read_Key (I), Shift) * Hash_Prime, 48)))
        with Inline_Always;

      function Distant_Key (Word : Interfaces.Unsigned_64) return Natural is
        (Natural (Interfaces.Shift_Right (Word * Hash_Prime, 64 - Active_Log - Tag_Bits))) with Inline_Always;

      function Extended_Key (Word, Last : Interfaces.Unsigned_64) return Natural is
        (Natural (Interfaces.Shift_Right
           ((Word xor Interfaces.Rotate_Left (Last, 17)) * Hash_Prime, 64 - Far_Log - Tag_Bits))) with Inline_Always;

      function Hash (I : Natural; Wide : Boolean := False; Eight_Byte_Key : Boolean := False)
        return Natural with Inline_Always;
      function Hash (I : Natural; Wide : Boolean := False; Eight_Byte_Key : Boolean := False) return Natural is
         H : Interfaces.Unsigned_32 := 0;
      begin
         if Wide then
            declare
               W : constant Interfaces.Unsigned_64 := Read_Key (I);
            begin
               if not Eight_Byte_Key and then not Binary_Lazy and then Window /= 2 ** 22
                 and then Effort in 10 .. 12 and then Window >= 2 ** 21
                 and then I + 11 <= Stop
               then
                  --  Longer keys keep frequent short prefixes from
                  --  displacing long matches in multi-megabyte windows.
                  return Extended_Key (W, Read_Key (I + 4));
               end if;
               return Distant_Key (W);
            end;
         elsif Word_Hash and then I + 7 <= Stop then
            return Local_Key (I, Shift_Bits);
         end if;
         for J in 0 .. 2 loop
            H := (H xor Interfaces.Unsigned_32 (Data (I + J))) * 16#0100_0193#;
         end loop;
         return Natural (Interfaces.Shift_Right (H, 16));
      end Hash;

      --  Empty or expired slots decode to nonpositive positions. Both
      --  callers check the window and compare bytes before using a hit.
      function Earlier (I : Positive; Eight_Byte_Key : Boolean := False) return Integer with Inline_Always;
      function Earlier (I : Positive; Eight_Byte_Key : Boolean := False) return Integer is
         Key : constant Natural := Hash (I, True, Eight_Byte_Key);
         Entry_Code : constant Interfaces.Unsigned_32 := Distant (Key / Tags);
      begin
         return (if Entry_Code mod Tags = Interfaces.Unsigned_32 (Key mod Tags)
                 then Integer (Entry_Code / Tags) - Index.Origin else 0);
      end Earlier;

      procedure Poll with Inline_Always;
      procedure Poll is
      begin
         if Options.Cancel /= null then
            Probes := Probes + 1;
            if Probes mod 256 = 0 and then Options.Cancel.all then
               raise Interrupted;
            end if;
         end if;
      end Poll;

      --  Specialize the hot loop once per index layout.
      type Search_Kind is (Linked, Ordered);
      generic
         Kind : Search_Kind;
      procedure Probe (I : Positive; Insert, Search : Boolean; Length, Distance : out Natural)
        with Inline_Always;

      procedure Probe (I : Positive; Insert, Search : Boolean; Length, Distance : out Natural) is
         --  Candidates are earlier positions in a window of at most
         --  2**26 bytes. A tree has at most two links per position.
         pragma Suppress (Range_Check);
         pragma Suppress (Overflow_Check);
         Indexed : constant Boolean := (case Kind is
                                           when Linked => Cache_Chain,
                                           when Ordered => Preindex);
         Key : constant Natural := (if Indexed then 0 else Hash (I));
         Candidate : Natural := (if Kind = Ordered and then Indexed then Children (2 * (I - Base))
                                 elsif Indexed then Children (I - Base)
                                 else Heads (Key));
         Oldest : constant Positive := Integer'Max (Base, I - Window);
         Limit : constant Natural := (if Search then Stop - I + 1 else Integer'Min (16, Stop - I + 1));

         type Ordering is (Less, Equal, Greater);

         --  An insertion only needs the order of the two 16-byte keys.
         --  Make the first byte most significant for unsigned comparison.
         function Key_Word (At_Index : Positive) return Interfaces.Unsigned_64 with Inline_Always;
         function Key_Word (At_Index : Positive) return Interfaces.Unsigned_64 is
            use type System.Bit_Order;
            function Swap (Value : Interfaces.Unsigned_64) return Interfaces.Unsigned_64
              with Import, Convention => Intrinsic, External_Name => "__builtin_bswap64";
            Word : constant Interfaces.Unsigned_64 := Load_Word (Data (At_Index .. At_Index + 7));
         begin
            return (if System.Default_Bit_Order = System.Low_Order_First then Swap (Word) else Word);
         end Key_Word;

         Use_Key : constant Boolean := not Search and then Limit = 16 and then Options.Use_SIMD;
         First_Word : constant Interfaces.Unsigned_64 := (if Use_Key then Key_Word (I) else 0);
         Last_Word : constant Interfaces.Unsigned_64 := (if Use_Key then Key_Word (I + 8) else 0);

         --  All candidates are compared against the same input word.
         Has_Word : constant Boolean := Search and then Options.Use_SIMD and then Limit >= 8;
         Prefix : constant Interfaces.Unsigned_64 := (if Has_Word then Load_Word (Data (I .. I + 7)) else 0);

         function Compare (Source : Positive) return Natural with Inline_Always;
         function Compare (Source : Positive) return Natural is
            N : Natural;
         begin
            if Has_Word then
               declare
                  Mask : constant Interfaces.Unsigned_64 := Load_Word (Data (Source .. Source + 7)) xor Prefix;
               begin
                  if Mask /= 0 then
                     N := First_Difference (Mask);
                  else
                     N := 8;
                     while N + 8 <= Limit loop
                        declare
                           Diff : constant Interfaces.Unsigned_64 :=
                             Load_Word (Data (Source + N .. Source + N + 7))
                             xor Load_Word (Data (I + N .. I + N + 7));
                        begin
                           if Diff /= 0 then
                              N := N + First_Difference (Diff);
                              exit;
                           end if;
                           N := N + 8;
                        end;
                     end loop;
                     while N < Limit and then Data (Source + N) = Data (I + N) loop
                        N := N + 1;
                     end loop;
                  end if;
               end;
            else
               N := Common (Data, Source, I, Limit, Options.Use_SIMD);
            end if;
            if Search and then N >= 3 and then (N > Length or else (N = Length and then I - Source < Distance)) then
               Length := N;
               Distance := I - Source;
            end if;
            return N;
         end Compare;

         function Tree_Order (Source : Positive) return Ordering with Inline_Always;
         function Tree_Order (Source : Positive) return Ordering is
            A, B : Interfaces.Unsigned_64;
            N : Natural;
         begin
            if Use_Key then
               A := Key_Word (Source);
               B := First_Word;
               if A = B then
                  A := Key_Word (Source + 8);
                  B := Last_Word;
               end if;
               return (if A < B then Less elsif A > B then Greater else Equal);
            end if;
            N := Compare (Source);
            return (if N = Limit then Equal
                    elsif Data (Source + N) < Data (I + N) then Less else Greater);
         end Tree_Order;

         procedure Check_Distant with Inline_Always;
         procedure Check_Distant is
         begin
            if Search and then Index.Far_Count /= 0 and then I + 7 <= Stop then
               declare
                  Far : constant Integer := Earlier (I);
               begin
                  if Far > 0 and then I - Far <= Window then
                     declare
                        Ignored : constant Natural := Compare (Far);
                        pragma Unreferenced (Ignored);
                     begin
                        null;
                     end;
                  end if;
               end;
            end if;
         end Check_Distant;
      begin
         Poll;
         Length := 0;
         Distance := 0;
         if Kind = Ordered then
            if Search and then Effort >= 19 and then Candidate >= Oldest then
               Nearest := I - Candidate;
            end if;
            Check_Distant;
         end if;
         if Insert and then not Indexed then
            Heads (Key) := I;
            if Kind = Linked then
               Children (I - Base) := Candidate;
            end if;
         end if;
         if Kind /= Ordered then
            for Attempt in 1 .. Depth loop
               exit when Candidate < Oldest;
               declare
                  Following : constant Natural := Children (Candidate - Base);
               begin
                  --  An older chain entry must strictly beat the nearest
                  --  match. Check four bytes ending at the first required
                  --  extension byte. Length is zero or at least three.
                  if not Options.Use_SIMD or else Length = 0 or else I - Candidate < Distance
                    or else (Length < Limit
                             and then Data (Candidate + Length - 3 .. Candidate + Length)
                               = Data (I + Length - 3 .. I + Length))
                  then
                     exit when Compare (Candidate) = Limit;
                  end if;
                  exit when Attempt = Depth;
                  Candidate := Following;
               end;
            end loop;
            --  Check sampled history after the nearest candidates.
            --  A full-length hit in the chain cannot be improved.
            if Length < Limit then
               Check_Distant;
            end if;
            return;
         end if;

         --  Insert I at the root and split the previous tree around its suffix.
         --  Each cursor designates the open link at the end of one
         --  branch. The link array stays allocated throughout Parse.
         declare
            Root : constant Natural := 2 * (I - Base);
            Lower : not null access Natural := Children (Root)'Access;
            Higher : not null access Natural := Children (Root + 1)'Access;
         begin
            pragma Assert (Insert);
            for Attempt in 1 .. Depth loop
               exit when Candidate < Oldest;
               declare
                  Branch : constant Natural := 2 * (Candidate - Base);
               begin
                  case Tree_Order (Candidate) is
                     when Equal =>
                        Lower.all := Children (Branch);
                        Higher.all := Children (Branch + 1);
                        return;
                     when Less =>
                        Lower.all := Candidate;
                        Lower := Children (Branch + 1)'Access;
                        Candidate := Lower.all;
                     when Greater =>
                        Higher.all := Candidate;
                        Higher := Children (Branch)'Access;
                        Candidate := Higher.all;
                  end case;
               end;
            end loop;
            Lower.all := 0;
            Higher.all := 0;
         end;
      end Probe;

      procedure Tree_Probe is new Probe (Ordered);
      procedure Chain_Probe is new Probe (Linked);

      procedure Index_Range (From, To : Natural) is
         L, D : Natural;
      begin
         if From > To then
            return;
         elsif Word_Hash and then Cache_Chain and then To <= Stop - 7 then
            --  These positions all have a complete hash word. The
            --  tail and cancellation paths use the general loop.
            declare
               --  Check the complete input and output spans once. Each
               --  insertion starts in From .. To and uses one link.
               Words : Byte_Array renames Data (From .. To + 7);
               Nodes : Link_Array renames Children (From - Base .. To - Base);
               Table : Slots renames Heads.all;
               I : Natural := From;
               procedure Insert (Pos, Shift : Natural) with Inline_Always;
               procedure Insert (Pos, Shift : Natural) is
                  pragma Suppress (Range_Check);
                  pragma Suppress (Overflow_Check);
                  pragma Suppress (Index_Check);
                  Word : constant Interfaces.Unsigned_64 := Little_Endian (Load_Word (Words (Pos .. Pos + 7)));
                  --  Move the constant shift into the multiplier. As in
                  --  Local_Key, only the upper 16 product bits select a slot.
                  Key : constant Natural :=
                    (if Shift = 32 then Natural (Interfaces.Shift_Right
                       (Interfaces.Unsigned_32'Mod (Word) * Interfaces.Unsigned_32'Mod (Hash_Prime), 16))
                     else Natural (Interfaces.Shift_Right (Word * Interfaces.Shift_Left (Hash_Prime, Shift), 48)));
               begin
                  Nodes (Pos - Base) := Table (Key);
                  Table (Key) := Pos;
               end Insert;

               --  Keep the shift constant inside each loop. Insert in
               --  order so collisions preserve the same chain links.
               procedure Batch (Shift : Natural) with Inline_Always;
               procedure Batch (Shift : Natural) is
               begin
                  while I + 3 <= To loop
                     for J in 0 .. 3 loop
                        Insert (I + J, Shift);
                     end loop;
                     I := I + 4;
                  end loop;
               end Batch;
            begin
               if Shift_Bits = 32 then
                  Batch (32);
               elsif Shift_Bits = 24 then
                  Batch (24);
               end if;
               for Pos in I .. To loop
                  Insert (Pos, Shift_Bits);
               end loop;
            end;
         elsif Tree then
            for I in From .. Integer'Min (To, Stop - 2) loop
               Tree_Probe (I, True, False, L, D);
            end loop;
         else
            --  Inserting history into a hash chain requires no search.
            for I in From .. Integer'Min (To, Stop - 2) loop
               Poll;
               declare
                  Key : constant Natural := Hash (I);
               begin
                  if Chain then
                     Children (I - Base) := Heads (Key);
                  end if;
                  Heads (Key) := I;
               end;
            end loop;
         end if;
      end Index_Range;

      procedure Index_History is
         Previous : constant Natural := Index.Chain_First;
         Partial : constant Natural := Index.Partial_End;
         Slot : constant Natural := Index.Chain_Slot;
         Resume : Natural := Base;
         Last_Link : constant Natural := Link_Width * (Block_Size - 2) - 1;
      begin
         Index.Chain_First := 0;
         Index.Partial_End := 0;
         if Cache_Chain and then Word_Hash and then Index.Saved_First = First
           and then Index.Saved_Shift = Shift_Bits and then Base = Data'First
         then
            --  The last seven words span the message boundary.
            Resume := First - 7;
         elsif Cache_Chain and then Partial = First and then Base = Data'First then
            --  The last two bytes did not have a complete key yet.
            Resume := Integer'Max (Base, First - 2);
         elsif Cache_Index and then Previous >= Base and then First - Base = Block_Size then
            --  Links always point backwards. The previous block's nodes
            --  can become the history prefix unchanged until a slide.
            if Previous = Base then
               Children (0 .. Last_Link) := Children (Slot .. Slot + Last_Link);
            else
               declare
                  Shift : constant Natural := Previous - Base;
                  --  Validate both slices before rebasing them. Slot + J
                  --  stays in Source, and subtracting two Naturals cannot
                  --  overflow Integer. Clamp expired positions to zero.
                  Source : Link_Array renames Children (Slot .. Slot + Last_Link);
                  Target : Link_Array renames Children (0 .. Last_Link);
                  pragma Suppress (Overflow_Check);
                  pragma Suppress (Index_Check);
               begin
                  for Head of Heads.all loop
                     Head := Integer'Max (0, Head - Shift);
                  end loop;
                  for J in Target'Range loop
                     Target (J) := Integer'Max (0, Source (Slot + J) - Shift);
                  end loop;
               end;
            end if;
            Resume := First - 2;
         else
            Heads.all := [others => 0];
         end if;
         Index.Saved_First := 0;
         if Preindex then
            --  Stage previous heads in unused left links. Replay only
            --  positions that were not already in the retained tree.
            for I in Resume .. Stop - 2 loop
               Poll;
               declare
                  Key : constant Natural := Hash (I);
               begin
                  Children (2 * (I - Base)) := Heads (Key);
                  Heads (Key) := I;
               end;
            end loop;
         end if;
         Index_Range (Resume, First - 1);
      end Index_History;

      procedure Optimize is
         L, D : Natural;
         --  A literal path costs at most eight bits per input byte.
         --  Every edge ends inside the block or at its terminal node.
         Source_Cost : Natural;
         Truncate_At : constant Positive :=
           (case Effort is when 16 => 32, when 17 => 48, when others => 64);
         Skip_After : constant Positive :=
           (case Effort is when 16 => 48, when 17 => 64, when 19 .. 21 => 16 * (Effort - 11),
              when others => Integer'Max (64, 32 * (Effort - 14)));
         Literals : array (Byte) of Positive := [others => 1];
         subtype Match_Code is Natural range 0 .. Zstd_Tables.Max_Match_Code;
         Lengths : array (Match_Code) of Positive := [others => 1];
         Length_Log : array (Match_Code) of Natural := [others => 0];
         Distances : array (0 .. 31) of Positive := [others => 1];
         Observed : Natural := 0;
         Short_Codes : constant array (3 .. 64) of Match_Code :=
           [for N in 3 .. 64 => Zstd_Tables.Match_Code (N)];

         function Price (Total, Frequency : Positive) return Positive is
           (Integer'Max (1, Zstd_Tables.Highest_Bit (Total) - Zstd_Tables.Highest_Bit (Frequency)));

         --  A length above Block_Max encodes a literal followed by
         --  a match. Its predecessor is one byte before the match.
         function Span (Length : Natural) return Natural is
           (if Length > Block_Max then Length - Block_Max else Length);

         procedure Relax (N, Distance, Bits : Natural; Literal_First : Boolean := False) with Inline_Always;
         procedure Relax (N, Distance, Bits : Natural; Literal_First : Boolean := False) is
            Cost : constant Natural := Source_Cost + Bits;
         begin
            if Cost < Plan (Cursor - First + 1 + N).Cost then
               Plan (Cursor - First + 1 + N) :=
                 (Cost, Distance, (if Literal_First then Block_Max + N else N));
            end if;
         end Relax;

         procedure Trace is
         begin
            Cursor := Stop + 1;
            while Cursor > First loop
               declare
                  Edge : constant Path_Node := Plan (Cursor - First + 1);
               begin
                  Cursor := Cursor - Span (Edge.Length);
                  Plan (Cursor - First + 1).Cost := Span (Edge.Length);
                  if Edge.Length > Block_Max then
                     Cursor := Cursor - 1;
                     Plan (Cursor - First + 1).Cost := 1;
                  end if;
               end;
            end loop;
         end Trace;

         --  Learn prices from the sequences actually selected in pass
         --  one. Reuse the saved candidates so the tree is built once.
         procedure Refine is
            subtype Run_Code is Natural range 0 .. Zstd_Tables.Max_Literal_Code;
            Runs : array (Run_Code) of Positive := [others => 1];
            R : Zstd_Dictionaries.Offsets := Block.Repeats;
            Run, Total : Natural := 0;
            Pos, Last, N, Dist, ML, LL, OF_Code : Natural;

            Prior : Natural := 0;
            --  Round log2 of a normalized mantissa to eighths of a bit.
            Fraction : constant array (0 .. 31) of Natural :=
              [0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4,
               5, 5, 5, 5, 6, 6, 6, 6, 6, 7, 7, 7, 7, 7, 8, 8];
            function Log (Value : Positive) return Natural is
               Power : constant Natural := Zstd_Tables.Highest_Bit (Value);
            begin
               return 8 * Power + Fraction (Value * 32 / 2 ** Power - 32);
            end Log;

            function Last_Match (Node : Positive) return Positive is
              (if Node > 1 and then Plan (Node).Length = 1 then Node - Plan (Node).Distance else Node);

            procedure Offer (Length, Gap, Code : Natural; Literal_First : Boolean := False)
              with Inline_Always;
            procedure Offer (Length, Gap, Code : Natural; Literal_First : Boolean := False) is
               Base_Price : constant Natural := Runs (LL) + Distances (Code);
            begin
               --  Long matches skip every intermediate starting position.
               if N <= Skip_After then
                  for K in 3 .. Natural'Min (Length, Truncate_At) loop
                     Relax (K, Gap, Base_Price + Lengths (Short_Codes (K)), Literal_First);
                  end loop;
               end if;
               if Length > Truncate_At then
                  Relax (Length, Gap, Base_Price + Lengths (Zstd_Tables.Match_Code (Length)), Literal_First);
               end if;
            end Offer;
         begin
            Literals := [others => 1];
            Lengths := [others => 1];
            Distances := [others => 1];
            Observed := 0;
            while Cursor <= Stop loop
               Pos := Cursor - First + 1;
               N := Plan (Pos).Cost;
               if N = 1 then
                  Literals (Data (Cursor)) := Literals (Data (Cursor)) + 1;
                  Run := Run + 1;
                  Total := Total + 1;
               else
                  Dist := Plan (Pos + N).Distance;
                  LL := Zstd_Tables.Literal_Code (Run);
                  ML := Zstd_Tables.Match_Code (N);
                  OF_Code := Zstd_Tables.Highest_Bit
                    (if Block.Independent then Dist + 3 else Wire_Offset (R, Dist, Run));
                  Runs (LL) := Runs (LL) + 1;
                  Lengths (ML) := Lengths (ML) + 1;
                  Distances (OF_Code) := Distances (OF_Code) + 1;
                  Observed := Observed + 1;
                  Run := 0;
               end if;
               Cursor := Cursor + N;
            end loop;
            for F of Literals loop
               F := Integer'Min (64, Integer'Max (8, Log (Total + 256) - Log (F)));
            end loop;
            for K in Runs'Range loop
               Runs (K) := Integer'Max (1, Log (Observed + Runs'Length) - Log (Runs (K)))
                 + 8 * Zstd_Tables.Literal_Extra_Bits (K);
            end loop;
            for K in Lengths'Range loop
               Lengths (K) := Integer'Max (1, Log (Observed + Lengths'Length) - Log (Lengths (K)))
                 + 8 * Zstd_Tables.Match_Extra_Bits (K);
            end loop;
            for K in Distances'Range loop
               Distances (K) := Integer'Max (1, Log (Observed + Distances'Length) - Log (Distances (K))) + 8 * K;
            end loop;
            for I in 1 .. Stop - First + 2 loop
               Plan (I).Cost := Natural'Last;
            end loop;
            Plan (1) := (0, 0, 0);
            Cursor := First;
            while Cursor <= Stop loop
               Poll;
               Pos := Cursor - First + 1;
               Source_Cost := Plan (Pos).Cost;
               --  For literal edges Distance carries the pending run size.
               Last := Last_Match (Pos);
               Run := Pos - Last;
               Relax (1, Run + 1, Literals (Data (Cursor)));
               N := Index.Choices (Pos).Length;
               if Cursor + 2 <= Stop then
                  LL := Zstd_Tables.Literal_Code (Run);
                  Dist := Index.Choices (Pos).Distance;
                  if N >= 3 then
                     Offer (N, Dist, Zstd_Tables.Highest_Bit (Dist + 3));
                     --  The previous hash head can provide a cheaper
                     --  short edge than truncating the longest match.
                     declare
                        Gap : constant Natural := Index.Choices (Pos).Nearest;
                     begin
                        if Gap in 1 .. Dist / 2
                          and then Data (Cursor .. Cursor + 2) = Data (Cursor - Gap .. Cursor - Gap + 2)
                        then
                           Offer (Common (Data, Cursor, Cursor - Gap, N, Options.Use_SIMD),
                                  Gap, Zstd_Tables.Highest_Bit (Gap + 3));
                        end if;
                     end;
                  end if;
                  --  A settled match node no longer needs its candidate.
                  --  Its incoming edge records offset one. Store offsets
                  --  two and three in the two vacated candidate fields.
                  if not Block.Independent then
                     declare
                        Start : constant Positive := Pos - Span (Plan (Pos).Length);
                        Previous : constant Positive :=
                          (if Last = Pos and then Pos > 1 then
                              Last_Match (Start - Boolean'Pos (Plan (Pos).Length > Block_Max))
                           else Last);
                        History : Zstd_Dictionaries.Offsets :=
                          (if Previous = 1 then Block.Repeats
                           else [Plan (Previous).Distance, Index.Choices (Previous).Length,
                                 Index.Choices (Previous).Distance]);
                        Gap : Natural;
                     begin
                        if Last = Pos and then Pos > 1 then
                           declare
                              Code : constant Positive :=
                                Wire_Offset (History, Plan (Pos).Distance, Start - Previous);
                              pragma Unreferenced (Code);
                           begin
                              Index.Choices (Pos) := (History (2), History (3), 0);
                           end;
                        end if;
                        for Code in 1 .. 3 loop
                           Gap := (if Run > 0 then History (Code)
                                   elsif Code < 3 then History (Code + 1) else History (1) - 1);
                           if Gap = Dist and then N >= 3 then
                              Offer (N, Gap, Boolean'Pos (Code > 1));
                           elsif Gap in 1 .. Cursor - Data'First and then Gap <= Window
                             and then Data (Cursor .. Cursor + 2) = Data (Cursor - Gap .. Cursor - Gap + 2)
                           then
                              Offer (Common (Data, Cursor, Cursor - Gap, Stop - Cursor + 1, Options.Use_SIMD),
                                     Gap, Boolean'Pos (Code > 1));
                           end if;
                        end loop;
                        --  Compare the best match path with a competing
                        --  literal path retaining the preceding offsets.
                        --  Never read a node skipped by the first pass.
                        if Effort >= 21 and then Run = 0 and then Pos > 1 and then Prior = Pos - 1 then
                           declare
                              Alt : constant Positive := Last_Match (Prior);
                              Cost : constant Natural := Plan (Prior).Cost + Literals (Data (Cursor - 1));
                              Old : constant Zstd_Dictionaries.Offsets :=
                                (if Alt = 1 then Block.Repeats
                                 else [Plan (Alt).Distance, Index.Choices (Alt).Length,
                                       Index.Choices (Alt).Distance]);
                           begin
                              if Cost <= Source_Cost + 128 then
                                 for Code in Old'Range loop
                                    Gap := Old (Code);
                                    if Gap <= Cursor - Data'First and then Gap <= Window
                                      and then Data (Cursor .. Cursor + 2) = Data (Cursor - Gap .. Cursor - Gap + 2)
                                    then
                                       Source_Cost := Cost;
                                       LL := Zstd_Tables.Literal_Code (Pos - Alt);
                                       Offer (Common (Data, Cursor, Cursor - Gap, Stop - Cursor + 1, Options.Use_SIMD),
                                              Gap, Boolean'Pos (Code > 1), Literal_First => True);
                                    end if;
                                 end loop;
                              end if;
                           end;
                        end if;
                     end;
                  end if;
               end if;
               Prior := Pos;
               Cursor := Cursor + (if N > Skip_After then N else 1);
            end loop;
            Trace;
         end Refine;
      begin
         --  Shortest path over literal and match edges. For short matches
         --  consider every truncation, for long ones retain a full-length
         --  edge and skip redundant searches inside the run.
         for I in First .. Stop loop
            Literals (Data (I)) := Literals (Data (I)) + 1;
         end loop;
         --  The literal histogram is fixed for the entire block.
         for Frequency of Literals loop
            Frequency := Integer'Min (8, Price (Stop - First + 257, Frequency));
         end loop;
         for I in 1 .. Stop - First + 2 loop
            Plan (I).Cost := Natural'Last;
         end loop;
         Plan (1).Cost := 0;
         while Cursor <= Stop loop
            Source_Cost := Plan (Cursor - First + 1).Cost;
            Relax (1, 0, Literals (Data (Cursor)));
            L := 0;
            Nearest := 0;
            if Cursor + 2 <= Stop then
               Tree_Probe (Cursor, True, True, L, D);
            end if;
            if L >= 3 then
               declare
                  Offset_Code : constant Natural := Zstd_Tables.Highest_Bit (D + 3);
                  ML : constant Match_Code :=
                    (if L <= Short_Codes'Last then Short_Codes (L) else Zstd_Tables.Match_Code (L));
                  Total_Log, Base_Cost : Natural;

                  function Match_Price (Code : Match_Code) return Positive is
                    (Base_Cost + Integer'Max (1, Total_Log - Length_Log (Code))
                     + Zstd_Tables.Match_Extra_Bits (Code));
               begin
                  Observed := Observed + 1;
                  Distances (Offset_Code) := Distances (Offset_Code) + 1;
                  Lengths (ML) := Lengths (ML) + 1;
                  --  Only the observed length changes frequency. All
                  --  truncations share this distance and histogram total.
                  Length_Log (ML) := Zstd_Tables.Highest_Bit (Lengths (ML));
                  Total_Log := Zstd_Tables.Highest_Bit (Observed + Lengths'Length);
                  Base_Cost := 3 + Offset_Code + Price (Observed + Distances'Length, Distances (Offset_Code));
                  --  A skipped interior node cannot start another edge.
                  if L <= Skip_After then
                     for N in 3 .. Natural'Min (L, Truncate_At) loop
                        Relax (N, D, Match_Price (Short_Codes (N)));
                     end loop;
                  end if;
                  if L > Truncate_At or else L > Skip_After then
                     Relax (L, D, Match_Price (ML));
                  end if;
               end;
            end if;
            --  Retain interior candidates for longer runs as effort
            --  rises, keeping the 128-byte cutoff at level 18.
            if Effort >= 19 then
               Index.Choices (Cursor - First + 1) := (L, (if L = 0 then 0 else D), Nearest);
            end if;
            if L > Skip_After then
               Index_Range (Cursor + 1, Cursor + L - 1);
               Cursor := Cursor + L;
            else
               Cursor := Cursor + 1;
            end if;
         end loop;
         Trace;
         if Effort >= 19 then
            Refine;
         end if;
         while Cursor <= Stop loop
            if Plan (Cursor - First + 1).Cost > 1 then
               Record_Match
                 (Block, Data, Cursor, Plan (Cursor - First + 1 + Plan (Cursor - First + 1).Cost).Distance,
                  Plan (Cursor - First + 1).Cost);
            end if;
            Cursor := Cursor + Plan (Cursor - First + 1).Cost;
         end loop;
      end Optimize;

      generic
         with procedure Find (I : Positive; Insert, Search : Boolean; Length, Distance : out Natural);
      procedure Scan;

      procedure Scan is
      begin
         while Cursor + 2 <= Stop loop
            declare
               L, D, Ahead, Other : Natural;
               Inserted_Next : Boolean := False;
            begin
               Find (Cursor, True, True, L, D);
               while (Policy = Zstd_Lazy or else (Policy = Zstd_Binary_Tree and then Effort >= 12))
                 and then L in 3 .. 127 and then Cursor + 3 <= Stop
               loop
                  --  A tree inserts the next byte in either case. It
                  --  becomes the next match or lies inside this match.
                  Find (Cursor + 1, Tree, True, Ahead, Other);
                  Inserted_Next := Tree;
                  exit when Ahead <= L + 1;
                  if not (Cache_Chain or else Tree) then
                     L := 0;
                     exit;
                  end if;
                  --  The next position is already indexed. Reuse its
                  --  result instead of searching it a second time.
                  Cursor := Cursor + 1;
                  Inserted_Next := False;
                  L := Ahead;
                  D := Other;
               end loop;
               if L >= 3 then
                  Record_Match (Block, Data, Cursor, D, L);
                  if not Cache_Chain then
                     Index_Range (Cursor + 1 + Boolean'Pos (Inserted_Next), Cursor + L - 1);
                  end if;
                  Cursor := Cursor + L;
               else
                  Cursor := Cursor + 1;
               end if;
            end;
         end loop;
      end Scan;

      --  All positions are preindexed. Candidates form a strictly
      --  decreasing list, so an equal length can never improve distance.
      --  Search the prebuilt chains. A candidate must match the four
      --  bytes ending at Best + 1 to improve on the current match.
      --  Select the lookahead and prefetch rules once per block.
      --  Sparse modes require a paired index at levels 5 to 8. The
      --  distant table is active, its keys are eight bytes long, and
      --  the window covers both blocks of the local chain. Specialize
      --  these decisions here to avoid testing them on each probe.
      --  Levels 5 and 6 have separate instances with four probes.
      Short_Depth : constant := 4;
      type Chain_Mode is
        (Greedy_Search, Regular_Lazy, Sparse_Greedy, Sparse_Level_6, Sparse_Binary, Wide_Binary, Wide_Text);
      generic
         Mode : Chain_Mode;
      procedure Scan_Preindexed;

      procedure Scan_Preindexed is
         pragma Suppress (Overflow_Check);
         pragma Suppress (Range_Check);
         Best, Distance : Natural;
         Deep : constant Boolean := Mode in Wide_Text | Wide_Binary;
         Sparse : constant Boolean := Mode in Sparse_Greedy | Sparse_Level_6 | Sparse_Binary;
         Has_Distant : constant Boolean := Sparse or else Index.Far_Count /= 0;
         Prefetch_Pairs : constant Boolean := Sparse or else (Sparse_Chain and then Paired);
         Extend : constant Boolean := Mode = Wide_Text;
         Lookahead : constant Positive := (if Deep then 32 else 16);
         Text_Window : constant Boolean := Extend and then Window = 2 ** 22;
         Check_Repeat : constant Boolean := Text_Window and then Has_Distant;
         Offset_Ratio : constant Positive := (if Check_Repeat then 4 else 16);
         --  Sparse probes cover both parities. Dense text benefits
         --  from checking every position on ordinary literal runs.
         Skip_After : constant Natural :=
           (if Check_Repeat then 64 elsif Sparse or else Effort < 11 then 6
            elsif Mode = Wide_Binary and then Paired then 16 else Natural'Last);
         procedure Find (I, Minimum : Positive) with Inline_Always;
         procedure Find (I, Minimum : Positive) is
            Limit : constant Natural := Stop - I + 1;
            Oldest : constant Natural := (if Sparse then Base else Integer'Max (Base, I - Window));
            Offset : Natural := 0;
            Candidate : Natural := Children (I - Base);
            Prefix : constant Interfaces.Unsigned_64 := Load_Word (Data (I .. I + 7));
            Regular_Depth : constant Positive := (case Effort is
               when 5 => (if Shift_Bits = 32 then Short_Depth elsif Compact_Text then 6 else 8),
               when 6 => (if Shift_Bits = 32 then Short_Depth else 10),
               when 7 => (if Shift_Bits = 32 then 8 else 16),
               when 8 => (if Shift_Bits = 32 then 10 else 24),
               when 9 => (if Shift_Bits = 32 then 20 else 32),
               --  Rechecking the mismatch key lets wide text skip
               --  dense chains within a smaller level 10 search budget.
               when 10 => (if Extend then 20 elsif Deep then 32 else 64),
               when 11 => (if Deep then 48 else 64),
               when 12 => (if Deep then 64 else 96),
               when others => 64);
            Depth_Limit : constant Positive :=
              (if Mode in Sparse_Greedy | Sparse_Level_6 then Short_Depth else Regular_Depth);
            procedure Try (Source : Positive) with Inline_Always;
            procedure Try (Source : Positive) is
               --  Find has at least eight bytes at I. Every source
               --  precedes I in the retained input, so Limit bounds
               --  both reads, including the final partial word.
               pragma Suppress (Index_Check);
               Mask : Interfaces.Unsigned_64 := Load_Word (Data (Source .. Source + 7)) xor Prefix;
               N : Natural := 0;
            begin
               if Mask /= 0 then
                  N := First_Difference (Mask);
               else
                  N := 8;
                  while N + 8 <= Limit loop
                     Mask := Load_Word (Data (Source + N .. Source + N + 7))
                       xor Load_Word (Data (I + N .. I + N + 7));
                     exit when Mask /= 0;
                     N := N + 8;
                  end loop;
                  if Mask /= 0 then
                     N := N + First_Difference (Mask);
                  else
                     while N < Limit and then Data (Source + N) = Data (I + N) loop
                        N := N + 1;
                     end loop;
                  end if;
               end if;
               --  A one-byte extension seldom pays for five more
               --  offset bits. Prefer the closer competing match.
               if N > Best
                 and then (Best = Minimum or else N > Best + 1 or else Distance >= (I - Source) / 32)
               then
                  Best := N;
                  Distance := I - Source;
               end if;
            end Try;
         begin
            Best := Minimum;
            for Attempt in 1 .. Depth_Limit loop
               exit when Candidate < Oldest + Offset;
               declare
                  Source : constant Positive := Candidate - Offset;
                  Previous_Best : constant Natural := Best;
                  --  Minimum starts at three or more and fits the
                  --  lookahead. A full match exits before the next
                  --  probe, so Best stays in 3 .. Limit - 1 here.
                  pragma Suppress (Index_Check);
               begin
                  Candidate := Children (Candidate - Base);
                  if (Extend and then Attempt = 1)
                    or else Data (Source + Best - 3 .. Source + Best) = Data (I + Best - 3 .. I + Best)
                  then
                     Try (Source);
                     exit when Best >= Limit or else Best >= 64;
                     --  A longer match must include the five bytes ending
                     --  at the mismatch. Recheck that key on improvement
                     --  if it can skip a dense run of common prefixes.
                     if Extend and then Best > Previous_Best and then Best in 5 .. Limit - 4
                       and then I - Candidate < 16_384
                     then
                        declare
                           Shift : constant Natural := Best - 4;
                           Alt : constant Natural := Children (I + Shift - Base);
                        begin
                           if Alt < Candidate - 64 then
                              Offset := Shift;
                              Candidate := Alt;
                           end if;
                        end;
                     end if;
                  end if;
                  exit when Best = Minimum
                    and then (Sparse or else Attempt >= 2 or else (Effort <= 8 and then Shift_Bits = 32));
               end;
            end loop;
            --  Check one distant candidate for short matches. The local
            --  chain has already covered the previous block.
            if Has_Distant and then Best < Lookahead
              and then (Minimum = 3 or else (not Sparse and then Effort >= 10))
            then
               declare
                  Far : constant Integer := Earlier (I, Sparse);
               begin
                  if Far >= Natural'Max (1, Data'First) and then I - Far <= Window then
                     Try (Far);
                  end if;
               end;
            end if;
            --  Long phrases can share their first word. Probe
            --  overlapping keys across the first mismatch. A tag hit
            --  only selects a candidate. Try compares from the start.
            if Extend and then Index.Far_Count /= 0
              and then Best in (if Text_Window then 8 else 9) .. Limit - 1
              and then (Effort >= 11 or else Minimum = 3)
            then
               declare
                  Shift : constant Natural := Best - (if Text_Window then 7 else 8);
                  Far : constant Integer := Earlier (I + Shift) - Shift;
                  Other : constant Integer :=
                    (if Shift + 12 <= Limit then Earlier (I + Shift + 4) - (Shift + 4) else 0);
               begin
                  if Far >= Data'First and then I - Far <= Window then
                     Try (Far);
                  end if;
                  if Other >= Data'First and then I - Other <= Window and then Other /= Far then
                     Try (Other);
                  end if;
               end;
            end if;
         end Find;
         L, D : Natural;
         procedure Prefetch (Location : System.Address)
           with Import, Convention => Intrinsic, External_Name => "__builtin_prefetch";
      begin
         while Cursor + 7 <= Stop loop
            --  Overlap the next likely distant lookup with the local
            --  search. Prefetch two sparse probes ahead, increasing the
            --  distance when the parser starts skipping alternate bytes.
            --  Hash needs eight input bytes.
            if Extend and then Index.Far_Count /= 0 and then Cursor + 8 <= Stop then
               Prefetch (Distant (Hash (Cursor + 1, True) / Tags)'Address);
            elsif (Sparse or else Sparse_Chain) and then Has_Distant then
               declare
                  Next : constant Natural := Cursor + (if Cursor - Block.Cursor < Skip_After then 2 else 4);
               begin
                  if Next + 7 <= Stop then
                     Prefetch (Distant (Hash (Next, True, Sparse) / Tags)'Address);
                  end if;
               end;
            elsif Mode = Wide_Binary and then Index.Far_Count /= 0 and then Cursor + 9 <= Stop then
               Prefetch (Distant (Hash (Cursor + 2, True) / Tags)'Address);
            end if;
            declare
               --  With no intervening literals the first repeat code
               --  refers to the second most recent offset.
               Rep : constant Natural := Block.Repeats (1 + Boolean'Pos (Cursor = Block.Cursor));
            begin
               if not Sparse and then (Effort >= 10 or else Shift_Bits /= 32)
                 and then Rep <= Cursor - Data'First and then Rep <= Window
                 and then Data (Cursor .. Cursor + 3) = Data (Cursor - Rep .. Cursor - Rep + 3)
               then
                  Best := Common (Data, Cursor, Cursor - Rep, Stop - Cursor + 1, Options.Use_SIMD);
                  Distance := Rep;
               else
                  Find (Cursor, 3);
               end if;
            end;
            if Best >= 4 then
               L := Best;
               D := Distance;
               --  With the paired index active, fetch the slot at
               --  the likely next cursor while lookahead and sequence
               --  encoding run. A longer match can change that cursor.
               if Prefetch_Pairs and then Cursor + L + 7 <= Stop then
                  Prefetch (Distant (Hash (Cursor + L, True, Sparse) / Tags)'Address);
               end if;
               --  Greedy parsing commits immediately, without looking
               --  for a longer match at the next position.
               while Mode not in Greedy_Search | Sparse_Greedy and then L < Lookahead
                 and then Cursor + 8 <= Stop and then Cursor + L + 2 <= Stop loop
                  --  The same offset would end at the same mismatch.
                  --  Skip the extra chain walk for this lookahead.
                  --  After one literal the last distance costs no
                  --  extra bits. It can pay for a shorter match.
                  if Check_Repeat and then D /= Block.Repeats (1)
                    and then Block.Repeats (1) <= Cursor + 1 - Data'First
                    and then Block.Repeats (1) <= Window
                  then
                     declare
                        Rep : constant Positive := Block.Repeats (1);
                        At_Pos : constant Positive := Cursor + 1;
                     begin
                        if Data (At_Pos .. At_Pos + 3) = Data (At_Pos - Rep .. At_Pos - Rep + 3) then
                           Best := Common (Data, At_Pos, At_Pos - Rep, Stop - Cursor, Options.Use_SIMD);
                           if Best + 2 >= L then
                              Cursor := At_Pos;
                              L := Best;
                              D := Rep;
                              exit;
                           end if;
                        end if;
                     end;
                  end if;
                  exit when Children (Cursor + 1 - Base) = Cursor + 1 - D;
                  Find (Cursor + 1, L);
                  if Best <= L or else (Best = L + 1 and then D < Distance / Offset_Ratio) then
                     exit when Sparse or else (Effort < 11 and then not Check_Repeat)
                       or else Window < 2 ** 21 or else Cursor + 9 > Stop
                       or else Cursor + L + 3 > Stop;
                     --  Only pay for two literals if the new match
                     --  reaches past the current end by more than that.
                     Find (Cursor + 2, L + 1);
                     exit when Best <= L + 2;
                     Cursor := Cursor + 1;
                  end if;
                  Cursor := Cursor + 1;
                  L := Best;
                  D := Distance;
               end loop;
               while Cursor > Block.Cursor
                 and then Cursor - D > Data'First and then Data (Cursor - D - 1) = Data (Cursor - 1)
               loop
                  Cursor := Cursor - 1;
                  L := L + 1;
               end loop;
               Record_Match (Block, Data, Cursor, D, L);
               Cursor := Cursor + L;
            else
               --  Long greedy literal runs use odd strides to visit
               --  every alignment of the power-of-two history strides.
               Cursor := Cursor + (if Cursor - Block.Cursor < Skip_After then 1
                                   elsif Mode = Sparse_Greedy and then Cursor - Block.Cursor >= 128 then 5
                                   elsif Mode = Greedy_Search and then Window >= 2 ** 21
                                     and then Cursor - Block.Cursor >= 18 then 3
                                   else 2);
            end if;
         end loop;
      end Scan_Preindexed;

      --  Store sixteen positions and sixteen tag bytes per row in
      --  the distant table. Heads holds the next slot in each row.
      procedure Scan_Rows is
         --  Cursors and distances fit within the window plus one block.
         pragma Suppress (Overflow_Check);
         pragma Suppress (Range_Check);
         subtype U32 is Interfaces.Unsigned_32;
         subtype U64 is Interfaces.Unsigned_64;
         Row_Log : constant := 14;
         Row_Count : constant := 2 ** Row_Log;
         Capacity : constant := 16 * Row_Count;
         --  Use spare heads for a block-local five-byte lookup. Avoid
         --  clearing the extra table on small incremental flushes.
         Short_Count : constant := 2 ** 13;
         Short_Keys : constant Boolean := Index.Long_Matches and then Stop - First + 1 >= Short_Count;
         Table : Far_Slots renames Distant (0 .. Capacity - 1);
         --  Validate the tag storage separately. Access this region only
         --  through its byte view so inserting one tag is a byte store.
         Storage : Far_Slots renames Distant (Capacity .. Capacity + Capacity / 4 - 1);
         Row_Tags : Byte_Array (1 .. Capacity) with Import, Address => Storage'Address;
         Next : Positive renames Index.Next;
         Origin : constant U32 := U32 (Index.Origin);
         Last : constant Integer := Stop - 7;
         --  More lookahead is affordable when the preceding block
         --  needed relatively few sequences.
         Lookahead : constant Positive := (if Index.Long_Matches then 32 else 16);
         function Trailing (V : U64) return Integer
           with Import, Convention => Intrinsic, External_Name => "__builtin_ctzll";
         function Key (Pos : Positive) return Natural is
           (Natural (Interfaces.Shift_Right
              (Read_Key (Pos) * Hash_Prime, 64 - Row_Log - 8))) with Inline_Always;

         function Matches (Values : Chunk; Tag : Byte) return U64 with Inline_Always;
         function Matches (Values : Chunk; Tag : Byte) return U64 is
#if ZSTD_X86'Defined then
            type Signed_Lanes is array (0 .. 15) of Interfaces.Integer_8 with Alignment => 16;
            pragma Machine_Attribute (Signed_Lanes, "vector_type");
            function Sign_Bits (V : Signed_Lanes) return Integer
              with Import, Convention => Intrinsic, External_Name => "__builtin_ia32_pmovmskb128";
            Bytes : constant Lanes := Load (Values);
            use type Interfaces.Integer_8;
            Equal : Signed_Lanes;
#end if;
            Result : U64 := 0;
         begin
#if ZSTD_X86'Defined then
            if Options.Use_SIMD then
               for I in Lanes'Range loop
                  Equal (I) := (if Bytes (I) = Tag then -1 else 0);
               end loop;
               return U64 (Sign_Bits (Equal));
            end if;
#end if;
            for I in 0 .. 15 loop
               if Values (I + 1) = Tag then
                  Result := Result or Interfaces.Shift_Left (U64'(1), I);
               end if;
            end loop;
            return Result;
         end Matches;

         --  Update only inserts complete words. The upper fourteen
         --  hash bits select the row and its cursor stays in 0 .. 15.
         procedure Insert (Pos : Positive) with Inline_Always;
         procedure Insert (Pos : Positive) is
            pragma Suppress (Index_Check);
            H : constant Natural := Key (Pos);
            Row : constant Natural := H / 256;
            Slot : constant Natural := Heads (Row);
            Place : constant Natural := Row * 16 + Slot;
         begin
            Row_Tags (Place + 1) := Byte (H mod 256);
            Table (Place) := Origin + U32 (Pos);
            Heads (Row) := (Slot + 1) mod 16;
         end Insert;

         procedure Update (Target : Positive) with Inline_Always;
         procedure Update (Target : Positive) is
         begin
            while Next + 3 < Target loop
               for I in 0 .. 3 loop
                  Insert (Next + I);
               end loop;
               Next := Next + 4;
            end loop;
            while Next < Target loop
               Insert (Next);
               Next := Next + 1;
            end loop;
         end Update;

         procedure Find (Pos, Minimum : Positive; Best, Dist : out Natural) is
            --  Only earlier sources are compared. Best is below Limit
            --  on entry and a full match ends the search immediately.
            pragma Suppress (Index_Check);
            Limit : constant Natural := Stop - Pos + 1;
            procedure Probe_Row (Offset : Natural) is
               H : constant Natural := Key (Pos + Offset);
               Row : constant Natural := H / 256;
               Start : constant Natural := Row * 16 + 1;
               Mask : U64;
            begin
               Mask := Matches (Row_Tags (Start .. Start + 15), Byte (H mod 256));
               while Mask /= 0 loop
                  declare
                     Slot : constant Natural := Trailing (Mask);
                     Source : constant Integer := Integer (Table (Row * 16 + Slot)) - Index.Origin - Offset;
                     N : Natural;
                  begin
                     Mask := Mask and (Mask - 1);
                     if Source >= Data'First and then Source < Pos and then Pos - Source <= Window
                       and then Data (Source + Best - 3 .. Source + Best) = Data (Pos + Best - 3 .. Pos + Best)
                     then
                        N := Common (Data, Pos, Source, Limit, Options.Use_SIMD);
                        if N > Best or else (N = Best and then Pos - Source < Dist) then
                           Best := N;
                           Dist := Pos - Source;
                           exit when N = Limit;
                        end if;
                     end if;
                  end;
               end loop;
            end Probe_Row;
         begin
            Update (Pos);
            Best := Minimum;
            Dist := 0;
            Probe_Row (0);
            --  A row miss can still leave a good five- to seven-byte
            --  match. Remember only positions that the parser visits.
            if Short_Keys then
               declare
                  Slot : constant Natural := Row_Count + Local_Key (Pos, 24) mod Short_Count;
                  Source : constant Natural := Heads (Slot);
                  N : Natural;
               begin
                  Heads (Slot) := Pos;
                  if Best < 8 and then Source in First .. Pos - 1 then
                     N := Common (Data, Pos, Source, Limit, Options.Use_SIMD);
                     if N > Best then
                        Best := N;
                        Dist := Pos - Source;
                     end if;
                  end if;
               end;
            end if;
            --  A common prefix can fill a row. Look across the first
            --  mismatch and verify each realigned source from the start.
            if Index.Long_Matches and then Minimum = 3 and then Best in 8 .. Limit - 4 then
               Probe_Row (Best - 4);
               if Best in 32 .. Limit - 1 then
                  Probe_Row (Best - 7);
               end if;
            end if;
         end Find;
         L, D, Better, Other : Natural;
      begin
         if Short_Keys then
            Heads (Row_Count .. Row_Count + Short_Count - 1) := [others => 0];
         end if;
         if Index.Far_Count = 0 then
            Index.Far_Count := Capacity;
            Index.Chain_First := 0;
            Index.Partial_End := 0;
            Index.Saved_First := 0;
            Heads (0 .. Row_Count - 1) := [others => 0];
            Table := [others => 0];
            Row_Tags := [others => 0];
            Next := Data'First;
         end if;
         while Cursor <= Last loop
            declare
               Rep : constant Natural := Block.Repeats (1 + Boolean'Pos (Cursor = Block.Cursor));
               Recent : constant Positive := Block.Repeats (1);
            begin
               if Rep <= Cursor - Data'First and then Rep <= Window
                 and then Data (Cursor .. Cursor + 3) = Data (Cursor - Rep .. Cursor - Rep + 3)
               then
                  Update (Cursor);
                  L := Common (Data, Cursor, Cursor - Rep, Stop - Cursor + 1, Options.Use_SIMD);
                  D := Rep;
               --  After one literal the most recent distance costs only
               --  repeat code one. For short records check a full word
               --  there before searching for a new distance.
               elsif not Index.Long_Matches and then Cursor < Last
                 and then Recent <= Cursor + 1 - Data'First and then Recent <= Window
                 and then Data (Cursor + 1 .. Cursor + 8) = Data (Cursor + 1 - Recent .. Cursor + 8 - Recent)
               then
                  Cursor := Cursor + 1;
                  Update (Cursor);
                  D := Recent;
                  L := Common (Data, Cursor, Cursor - D, Stop - Cursor + 1, Options.Use_SIMD);
               else
                  Find (Cursor, 3, L, D);
               end if;
            end;
            if L < 4 then
               Cursor := Cursor + (if Cursor - Block.Cursor > 8 then 2 else 1);
            else
               while L < Lookahead and then Cursor < Last and then Cursor + L + 1 <= Stop loop
                  Find (Cursor + 1, L, Better, Other);
                  exit when Better <= L;
                  L := Better;
                  D := Other;
                  Cursor := Cursor + 1;
               end loop;
               while Cursor > Block.Cursor and then Cursor - D > Data'First
                 and then Data (Cursor - D - 1) = Data (Cursor - 1)
               loop
                  Cursor := Cursor - 1;
                  L := L + 1;
               end loop;
               Record_Match (Block, Data, Cursor, D, L);
               Cursor := Cursor + L;
               --  Skip only the interior of a confirmed long match.
               --  Preserve the prefix and suffix for future probes.
               if Cursor - Next > 384 then
                  Update (Next + 96);
                  Next := Cursor - 32;
               end if;
            end if;
         end loop;
      end Scan_Rows;

      procedure Scan_Sparse_Greedy is new Scan_Preindexed (Sparse_Greedy);
      procedure Scan_Greedy is new Scan_Preindexed (Greedy_Search);
      procedure Binary_Search is new Scan_Preindexed (Wide_Binary);
      procedure Level_6_Search is new Scan_Preindexed (Sparse_Level_6);
      procedure Sparse_Search is new Scan_Preindexed (Sparse_Binary);
      procedure Standard_Search is new Scan_Preindexed (Regular_Lazy);
      procedure Extended_Search is new Scan_Preindexed (Wide_Text);

      procedure Scan_Chain is new Scan (Chain_Probe);
      procedure Scan_Tree is new Scan (Tree_Probe);
   begin
      if not Save_Prefix then
         Index.Saved_First := 0;
      end if;
      --  An exact short period covers the whole block. Do not spend
      --  time inserting every interior position into a tree or chain.
      if Stop - First >= 4095 and then Options.Cancel = null then
         declare
            Gap : constant Natural := Block_Distance (Data, First);
         begin
            if Gap > 0 then
               Index.Chain_First := 0;
               Index.Partial_End := 0;
               if Gap <= 256 and then
                 (First - Data'First < Gap or else Data (First - Gap .. First - 1) /= Data (First .. First + Gap - 1))
               then
                  Cursor := Cursor + Gap;
               end if;
               --  Code 52 covers matches through the full 128 KiB block.
               Record_Match (Block, Data, Cursor, Gap, Stop - Cursor + 1);
               return;
            end if;
         end;
      end if;
      if Policy in Zstd_Fast | Zstd_Double_Fast then
         Index.Saved_First := 0;
      end if;
      if Policy = Zstd_Fast then
         if Effort < 0 then
            Accelerated (Index, Data, First, Effort, Options, Block);
         elsif Effort = 1 then
            Fast_One (Index, Data, First, Effort, Options, Block);
         else
            Fast_Two (Index, Data, First, Effort, Options, Block);
         end if;
         return;
      elsif Policy = Zstd_Double_Fast then
         if Effort >= 4 then
            Double_Four (Index, Data, First, Effort, Options, Block);
         else
            Double_Three (Index, Data, First, Effort, Options, Block);
         end if;
         return;
      end if;
      --  Keep one key width across the retained history. Binary data
      --  benefits from shorter keys, text from fewer chain collisions.
      if Word_Hash and then Index.Hash_Shift = 0 then
         Index.Hash_Shift := 24;
         for I in First .. First + Integer'Min (4095, Stop - First) loop
            if Data (I) = 0 then
               Index.Hash_Shift := 32;
               exit;
            end if;
         end loop;
      end if;
      Shift_Bits := Index.Hash_Shift;
      Binary_Lazy := Cache_Chain and then Policy = Zstd_Lazy and then Shift_Bits = 32
        and then Effort in 10 .. 12 and then Window >= 2 ** 21;
      Compact_Text := Greedy and then Cache_Chain and then Shift_Bits = 24 and then Window = 2 ** 22;
      --  When the previous full block used few literals and long
      --  matches, sample distant history less often. Keep the local
      --  chain dense in case the next block changes character.
      Long_Text := Compact_Text and then Index.Chain_First /= 0 and then Index.Long_Matches
        and then Stop - First + 1 = Block_Size;
      if Compact_Text then
         --  Keep one 1 MiB table throughout the frame. Normally every
         --  fourth position gives the same average occupancy as every
         --  second position in the former 2 MiB table at a full window.
         --  The three-byte probe stride covers both sampling intervals.
         Active_Log := Compact_Log;
      elsif Sparse_Pairs and then Shift_Bits = 32 then
         --  At 4 MiB, levels 5 to 8 sample two binary positions per
         --  eight bytes in both phases. Halve both tables to preserve
         --  average occupancy and keep the initial table at 512 KiB.
         Active_Log := Far_Log - 1;
         Compact_Log := Dense_Log - 2;
      end if;
      if Index.Rows then
         Reserve (Index, False, True, 0, Far_Log => 19);
         Scan_Rows;
         if Stop - First + 1 = Block_Size then
            Index.Long_Matches := Block.Count < Block_Size / 32;
            --  A transition to literal-heavy input favors shorter keys.
            --  Discard the row layout before rebuilding from history.
            if Block.Used + (Stop + 1 - Block.Cursor) > Block_Size / 8 then
               Reset (Index);
            end if;
         end if;
         return;
      end if;
      --  Short sync flushes grow the chain geometrically. Reallocating
      --  on every flush would discard the reusable prefix each time.
      Reserve (Index, Policy = Zstd_Optimal, Base > Data'First,
               Link_Width * (if Stop - First + 1 = Block_Size then 2 * Block_Size
                             elsif Cache_Chain and then Stop - Base < Block_Size then
                                2 ** (Zstd_Tables.Highest_Bit (Stop - Base + 1) + 1)
                             else Stop - Base + 1),
               Plan_Count => Stop - First + 2, Two_Pass => Effort >= 19, Far_Log => Active_Log);
      Sample_Prefix := Index.Literal_Prefix and then Index.Far_Count = 0 and then Shift_Bits = 32
        and then (Binary_Lazy or else Sparse_Chain) and then Base - Data'First > 2 * Block_Size;
      Index.Literal_Prefix := False;
      if Base > Data'First then
         --  Use the compact table for up to 1.5 MiB of history.
         --  Once widened, keep the larger table across window slides.
         if (Binary_Lazy or else Sparse_Chain)
           and then Index.Far_Count <= 2 ** Compact_Log
           and then (Sample_Prefix or else Base - Data'First <= 3 * 2 ** Dense_Log)
         then
            Active_Log := (if Sample_Prefix then Index_Bits'Max (18, Compact_Log) else Compact_Log);
         end if;
         --  Initialize only the slots addressed by the active hash.
         --  Widening changes the slot mapping, so replay retained bytes.
         if Index.Far_Count /= 2 ** Active_Log then
            if Index.Far_Count /= 0 then
               Index.Next := Data'First;
            end if;
            Distant (0 .. 2 ** Active_Log - 1) := [others => 0];
            Index.Far_Count := 2 ** Active_Log;
         end if;
         --  Pair binary positions to cover odd offsets. Keep uniform
         --  spacing for text, where aligned fields can repeat at a
         --  fixed stride across many records.
         Paired := (Binary_Lazy or else (Sparse_Chain and then Shift_Bits = 32))
           and then (Sparse_Pairs or else Active_Log > Compact_Log) and then Window in 2 ** 22 .. 2 ** 23;
         declare
            Step : constant Positive :=
              (if Paired then 2
               elsif Effort in 10 .. 12 and then Window in 2 ** 21 .. 2 ** 22 then 1
               elsif Long_Text then 8
               elsif Compact_Text then 4
               elsif Window > 2 ** 20 then Integer'Max (2, Window / (2 ** (Far_Log + 1)))
               elsif Effort >= 10 then 1
               elsif Effort >= 8 then 2
               elsif Shift_Bits = 32 then 6
               else 3);
            I : Positive renames Index.Next;
            --  The local block following Base supplies enough bytes
            --  for the hash load even at the last sampled position.
            procedure Insert (Pos : Positive) with Inline_Always;
            procedure Insert (Pos : Positive) is
               Key : constant Natural := Hash (Pos, True);
            begin
               Distant (Key / Tags) :=
                 Interfaces.Unsigned_32 (Index.Origin + Pos) * Tags + Interfaces.Unsigned_32 (Key mod Tags);
            end Insert;

            --  All positions are below Base. The following local block
            --  supplies up to eleven more bytes for twelve-byte keys.
            Words : Byte_Array renames Data (I .. Base + 10);
            Table : Far_Slots renames Distant (0 .. 2 ** Active_Log - 1);
            Origin : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Index.Origin);
            procedure Insert_Word (Pos : Positive; Extended : Boolean := False) with Inline_Always;
            procedure Insert_Word (Pos : Positive; Extended : Boolean := False) is
               pragma Suppress (Index_Check);
               pragma Suppress (Overflow_Check);
               Word : constant Interfaces.Unsigned_64 := Little_Endian (Load_Word (Words (Pos .. Pos + 7)));
               Key : constant Natural :=
                 (if Extended then Extended_Key (Word, Little_Endian (Load_Word (Words (Pos + 4 .. Pos + 11))))
                  else Distant_Key (Word));
            begin
               Table (Key / Tags) :=
                 (Origin + Interfaces.Unsigned_32 (Pos)) * Tags + Interfaces.Unsigned_32 (Key mod Tags);
            end Insert_Word;

            --  Batch eight independent keys in insertion order. Leave
            --  an incomplete batch to the scalar loop.
            procedure Insert_Spaced (Stride : Positive; Extended : Boolean := False) with Inline_Always;
            procedure Insert_Spaced (Stride : Positive; Extended : Boolean := False) is
            begin
               while I + 7 * Stride < Base loop
                  for J in 0 .. 7 loop
                     Insert_Word (I + Stride * J, Extended);
                  end loop;
                  I := I + 8 * Stride;
               end loop;
            end Insert_Spaced;

            --  Adjacent positions cover both parities even when the
            --  parser advances two bytes at a time. Batch four pairs
            --  in insertion order, including when keys share a slot.
            procedure Insert_Pairs (Stride : Positive) with Inline_Always;
            procedure Insert_Pairs (Stride : Positive) is
            begin
               while I + 3 * Stride + 1 < Base loop
                  for J in 0 .. 3 loop
                     Insert_Word (I + Stride * J);
                     Insert_Word (I + Stride * J + 1);
                  end loop;
                  I := I + 4 * Stride;
               end loop;
               while I + 1 < Base loop
                  Insert_Word (I);
                  Insert_Word (I + 1);
                  I := I + Stride;
               end loop;
            end Insert_Pairs;
         begin
            if Sample_Prefix then
               --  Rebuild only one pair per sixteen positions after
               --  skipping an unstructured prefix. Keep the recent chain
               --  dense and switch back to regular updates immediately.
               Insert_Pairs (16);
            elsif Paired then
               if Sparse_Pairs then
                  Insert_Pairs (8);
               else
                  Insert_Pairs (4);
               end if;
            elsif Shift_Bits = 32 and then Step > 1
              and then (Sparse_Chain or else (Greedy and then Cache_Chain)
                        or else (Binary_Lazy and then Effort = 10))
            then
               --  A uniform even stride can miss an entire shifted
               --  copy while literal probes advance by two.
               --  Preserve the sampling density across window sizes.
               Insert_Pairs (2 * Step);
            elsif Long_Text then
               Insert_Spaced (8);
            elsif Compact_Text then
               Insert_Spaced (4);
            elsif Sparse_Chain and then Step = 2 then
               Insert_Spaced (2);
            elsif Binary_Lazy and then Step = 1 then
               Insert_Spaced (1);
            elsif Cache_Chain and then not Binary_Lazy and then Effort in 10 .. 12 and then Window >= 2 ** 21 then
               --  At 4 MiB use a single word to retain more short
               --  phrases and avoid a second load at every position.
               if Window = 2 ** 22 then
                  Insert_Spaced (1);
               elsif Step = 1 then
                  Insert_Spaced (1, Extended => True);
               else
                  Insert_Spaced (Step, Extended => True);
               end if;
            end if;
            while I < Base loop
               Poll;
               Insert (I);
               I := I + Step;
            end loop;
         end;
      end if;
      Index_History;
      --  Each link records the head immediately before insertion. Even
      --  lazy lookahead can only reach earlier positions in this chain.
      if Cache_Chain then
         if Word_Hash and then Stop >= 7 then
            Index_Range (First, Stop - 7);
            Index_Range (Integer'Max (First, Stop - 6), Stop);
         else
            Index_Range (First, Stop);
         end if;
      end if;
      case Policy is
         when Zstd_Fast | Zstd_Double_Fast => null;
         when Zstd_Greedy | Zstd_Lazy =>
            if Cache_Chain and then Greedy then
               if Paired then
                  Scan_Sparse_Greedy;
               else
                  Scan_Greedy;
               end if;
            elsif Cache_Chain and then Policy = Zstd_Lazy and then Effort in 6 .. 12 then
               if Effort in 10 .. 12 and then Window >= 2 ** 21 and then Shift_Bits = 24 then
                  Extended_Search;
               elsif Binary_Lazy then
                  Binary_Search;
               elsif Sparse_Chain and then Effort <= 8 and then Paired then
                  if Effort = 6 then
                     Level_6_Search;
                  else
                     Sparse_Search;
                  end if;
               else
                  Standard_Search;
               end if;
            end if;
            Scan_Chain;
         when Zstd_Binary_Tree => Scan_Tree;
         when Zstd_Optimal => Optimize;
      end case;
      if Save_Prefix and then Cache_Chain and then Word_Hash and then First - Base >= 1024
        and then Base = Data'First and then Stop - First < 4096
      then
         --  Undo only keys that depended on this message. Reverse
         --  insertion order also restores heads with multiple collisions.
         for I in reverse First - 7 .. Stop - 2 loop
            Heads (Hash (I)) := Children (I - Base);
         end loop;
         Index.Saved_First := First;
         Index.Saved_Shift := Shift_Bits;
      elsif Cache_Index and then Stop - First + 1 = Block_Size then
         --  Switch only after a full first block with few literals.
         --  Keep dictionary prefixes and cancellable parses on chains.
         Index.Rows := Cache_Chain and then Policy = Zstd_Lazy and then Effort in 10 .. 12
           and then Window = 2 ** 22 and then Shift_Bits = 24 and then First = Data'First
           and then Block.Used + (Stop + 1 - Block.Cursor) < Block_Size / 16;
         Index.Long_Matches :=
           (if Index.Rows then Block.Count < Block_Size / 32
            else Compact_Text and then Block.Count < Block_Size / 64
              and then Block.Used + (Stop + 1 - Block.Cursor) < Block_Size / 8);
         Index.Chain_First := First;
         Index.Chain_Slot := Link_Width * (First - Base);
      elsif Cache_Chain and then Stop - Data'First + 1 <= Block_Size then
         Index.Partial_End := Stop + 1;
      end if;
   end Parse;
end Zlib.Zstd_Matches;
