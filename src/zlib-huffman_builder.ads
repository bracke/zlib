package Zlib.Huffman_Builder is
   --  Support level: private internal implementation.
   --  Deterministic Deflate-oriented Huffman length builder.
   --
   --  Produces length-limited Huffman code lengths for a caller-provided
   --  frequency table: frequent symbols receive short codes, every present
   --  symbol a nonzero length no longer than the limit, and the code is
   --  complete. The construction is Zlib.BZip2_Lengths' (ties break towards
   --  shallower trees; frequencies are halved and the tree rebuilt while the
   --  limit is exceeded), applied to the present symbols only.

   Max_Deflate_Code_Length : constant Natural := 15;

   --  The limit for the code-length alphabet, whose lengths are sent in
   --  three bits.
   Max_Code_Length_Code_Length : constant Natural := 7;

   type Frequency_Array is array (Natural range <>) of Natural;
   type Length_Array is array (Natural range <>) of Natural range 0 .. Max_Deflate_Code_Length;

   procedure Build_Lengths
     (Frequencies     : Frequency_Array;
      Lengths         : out Length_Array;
      Required_Symbol : Natural;
      Max_Length      : Positive := Max_Deflate_Code_Length)
     with Pre => Max_Length <= Max_Deflate_Code_Length
                 and then Frequencies'Length <= 2 ** Max_Length;
   --  Build deterministic code lengths from Frequencies.
   --  Required_Symbol is forced present even when its frequency is zero (it
   --  is then weighted as frequency one). The output range must match
   --  Frequencies'Range. At least two symbols are made present when possible
   --  because one-symbol dynamic alphabets are less portable across Deflate
   --  implementations; the added symbol is the lowest other one.
   --  @param Frequencies Frequencies argument supplied to Build_Lengths
   --  @param Lengths Lengths argument supplied to Build_Lengths
   --  @param Required_Symbol Required_Symbol argument supplied to Build_Lengths
   --  @param Max_Length the longest code allowed
end Zlib.Huffman_Builder;
