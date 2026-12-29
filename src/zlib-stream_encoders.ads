private package Zlib.Stream_Encoders is
   --  Support level: private internal implementation.
   procedure Encode
     (Format : Stream_Format;
      Read   : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write  : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code; Workers : Compression_Workers := 1;
      Options : LZ4_Options := (others => <>); Brotli_Window : Brotli_Window_Log := 16;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False; Profile : XZ_Profile := (others => <>));

   function Encode_Array
     (Format : Stream_Format; Input : Byte_Array; Status : out Status_Code;
      Options : LZ4_Options := (others => <>); Brotli_Window : Brotli_Window_Log := 16;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) return Byte_Array;
end Zlib.Stream_Encoders;
