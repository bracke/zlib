with Ada.Unchecked_Deallocation;

with Zlib.Brotli_Tables;
with Zlib.Heap_Bytes;

package body Zlib.Brotli_Decoder is
   use type Interfaces.Unsigned_64;
   use type Zlib.Heap_Bytes.Byte_Array_Access;

   package Tables renames Zlib.Brotli_Tables;

   --  Raised inside Decode and turned into a status before it returns.
   Huffman_Error  : exception;
   Distance_Error : exception;
   Format_Error   : exception;
   Truncated      : exception;
   Too_Large      : exception;

   Max_Length : constant := 15;

   type Natural_Array is array (Natural range <>) of Natural;
   --  Context maps hold zero-based tree indices. A block has at most 256 trees.
   subtype Context_Index is Natural range 0 .. 255;
   type Context_Map is array (Natural range <>) of Context_Index with Component_Size => 8;
   type Count_Table is array (Natural range <>, Natural range <>) of Natural;

   --  Every prefix code of one kind in a meta-block: the canonical number of
   --  codes of each length, and the symbols in code order, one row of
   --  Alphabet entries per code. Single holds the symbol of a code with only
   --  one symbol, which takes no bits to read.
   type Code_Group (Codes, Alphabet, Cells : Positive) is record
      Counts  : Count_Table (1 .. Codes, 0 .. Max_Length) := [others => [others => 0]];
      Symbols : Natural_Array (1 .. Cells) := [others => 0];
      Single  : Natural_Array (1 .. Codes) := [others => Natural'Last];
   end record;
   type Code_Group_Access is access Code_Group;
   procedure Free is new Ada.Unchecked_Deallocation (Code_Group, Code_Group_Access);
   procedure Free_Bytes is new Ada.Unchecked_Deallocation (Byte_Array, Zlib.Heap_Bytes.Byte_Array_Access);

   type Length_Code is record
      Base, Extra : Natural;
   end record;
   type Length_Codes is array (Natural range <>) of Length_Code;

   Insert_Lengths : constant Length_Codes (0 .. 23) :=
     [(0, 0), (1, 0), (2, 0), (3, 0), (4, 0), (5, 0), (6, 1), (8, 1), (10, 2), (14, 2), (18, 3), (26, 3),
      (34, 4), (50, 4), (66, 5), (98, 5), (130, 6), (194, 7), (322, 8), (578, 9), (1090, 10), (2114, 12),
      (6210, 14), (22594, 24)];
   Copy_Lengths : constant Length_Codes (0 .. 23) :=
     [(2, 0), (3, 0), (4, 0), (5, 0), (6, 0), (7, 0), (8, 0), (9, 0), (10, 1), (12, 1), (14, 2), (18, 2),
      (22, 3), (30, 3), (38, 4), (54, 4), (70, 5), (102, 5), (134, 6), (198, 7), (326, 8), (582, 9),
      (1094, 10), (2118, 24)];
   Block_Lengths : constant Length_Codes (0 .. 25) :=
     [(1, 2), (5, 2), (9, 2), (13, 2), (17, 3), (25, 3), (33, 3), (41, 3), (49, 4), (65, 4), (81, 4),
      (97, 4), (113, 5), (145, 5), (177, 5), (209, 5), (241, 6), (305, 6), (369, 7), (497, 8), (753, 9),
      (1265, 10), (2289, 11), (4337, 12), (8433, 13), (16625, 24)];

   Code_Length_Order : constant Natural_Array (0 .. 17) :=
     [1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15];

   --  The insert and copy length codes of each 64-symbol cell of the
   --  insert-and-copy alphabet start at these codes.
   Cell_Insert : constant Natural_Array (0 .. 10) := [0, 0, 0, 0, 8, 8, 0, 16, 8, 16, 16];
   Cell_Copy   : constant Natural_Array (0 .. 10) := [0, 8, 0, 8, 0, 8, 16, 0, 16, 8, 16];

   function Dictionary_Offsets return Natural_Array is
      Result : Natural_Array (4 .. 25) := [others => 0];
   begin
      for Length in 4 .. 24 loop
         Result (Length + 1) := Result (Length) + Length * 2 ** Tables.Dictionary_Bits (Length);
      end loop;
      return Result;
   end Dictionary_Offsets;

   Word_Offsets : constant Natural_Array (4 .. 25) := Dictionary_Offsets;

   --  The number of bits that hold Value.
   function Width (Value : Natural) return Natural is
      Result : Natural := 0;
      Rest   : Natural := Value;
   begin
      while Rest > 0 loop
         Result := Result + 1;
         Rest := Rest / 2;
      end loop;
      return Result;
   end Width;

   subtype U64 is Interfaces.Unsigned_64;

   function Run
     (Input : Byte_Array; Max_Output_Bytes : U64; Status : out Status_Code;
      Read : access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Decoded_Size : out Interfaces.Unsigned_64) return Byte_Array
   is
      Stopped : exception;
      Window : Natural;
      Capacity : Natural := Natural (U64'Min (Max_Output_Bytes, U64 (Natural'Last)));
      Pending : Natural := 0;
      Chunk : Byte_Array (1 .. 4_096);
      Last : Natural := 0;
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Store : Zlib.Heap_Bytes.Holder;
      Length : U64 := 0;
      Position : Natural := (if Read = null then Input'First else 1);
      Buffer : Interfaces.Unsigned_64 := 0;
      Held : Natural := 0;

      function More return Boolean is
      begin
         if Read = null then
            return Position <= Input'Last;
         elsif Position > Last then
            Read (Chunk, Last);
            Check_Read_Count (Last, Chunk'Length);
            Position := 1;
         end if;
         return Position <= Last;
      end More;

      function Bits (Count : Natural) return Natural is
         Result : Natural;
      begin
         if Count = 0 then
            return 0;
         end if;
         while Held < Count loop
            if not More then
               raise Truncated;
            end if;
            Buffer := Buffer or Interfaces.Shift_Left
              (Interfaces.Unsigned_64 (if Read = null then Input (Position) else Chunk (Position)), Held);
            Position := Position + 1;
            Held := Held + 8;
         end loop;
         Result := Natural (Buffer and (Interfaces.Shift_Left (1, Count) - 1));
         Buffer := Interfaces.Shift_Right (Buffer, Count);
         Held := Held - Count;
         return Result;
      end Bits;

      --  Drop the bits up to the next byte boundary, which must be zero.
      procedure Align is
      begin
         if Bits (Held mod 8) /= 0 then
            raise Format_Error;
         end if;
      end Align;

      function Slot (Index : U64) return Natural is
        (Natural (Index mod U64 (Capacity)));

      procedure Drain is
         Continue : Boolean := True;
      begin
         if Pending > 0 then
            Consumer (Store.Data (Slot (Length - U64 (Pending)) .. Slot (Length - 1)), Continue);
            Decoded_Size := Length;
            Pending := 0;
            if not Continue then
               raise Stopped;
            end if;
         end if;
      end Drain;

      procedure Put (Value : Byte) is
      begin
         if Length >= Max_Output_Bytes then
            raise Too_Large;
         end if;
         if Store.Data = null or else Slot (Length) > Store.Data'Last then
            declare
               Old : Zlib.Heap_Bytes.Byte_Array_Access := Store.Data;
               Size : constant Natural :=
                 (if Old = null then 65_536
                  elsif Old'Length > Natural'Last / 2 then Natural'Last
                  else 2 * Old'Length);
            begin
               Store.Data := new Byte_Array (0 .. Natural'Min (Size, Capacity) - 1);
               if Old /= null then
                  Store.Data (0 .. Natural (Length) - 1) := Old (0 .. Natural (Length) - 1);
                  Free_Bytes (Old);
               end if;
            end;
         end if;
         Store.Data (Slot (Length)) := Value;
         Length := Length + 1;
         if Consumer /= null then
            Pending := Pending + 1;
            if Pending = 32_768 or else Length mod U64 (Capacity) = 0 then
               Drain;
            end if;
         end if;
      end Put;

      function Var_Length_8 return Natural is
         Count : Natural;
      begin
         if Bits (1) = 0 then
            return 0;
         end if;
         Count := Bits (3);
         if Count = 0 then
            return 1;
         end if;
         return 2 ** Count + Bits (Count);
      end Var_Length_8;

      --  Fill row Index of Group with the canonical code of Lengths. A code
      --  with one symbol of nonzero length, or none and a Single symbol,
      --  reads no bits.
      procedure Build
        (Group   : in out Code_Group;
         Index   : Natural;
         Lengths : Natural_Array;
         Single  : Natural := Natural'Last)
      is
         Offsets : Natural_Array (1 .. Max_Length + 1) := [others => 0];
         Base : constant Natural := Index * Group.Alphabet + 1;
         Used : Natural := 0;
         Last : Natural := 0;
      begin
         for L in 0 .. Max_Length loop
            Group.Counts (Index + 1, L) := 0;
         end loop;
         for S in Lengths'Range loop
            if Lengths (S) > 0 then
               Group.Counts (Index + 1, Lengths (S)) := Group.Counts (Index + 1, Lengths (S)) + 1;
               Used := Used + 1;
               Last := S;
            end if;
         end loop;
         Group.Single (Index + 1) := (if Used = 1 then Last elsif Used = 0 then Single else Natural'Last);
         if Used = 0 and then Single = Natural'Last then
            raise Huffman_Error;
         end if;
         for L in 1 .. Max_Length loop
            Offsets (L + 1) := Offsets (L) + Group.Counts (Index + 1, L);
         end loop;
         for S in Lengths'Range loop
            if Lengths (S) > 0 then
               Group.Symbols (Base + Offsets (Lengths (S))) := S;
               Offsets (Lengths (S)) := Offsets (Lengths (S)) + 1;
            end if;
         end loop;
      end Build;

      function Symbol (Group : Code_Group; Index : Natural) return Natural is
         Code, First, Offset : Integer := 0;
         Count : Integer;
      begin
         if Group.Single (Index + 1) /= Natural'Last then
            return Group.Single (Index + 1);
         end if;
         for L in 1 .. Max_Length loop
            Code := Code + Bits (1);
            Count := Group.Counts (Index + 1, L);
            if Code - Count < First then
               return Group.Symbols (Index * Group.Alphabet + 1 + Offset + Code - First);
            end if;
            Offset := Offset + Count;
            First := (First + Count) * 2;
            Code := Code * 2;
         end loop;
         raise Huffman_Error;
      end Symbol;

      --  The fixed variable-length code of a code length code length.
      function Code_Length_Length return Natural is
         Low : constant Natural := Bits (2);
      begin
         case Low is
            when 0 => return 0;
            when 1 => return 4;
            when 2 => return 3;
            when others =>
               if Bits (1) = 0 then
                  return 2;
               elsif Bits (1) = 0 then
                  return 1;
               else
                  return 5;
               end if;
         end case;
      end Code_Length_Length;

      procedure Read_Code (Group : in out Code_Group; Index : Natural; Alphabet : Positive) is
         Lengths : Natural_Array (0 .. Alphabet - 1) := [others => 0];
         Kind : constant Natural := Bits (2);
      begin
         if Kind = 1 then
            declare
               Count : constant Positive := Bits (2) + 1;
               Size : constant Natural := Width (Alphabet - 1);
               Listed : Natural_Array (0 .. 3) := [others => 0];
            begin
               for I in 0 .. Count - 1 loop
                  Listed (I) := Bits (Size);
                  if Listed (I) >= Alphabet or else (for some J in 0 .. I - 1 => Listed (J) = Listed (I)) then
                     raise Huffman_Error;
                  end if;
               end loop;
               case Count is
                  when 1 =>
                     Build (Group, Index, Lengths, Single => Listed (0));
                     return;
                  when 2 =>
                     Lengths (Listed (0)) := 1;
                     Lengths (Listed (1)) := 1;
                  when 3 =>
                     Lengths (Listed (0)) := 1;
                     Lengths (Listed (1)) := 2;
                     Lengths (Listed (2)) := 2;
                  when others =>
                     if Bits (1) = 0 then
                        for I in 0 .. 3 loop
                           Lengths (Listed (I)) := 2;
                        end loop;
                     else
                        Lengths (Listed (0)) := 1;
                        Lengths (Listed (1)) := 2;
                        Lengths (Listed (2)) := 3;
                        Lengths (Listed (3)) := 3;
                     end if;
               end case;
            end;
         else
            declare
               Length_Code : Code_Group (1, 18, 18);
               Code_Lengths : Natural_Array (0 .. 17) := [others => 0];
               Space : Integer := 32;
               Used : Natural := 0;
               Value : Natural;
            begin
               for I in Kind .. 17 loop
                  Value := Code_Length_Length;
                  Code_Lengths (Code_Length_Order (I)) := Value;
                  if Value /= 0 then
                     Space := Space - 32 / 2 ** Value;
                     Used := Used + 1;
                     exit when Space <= 0;
                  end if;
               end loop;
               if Used /= 1 and then Space /= 0 then
                  raise Huffman_Error;
               end if;
               Build (Length_Code, 0, Code_Lengths);
               declare
                  Next : Natural := 0;
                  Previous : Natural := 8;
                  Repeat : Natural := 0;
                  Repeat_Length : Natural := 0;
                  Left : Integer := 32_768;
               begin
                  while Next < Alphabet and then Left > 0 loop
                     Value := Symbol (Length_Code, 0);
                     if Value < 16 then
                        Repeat := 0;
                        Lengths (Next) := Value;
                        if Value /= 0 then
                           Previous := Value;
                           Left := Left - 32_768 / 2 ** Value;
                        end if;
                        Next := Next + 1;
                     else
                        declare
                           Extra : constant Natural := (if Value = 16 then 2 else 3);
                           New_Length : constant Natural := (if Value = 16 then Previous else 0);
                           Old_Repeat : Natural;
                           Delta_Count : Natural;
                        begin
                           if Repeat_Length /= New_Length then
                              Repeat := 0;
                              Repeat_Length := New_Length;
                           end if;
                           Old_Repeat := Repeat;
                           if Repeat > 0 then
                              Repeat := (Repeat - 2) * 2 ** Extra;
                           end if;
                           Repeat := Repeat + Bits (Extra) + 3;
                           Delta_Count := Repeat - Old_Repeat;
                           if Next + Delta_Count > Alphabet then
                              raise Huffman_Error;
                           end if;
                           Lengths (Next .. Next + Delta_Count - 1) := [others => Repeat_Length];
                           Next := Next + Delta_Count;
                           if Repeat_Length /= 0 then
                              Left := Left - Delta_Count * 2 ** (15 - Repeat_Length);
                           end if;
                        end;
                     end if;
                  end loop;
                  if Left /= 0 then
                     raise Huffman_Error;
                  end if;
               end;
            end;
         end if;
         Build (Group, Index, Lengths);
      end Read_Code;

      procedure Read_Context_Map (Map : out Context_Map; Trees : Positive) is
         Run_Max : Natural := 0;
      begin
         Map := [others => 0];
         if Trees = 1 then
            return;
         end if;
         if Bits (1) = 1 then
            Run_Max := Bits (4) + 1;
         end if;
         declare
            Group : Code_Group (1, Trees + Run_Max, Trees + Run_Max);
            Next : Natural := Map'First;
            Value, Run : Natural;
         begin
            Read_Code (Group, 0, Trees + Run_Max);
            while Next <= Map'Last loop
               Value := Symbol (Group, 0);
               if Value = 0 then
                  Next := Next + 1;
               elsif Value <= Run_Max then
                  Run := 2 ** Value + Bits (Value);
                  if Next + Run - 1 > Map'Last then
                     raise Format_Error;
                  end if;
                  Next := Next + Run;
               else
                  Map (Next) := Value - Run_Max;
                  Next := Next + 1;
               end if;
            end loop;
         end;
         if Bits (1) = 1 then
            declare
               Order : Context_Map (0 .. 255);
               Value : Natural;
            begin
               for I in Order'Range loop
                  Order (I) := I;
               end loop;
               for I in Map'Range loop
                  Value := Order (Map (I));
                  Order (1 .. Map (I)) := Order (0 .. Map (I) - 1);
                  Order (0) := Value;
                  Map (I) := Value;
               end loop;
            end;
         end if;
      end Read_Context_Map;

      --  Append dictionary word Word of Size bytes under transform Kind,
      --  provided it fits in Room bytes; return its transformed length.
      function Put_Word (Word, Size, Kind, Room : Natural) return Natural is
         Prefix : constant Natural := Tables.Affix_Starts (Natural (Tables.Transforms (3 * Kind)));
         Change : constant Natural := Natural (Tables.Transforms (3 * Kind + 1));
         Suffix : constant Natural := Tables.Affix_Starts (Natural (Tables.Transforms (3 * Kind + 2)));
         Prefix_Size : constant Natural := Natural (Tables.Affixes (Prefix));
         Suffix_Size : constant Natural := Natural (Tables.Affixes (Suffix));
         Text : Byte_Array (0 .. 23) := [others => 0];
         First : Natural := 0;
         Last : Integer := Size - 1;
         Place : Natural;
         Discard : Natural;

         function Upper (At_Index : Natural) return Natural is
         begin
            if Text (At_Index) < 16#C0# then
               if Text (At_Index) in Character'Pos ('a') .. Character'Pos ('z') then
                  Text (At_Index) := Text (At_Index) xor 32;
               end if;
               return 1;
            elsif Text (At_Index) < 16#E0# then
               if At_Index + 1 <= Last then
                  Text (At_Index + 1) := Text (At_Index + 1) xor 32;
               end if;
               return 2;
            else
               if At_Index + 2 <= Last then
                  Text (At_Index + 2) := Text (At_Index + 2) xor 5;
               end if;
               return 3;
            end if;
         end Upper;
      begin
         Text (0 .. Size - 1) := Byte_Array (Tables.Dictionary (Word .. Word + Size - 1));
         if Change in 1 .. 9 then
            Last := Size - 1 - Change;
         elsif Change in 12 .. 20 then
            First := Change - 11;
         end if;
         if Change = 10 and then First <= Last then
            Discard := Upper (First);
         elsif Change = 11 then
            Place := First;
            while Place <= Last loop
               Place := Place + Upper (Place);
            end loop;
         end if;
         declare
            Total : constant Natural := Prefix_Size + Natural'Max (0, Last - First + 1) + Suffix_Size;
         begin
            if Total > Room then
               raise Format_Error;
            end if;
            for I in 1 .. Prefix_Size loop
               Put (Tables.Affixes (Prefix + I));
            end loop;
            for I in First .. Last loop
               Put (Text (I));
            end loop;
            for I in 1 .. Suffix_Size loop
               Put (Tables.Affixes (Suffix + I));
            end loop;
            return Total;
         end;
      end Put_Word;

      Last_Distances : Natural_Array (1 .. 4) := [4, 11, 15, 16];

      procedure Compressed (Size : Positive) is
         type Category_Array is array (0 .. 2) of Natural;
         type Group_Array is array (0 .. 2) of Code_Group_Access;
         Block_Types : Category_Array := [others => 1];
         Current : Category_Array := [others => 0];
         Previous : Category_Array := [others => 1];
         Left : Category_Array := [others => 2 ** 28];
         Type_Codes, Count_Codes : Group_Array := [others => null];
         Literals, Commands, Distances : Code_Group_Access;
         Remaining : Natural := Size;

         procedure Release is
         begin
            for C in 0 .. 2 loop
               Free (Type_Codes (C));
               Free (Count_Codes (C));
            end loop;
            Free (Literals);
            Free (Commands);
            Free (Distances);
         end Release;

         function Block_Count (C : Natural) return Natural is
            Code : constant Length_Code := Block_Lengths (Symbol (Count_Codes (C).all, 0));
         begin
            return Code.Base + Bits (Code.Extra);
         end Block_Count;

         procedure Switch (C : Natural) is
            Value : Natural := Symbol (Type_Codes (C).all, 0);
         begin
            Value := (case Value is when 0 => Previous (C), when 1 => Current (C) + 1, when others => Value - 2);
            if Value >= Block_Types (C) then
               Value := Value - Block_Types (C);
            end if;
            Previous (C) := Current (C);
            Current (C) := Value;
            Left (C) := Block_Count (C);
         end Switch;
      begin
         for C in 0 .. 2 loop
            Block_Types (C) := Var_Length_8 + 1;
            if Block_Types (C) >= 2 then
               Type_Codes (C) := new Code_Group (1, Block_Types (C) + 2, Block_Types (C) + 2);
               Read_Code (Type_Codes (C).all, 0, Block_Types (C) + 2);
               Count_Codes (C) := new Code_Group (1, 26, 26);
               Read_Code (Count_Codes (C).all, 0, 26);
               Left (C) := Block_Count (C);
            end if;
         end loop;
         declare
            Postfix : constant Natural := Bits (2);
            Direct : constant Natural := Bits (4) * 2 ** Postfix;
            Modes : Context_Map (0 .. Block_Types (0) - 1);
            Literal_Trees, Distance_Trees : Positive;
         begin
            for I in Modes'Range loop
               Modes (I) := Bits (2);
            end loop;
            Literal_Trees := Var_Length_8 + 1;
            declare
               Literal_Map : Context_Map (0 .. 64 * Block_Types (0) - 1);
            begin
               Read_Context_Map (Literal_Map, Literal_Trees);
               Distance_Trees := Var_Length_8 + 1;
               declare
                  Distance_Map : Context_Map (0 .. 4 * Block_Types (2) - 1);
                  Distance_Alphabet : constant Positive := 16 + Direct + 48 * 2 ** Postfix;
               begin
                  Read_Context_Map (Distance_Map, Distance_Trees);
                  Literals := new Code_Group (Literal_Trees, 256, 256 * Literal_Trees);
                  for I in 0 .. Literal_Trees - 1 loop
                     Read_Code (Literals.all, I, 256);
                  end loop;
                  Commands := new Code_Group (Block_Types (1), 704, 704 * Block_Types (1));
                  for I in 0 .. Block_Types (1) - 1 loop
                     Read_Code (Commands.all, I, 704);
                  end loop;
                  Distances := new Code_Group
                    (Distance_Trees, Distance_Alphabet, Distance_Alphabet * Distance_Trees);
                  for I in 0 .. Distance_Trees - 1 loop
                     Read_Code (Distances.all, I, Distance_Alphabet);
                  end loop;

                  while Remaining > 0 loop
                     if Left (1) = 0 then
                        Switch (1);
                     end if;
                     Left (1) := Left (1) - 1;
                     declare
                        Command : constant Natural := Symbol (Commands.all, Current (1));
                        Cell : constant Natural := Command / 64;
                        Insert_Code : constant Length_Code :=
                          Insert_Lengths (Cell_Insert (Cell) + (Command / 8) mod 8);
                        Copy_Code : constant Length_Code := Copy_Lengths (Cell_Copy (Cell) + Command mod 8);
                        Insert : constant Natural := Insert_Code.Base + Bits (Insert_Code.Extra);
                        Copy : constant Natural := Copy_Code.Base + Bits (Copy_Code.Extra);
                        Distance_Code : Natural := 0;
                        Distance : Integer;
                        Reach : Natural;
                     begin
                        if Insert > Remaining then
                           raise Format_Error;
                        end if;
                        for I in 1 .. Insert loop
                           if Left (0) = 0 then
                              Switch (0);
                           end if;
                           Left (0) := Left (0) - 1;
                           declare
                              P1 : constant Natural :=
                                (if Length >= 1 then Natural (Store.Data (Slot (Length - 1))) else 0);
                              P2 : constant Natural :=
                                (if Length >= 2 then Natural (Store.Data (Slot (Length - 2))) else 0);
                              Mode : constant Natural := Modes (Current (0));
                              Context : constant Natural :=
                                Natural (Tables.Context_Lookup (512 * Mode + P1)
                                         or Tables.Context_Lookup (512 * Mode + 256 + P2));
                           begin
                              Put (Byte (Symbol (Literals.all, Literal_Map (64 * Current (0) + Context))));
                           end;
                        end loop;
                        Remaining := Remaining - Insert;
                        exit when Remaining = 0;

                        if Command >= 128 then
                           if Left (2) = 0 then
                              Switch (2);
                           end if;
                           Left (2) := Left (2) - 1;
                           Distance_Code :=
                             Symbol (Distances.all, Distance_Map (4 * Current (2) + Natural'Min (Copy, 5) - 2));
                        end if;
                        case Distance_Code is
                           when 0 .. 3 =>
                              Distance := Last_Distances (Distance_Code + 1);
                           when 4 .. 9 =>
                              Distance := Last_Distances (1)
                                + (if Distance_Code mod 2 = 0 then -1 else 1) * ((Distance_Code - 2) / 2);
                           when 10 .. 15 =>
                              Distance := Last_Distances (2)
                                + (if Distance_Code mod 2 = 0 then -1 else 1) * ((Distance_Code - 8) / 2);
                           when others =>
                              if Distance_Code < 16 + Direct then
                                 Distance := Distance_Code - 15;
                              else
                                 declare
                                    Code : constant Natural := Distance_Code - Direct - 16;
                                    Extra : constant Natural := 1 + Code / 2 ** (Postfix + 1);
                                    High : constant Natural := Code / 2 ** Postfix;
                                    Low : constant Natural := Code mod 2 ** Postfix;
                                    Offset : constant Natural := (2 + High mod 2) * 2 ** Extra - 4;
                                 begin
                                    Distance := (Offset + Bits (Extra)) * 2 ** Postfix + Low + Direct + 1;
                                 end;
                              end if;
                        end case;
                        if Distance <= 0 then
                           raise Distance_Error;
                        end if;
                        Reach := Natural (U64'Min (U64 (Window), Length));
                        if Distance > Reach then
                           if Copy not in 4 .. 24 then
                              raise Distance_Error;
                           end if;
                           declare
                              Word : constant Natural := Distance - Reach - 1;
                              Count_Bits : constant Natural := Tables.Dictionary_Bits (Copy);
                              Kind : constant Natural := Word / 2 ** Count_Bits;
                           begin
                              if Kind >= 121 then
                                 raise Distance_Error;
                              end if;
                              Remaining := Remaining - Put_Word
                                (Word_Offsets (Copy) + (Word mod 2 ** Count_Bits) * Copy, Copy, Kind, Remaining);
                           end;
                        else
                           if Copy > Remaining then
                              raise Format_Error;
                           end if;
                           if Distance_Code /= 0 then
                              Last_Distances (2 .. 4) := Last_Distances (1 .. 3);
                              Last_Distances (1) := Distance;
                           end if;
                           for I in 1 .. Copy loop
                              Put (Store.Data (Slot (Length - U64 (Distance))));
                           end loop;
                           Remaining := Remaining - Copy;
                        end if;
                     end;
                  end loop;
               end;
            end;
         end;
         Release;
      exception
         when others =>
            Release;
            raise;
      end Compressed;

      Last_Block : Boolean;
      Size_Code : Natural;
      Size : Natural;
      Value : Natural;
   begin
      Decoded_Size := 0;
      Status := Ok;
      if Bits (1) = 0 then
         Window := 16;
      else
         Value := Bits (3);
         if Value /= 0 then
            Window := 17 + Value;
         else
            Value := Bits (3);
            if Value = 1 then
               raise Format_Error;
            end if;
            Window := (if Value = 0 then 17 else 8 + Value);
         end if;
      end if;
      Window := 2 ** Window - 16;
      if Consumer /= null then
         Capacity := Natural'Min (Window, Capacity);
      end if;

      loop
         Last_Block := Bits (1) = 1;
         exit when Last_Block and then Bits (1) = 1;
         Size_Code := Bits (2);
         if Size_Code = 3 then
            if Bits (1) /= 0 then
               raise Format_Error;
            end if;
            declare
               Count : constant Natural := Bits (2);
               Skip : Natural := 0;
            begin
               for I in 0 .. Count - 1 loop
                  Value := Bits (8);
                  if I = Count - 1 and then Count > 1 and then Value = 0 then
                     raise Format_Error;
                  end if;
                  Skip := Skip + Value * 256 ** I;
               end loop;
               Align;
               if Count > 0 then
                  for I in 0 .. Skip loop
                     Value := Bits (8);
                  end loop;
               end if;
            end;
         else
            Size := 0;
            for I in 0 .. Size_Code + 3 loop
               Value := Bits (4);
               if I = Size_Code + 3 and then Size_Code > 0 and then Value = 0 then
                  raise Format_Error;
               end if;
               Size := Size + Value * 16 ** I;
            end loop;
            Size := Size + 1;
            if not Last_Block and then Bits (1) = 1 then
               Align;
               for I in 1 .. Size loop
                  Put (Byte (Bits (8)));
               end loop;
            else
               Compressed (Size);
            end if;
         end if;
         exit when Last_Block;
      end loop;
      Align;
      if More then
         raise Format_Error;
      end if;

      if Consumer /= null then
         Drain;
         return Empty;
      elsif Length = 0 then
         return Empty;
      end if;
      return Store.Data (0 .. Natural (Length) - 1);
   exception
      when Invalid_Read_Count =>
         Status := Input_File_Error;
         return Empty;
      when Stopped => return Empty;
      when Truncated =>
         Status := Unexpected_End_Of_Input;
         return Empty;
      when Huffman_Error =>
         Status := Invalid_Huffman_Code;
         return Empty;
      when Distance_Error =>
         Status := Invalid_Distance;
         return Empty;
      when Format_Error | Constraint_Error =>
         Status := Invalid_Block_Type;
         return Empty;
      when Too_Large | Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
   end Run;

   function Decode
     (Input : Byte_Array; Max_Output_Bytes : Natural; Status : out Status_Code) return Byte_Array
   is
      Count : Interfaces.Unsigned_64;
   begin
      return Run (Input, U64 (Max_Output_Bytes), Status, null, null, Count);
   end Decode;

   procedure Decode_Wide_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code) is
      Ignored : constant Byte_Array := Run ([], Max_Output_Bytes, Status, Read, Consumer, Decoded_Size);
      pragma Unreferenced (Ignored);
   begin
      null;
   end Decode_Wide_Stream;

   procedure Decode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code) is
   begin
      Decode_Wide_Stream
        (Read, Consumer, Interfaces.Unsigned_64 (Max_Output_Bytes), Decoded_Size, Status);
   end Decode_Stream;

end Zlib.Brotli_Decoder;
