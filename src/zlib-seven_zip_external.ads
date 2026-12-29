with Interfaces;

--  Support level: private internal implementation.
private package Zlib.Seven_Zip_External is
   subtype Offset is Interfaces.Unsigned_64;
   --  Start at kAdditionalStreamsInfo. Resolve references into a self-contained
   --  main header and retain the original file offsets for the main payload.
   function Expand
     (Header : Byte_Array; Base, Available : Offset; Password : String;
      Fetch : not null access function (First, Last : Offset) return Byte_Array;
      Start, Length : out Offset; Status : out Status_Code; Encoded : Boolean := False) return Byte_Array;
end Zlib.Seven_Zip_External;
