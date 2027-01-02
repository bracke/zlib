--  Support level: private internal implementation.
--
--  7z encoded-header encryption orchestration. Header compression is supplied
--  by the root body so codec selection stays in one place.

with Interfaces;

package Zlib.Seven_Zip_Header_Encryption is

   function Encrypt_Header
     (Archive       : Byte_Array;
      Password      : String;
      Encode_Header : not null access function
        (Input : Byte_Array; LZMA_Props : in out Byte) return Byte_Array;
      Status        : out Status_Code) return Byte_Array;
   --  Replace a plain next header with an AES -> LZMA encoded header.

   function Encrypted_Tail
     (Plain_Header  : Byte_Array;
      Pack_Size     : Interfaces.Unsigned_64;
      Password      : String;
      Encode_Header : not null access function
        (Input : Byte_Array; LZMA_Props : in out Byte) return Byte_Array;
      Status        : out Status_Code) return Byte_Array;
   --  What an archive file with Pack_Size bytes of packed data gets so that
   --  its header is encrypted: its new 32 first bytes, then all that stands
   --  behind the packed data, at least as long as Plain_Header was so that
   --  none of that stays behind.

end Zlib.Seven_Zip_Header_Encryption;
