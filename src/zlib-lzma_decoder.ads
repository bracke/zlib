with Interfaces;
package Zlib.LZMA_Decoder is
   --  Support level: private internal implementation.
   --  Raw LZMA payload decoder used by ZIP, 7z, and encoded headers.

   procedure Decode_Wide_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Window_Bytes : Natural := Natural'Last);

   procedure Decode_Alone_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Window_Bytes : Natural := Natural'Last);

   function Decode_Payload
     (Payload              : Byte_Array;
      Plain_Len            : Natural;
      Require_Full_Stream  : Boolean;
      Initial_Rep_Distance : Natural;
      Use_Matched_Literals : Boolean;
      Status               : out Status_Code;
      Allow_End_Marker     : Boolean := False) return Byte_Array;

end Zlib.LZMA_Decoder;
