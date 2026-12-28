with Zlib.Zstd_Limits;

with Interfaces;

with Zlib.Zstd_Bits;
with Zlib.Zstd_FSE;
with Zlib.Zstd_Tables;

package body Zlib.Zstd_Encoder is

   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   package Stream_Bits renames Zlib.Zstd_Bits;
   package FSE renames Zlib.Zstd_FSE;
   package Huffman renames Zlib.Zstd_Huffman;
   package Tables renames Zlib.Zstd_Tables;

   procedure Put_LE
     (Target : in out Zstd_Output.Buffer;
      Value  : Interfaces.Unsigned_64;
      Count  : Natural);

   procedure Put_LE
     (Target : in out Zstd_Output.Buffer;
      Value  : Interfaces.Unsigned_64;
      Count  : Natural) is
   begin
      for Index in 0 .. Count - 1 loop
         Target.Append
           (Byte (Interfaces.Shift_Right (Value, 8 * Index) and 16#FF#));
      end loop;
   end Put_LE;

   --------------------------------------------------------------------------
   --  Literals
   --------------------------------------------------------------------------

   Literal_Capacity : constant := Block_Max * Huffman.Max_Bits / 8 + 4;

   procedure Write_Literals
     (Writer : in out Stream_Bits.Backward_Writer;
      Scratch : in out Heap_Bytes.Holder;
      Lits   : Byte_Array;
      Target : in out Zstd_Output.Buffer;
      Cache  : in out Entropy;
      Status : out Status_Code;
      Fast_Raw : Boolean);

   procedure Write_Literals
     (Writer : in out Stream_Bits.Backward_Writer;
      Scratch : in out Heap_Bytes.Holder;
      Lits   : Byte_Array;
      Target : in out Zstd_Output.Buffer;
      Cache  : in out Entropy;
      Status : out Status_Code;
      Fast_Raw : Boolean)
   is
      use type Heap_Bytes.Byte_Array_Access;
      Regen : constant Natural := Lits'Length;

      procedure Write_Raw;

      procedure Write_Raw is
      begin
         if Regen < 32 then
            Target.Append (Byte (Regen * 8));
         elsif Regen < 4_096 then
            Target.Append (Byte (4 + (Regen mod 16) * 16));
            Target.Append (Byte (Regen / 16));
         else
            Target.Append (Byte (12 + (Regen mod 16) * 16));
            Target.Append (Byte ((Regen / 16) mod 256));
            Target.Append (Byte ((Regen / 4_096) mod 256));
         end if;

         Target.Append (Lits);
      end Write_Raw;

      Frequencies : Tables.Value_Array (0 .. 255) := [others => 0];
      Table       : Huffman.Encode_Table;
      Usable      : Boolean;
   begin
      Status := Ok;

      if Fast_Raw or else Regen < 8 then
         Write_Raw;
         return;
      end if;

      --  Count large literal sections in four independent histograms
      --  to avoid serial increments of the same high-frequency byte.
      if Regen >= 8_192 then
         declare
            B, C, D : Tables.Value_Array (0 .. 255) := [others => 0];
            I : Natural := Lits'First;
         begin
            while I + 3 <= Lits'Last loop
               declare
                  A1 : Natural renames Frequencies (Natural (Lits (I)));
                  B1 : Natural renames B (Natural (Lits (I + 1)));
                  C1 : Natural renames C (Natural (Lits (I + 2)));
                  D1 : Natural renames D (Natural (Lits (I + 3)));
               begin
                  A1 := A1 + 1;
                  B1 := B1 + 1;
                  C1 := C1 + 1;
                  D1 := D1 + 1;
               end;
               I := I + 4;
            end loop;
            for Item of Lits (I .. Lits'Last) loop
               Frequencies (Natural (Item)) := Frequencies (Natural (Item)) + 1;
            end loop;
            for J in Frequencies'Range loop
               Frequencies (J) := Frequencies (J) + B (J) + C (J) + D (J);
            end loop;
         end;
      else
         for Item of Lits loop
            Frequencies (Natural (Item)) := Frequencies (Natural (Item)) + 1;
         end loop;
      end if;

      Huffman.Build_Encode (Frequencies, Table, Usable, Status);
      if Status /= Ok then
         return;
      end if;

      if not Usable then
         Write_Raw;
         return;
      end if;

      declare
         Description : Byte_Array (1 .. 512);
         Desc_Length : Natural;
         Can_Write   : Boolean;
         Cost : constant Natural := Huffman.Coded_Bits (Table, Frequencies);
         Cached : constant Natural :=
           (if Cache.Have_Tree then Huffman.Coded_Bits (Cache.Tree, Frequencies) else Natural'Last);
         Jump : constant Natural := (if Regen < 1_024 then 0 else 6);
      begin
         --  A stream always needs a stop bit. If even the cheaper
         --  payload fills the raw section, neither tree can save space.
         if Natural'Min (Cost, Cached) >= 8 * (Regen - Jump - 1) then
            Write_Raw;
            return;
         end if;
         if Cached <= Cost then
            --  A description can only make the new tree more expensive.
            Table := Cache.Tree;
            Desc_Length := 0;
            Can_Write := True;
         else
            Huffman.Write_Table
              (Table, Description, Desc_Length, Can_Write, Status);
            if Status /= Ok then
               return;
            end if;
            if Cached < Cost + 8 * Desc_Length then
               Table := Cache.Tree;
               Desc_Length := 0;
               Can_Write := True;
            end if;
         end if;
         if not Can_Write then
            Write_Raw;
            return;
         end if;

         --  Prepared encoders already own the scratch. Other encoders
         --  acquire it only on the first Huffman-coded block.
         if Scratch.Data = null then
            Heap_Bytes.Allocate (Scratch, Literal_Capacity);
         end if;
         --  One stream while it fits the narrow header, four otherwise: the
         --  single-stream form is the only one with a 10-bit size field.
         declare
            Single : constant Boolean := Regen < 1_024;
            --  Four streams share the same scratch. Each can add one stop
            --  byte to at most Max_Bits bits per literal.
            Buffer : Byte_Array renames Scratch.Data (1 .. Regen * Huffman.Max_Bits / 8 + 4);
            Body_Length : Natural := 0;

            Quarter : constant Natural := (Regen + 3) / 4;
            Sizes   : array (1 .. 4) of Natural := [others => 0];
         begin
            if Single then
               Huffman.Encode_Stream
                 (Writer, Table, Lits, Buffer, Body_Length, Status);
               if Status /= Ok then
                  Write_Raw;
                  Status := Ok;
                  return;
               end if;
            else
               for Part in 1 .. 4 loop
                  declare
                     From : constant Natural :=
                       Lits'First + (Part - 1) * Quarter;
                     To   : constant Natural :=
                       (if Part = 4 then Lits'Last
                        else Natural'Min
                               (Lits'First + Part * Quarter - 1, Lits'Last));
                  begin
                     if From > To then
                        --  Four streams need four non-empty parts.
                        Write_Raw;
                        return;
                     end if;

                     Huffman.Encode_Stream
                       (Writer, Table, Lits (From .. To), Buffer (Body_Length + 1 .. Buffer'Last),
                        Sizes (Part), Status);
                     if Status /= Ok then
                        Write_Raw;
                        Status := Ok;
                        return;
                     end if;

                     Body_Length := Body_Length + Sizes (Part);
                  end;
               end loop;
            end if;

            declare
               Total : constant Natural :=
                 Desc_Length + Jump + Body_Length;
               Kind  : constant Natural := (if Desc_Length = 0 then 3 else 2);
               Format : Natural;
               Header : Interfaces.Unsigned_64;
               Width  : Natural;
            begin
               --  Storing them raw is cheaper than a Huffman table that does
               --  not earn its keep.
               if Total >= Regen then
                  Write_Raw;
                  return;
               end if;

               if Single and then Total < 1_024 then
                  Format := 0;
                  Width := 3;
               elsif not Single and then Regen < 1_024 and then Total < 1_024
               then
                  Format := 1;
                  Width := 3;
               elsif not Single
                 and then Regen < 16_384 and then Total < 16_384
               then
                  Format := 2;
                  Width := 4;
               elsif not Single then
                  Format := 3;
                  Width := 5;
               else
                  --  A single stream whose compressed size overflows the 10-bit
                  --  field has no header to describe it.
                  Write_Raw;
                  return;
               end if;

               case Width is
                  when 3 =>
                     Header :=
                       Interfaces.Unsigned_64 (Kind)
                       + Interfaces.Unsigned_64 (Format) * 4
                       + Interfaces.Unsigned_64 (Regen) * 16
                       + Interfaces.Unsigned_64 (Total) * 16_384;
                  when 4 =>
                     Header :=
                       Interfaces.Unsigned_64 (Kind)
                       + Interfaces.Unsigned_64 (Format) * 4
                       + Interfaces.Unsigned_64 (Regen) * 16
                       + Interfaces.Unsigned_64 (Total) * 262_144;
                  when others =>
                     Header :=
                       Interfaces.Unsigned_64 (Kind)
                       + Interfaces.Unsigned_64 (Format) * 4
                       + Interfaces.Unsigned_64 (Regen) * 16
                       + Interfaces.Unsigned_64 (Total) * 4_194_304;
               end case;

               Cache.Tree := Table;
               Cache.Have_Tree := True;
               Put_LE (Target, Header, Width);

               Target.Append (Description (1 .. Desc_Length));

               if not Single then
                  Put_LE (Target, Interfaces.Unsigned_64 (Sizes (1)), 2);
                  Put_LE (Target, Interfaces.Unsigned_64 (Sizes (2)), 2);
                  Put_LE (Target, Interfaces.Unsigned_64 (Sizes (3)), 2);
               end if;

               Target.Append (Buffer (1 .. Body_Length));
            end;
         end;
      end;
   end Write_Literals;

   --------------------------------------------------------------------------
   --  Sequences
   --------------------------------------------------------------------------

   procedure Write_Sequences
     (Block  : in out Zstd_Matches.Sequence_Block;
      Target : in out Zstd_Output.Buffer;
      Cache  : in out Entropy;
      Status : out Status_Code);
#if ZSTD_X86'Defined then
   pragma Machine_Attribute (Write_Sequences, "target_clones", "bmi2,default");
#end if;
   procedure Write_Sequences
     (Block  : in out Zstd_Matches.Sequence_Block;
      Target : in out Zstd_Output.Buffer;
      Cache  : in out Entropy;
      Status : out Status_Code)
   is
      Count : constant Natural := Block.Count;
      Lit_Freq renames Block.Lit_Freq;
      Mat_Freq renames Block.Mat_Freq;
      Off_Freq renames Block.Off_Freq;

      --  Every observed symbol occurs in at least one sequence.
      --  The sequence count therefore bounds all three alphabets.
      function Pick_Log (Ceiling : Positive) return Positive is
        (if Count <= 32 then 5 else Positive'Min (Ceiling, Tables.Highest_Bit (Count - 1) + 1));

   begin
      Status := Ok;

      if Count = 0 then
         Target.Append (0);
         return;
      end if;

      --  Number of sequences. The two-byte form reaches 32511 -- its lead byte
      --  is 128 + Count / 256 and may not exceed 254 -- and only past that does
      --  the three-byte form apply, which biases by 16#7F00# and would go
      --  negative if used any earlier.
      if Count < 128 then
         Target.Append (Byte (Count));
      elsif Count < 16#7F00# then
         Target.Append (Byte (128 + Count / 256));
         Target.Append (Byte (Count mod 256));
      else
         Target.Append (255);
         Put_LE (Target, Interfaces.Unsigned_64 (Count - 16#7F00#), 2);
      end if;

      --  Reserve the mode byte. A repeated normalized distribution uses
      --  the same code table, so its description can be omitted entirely.
      Target.Append (0);

      declare
         Mode_Position : constant Natural := Target.Length;
         Modes : Byte := 0;
         Lit_Max : Natural := 0;
         Off_Max : Natural := 0;
         Mat_Max : Natural := 0;
      begin
         for Code in 0 .. Tables.Max_Literal_Code loop
            if Lit_Freq (Code) > 0 then
               Lit_Max := Code;
            end if;
         end loop;
         for Code in 0 .. 31 loop
            if Off_Freq (Code) > 0 then
               Off_Max := Code;
            end if;
         end loop;
         for Code in 0 .. Tables.Max_Match_Code loop
            if Mat_Freq (Code) > 0 then
               Mat_Max := Code;
            end if;
         end loop;

         declare
            Lit_Log : constant Natural := Pick_Log (9);
            Off_Log : constant Natural := Pick_Log (8);
            Mat_Log : constant Natural := Pick_Log (9);

            Lit_Counts : Tables.Count_Array (0 .. Lit_Max);
            Off_Counts : Tables.Count_Array (0 .. Off_Max);
            Mat_Counts : Tables.Count_Array (0 .. Mat_Max);

            Lit_Table : FSE.Encode_Table;
            Off_Table : FSE.Encode_Table;
            Mat_Table : FSE.Encode_Table;

            procedure Describe (Slot, Log : Positive; Counts : Tables.Count_Array) is
               Old : Description renames Cache.Tables (Slot);
               Fresh : Description;
               Weight : constant Byte := 2 ** (8 - 2 * Slot);
            begin
               FSE.Write_Counts (Counts, Log, Counts'Last, Fresh.Data, Fresh.Length, Status);
               if Status /= Ok then
                  return;
               end if;
               if Fresh.Length = Old.Length
                 and then Fresh.Data (1 .. Fresh.Length) = Old.Data (1 .. Old.Length)
               then
                  Modes := Modes + 3 * Weight;
               else
                  Modes := Modes + 2 * Weight;
                  Old := Fresh;
                  Target.Append (Fresh.Data (1 .. Fresh.Length));
               end if;
            end Describe;
         begin
            --  For short messages the descriptions generally cost more
            --  than coding a few symbols with the predefined tables.
            if Count <= 8 and then Off_Max <= Tables.Max_Offset_Code then
               for Item of Cache.Tables loop
                  Item.Length := 0;
               end loop;
               FSE.Build_Encode (Tables.Literal_Default, Tables.Literal_Log, Lit_Table, Status);
               if Status = Ok then
                  FSE.Build_Encode (Tables.Offset_Default, Tables.Offset_Log, Off_Table, Status);
               end if;
               if Status = Ok then
                  FSE.Build_Encode (Tables.Match_Default, Tables.Match_Log, Mat_Table, Status);
               end if;
               if Status /= Ok then
                  return;
               end if;
            else
               FSE.Normalize
                 (Lit_Freq, Count, Lit_Max, Lit_Log, Lit_Counts, Status);
               if Status /= Ok then
                  return;
               end if;
               FSE.Normalize
                 (Off_Freq, Count, Off_Max, Off_Log, Off_Counts, Status);
               if Status /= Ok then
                  return;
               end if;
               FSE.Normalize
                 (Mat_Freq, Count, Mat_Max, Mat_Log, Mat_Counts, Status);
               if Status /= Ok then
                  return;
               end if;

               Describe (1, Lit_Log, Lit_Counts);
               if Status = Ok then
                  Describe (2, Off_Log, Off_Counts);
               end if;
               if Status = Ok then
                  Describe (3, Mat_Log, Mat_Counts);
               end if;
               if Status /= Ok then
                  return;
               end if;

               FSE.Build_Encode (Lit_Counts, Lit_Log, Lit_Table, Status);
               if Status /= Ok then
                  return;
               end if;
               FSE.Build_Encode (Off_Counts, Off_Log, Off_Table, Status);
               if Status /= Ok then
                  return;
               end if;
               FSE.Build_Encode (Mat_Counts, Mat_Log, Mat_Table, Status);
               if Status /= Ok then
                  return;
               end if;
               Target.Replace (Mode_Position, Modes);
            end if;

            --  The bitstream. Everything below is written in reverse of the
            --  order the decoder reads it, because an FSE state depends on the
            --  symbols that come after it: the encoder must walk the sequences
            --  backwards, and the backward writer undoes that.
            declare
               W : Stream_Bits.Backward_Writer renames Block.Writer;

               Lit_State : Natural;
               Off_State : Natural;
               Mat_State : Natural;

               Last : constant Natural := Count - 1;

               procedure Put_Extras (Index : Natural) with Inline_Always;
               procedure Put_Extras (Index : Natural) is
                  Item : Zstd_Matches.Sequence renames Block.Items (Index);
               begin
                  if Item.Width <= 56 then
                     Stream_Bits.Write_Group (W, Item.Extra, Item.Width);
                  else
                     Stream_Bits.Write_Group (W, Item.Extra and 16#FFFF_FFFF#, 32);
                     Stream_Bits.Write_Group (W, Interfaces.Shift_Right (Item.Extra, 32), Item.Width - 32);
                  end if;
               end Put_Extras;

            begin
               Stream_Bits.Reset (W);

               --  The states start on the LAST sequence, which is the first one
               --  the decoder will meet.
               FSE.Init_Encode (Lit_Table, Block.Items (Last).Lit, Lit_State, W);
               FSE.Init_Encode (Off_Table, Block.Items (Last).Off, Off_State, W);
               FSE.Init_Encode (Mat_Table, Block.Items (Last).Mat, Mat_State, W);

               Put_Extras (Last);

               for Index in reverse 0 .. Last - 1 loop
                  --  Transitions, written in reverse of the decoder's update
                  --  order (literal, match, offset).
                  declare
                     Item : Zstd_Matches.Sequence renames Block.Items (Index);
                     Value : Interfaces.Unsigned_32;
                     Width : Natural;
                  begin
                     FSE.Encode_Sequence
                       (Off_Table, Mat_Table, Lit_Table, Item.Off, Item.Mat, Item.Lit,
                        Off_State, Mat_State, Lit_State, Value, Width);
                     if Width + Item.Width <= 56 then
                        Stream_Bits.Write_Group
                          (W, Interfaces.Unsigned_64 (Value) or Interfaces.Shift_Left (Item.Extra, Width),
                           Width + Item.Width);
                     else
                        Stream_Bits.Write_Group (W, Interfaces.Unsigned_64 (Value), Width);
                        Put_Extras (Index);
                     end if;
                  end;
               end loop;

               --  Initial states, again reversed: the decoder reads literal,
               --  offset, match.
               FSE.Flush_Encode (Mat_Table, Mat_State, W);
               FSE.Flush_Encode (Off_Table, Off_State, W);
               FSE.Flush_Encode (Lit_Table, Lit_State, W);

               declare
                  Size : Natural;
               begin
                  Stream_Bits.Finish (W, Size);
                  Target.Append (W, Size);
               end;
            end;
         end;
      end;
   end Write_Sequences;

   --------------------------------------------------------------------------

   procedure Pack
     (Plain : Byte_Array; E : in out State; Final : Boolean; Output : out Byte_Array;
      Written : out Natural; Status : out Status_Code)
   is
      Position : constant Positive := Plain'First + E.Prefix;
      Stop : constant Natural := Plain'Last;
      Block : Zstd_Matches.Sequence_Block renames Zstd_Matches.Scratch (E.Index).all;
      Cache : Entropy := E.Cache;
      Raw_Size : constant Natural := Stop - Position + 1;
      Mode : Zstd_Matches.Block_Mode := Zstd_Matches.Search_Matches;
      --  With very large strides the literal pass otherwise costs
      --  more than the match search. Keep matches and skip building
      --  a Huffman tree for nearly all-literal blocks.
      function Broad_Alphabet return Boolean is
         Seen : array (Byte) of Boolean := [others => False];
         Count : Natural := 0;
      begin
         --  Sample four regions. A small alphabet still pays for a
         --  Huffman tree even if the sparse search found no matches.
         if Raw_Size < 1_024 then
            return False;
         end if;
         for Part in 0 .. 3 loop
            declare
               Start : constant Positive := Position + Part * (Raw_Size / 4);
            begin
               for Item of Plain (Start .. Start + 127) loop
                  if not Seen (Item) then
                     Seen (Item) := True;
                     Count := Count + 1;
                     if Count > 48 then
                        return True;
                     end if;
                  end if;
               end loop;
            end;
         end loop;
         return False;
      end Broad_Alphabet;
      Sparse : constant Boolean := E.Level <= -128 and then E.Options.Strategy in Zstd_Auto | Zstd_Fast
        and then Broad_Alphabet;
      procedure Put_Block_Header (Size, Kind : Natural; Base : Natural := 0; Last : Boolean := Final) is
         Value : Natural := Boolean'Pos (Last) + Kind * 2 + 8 * Size;
      begin
         for I in 1 .. 3 loop
            Output (Base + I) := Byte (Value mod 256);
            Value := Value / 256;
         end loop;
         Written := Base + Size + 3;
      end Put_Block_Header;
      Encoded : Zstd_Output.Buffer renames E.Payload;

      --  On a sparse search, an incompressible region can mask a
      --  narrow alphabet. Test both halves before giving up on coding.
      procedure Try_Split is
         Half : constant Natural := Raw_Size / 2;
         function Narrow (Start : Positive) return Boolean is
            Seen : array (Byte) of Boolean := [others => False];
            Count : Natural := 0;
         begin
            for Part in 0 .. 7 loop
               declare
                  I : constant Positive := Start + Part * (Half / 8);
               begin
                  for B of Plain (I .. I + 31) loop
                     if not Seen (B) then
                        Seen (B) := True;
                        Count := Count + 1;
                        if Count > 48 then
                           return False;
                        end if;
                     end if;
                  end loop;
               end;
            end loop;
            return True;
         end Narrow;
         Left : constant Boolean := Narrow (Position);
         Right : constant Boolean := Narrow (Position + Half);
         Cut : constant Natural := Position + Half;
         First : constant Positive := (if Left then Position else Cut);
         Last : constant Positive := (if Left then Cut - 1 else Stop);
         Other : constant Natural := Raw_Size - (Last - First + 1);
      begin
         if Left = Right then
            return;
         end if;
         Write_Literals (Block.Writer, E.Literal_Scratch, Plain (First .. Last), Encoded, Cache, Status, False);
         if Status /= Ok then
            return;
         end if;
         Encoded.Append (0);
         --  Include both block headers in the comparison. This keeps
         --  the one-block bound and commits the new table only on success.
         if Encoded.Length + Other + 6 >= Raw_Size + 3 then
            return;
         end if;
         if Left then
            Put_Block_Header (Encoded.Length, 2, Last => False);
            Encoded.Copy_To (Output (4 .. Written));
            Output (Written + 4 .. Written + 3 + Other) := Plain (Cut .. Stop);
            Put_Block_Header (Other, 0, Written);
         else
            Put_Block_Header (Other, 0, Last => False);
            Output (4 .. Written) := Plain (Position .. Cut - 1);
            Encoded.Copy_To (Output (Written + 4 .. Written + 3 + Encoded.Length));
            Put_Block_Header (Encoded.Length, 2, Written);
         end if;
         E.Cache := Cache;
      end Try_Split;
   begin
      Status := Ok;
      Written := 0;
      Block.Count := 0;
      Block.Used := 0;
      Block.Cursor := Position;
      Block.Repeats := E.Repeats;
      Block.Independent := E.Independent;
      Block.Lit_Freq := [others => 0];
      Block.Mat_Freq := [others => 0];
      Block.Off_Freq := [others => 0];
      Encoded.Clear;
      if E.Options.Cancel = null and then (E.Level <= -16 or else E.Level = 0 or else E.Level >= 3)
        --  Bound the cost of sampling retained history. Large-window
        --  lazy searches can afford a longer scan to avoid indexing noise.
        and then E.Prefix <= (if E.Level in 6 .. 12 and then E.Options.Strategy in Zstd_Auto | Zstd_Lazy
                              and then E.Options.Window_Log >= 21 then 2 ** 22 else 2 ** 20)
      then
         Mode := Zstd_Matches.Classify
           (E.Index, Plain, Position,
            Allow_Literals => E.Level in 6 .. 12 and then E.Options.Strategy in Zstd_Auto | Zstd_Lazy);
      end if;
      case Mode is
         when Zstd_Matches.Raw_Block =>
            Output (4 .. Raw_Size + 3) := Plain (Position .. Stop);
            Put_Block_Header (Raw_Size, 0);
            return;
         when Zstd_Matches.Search_Matches =>
            Zstd_Matches.Parse (E.Index, Plain, Position, E.Level, E.Options, Block,
                                Save_Prefix => Final and then E.Prepared_Prefix);
         when Zstd_Matches.Literal_Block =>
            null;
      end case;
      if Sparse and then Block.Count = 0 then
         if Raw_Size >= 16_384 and then not E.Independent then
            Try_Split;
            if Written /= 0 or else Status /= Ok then
               return;
            end if;
         end if;
         Output (4 .. Raw_Size + 3) := Plain (Position .. Stop);
         Put_Block_Header (Raw_Size, 0);
         return;
      elsif Block.Count = 0 then
         --  Sparse negative levels often leave a whole block of literals.
         Write_Literals (Block.Writer, E.Literal_Scratch, Plain (Position .. Stop), Encoded, Cache, Status, False);
      else
         declare
            Count : constant Natural := Block.Used + (Stop - Block.Cursor + 1);
         begin
            Block.Literals (Block.Used + 1 .. Count) := Plain (Block.Cursor .. Stop);
            Write_Literals (Block.Writer, E.Literal_Scratch, Block.Literals (1 .. Count), Encoded, Cache, Status,
                            Fast_Raw => Sparse and then Count > Raw_Size * 7 / 8);
         end;
      end if;
      if Status = Ok then
         Write_Sequences (Block, Encoded, Cache, Status);
      end if;
      if Status /= Ok then
         return;
      end if;
      if Encoded.Length >= Raw_Size then
         Output (4 .. Raw_Size + 3) := Plain (Position .. Stop);
         Put_Block_Header (Raw_Size, 0);
      else
         E.Cache := Cache;
         E.Repeats := Block.Repeats;
         Encoded.Copy_To (Output (4 .. Encoded.Length + 3));
         Put_Block_Header (Encoded.Length, 2);
      end if;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when Constraint_Error =>
         Status := Invalid_Block_Type;
      when Zstd_Matches.Interrupted =>
         Status := Cancelled;
   end Pack;

   procedure Reserve
     (E : in out State; Window : Positive; Optimize : Boolean := True;
      Two_Pass : Boolean := True; Large_Index : Boolean := True) is
   begin
      E.Prepared_Prefix := False;
      Heap_Bytes.Allocate (E.Buffer, Block_Max + Window + Natural'Min (Window, 8 * Block_Max));
      Zstd_Matches.Reserve (E.Index, Optimize, Window > Block_Max, Two_Pass => Two_Pass,
                            Far_Log => Zstd_Matches.History_Bits (Window, Large_Index));
      --  At most one sequence per three bytes. Each needs at most 12
      --  bytes including extra bits and FSE transitions, plus table headers.
      Heap_Bytes.Allocate (E.Literal_Scratch, Literal_Capacity);
      E.Payload.Reserve (6 * Block_Max);
   end Reserve;

   procedure Initialize
     (E : in out State;
      Level : Zstd_Level;
      Dictionary : Byte_Array;
      Status : out Status_Code;
      Options : Zstd_Options := (others => <>))
   is
      Info : Zstd_Dictionaries.Description;
      History : Heap_Bytes.Byte_Array_Access;
      use type Heap_Bytes.Byte_Array_Access;
      Reuse : Boolean;
   begin
      if Options.Max_Memory_Bytes < Zstd_Limits.Encoder (Options) then
         Status := Insufficient_Memory;
         return;
      end if;
      if Dictionary'Length = 0 and then Options.Dictionaries.Head /= null then
         Zstd_Dictionaries.Resolve (Options.Dictionaries, 0, True, Info, History);
         Status := Ok;
      else
         Zstd_Dictionaries.Parse (Dictionary, Info, Status);
      end if;
      if Status /= Ok then
         return;
      end if;
      E.Level := Level;
      Reuse := E.Prepared_Prefix and then History /= null
        and then E.Options.Dictionaries.Head = Options.Dictionaries.Head
        and then E.Options.Window_Log = Options.Window_Log;
      E.Prepared_Prefix := False;
      Zstd_Matches.Reset (E.Index, Same_Dictionary => Reuse);
      E.Options := Options;
      E.Independent := False;
      E.Cache.Have_Tree := False;
      for Description of E.Cache.Tables loop
         Description.Length := 0;
      end loop;
      E.ID := Info.ID;
      E.Repeats := Info.Repeats;
      E.Skip := 0;
      E.Prefix := Natural'Min
        (2 ** Options.Window_Log, (if History = null then Dictionary'Length - Info.Header else History'Length));
      if E.Buffer.Data = null or else E.Buffer.Data'Length < Block_Max + 2 ** Options.Window_Log then
         --  Leave room for several blocks before moving a large history.
         --  A prepared workspace already supplies its fixed allocation.
         Heap_Bytes.Allocate (E.Buffer, Block_Max + 2 ** Options.Window_Log
                              + Natural'Min (2 ** Options.Window_Log, 8 * Block_Max));
      end if;
      if E.Prefix > 0 and then not Reuse then
         if History = null then
            E.Buffer.Data (1 .. E.Prefix) := Dictionary (Dictionary'Last - E.Prefix + 1 .. Dictionary'Last);
         else
            E.Buffer.Data (1 .. E.Prefix) := History (History'Last - E.Prefix + 1 .. History'Last);
         end if;
      end if;
      E.Prepared_Prefix := History /= null;
      Zstd_XXH64.Reset (E.Hash);
   end Initialize;

   procedure Forget_History (E : in out State) is
   begin
      E.Skip := 0;
      E.Prefix := 0;
      E.Prepared_Prefix := False;
      Zstd_Matches.Reset (E.Index);
   end Forget_History;

   function Header
     (E : State; Length : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last) return Byte_Array is
      Data : Byte_Array (1 .. 18);
      Used : Natural := 0;
      procedure Put (Value : Interfaces.Unsigned_64; Width : Positive) is
      begin
         for I in 0 .. Width - 1 loop
            Used := Used + 1;
            Data (Used) := Byte (Interfaces.Shift_Right (Value, 8 * I) and 255);
         end loop;
      end Put;
      Width : constant Natural :=
        (if not E.Options.Emit_Content_Size or else Length = Interfaces.Unsigned_64'Last then 0
         elsif Length <= 16#FFFF_FFFF# then 4 else 8);
   begin
      if not E.Options.Magicless then
         Put (16#FD2F_B528#, 4);
      end if;
      Put ((if E.ID = 0 then 0 else 3) + (if E.Options.Checksum then 4 else 0)
           + (case Width is when 4 => 128, when 8 => 192, when others => 0), 1);
      Put (Interfaces.Unsigned_64 ((E.Options.Window_Log - 10) * 8), 1);
      if E.ID /= 0 then
         Put (Interfaces.Unsigned_64 (E.ID), 4);
      end if;
      if Width > 0 then
         Put (Length, Width);
      end if;
      return Data (1 .. Used);
   end Header;

   procedure Encode_Buffer
     (E : in out State; Size : Natural; Flush : Flush_Mode;
      Output : out Byte_Array; Written : out Natural; Status : out Status_Code)
   is
      Total : constant Natural := E.Prefix + Size;
      Indexed : Boolean := False;
      --  Match indices are relative to the live history. Slide the
      --  array bounds to one without moving the underlying storage.
      subtype Region is Byte_Array (1 .. Total);
      procedure Compress (Plain : Region) is
      begin
         Pack (Plain, E, Flush = Finish, Output, Written, Status);
      end Compress;
      Input : Byte_Array renames E.Buffer.Data (E.Skip + E.Prefix + 1 .. E.Skip + Total);
   begin
      Written := 0;
      Status := Ok;
      if E.Options.Cancel /= null and then E.Options.Cancel.all then
         Status := Cancelled;
         return;
      end if;
      if Flush /= Finish then
         E.Prepared_Prefix := False;
      end if;
      if E.Options.Checksum then
         Zstd_XXH64.Update (E.Hash, Input);
      end if;
      if Size = 0 then
         Output (1 .. 3) := [1, 0, 0];
         Written := 3;
      elsif Size > 1 and then Zstd_Matches.Common
        (Input, Input'First, Input'First + 1, Size - 1, E.Options.Use_SIMD) = Size - 1
      then
         --  A repeated block leaves both entropy tables and repeat offsets unchanged.
         Output (1) := Byte (2 + Boolean'Pos (Flush = Finish) + 8 * (Size mod 32));
         Output (2) := Byte ((Size / 32) mod 256);
         Output (3) := Byte (Size / 8_192);
         Output (4) := Input (Input'First);
         Written := 4;
      else
         Compress (E.Buffer.Data (E.Skip + 1 .. E.Skip + Total));
         Indexed := True;
         if Status /= Ok then
            return;
         end if;
      end if;
      if Flush = Finish then
         if E.Options.Checksum then
            declare
               Hash : constant Interfaces.Unsigned_64 := Zstd_XXH64.Digest (E.Hash);
            begin
               for I in 0 .. 3 loop
                  Written := Written + 1;
                  Output (Written) := Byte (Interfaces.Shift_Right (Hash, 8 * I) and 255);
               end loop;
            end;
         end if;
      elsif Flush = Full_Flush then
         Forget_History (E);
      else
         E.Prefix := Natural'Min (2 ** E.Options.Window_Log, Total);
         Zstd_Matches.Slide (E.Index, Total - E.Prefix, Indexed);
         E.Skip := E.Skip + Total - E.Prefix;
      end if;
   end Encode_Buffer;

   procedure Make_Room (E : in out State) is
   begin
      if E.Skip + E.Prefix + Block_Max > E.Buffer.Data'Length then
         E.Buffer.Data (1 .. E.Prefix) := E.Buffer.Data (E.Skip + 1 .. E.Skip + E.Prefix);
         E.Skip := 0;
      end if;
   end Make_Room;

   procedure Append (E : in out State; Used : Natural; Input : Byte_Array) is
   begin
      if Used = 0 then
         Make_Room (E);
      end if;
      E.Buffer.Data (E.Skip + E.Prefix + Used + 1 .. E.Skip + E.Prefix + Used + Input'Length) := Input;
   end Append;

   procedure Block_Into
     (E : in out State; Input : Byte_Array; Flush : Flush_Mode;
      Output : out Byte_Array; Written : out Natural; Status : out Status_Code)
   is
   begin
      Append (E, 0, Input);
      Encode_Buffer (E, Input'Length, Flush, Output, Written, Status);
   end Block_Into;

   function Encode_Block
     (E : in out State;
      Input : Byte_Array;
      Flush : Flush_Mode;
      Status : out Status_Code) return Byte_Array
   is
      Storage : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Block_Max + 7);
      Data : Byte_Array renames Storage.Data.all;
      Written : Natural;
   begin
      Block_Into (E, Input, Flush, Data, Written, Status);
      return Data (1 .. Written);
   end Encode_Block;

   procedure Independent_Block
     (E : in out State; Input : Byte_Array; Status : out Status_Code; Level : Zstd_Level;
      Dictionary, Overlap : Byte_Array; Options : Zstd_Options; Output : out Byte_Array; Written : out Natural)
   is
      Local : Zstd_Options := Options;
   begin
      Written := 0;
      Status := Ok;
      if Input'Length = 0 then
         return;
      end if;
      Local.Window_Log := 17;
      Local.Checksum := False;
      Initialize (E, Level, Dictionary, Status, Local);
      if Status /= Ok then
         return;
      end if;
      if Overlap'Length > 0 then
         E.Prepared_Prefix := False;
         E.Prefix := Overlap'Length;
         E.Buffer.Data (1 .. E.Prefix) := Overlap;
      end if;
      E.Independent := True;
      Block_Into (E, Input, No_Flush, Output, Written, Status);
   end Independent_Block;

   procedure Pump
     (E : in out State; Buffer : out Byte_Array;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Length : Interfaces.Unsigned_64; Status : out Status_Code)
   is
      Written, Used, Count : Natural := 0;
   begin
      Write (Header (E, Length));
      loop
         if Used = 0 then
            Make_Room (E);
         end if;
         Read (E.Buffer.Data (E.Skip + E.Prefix + Used + 1 .. E.Skip + E.Prefix + Block_Max), Count);
         if Count > Block_Max - Used then
            raise Status_Error with "Zstandard read exceeds buffer";
         end if;
         Used := Used + Count;
         if Used = Block_Max or else Count = 0 then
            declare
               Mode : constant Flush_Mode := (if Count = 0 then Finish else No_Flush);
            begin
               Encode_Buffer (E, Used, Mode, Buffer, Written, Status);
               if Status /= Ok then
                  return;
               end if;
               Write (Buffer (1 .. Written));
            end;
            Used := 0;
         end if;
         exit when Count = 0;
      end loop;
   end Pump;

   procedure Encode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>);
      Length : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
   is
      E : State;
      Buffer : Heap_Bytes.Holder;
   begin
      Initialize (E, Level, Dictionary, Status, Options);
      if Status /= Ok then
         return;
      end if;
      Heap_Bytes.Allocate (Buffer, Block_Max + 7);
      Pump (E, Buffer.Data.all, Read, Write, Length, Status);
   end Encode_Stream;

   function Encode
     (Plain : Byte_Array;
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array
   is
      Output : Zstd_Output.Buffer (Natural'Last);
      Taken : Natural := 0;

      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Plain'Length - Taken);
         if Count > 0 then
            Bytes (Bytes'First .. Bytes'First + Count - 1) :=
              Plain (Plain'First + Taken .. Plain'First + (Taken + Count - 1));
            Taken := Taken + Count;
         end if;
      end Read;

      procedure Write (Bytes : Byte_Array) is
      begin
         Output.Append (Bytes);
      end Write;
   begin
      if Options.Max_Memory_Bytes < Zstd_Limits.Encoder (Options) + 6 * Interfaces.Unsigned_64 (Plain'Length) then
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
      end if;
      Encode_Stream (Read'Access, Write'Access, Status, Level, Dictionary, Options, Plain'Length);
      if Status /= Ok then
         return [1 .. 0 => 0];
      end if;
      return Output.Result;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
   end Encode;
end Zlib.Zstd_Encoder;
