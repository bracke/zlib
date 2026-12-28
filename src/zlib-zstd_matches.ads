with Zlib.Zstd_Bits;
with Ada.Finalization;
with Interfaces;
with Zlib.Zstd_Dictionaries;
with Zlib.Zstd_Tables;

private package Zlib.Zstd_Matches is
   --  Support level: private internal implementation.

   function Common (Data : Byte_Array; Left, Right, Limit : Natural; SIMD : Boolean) return Natural;
   --  Compare up to Limit bytes from two valid positions, including overlap.

   type History_Index is limited private;
   subtype Index_Bits is Positive range 17 .. 21;
   function History_Bits (Window : Positive; Deep : Boolean) return Index_Bits is
     (if Window >= 2 ** 22 then 21 elsif Window >= 2 ** 21 then 20 elsif Deep then 19 else 17);

   procedure Reserve
     (Index : in out History_Index; Optimize, Long : Boolean; Link_Count : Natural := 524_288;
      Plan_Count : Positive := 131_073; Two_Pass : Boolean := True; Far_Log : Index_Bits := Index_Bits'Last);
   --  The default reserves two links per position for a full block and
   --  its history, so a prepared workspace can switch strategies.
   procedure Reset (Index : in out History_Index; Same_Dictionary : Boolean := False);
   procedure Slide (Index : in out History_Index; Dropped : Natural; Indexed : Boolean);

   --  Non-overlapping matches consume at least three input bytes.
   Block_Max : constant := 131_072;
   type Sequence is record
      Extra : Interfaces.Unsigned_64;
      Width : Natural range 0 .. 62;
      Lit : Natural range 0 .. Zstd_Tables.Max_Literal_Code;
      Mat : Natural range 0 .. Zstd_Tables.Max_Match_Code;
      Off : Natural range 0 .. 30;
   end record;
   --  Keep the packed bits naturally aligned and give each code one
   --  byte. Four full Natural fields would inflate every table entry.
   for Sequence use record
      Extra at 0 range 0 .. 63;
      Width at 8 range 0 .. 7;
      Lit   at 9 range 0 .. 7;
      Mat   at 10 range 0 .. 7;
      Off   at 11 range 0 .. 7;
   end record;
   type Sequence_Array is array (0 .. Block_Max / 3 - 1) of Sequence;
   type Sample_Table is array (0 .. 8191) of Natural;
   type Sequence_Block is limited record
      --  Literals and sequences are emitted serially. Both use this
      --  writer in the heap-owned block, including prepared workspaces.
      Writer : Zstd_Bits.Backward_Writer (8 + 12 * Sequence_Array'Length);
      Items : Sequence_Array;
      Samples : Sample_Table;
      Literals : Byte_Array (1 .. Block_Max);
      Lit_Freq : Zstd_Tables.Value_Array (0 .. Zstd_Tables.Max_Literal_Code);
      Mat_Freq : Zstd_Tables.Value_Array (0 .. Zstd_Tables.Max_Match_Code);
      Off_Freq : Zstd_Tables.Value_Array (0 .. 31);
      Count, Used, Cursor : Natural;
      Repeats : Zstd_Dictionaries.Offsets;
      Independent : Boolean;
   end record;

   function Scratch (Index : History_Index) return not null access Sequence_Block;
   --  Borrow the block owned by Index after Reserve or Reset.

   type Block_Mode is (Search_Matches, Raw_Block, Literal_Block);
   function Classify
     (Index : in out History_Index; Data : Byte_Array; First : Positive; Allow_Literals : Boolean) return Block_Mode;
   --  Sample both the byte distribution and repeated phrases. A flat
   --  distribution over a small alphabet still benefits from Huffman coding.

   Interrupted : exception;
   procedure Parse
     (Index : in out History_Index; Data : Byte_Array; First : Positive;
      Level : Zstd_Level; Options : Zstd_Options;
      Block : in out Sequence_Block; Save_Prefix : Boolean := False);
   --  Data has a history prefix before First. Record matches in order.
private
   --  One link per hash-chain position, or two consecutive links
   --  (smaller, larger) per binary-tree position.
   type Link_Array is array (Natural range <>) of aliased Natural;
   type Links is access Link_Array;
   type Path_Node is record
      Cost : Natural := Natural'Last;
      Distance, Length : Natural := 0;
   end record;
   type Path_Array is array (Positive range <>) of Path_Node;
   type Path is access Path_Array;
   type Candidate is record
      Length, Distance, Nearest : Natural;
   end record;
   type Candidate_Array is array (Positive range <>) of Candidate;
   type Candidate_Access is access Candidate_Array;
   type Slots is array (0 .. 65_535) of Natural;
   type Slot_Access is access Slots;
   --  Each slot holds a 28-bit position and a four-bit hash tag.
   --  Check the tag before fetching bytes from distant history.
   Tag_Bits : constant := 4;
   Tags : constant := 2 ** Tag_Bits;
   type Far_Slots is array (Natural range <>) of Interfaces.Unsigned_32;
   type Far_Access is access Far_Slots;
   type Block_Access is access Sequence_Block;
   type History_Index is new Ada.Finalization.Limited_Controlled with record
      Storage : Block_Access;
      Heads : Slot_Access;
      Far : Far_Access;
      Children : Links;
      Plan : Path;
      Choices : Candidate_Access;
      --  Rows keep their packed tags after the Far_Count positions.
      Far_Count : Natural := 0;
      --  A run of literal-only blocks may leave a long unindexed prefix.
      Literal_Prefix : Boolean := False;
      Rows : Boolean := False;
      Hash_Shift : Natural := 0;
      Next : Positive := 1;
      --  Fast and distant table positions include the cumulative window displacement.
      Fast_Size, Origin : Natural := 0;
      --  First byte and link slot of the last fully indexed block.
      Chain_First : Natural := 0;
      --  Describes the preceding full block for row and chain searches.
      Long_Matches : Boolean := False;
      --  Next position after a short flush with an unshifted prefix.
      Partial_End : Natural := 0;
      --  Immutable dictionary prefix left after rolling back a short message.
      Saved_First, Saved_Shift : Natural := 0;
      Chain_Slot : Natural := 0;
   end record;
   overriding procedure Finalize (Index : in out History_Index);
end Zlib.Zstd_Matches;
