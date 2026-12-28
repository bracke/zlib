with Ada.Unchecked_Conversion;
with Zlib.BZip2_Lengths;
with Zlib.Zstd_FSE;

package body Zlib.Zstd_Huffman is

   use type Interfaces.Unsigned_32;

   package Stream_Bits renames Zlib.Zstd_Bits;
   package FSE renames Zlib.Zstd_FSE;
   package Tables renames Zlib.Zstd_Tables;

   Weight_Log    : constant Natural := 6;
   Max_Weight    : constant Natural := Max_Bits + 1;
   Direct_Limit  : constant Natural := 128;
   --  The packed-nibble form encodes its symbol count in a single byte as
   --  127 + count, so it cannot express more than 128 weights.

   procedure Unpack (Data : Byte_Array; Weights : in out Length_Array; Count : Natural) is
      subtype Chunk is Byte_Array (1 .. 16);
      type Lanes is array (0 .. 15) of Byte with Alignment => 16;
      pragma Machine_Attribute (Lanes, "vector_type");
      function Load is new Ada.Unchecked_Conversion (Chunk, Lanes);
      function Store is new Ada.Unchecked_Conversion (Lanes, Chunk);

      function Upper (Packed : Lanes) return Lanes with No_Inline;
      function Upper (Packed : Lanes) return Lanes is
         Result : Lanes;
      begin
         for I in Lanes'Range loop
            Result (I) := Packed (I) / 16;
         end loop;
         return Result;
      end Upper;

      function Lower (Packed : Lanes) return Lanes with No_Inline;
      function Lower (Packed : Lanes) return Lanes is
         Result : Lanes;
      begin
         for I in Lanes'Range loop
            Result (I) := Packed (I) and 15;
         end loop;
         return Result;
      end Lower;

      Cursor : Natural := 0;
   begin
      while Cursor + 32 <= Count loop
         declare
            First : constant Natural := Data'First + Cursor / 2;
            Packed : constant Lanes := Load (Data (First .. First + 15));
            H : constant Chunk := Store (Upper (Packed));
            L : constant Chunk := Store (Lower (Packed));
         begin
            for I in 1 .. 16 loop
               Weights (Cursor + 2 * I - 2) := Natural (H (I));
               Weights (Cursor + 2 * I - 1) := Natural (L (I));
            end loop;
         end;
         Cursor := Cursor + 32;
      end loop;
      for I in Cursor .. Count - 1 loop
         declare
            Item : constant Natural := Natural (Data (Data'First + I / 2));
         begin
            Weights (I) := (if I mod 2 = 0 then Item / 16 else Item mod 16);
         end;
      end loop;
   end Unpack;

   procedure Finish_Weights
     (Weights : in out Length_Array;
      Count   : Natural;
      Log     : out Natural;
      Status  : out Status_Code);
   --  Infer the final symbol's weight and derive the code length ceiling.

   procedure Fill_Decode
     (Weights : Length_Array;
      Count   : Natural;
      Log     : Natural;
      Table   : out Decode_Table);

   procedure Finish_Weights
     (Weights : in out Length_Array;
      Count   : Natural;
      Log     : out Natural;
      Status  : out Status_Code)
   is
      Total : Natural := 0;
      Rest  : Natural;
   begin
      Log := 0;
      Status := Ok;

      for Index in 0 .. Count - 1 loop
         if Weights (Index) > Max_Weight then
            Status := Invalid_Huffman_Code;
            return;
         end if;
         if Weights (Index) > 0 then
            Total := Total + 2 ** (Weights (Index) - 1);
         end if;
      end loop;

      if Total = 0 then
         Status := Invalid_Huffman_Code;
         return;
      end if;

      --  The weights so far imply a Kraft sum; the last symbol takes up exactly
      --  the slack to the next power of two.
      Log := Tables.Highest_Bit (Total) + 1;
      if Log > Max_Bits then
         Status := Invalid_Huffman_Code;
         return;
      end if;

      Rest := 2 ** Log - Total;
      if Rest = 0 or else 2 ** Tables.Highest_Bit (Rest) /= Rest then
         Status := Invalid_Huffman_Code;
         return;
      end if;

      Weights (Count) := Tables.Highest_Bit (Rest) + 1;
   end Finish_Weights;

   type Rank_Array is array (0 .. Max_Bits) of Natural;

   --  Each weight W occupies 2 ** (W - 1) slots per symbol. Compute
   --  starting slots in ascending weight order for both codec directions.
   function Rank_Starts (Weights : Length_Array; Last, Log : Natural) return Rank_Array is
      Ranks : Rank_Array := [others => 0];
      Cursor : Natural := 0;
   begin
      for Symbol in 0 .. Last loop
         declare
            Weight : constant Natural := Weights (Symbol);
         begin
            Ranks (Weight) := Ranks (Weight) + 1;
         end;
      end loop;
      --  Absent symbols have weight zero and occupy no slots.
      for Weight in 1 .. Log loop
         declare
            Count : constant Natural := Ranks (Weight);
         begin
            Ranks (Weight) := Cursor;
            Cursor := Cursor + Count * 2 ** (Weight - 1);
         end;
      end loop;
      return Ranks;
   end Rank_Starts;

   procedure Fill_Decode
     (Weights : Length_Array;
      Count   : Natural;
      Log     : Natural;
      Table   : out Decode_Table)
   is
      Rank_Start : Rank_Array := Rank_Starts (Weights, Count, Log);
   begin
      Table.Log := Log;

      for Symbol in 0 .. Count loop
         declare
            Weight : constant Natural := Weights (Symbol);
         begin
            if Weight > 0 then
               declare
                  Span   : constant Natural := 2 ** (Weight - 1);
                  Start  : constant Natural := Rank_Start (Weight);
                  Length : constant Natural := Log + 1 - Weight;
               begin
                  Table.Entries (Interfaces.Unsigned_64 (Start) .. Interfaces.Unsigned_64 (Start + Span - 1)) :=
                    [others => (Symbol => Byte (Symbol), Bits => Length)];
                  Rank_Start (Weight) := Start + Span;
               end;
            end if;
         end;
      end loop;
   end Fill_Decode;

   procedure Read_Table
     (Data   : Byte_Array;
      First  : Natural;
      Table  : out Decode_Table;
      Used   : out Natural;
      Status : out Status_Code)
   is
      Weights : Length_Array := [others => 0];
      Count   : Natural := 0;
      Log     : Natural := 0;
      Header  : Byte;
   begin
      Table := (Entries => [others => (0, 0)], Log => 0);
      Used := 0;
      Status := Ok;

      if First > Data'Last then
         Status := Unexpected_End_Of_Input;
         return;
      end if;

      Header := Data (First);

      if Natural (Header) >= Direct_Limit then
         --  Packed nibbles, most significant first.
         Count := Natural (Header) - 127;
         Used := 1 + (Count + 1) / 2;

         if First + Used - 1 > Data'Last then
            Status := Unexpected_End_Of_Input;
            return;
         end if;

         Unpack (Data (First + 1 .. First + Used - 1), Weights, Count);

      else
         --  FSE-compressed weights, two interleaved states.
         declare
            Size : constant Natural := Natural (Header);
         begin
            Used := 1 + Size;
            if Size = 0 or else First + Used - 1 > Data'Last then
               Status := Unexpected_End_Of_Input;
               return;
            end if;

            declare
               Counts     : Tables.Count_Array (0 .. Max_Weight) :=
                 [others => 0];
               Table_Log  : Natural;
               Last_Code  : Natural;
               Header_Len : Natural;
               Decode     : FSE.Decode_Table;
               R          : Stream_Bits.Backward_Reader;
               State_1    : Natural;
               State_2    : Natural;
            begin
               FSE.Read_Counts
                 (Data      => Data,
                  First     => First + 1,
                  Max_Code  => Max_Weight,
                  Counts    => Counts,
                  Log       => Table_Log,
                  Last_Code => Last_Code,
                  Used      => Header_Len,
                  Status    => Status);
               if Status /= Ok then
                  return;
               end if;

               FSE.Build_Decode (Counts, Table_Log, Decode, Status);
               if Status /= Ok then
                  return;
               end if;

               declare
                  Stream : constant Byte_Array :=
                    Data (First + 1 + Header_Len .. First + Used - 1);
               begin
                  if Stream'Length = 0 then
                     Status := Unexpected_End_Of_Input;
                     return;
                  end if;

                  Stream_Bits.Start (R, Stream, Status);
                  if Status /= Ok then
                     return;
                  end if;

                  FSE.Init_Decode (Decode, R, Stream, State_1, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  FSE.Init_Decode (Decode, R, Stream, State_2, Status);
                  if Status /= Ok then
                     return;
                  end if;

                  --  The two states take turns, and the count is not stored
                  --  anywhere: the decoder learns it by running off the end.
                  --
                  --  The transition is allowed to read bits that are not there,
                  --  taking zeroes, and it is that OVER-consumption -- not the
                  --  mere absence of bits -- that ends the stream. Stopping as
                  --  soon as the bits run out drops the final symbol, which
                  --  shifts every symbol of the same weight onto its neighbour's
                  --  code and corrupts the literals in a way nothing else
                  --  reports.
                  Count := 0;
                  loop
                     if Count > Max_Symbol - 1 then
                        Status := Invalid_Huffman_Code;
                        return;
                     end if;

                     Weights (Count) := FSE.Symbol (Decode, State_1);
                     Count := Count + 1;

                     FSE.Advance_Padded (Decode, R, Stream, State_1);

                     if Stream_Bits.Over_Consumed (R) then
                        Weights (Count) := FSE.Symbol (Decode, State_2);
                        Count := Count + 1;
                        exit;
                     end if;

                     Weights (Count) := FSE.Symbol (Decode, State_2);
                     Count := Count + 1;

                     FSE.Advance_Padded (Decode, R, Stream, State_2);

                     if Stream_Bits.Over_Consumed (R) then
                        Weights (Count) := FSE.Symbol (Decode, State_1);
                        Count := Count + 1;
                        exit;
                     end if;
                  end loop;

               end;
            end;
         end;
      end if;

      if Count = 0 or else Count > Max_Symbol then
         Status := Invalid_Huffman_Code;
         return;
      end if;

      Finish_Weights (Weights, Count, Log, Status);
      if Status /= Ok then
         return;
      end if;

      Fill_Decode (Weights, Count, Log, Table);
   end Read_Table;

   procedure Decode_Tail
     (Table : Decode_Table; Data : Byte_Array; Output : out Byte_Array;
      R : in out Stream_Bits.Backward_Reader; Status : out Status_Code)
   is
      Done : Natural := 0;
   begin
      Status := Ok;
      --  Five codes of at most 11 bits fit in one unaligned lookahead.
      --  Leave short tails to the padded lookup with strict consumption.
      while Output'Length - Done >= 5 loop
         declare
            Word : Interfaces.Unsigned_64;
            Available : Boolean;
            Consumed : Natural := 0;
         begin
            Stream_Bits.Peek_Word (R, Data, Word, Available);
            exit when not Available;
            for I in 0 .. 4 loop
               declare
                  Slot : constant Natural := Natural (Interfaces.Shift_Right (Word, 64 - Table.Log));
                  Item : constant Entry_Record := Table.Entries (Interfaces.Unsigned_64 (Slot));
               begin
                  if Item.Bits = 0 then
                     Status := Invalid_Huffman_Code;
                     return;
                  end if;
                  Output (Output'First + Done + I) := Item.Symbol;
                  Word := Interfaces.Shift_Left (Word, Item.Bits);
                  Consumed := Consumed + Item.Bits;
               end;
            end loop;
            Stream_Bits.Skip (R, Consumed, Status);
            if Status /= Ok then
               return;
            end if;
            Done := Done + 5;
         end;
      end loop;

      for Offset in Done .. Output'Length - 1 loop
         declare
            Slot : constant Natural :=
              Natural (Stream_Bits.Peek (R, Data, Table.Log));
            Item : constant Entry_Record := Table.Entries (Interfaces.Unsigned_64 (Slot));
         begin
            if Item.Bits = 0 then
               Status := Invalid_Huffman_Code;
               return;
            end if;

            Output (Output'First + Offset) := Item.Symbol;
            Stream_Bits.Skip (R, Item.Bits, Status);
            if Status /= Ok then
               return;
            end if;
         end;
      end loop;
      if not Stream_Bits.Exhausted (R) then
         Status := Invalid_Huffman_Code;
      end if;
   end Decode_Tail;

   procedure Decode_Stream
     (Table  : Decode_Table;
      Data   : Byte_Array;
      Output : out Byte_Array;
      Status : out Status_Code)
   is
      R : Stream_Bits.Backward_Reader;
   begin
      Output := [others => 0];

      Stream_Bits.Start (R, Data, Status);
      if Status /= Ok then
         return;
      end if;

      Decode_Tail (Table, Data, Output, R, Status);
   end Decode_Stream;

   procedure Bulk
     (Table : Decode_Table; Data : Byte_Array; First : Stream_Sizes;
      Output : out Byte_Array; Quarter, Shortest : Natural; Left : in out Stream_Sizes; Done : in out Natural);
#if ZSTD_X86'Defined then
   pragma Machine_Attribute (Bulk, "target_clones", "bmi2,default");
#end if;
   procedure Bulk
     (Table : Decode_Table; Data : Byte_Array; First : Stream_Sizes;
      Output : out Byte_Array; Quarter, Shortest : Natural; Left : in out Stream_Sizes; Done : in out Natural) is
      use Interfaces;
      --  Each stream has at least 57 bits and five output slots.
      --  The validated code lengths are in 1 .. 11. The table
      --  builder assigns every slot below 2 ** Table.Log.
      pragma Suppress (Index_Check);
      pragma Suppress (Range_Check);
      pragma Suppress (Overflow_Check);
      function Trailing (X : Unsigned_64) return Natural
        with Import, Convention => Intrinsic, External_Name => "__builtin_ctzll";
      Remaining : Stream_Sizes := Left;
      Words : array (1 .. 4) of Unsigned_64;
      Shift : constant Natural := 64 - Table.Log;
   begin
      while Done + 5 <= Shortest and then Remaining (1) >= 57 and then Remaining (2) >= 57
        and then Remaining (3) >= 57 and then Remaining (4) >= 57
      loop
         for J in 1 .. 4 loop
            declare
               --  With 57 bits left, the current byte has seven predecessors
               --  in this stream. Pass only those eight bytes to the load.
               Start : constant Natural := First (J) + (Remaining (J) - 57) / 8;
            begin
               --  Five lookups inspect at most the high 55 bits. Set
               --  the low bit as a marker. Each left shift advances it
               --  by the code length, so it survives all five shifts
               --  and its trailing zero count gives the total consumed.
               Words (J) := Shift_Left
                 (Stream_Bits.Load_LE64 (Data (Start .. Start + 7), Start),
                  Natural ((-Unsigned_32 (Remaining (J))) and 7)) or 1;
            end;
         end loop;
         for I in 0 .. 4 loop
            for J in 1 .. 4 loop
               declare
                  Item : constant Entry_Record := Table.Entries (Shift_Right (Words (J), Shift));
               begin
                  Output (Output'First + (J - 1) * Quarter + Done + I) := Item.Symbol;
                  Words (J) := Shift_Left (Words (J), Item.Bits);
               end;
            end loop;
         end loop;
         for J in 1 .. 4 loop
            Remaining (J) := Remaining (J) - Trailing (Words (J));
         end loop;
         Done := Done + 5;
      end loop;
      Left := Remaining;
   end Bulk;

   procedure Decode_Four
     (Table : Decode_Table; Data : Byte_Array; Sizes : Stream_Sizes;
      Output : out Byte_Array; Status : out Status_Code; Interleave : Boolean)
   is
      Quarter : constant Natural := (Output'Length + 3) / 4;
      Shortest : constant Integer := Output'Length - 3 * Quarter;
      First, Left, Initial : Stream_Sizes;
      Readers : array (1 .. 4) of Stream_Bits.Backward_Reader;
      Done : Natural := 0;
      Pos : Natural := Data'First;
   begin
      Status := Ok;
      for J in 1 .. 4 loop
         First (J) := Pos;
         Pos := Pos + Sizes (J);
         if Interleave and then Shortest >= 5 then
            Stream_Bits.Start (Readers (J), Data (First (J) .. Pos - 1), Status);
            if Status /= Ok then
               --  Preserve error ordering by processing each stream in turn.
               exit;
            end if;
            Left (J) := Stream_Bits.Remaining_Bits (Readers (J));
            if J = 4 then
               Initial := Left;
               Bulk (Table, Data, First, Output, Quarter, Shortest, Left, Done);
            end if;
         end if;
      end loop;
      Pos := Data'First;
      for J in 1 .. 4 loop
         exit when (J - 1) * Quarter >= Output'Length;
         declare
            Part : Byte_Array renames Data (Pos .. Pos + Sizes (J) - 1);
            Dest : Byte_Array renames Output
              (Output'First + (J - 1) * Quarter + Done .. Natural'Min (Output'Last, Output'First + J * Quarter - 1));
         begin
            if Done = 0 then
               Decode_Stream (Table, Part, Dest, Status);
            else
               Stream_Bits.Skip (Readers (J), Initial (J) - Left (J), Status);
               pragma Assert (Status = Ok);
               Decode_Tail (Table, Part, Dest, Readers (J), Status);
            end if;
            if Status /= Ok then
               return;
            end if;
            Pos := Pos + Sizes (J);
         end;
      end loop;
   end Decode_Four;

   procedure Build_Encode
     (Frequencies : Tables.Value_Array;
      Table       : out Encode_Table;
      Usable      : out Boolean;
      Status      : out Status_Code)
   is
      Present : Natural := 0;
      Highest : Natural := 0;
      Log     : Natural := 0;
   begin
      Table := (Lengths => [others => 0],
                Codes => [others => 16],
                Weights => [others => 0],
                Log => 0,
                Last_Used => 0);
      Usable := False;
      Status := Ok;

      for Symbol in 0 .. Max_Symbol loop
         if Frequencies (Symbol) > 0 then
            Present := Present + 1;
            Highest := Symbol;
         end if;
      end loop;

      if Present < 2 then
         --  A single symbol has no Huffman code; the caller sends raw literals.
         return;
      end if;

      --  Build bounded Huffman lengths over just the symbols that occur. The
      --  bzip2 length builder does exactly this job -- a real Huffman tree with a
      --  hard length cap -- so it is reused rather than written twice.
      declare
         Compact : Zlib.BZip2_Lengths.Frequency_Array (0 .. Present - 1);
         Lengths : Zlib.BZip2_Lengths.Length_Array (0 .. Present - 1);
         Symbols : array (0 .. Present - 1) of Natural;
         Cursor  : Natural := 0;
      begin
         for Symbol in 0 .. Max_Symbol loop
            if Frequencies (Symbol) > 0 then
               Compact (Cursor) := Frequencies (Symbol);
               Symbols (Cursor) := Symbol;
               Cursor := Cursor + 1;
            end if;
         end loop;

         Zlib.BZip2_Lengths.Make_Code_Lengths (Compact, Lengths, Max_Bits);

         for Index in Lengths'Range loop
            Table.Lengths (Symbols (Index)) := Lengths (Index);
            Log := Natural'Max (Log, Lengths (Index));
         end loop;
      end;

      if Log = 0 or else Log > Max_Bits then
         Status := Invalid_Huffman_Code;
         return;
      end if;

      Table.Log := Log;
      Table.Last_Used := Highest;

      for Symbol in 0 .. Max_Symbol loop
         if Table.Lengths (Symbol) > 0 then
            Table.Weights (Symbol) := Log + 1 - Table.Lengths (Symbol);
         end if;
      end loop;

      --  Codes must agree with how the decode table is laid out: ascending
      --  weight, and ascending symbol within a weight.
      declare
         Rank_Start : Rank_Array := Rank_Starts (Table.Weights, Highest, Log);
      begin
         for Symbol in 0 .. Highest loop
            declare
               Weight : constant Natural := Table.Weights (Symbol);
            begin
               if Weight > 0 then
                  Table.Codes (Symbol) :=
                    Interfaces.Unsigned_32
                      (32 * (Rank_Start (Weight) / 2 ** (Weight - 1)) + Table.Lengths (Symbol));
                  Rank_Start (Weight) :=
                    Rank_Start (Weight) + 2 ** (Weight - 1);
               end if;
            end;
         end loop;
      end;

      Usable := True;
   end Build_Encode;

   procedure Write_Table
     (Table  : Encode_Table;
      Output : out Byte_Array;
      Length : out Natural;
      Usable : out Boolean;
      Status : out Status_Code)
   is
      Count : constant Natural := Table.Last_Used;
      --  The final symbol's weight is inferred, so only the ones below it are
      --  written.
   begin
      Output := [others => 0];
      Length := 0;
      Usable := False;
      Status := Ok;

      if Count = 0 then
         Status := Invalid_Huffman_Code;
         return;
      end if;

      if Count <= Direct_Limit then
         Length := 1 + (Count + 1) / 2;
         if Length > Output'Length then
            Status := Invalid_Huffman_Code;
            Length := 0;
            return;
         end if;

         Output (Output'First) := Byte (127 + Count);

         for Index in 0 .. Count - 1 loop
            declare
               Slot : constant Natural := Output'First + 1 + Index / 2;
            begin
               if Index mod 2 = 0 then
                  Output (Slot) :=
                    Output (Slot) or Byte (Table.Weights (Index) * 16);
               else
                  Output (Slot) :=
                    Output (Slot) or Byte (Table.Weights (Index));
               end if;
            end;
         end loop;

         Usable := True;
         return;
      end if;

      --  Too many weights for the packed form: FSE-compress them.
      declare
         Frequencies : Tables.Value_Array (0 .. Max_Weight) := [others => 0];
         Counts      : Tables.Count_Array (0 .. Max_Weight) := [others => 0];
         Highest     : Natural := 0;
         Encode      : FSE.Encode_Table;
         Header      : Byte_Array (1 .. 64);
         Header_Len  : Natural;
         W           : Stream_Bits.Backward_Writer (512);
         State_1     : Natural;
         State_2     : Natural;
         Cursor      : Integer;
      begin
         for Index in 0 .. Count - 1 loop
            Frequencies (Table.Weights (Index)) :=
              Frequencies (Table.Weights (Index)) + 1;
            Highest := Natural'Max (Highest, Table.Weights (Index));
         end loop;

         --  A single weight value costs zero bits per symbol, and the decoder
         --  recovers the count from where the bits run out -- so such a stream
         --  is undecodable. Refuse, and let the caller send raw literals.
         declare
            Distinct : Natural := 0;
         begin
            for Weight in 0 .. Max_Weight loop
               if Frequencies (Weight) > 0 then
                  Distinct := Distinct + 1;
               end if;
            end loop;

            if Distinct < 2 then
               return;
            end if;
         end;

         FSE.Normalize
           (Frequencies => Frequencies,
            Total       => Count,
            Max_Code    => Highest,
            Log         => Weight_Log,
            Counts      => Counts,
            Status      => Status);
         if Status /= Ok then
            return;
         end if;

         FSE.Write_Counts
           (Counts   => Counts,
            Log      => Weight_Log,
            Max_Code => Highest,
            Output   => Header,
            Length   => Header_Len,
            Status   => Status);
         if Status /= Ok then
            return;
         end if;

         FSE.Build_Encode (Counts, Weight_Log, Encode, Status);
         if Status /= Ok then
            return;
         end if;

         --  Encode backwards, with the two states taking alternate symbols so
         --  that the decoder, reading forwards, sees state one on even indices.
         Stream_Bits.Reset (W);
         Cursor := Count - 1;

         if Count mod 2 = 1 then
            FSE.Init_Encode (Encode, Table.Weights (Cursor), State_1, W);
            Cursor := Cursor - 1;
            FSE.Init_Encode (Encode, Table.Weights (Cursor), State_2, W);
            Cursor := Cursor - 1;
            FSE.Encode (Encode, Table.Weights (Cursor), State_1, W);
            Cursor := Cursor - 1;
         else
            FSE.Init_Encode (Encode, Table.Weights (Cursor), State_2, W);
            Cursor := Cursor - 1;
            FSE.Init_Encode (Encode, Table.Weights (Cursor), State_1, W);
            Cursor := Cursor - 1;
         end if;

         while Cursor >= 0 loop
            FSE.Encode (Encode, Table.Weights (Cursor), State_2, W);
            Cursor := Cursor - 1;
            exit when Cursor < 0;
            FSE.Encode (Encode, Table.Weights (Cursor), State_1, W);
            Cursor := Cursor - 1;
         end loop;

         FSE.Flush_Encode (Encode, State_2, W);
         FSE.Flush_Encode (Encode, State_1, W);

         declare
            Total, Size : Natural;
         begin
            Stream_Bits.Finish (W, Size);
            Total := Header_Len + Size;
            if Total >= Direct_Limit or else 1 + Total > Output'Length then
               --  The description must fit in a header byte below 128.
               return;
            end if;

            Output (Output'First) := Byte (Total);
            for Index in 1 .. Header_Len loop
               Output (Output'First + Index) := Header (Index);
            end loop;
            for Index in 1 .. Size loop
               Output (Output'First + Header_Len + Index) := Stream_Bits.Octet (W, Index);
            end loop;

            Length := 1 + Total;
            Usable := True;
         end;
      end;
   end Write_Table;

   function Coded_Bits
     (Table : Encode_Table;
      Frequencies : Zstd_Tables.Value_Array) return Natural
   is
      Total : Natural := 0;
   begin
      for Symbol in Frequencies'Range loop
         if Table.Lengths (Symbol) = 0 and then Frequencies (Symbol) /= 0 then
            return Natural'Last;
         end if;
         Total := Total + Frequencies (Symbol) * Table.Lengths (Symbol);
      end loop;
      return Total;
   end Coded_Bits;

   procedure Encode_Literals
     (W : in out Zstd_Bits.Backward_Writer;
      Table  : Encode_Table;
      Plain  : Byte_Array;
      Output : out Byte_Array;
      Length : out Natural;
      Status : out Status_Code);
#if ZSTD_X86'Defined then
   pragma Machine_Attribute (Encode_Literals, "target_clones", "bmi2,default");
#end if;
   procedure Encode_Literals
     (W : in out Zstd_Bits.Backward_Writer;
      Table  : Encode_Table;
      Plain  : Byte_Array;
      Output : out Byte_Array;
      Length : out Natural;
      Status : out Status_Code)
   is
      use type Interfaces.Unsigned_64;
      subtype U64 is Interfaces.Unsigned_64;
      Left : Natural := Plain'Length;
   begin
      Length := 0;
      Status := Ok;

      Stream_Bits.Reset (W);

      --  Written back to front, so the decoder reads the literals in order.
      --  Each lookup supplies both the code and its width. Bit four
      --  marks an absent symbol. Five codes occupy at most 55 bits.
      while Left >= 5 loop
         declare
            use Interfaces;
            I : constant Natural := Plain'First + (Left - 1);
            A : constant U64 := U64 (Table.Codes (Natural (Plain (I))));
            B : constant U64 := U64 (Table.Codes (Natural (Plain (I - 1))));
            C : constant U64 := U64 (Table.Codes (Natural (Plain (I - 2))));
            D : constant U64 := U64 (Table.Codes (Natural (Plain (I - 3))));
            E : constant U64 := U64 (Table.Codes (Natural (Plain (I - 4))));
            AB : constant Natural := Natural ((A + B) and 31);
            CD : constant Natural := Natural ((C + D) and 31);
            First : constant U64 := Shift_Right (A, 5) or Shift_Left (Shift_Right (B, 5), Natural (A and 15));
            Next : constant U64 := Shift_Right (C, 5) or Shift_Left (Shift_Right (D, 5), Natural (C and 15));
         begin
            if ((A or B or C or D or E) and 16) /= 0 then
               Status := Invalid_Huffman_Code;
               return;
            end if;
            Stream_Bits.Write_Group
              (W, First or Shift_Left (Next, AB) or Shift_Left (Shift_Right (E, 5), AB + CD),
               AB + CD + Natural (E and 15));
            Left := Left - 5;
         end;
      end loop;
      for Index in reverse Plain'First .. Plain'First + (Left - 1) loop
         declare
            Symbol : constant Natural := Natural (Plain (Index));
         begin
            if Table.Lengths (Symbol) = 0 then
               Status := Invalid_Huffman_Code;
               return;
            end if;

            Stream_Bits.Write (W, Interfaces.Shift_Right (Table.Codes (Symbol), 5), Table.Lengths (Symbol));
         end;
      end loop;

      Stream_Bits.Finish (W, Length);
      if Length > Output'Length then
         Length := 0;
         Status := Invalid_Huffman_Code;
         return;
      end if;
      Stream_Bits.Copy_To (W, Output (Output'First .. Output'First + (Length - 1)));
   end Encode_Literals;

   procedure Encode_Stream
     (W : in out Zstd_Bits.Backward_Writer;
      Table  : Encode_Table;
      Plain  : Byte_Array;
      Output : out Byte_Array;
      Length : out Natural;
      Status : out Status_Code) renames Encode_Literals;

end Zlib.Zstd_Huffman;
