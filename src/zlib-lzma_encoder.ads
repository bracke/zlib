with Zlib.LZMA_Core;

package Zlib.LZMA_Encoder is
   --  Support level: private internal implementation.
   --  Bounded LZMA encoder and optimal-parser orchestration.

   procedure Encode_ZIP
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Include_Header : Boolean := True; Properties : Byte := Zlib.LZMA_Core.Default_Props;
      End_Marker : Boolean := False);
   --  One range-coded stream, with bounded hash search and optional EOS marker.

   function Encode_Bounded
     (Plain          : Byte_Array;
      Lit_Ctx_Bits   : Natural := Zlib.LZMA_Core.Default_LC;
      Lit_Pos_Bits   : Natural := Zlib.LZMA_Core.Default_LP;
      Pos_State_Bits : Natural := Zlib.LZMA_Core.Default_PB) return Byte_Array;

end Zlib.LZMA_Encoder;
