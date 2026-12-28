private package Zlib.Zstd_Arenas is
   --  Support level: private internal implementation.
   procedure Zstd_Compress_Arena
     (Input : Byte_Array; Output : out Byte_Array; Arena : in out Byte_Array;
      Produced : out Natural; Status : out Status_Code);
end Zlib.Zstd_Arenas;
