separate (Zlib)
function Decode_Header_Payload
  (Input          : Byte_Array;
   Method         : Seven_Zip_Coder_Method;
   LZMA_Props     : Byte_Array;
   Expected_Size  : Natural;
   Delta_Distance : Positive;
   PPMd_Order     : Natural;
   PPMd_Memory    : Interfaces.Unsigned_32;
   Decode_Status  : out Status_Code) return Byte_Array
is
   Props : Seven_Zip_LZMA_Props := [others => 0];
begin
   Decode_Status := Ok;

   case Method is
      when Seven_Zip_Copy =>
         return Input;

      when Seven_Zip_Deflate64_Method =>
         return Deflate64.Expand (Input, Expected_Size, Decode_Status);

      when Seven_Zip_Deflate_Method =>
         return Inflate_Raw_Exact (Input, Decode_Status);

      when Seven_Zip_BZip2_Method =>
         return BZip2_Decompress
           (Input, Expected_Size, Decode_Status);

      when Seven_Zip_LZMA_Method =>
         if LZMA_Props'Length /= Props'Length then
            Decode_Status := Unsupported_Method;
            return [];
         end if;

         for Offset in 0 .. Props'Length - 1 loop
            Props (Props'First + Offset) :=
              LZMA_Props (LZMA_Props'First + Offset);
         end loop;

         return LZMA_Decode_Raw_Encoded_Header
           (Input, Props, Expected_Size, Decode_Status);

      when Seven_Zip_LZMA2_Method =>
         return LZMA2_Decode
           (Input, Expected_Size, Decode_Status);

      when Swap_Method =>
         return Seven_Zip_Filters.Swapped (Input, Word_Size (Method));

      when Seven_Zip_Delta_Method =>
         return Zlib.Seven_Zip_Filters.Delta_Decode_Checked
           (Input, Delta_Distance, Decode_Status);

      when Seven_Zip_BCJ_X86_Method =>
         return Zlib.Seven_Zip_Filters.X86_BCJ_Decode
           (Input, Decode_Status);

      when Seven_Zip_BCJ_ARM_Method
         | Seven_Zip_BCJ_ARMT_Method
         | Seven_Zip_BCJ_PPC_Method
         | Seven_Zip_BCJ_SPARC_Method
         | Seven_Zip_BCJ_ARM64_Method
         | Seven_Zip_BCJ_IA64_Method
         | Seven_Zip_BCJ_RISCV_Method =>
         return Zlib.Seven_Zip_Filters.Branch_Convert
           (Branch_Arch_Of (Method), Input,
            Encoding => False);

      when Seven_Zip_PPMd_Method =>
         return Zlib.PPMd7.Decompress
           (Input, Expected_Size, PPMd_Order,
            PPMd_Memory, Decode_Status);

      when Seven_Zip_BCJ2_Method | Seven_Zip_AES_Method =>
         Decode_Status := Unsupported_Method;
         return [];
   end case;
end Decode_Header_Payload;
