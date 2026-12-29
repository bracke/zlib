package Zlib.XZ_Acceleration is
   --  Support level: private internal implementation.
   --  Return the number of input bytes represented by Tail, including
   --  the initial checksum. Zero selects the portable slicing loop.
   subtype Stripe is Byte_Array (1 .. 16);
   function Wide_Length (Data : Byte_Array; A, B, Limit : Natural) return Natural;
   procedure ARM_Check (Input : Byte_Array; CRC : in out Interfaces.Unsigned_32; Used : out Natural);
   procedure Fold
     (Input : Byte_Array; CRC : Interfaces.Unsigned_64; Wide : Boolean;
      Consumed : out Natural; Tail : out Stripe);
end Zlib.XZ_Acceleration;
