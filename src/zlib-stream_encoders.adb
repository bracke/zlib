with Zlib.Brotli_Tables;
with Zlib.BZip2_Bit_Writer;
with Zlib.BZip2_CRC;
with Zlib.Parallel_Jobs;
with Ada.Containers.Vectors;
with Zlib.BZip2_Encoder;
with Zlib.Heap_Bytes;
with Zlib.Heap_Objects;
with Zlib.LZ4_Decoder;

package body Zlib.Stream_Encoders is
   use type Interfaces.Unsigned_32;
   subtype Word is Interfaces.Unsigned_32;
   package Vectors is new Ada.Containers.Vectors (Natural, Byte);
   function To_Array is new Heap_Bytes.Vector_To_Array (Vectors);

   Block_Size : constant := 65_536;
   type Positions is array (0 .. 16_383) of Natural;
   package Tables is new Heap_Objects (Positions);

   procedure Encode
     (Format : Stream_Format;
      Read   : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write  : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code; Workers : Compression_Workers := 1;
      Options : LZ4_Options := (others => <>); Brotli_Window : Brotli_Window_Log := 16;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False; Profile : XZ_Profile := (others => <>))
   is
      use type Interfaces.Unsigned_64;
      Linked : constant Boolean := Format = LZ4_Frame and then Options.Linked_Blocks;
      Has_Size : constant Boolean := Options.Content_Size /= Interfaces.Unsigned_64'Last;
      Total : Interfaces.Unsigned_64 := 0;
      Checksum : LZ4_Decoder.Hash_State;
      History : Heap_Bytes.Holder;
      Available : Natural := 0;
      XZ_State : XZ_Workspace;
      Target : constant Positive := (if Format = XZ_Stream then XZ_Block_Bytes else Block_Size);
      Adaptive_Size : constant Boolean := Format = XZ_Stream and then Profile.Adaptive_Blocks;
      Initial : constant Positive := (if Adaptive_Size then Positive'Min (8_192, Target) else Target);
      Boundary : Positive := Initial;
      Source : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Target);
      Data : Byte_Array renames Source.Data.all;
      Table : Tables.Holder;
      Heads : Positions renames Table.Data.all;
      Output : Vectors.Vector;
      Pending, Used : Natural := 0;
      First : Boolean := True;
      EOF : Boolean := False;
      Count, Size : Natural;

      procedure Bits (Value, Width : Natural) is
         V : Natural := Value;
      begin
         for I in 1 .. Width loop
            Pending := Pending + (V mod 2) * 2 ** Used;
            V := V / 2;
            Used := Used + 1;
            if Used = 8 then
               Output.Append (Byte (Pending));
               Used := 0;
               Pending := 0;
            end if;
         end loop;
      end Bits;

      procedure Align is
      begin
         Bits (0, (8 - Used) mod 8);
      end Align;

      procedure Put_Word (Value : Word) is
         Image : Byte_Array (1 .. 4);
      begin
         for I in 0 .. 3 loop
            Image (I + 1) := Byte (Interfaces.Shift_Right (Value, I * 8) and 255);
         end loop;
         Write (Image);
      end Put_Word;

      procedure LZ4_Block (Payload : Byte_Array; Raw : Boolean) is
      begin
         Put_Word (Word (Payload'Length) or (if Raw then 16#8000_0000# else 0));
         Write (Payload);
         if Options.Block_Checksum then
            Put_Word (LZ4_Decoder.XXH32 (Payload));
         end if;
      end LZ4_Block;

      procedure Extension (Length : Natural) is
         N : Integer := Length - 15;
      begin
         while N >= 255 loop
            Output.Append (255);
            N := N - 255;
         end loop;
         if N >= 0 then
            Output.Append (Byte (N));
         end if;
      end Extension;

      Window : constant Natural := 2 ** Brotli_Window - 16;
      Before : Natural := 0;
      Span : constant Positive := (if Format = Brotli_Stream then Window else Block_Size - 1);
      Next : Natural := 0;
      Previous : Byte := 0;
      package BT renames Brotli_Tables;
      type Word_Info is record
         Offset, Length, Index, Link : Natural := 0;
      end record;
      type Word_List is array (1 .. 13_504) of Word_Info;
      type Word_Table is record
         Heads : Positions := [others => 0];
         Entries : Word_List;
      end record;
      package Dictionaries is new Heap_Objects (Word_Table);
      Dictionary : Dictionaries.Reference;

      function Hash4 (A, B, C, D : Byte) return Natural is
        ((Natural (A) * 251 + Natural (B) * 31 + Natural (C) * 7 + Natural (D)) mod Heads'Length);

      procedure Index_Words is
         Offset : Natural := 0;
         Key, Item : Natural := 0;
         Words : BT.Table renames BT.Dictionary;
      begin
         for Length in BT.Dictionary_Bits'Range loop
            for Index in 0 .. 2 ** BT.Dictionary_Bits (Length) - 1 loop
               Key := Hash4 (Words (Offset), Words (Offset + 1), Words (Offset + 2), Words (Offset + 3));
               Item := Item + 1;
               Dictionary.Entries (Item) := (Offset, Length, Index, Dictionary.Heads (Key));
               Dictionary.Heads (Key) := Item;
               Offset := Offset + Length;
            end loop;
         end loop;
      end Index_Words;

      --  Use two simple literal trees when the low bit of the preceding
      --  byte predicts a small alphabet. Otherwise emit a raw meta-block.
      function Context_Literals (Start, Length : Positive) return Boolean is
         Bases : constant array (16 .. 23) of Natural := [130, 194, 322, 578, 1090, 2114, 6210, 22594];
         Widths : constant array (16 .. 23) of Natural := [6, 7, 8, 9, 10, 12, 14, 24];
         Code : Natural := 23;
         Alphabet : array (0 .. 1, 0 .. 3) of Byte := [others => [others => 0]];
         Counts : array (0 .. 1) of Natural := [others => 0];
         function Context (I : Positive) return Natural is
           (Natural ((if I = 1 then Previous else Data (I - 1)) and 1));
      begin
         if Length < 130 then
            return False;
         end if;
         for I in Start .. Start + Length - 1 loop
            declare
               C : constant Natural := Context (I);
               J : Natural := 0;
            begin
               while J < Counts (C) and then Alphabet (C, J) < Data (I) loop
                  J := J + 1;
               end loop;
               if J = Counts (C) or else Alphabet (C, J) /= Data (I) then
                  if Counts (C) = 4 then
                     return False;
                  end if;
                  for K in reverse J + 1 .. Counts (C) loop
                     Alphabet (C, K) := Alphabet (C, K - 1);
                  end loop;
                  Alphabet (C, J) := Data (I);
                  Counts (C) := Counts (C) + 1;
               end if;
            end;
         end loop;
         while Length < Bases (Code) loop
            Code := Code - 1;
         end loop;
         Bits (0, 3);
         Bits (Length - 1, 16);
         Bits (0, 12);   --  Compressed, single block types, LSB6 context mode.
         Bits (1, 4);    --  Two literal trees.
         Bits (0, 1);    --  No zero runs.
         Bits (5, 4);
         Bits (2, 2);
         for I in 0 .. 63 loop
            Bits (I mod 2, 1);
         end loop;
         Bits (0, 2);    --  No move-to-front, one distance tree.
         for C in Counts'Range loop
            Counts (C) := Natural'Max (1, Counts (C));
            Bits (1, 2);
            Bits (Counts (C) - 1, 2);
            for I in 0 .. Counts (C) - 1 loop
               Bits (Natural (Alphabet (C, I)), 8);
            end loop;
            if Counts (C) = 4 then
               Bits (0, 1);
            end if;
         end loop;
         Bits (1, 4);
         Bits (448 + (Code mod 8) * 8, 10);
         Bits (1, 4);
         Bits (0, 6);
         Bits (Length - Bases (Code), Widths (Code));
         for I in Start .. Start + Length - 1 loop
            declare
               C : constant Natural := Context (I);
               J : Natural := 0;
            begin
               while Alphabet (C, J) /= Data (I) loop
                  J := J + 1;
               end loop;
               case Counts (C) is
                  when 2 => Bits (J, 1);
                  when 3 =>
                     if J = 0 then
                        Bits (0, 1);
                     else
                        Bits (2 * J - 1, 2);
                     end if;
                  when 4 => Bits (J / 2 + 2 * (J mod 2), 2);
                  when others => null;
               end case;
            end;
         end loop;
         return True;
      end Context_Literals;

      --  A single explicit-distance copy needs only single-symbol trees.
      procedure Brotli_Copy (Length, Distance, Produced : Positive) is
         Bases : constant array (0 .. 23) of Natural :=
           [2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, 70, 102, 134, 198, 326, 582, 1_094, 2_118];
         Widths : constant array (0 .. 23) of Natural :=
           [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24];
         Code : Natural := Bases'Last;
         D : Natural := 0;
         Base, Width : Natural;
      begin
         while Bases (Code) > Length loop
            Code := Code - 1;
         end loop;
         loop
            Width := 1 + D / 2;
            Base := (2 + D mod 2) * 2 ** Width - 3;
            exit when Distance < Base + 2 ** Width;
            D := D + 1;
         end loop;
         Bits (0, 3);
         Bits (Produced - 1, 16);
         Bits (0, 14);  --  compressed, one block type per category, single contexts
         Bits (1, 4);
         Bits (0, 8);
         Bits (1, 4);
         Bits ((if Code < 8 then 128 elsif Code < 16 then 192 else 384) + Code mod 8, 10);
         Bits (1, 4);
         Bits (16 + D, 6);
         Bits (Length - Bases (Code), Widths (Code));
         Bits (Distance - Base, Width);
      end Brotli_Copy;

      procedure Sequence (Start, Literals, Length, Distance : Natural; Word_Size : Natural := 0) is
         Encoded : constant Natural := (if Length = 0 then 0 else Length - 4);
         Compressed : constant Boolean := Format = Brotli_Stream and then Literals > 0
           and then Context_Literals (Start, Literals);
      begin
         if Format = LZ4_Frame then
            Output.Append (Byte (16 * Natural'Min (15, Literals) + Natural'Min (15, Encoded)));
            Extension (Literals);
         elsif Literals > 0 and then not Compressed then
            Bits (0, 3);
            Bits (Literals - 1, 16);
            Bits (1, 1);
            Align;
         end if;
         if not Compressed then
            for I in Start .. Start + Literals - 1 loop
               Output.Append (Data (I));
            end loop;
         end if;
         if Length > 0 then
            if Format = LZ4_Frame then
               Output.Append (Byte (Distance mod 256));
               Output.Append (Byte (Distance / 256));
               Extension (Encoded);
            else
               Brotli_Copy ((if Word_Size = 0 then Length else Word_Size), Distance, Length);
            end if;
         end if;
      end Sequence;

      procedure Compress_Block is
         Pos, Anchor : Positive := 1;
         Hash, Length : Natural;
         Candidate : Integer;
         Minimum : constant Natural := (if Format = LZ4_Frame then 4 else 12);
         Last_Start : constant Integer := Size - (if Format = LZ4_Frame then 11 else 3);
         Limit : constant Integer := Size - (if Format = LZ4_Frame then 5 else 0);
         function At_Position (I : Integer) return Byte is
           (if I > 0 then Data (I)
            elsif Format = LZ4_Frame then History.Data (Block_Size + I)
            else History.Data (1 + (Next + I - 1) mod Window));
         function Key (I : Integer) return Natural is
           ((Natural (At_Position (I)) * 251 + Natural (At_Position (I + 1)) * 31 +
               Natural (At_Position (I + 2)) * 7 + Natural (At_Position (I + 3))) mod Heads'Length);
         Word_Size : Natural;

         --  A dictionary copy encodes the original word size, while the
         --  meta-block length and history include the transformed bytes.
         procedure Find_Word is
            Back, Best : Natural := 0;
            function Matches (Start, Affix, N : Natural) return Boolean is
              (for all J in 1 .. N => Data (Start + J - 1) = BT.Affixes (Affix + J));

            procedure Try_Word (W : Word_Info; Change : Natural) is
               Prefix, Suffix, Left, Right, N : Natural;
               B : Byte;
            begin
               if Pos + W.Length - 1 > Size then
                  return;
               end if;
               for J in 0 .. W.Length - 1 loop
                  B := BT.Dictionary (W.Offset + J);
                  if Change = 11 or else (Change = 10 and then J = 0) then
                     if B >= 128 then
                        return;
                     elsif B in 97 .. 122 then
                        B := B - 32;
                     end if;
                  end if;
                  if B /= Data (Pos + J) then
                     return;
                  end if;
               end loop;
               for Kind in 0 .. BT.Transforms'Length / 3 - 1 loop
                  if Natural (BT.Transforms (3 * Kind + 1)) = Change then
                     Prefix := BT.Affix_Starts (Natural (BT.Transforms (3 * Kind)));
                     Suffix := BT.Affix_Starts (Natural (BT.Transforms (3 * Kind + 2)));
                     Left := Natural (BT.Affixes (Prefix));
                     Right := Natural (BT.Affixes (Suffix));
                     N := Left + W.Length + Right;
                     if N > Length and then (N >= Minimum or else N = Size)
                       and then Left <= Pos - Anchor and then Pos + W.Length + Right - 1 <= Size
                       and then Matches (Pos - Left, Prefix, Left)
                       and then Matches (Pos + W.Length, Suffix, Right)
                     then
                        Length := N;
                        Word_Size := W.Length;
                        Back := Left;
                        Best := W.Index + Kind * 2 ** BT.Dictionary_Bits (W.Length);
                     end if;
                  end if;
               end loop;
            end Try_Word;

            procedure Search (Key, Change : Natural) is
               Item : Natural := Dictionary.Heads (Key);
            begin
               while Item > 0 loop
                  Try_Word (Dictionary.Entries (Item), Change);
                  Item := Dictionary.Entries (Item).Link;
               end loop;
            end Search;

            function Lower (B : Byte) return Byte is (if B in 65 .. 90 then B + 32 else B);
         begin
            Search (Hash, 0);
            if Data (Pos) in 65 .. 90 then
               Search (Hash4 (Lower (Data (Pos)), Data (Pos + 1), Data (Pos + 2), Data (Pos + 3)), 10);
               Search (Hash4 (Lower (Data (Pos)), Lower (Data (Pos + 1)),
                              Lower (Data (Pos + 2)), Lower (Data (Pos + 3))), 11);
            end if;
            if Length > 0 then
               Pos := Pos - Back;
               Candidate := Pos - (Natural'Min (Window, Before + Pos - 1) + Best + 1);
            end if;
         end Find_Word;
      begin
         if Format = LZ4_Frame or else Available = 0 then
            Heads := [others => 0];
         end if;
         if Available > 0 and then Last_Start >= 1 then
            --  Brotli retains earlier hash entries across blocks. Complete
            --  the three keys which straddle the input boundary.
            for I in (if Format = LZ4_Frame then 1 - Available else -2) .. 0 loop
               Heads (Key (I)) := I + Span;
            end loop;
         end if;
         while Pos <= Last_Start loop
            Hash := Key (Pos);
            Candidate := Heads (Hash) - Span;
            Heads (Hash) := Pos + Span;
            Length := 0;
            if Candidate > -Span and then Pos - Candidate <= Span then
               while Pos + Length <= Limit and then At_Position (Candidate + Length) = Data (Pos + Length) loop
                  Length := Length + 1;
               end loop;
            end if;
            Word_Size := 0;
            if Length < Minimum then
               Length := 0;
               if Format = Brotli_Stream then
                  Find_Word;
               end if;
            end if;
            if Length > 0 then
               Sequence (Anchor, Pos - Anchor, Length, Pos - Candidate, Word_Size);
               Pos := Pos + Length;
               Anchor := Pos;
            else
               Pos := Pos + 1;
            end if;
         end loop;
         Sequence (Anchor, Size + 1 - Anchor, 0, 0);
         if Format = Brotli_Stream then
            Write (To_Array (Output));
            Previous := Data (Size);
            Before := Natural'Min (Window, Before + Size);
         elsif Natural (Output.Length) < Size then
            LZ4_Block (To_Array (Output), False);
         else
            LZ4_Block (Data (1 .. Size), True);
         end if;
         if Format = Brotli_Stream and then Size = Block_Size then
            if Available = 0 then
               Heap_Bytes.Allocate (History, Window);
            end if;
            for I in 1 .. Size - 3 loop
               Heads (Key (I)) := I + Span;
            end loop;
            for H of Heads loop
               H := (if H > Size then H - Size else 0);
            end loop;
            for I in Natural'Max (1, Size - Window + 1) .. Size loop
               History.Data (Next + 1) := Data (I);
               Next := (Next + 1) mod Window;
            end loop;
            Available := Before;
         elsif Linked and then Size = Block_Size then
            if Available = 0 then
               Heap_Bytes.Allocate (History, Block_Size);
            end if;
            Available := Block_Size - 1;
            History.Data.all := Data;
         end if;
         Output.Clear;
      end Compress_Block;

      procedure Account (Bytes : Byte_Array) is
      begin
         Total := Total + Interfaces.Unsigned_64 (Bytes'Length);
         if Options.Content_Checksum then
            LZ4_Decoder.Update (Checksum, Bytes);
         end if;
      end Account;

      procedure End_Frame is
      begin
         if Has_Size and then Total /= Options.Content_Size then
            Status := Input_File_Error;
            return;
         end if;
         Put_Word (0);
         if Options.Content_Checksum then
            Put_Word (LZ4_Decoder.Digest (Checksum));
         end if;
      end End_Frame;

      procedure Parallel_Blocks is
         Spaces : array (1 .. Workers) of XZ_Workspace;
         Stream : BZip2_Bit_Writer.Writer;
         Combined : Word := 0;
         type Job is limited record
            Block : BZip2_Bit_Writer.Writer;
            CRC : Word := 0;
            Input, Result : Heap_Bytes.Holder;
            Length : Natural := 0;
         end record;
      begin
         if Format = BZip2_Stream then
            Write ([16#42#, 16#5A#, 16#68#, 16#31#]);
         end if;
         while not EOF loop
            declare
               Batch : array (1 .. Workers) of Job;
               Filled : Natural := 0;

               procedure Work (Index : Positive; Status : out Status_Code) is
                  Item : Job renames Batch (Index);
               begin
                  if Format = BZip2_Stream then
                     BZip2_Encoder.Write_Blocks
                       (Item.Block, Item.Input.Data (1 .. Item.Length), 1, Item.CRC, Status);
                     return;
                  elsif Format = XZ_Stream then
                     --  Each job is already one complete block. Borrow it
                     --  directly instead of staging another callback stream.
                     Item.Result.Data := new Byte_Array'
                       (XZ_LZMA2 (Item.Input.Data (1 .. Item.Length), Spaces (Index), Status,
                                  XZ_Settings, Filters, Check, Tuning, Store_Sizes, Profile => Profile));
                     return;
                  end if;
                  Item.Result.Data := new Byte_Array'
                    (Encode_Array (Format, Item.Input.Data (1 .. Item.Length), Status,
                                   Preset => Preset, Dictionary_ID => Dictionary_ID));
               end Work;
            begin
               for Item of Batch loop
                  Heap_Bytes.Allocate (Item.Input, Target);
                  Boundary := Initial;
                  while Item.Length < Boundary loop
                     Read
                       (Item.Input.Data (Item.Length + 1 .. Item.Length +
                          Natural'Min (Block_Size, Boundary - Item.Length)), Count);
                     if Count > Natural'Min (Block_Size, Boundary - Item.Length) then
                        Status := Input_File_Error;
                        return;
                     elsif Count = 0 then
                        EOF := True;
                        exit;
                     end if;
                     Item.Length := Item.Length + Count;
                     if Adaptive_Size and then Item.Length = Initial then
                        Boundary := XZ_Select_Block (Item.Input.Data (1 .. Initial), Target);
                     end if;
                  end loop;
                  exit when Item.Length = 0 and then not First;
                  First := False;
                  Filled := Filled + 1;
                  exit when EOF;
               end loop;
               exit when Filled = 0;
               Parallel_Jobs.Run (Filled, Work'Access, Status);
               if Status /= Ok then
                  return;
               end if;
               for I in 1 .. Filled loop
                  declare
                     Item : Job renames Batch (I);
                  begin
                     if Format = BZip2_Stream then
                        if Item.Length > 0 then
                           BZip2_Bit_Writer.Append (Stream, Item.Block);
                           Combined := BZip2_CRC.Combine (Combined, Item.CRC);
                           BZip2_Bit_Writer.Drain (Stream, Write);
                        end if;
                     else
                        declare
                           Image : Byte_Array renames Item.Result.Data.all;
                        begin
                           if Format = LZ4_Frame then
                              --  Independent blocks share the outer descriptor and end mark.
                              Account (Batch (I).Input.Data (1 .. Batch (I).Length));
                              if Item.Length > 0 then
                                 Write (Image (Image'First + (if Preset'Length = 0 then 7 else 11) ..
                                               Image'Last - (if Options.Block_Checksum then 4 else 8)));
                              end if;
                           else
                              Write (Image);
                           end if;
                        end;
                     end if;
                  end;
               end loop;
            end;
         end loop;
         if Format = BZip2_Stream then
            BZip2_Encoder.Finish (Stream, Combined);
            BZip2_Bit_Writer.Drain (Stream, Write);
         end if;
      end Parallel_Blocks;
   begin
      Status := Ok;
      if Format = LZ4_Frame then
         declare
            Base : constant Positive := (if Has_Size then 10 else 2);
            Descriptor : Byte_Array (1 .. Base + (if Preset'Length > 0 then 4 else 0));
            Flags : constant Byte := 16#40# or (if Linked then 0 else 32)
              or (if Options.Block_Checksum then 16 else 0) or (if Has_Size then 8 else 0)
              or (if Options.Content_Checksum then 4 else 0) or (if Preset'Length > 0 then 1 else 0);
         begin
            Descriptor (1 .. 2) := [Flags, 16#40#];
            for I in 3 .. Base loop
               Descriptor (I) := Byte (Interfaces.Shift_Right (Options.Content_Size, 8 * (I - 3)) and 255);
            end loop;
            if Preset'Length > 0 then
               for I in 0 .. 3 loop
                  Descriptor (Base + 1 + I) := Byte (Interfaces.Shift_Right (Dictionary_ID, I * 8) and 255);
               end loop;
               if Workers = 1 or else Linked then
                  Available := Natural'Min (Preset'Length, Block_Size - 1);
                  Heap_Bytes.Allocate (History, Block_Size);
                  History.Data (Block_Size - Available + 1 .. Block_Size) :=
                    Preset (Preset'Last - Available + 1 .. Preset'Last);
               end if;
            elsif Dictionary_ID /= 0 then
               Status := Unsupported_Preset_Dictionary;
               return;
            end if;
            Write ([16#04#, 16#22#, 16#4D#, 16#18#]);
            Write (Descriptor);
            Write ([Byte (Interfaces.Shift_Right (LZ4_Decoder.XXH32 (Descriptor), 8) and 255)]);
         end;
      elsif Format = Brotli_Stream then
         case Brotli_Window is
            when 16 => Bits (0, 1);
            when 17 => Bits (1, 7);
            when 18 .. 24 => Bits (1 + (Brotli_Window - 17) * 2, 4);
            when 10 .. 15 => Bits (1 + (Brotli_Window - 8) * 16, 7);
         end case;
      end if;
      if Format = BZip2_Stream or else (Workers > 1 and then Format /= Brotli_Stream and then not Linked) then
         Parallel_Blocks;
         if Status = Ok and then Format = LZ4_Frame then
            End_Frame;
         end if;
         return;
      end if;
      declare
         type Word_Owner (Enabled : Boolean) is limited record
            case Enabled is
               when True => Words : Dictionaries.Holder;
               when False => null;
            end case;
         end record;
         Owner : Word_Owner (Format = Brotli_Stream);
      begin
         if Owner.Enabled then
            Dictionary := Owner.Words.Data;
            Index_Words;
         end if;
         while not EOF loop
            Size := 0;
            Boundary := Initial;
            while Size < Boundary loop
               Read (Data (Size + 1 .. Size + Natural'Min (Block_Size, Boundary - Size)), Count);
               if Count > Natural'Min (Block_Size, Boundary - Size) then
                  Status := Input_File_Error;
                  return;
               elsif Count = 0 then
                  EOF := True;
                  exit;
               end if;
               Size := Size + Count;
               if Adaptive_Size and then Size = Initial then
                  Boundary := XZ_Select_Block (Data (1 .. Initial), Target);
               end if;
            end loop;
            exit when Size = 0 and then not First;
            First := False;
            case Format is
               when LZ4_Frame | Brotli_Stream =>
                  if Size > 0 then
                     if Format = LZ4_Frame then
                        Account (Data (1 .. Size));
                     end if;
                     Compress_Block;
                  end if;
               when BZip2_Stream => raise Program_Error;
               when XZ_Stream =>
                  declare
                     Packed : constant Byte_Array :=
                       XZ_LZMA2 (Data (1 .. Size), XZ_State, Status, XZ_Settings, Filters, Check, Tuning,
                                 Store_Sizes, Profile => Profile);
                  begin
                     if Status /= Ok then
                        return;
                     end if;
                     Write (Packed);
                  end;
            end case;
         end loop;
      end;
      if Format = LZ4_Frame then
         End_Frame;
      elsif Format = Brotli_Stream then
         Bits (3, 2);
         Align;
         Write (To_Array (Output));
      end if;
   exception
      when Storage_Error => Status := Insufficient_Memory;
   end Encode;

   function Encode_Array
     (Format : Stream_Format; Input : Byte_Array; Status : out Status_Code;
      Options : LZ4_Options := (others => <>); Brotli_Window : Brotli_Window_Log := 16;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) return Byte_Array
   is
      Output : Vectors.Vector;
      Offset : Natural := 0;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Input'Length - Offset);
         if Count > 0 then
            Bytes (Bytes'First .. Bytes'First + Count - 1) :=
              Input (Input'First + Offset .. Input'First + Offset + Count - 1);
            Offset := Offset + Count;
         end if;
      end Read;
      procedure Write (Bytes : Byte_Array) is
      begin
         for B of Bytes loop
            Output.Append (B);
         end loop;
      end Write;
   begin
      Encode (Format, Read'Access, Write'Access, Status, Options => Options, Brotli_Window => Brotli_Window,
              Preset => Preset, Dictionary_ID => Dictionary_ID);
      if Status /= Ok then
         return [];
      end if;
      return To_Array (Output);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [];
   end Encode_Array;
end Zlib.Stream_Encoders;
