with Ada.Containers.Vectors;
with Interfaces;

--  Support level: private internal implementation.
private package Zlib.Seven_Zip_Digests is
   type Digest is record
      Defined : Boolean := False;
      Value : Interfaces.Unsigned_32 := 0;
   end record;
   package Checks is new Ada.Containers.Vectors (Positive, Digest);

   --  Read the all-defined marker or a high-bit-first bitmap followed by
   --  just the present little-endian values. Reject truncation before use.
   procedure Read
     (Header : Byte_Array; P : in out Natural; Count : Natural; Values : out Checks.Vector);
   procedure Skip_Duplicate
     (Header : Byte_Array; P : in out Natural; Folder_CRC : Interfaces.Unsigned_32);
end Zlib.Seven_Zip_Digests;
