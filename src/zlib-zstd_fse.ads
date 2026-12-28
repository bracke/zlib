with Interfaces;

with Zlib.Zstd_Bits;
with Zlib.Zstd_Tables;

package Zlib.Zstd_FSE is
   --  Support level: private internal implementation.
   --  zstd's finite state entropy coder (an ANS variant).
   --
   --  A table is described by a normalized count per symbol summing to 2**Log.
   --  Decoding walks a state through a spread table, emitting a symbol and
   --  reading a few bits per step; encoding runs the same machine backwards,
   --  which is why the payload is written and read in opposite directions.

   Max_Log    : constant Natural := 9;
   Max_Symbol : constant Natural := 255;
   Max_Table  : constant Natural := 2 ** Max_Log;

   subtype Log_Range is Natural range 5 .. Max_Log;

   type Decode_Table is private;
   type Encode_Table is private;

   procedure Read_Counts
     (Data       : Byte_Array;
      First      : Natural;
      Max_Code   : Natural;
      Counts     : out Zlib.Zstd_Tables.Count_Array;
      Log        : out Natural;
      Last_Code  : out Natural;
      Used       : out Natural;
      Status     : out Status_Code);
   --  Parse a table description: the accuracy log, then one normalized count per
   --  symbol, read forward and least-significant bit first.
   --  @param Data      the payload
   --  @param First     index of the description's first byte
   --  @param Max_Code  the largest symbol the caller allows
   --  @param Counts    the normalized counts; -1 marks a low-probability symbol
   --  @param Log       the accuracy log
   --  @param Last_Code the largest symbol actually present
   --  @param Used      bytes consumed
   --  @param Status    Ok, Invalid_Huffman_Code for a malformed description, or
   --                   Unexpected_End_Of_Input

   type Field_Kind is (Plain, Literal_Length, Match_Length, Offset_Code);

   procedure Build_Decode
     (Counts   : Zlib.Zstd_Tables.Count_Array;
      Log      : Natural;
      Table    : out Decode_Table;
      Status   : out Status_Code;
      Kind     : Field_Kind := Plain);
   --  Build a decode table from normalized counts.
   --  @param Counts the normalized counts
   --  @param Log    the accuracy log
   --  @param Kind   field to expand in each state, or Plain for Huffman weights
   --  @param Table  the resulting table
   --  @param Status Ok, or Invalid_Huffman_Code when the counts are inconsistent

   procedure Advance_Padded
     (Table : Decode_Table;
      R     : in out Zlib.Zstd_Bits.Backward_Reader;
      Data  : Byte_Array;
      State : in out Natural);
   --  Step the state on, allowing the read to run past the end of the payload.
   --  The caller detects the end with Over_Consumed afterwards; see Read_Padded.
   --  @param Table the decode table
   --  @param R     the payload reader
   --  @param Data  the payload
   --  @param State the state, updated

   procedure Build_Encode
     (Counts : Zlib.Zstd_Tables.Count_Array;
      Log    : Natural;
      Table  : out Encode_Table;
      Status : out Status_Code);
   --  Build an encode table from the same normalized counts.
   --  @param Counts the normalized counts
   --  @param Log    the accuracy log
   --  @param Table  the resulting table
   --  @param Status Ok, or Invalid_Huffman_Code when the counts are inconsistent

   procedure Init_Decode
     (Table  : Decode_Table;
      R      : in out Zlib.Zstd_Bits.Backward_Reader;
      Data   : Byte_Array;
      State  : out Natural;
      Status : out Status_Code);
   --  Read the initial state: Log bits.
   --  @param Table  the decode table
   --  @param R      the payload reader
   --  @param Data   the payload
   --  @param State  the initial state
   --  @param Status Ok, or Unexpected_End_Of_Input

   function Symbol (Table : Decode_Table; State : Natural) return Natural with Inline_Always;
   --  The symbol a state emits.
   --  @param Table the decode table
   --  @param State the current state
   --  @return the symbol

   --  A sequence lookup supplies both the value and the state transition.
   type Entry_Record is record
      Next_State : Natural range 0 .. Max_Table - 1 := 0;
      Extra      : Natural range 0 .. 31 := 0;
      Bits       : Natural range 0 .. Max_Log := 0;
      Base       : Natural := 0;
   end record;
   for Entry_Record use record
      Next_State at 0 range 0 .. 15;
      Extra      at 2 range 0 .. 7;
      Bits       at 3 range 0 .. 7;
      Base       at 4 range 0 .. 31;
   end record;

   function State_Count (Table : Decode_Table) return Positive with Inline_Always;
   function Transition (Table : Decode_Table; State : Natural) return Entry_Record with Inline_Always;

   procedure Advance_Sequence
     (Literal, Match, Offset : Decode_Table;
      R : in out Zlib.Zstd_Bits.Backward_Reader; Data : Byte_Array;
      Lit_State, Mat_State, Off_State : in out Natural; Status : out Status_Code) with Inline_Always;
   --  Update the three sequence states in literal, match, offset order.
   --  Leave all states unchanged on truncated input.
   --  @param Literal   literal length table
   --  @param Match     match length table
   --  @param Offset    offset code table
   --  @param R         backward sequence reader
   --  @param Data      sequence bitstream
   --  @param Lit_State current literal length state
   --  @param Mat_State current match length state
   --  @param Off_State current offset code state
   --  @param Status    Ok or Unexpected_End_Of_Input

   --  Encoding. The caller drives the machine in reverse: it starts the state at
   --  the LAST symbol it will encode, walks backwards, and flushes at the end.
   --  Bits therefore come out in reverse order, which is exactly what the
   --  backward reader undoes.

   procedure Init_Encode
     (Table  : Encode_Table;
      Symbol : Natural;
      State  : out Natural;
      W      : in out Zlib.Zstd_Bits.Backward_Writer);
   --  Start an encoding state on Symbol.
   --  @param Table  the encode table
   --  @param Symbol the first symbol encoded, i.e. the last one decoded
   --  @param State  the initial state
   --  @param W      the payload writer

   procedure Encode
     (Table  : Encode_Table;
      Symbol : Natural;
      State  : in out Natural;
      W      : in out Zlib.Zstd_Bits.Backward_Writer) with Inline;
   --  Encode one symbol, emitting the bits the transition needs.
   --  @param Table  the encode table
   --  @param Symbol the symbol to encode
   --  @param State  the state, updated
   --  @param W      the payload writer

   procedure Encode_Sequence
     (Offset, Match, Literal : Encode_Table;
      Off_Code, Mat_Code, Lit_Code : Natural;
      Off_State, Mat_State, Lit_State : in out Natural;
      Value : out Interfaces.Unsigned_32; Width : out Natural) with Inline_Always;
   --  Advance three states and pack their low bits in encoder order.
   --  Each transition uses at most nine bits, so the three fields fit in 27 bits.

   procedure Flush_Encode
     (Table : Encode_Table;
      State : Natural;
      W     : in out Zlib.Zstd_Bits.Backward_Writer);
   --  Write the final state, which the decoder reads first.
   --  @param Table the encode table
   --  @param State the final state
   --  @param W     the payload writer

   function Log_Of (Table : Encode_Table) return Natural;
   --  The table's accuracy log.
   --  @param Table the encode table
   --  @return the log

   procedure Normalize
     (Frequencies : Zlib.Zstd_Tables.Value_Array;
      Total       : Natural;
      Max_Code    : Natural;
      Log         : Natural;
      Counts      : out Zlib.Zstd_Tables.Count_Array;
      Status      : out Status_Code);
   --  Scale raw frequencies to normalized counts summing to 2**Log, giving every
   --  present symbol at least one slot.
   --  @param Frequencies raw symbol counts
   --  @param Total       their sum
   --  @param Max_Code    the largest symbol
   --  @param Log         the accuracy log to hit
   --  @param Counts      the normalized counts
   --  @param Status      Ok, or Invalid_Huffman_Code when normalization fails

   procedure Write_Counts
     (Counts   : Zlib.Zstd_Tables.Count_Array;
      Log      : Natural;
      Max_Code : Natural;
      Output   : out Byte_Array;
      Length   : out Natural;
      Status   : out Status_Code);
   --  Emit a table description the decoder's Read_Counts will accept.
   --  @param Counts   the normalized counts
   --  @param Log      the accuracy log
   --  @param Max_Code the largest symbol
   --  @param Output   receives the description
   --  @param Length   bytes written
   --  @param Status   Ok, or Invalid_Huffman_Code when the counts are unusable

private

   --  Keep the spread symbols for the checked reader and Huffman weights.
   type Symbol_Array is array (0 .. Max_Table - 1) of Interfaces.Unsigned_8;
   type Entry_Array is array (0 .. Max_Table - 1) of Entry_Record;

   type Decode_Table is record
      Entries : Entry_Array;
      Symbols : Symbol_Array := [others => 0];
      Log     : Natural := 0;
   end record;

   type Transform_Record is record
      Delta_Bits  : Integer := 0;
      Delta_State : Integer := 0;
   end record;

   type Transform_Array is array (0 .. Max_Symbol) of Transform_Record;
   type State_Array is array (0 .. Max_Table - 1) of Natural;

   type Encode_Table is record
      Transform : Transform_Array;
      States    : State_Array;
      Log       : Natural := 0;
   end record;

   use type Interfaces.Unsigned_32;

end Zlib.Zstd_FSE;
