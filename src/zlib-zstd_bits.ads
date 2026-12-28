
with Interfaces;

package Zlib.Zstd_Bits is
   --  Support level: private internal implementation.
   function Load_LE64
     (Data : Byte_Array; At_Index : Natural) return Interfaces.Unsigned_64 with Inline_Always;
   --  Load a complete word for the backward reader or the content checksum.
   --  @param Data the payload
   --  @param At_Index first of eight consecutive bytes
   --  @return the little-endian word

   --  zstd's two bit orders.
   --
   --  zstd reads an FSE table description FORWARD, least-significant bit first,
   --  but reads the FSE and Huffman payloads BACKWARD: starting at the last byte,
   --  most-significant bit first, working towards the first byte. The last byte
   --  carries a set "end mark" bit above the payload, and the padding above that
   --  is discarded. Both orders are needed, so both live here.

   ----------------------------------------------------------------------------
   --  Forward, LSB-first: FSE table descriptions.
   ----------------------------------------------------------------------------

   type Forward_Reader is private;

   procedure Reset (R : out Forward_Reader; First : Natural);
   --  Position R at the first bit of the byte at index First.
   --  @param R     the reader
   --  @param First index of the first payload byte

   function Read
     (R      : in out Forward_Reader;
      Data   : Byte_Array;
      Count  : Natural;
      Status : out Status_Code) return Interfaces.Unsigned_32
     with Pre => Count <= 32;
   --  Read Count bits, least significant first.
   --  @param R      the reader, advanced by Count bits
   --  @param Data   the payload
   --  @param Count  number of bits, at most 32
   --  @param Status Ok, or Unexpected_End_Of_Input
   --  @return the field value

   function Peek
     (R      : Forward_Reader;
      Data   : Byte_Array;
      Count  : Natural) return Interfaces.Unsigned_32
     with Pre => Count <= 32;
   --  Read Count bits without advancing; bits past the end read as zero, which
   --  is what the table-description decoder expects at the tail.
   --  @param R     the reader
   --  @param Data  the payload
   --  @param Count number of bits, at most 32
   --  @return the field value

   procedure Skip (R : in out Forward_Reader; Count : Natural);
   --  Advance by Count bits without reading.
   --  @param R     the reader
   --  @param Count number of bits

   function Bytes_Used (R : Forward_Reader; First : Natural) return Natural;
   --  Number of whole bytes the reader has entered, rounding a partial byte up.
   --  @param R     the reader
   --  @param First the index passed to Reset
   --  @return the byte count consumed

   ----------------------------------------------------------------------------
   --  Backward, MSB-first: FSE and Huffman payloads.
   ----------------------------------------------------------------------------

   type Backward_Reader is private;
   function Remaining_Bits (R : Backward_Reader) return Natural with Inline_Always;

   procedure Start
     (R      : out Backward_Reader;
      Data   : Byte_Array;
      Status : out Status_Code);
   --  Position R just below the end mark in Data's last byte.
   --  @param R      the reader
   --  @param Data   the payload; the whole array is the bitstream
   --  @param Status Ok, Unexpected_End_Of_Input for an empty payload, or
   --                Invalid_Block_Type when the last byte has no end mark

   function Read
     (R      : in out Backward_Reader;
      Data   : Byte_Array;
      Count  : Natural;
      Status : out Status_Code) return Interfaces.Unsigned_32
     with Pre => Count <= 32;
   --  Read Count bits; the first bit read is the most significant of the result.
   --  @param R      the reader, advanced by Count bits
   --  @param Data   the payload
   --  @param Count  number of bits, at most 32
   --  @param Status Ok, or Unexpected_End_Of_Input
   --  @return the field value

   procedure Peek_Word
     (R : Backward_Reader; Data : Byte_Array; Word : out Interfaces.Unsigned_64; Available : out Boolean)
     with Inline_Always;
   --  Look ahead without consuming bits when a full word can be loaded.
   --  @param R         the backward reader
   --  @param Data      the payload used to start R
   --  @param Word      next 57 bits, left aligned, remaining bits unspecified
   --  @param Available True when at least 57 bits remain, otherwise Word is zero

   procedure Read_Fields
     (R : in out Backward_Reader; Data : Byte_Array;
      Width_A, Width_B, Width_C : Natural; A, B, C : out Natural; Status : out Status_Code)
     with Inline_Always, Pre => Width_A <= 30 and then Width_B <= 16 and then Width_C <= 16;
   --  Read three consecutive sequence fields in wire order. Width zero
   --  returns zero without advancing. A truncated group consumes the tail
   --  and reports Unexpected_End_Of_Input, as three strict reads would.
   --  @param R       the backward reader
   --  @param Data    the payload used to start R
   --  @param Width_A bit count of the first field
   --  @param Width_B bit count of the second field
   --  @param Width_C bit count of the third field
   --  @param A       first field value
   --  @param B       second field value
   --  @param C       third field value
   --  @param Status  Ok or Unexpected_End_Of_Input

   function Peek
     (R     : in out Backward_Reader;
      Data  : Byte_Array;
      Count : Natural) return Interfaces.Unsigned_32
     with Pre => Count <= 32;
   --  Read Count bits without advancing. Bits past the end read as zero, which a
   --  Huffman table lookup relies on: the last code in a stream is complete, but
   --  the fixed-width peek around it may reach past the final bit.
   --  @param R     the reader
   --  @param Data  the payload
   --  @param Count number of bits, at most 32
   --  @return the field value

   procedure Skip
     (R      : in out Backward_Reader;
      Count  : Natural;
      Status : out Status_Code) with Inline_Always;
   --  Advance by Count bits.
   --  @param R      the reader
   --  @param Count  number of bits
   --  @param Status Ok, or Unexpected_End_Of_Input when that runs past the end

   function Read_Padded
     (R     : in out Backward_Reader;
      Data  : Byte_Array;
      Count : Natural) return Interfaces.Unsigned_32
     with Pre => Count <= 32;
   --  Read Count bits, taking zeroes past the end rather than failing, and
   --  always advancing.
   --
   --  An FSE stream does not store how many symbols it holds: the decoder finds
   --  out by running past the end. The last state transition is allowed to read
   --  bits that are not there, and it is that OVER-consumption -- not the
   --  absence of bits -- that marks the end. Stopping as soon as the bits run out
   --  loses the final symbol.
   --
   --  @param R     the reader, advanced by Count bits even beyond the end
   --  @param Data  the payload
   --  @param Count number of bits, at most 32
   --  @return the field value, zero-filled past the end

   function Over_Consumed (R : Backward_Reader) return Boolean;
   --  True once a read has gone past the end of the payload.
   --  @param R the reader
   --  @return whether the stream has been over-read

   function Exhausted (R : Backward_Reader) return Boolean;
   --  True once every payload bit has been consumed.
   --  @param R the reader
   --  @return whether the stream is spent

   ----------------------------------------------------------------------------
   --  Backward writer: produces a stream the backward reader accepts.
   ----------------------------------------------------------------------------

   type Backward_Writer (Capacity : Positive) is limited private;

   procedure Reset (W : out Backward_Writer);
   --  Empty W.
   --  @param W the writer

   procedure Write
     (W     : in out Backward_Writer;
      Value : Interfaces.Unsigned_32;
      Count : Natural)
     with Inline, Pre => Count <= 32;
   --  Append one field, in ENCODER order. Finish lays the fields out back to
   --  front, so the LAST field written is the FIRST a Backward_Reader returns --
   --  the convention zstd's entropy coders rely on, since an FSE state depends
   --  on the symbols that follow it and so must be encoded in reverse.
   --  @param W     the writer
   --  @param Value the field value
   --  @param Count number of bits, at most 32

   procedure Write_Group (W : in out Backward_Writer; Value : Interfaces.Unsigned_64; Count : Natural) with Inline;
   --  Append up to 56 pre-masked bits after Reset or another group.
   --  Callers reserve an extra word. Fewer than eight bits stay pending.

   procedure Finish (W : in out Backward_Writer; Length : out Natural);
   procedure Copy_To (W : Backward_Writer; Output : out Byte_Array);
   --  Copy the complete stream to an exactly sized destination after Finish.
   function Octet (W : Backward_Writer; Index : Positive) return Byte;
   --  Finish writes the stop bit and returns the byte count for Octet.

private

   type Forward_Reader is record
      Next_Byte : Natural := 0;
      Bit_Index : Natural range 0 .. 7 := 0;
   end record;

   type Backward_Reader is record
      --  Position in the virtual bit sequence: byte order reversed, and within
      --  each byte most-significant bit first.
      Position : Natural := 0;
      Total    : Natural := 0;
      --  Cache the next 64 bits, with the highest bit at Base. The same
      --  immutable payload is used for every lookup between Start calls.
      Word : Interfaces.Unsigned_64 := 0;
      Base : Natural := 0;
      Loaded : Boolean := False;
   end record;

   type Backward_Writer (Capacity : Positive) is limited record
      Data : Byte_Array (1 .. Capacity);
      Used : Natural := 0;
      Pending : Interfaces.Unsigned_64 := 0;
      Bits : Natural := 0;
   end record;

end Zlib.Zstd_Bits;
