with Zlib.Heap_Bytes;
with Zlib.Zstd_Bits;

private package Zlib.Zstd_Output is
   --  Support level: private internal implementation.
   --  Accumulate slices or reserve fixed encoder scratch. Decoder buffers
   --  grow only as output arrives, independently of advertised frame sizes.
   type Buffer (Limit : Natural) is tagged limited private;
   function Length (B : Buffer) return Natural;
   procedure Reserve (B : in out Buffer; Required : Natural);
   procedure Append (B : in out Buffer; Bytes : Byte_Array);
   procedure Append (B : in out Buffer; Value : Byte);
   procedure Append (B : in out Buffer; Writer : Zstd_Bits.Backward_Writer; Size : Positive);
   procedure Replace (B : in out Buffer; Index : Positive; Value : Byte);
   procedure Copy_To (B : Buffer; Output : out Byte_Array);
   procedure Clear (B : in out Buffer);
   function Result (B : Buffer) return Byte_Array;

private
   type Buffer (Limit : Natural) is tagged limited record
      Storage : Heap_Bytes.Holder;
      Used, Capacity : Natural := 0;
   end record;
end Zlib.Zstd_Output;
