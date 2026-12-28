with Ada.Unchecked_Conversion;
with System;

package body Zlib.Zstd_Bits is

   use type Interfaces.Unsigned_32;

   function Bit_At (Data : Byte_Array; Index : Natural) return Boolean;
   --  Bit Index of the backward view: byte order reversed, MSB first in a byte.

   function Bit_At (Data : Byte_Array; Index : Natural) return Boolean is
      Item : constant Byte := Data (Data'Last - Index / 8);
      Mask : constant Byte := Byte (2 ** (7 - Index mod 8));
   begin
      return (Item and Mask) /= 0;
   end Bit_At;

   ----------------------------------------------------------------------------
   --  Forward, LSB-first
   ----------------------------------------------------------------------------

   procedure Reset (R : out Forward_Reader; First : Natural) is
   begin
      R := (Next_Byte => First, Bit_Index => 0);
   end Reset;

   function Read
     (R      : in out Forward_Reader;
      Data   : Byte_Array;
      Count  : Natural;
      Status : out Status_Code) return Interfaces.Unsigned_32
   is
      Result : Interfaces.Unsigned_32 := 0;
   begin
      Status := Ok;

      for Index in 0 .. Count - 1 loop
         if R.Next_Byte > Data'Last then
            Status := Unexpected_End_Of_Input;
            return 0;
         end if;

         if (Data (R.Next_Byte) and Byte (2 ** R.Bit_Index)) /= 0 then
            Result := Result or Interfaces.Shift_Left (1, Index);
         end if;

         if R.Bit_Index = 7 then
            R.Bit_Index := 0;
            R.Next_Byte := R.Next_Byte + 1;
         else
            R.Bit_Index := R.Bit_Index + 1;
         end if;
      end loop;

      return Result;
   end Read;

   function Peek
     (R      : Forward_Reader;
      Data   : Byte_Array;
      Count  : Natural) return Interfaces.Unsigned_32
   is
      Result : Interfaces.Unsigned_32 := 0;
      Scan   : Forward_Reader := R;
   begin
      --  All forward FSE lookups need at most 16 bits. Load three
      --  bytes when possible and keep the padded reader for the tail.
      if Count <= 16 and then R.Next_Byte <= Data'Last - 2 then
         declare
            use Interfaces;
            I : constant Natural := R.Next_Byte;
            Word : constant Unsigned_32 := Unsigned_32 (Data (I))
              or Shift_Left (Unsigned_32 (Data (I + 1)), 8)
              or Shift_Left (Unsigned_32 (Data (I + 2)), 16);
         begin
            return Shift_Right (Word, R.Bit_Index) and (Shift_Left (Unsigned_32'(1), Count) - 1);
         end;
      end if;
      for Index in 0 .. Count - 1 loop
         --  Past the end reads as zero: the table description's final symbol may
         --  need bits the encoder never had to write.
         if Scan.Next_Byte <= Data'Last
           and then (Data (Scan.Next_Byte) and Byte (2 ** Scan.Bit_Index)) /= 0
         then
            Result := Result or Interfaces.Shift_Left (1, Index);
         end if;

         if Scan.Bit_Index = 7 then
            Scan.Bit_Index := 0;
            Scan.Next_Byte := Scan.Next_Byte + 1;
         else
            Scan.Bit_Index := Scan.Bit_Index + 1;
         end if;
      end loop;

      return Result;
   end Peek;

   procedure Skip (R : in out Forward_Reader; Count : Natural) is
      Total : constant Natural := R.Bit_Index + Count;
   begin
      R.Next_Byte := R.Next_Byte + Total / 8;
      R.Bit_Index := Total mod 8;
   end Skip;

   function Bytes_Used (R : Forward_Reader; First : Natural) return Natural is
   begin
      return (R.Next_Byte - First) + (if R.Bit_Index > 0 then 1 else 0);
   end Bytes_Used;

   ----------------------------------------------------------------------------
   --  Backward, MSB-first
   ----------------------------------------------------------------------------

   procedure Start
     (R      : out Backward_Reader;
      Data   : Byte_Array;
      Status : out Status_Code)
   is
      Padding : Natural := 0;
   begin
      R := (others => <>);
      Status := Ok;

      if Data'Length = 0 then
         Status := Unexpected_End_Of_Input;
         return;
      end if;

      if Data (Data'Last) = 0 then
         --  No end mark: the stream's length is not recoverable.
         Status := Invalid_Block_Type;
         return;
      end if;

      --  Discard the zero padding above the end mark, then the mark itself.
      while not Bit_At (Data, Padding) loop
         Padding := Padding + 1;
      end loop;

      R.Total := Data'Length * 8;
      R.Position := Padding + 1;
   end Start;

   function Read
     (R      : in out Backward_Reader;
      Data   : Byte_Array;
      Count  : Natural;
      Status : out Status_Code) return Interfaces.Unsigned_32
   is
      Result : Interfaces.Unsigned_32;
   begin
      if Count > R.Total - R.Position then
         R.Position := R.Total;
         Status := Unexpected_End_Of_Input;
         return 0;
      end if;
      Status := Ok;
      Result := Peek (R, Data, Count);
      R.Position := R.Position + Count;
      return Result;
   end Read;

   subtype U64 is Interfaces.Unsigned_64;
   use type U64;

   function Load_LE64
     (Data : Byte_Array; At_Index : Natural) return Interfaces.Unsigned_64
   is
      use type System.Bit_Order;
      subtype Word_Bytes is Byte_Array (1 .. 8);
      function Load is new Ada.Unchecked_Conversion (Word_Bytes, Interfaces.Unsigned_64);
      Result : Interfaces.Unsigned_64 := 0;
   begin
      --  A slice allows unaligned input. Keep the bytewise assembly for
      --  targets whose native representation differs from the wire order.
      if System.Default_Bit_Order = System.Low_Order_First then
         return Load (Data (At_Index .. At_Index + 7));
      else
         for Offset in reverse 0 .. 7 loop
            Result := Interfaces.Shift_Left (Result, 8) or U64 (Data (At_Index + Offset));
         end loop;
         return Result;
      end if;
   end Load_LE64;

   procedure Refill (R : in out Backward_Reader; Data : Byte_Array) is
      Last : constant Natural := Data'Last - R.Position / 8;
      Bytes : constant Positive := Positive'Min (8, Last - Data'First + 1);
      Word : U64 := 0;
   begin
      if Bytes = 8 then
         R.Word := Load_LE64 (Data, Last - 7);
      else
         --  At the beginning of the payload only a partial word remains.
         for I in 0 .. Bytes - 1 loop
            Word := Interfaces.Shift_Left (Word, 8) or U64 (Data (Last - I));
         end loop;
         R.Word := Interfaces.Shift_Left (Word, (8 - Bytes) * 8);
      end if;
      R.Base := R.Position - R.Position mod 8;
      R.Loaded := True;
   end Refill;

   function Peek
     (R     : in out Backward_Reader;
      Data  : Byte_Array;
      Count : Natural) return Interfaces.Unsigned_32 is
   begin
      if Count = 0 or else R.Position >= R.Total then
         return 0;
      end if;
      if not R.Loaded or else R.Position - R.Base > 64 - Count then
         Refill (R, Data);
      end if;
      return Interfaces.Unsigned_32
        (Interfaces.Shift_Right (Interfaces.Shift_Left (R.Word, R.Position - R.Base), 64 - Count));
   end Peek;

   function Remaining_Bits (R : Backward_Reader) return Natural is (R.Total - R.Position);

   procedure Peek_Word
     (R : Backward_Reader; Data : Byte_Array; Word : out Interfaces.Unsigned_64; Available : out Boolean)
   is
   begin
      --  Even at the worst bit alignment, eight bytes supply 57 bits.
      Available := R.Total - R.Position >= 57;
      if Available then
         Word := Interfaces.Shift_Left (Load_LE64 (Data, Data'Last - R.Position / 8 - 7), R.Position mod 8);
      else
         Word := 0;
      end if;
   end Peek_Word;

   procedure Read_Fields
     (R : in out Backward_Reader; Data : Byte_Array;
      Width_A, Width_B, Width_C : Natural; A, B, C : out Natural; Status : out Status_Code)
   is
      Count : constant Natural := Width_A + Width_B + Width_C;
      Remaining : constant Integer := R.Total - R.Position;
      Word : U64;
      Available : Boolean;
   begin
      Peek_Word (R, Data, Word, Available);
      if Count > Remaining then
         R.Position := R.Total;
         Status := Unexpected_End_Of_Input;
         A := 0;
         B := 0;
         C := 0;
         return;
      elsif not Available or else Count > 57 then
         --  Short tails and unusually wide groups use the cached reader.
         A := Natural (Read (R, Data, Width_A, Status));
         B := Natural (Read (R, Data, Width_B, Status));
         C := Natural (Read (R, Data, Width_C, Status));
         return;
      end if;
      A := Natural (Interfaces.Shift_Right (Word, 64 - Width_A));
      B := Natural (Interfaces.Shift_Right (Interfaces.Shift_Left (Word, Width_A), 64 - Width_B));
      C := Natural (Interfaces.Shift_Right (Interfaces.Shift_Left (Word, Width_A + Width_B), 64 - Width_C));
      R.Position := R.Position + Count;
      Status := Ok;
   end Read_Fields;

   procedure Skip
     (R      : in out Backward_Reader;
      Count  : Natural;
      Status : out Status_Code) is
   begin
      Status := Ok;

      if Count > R.Total - R.Position then
         Status := Unexpected_End_Of_Input;
         return;
      end if;

      R.Position := R.Position + Count;
   end Skip;

   function Read_Padded
     (R     : in out Backward_Reader;
      Data  : Byte_Array;
      Count : Natural) return Interfaces.Unsigned_32
   is
      Result : constant Interfaces.Unsigned_32 := Peek (R, Data, Count);
   begin
      R.Position := R.Position + Count;
      return Result;
   end Read_Padded;

   function Over_Consumed (R : Backward_Reader) return Boolean is
   begin
      return R.Position > R.Total;
   end Over_Consumed;

   function Exhausted (R : Backward_Reader) return Boolean is
   begin
      return R.Position >= R.Total;
   end Exhausted;

   ----------------------------------------------------------------------------
   --  Backward writer
   ----------------------------------------------------------------------------

   procedure Reset (W : out Backward_Writer) is
   begin
      W.Used := 0;
      W.Pending := 0;
      W.Bits := 0;
   end Reset;

   procedure Write
     (W     : in out Backward_Writer;
      Value : Interfaces.Unsigned_32;
      Count : Natural)
   is
   begin
      --  Each call starts with at most 31 pending bits. Even a full
      --  32-bit field fits, and at most one four-byte store is needed.
      W.Pending := W.Pending or Interfaces.Shift_Left (U64 (Value) and (2 ** Count - 1), W.Bits);
      W.Bits := W.Bits + Count;
      if W.Bits >= 32 then
         W.Data (W.Used + 1 .. W.Used + 4) :=
           [Byte (W.Pending and 255),
            Byte (Interfaces.Shift_Right (W.Pending, 8) and 255),
            Byte (Interfaces.Shift_Right (W.Pending, 16) and 255),
            Byte (Interfaces.Shift_Right (W.Pending, 24) and 255)];
         W.Pending := Interfaces.Shift_Right (W.Pending, 32);
         W.Used := W.Used + 4;
         W.Bits := W.Bits - 32;
      end if;
   end Write;

   procedure Write_Group (W : in out Backward_Writer; Value : U64; Count : Natural) is
      use type System.Bit_Order;
      subtype Octets is Byte_Array (1 .. 8);
      function Bytes is new Ada.Unchecked_Conversion (U64, Octets);
      function Swap (V : U64) return U64
        with Import, Convention => Intrinsic, External_Name => "__builtin_bswap64";
      --  W.Bits is the remainder of the preceding flush. At most
      --  56 new bits and seven pending bits fit in the word.
      subtype U32 is Interfaces.Unsigned_32;
      Pending : constant U32 := U32 (W.Bits) and 7;
      Packed : constant U64 := W.Pending or Interfaces.Shift_Left (Value, Natural (Pending));
      Total : constant U32 := Pending + U32 (Count);
   begin
      --  Store a full word but commit only complete bytes. The next
      --  group overwrites the partial byte and the unused high bytes.
      W.Data (W.Used + 1 .. W.Used + 8) :=
        Bytes (if System.Default_Bit_Order = System.Low_Order_First then Packed else Swap (Packed));
      W.Used := W.Used + Natural (Interfaces.Shift_Right (Total, 3));
      W.Pending := Interfaces.Shift_Right (Packed, Natural (Total and 56));
      W.Bits := Natural (Total and 7);
   end Write_Group;

   procedure Finish (W : in out Backward_Writer; Length : out Natural) is
   begin
      --  The end mark always occupies one bit, even on a byte boundary.
      W.Pending := W.Pending or Interfaces.Shift_Left (U64'(1), W.Bits);
      for I in 1 .. W.Bits / 8 + 1 loop
         W.Used := W.Used + 1;
         W.Data (W.Used) := Byte (W.Pending and 255);
         W.Pending := Interfaces.Shift_Right (W.Pending, 8);
      end loop;
      W.Bits := 0;
      Length := W.Used;
   end Finish;

   procedure Copy_To (W : Backward_Writer; Output : out Byte_Array) is
   begin
      Output := W.Data (1 .. W.Used);
   end Copy_To;

   function Octet (W : Backward_Writer; Index : Positive) return Byte is (W.Data (Index));
end Zlib.Zstd_Bits;
