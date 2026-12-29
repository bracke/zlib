with Zlib.XZ_Acceleration;
with Ada.Unchecked_Conversion;
with Zlib.Archive_Paths;
with Interfaces.C_Streams;
with Zlib.Archive_Unix;
with Ada.Calendar.Formatting;
with Zlib.Archive_Metadata;
with Zlib.Seven_Zip_External;
with Zlib.Seven_Zip_Streams;
with Zlib.Seven_Zip_Digests;
with Zlib.Archive_Parts;
with Zlib.ZIP_Legacy;
with Zlib.Deflate64;
with Zlib.Seven_Zip_Coders;
with Ada.IO_Exceptions;
with Zlib.PPMd8;
with Zlib.XZ_RISCV_Filter;
with Zlib.Parallel_Jobs;
with CryptoLib.Hashes;
with Zlib.Stream_Encoders;
with Zlib.Heap_Objects;
with Zlib.Zstd_Workspaces;
with Zlib.Zstd_Arenas;
with Zlib.Zstd_Jobs;
with Ada.Containers.Vectors;
with Ada.Exceptions;
with Ada.Streams; use Ada.Streams;
with Ada.Streams.Stream_IO; use Ada.Streams.Stream_IO;
with Ada.Unchecked_Deallocation;
with Ada.Containers; use Ada.Containers;
with Interfaces.C;
with System.Address_To_Access_Conversions;

with CryptoLib.Checksums;
with Zlib.Block_Chooser; use Zlib.Block_Chooser;
with Zlib.Fast_Inflate;
with Zlib.Fixed_Compress;
with Zlib.Deflate_Tables;
with Zlib.Huffman_Builder;
with Zlib.LZ77_Matcher;
with Zlib.LZMA_Core;
with Zlib.LZMA2_Decoder;
with Zlib.Brotli_Decoder;
with Zlib.LZ4_Decoder;
with Zlib.LZMA2_Encoder;
with Zlib.BZip2_Decoder;
with Zlib.BZip2_Encoder;
with Zlib.Zstd_Decoder;
with Zlib.Zstd_Encoder;
with Zlib.Zstd_Dictionaries;
with Zlib.Zstd_Filters;
with Zlib.Zstd_Frames;
with Zlib.LZMA_Decoder;
with Zlib.LZMA_Encoder;
with Zlib.LZMA_Encoder_Selection;
with Zlib.LZMA_Properties;
with Zlib.LZMA_Raw;
with Zlib.Stream_Bits;
with Zlib.Stream_Inflate;
with Zlib.Sliding_Window;
with Zlib.Archive_Listing;
with Zlib.Ar_Reader;
with Zlib.Cab_Reader;
with Zlib.Cpio_Reader;
with Zlib.Iso_Reader;
with Zlib.Rar_Reader;
with Zlib.Archive_Directory_Extraction;
with Zlib.ZIP_Streaming_Extraction;
with Zlib.ZIP_End_Records;
with Zlib.Staged_Output;
with Zlib.Seven_Zip_BCJ2_Writing;
with Zlib.Seven_Zip_Codec_Packing;
with Zlib.Seven_Zip_Codec_Writing;
with Zlib.Seven_Zip_Filters;
with Zlib.Seven_Zip_Container;
with Zlib.Seven_Zip_Encrypted_Writing;
with Zlib.Seven_Zip_File_Extraction;
with Zlib.Seven_Zip_File_Writing;
with Zlib.Seven_Zip_Filtered_Writing;
with Zlib.Seven_Zip_Folder_Decoding;
with Zlib.Seven_Zip_Header_Encryption;
with Zlib.Seven_Zip_Header_Reading;
with Zlib.Seven_Zip_Listing;
with Zlib.Seven_Zip_Volumes;
with Zlib.PPMd7;
with Zlib.Seven_Zip_AES;
with Zlib.Zip_AES;
with Zlib.Seven_Zip_Methods; use Zlib.Seven_Zip_Methods;
with Zlib.Seven_Zip_Numbers;
with Zlib.Seven_Zip_Paths;
with Zlib.Seven_Zip_Properties;
with Zlib.Native_Files;
with Zlib.Heap_Bytes;

package body Zlib is

   use type Ada.Exceptions.Exception_Id;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type System.Address;

   --  Every codec is now pure Ada: Deflate, LZMA/LZMA2, PPMd7, bzip2 and zstd.
   --  The crate links no compression library, so it carries no Linker_Options.

   package SIO renames Ada.Streams.Stream_IO;
   package US renames Ada.Strings.Unbounded;

   package Bit_Source_Addresses is new
     System.Address_To_Access_Conversions (Zlib.Stream_Bits.Bit_Source);

   package Window_Addresses is new
     System.Address_To_Access_Conversions (Zlib.Sliding_Window.Window);

   package Decoder_Addresses is new
     System.Address_To_Access_Conversions (Zlib.Stream_Inflate.Decoder);

   procedure Free is new
     Ada.Unchecked_Deallocation
       (Object => Zlib.Stream_Bits.Bit_Source,
        Name   => Bit_Source_Addresses.Object_Pointer);

   procedure Free is new
     Ada.Unchecked_Deallocation
       (Object => Zlib.Sliding_Window.Window,
        Name   => Window_Addresses.Object_Pointer);

   procedure Free is new
     Ada.Unchecked_Deallocation
       (Object => Zlib.Stream_Inflate.Decoder,
        Name   => Decoder_Addresses.Object_Pointer);

   function Contains_NUL (Text : String) return Boolean
     with SPARK_Mode => On
   is
   begin
      for Ch of Text loop
         if Character'Pos (Ch) = 0 then
            return True;
         end if;
      end loop;
      return False;
   end Contains_NUL;

   function Compute_Adler32 (Input : Byte_Array) return Interfaces.Unsigned_32 is
      State : CryptoLib.Checksums.Adler32_State;
   begin
      CryptoLib.Checksums.Adler32_Reset (State);
      for B of Input loop
         CryptoLib.Checksums.Adler32_Update (State, Ada.Streams.Stream_Element (B));
      end loop;
      return CryptoLib.Checksums.Adler32_Value (State);
   end Compute_Adler32;

   function Compute_CRC32 (Input : Byte_Array) return Interfaces.Unsigned_32 is
      State : CryptoLib.Checksums.CRC32_State;
   begin
      CryptoLib.Checksums.CRC32_Reset (State);
      for B of Input loop
         CryptoLib.Checksums.CRC32_Update (State, Ada.Streams.Stream_Element (B));
      end loop;
      return CryptoLib.Checksums.CRC32_Value (State);
   end Compute_CRC32;

   --  The block checks cover every decoded byte. Precompute the reflected
   --  transitions once, retaining CryptoLib's CRC32 polynomial and bit order.
   type XZ_Table_32 is array (0 .. 15, Byte) of Interfaces.Unsigned_32;
   type XZ_Table_64 is array (0 .. 15, Byte) of Interfaces.Unsigned_64;
   type XZ_Check_Table is record
      CRC32 : XZ_Table_32;
      CRC64 : XZ_Table_64;
   end record;

   function Make_XZ_Checks return XZ_Check_Table is
      Poly : constant Interfaces.Unsigned_64 := 16#C96C_5795_D787_0F42#;
   begin
      return T : XZ_Check_Table do
         for B in Byte loop
            T.CRC32 (0, B) := 0;
            CryptoLib.Checksums.CRC32_Update_Raw (T.CRC32 (0, B), Stream_Element (B));
            T.CRC64 (0, B) := Interfaces.Unsigned_64 (B);
            for Bit in 1 .. 8 loop
               T.CRC64 (0, B) := Interfaces.Shift_Right (T.CRC64 (0, B), 1)
                 xor (if (T.CRC64 (0, B) and 1) /= 0 then Poly else 0);
            end loop;
         end loop;
         for I in 1 .. 15 loop
            for B in Byte loop
               T.CRC32 (I, B) := Interfaces.Shift_Right (T.CRC32 (I - 1, B), 8)
                 xor T.CRC32 (0, Byte (T.CRC32 (I - 1, B) and 255));
            end loop;
         end loop;
         for I in 1 .. 15 loop
            for B in Byte loop
               T.CRC64 (I, B) := Interfaces.Shift_Right (T.CRC64 (I - 1, B), 8)
                 xor T.CRC64 (0, Byte (T.CRC64 (I - 1, B) and 255));
            end loop;
         end loop;
      end return;
   end Make_XZ_Checks;

   XZ_Checks : constant XZ_Check_Table := Make_XZ_Checks;

   --  Mix the reflected CRC into the low bytes before slicing by 16.
   --  The vector conversion permits unaligned input on either byte order.
   subtype XZ_Stripe is Byte_Array (1 .. 16);
   type XZ_Lanes is array (0 .. 15) of Byte with Alignment => 16;
   pragma Machine_Attribute (XZ_Lanes, "vector_type");
   function XZ_Load is new Ada.Unchecked_Conversion (XZ_Stripe, XZ_Lanes);
   --  Isolate the lane operation so the optimizer keeps a vector XOR even
   --  though the table lookups that follow consume individual bytes.
   function XZ_Xor (Left, Right : XZ_Lanes) return XZ_Lanes with No_Inline;
   function XZ_Xor (Left, Right : XZ_Lanes) return XZ_Lanes is
      Result : XZ_Lanes;
   begin
      for I in XZ_Lanes'Range loop
         Result (I) := Left (I) xor Right (I);
      end loop;
      return Result;
   end XZ_Xor;

   function XZ_Mix (Data : XZ_Stripe; CRC : Interfaces.Unsigned_64) return XZ_Lanes with Inline_Always;
   function XZ_Mix (Data : XZ_Stripe; CRC : Interfaces.Unsigned_64) return XZ_Lanes is
      Mask : XZ_Lanes := [others => 0];
      V : constant XZ_Lanes := XZ_Load (Data);
   begin
      for I in 0 .. 7 loop
         Mask (I) := Byte (Interfaces.Shift_Right (CRC, 8 * I) and 255);
      end loop;
      return XZ_Xor (V, Mask);
   end XZ_Mix;

   function Compute_XZ_CRC32
     (Input : Byte_Array; Previous : Interfaces.Unsigned_32 := 0) return Interfaces.Unsigned_32
   is
      CRC : Interfaces.Unsigned_32 := not Previous;
      Pos : Natural := 0;
      V : XZ_Lanes;
      Tail : XZ_Acceleration.Stripe;
      procedure Reduce with Inline_Always;
      procedure Reduce is
      begin
         CRC := XZ_Checks.CRC32 (15, V (0)) xor XZ_Checks.CRC32 (14, V (1))
           xor XZ_Checks.CRC32 (13, V (2)) xor XZ_Checks.CRC32 (12, V (3))
           xor XZ_Checks.CRC32 (11, V (4)) xor XZ_Checks.CRC32 (10, V (5))
           xor XZ_Checks.CRC32 (9, V (6)) xor XZ_Checks.CRC32 (8, V (7))
           xor XZ_Checks.CRC32 (7, V (8)) xor XZ_Checks.CRC32 (6, V (9))
           xor XZ_Checks.CRC32 (5, V (10)) xor XZ_Checks.CRC32 (4, V (11))
           xor XZ_Checks.CRC32 (3, V (12)) xor XZ_Checks.CRC32 (2, V (13))
           xor XZ_Checks.CRC32 (1, V (14)) xor XZ_Checks.CRC32 (0, V (15));
      end Reduce;
   begin
      XZ_Acceleration.ARM_Check (Input, CRC, Pos);
      if Pos = 0 and then Input'Length >= 128 then
         XZ_Acceleration.Fold (Input, Interfaces.Unsigned_64 (CRC), False, Pos, Tail);
         if Pos > 0 then
            V := XZ_Load (Tail);
            Reduce;
         end if;
      end if;
      while Input'Length - Pos >= 16 loop
         V := XZ_Mix (Input (Input'First + Pos .. Input'First + (Pos + 15)), Interfaces.Unsigned_64 (CRC));
         Reduce;
         Pos := Pos + 16;
      end loop;
      while Pos < Input'Length loop
         CRC := Interfaces.Shift_Right (CRC, 8)
           xor XZ_Checks.CRC32 (0, Byte (CRC and 255) xor Input (Input'First + Pos));
         Pos := Pos + 1;
      end loop;
      return not CRC;
   end Compute_XZ_CRC32;

   function Compute_XZ_CRC64
     (Input : Byte_Array; Previous : Interfaces.Unsigned_64 := 0) return Interfaces.Unsigned_64
   is
      CRC : Interfaces.Unsigned_64 := not Previous;
      Pos : Natural := 0;
      V : XZ_Lanes;
      Tail : XZ_Acceleration.Stripe;
      procedure Reduce with Inline_Always;
      procedure Reduce is
      begin
         CRC := XZ_Checks.CRC64 (15, V (0)) xor XZ_Checks.CRC64 (14, V (1))
           xor XZ_Checks.CRC64 (13, V (2)) xor XZ_Checks.CRC64 (12, V (3))
           xor XZ_Checks.CRC64 (11, V (4)) xor XZ_Checks.CRC64 (10, V (5))
           xor XZ_Checks.CRC64 (9, V (6)) xor XZ_Checks.CRC64 (8, V (7))
           xor XZ_Checks.CRC64 (7, V (8)) xor XZ_Checks.CRC64 (6, V (9))
           xor XZ_Checks.CRC64 (5, V (10)) xor XZ_Checks.CRC64 (4, V (11))
           xor XZ_Checks.CRC64 (3, V (12)) xor XZ_Checks.CRC64 (2, V (13))
           xor XZ_Checks.CRC64 (1, V (14)) xor XZ_Checks.CRC64 (0, V (15));
      end Reduce;
   begin
      if Input'Length >= 128 then
         XZ_Acceleration.Fold (Input, CRC, True, Pos, Tail);
         if Pos > 0 then
            V := XZ_Load (Tail);
            Reduce;
         end if;
      end if;
      while Input'Length - Pos >= 16 loop
         V := XZ_Mix (Input (Input'First + Pos .. Input'First + (Pos + 15)), CRC);
         Reduce;
         Pos := Pos + 16;
      end loop;
      while Pos < Input'Length loop
         CRC := Interfaces.Shift_Right (CRC, 8)
           xor XZ_Checks.CRC64 (0, Byte (CRC and 255) xor Input (Input'First + Pos));
         Pos := Pos + 1;
      end loop;
      return not CRC;
   end Compute_XZ_CRC64;

   function Saturating_Compression_Bound
     (Input_Length : Natural;
      Wrapper_Size : Natural) return Natural
     with SPARK_Mode => On
   is
      Blocks : constant Natural :=
        (if Input_Length = 0
         then 1
         else Input_Length / Max_Compress_Block_Size
           + (if Input_Length mod Max_Compress_Block_Size = 0 then 0 else 1));
   begin
      if Input_Length > (Natural'Last - Wrapper_Size) / 2 then
         return Natural'Last;
      end if;

      declare
         Doubled : constant Natural := Input_Length * 2;
      begin
         if Blocks > (Natural'Last - Wrapper_Size - Doubled) / 512 then
            return Natural'Last;
         end if;

         return Doubled + Blocks * 512 + Wrapper_Size;
      end;
   end Saturating_Compression_Bound;

   function Looks_Like_Zlib_Header (Input : Byte_Array) return Boolean
     with SPARK_Mode => On
   is
      CMF   : Natural;
      FLG   : Natural;
      Value : Natural;
   begin
      if Input'Length < 2 then
         return False;
      end if;

      CMF := Natural (Input (Input'First));
      FLG := Natural (Input (Input'First + 1));

      if (CMF mod 16) /= 8 then
         return False;
      end if;

      if (CMF / 16) > 7 then
         return False;
      end if;

      Value := CMF * 256 + FLG;
      return (Value mod 31) = 0;
   end Looks_Like_Zlib_Header;

   function Looks_Like_GZip_Header (Input : Byte_Array) return Boolean
     with SPARK_Mode => On
   is
      ID1 : Byte;
      ID2 : Byte;
      CM  : Byte;
      FLG : Natural;
   begin
      if Input'Length < 4 then
         return False;
      end if;

      ID1 := Input (Input'First);
      ID2 := Input (Input'First + 1);
      CM  := Input (Input'First + 2);
      FLG := Natural (Input (Input'First + 3));

      return ID1 = 16#1F#
        and then ID2 = 16#8B#
        and then CM = 8
        and then FLG < 16#20#;
   end Looks_Like_GZip_Header;

   function No_GZip_Metadata return GZip_Metadata is
   begin
      return
        (Has_Name    => False,
         Has_Comment => False,
         Has_MTime   => False,
         Has_OS      => False,
         Has_XFL     => False,
         Has_Extra   => False,
         Header_CRC  => False,
         Name        => US.Null_Unbounded_String,
         Comment     => US.Null_Unbounded_String,
         Extra       => US.Null_Unbounded_String,
         MTime       => 0,
         OS          => 255,
         XFL         => 0,
         Header_Len  => 0,
         Valid       => True);
   end No_GZip_Metadata;

   procedure Set_Name (Metadata : in out GZip_Metadata; Name : String) is
   begin
      if Contains_NUL (Name) then
         Metadata.Valid := False;
         Metadata.Has_Name := False;
         Metadata.Name := US.Null_Unbounded_String;
      else
         Metadata.Has_Name := True;
         Metadata.Name := US.To_Unbounded_String (Name);
      end if;
   end Set_Name;

   procedure Set_Comment (Metadata : in out GZip_Metadata; Comment : String) is
   begin
      if Contains_NUL (Comment) then
         Metadata.Valid := False;
         Metadata.Has_Comment := False;
         Metadata.Comment := US.Null_Unbounded_String;
      else
         Metadata.Has_Comment := True;
         Metadata.Comment := US.To_Unbounded_String (Comment);
      end if;
   end Set_Comment;

   procedure Set_MTime
     (Metadata : in out GZip_Metadata; MTime : Interfaces.Unsigned_32)
     with SPARK_Mode => On
   is
   begin
      Metadata.Has_MTime := True;
      Metadata.MTime := MTime;
   end Set_MTime;

   procedure Set_OS (Metadata : in out GZip_Metadata; OS : Byte)
     with SPARK_Mode => On
   is
   begin
      Metadata.Has_OS := True;
      Metadata.OS := OS;
   end Set_OS;

   procedure Set_XFL (Metadata : in out GZip_Metadata; XFL : Byte)
     with SPARK_Mode => On
   is
   begin
      Metadata.Has_XFL := True;
      Metadata.XFL := XFL;
   end Set_XFL;

   procedure Set_Extra (Metadata : in out GZip_Metadata; Extra : Byte_Array) is
      Encoded : US.Unbounded_String := US.Null_Unbounded_String;
   begin
      if Extra'Length > 65_535 then
         Metadata.Valid := False;
         Metadata.Has_Extra := False;
         Metadata.Extra := US.Null_Unbounded_String;
         return;
      end if;

      for B of Extra loop
         US.Append (Encoded, Character'Val (Integer (B)));
      end loop;

      Metadata.Has_Extra := True;
      Metadata.Extra := Encoded;
   end Set_Extra;

   procedure Set_Header_CRC
     (Metadata : in out GZip_Metadata; Enabled : Boolean)
     with SPARK_Mode => On
   is
   begin
      Metadata.Header_CRC := Enabled;
   end Set_Header_CRC;

   function Is_Valid (Metadata : GZip_Metadata) return Boolean is
   begin
      return Metadata.Valid;
   end Is_Valid;

   function Has_Name (Metadata : GZip_Metadata) return Boolean is
   begin
      return Metadata.Has_Name;
   end Has_Name;

   function Name (Metadata : GZip_Metadata) return String is
   begin
      return US.To_String (Metadata.Name);
   end Name;

   function Has_Comment (Metadata : GZip_Metadata) return Boolean is
   begin
      return Metadata.Has_Comment;
   end Has_Comment;

   function Comment (Metadata : GZip_Metadata) return String is
   begin
      return US.To_String (Metadata.Comment);
   end Comment;

   function Has_MTime (Metadata : GZip_Metadata) return Boolean is
   begin
      return Metadata.Has_MTime;
   end Has_MTime;

   function MTime (Metadata : GZip_Metadata) return Interfaces.Unsigned_32 is
   begin
      return Metadata.MTime;
   end MTime;

   function Has_OS (Metadata : GZip_Metadata) return Boolean is
   begin
      return Metadata.Has_OS;
   end Has_OS;

   function OS (Metadata : GZip_Metadata) return Byte is
   begin
      return Metadata.OS;
   end OS;

   function Has_XFL (Metadata : GZip_Metadata) return Boolean is
   begin
      return Metadata.Has_XFL;
   end Has_XFL;

   function XFL (Metadata : GZip_Metadata) return Byte is
   begin
      return Metadata.XFL;
   end XFL;

   function Has_Extra (Metadata : GZip_Metadata) return Boolean is
   begin
      return Metadata.Has_Extra;
   end Has_Extra;

   function Extra (Metadata : GZip_Metadata) return Byte_Array is
      Text   : constant String := US.To_String (Metadata.Extra);
      Result_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, Text'Length - 1);
      Result : Byte_Array renames Result_Store.Data.all;
   begin
      for I in Text'Range loop
         Result (I - Text'First) := Byte (Character'Pos (Text (I)));
      end loop;
      return Result;
   end Extra;

   function Has_Header_CRC (Metadata : GZip_Metadata) return Boolean is
   begin
      return Metadata.Header_CRC;
   end Has_Header_CRC;

   function Header_Length (Metadata : GZip_Metadata) return Natural is
   begin
      return Metadata.Header_Len;
   end Header_Length;

   procedure Read_GZip_Header
     (Input    : Byte_Array;
      Metadata : out GZip_Metadata;
      Status   : out Status_Code)
   is
      FLG       : Byte;
      Pos       : Natural;   --  offset (from Input'First) of the next byte
      Truncated : Boolean := False;

      function At_Off (K : Natural) return Byte is (Input (Input'First + K));

      --  Read a NUL-terminated Latin-1 string starting at Pos, advancing Pos
      --  past the terminator. Sets Truncated when no NUL is found before the
      --  end of Input.
      function Read_C_String return String is
         Start : constant Natural := Pos;
      begin
         while Pos < Input'Length and then At_Off (Pos) /= 0 loop
            Pos := Pos + 1;
         end loop;
         if Pos >= Input'Length then
            Truncated := True;
            return "";
         end if;
         declare
            Text : String (1 .. Pos - Start);
         begin
            for I in 0 .. Pos - Start - 1 loop
               Text (I + 1) := Character'Val (Integer (At_Off (Start + I)));
            end loop;
            Pos := Pos + 1;   --  skip the NUL
            return Text;
         end;
      end Read_C_String;
   begin
      Metadata := No_GZip_Metadata;

      if Input'Length < 10
        or else At_Off (0) /= 16#1F#
        or else At_Off (1) /= 16#8B#
        or else At_Off (2) /= 16#08#
      then
         Metadata.Valid := False;
         Status := Invalid_Header;
         return;
      end if;

      FLG := At_Off (3);

      --  RFC 1952 reserves FLG bits 5..7; a conforming header leaves them zero.
      if (FLG and 16#E0#) /= 0 then
         Metadata.Valid := False;
         Status := Invalid_Header;
         return;
      end if;

      Set_MTime
        (Metadata,
         Interfaces.Unsigned_32 (At_Off (4))
         + Interfaces.Shift_Left (Interfaces.Unsigned_32 (At_Off (5)), 8)
         + Interfaces.Shift_Left (Interfaces.Unsigned_32 (At_Off (6)), 16)
         + Interfaces.Shift_Left (Interfaces.Unsigned_32 (At_Off (7)), 24));
      Set_XFL (Metadata, At_Off (8));
      Set_OS (Metadata, At_Off (9));

      Pos := 10;

      if (FLG and 16#04#) /= 0 then   --  FEXTRA
         if Pos + 2 > Input'Length then
            Metadata.Valid := False;
            Status := Unexpected_End_Of_Input;
            return;
         end if;
         declare
            XLEN : constant Natural :=
              Natural (At_Off (Pos)) + Natural (At_Off (Pos + 1)) * 256;
         begin
            Pos := Pos + 2;
            if Pos + XLEN > Input'Length then
               Metadata.Valid := False;
               Status := Unexpected_End_Of_Input;
               return;
            end if;
            declare
               Field_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, XLEN - 1);
               Field : Byte_Array renames Field_Store.Data.all;
            begin
               for I in 0 .. XLEN - 1 loop
                  Field (I) := At_Off (Pos + I);
               end loop;
               Set_Extra (Metadata, Field);
            end;
            Pos := Pos + XLEN;
         end;
      end if;

      if (FLG and 16#08#) /= 0 then   --  FNAME
         declare
            N : constant String := Read_C_String;
         begin
            if Truncated then
               Metadata.Valid := False;
               Status := Unexpected_End_Of_Input;
               return;
            end if;
            Set_Name (Metadata, N);
         end;
      end if;

      if (FLG and 16#10#) /= 0 then   --  FCOMMENT
         declare
            C : constant String := Read_C_String;
         begin
            if Truncated then
               Metadata.Valid := False;
               Status := Unexpected_End_Of_Input;
               return;
            end if;
            Set_Comment (Metadata, C);
         end;
      end if;

      if (FLG and 16#02#) /= 0 then   --  FHCRC
         if Pos + 2 > Input'Length then
            Metadata.Valid := False;
            Status := Unexpected_End_Of_Input;
            return;
         end if;
         --  The FHCRC field is the low 16 bits of the CRC-32 of every header
         --  byte before it; validate it rather than merely skipping it.
         declare
            Expected : constant Natural :=
              Natural (At_Off (Pos)) + Natural (At_Off (Pos + 1)) * 256;
            CRC      : CryptoLib.Checksums.CRC32_State;
         begin
            CryptoLib.Checksums.CRC32_Reset (CRC);
            for I in 0 .. Pos - 1 loop
               CryptoLib.Checksums.CRC32_Update
                 (CRC, Ada.Streams.Stream_Element (At_Off (I)));
            end loop;
            if Natural (CryptoLib.Checksums.CRC32_Value (CRC) mod 65_536)
              /= Expected
            then
               Metadata.Valid := False;
               Status := Invalid_Checksum;
               return;
            end if;
         end;
         Metadata.Header_CRC := True;
         Pos := Pos + 2;
      end if;

      Metadata.Header_Len := Pos;
      Status := Ok;
   end Read_GZip_Header;

   function Stored_Raw_Deflate_Size
     (Uncompressed_Size : Interfaces.Unsigned_64;
      Compressed_Size   : out Interfaces.Unsigned_64) return Boolean
   is
      Block_Size : constant Interfaces.Unsigned_64 :=
        Interfaces.Unsigned_64 (Max_Compress_Block_Size);
      Blocks     : Interfaces.Unsigned_64;
      Overhead   : Interfaces.Unsigned_64;
   begin
      if Uncompressed_Size = 0 then
         Compressed_Size := 5;
         return True;
      end if;

      Blocks := Uncompressed_Size / Block_Size;
      if Uncompressed_Size mod Block_Size /= 0 then
         if Blocks = Interfaces.Unsigned_64'Last then
            return False;
         end if;
         Blocks := Blocks + 1;
      end if;

      if Blocks > Interfaces.Unsigned_64'Last / 5 then
         return False;
      end if;
      Overhead := Blocks * 5;

      if Uncompressed_Size > Interfaces.Unsigned_64'Last - Overhead then
         return False;
      end if;

      Compressed_Size := Uncompressed_Size + Overhead;
      return True;
   end Stored_Raw_Deflate_Size;

   function Has_Metadata (Metadata : GZip_Metadata) return Boolean
     with SPARK_Mode => On
   is
   begin
      return
        Metadata.Has_Name
        or else Metadata.Has_Comment
        or else Metadata.Has_MTime
        or else Metadata.Has_OS
        or else Metadata.Has_XFL
        or else Metadata.Has_Extra
        or else Metadata.Header_CRC;
   end Has_Metadata;

   function Input_Bits
     (Filter : in out Filter_Type) return Bit_Source_Addresses.Object_Pointer
   is
   begin
      if Filter.Input_Bits = System.Null_Address then
         declare
            Source : constant Bit_Source_Addresses.Object_Pointer :=
              new Zlib.Stream_Bits.Bit_Source;
         begin
            Filter.Input_Bits := Bit_Source_Addresses.To_Address (Source);
         end;
      end if;

      return Bit_Source_Addresses.To_Pointer (Filter.Input_Bits);
   end Input_Bits;

   function Output_Window
     (Filter : in out Filter_Type) return Window_Addresses.Object_Pointer is
   begin
      if Filter.Output = System.Null_Address then
         declare
            W : constant Window_Addresses.Object_Pointer :=
              new Zlib.Sliding_Window.Window;
         begin
            Filter.Output := Window_Addresses.To_Address (W);
         end;
      end if;

      return Window_Addresses.To_Pointer (Filter.Output);
   end Output_Window;

   function Decoder_State
     (Filter : in out Filter_Type) return Decoder_Addresses.Object_Pointer is
   begin
      if Filter.Decoder = System.Null_Address then
         declare
            D : constant Decoder_Addresses.Object_Pointer :=
              new Zlib.Stream_Inflate.Decoder;
         begin
            Filter.Decoder := Decoder_Addresses.To_Address (D);
         end;
      end if;

      return Decoder_Addresses.To_Pointer (Filter.Decoder);
   end Decoder_State;

   function Before_First
     (Data : Ada.Streams.Stream_Element_Array)
      return Ada.Streams.Stream_Element_Offset
     with SPARK_Mode => On
   is
   begin
      if Data'Length = 0 then
         return Data'First;
      elsif Data'First = Ada.Streams.Stream_Element_Offset'First then
         return Data'First;
      else
         return Data'First - 1;
      end if;
   end Before_First;

   function Mode_For_Level (Level : Compression_Level) return Compression_Mode
     with SPARK_Mode => On
   is
   begin
      if Level = 0 then
         return Stored;
      elsif Level = 1 then
         return Fixed;
      else
         return Auto;
      end if;
   end Mode_For_Level;

   procedure Require_Compression_Usable (Filter : Compression_Filter_Type) is
   begin
      case Filter.State is
         when Compression_Open | Compression_Ended =>
            null;

         when Compression_Failed                   =>
            raise Zlib_Error;

         when Compression_Closed                   =>
            raise Status_Error;
      end case;
   end Require_Compression_Usable;

   package body Scratch_Storage with SPARK_Mode => Off is
      procedure Free is new Ada.Unchecked_Deallocation (Compression_Scratch, Scratch_Access);

      function Data (Owner : Scratch_Owner) return Scratch_Access is (Owner.Buffer);

      procedure Ensure_Allocated (Owner : in out Scratch_Owner; History : Boolean := False) is
      begin
         if Owner.Buffer = null then
            Owner.Buffer := new Compression_Scratch (if History then 1 else History_Size + 1);
         elsif History and then Owner.Buffer.First > 1 then
            --  Dictionary installation is only legal before any input or output.
            declare
               Old : Scratch_Access := Owner.Buffer;
            begin
               Owner.Buffer := new Compression_Scratch (1);
               Free (Old);
            end;
         end if;
      end Ensure_Allocated;

      procedure Release (Owner : in out Scratch_Owner) is
      begin
         Free (Owner.Buffer);
      end Release;

      overriding procedure Finalize (Owner : in out Scratch_Owner) is
      begin
         Release (Owner);
      end Finalize;
   end Scratch_Storage;

   procedure Reset_Compression_State (Filter : in out Compression_Filter_Type)
   is
   begin
      if Filter.Header = Zlib.GZip then
         Filter.Stored_Next := Need_GZip_ID1;
      elsif Filter.Header = Zlib.Raw_Deflate then
         Filter.Stored_Next := Collecting_Block;
      else
         Filter.Stored_Next := Need_Zlib_Header_0;
      end if;
      Filter.History_Count := 0;
      Filter.Block_Count := 0;
      Filter.Data_Index := 0;
      Filter.Current_Final := False;
      Filter.Finish_Requested := False;
      Filter.Flush_Marker_Pending := False;
      Filter.Adler_A := 1;
      Filter.Adler_B := 0;
      --  Dictionary_Set and Dictionary_ID are session configuration, not
      --  block/trailer state, and are intentionally preserved across reset.
      Filter.CRC := 16#FFFF_FFFF#;
      Filter.ISIZE := 0;
      Filter.GZip_Header_CRC := 16#FFFF_FFFF#;
      Filter.Metadata_Index := 1;
      Filter.Bit_Byte := 0;
      Filter.Bit_Index := 0;
      Filter.Pending_Bit_Byte := 0;
      Filter.Pending_Bit_Valid := False;
      Filter.Symbol_Code := 0;
      Filter.Symbol_Bits_Left := 0;
      Filter.Dynamic_Bit_Count := 0;
      Filter.Dynamic_Bit_Index := 0;
   end Reset_Compression_State;

   procedure Deflate_Init
     (Filter : in out Compression_Filter_Type;
      Header : Header_Type := Zlib_Header;
      Mode   : Compression_Mode := Auto) is
   begin
      Deflate_Init
        (Filter   => Filter,
         Header   => Header,
         Mode     => Mode,
         Metadata => No_GZip_Metadata);
   end Deflate_Init;

   procedure Deflate_Init
     (Filter : in out Compression_Filter_Type;
      Header : Header_Type := Zlib_Header;
      Level  : Compression_Level) is
   begin
      Deflate_Init
        (Filter => Filter, Header => Header, Mode => Mode_For_Level (Level));
      Filter.Level := Level;
   end Deflate_Init;

   procedure Deflate_Init
     (Filter   : in out Compression_Filter_Type;
      Header   : Header_Type := Zlib_Header;
      Level    : Compression_Level;
      Metadata : GZip_Metadata) is
   begin
      Deflate_Init
        (Filter   => Filter,
         Header   => Header,
         Mode     => Mode_For_Level (Level),
         Metadata => Metadata);
      Filter.Level := Level;
   end Deflate_Init;

   procedure Deflate_Init
     (Filter   : in out Compression_Filter_Type;
      Header   : Header_Type := Zlib_Header;
      Mode     : Compression_Mode := Auto;
      Metadata : GZip_Metadata)
   is
      Effective_Header : constant Header_Type :=
        (if Header = Default then Zlib_Header else Header);
   begin
      if Has_Metadata (Metadata) and then Effective_Header /= Zlib.GZip then
         Filter.State := Compression_Failed;
         raise Status_Error;
      end if;

      if not Metadata.Valid then
         Filter.State := Compression_Failed;
         raise Status_Error;
      end if;

      Filter.Scratch.Ensure_Allocated;
      Filter.State := Compression_Open;
      Filter.Header := Header;
      Filter.Mode := Mode;
      Filter.Level := Default_Level;
      Filter.Metadata := Metadata;
      Filter.Dictionary_Set := False;
      Filter.Dictionary_ID := 0;
      Reset_Compression_State (Filter);
   end Deflate_Init;

   procedure Deflate_Set_Dictionary
     (Filter : in out Compression_Filter_Type; Dictionary : Byte_Array)
   is
      Effective_Header : constant Header_Type :=
        (if Filter.Header = Default then Zlib_Header else Filter.Header);
   begin
      if Filter.State /= Compression_Open then
         raise Status_Error;
      end if;

      if Effective_Header /= Zlib_Header
        or else Filter.Stored_Next /= Need_Zlib_Header_0
        or else Filter.Block_Count /= 0
      then
         Filter.State := Compression_Failed;
         raise Status_Error;
      end if;

      Filter.Scratch.Ensure_Allocated (History => True);
      Filter.History_Count := Natural'Min (History_Size, Dictionary'Length);
      if Filter.History_Count > 0 then
         Filter.Scratch.Data.Block (History_Size - Filter.History_Count + 1 .. History_Size) :=
           Dictionary (Dictionary'Last - Filter.History_Count + 1 .. Dictionary'Last);
      end if;
      Filter.Dictionary_ID := Compute_Adler32 (Dictionary);
      Filter.Dictionary_Set := True;
   end Deflate_Set_Dictionary;

   function Is_Open (Filter : Compression_Filter_Type) return Boolean
     with SPARK_Mode => On
   is
   begin
      return
        Filter.State = Compression_Open
        or else Filter.State = Compression_Failed
        or else Filter.State = Compression_Ended;
   end Is_Open;

   function Compression_Mode_Supported
     (Filter : Compression_Filter_Type) return Boolean
     with SPARK_Mode => On
   is
   begin
      if Filter.Header = Raw_Deflate then
         return
           Filter.Mode = Stored
           or else Filter.Mode = Fixed
           or else Filter.Mode = Dynamic
           or else Filter.Mode = Auto;
      else
         return
           (Filter.Header = Default
            or else Filter.Header = Zlib_Header
            or else Filter.Header = Zlib.GZip)
           and then
             (Filter.Mode = Stored
              or else Filter.Mode = Fixed
              or else Filter.Mode = Dynamic
              or else Filter.Mode = Auto);
      end if;
   end Compression_Mode_Supported;

   procedure Mark_Compression_Failed (Filter : in out Compression_Filter_Type)
     with SPARK_Mode => On
   is
   begin
      Filter.State := Compression_Failed;
   end Mark_Compression_Failed;

   procedure Require_Supported_Compression
     (Filter : in out Compression_Filter_Type) is
   begin
      if not Compression_Mode_Supported (Filter) then
         Mark_Compression_Failed (Filter);
         raise Zlib_Error;
      end if;
   end Require_Supported_Compression;

   procedure Update_Compression_Checksum
     (Filter : in out Compression_Filter_Type; B : Ada.Streams.Stream_Element)
   is
      Mod_Adler : constant Interfaces.Unsigned_32 := 65_521;
   begin
      if Filter.Header = Zlib.GZip then
         CryptoLib.Checksums.CRC32_Update_Raw (Filter.CRC, B);
         Filter.ISIZE := Filter.ISIZE + 1;
      elsif Filter.Header = Zlib.Raw_Deflate then
         null;
      else
         Filter.Adler_A :=
           (Filter.Adler_A + Interfaces.Unsigned_32 (B)) mod Mod_Adler;
         Filter.Adler_B := (Filter.Adler_B + Filter.Adler_A) mod Mod_Adler;
      end if;
   end Update_Compression_Checksum;

   function Compression_CRC32
     (Filter : Compression_Filter_Type) return Interfaces.Unsigned_32
     with SPARK_Mode => On
   is
   begin
      return Filter.CRC xor 16#FFFF_FFFF#;
   end Compression_CRC32;

   function Compression_Adler
     (Filter : Compression_Filter_Type) return Interfaces.Unsigned_32
     with SPARK_Mode => On
   is
   begin
      return Interfaces.Shift_Left (Filter.Adler_B, 16) or Filter.Adler_A;
   end Compression_Adler;

   procedure Put_Compressed_Byte
     (Out_Data : in out Ada.Streams.Stream_Element_Array;
      Out_Last : in out Ada.Streams.Stream_Element_Offset;
      B        : Ada.Streams.Stream_Element) is
   begin
      if Out_Data'Length = 0 then
         return;
      end if;

      if Out_Last = Before_First (Out_Data) then
         Out_Last := Out_Data'First;
      else
         Out_Last := Out_Last + 1;
      end if;

      Out_Data (Out_Last) := B;
   end Put_Compressed_Byte;

   function Compression_Output_Full
     (Out_Data : Ada.Streams.Stream_Element_Array;
      Out_Last : Ada.Streams.Stream_Element_Offset) return Boolean
     with SPARK_Mode => On
   is
   begin
      return Out_Data'Length > 0 and then Out_Last = Out_Data'Last;
   end Compression_Output_Full;

   function Effective_Compression_Mode
     (Filter : Compression_Filter_Type) return Compression_Mode
     with SPARK_Mode => On
   is
   begin
      if Filter.Mode = Auto then
         --  Streaming Auto collects a block first; Start_Auto_Block_Emission
         --  then chooses Stored, Fixed, or Dynamic by deterministic size
         --  scoring before any byte of that block is emitted.
         return Dynamic;
      else
         return Filter.Mode;
      end if;
   end Effective_Compression_Mode;

   function Using_Fixed_Compression
     (Filter : Compression_Filter_Type) return Boolean
     with SPARK_Mode => On
   is
   begin
      return Effective_Compression_Mode (Filter) = Fixed;
   end Using_Fixed_Compression;

   function Using_Dynamic_Compression
     (Filter : Compression_Filter_Type) return Boolean
     with SPARK_Mode => On
   is
   begin
      return Effective_Compression_Mode (Filter) = Dynamic;
   end Using_Dynamic_Compression;

   procedure Start_Stored_Block_Emission
     (Filter : in out Compression_Filter_Type; Final : Boolean) is
   begin
      Filter.Current_Final := Final;
      Filter.Data_Index := 0;
      Filter.Stored_Next := Emit_Block_Header;
   end Start_Stored_Block_Emission;

   procedure Start_Empty_Stored_Flush_Marker
     (Filter : in out Compression_Filter_Type) is
   begin
      Filter.Current_Final := False;
      Filter.Flush_Marker_Pending := False;
      Filter.Block_Count := 0;
      Filter.Data_Index := 0;
      Filter.Symbol_Code := 0;
      Filter.Symbol_Bits_Left := 0;
      Filter.Stored_Next := Emit_Flush_Block_Header;
   end Start_Empty_Stored_Flush_Marker;

   procedure Build_Fixed_Pending_Bits
     (Filter : in out Compression_Filter_Type; Final : Boolean);

   procedure Start_Fixed_Block_Emission
     (Filter : in out Compression_Filter_Type; Final : Boolean) is
   begin
      Filter.Current_Final := Final;
      Filter.Data_Index := 0;
      Filter.Symbol_Code := 0;
      Filter.Symbol_Bits_Left := 0;
      Build_Fixed_Pending_Bits (Filter, Final);
      Filter.Stored_Next := Dynamic_Emit_Pending_Bits;
   exception
      when Zlib_Error =>
         Mark_Compression_Failed (Filter);
         raise;
   end Start_Fixed_Block_Emission;

   procedure Append_Dynamic_Bit
     (Filter : in out Compression_Filter_Type; Bit : Natural) is
   begin
      if Filter.Dynamic_Bit_Count >= Max_Dynamic_Pending_Bits then
         raise Zlib_Error;
      end if;

      Filter.Scratch.Data.Dynamic_Bits (Filter.Dynamic_Bit_Count) := (Bit mod 2) = 1;
      Filter.Dynamic_Bit_Count := Filter.Dynamic_Bit_Count + 1;
   end Append_Dynamic_Bit;

   procedure Append_Dynamic_Bits
     (Filter : in out Compression_Filter_Type;
      Value  : Natural;
      Count  : Natural)
   is
      Work : Natural := Value;
   begin
      for I in 1 .. Count loop
         Append_Dynamic_Bit (Filter, Work mod 2);
         Work := Work / 2;
      end loop;
   end Append_Dynamic_Bits;

   function Reverse_Bits (Value : Natural; Count : Natural) return Natural
     with SPARK_Mode => On
   is
      Work   : Natural := Value;
      Result : Natural := 0;
   begin
      for I in 1 .. Count loop
         Result := Result * 2 + (Work mod 2);
         Work := Work / 2;
      end loop;

      return Result;
   end Reverse_Bits;

   procedure Build_Canonical
     (Lengths : Zlib.Huffman_Builder.Length_Array;
      Codes   : out Zlib.Huffman_Builder.Frequency_Array)
   is
      Bl_Count  : array (Natural range 0 .. 15) of Natural := [others => 0];
      Next_Code : array (Natural range 0 .. 15) of Natural := [others => 0];
      Code      : Natural := 0;
   begin
      Codes := [others => 0];

      for Symbol in Lengths'Range loop
         if Lengths (Symbol) /= 0 then
            Bl_Count (Lengths (Symbol)) := Bl_Count (Lengths (Symbol)) + 1;
         end if;
      end loop;

      for Bits in 1 .. 15 loop
         Code := (Code + Bl_Count (Bits - 1)) * 2;
         Next_Code (Bits) := Code;
      end loop;

      for Symbol in Lengths'Range loop
         if Lengths (Symbol) /= 0 then
            Codes (Symbol) :=
              Reverse_Bits (Next_Code (Lengths (Symbol)), Lengths (Symbol));
            Next_Code (Lengths (Symbol)) := Next_Code (Lengths (Symbol)) + 1;
         end if;
      end loop;
   end Build_Canonical;

   procedure Append_Dynamic_Code
     (Filter  : in out Compression_Filter_Type;
      Codes   : Zlib.Huffman_Builder.Frequency_Array;
      Lengths : Zlib.Huffman_Builder.Length_Array;
      Symbol  : Natural) is
   begin
      pragma
        Assert
          (Lengths (Symbol) /= 0,
           "attempt to write absent dynamic Huffman symbol");
      Append_Dynamic_Bits (Filter, Codes (Symbol), Lengths (Symbol));
   end Append_Dynamic_Code;

   function Length_Symbol_For (Length : Natural) return Natural
     with SPARK_Mode => On
   is
   begin
      if Length = Zlib.LZ77_Matcher.Max_Match_Length then
         return 285;
      end if;

      for Symbol in Zlib.Deflate_Tables.Length_Symbol loop
         if Length >= Zlib.Deflate_Tables.Length_Base (Symbol)
           and then
             Length
             < Zlib.Deflate_Tables.Length_Base (Symbol)
               + 2 ** Zlib.Deflate_Tables.Length_Extra (Symbol)
         then
            return Symbol;
         end if;
      end loop;

      return 285;
   end Length_Symbol_For;

   function Distance_Symbol_For (Distance : Natural) return Natural
     with SPARK_Mode => On
   is
   begin
      for Symbol in Zlib.Deflate_Tables.Distance_Symbol loop
         if Distance >= Zlib.Deflate_Tables.Distance_Base (Symbol)
           and then
             Distance
             < Zlib.Deflate_Tables.Distance_Base (Symbol)
               + 2 ** Zlib.Deflate_Tables.Distance_Extra (Symbol)
         then
            return Symbol;
         end if;
      end loop;

      return 29;
   end Distance_Symbol_For;

   procedure Append_Fixed_Code
     (Filter : in out Compression_Filter_Type; Symbol : Natural)
   is
      Code   : Natural;
      Length : Natural;
   begin
      Zlib.Fixed_Compress.Fixed_Code (Symbol, Code, Length);
      Append_Dynamic_Bits (Filter, Code, Length);
   end Append_Fixed_Code;

   procedure Append_Fixed_Distance_Code
     (Filter : in out Compression_Filter_Type; Symbol : Natural)
   is
      Code : constant Natural := Reverse_Bits (Symbol, 5);
   begin
      Append_Dynamic_Bits (Filter, Code, 5);
   end Append_Fixed_Distance_Code;

   procedure Append_Fixed_Token
     (Filter : in out Compression_Filter_Type; T : Zlib.LZ77_Matcher.Token) is
   begin
      case T.Kind is
         when Zlib.LZ77_Matcher.Literal =>
            Append_Fixed_Code (Filter, Natural (T.Value));

         when Zlib.LZ77_Matcher.Match   =>
            declare
               L_Sym : constant Natural := Length_Symbol_For (T.Length);
               D_Sym : constant Natural := Distance_Symbol_For (T.Distance);
            begin
               Append_Fixed_Code (Filter, L_Sym);
               Append_Dynamic_Bits
                 (Filter,
                  T.Length - Zlib.Deflate_Tables.Length_Base (L_Sym),
                  Zlib.Deflate_Tables.Length_Extra (L_Sym));
               Append_Fixed_Distance_Code (Filter, D_Sym);
               Append_Dynamic_Bits
                 (Filter,
                  T.Distance - Zlib.Deflate_Tables.Distance_Base (D_Sym),
                  Zlib.Deflate_Tables.Distance_Extra (D_Sym));
            end;
      end case;
   end Append_Fixed_Token;

   procedure Build_Fixed_Pending_Bits
     (Filter : in out Compression_Filter_Type; Final : Boolean) is
   begin
      Filter.Scratch.Data.Dynamic_Bits := [others => False];
      Filter.Dynamic_Bit_Count := 0;
      Filter.Dynamic_Bit_Index := 0;

      --  BFINAL followed by BTYPE=01, emitted LSB-first.
      Append_Dynamic_Bits (Filter, (if Final then 2#011# else 2#010#), 3);

      declare
         Block_Data : Byte_Array renames Filter.Scratch.Data.Block
           (History_Size - Filter.History_Count + 1 .. History_Size + Filter.Block_Count);
         Fixed : constant Zlib.LZ77_Matcher.Token_Buffer :=
           Zlib.LZ77_Matcher.Collect
             (Block_Data, Zlib.LZ77_Matcher.Chain_Limit_For_Level (1), Prefix => Filter.History_Count);
      begin
         for T of Fixed.Data (Fixed.Data'First .. Fixed.Data'First + Fixed.Count - 1) loop
            Append_Fixed_Token (Filter, T);
         end loop;
      end;

      Append_Fixed_Code (Filter, 256);
   end Build_Fixed_Pending_Bits;

   --  Tokens are the block's tokens, Block_Chooser.Dynamic_Tokens of its bytes at Filter.Level: computed once by
   --  the caller and used for both the code construction and the emission.
   procedure Build_Dynamic_Pending_Bits
     (Filter : in out Compression_Filter_Type;
      Final  : Boolean;
      Tokens : Zlib.LZ77_Matcher.Token_Array)
   is
      Code_Length_Order : constant array (Natural range 0 .. 18) of Natural :=
        [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];

      subtype Litlen_Symbol is Natural range 0 .. 285;
      subtype Distance_Symbol is Natural range 0 .. 29;
      subtype Code_Length_Symbol is Natural range 0 .. 18;

      Lit_Freq  : Zlib.Huffman_Builder.Frequency_Array (Litlen_Symbol) :=
        [others => 0];
      Dist_Freq : Zlib.Huffman_Builder.Frequency_Array (Distance_Symbol) :=
        [others => 0];
      CL_Freq   : Zlib.Huffman_Builder.Frequency_Array (Code_Length_Symbol) :=
        [others => 0];

      Lit_Len  : Zlib.Huffman_Builder.Length_Array (Litlen_Symbol) :=
        [others => 0];
      Dist_Len : Zlib.Huffman_Builder.Length_Array (Distance_Symbol) :=
        [others => 0];
      CL_Len   : Zlib.Huffman_Builder.Length_Array (Code_Length_Symbol) :=
        [others => 0];

      Lit_Code  : Zlib.Huffman_Builder.Frequency_Array (Litlen_Symbol) :=
        [others => 0];
      Dist_Code : Zlib.Huffman_Builder.Frequency_Array (Distance_Symbol) :=
        [others => 0];
      CL_Code   : Zlib.Huffman_Builder.Frequency_Array (Code_Length_Symbol) :=
        [others => 0];

      LL_Last : Natural := 256;
      D_Last  : Natural := 0;
      CL_Last : Natural := 3;
   begin
      Filter.Scratch.Data.Dynamic_Bits := [others => False];
      Filter.Dynamic_Bit_Count := 0;
      Filter.Dynamic_Bit_Index := 0;

      declare
         Has_Distance : Boolean := False;
      begin
         for T of Tokens loop
            case T.Kind is
               when Zlib.LZ77_Matcher.Literal =>
                  Lit_Freq (Natural (T.Value)) :=
                    Lit_Freq (Natural (T.Value)) + 1;

               when Zlib.LZ77_Matcher.Match   =>
                  Lit_Freq (Length_Symbol_For (T.Length)) :=
                    Lit_Freq (Length_Symbol_For (T.Length)) + 1;
                  Dist_Freq (Distance_Symbol_For (T.Distance)) :=
                    Dist_Freq (Distance_Symbol_For (T.Distance)) + 1;
                  Has_Distance := True;
            end case;
         end loop;

         if not Has_Distance then
            Dist_Freq (0) := 1;
         end if;
      end;
      Lit_Freq (256) := Lit_Freq (256) + 1;

      Zlib.Huffman_Builder.Build_Lengths (Lit_Freq, Lit_Len, 256);
      Zlib.Huffman_Builder.Build_Lengths (Dist_Freq, Dist_Len, 0);

      for Symbol in Lit_Len'Range loop
         if Lit_Len (Symbol) /= 0 then
            LL_Last := Symbol;
         end if;
      end loop;
      LL_Last := Natural'Max (LL_Last, 256);

      for Symbol in Dist_Len'Range loop
         if Dist_Len (Symbol) /= 0 then
            D_Last := Symbol;
         end if;
      end loop;

      for Symbol in 0 .. LL_Last loop
         CL_Freq (Lit_Len (Symbol)) := CL_Freq (Lit_Len (Symbol)) + 1;
      end loop;
      for Symbol in 0 .. D_Last loop
         CL_Freq (Dist_Len (Symbol)) := CL_Freq (Dist_Len (Symbol)) + 1;
      end loop;

      Zlib.Huffman_Builder.Build_Lengths
        (CL_Freq, CL_Len, 0, Zlib.Huffman_Builder.Max_Code_Length_Code_Length);

      for Order_Index in Code_Length_Order'Range loop
         if CL_Len (Code_Length_Order (Order_Index)) /= 0 then
            CL_Last := Order_Index;
         end if;
      end loop;
      CL_Last := Natural'Max (CL_Last, 3);

      Build_Canonical (Lit_Len, Lit_Code);
      Build_Canonical (Dist_Len, Dist_Code);
      Build_Canonical (CL_Len, CL_Code);

      Append_Dynamic_Bits (Filter, (if Final then 1 else 0), 1);
      Append_Dynamic_Bits (Filter, 2, 2);
      Append_Dynamic_Bits (Filter, LL_Last - 256, 5);
      Append_Dynamic_Bits (Filter, D_Last, 5);
      Append_Dynamic_Bits (Filter, CL_Last - 3, 4);

      for Order_Index in 0 .. CL_Last loop
         Append_Dynamic_Bits
           (Filter, CL_Len (Code_Length_Order (Order_Index)), 3);
      end loop;

      for Symbol in 0 .. LL_Last loop
         Append_Dynamic_Code (Filter, CL_Code, CL_Len, Lit_Len (Symbol));
      end loop;
      for Symbol in 0 .. D_Last loop
         Append_Dynamic_Code (Filter, CL_Code, CL_Len, Dist_Len (Symbol));
      end loop;

      begin
         for T of Tokens loop
            case T.Kind is
               when Zlib.LZ77_Matcher.Literal =>
                  Append_Dynamic_Code
                    (Filter, Lit_Code, Lit_Len, Natural (T.Value));

               when Zlib.LZ77_Matcher.Match   =>
                  declare
                     L_Sym : constant Natural := Length_Symbol_For (T.Length);
                     D_Sym : constant Natural :=
                       Distance_Symbol_For (T.Distance);
                  begin
                     Append_Dynamic_Code (Filter, Lit_Code, Lit_Len, L_Sym);
                     Append_Dynamic_Bits
                       (Filter,
                        T.Length - Zlib.Deflate_Tables.Length_Base (L_Sym),
                        Zlib.Deflate_Tables.Length_Extra (L_Sym));
                     Append_Dynamic_Code (Filter, Dist_Code, Dist_Len, D_Sym);
                     Append_Dynamic_Bits
                       (Filter,
                        T.Distance - Zlib.Deflate_Tables.Distance_Base (D_Sym),
                        Zlib.Deflate_Tables.Distance_Extra (D_Sym));
                  end;
            end case;
         end loop;
      end;
      Append_Dynamic_Code (Filter, Lit_Code, Lit_Len, 256);
   end Build_Dynamic_Pending_Bits;

   procedure Start_Dynamic_Block_Emission
     (Filter : in out Compression_Filter_Type; Final : Boolean) is
   begin
      Filter.Current_Final := Final;
      Filter.Data_Index := 0;
      Filter.Symbol_Code := 0;
      Filter.Symbol_Bits_Left := 0;
      declare
         Parsed : constant Zlib.LZ77_Matcher.Token_Buffer :=
           Zlib.Block_Chooser.Collect_Dynamic
             (Filter.Scratch.Data.Block
                (History_Size - Filter.History_Count + 1 .. History_Size + Filter.Block_Count),
              Filter.Level, Filter.History_Count);
      begin
         Build_Dynamic_Pending_Bits
           (Filter, Final, Parsed.Data (Parsed.Data'First .. Parsed.Data'First + Parsed.Count - 1));
      end;
      Filter.Stored_Next := Dynamic_Emit_Pending_Bits;
   exception
      when Zlib_Error =>
         Mark_Compression_Failed (Filter);
         raise;
   end Start_Dynamic_Block_Emission;

   function Try_Start_Dynamic_Block_Emission
     (Filter : in out Compression_Filter_Type;
      Final  : Boolean;
      Tokens : Zlib.LZ77_Matcher.Token_Array) return Boolean
   is
   begin
      Filter.Current_Final := Final;
      Filter.Data_Index := 0;
      Filter.Symbol_Code := 0;
      Filter.Symbol_Bits_Left := 0;
      Build_Dynamic_Pending_Bits (Filter, Final, Tokens);
      Filter.Stored_Next := Dynamic_Emit_Pending_Bits;
      return True;
   exception
      when Zlib_Error =>
         --  Auto fallback is only legal before block emission begins.  Dynamic
         --  block construction happens entirely in this pending-bit buffer, so
         --  no compressed byte from the current block has been exposed yet.
         Filter.Scratch.Data.Dynamic_Bits := [others => False];
         Filter.Dynamic_Bit_Count := 0;
         Filter.Dynamic_Bit_Index := 0;
         Filter.Data_Index := 0;
         Filter.Symbol_Code := 0;
         Filter.Symbol_Bits_Left := 0;
         return False;
   end Try_Start_Dynamic_Block_Emission;

   function Try_Start_Fixed_Block_Emission
     (Filter : in out Compression_Filter_Type; Final : Boolean) return Boolean
   is
   begin
      Filter.Current_Final := Final;
      Filter.Data_Index := 0;
      Filter.Symbol_Code := 0;
      Filter.Symbol_Bits_Left := 0;
      Build_Fixed_Pending_Bits (Filter, Final);
      Filter.Stored_Next := Dynamic_Emit_Pending_Bits;
      return True;
   exception
      when Zlib_Error =>
         --  Fixed block construction also happens entirely before emission,
         --  so Auto may still fall back to Stored without exposing bytes from
         --  the failed block attempt.
         Filter.Scratch.Data.Dynamic_Bits := [others => False];
         Filter.Dynamic_Bit_Count := 0;
         Filter.Dynamic_Bit_Index := 0;
         Filter.Data_Index := 0;
         Filter.Symbol_Code := 0;
         Filter.Symbol_Bits_Left := 0;
         return False;
   end Try_Start_Fixed_Block_Emission;

   procedure Start_Auto_Block_Emission
     (Filter : in out Compression_Filter_Type; Final : Boolean)
   is
      Block_Data : Byte_Array renames Filter.Scratch.Data.Block
           (History_Size - Filter.History_Count + 1 .. History_Size + Filter.Block_Count);
      Stored_Allowed : constant Boolean :=
        Filter.Bit_Index = 0 and then not Filter.Pending_Bit_Valid;

      Parsed : constant Zlib.LZ77_Matcher.Token_Buffer :=
        Zlib.Block_Chooser.Collect_Dynamic
          (Block_Data (Block_Data'First .. History_Size + (if Filter.Level >= 2 then Filter.Block_Count else 0)),
           Filter.Level, Filter.History_Count);
      Tokens : Zlib.LZ77_Matcher.Token_Array renames
        Parsed.Data (Parsed.Data'First .. Parsed.Data'First + Parsed.Count - 1);

      Choice : constant Zlib.Block_Chooser.Candidate_Score :=
        Zlib.Block_Chooser.Choose
          (Input              => Block_Data,
           Dynamic_Tokens     => Tokens,
           Allow_Dynamic      => Filter.Level >= 2,
           Allow_Stored       => Stored_Allowed,
           Starting_Bit_Index => Filter.Bit_Index,
           Prefix             => Filter.History_Count);
   begin
      --  Stored blocks require byte alignment before LEN/NLEN. The existing
      --  stored emitter is byte-oriented, so a non-aligned stream position
      --  removes Stored from the Auto candidate set instead of falling back to
      --  a fixed-first order. This preserves both stream validity and the
      --  scored choice between Fixed and Dynamic.
      if Choice.Kind = Zlib.Block_Chooser.Stored_Block then
         if Stored_Allowed then
            Start_Stored_Block_Emission (Filter, Final);
            return;
         end if;

         if Try_Start_Fixed_Block_Emission (Filter, Final) then
            return;
         end if;

         if Filter.Level >= 2
           and then Try_Start_Dynamic_Block_Emission (Filter, Final, Tokens)
         then
            return;
         end if;
      end if;

      if Choice.Kind = Zlib.Block_Chooser.Fixed_Block then
         if Try_Start_Fixed_Block_Emission (Filter, Final) then
            return;
         end if;

         if Filter.Level >= 2
           and then Try_Start_Dynamic_Block_Emission (Filter, Final, Tokens)
         then
            return;
         end if;
      elsif Choice.Kind = Zlib.Block_Chooser.Dynamic_Block then
         if Try_Start_Dynamic_Block_Emission (Filter, Final, Tokens) then
            return;
         end if;

         if Try_Start_Fixed_Block_Emission (Filter, Final) then
            return;
         end if;
      end if;

      --  Fallback remains before emission of the current block.
      if Stored_Allowed then
         Start_Stored_Block_Emission (Filter, Final);
      elsif Try_Start_Fixed_Block_Emission (Filter, Final) then
         return;
      else
         Mark_Compression_Failed (Filter);
         raise Zlib_Error;
      end if;
   end Start_Auto_Block_Emission;

   procedure Start_Compression_Block_Emission
     (Filter : in out Compression_Filter_Type; Final : Boolean) is
   begin
      if Filter.Mode = Auto then
         Start_Auto_Block_Emission (Filter, Final);
      elsif Using_Dynamic_Compression (Filter) then
         Start_Dynamic_Block_Emission (Filter, Final);
      elsif Using_Fixed_Compression (Filter) then
         Start_Fixed_Block_Emission (Filter, Final);
      else
         Start_Stored_Block_Emission (Filter, Final);
      end if;
      --  All tokens are now selected. Retain the newest history for the next
      --  block without modifying the current payload needed by stored output.
      if Filter.Dictionary_Set and then not Final then
         declare
            Block : Byte_Array renames Filter.Scratch.Data.Block;
            Last  : constant Natural := History_Size + Filter.Block_Count;
         begin
            Filter.History_Count := Natural'Min (History_Size, Filter.History_Count + Filter.Block_Count);
            for I in 1 .. Filter.History_Count loop
               Block (History_Size - Filter.History_Count + I) := Block (Last - Filter.History_Count + I);
            end loop;
         end;
      end if;
   end Start_Compression_Block_Emission;

   function Drain_Pending_Bit_Byte
     (Filter   : in out Compression_Filter_Type;
      Out_Data : in out Ada.Streams.Stream_Element_Array;
      Out_Last : in out Ada.Streams.Stream_Element_Offset) return Boolean is
   begin
      if Filter.Pending_Bit_Valid then
         if Compression_Output_Full (Out_Data, Out_Last) then
            return False;
         end if;

         Put_Compressed_Byte (Out_Data, Out_Last, Filter.Pending_Bit_Byte);
         Filter.Pending_Bit_Byte := 0;
         Filter.Pending_Bit_Valid := False;
      end if;

      return True;
   end Drain_Pending_Bit_Byte;

   function Write_Fixed_Bit
     (Filter   : in out Compression_Filter_Type;
      Bit      : Natural;
      Out_Data : in out Ada.Streams.Stream_Element_Array;
      Out_Last : in out Ada.Streams.Stream_Element_Offset) return Boolean
   is
   begin
      if not Drain_Pending_Bit_Byte (Filter, Out_Data, Out_Last) then
         return False;
      end if;

      if Compression_Output_Full (Out_Data, Out_Last) then
         return False;
      end if;

      if Bit mod 2 = 1 then
         Filter.Bit_Byte :=
           Filter.Bit_Byte
           or Ada.Streams.Stream_Element (2 ** Filter.Bit_Index);
      end if;

      if Filter.Bit_Index = 7 then
         Filter.Pending_Bit_Byte := Filter.Bit_Byte;
         Filter.Pending_Bit_Valid := True;
         Filter.Bit_Byte := 0;
         Filter.Bit_Index := 0;
         declare
            Drained : constant Boolean :=
              Drain_Pending_Bit_Byte (Filter, Out_Data, Out_Last);
         begin
            pragma Unreferenced (Drained);
         end;
      else
         Filter.Bit_Index := Filter.Bit_Index + 1;
      end if;

      return True;
   end Write_Fixed_Bit;

   function Emit_Current_Fixed_Code
     (Filter   : in out Compression_Filter_Type;
      Out_Data : in out Ada.Streams.Stream_Element_Array;
      Out_Last : in out Ada.Streams.Stream_Element_Offset) return Boolean is
   begin
      while Filter.Symbol_Bits_Left > 0 loop
         if not Write_Fixed_Bit
                  (Filter, Filter.Symbol_Code mod 2, Out_Data, Out_Last)
         then
            return False;
         end if;

         Filter.Symbol_Code := Filter.Symbol_Code / 2;
         Filter.Symbol_Bits_Left := Filter.Symbol_Bits_Left - 1;
      end loop;

      return True;
   end Emit_Current_Fixed_Code;

   procedure Start_Fixed_Code
     (Filter : in out Compression_Filter_Type;
      Value  : Natural;
      Count  : Natural) is
   begin
      Filter.Symbol_Code := Value;
      Filter.Symbol_Bits_Left := Count;
   end Start_Fixed_Code;

   procedure Start_Fixed_Symbol
     (Filter : in out Compression_Filter_Type; Symbol : Natural)
   is
      Code   : Natural;
      Length : Natural;
   begin
      Zlib.Fixed_Compress.Fixed_Code (Symbol, Code, Length);
      Start_Fixed_Code (Filter, Code, Length);
   end Start_Fixed_Symbol;

   function Flush_Fixed_Final_Byte
     (Filter   : in out Compression_Filter_Type;
      Out_Data : in out Ada.Streams.Stream_Element_Array;
      Out_Last : in out Ada.Streams.Stream_Element_Offset) return Boolean is
   begin
      if not Drain_Pending_Bit_Byte (Filter, Out_Data, Out_Last) then
         return False;
      end if;

      if Filter.Bit_Index /= 0 then
         if Compression_Output_Full (Out_Data, Out_Last) then
            return False;
         end if;

         Filter.Pending_Bit_Byte := Filter.Bit_Byte;
         Filter.Pending_Bit_Valid := True;
         Filter.Bit_Byte := 0;
         Filter.Bit_Index := 0;
         return Drain_Pending_Bit_Byte (Filter, Out_Data, Out_Last);
      end if;

      return True;
   end Flush_Fixed_Final_Byte;

   function First_Collecting_State
     (Filter : Compression_Filter_Type) return Stored_Compress_State
     with SPARK_Mode => On
   is
   begin
      if Using_Dynamic_Compression (Filter) then
         return Dynamic_Collecting_Block;
      elsif Using_Fixed_Compression (Filter) then
         return Fixed_Collecting_Block;
      else
         return Collecting_Block;
      end if;
   end First_Collecting_State;

   function Is_Compression_Collecting
     (Filter : Compression_Filter_Type) return Boolean
     with SPARK_Mode => On
   is
   begin
      return
        Filter.Stored_Next = Collecting_Block
        or else Filter.Stored_Next = Fixed_Collecting_Block
        or else Filter.Stored_Next = Dynamic_Collecting_Block;
   end Is_Compression_Collecting;

   function Trailer_Start_State
     (Filter : Compression_Filter_Type) return Stored_Compress_State
     with SPARK_Mode => On
   is
   begin
      if Filter.Header = Zlib.GZip then
         return Emit_GZip_CRC_0;
      elsif Filter.Header = Zlib.Raw_Deflate then
         return Done;
      else
         return Emit_Adler_0;
      end if;
   end Trailer_Start_State;

   function GZip_FLG
     (Metadata : GZip_Metadata) return Ada.Streams.Stream_Element
     with SPARK_Mode => On
   is
      Result : Ada.Streams.Stream_Element := 0;
   begin
      if Metadata.Header_CRC then
         Result := Result or 16#02#;
      end if;
      if Metadata.Has_Extra then
         Result := Result or 16#04#;
      end if;
      if Metadata.Has_Name then
         Result := Result or 16#08#;
      end if;
      if Metadata.Has_Comment then
         Result := Result or 16#10#;
      end if;
      return Result;
   end GZip_FLG;

   procedure Put_GZip_Header_Byte
     (Filter   : in out Compression_Filter_Type;
      Out_Data : in out Ada.Streams.Stream_Element_Array;
      Out_Last : in out Ada.Streams.Stream_Element_Offset;
      B        : Ada.Streams.Stream_Element) is
   begin
      Put_Compressed_Byte (Out_Data, Out_Last, B);
      CryptoLib.Checksums.CRC32_Update_Raw (Filter.GZip_Header_CRC, B);
   end Put_GZip_Header_Byte;

   function GZip_Header_CRC16
     (Filter : Compression_Filter_Type) return Interfaces.Unsigned_32
     with SPARK_Mode => On
   is
   begin
      return (Filter.GZip_Header_CRC xor 16#FFFF_FFFF#) and 16#FFFF#;
   end GZip_Header_CRC16;

   procedure Emit_Compression_Output
     (Filter   : in out Compression_Filter_Type;
      Out_Data : in out Ada.Streams.Stream_Element_Array;
      Out_Last : in out Ada.Streams.Stream_Element_Offset)
   is
      Adler : Interfaces.Unsigned_32;
      Len   : Interfaces.Unsigned_32;
      NLen  : Interfaces.Unsigned_32;
   begin
      while Out_Data'Length > 0
        and then not Compression_Output_Full (Out_Data, Out_Last)
      loop
         case Filter.Stored_Next is
            when Need_Zlib_Header_0        =>
               Put_Compressed_Byte (Out_Data, Out_Last, 16#78#);
               Filter.Stored_Next := Need_Zlib_Header_1;

            when Need_Zlib_Header_1        =>
               if Filter.Dictionary_Set then
                  Put_Compressed_Byte (Out_Data, Out_Last, 16#20#);
                  Filter.Stored_Next := Need_Zlib_DICTID_0;
               else
                  Put_Compressed_Byte (Out_Data, Out_Last, 16#01#);
                  Filter.Stored_Next := First_Collecting_State (Filter);
               end if;

            when Need_Zlib_DICTID_0        =>
               Adler := Filter.Dictionary_ID;
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 24) and 16#FF#));
               Filter.Stored_Next := Need_Zlib_DICTID_1;

            when Need_Zlib_DICTID_1        =>
               Adler := Filter.Dictionary_ID;
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 16) and 16#FF#));
               Filter.Stored_Next := Need_Zlib_DICTID_2;

            when Need_Zlib_DICTID_2        =>
               Adler := Filter.Dictionary_ID;
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 8) and 16#FF#));
               Filter.Stored_Next := Need_Zlib_DICTID_3;

            when Need_Zlib_DICTID_3        =>
               Adler := Filter.Dictionary_ID;
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (Adler and 16#FF#));
               Filter.Stored_Next := First_Collecting_State (Filter);

            when Need_GZip_ID1             =>
               Put_GZip_Header_Byte (Filter, Out_Data, Out_Last, 16#1F#);
               Filter.Stored_Next := Need_GZip_ID2;

            when Need_GZip_ID2             =>
               Put_GZip_Header_Byte (Filter, Out_Data, Out_Last, 16#8B#);
               Filter.Stored_Next := Need_GZip_CM;

            when Need_GZip_CM              =>
               Put_GZip_Header_Byte (Filter, Out_Data, Out_Last, 16#08#);
               Filter.Stored_Next := Need_GZip_FLG;

            when Need_GZip_FLG             =>
               Put_GZip_Header_Byte
                 (Filter, Out_Data, Out_Last, GZip_FLG (Filter.Metadata));
               Filter.Stored_Next := Need_GZip_MTIME_0;

            when Need_GZip_MTIME_0         =>
               Adler :=
                 (if Filter.Metadata.Has_MTime
                  then Filter.Metadata.MTime
                  else 0);
               Put_GZip_Header_Byte
                 (Filter,
                  Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (Adler and 16#FF#));
               Filter.Stored_Next := Need_GZip_MTIME_1;

            when Need_GZip_MTIME_1         =>
               Adler :=
                 (if Filter.Metadata.Has_MTime
                  then Filter.Metadata.MTime
                  else 0);
               Put_GZip_Header_Byte
                 (Filter,
                  Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 8) and 16#FF#));
               Filter.Stored_Next := Need_GZip_MTIME_2;

            when Need_GZip_MTIME_2         =>
               Adler :=
                 (if Filter.Metadata.Has_MTime
                  then Filter.Metadata.MTime
                  else 0);
               Put_GZip_Header_Byte
                 (Filter,
                  Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 16) and 16#FF#));
               Filter.Stored_Next := Need_GZip_MTIME_3;

            when Need_GZip_MTIME_3         =>
               Adler :=
                 (if Filter.Metadata.Has_MTime
                  then Filter.Metadata.MTime
                  else 0);
               Put_GZip_Header_Byte
                 (Filter,
                  Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 24) and 16#FF#));
               Filter.Stored_Next := Need_GZip_XFL;

            when Need_GZip_XFL             =>
               Put_GZip_Header_Byte
                 (Filter,
                  Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    ((if Filter.Metadata.Has_XFL
                      then Filter.Metadata.XFL
                      else 0)));
               Filter.Stored_Next := Need_GZip_OS;

            when Need_GZip_OS              =>
               Put_GZip_Header_Byte
                 (Filter,
                  Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    ((if Filter.Metadata.Has_OS
                      then Filter.Metadata.OS
                      else 255)));
               if Filter.Metadata.Has_Extra then
                  Filter.Stored_Next := Need_GZip_XLEN_0;
               elsif Filter.Metadata.Has_Name then
                  Filter.Metadata_Index := 1;
                  Filter.Stored_Next := Need_GZip_Name;
               elsif Filter.Metadata.Has_Comment then
                  Filter.Metadata_Index := 1;
                  Filter.Stored_Next := Need_GZip_Comment;
               elsif Filter.Metadata.Header_CRC then
                  Filter.Stored_Next := Need_GZip_HCRC_0;
               else
                  Filter.Stored_Next := First_Collecting_State (Filter);
               end if;

            when Need_GZip_XLEN_0          =>
               Adler :=
                 Interfaces.Unsigned_32 (US.Length (Filter.Metadata.Extra));
               Put_GZip_Header_Byte
                 (Filter,
                  Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (Adler and 16#FF#));
               Filter.Stored_Next := Need_GZip_XLEN_1;

            when Need_GZip_XLEN_1          =>
               Adler :=
                 Interfaces.Unsigned_32 (US.Length (Filter.Metadata.Extra));
               Put_GZip_Header_Byte
                 (Filter,
                  Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 8) and 16#FF#));
               Filter.Metadata_Index := 1;
               if US.Length (Filter.Metadata.Extra) = 0 then
                  if Filter.Metadata.Has_Name then
                     Filter.Stored_Next := Need_GZip_Name;
                  elsif Filter.Metadata.Has_Comment then
                     Filter.Stored_Next := Need_GZip_Comment;
                  elsif Filter.Metadata.Header_CRC then
                     Filter.Stored_Next := Need_GZip_HCRC_0;
                  else
                     Filter.Stored_Next := First_Collecting_State (Filter);
                  end if;
               else
                  Filter.Stored_Next := Need_GZip_Extra;
               end if;

            when Need_GZip_Extra           =>
               declare
                  Extra : constant String :=
                    US.To_String (Filter.Metadata.Extra);
               begin
                  if Filter.Metadata_Index <= Extra'Length then
                     Put_GZip_Header_Byte
                       (Filter,
                        Out_Data,
                        Out_Last,
                        Ada.Streams.Stream_Element
                          (Character'Pos
                             (Extra
                                (Extra'First + Filter.Metadata_Index - 1))));
                     Filter.Metadata_Index := Filter.Metadata_Index + 1;
                  elsif Filter.Metadata.Has_Name then
                     Filter.Metadata_Index := 1;
                     Filter.Stored_Next := Need_GZip_Name;
                  elsif Filter.Metadata.Has_Comment then
                     Filter.Metadata_Index := 1;
                     Filter.Stored_Next := Need_GZip_Comment;
                  elsif Filter.Metadata.Header_CRC then
                     Filter.Stored_Next := Need_GZip_HCRC_0;
                  else
                     Filter.Stored_Next := First_Collecting_State (Filter);
                  end if;
               end;

            when Need_GZip_Name            =>
               declare
                  Name : constant String :=
                    US.To_String (Filter.Metadata.Name);
               begin
                  if Filter.Metadata_Index <= Name'Length then
                     Put_GZip_Header_Byte
                       (Filter,
                        Out_Data,
                        Out_Last,
                        Ada.Streams.Stream_Element
                          (Character'Pos
                             (Name (Name'First + Filter.Metadata_Index - 1))));
                     Filter.Metadata_Index := Filter.Metadata_Index + 1;
                  else
                     Filter.Stored_Next := Need_GZip_Name_NUL;
                  end if;
               end;

            when Need_GZip_Name_NUL        =>
               Put_GZip_Header_Byte (Filter, Out_Data, Out_Last, 16#00#);
               if Filter.Metadata.Has_Comment then
                  Filter.Metadata_Index := 1;
                  Filter.Stored_Next := Need_GZip_Comment;
               elsif Filter.Metadata.Header_CRC then
                  Filter.Stored_Next := Need_GZip_HCRC_0;
               else
                  Filter.Stored_Next := First_Collecting_State (Filter);
               end if;

            when Need_GZip_Comment         =>
               declare
                  Comment : constant String :=
                    US.To_String (Filter.Metadata.Comment);
               begin
                  if Filter.Metadata_Index <= Comment'Length then
                     Put_GZip_Header_Byte
                       (Filter,
                        Out_Data,
                        Out_Last,
                        Ada.Streams.Stream_Element
                          (Character'Pos
                             (Comment
                                (Comment'First + Filter.Metadata_Index - 1))));
                     Filter.Metadata_Index := Filter.Metadata_Index + 1;
                  else
                     Filter.Stored_Next := Need_GZip_Comment_NUL;
                  end if;
               end;

            when Need_GZip_Comment_NUL     =>
               Put_GZip_Header_Byte (Filter, Out_Data, Out_Last, 16#00#);
               if Filter.Metadata.Header_CRC then
                  Filter.Stored_Next := Need_GZip_HCRC_0;
               else
                  Filter.Stored_Next := First_Collecting_State (Filter);
               end if;

            when Need_GZip_HCRC_0          =>
               Adler := GZip_Header_CRC16 (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (Adler and 16#FF#));
               Filter.Stored_Next := Need_GZip_HCRC_1;

            when Need_GZip_HCRC_1          =>
               Adler := GZip_Header_CRC16 (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 8) and 16#FF#));
               Filter.Stored_Next := First_Collecting_State (Filter);

            when Collecting_Block          =>
               return;

            when Emit_Block_Header         =>
               if Filter.Current_Final then
                  Put_Compressed_Byte (Out_Data, Out_Last, 16#01#);
               else
                  Put_Compressed_Byte (Out_Data, Out_Last, 16#00#);
               end if;
               Filter.Stored_Next := Emit_Len_0;

            when Emit_Flush_Block_Header   =>
               if Filter.Symbol_Bits_Left = 0 then
                  --  BFINAL=0, BTYPE=00, emitted at the current bit position.
                  --  The following flush pads to the next byte before LEN/NLEN.
                  Start_Fixed_Code (Filter, 0, 3);
               end if;

               if Emit_Current_Fixed_Code (Filter, Out_Data, Out_Last) then
                  if Flush_Fixed_Final_Byte (Filter, Out_Data, Out_Last) then
                     Filter.Stored_Next := Emit_Len_0;
                  else
                     return;
                  end if;
               else
                  return;
               end if;

            when Emit_Len_0                =>
               Len := Interfaces.Unsigned_32 (Filter.Block_Count);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (Len and 16#FF#));
               Filter.Stored_Next := Emit_Len_1;

            when Emit_Len_1                =>
               Len := Interfaces.Unsigned_32 (Filter.Block_Count);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Len, 8) and 16#FF#));
               Filter.Stored_Next := Emit_NLen_0;

            when Emit_NLen_0               =>
               Len := Interfaces.Unsigned_32 (Filter.Block_Count);
               NLen := (not Len) and 16#FFFF#;
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (NLen and 16#FF#));
               Filter.Stored_Next := Emit_NLen_1;

            when Emit_NLen_1               =>
               Len := Interfaces.Unsigned_32 (Filter.Block_Count);
               NLen := (not Len) and 16#FFFF#;
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (NLen, 8) and 16#FF#));
               if Filter.Block_Count = 0 then
                  if Filter.Current_Final then
                     Filter.Stored_Next := Trailer_Start_State (Filter);
                     if Filter.Stored_Next = Done then
                        Filter.State := Compression_Ended;
                     end if;
                  else
                     Filter.Stored_Next := First_Collecting_State (Filter);
                  end if;
               else
                  Filter.Stored_Next := Emit_Block_Data;
               end if;

            when Emit_Block_Data           =>
               Put_Compressed_Byte
                 (Out_Data, Out_Last,
                  Stream_Element (Filter.Scratch.Data.Block (History_Size + Filter.Data_Index + 1)));
               Filter.Data_Index := Filter.Data_Index + 1;
               if Filter.Data_Index = Filter.Block_Count then
                  Filter.Block_Count := 0;
                  Filter.Data_Index := 0;
                  if Filter.Current_Final then
                     Filter.Stored_Next := Trailer_Start_State (Filter);
                     if Filter.Stored_Next = Done then
                        Filter.State := Compression_Ended;
                     end if;
                  elsif Filter.Flush_Marker_Pending then
                     Start_Empty_Stored_Flush_Marker (Filter);
                  else
                     Filter.Stored_Next := First_Collecting_State (Filter);
                  end if;
               end if;

            when Fixed_Collecting_Block    =>
               return;

            when Dynamic_Collecting_Block  =>
               return;

            when Dynamic_Emit_Pending_Bits =>
               while Filter.Dynamic_Bit_Index < Filter.Dynamic_Bit_Count loop
                  if not Write_Fixed_Bit
                           (Filter,
                            (if Filter.Scratch.Data.Dynamic_Bits (Filter.Dynamic_Bit_Index)
                             then 1
                             else 0),
                            Out_Data,
                            Out_Last)
                  then
                     return;
                  end if;

                  Filter.Dynamic_Bit_Index := Filter.Dynamic_Bit_Index + 1;
                  exit when Compression_Output_Full (Out_Data, Out_Last);
               end loop;

               if Filter.Dynamic_Bit_Index = Filter.Dynamic_Bit_Count then
                  Filter.Block_Count := 0;
                  Filter.Data_Index := 0;
                  Filter.Dynamic_Bit_Count := 0;
                  Filter.Dynamic_Bit_Index := 0;
                  if Filter.Current_Final then
                     Filter.Stored_Next := Dynamic_Flush_Final_Byte;
                  elsif Filter.Flush_Marker_Pending then
                     Start_Empty_Stored_Flush_Marker (Filter);
                  else
                     Filter.Stored_Next := First_Collecting_State (Filter);
                  end if;
               end if;

            when Dynamic_Flush_Final_Byte  =>
               if Flush_Fixed_Final_Byte (Filter, Out_Data, Out_Last) then
                  Filter.Stored_Next := Trailer_Start_State (Filter);
               else
                  return;
               end if;

            when Fixed_Emit_Block_Header   =>
               if Filter.Symbol_Bits_Left = 0 then
                  --  BFINAL followed by BTYPE=01, all emitted LSB-first.
                  if Filter.Current_Final then
                     Start_Fixed_Code (Filter, 2#011#, 3);
                  else
                     Start_Fixed_Code (Filter, 2#010#, 3);
                  end if;
               end if;

               if Emit_Current_Fixed_Code (Filter, Out_Data, Out_Last) then
                  Filter.Stored_Next := Fixed_Emit_Literals;
               else
                  return;
               end if;

            when Fixed_Emit_Literals       =>
               while Filter.Data_Index < Filter.Block_Count loop
                  if Filter.Symbol_Bits_Left = 0 then
                     Start_Fixed_Symbol
                       (Filter, Natural (Filter.Scratch.Data.Block (History_Size + Filter.Data_Index + 1)));
                  end if;

                  if not Emit_Current_Fixed_Code (Filter, Out_Data, Out_Last)
                  then
                     return;
                  end if;

                  Filter.Data_Index := Filter.Data_Index + 1;
                  exit when Compression_Output_Full (Out_Data, Out_Last);
               end loop;

               if Filter.Data_Index = Filter.Block_Count then
                  Filter.Stored_Next := Fixed_Emit_EOB;
               end if;

            when Fixed_Emit_EOB            =>
               if Filter.Symbol_Bits_Left = 0 then
                  Start_Fixed_Symbol (Filter, 256);
               end if;

               if Emit_Current_Fixed_Code (Filter, Out_Data, Out_Last) then
                  Filter.Block_Count := 0;
                  Filter.Data_Index := 0;
                  if Filter.Current_Final then
                     Filter.Stored_Next := Fixed_Flush_Final_Byte;
                  elsif Filter.Flush_Marker_Pending then
                     Start_Empty_Stored_Flush_Marker (Filter);
                  else
                     Filter.Stored_Next := Fixed_Collecting_Block;
                  end if;
               else
                  return;
               end if;

            when Fixed_Flush_Final_Byte    =>
               if Flush_Fixed_Final_Byte (Filter, Out_Data, Out_Last) then
                  Filter.Stored_Next := Trailer_Start_State (Filter);
               else
                  return;
               end if;

            when Emit_Adler_0              =>
               Adler := Compression_Adler (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 24) and 16#FF#));
               Filter.Stored_Next := Emit_Adler_1;

            when Emit_Adler_1              =>
               Adler := Compression_Adler (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 16) and 16#FF#));
               Filter.Stored_Next := Emit_Adler_2;

            when Emit_Adler_2              =>
               Adler := Compression_Adler (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 8) and 16#FF#));
               Filter.Stored_Next := Emit_Adler_3;

            when Emit_Adler_3              =>
               Adler := Compression_Adler (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (Adler and 16#FF#));
               Filter.Stored_Next := Done;
               Filter.State := Compression_Ended;

            when Emit_GZip_CRC_0           =>
               Adler := Compression_CRC32 (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (Adler and 16#FF#));
               Filter.Stored_Next := Emit_GZip_CRC_1;

            when Emit_GZip_CRC_1           =>
               Adler := Compression_CRC32 (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 8) and 16#FF#));
               Filter.Stored_Next := Emit_GZip_CRC_2;

            when Emit_GZip_CRC_2           =>
               Adler := Compression_CRC32 (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 16) and 16#FF#));
               Filter.Stored_Next := Emit_GZip_CRC_3;

            when Emit_GZip_CRC_3           =>
               Adler := Compression_CRC32 (Filter);
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Adler, 24) and 16#FF#));
               Filter.Stored_Next := Emit_GZip_ISIZE_0;

            when Emit_GZip_ISIZE_0         =>
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element (Filter.ISIZE and 16#FF#));
               Filter.Stored_Next := Emit_GZip_ISIZE_1;

            when Emit_GZip_ISIZE_1         =>
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Filter.ISIZE, 8) and 16#FF#));
               Filter.Stored_Next := Emit_GZip_ISIZE_2;

            when Emit_GZip_ISIZE_2         =>
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Filter.ISIZE, 16) and 16#FF#));
               Filter.Stored_Next := Emit_GZip_ISIZE_3;

            when Emit_GZip_ISIZE_3         =>
               Put_Compressed_Byte
                 (Out_Data,
                  Out_Last,
                  Ada.Streams.Stream_Element
                    (Interfaces.Shift_Right (Filter.ISIZE, 24) and 16#FF#));
               Filter.Stored_Next := Done;
               Filter.State := Compression_Ended;

            when Done                      =>
               Filter.State := Compression_Ended;
               return;
         end case;
      end loop;
   end Emit_Compression_Output;

   procedure Consume_Compression_Input
     (Filter  : in out Compression_Filter_Type;
      In_Data : Ada.Streams.Stream_Element_Array;
      In_Last : in out Ada.Streams.Stream_Element_Offset)
   is
      Next_Input : Ada.Streams.Stream_Element_Offset;
   begin
      if In_Data'Length = 0 then
         return;
      end if;

      if In_Last = Before_First (In_Data) then
         Next_Input := In_Data'First;
      else
         Next_Input := In_Last + 1;
      end if;

      while Next_Input <= In_Data'Last
        and then
          (Filter.Stored_Next = Collecting_Block
           or else Filter.Stored_Next = Fixed_Collecting_Block
           or else Filter.Stored_Next = Dynamic_Collecting_Block)
        and then not Filter.Finish_Requested
      loop
         Filter.Scratch.Data.Block (History_Size + Filter.Block_Count + 1) := Byte (In_Data (Next_Input));
         Update_Compression_Checksum (Filter, In_Data (Next_Input));
         Filter.Block_Count := Filter.Block_Count + 1;
         In_Last := Next_Input;

         if Filter.Block_Count = Max_Compress_Block_Size then
            Start_Compression_Block_Emission (Filter, Final => False);
            return;
         end if;

         if Next_Input = In_Data'Last then
            return;
         end if;

         Next_Input := Next_Input + 1;
      end loop;
   end Consume_Compression_Input;

   procedure Maybe_Start_Compression_Flush
     (Filter        : in out Compression_Filter_Type;
      Flush         : Flush_Mode;
      Flush_Started : in out Boolean) is
   begin
      if Flush = Finish then
         Filter.Finish_Requested := True;
      end if;

      if Filter.Finish_Requested and then Is_Compression_Collecting (Filter)
      then
         Start_Compression_Block_Emission (Filter, Final => True);
      elsif (Flush = Sync_Flush or else Flush = Full_Flush)
        and then not Flush_Started
        and then Is_Compression_Collecting (Filter)
      then
         Flush_Started := True;
         if Filter.Block_Count = 0 then
            Start_Empty_Stored_Flush_Marker (Filter);
         else
            Filter.Flush_Marker_Pending := True;
            Start_Compression_Block_Emission (Filter, Final => False);
         end if;
         if Flush = Full_Flush then
            Filter.History_Count := 0;
         end if;
      end if;
   end Maybe_Start_Compression_Flush;

   procedure Compress
     (Filter   : in out Compression_Filter_Type;
      In_Data  : Ada.Streams.Stream_Element_Array;
      In_Last  : out Ada.Streams.Stream_Element_Offset;
      Out_Data : out Ada.Streams.Stream_Element_Array;
      Out_Last : out Ada.Streams.Stream_Element_Offset;
      Flush    : Flush_Mode := No_Flush)
   is
      Flush_Started : Boolean := False;
   begin
      In_Last := Before_First (In_Data);
      Out_Data := [others => 0];
      Out_Last := Before_First (Out_Data);

      Require_Compression_Usable (Filter);
      if Filter.State = Compression_Ended then
         if In_Data'Length = 0
           and then (Flush = No_Flush or else Flush = Finish)
         then
            return;
         else
            raise Status_Error;
         end if;
      end if;
      Require_Supported_Compression (Filter);

      loop
         declare
            Old_In   : constant Ada.Streams.Stream_Element_Offset := In_Last;
            Old_Out  : constant Ada.Streams.Stream_Element_Offset := Out_Last;
            Old_Next : constant Stored_Compress_State := Filter.Stored_Next;
         begin
            Emit_Compression_Output (Filter, Out_Data, Out_Last);
            exit when
              Compression_Output_Full (Out_Data, Out_Last)
              or else Filter.State = Compression_Ended;

            Consume_Compression_Input (Filter, In_Data, In_Last);
            exit when
              Compression_Output_Full (Out_Data, Out_Last)
              or else Filter.State = Compression_Ended;

            if (Flush = Finish
                or else Flush = Sync_Flush
                or else Flush = Full_Flush)
              and then (In_Data'Length = 0 or else In_Last >= In_Data'Last)
            then
               Maybe_Start_Compression_Flush (Filter, Flush, Flush_Started);
            else
               Maybe_Start_Compression_Flush (Filter, No_Flush, Flush_Started);
            end if;

            Emit_Compression_Output (Filter, Out_Data, Out_Last);

            exit when
              Compression_Output_Full (Out_Data, Out_Last)
              or else Filter.State = Compression_Ended;
            exit when
              Old_In = In_Last
              and then Old_Out = Out_Last
              and then Old_Next = Filter.Stored_Next;
         end;
      end loop;
   end Compress;

   procedure Compress_Flush
     (Filter   : in out Compression_Filter_Type;
      Out_Data : out Ada.Streams.Stream_Element_Array;
      Out_Last : out Ada.Streams.Stream_Element_Offset;
      Flush    : Flush_Mode := No_Flush)
   is
      Flush_Started : Boolean := False;
   begin
      Out_Data := [others => 0];
      Out_Last := Before_First (Out_Data);

      Require_Compression_Usable (Filter);
      if Filter.State = Compression_Ended then
         if Flush = Sync_Flush or else Flush = Full_Flush then
            raise Status_Error;
         end if;
         return;
      end if;
      Require_Supported_Compression (Filter);

      loop
         declare
            Old_Out  : constant Ada.Streams.Stream_Element_Offset := Out_Last;
            Old_Next : constant Stored_Compress_State := Filter.Stored_Next;
         begin
            Emit_Compression_Output (Filter, Out_Data, Out_Last);
            exit when
              Compression_Output_Full (Out_Data, Out_Last)
              or else Filter.State = Compression_Ended;

            Maybe_Start_Compression_Flush (Filter, Flush, Flush_Started);
            Emit_Compression_Output (Filter, Out_Data, Out_Last);

            exit when
              Compression_Output_Full (Out_Data, Out_Last)
              or else Filter.State = Compression_Ended;
            exit when
              Old_Out = Out_Last and then Old_Next = Filter.Stored_Next;
         end;
      end loop;
   end Compress_Flush;

   function Compress_Stream_End
     (Filter : Compression_Filter_Type) return Boolean
     with SPARK_Mode => On
   is
   begin
      return
        Filter.State = Compression_Ended and then Filter.Stored_Next = Done;
   end Compress_Stream_End;

   procedure Compress_Close
     (Filter : in out Compression_Filter_Type; Ignore_Error : Boolean := False)
   is
      Complete : constant Boolean := Compress_Stream_End (Filter);
   begin
      case Filter.State is
         when Compression_Closed                                        =>
            if not Ignore_Error then
               raise Status_Error;
            end if;

         when Compression_Open | Compression_Failed | Compression_Ended =>
            Filter.State := Compression_Closed;
            Filter.Header := Zlib_Header;
            Filter.Mode := Auto;
            Filter.Level := Default_Level;
            Filter.Dictionary_Set := False;
            Filter.Dictionary_ID := 0;
            Reset_Compression_State (Filter);
            Filter.Scratch.Release;

            if not Complete and then not Ignore_Error then
               raise Zlib_Error;
            end if;
      end case;
   end Compress_Close;

   --  Read the caller's contiguous bytes directly through the stream API.
   pragma Compile_Time_Error
     (Byte_Array'Component_Size /= Ada.Streams.Stream_Element_Array'Component_Size
      or else Byte_Array'Alignment < Ada.Streams.Stream_Element_Array'Alignment,
      "incompatible byte and stream element representations");

   package Byte_Vectors is new
     Ada.Containers.Vectors (Index_Type => Natural, Element_Type => Byte);

   function To_Byte_Array is new Zlib.Heap_Bytes.Vector_To_Array (Byte_Vectors);

   function Produced
     (Data : Ada.Streams.Stream_Element_Array;
      Last : Ada.Streams.Stream_Element_Offset) return Natural
     with SPARK_Mode => On
   is
   begin
      if Data'Length = 0 or else Last = Before_First (Data) then
         return 0;
      else
         return Natural (Last - Data'First + 1);
      end if;
   end Produced;

   function Compress_With_Header
     (Input          : Byte_Array;
      Header         : Header_Type;
      Mode           : Compression_Mode;
      Status         : out Status_Code;
      Metadata       : GZip_Metadata := No_GZip_Metadata;
      Level          : Compression_Level := Default_Level;
      Dictionary_Set : Boolean := False;
      Dictionary     : Byte_Array := []) return Byte_Array
   is
      Filter     : Compression_Filter_Type;
      Output     : Byte_Vectors.Vector;
      In_Buffer : constant Ada.Streams.Stream_Element_Array (1 .. Stream_Element_Offset (Input'Length))
        with Import, Address => Input'Address;
      Next_Input : Ada.Streams.Stream_Element_Offset := In_Buffer'First;
      Out_Buffer : Ada.Streams.Stream_Element_Array (1 .. 8192);
      In_Last    : Ada.Streams.Stream_Element_Offset;
      Out_Last   : Ada.Streams.Stream_Element_Offset;
      Calls      : Natural := 0;

      procedure Append_Output
        (Buffer : Ada.Streams.Stream_Element_Array;
         Last   : Ada.Streams.Stream_Element_Offset)
      is
         Count : constant Natural := Produced (Buffer, Last);
      begin
         if Count = 0 then
            return;
         end if;

         for I in
           Buffer'First
           .. Buffer'First + Ada.Streams.Stream_Element_Offset (Count) - 1
         loop
            Output.Append (Byte (Buffer (I)));
         end loop;
      end Append_Output;

      function Empty_Result return Byte_Array is
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
      begin
         return Empty;
      end Empty_Result;
   begin
      Status := Ok;
      Deflate_Init
        (Filter, Header => Header, Mode => Mode, Metadata => Metadata);
      Filter.Level := Level;
      if Dictionary_Set then
         if Header = Zlib.GZip or else Header = Raw_Deflate then
            raise Status_Error;
         end if;
         Deflate_Set_Dictionary (Filter, Dictionary);
      end if;

      while In_Buffer'Length > 0 and then Next_Input <= In_Buffer'Last loop
         Compress
           (Filter   => Filter,
            In_Data  => In_Buffer (Next_Input .. In_Buffer'Last),
            In_Last  => In_Last,
            Out_Data => Out_Buffer,
            Out_Last => Out_Last,
            Flush    => No_Flush);
         Append_Output (Out_Buffer, Out_Last);

         if In_Last >= Next_Input then
            Next_Input := In_Last + 1;
         elsif Produced (Out_Buffer, Out_Last) = 0 then
            raise Zlib_Error;
         end if;

         Calls := Calls + 1;
         if Calls > 1_000_000 then
            raise Zlib_Error;
         end if;
      end loop;

      while not Compress_Stream_End (Filter) loop
         Compress_Flush
           (Filter   => Filter,
            Out_Data => Out_Buffer,
            Out_Last => Out_Last,
            Flush    => Finish);
         Append_Output (Out_Buffer, Out_Last);

         Calls := Calls + 1;
         if Calls > 1_000_000 then
            raise Zlib_Error;
         end if;
      end loop;

      Compress_Close (Filter, Ignore_Error => True);
      Status := Ok;
      return To_Byte_Array (Output);

   exception
      when Status_Error =>
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         Status := Invalid_Header;
         return Empty_Result;

      when Zlib_Error =>
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         Status := Unsupported_Method;
         return Empty_Result;

      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         Status := Insufficient_Memory;
         return Empty_Result;
      when others =>
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         Status := Unexpected_End_Of_Input;
         return Empty_Result;
   end Compress_With_Header;

   procedure Require_Usable (Filter : Filter_Type) is
   begin
      case Filter.State is
         when Open | Ended =>
            null;

         when Failed       =>
            raise Zlib_Error;

         when Closed       =>
            raise Status_Error;
      end case;
   end Require_Usable;

   procedure Release_State (Filter : in out Filter_Type);

   procedure Inflate_Init
     (Filter : in out Filter_Type; Header : Header_Type := Default) is
      Mode : constant GZip_Member_Mode :=
        (if Header = GZip or else Header = Default then Multi_Member else Single_Member);
   begin
      Inflate_Init
        (Filter => Filter, Header => Header, GZip_Mode => Mode);
   end Inflate_Init;

   procedure Inflate_Init
     (Filter    : in out Filter_Type;
      Header    : Header_Type;
      GZip_Mode : GZip_Member_Mode) is
   begin
      Zlib.Stream_Bits.Reset (Input_Bits (Filter).all);
      Zlib.Sliding_Window.Reset (Output_Window (Filter).all);
      Zlib.Stream_Inflate.Reset (Decoder_State (Filter).all);
      Filter.State := Open;
      Filter.Header := Header;
      Filter.GZip_Mode := GZip_Mode;
      Filter.Last_Status := Ok;
   exception
      when others =>
         --  Close cannot see a partially opened filter.
         Release_State (Filter);
         raise;
   end Inflate_Init;

   procedure Inflate_Set_Dictionary
     (Filter : in out Filter_Type; Dictionary : Byte_Array)
   is
      Effective_Header : constant Header_Type :=
        (if Filter.Header = Default then Zlib_Header else Filter.Header);
   begin
      if Filter.State /= Open then
         raise Status_Error;
      end if;

      if Effective_Header /= Zlib_Header
        or else
          not Zlib.Stream_Inflate.Can_Set_Dictionary
                (Decoder_State (Filter).all)
      then
         Filter.State := Failed;
         raise Status_Error;
      end if;

      declare
         Stream_Dictionary : constant Stream_Element_Array (1 .. Stream_Element_Offset (Dictionary'Length))
           with Import, Address => Dictionary'Address;
      begin
         Zlib.Sliding_Window.Seed
           (Output_Window (Filter).all, Stream_Dictionary);
      end;

      Zlib.Stream_Inflate.Set_Dictionary_ID
        (Decoder_State (Filter).all, Compute_Adler32 (Dictionary));
   end Inflate_Set_Dictionary;

   function Is_Open (Filter : Filter_Type) return Boolean
     with SPARK_Mode => On
   is
   begin
      return
        Filter.State = Open
        or else Filter.State = Failed
        or else Filter.State = Ended;
   end Is_Open;

   procedure Mark_Failed
     (Filter : in out Filter_Type;
      Status : Status_Code := Unexpected_End_Of_Input)
     with SPARK_Mode => On
   is
   begin
      Filter.Last_Status := Status;
      Filter.State := Failed;
   end Mark_Failed;

   function Has_Buffered_Input (Filter : in out Filter_Type) return Boolean is
   begin
      return Zlib.Stream_Bits.Buffered_Bytes (Input_Bits (Filter).all) > 0;
   end Has_Buffered_Input;

   type Member_Finish_Action is
     (Return_To_Caller, Continue_Decoding, Logical_End);

   procedure Finish_GZip_Member
     (Filter              : in out Filter_Type;
      Flush               : Flush_Mode;
      Has_Input_To_Append : Boolean;
      Action              : out Member_Finish_Action) is
   begin
      Action := Return_To_Caller;

      if Zlib.Stream_Inflate.Active_Header (Decoder_State (Filter).all) /= Zlib.GZip then
         Filter.State := Ended;
         Action := Logical_End;
         return;
      end if;

      case Filter.GZip_Mode is
         when Single_Member =>
            if Flush = Finish
              and then
                (Has_Buffered_Input (Filter) or else Has_Input_To_Append)
            then
               Mark_Failed (Filter, Invalid_Header);
               raise Zlib_Error;
            end if;

            Filter.State := Ended;
            Action := Logical_End;

         when Multi_Member  =>
            if Has_Buffered_Input (Filter) or else Has_Input_To_Append then
               Zlib.Stream_Inflate.Reset_GZip_Member
                 (Decoder_State (Filter).all);
               Action := Continue_Decoding;
            elsif Flush = Finish then
               Filter.State := Ended;
               Action := Logical_End;
            else
               --  A gzip member completed, but another member may arrive in a
               --  later Translate call.  Return to the caller instead of
               --  spinning on the internal Wrapper = Done state.
               Action := Return_To_Caller;
            end if;
      end case;
   end Finish_GZip_Member;

   procedure Translate
     (Filter   : in out Filter_Type;
      In_Data  : Ada.Streams.Stream_Element_Array;
      In_Last  : out Ada.Streams.Stream_Element_Offset;
      Out_Data : out Ada.Streams.Stream_Element_Array;
      Out_Last : out Ada.Streams.Stream_Element_Offset;
      Flush    : Flush_Mode := No_Flush)
   is
      Decode_Status : Zlib.Stream_Inflate.Decode_Status;
      Next_Input    : Ada.Streams.Stream_Element_Offset := In_Data'First;

      function Has_Input_To_Append return Boolean is
      begin
         return
           In_Data'Length > 0
           and then
             (In_Last = Before_First (In_Data) or else In_Last < In_Data'Last);
      end Has_Input_To_Append;

      function Output_Buffer_Full return Boolean is
      begin
         return Out_Data'Length > 0 and then Out_Last = Out_Data'Last;
      end Output_Buffer_Full;

      procedure Append_One_Input_Byte is
         One : Ada.Streams.Stream_Element_Array (1 .. 1);
      begin
         if In_Last /= Before_First (In_Data) then
            Next_Input := In_Last + 1;
         end if;

         One (1) := In_Data (Next_Input);
         Zlib.Stream_Bits.Append (Input_Bits (Filter).all, One);
         In_Last := Next_Input;

         if Next_Input < In_Data'Last then
            Next_Input := Next_Input + 1;
         else
            Next_Input := In_Data'Last;
         end if;
      end Append_One_Input_Byte;
   begin
      In_Last := Before_First (In_Data);
      Out_Data := [others => 0];
      Out_Last := Before_First (Out_Data);

      Require_Usable (Filter);

      if Out_Data'Length = 0 then
         if Flush = Finish and then not Stream_End (Filter) then
            Mark_Failed (Filter);
            raise Zlib_Error;
         end if;

         return;
      end if;

      loop
         Zlib.Sliding_Window.Drain_Append
           (Output_Window (Filter).all, Out_Data, Out_Last);

         if Output_Buffer_Full then
            return;
         end if;

         begin
            Zlib.Stream_Inflate.Decode
              (Decoder_State (Filter).all,
               Filter.Header,
               Input_Bits (Filter).all,
               Output_Window (Filter).all,
               Decode_Status);
         exception
            --  Resource exhaustion is not a decode failure. Folding it into
            --  Zlib_Error here would attribute it to the decoder's last data
            --  status and so report well-formed input as truncated, which is
            --  exactly what a caller cannot tell apart. It propagates as
            --  itself; the filter is still marked Failed so that
            --  Close (Ignore_Error => True) can reclaim it.
            when Storage_Error =>
               Mark_Failed (Filter, Insufficient_Memory);
               raise;
            when others =>
               Mark_Failed
                 (Filter,
                  Zlib.Stream_Inflate.Last_Status
                    (Decoder_State (Filter).all));
               raise Zlib_Error;
         end;

         Zlib.Sliding_Window.Drain_Append
           (Output_Window (Filter).all, Out_Data, Out_Last);

         if Output_Buffer_Full then
            return;
         end if;

         case Decode_Status is
            when Zlib.Stream_Inflate.Member_End     =>
               declare
                  Action : Member_Finish_Action;
               begin
                  Finish_GZip_Member
                    (Filter              => Filter,
                     Flush               => Flush,
                     Has_Input_To_Append => Has_Input_To_Append,
                     Action              => Action);

                  case Action is
                     when Logical_End | Return_To_Caller =>
                        return;

                     when Continue_Decoding              =>
                        null;
                  end case;
               end;

            when Zlib.Stream_Inflate.Stream_End     =>
               Filter.State := Ended;
               return;

            when Zlib.Stream_Inflate.Need_Output    =>
               return;

            when Zlib.Stream_Inflate.Need_Input     =>
               if Has_Input_To_Append then
                  begin
                     Append_One_Input_Byte;
                  exception
                     --  Running out of memory is not a data error. Folding it
                     --  into Zlib_Error here would report well-formed input as
                     --  truncated, so it propagates as itself and the caller
                     --  decides. The filter is still marked Failed so that
                     --  Close (Ignore_Error => True) can reclaim it.
                     when Storage_Error =>
                        Mark_Failed (Filter, Insufficient_Memory);
                        raise;
                     when others =>
                        Mark_Failed (Filter, Unexpected_End_Of_Input);
                        raise Zlib_Error;
                  end;
               elsif Flush = Finish then
                  Mark_Failed (Filter, Unexpected_End_Of_Input);
                  raise Zlib_Error;
               else
                  return;
               end if;

            when Zlib.Stream_Inflate.Unsupported
               | Zlib.Stream_Inflate.Malformed
               | Zlib.Stream_Inflate.Checksum_Error =>
               Mark_Failed
                 (Filter,
                  Zlib.Stream_Inflate.Last_Status
                    (Decoder_State (Filter).all));
               raise Zlib_Error;

            when Zlib.Stream_Inflate.Ok             =>
               if Out_Last /= Before_First (Out_Data) then
                  return;
               end if;
         end case;
      end loop;
   end Translate;

   procedure Flush
     (Filter   : in out Filter_Type;
      Out_Data : out Ada.Streams.Stream_Element_Array;
      Out_Last : out Ada.Streams.Stream_Element_Offset;
      Flush    : Flush_Mode := No_Flush)
   is
      Decode_Status : Zlib.Stream_Inflate.Decode_Status;

      function Output_Buffer_Full return Boolean is
      begin
         return Out_Data'Length > 0 and then Out_Last = Out_Data'Last;
      end Output_Buffer_Full;

   begin
      Out_Data := [others => 0];
      Out_Last := Before_First (Out_Data);

      Require_Usable (Filter);

      if Out_Data'Length = 0 then
         if Flush = Finish and then not Stream_End (Filter) then
            Mark_Failed (Filter);
            raise Zlib_Error;
         end if;

         return;
      end if;

      loop
         Zlib.Sliding_Window.Drain_Append
           (Output_Window (Filter).all, Out_Data, Out_Last);

         if Output_Buffer_Full then
            return;
         end if;

         begin
            Zlib.Stream_Inflate.Decode
              (Decoder_State (Filter).all,
               Filter.Header,
               Input_Bits (Filter).all,
               Output_Window (Filter).all,
               Decode_Status);
         exception
            --  Resource exhaustion is not a decode failure. Folding it into
            --  Zlib_Error here would attribute it to the decoder's last data
            --  status and so report well-formed input as truncated, which is
            --  exactly what a caller cannot tell apart. It propagates as
            --  itself; the filter is still marked Failed so that
            --  Close (Ignore_Error => True) can reclaim it.
            when Storage_Error =>
               Mark_Failed (Filter, Insufficient_Memory);
               raise;
            when others =>
               Mark_Failed
                 (Filter,
                  Zlib.Stream_Inflate.Last_Status
                    (Decoder_State (Filter).all));
               raise Zlib_Error;
         end;

         Zlib.Sliding_Window.Drain_Append
           (Output_Window (Filter).all, Out_Data, Out_Last);

         if Output_Buffer_Full then
            return;
         end if;

         case Decode_Status is
            when Zlib.Stream_Inflate.Member_End     =>
               declare
                  Action : Member_Finish_Action;
               begin
                  Finish_GZip_Member
                    (Filter              => Filter,
                     Flush               => Flush,
                     Has_Input_To_Append => False,
                     Action              => Action);

                  case Action is
                     when Logical_End | Return_To_Caller =>
                        return;

                     when Continue_Decoding              =>
                        null;
                  end case;
               end;

            when Zlib.Stream_Inflate.Stream_End     =>
               Filter.State := Ended;
               return;

            when Zlib.Stream_Inflate.Need_Output    =>
               return;

            when Zlib.Stream_Inflate.Need_Input     =>
               if Flush = Finish then
                  Mark_Failed (Filter, Unexpected_End_Of_Input);
                  raise Zlib_Error;
               else
                  return;
               end if;

            when Zlib.Stream_Inflate.Unsupported
               | Zlib.Stream_Inflate.Malformed
               | Zlib.Stream_Inflate.Checksum_Error =>
               Mark_Failed
                 (Filter,
                  Zlib.Stream_Inflate.Last_Status
                    (Decoder_State (Filter).all));
               raise Zlib_Error;

            when Zlib.Stream_Inflate.Ok             =>
               if Out_Last /= Before_First (Out_Data) then
                  return;
               end if;
         end case;
      end loop;
   end Flush;

   function Stream_End (Filter : Filter_Type) return Boolean is
   begin
      if Filter.State /= Ended then
         return False;
      end if;

      if Filter.Output /= System.Null_Address
        and then
          Zlib.Sliding_Window.Pending_Output
            (Window_Addresses.To_Pointer (Filter.Output).all)
          > 0
      then
         return False;
      end if;

      return True;
   end Stream_End;

   procedure Release_State (Filter : in out Filter_Type) is
   begin
      if Filter.Input_Bits /= System.Null_Address then
         declare
            Source : Bit_Source_Addresses.Object_Pointer :=
              Bit_Source_Addresses.To_Pointer (Filter.Input_Bits);
         begin
            Zlib.Stream_Bits.Reset (Source.all);
            Free (Source);
            Filter.Input_Bits := System.Null_Address;
         end;
      end if;

      if Filter.Output /= System.Null_Address then
         declare
            W : Window_Addresses.Object_Pointer :=
              Window_Addresses.To_Pointer (Filter.Output);
         begin
            Zlib.Sliding_Window.Reset (W.all);
            Free (W);
            Filter.Output := System.Null_Address;
         end;
      end if;

      if Filter.Decoder /= System.Null_Address then
         declare
            D : Decoder_Addresses.Object_Pointer :=
              Decoder_Addresses.To_Pointer (Filter.Decoder);
         begin
            Zlib.Stream_Inflate.Reset (D.all);
            Free (D);
            Filter.Decoder := System.Null_Address;
         end;
      end if;

      Filter.State := Closed;
      Filter.Header := Default;
      Filter.GZip_Mode := Single_Member;
      Filter.Last_Status := Ok;
   end Release_State;

   procedure Close
     (Filter : in out Filter_Type; Ignore_Error : Boolean := False)
   is
      Was_Incomplete : Boolean := False;
   begin
      case Filter.State is
         when Closed       =>
            if not Ignore_Error then
               raise Status_Error;
            end if;

         when Failed       =>
            Release_State (Filter);
            if not Ignore_Error then
               raise Zlib_Error;
            end if;

         when Open | Ended =>
            Was_Incomplete := not Stream_End (Filter);
            Release_State (Filter);

            if Was_Incomplete and then not Ignore_Error then
               raise Zlib_Error;
            end if;
      end case;
   end Close;

   function Status_Image (Status : Status_Code) return String
     with SPARK_Mode => On
   is
   begin
      case Status is
         when Ok                            =>
            return "ok";

         when Invalid_Header                =>
            return "invalid zlib header";

         when Unsupported_Method            =>
            return "unsupported compression method";

         when Unsupported_Preset_Dictionary =>
            return "unsupported preset dictionary";

         when Invalid_Checksum              =>
            return "invalid checksum";

         when Invalid_Block_Type            =>
            return "invalid or unsupported Deflate block type";

         when Invalid_Stored_Block          =>
            return "invalid stored Deflate block";

         when Invalid_Huffman_Code          =>
            return "invalid Huffman code";

         when Invalid_Distance              =>
            return "invalid LZ77 distance";

         when Unexpected_End_Of_Input       =>
            return "unexpected end of input";

         when Input_File_Error              =>
            return "input file error";

         when Output_File_Error             =>
            return "output file error";

         when Insufficient_Memory           =>
            return "insufficient memory for the decoded result";

         when Password_Required             =>
            return "password required";

         when Invalid_Password              =>
            return "invalid password";

         when Cancelled                     =>
            return "cancelled";
      end case;
   end Status_Image;

   function Inflate_Internal
     (Input          : Byte_Array;
      Header         : Header_Type;
      GZip_Mode      : GZip_Member_Mode;
      Status         : out Status_Code;
      Dictionary     : Byte_Array;
      Use_Dictionary : Boolean;
      Require_All_Input : Boolean := False;
      Extra_Input_Status : Status_Code := Invalid_Header;
      Max_Output_Bytes : Natural := Natural'Last) return Byte_Array
   is
      Filter        : Filter_Type;
      Output        : Byte_Vectors.Vector;
      In_Buffer : constant Ada.Streams.Stream_Element_Array (1 .. Stream_Element_Offset (Input'Length))
        with Import, Address => Input'Address;
      Next_Input    : Ada.Streams.Stream_Element_Offset := In_Buffer'First;
      Out_Buffer    : Ada.Streams.Stream_Element_Array (1 .. 32_768);
      In_Last       : Ada.Streams.Stream_Element_Offset;
      Out_Last      : Ada.Streams.Stream_Element_Offset;
      Finished      : Boolean := False;
      Made_Progress : Boolean;
      Output_Exceeded : exception;

      --  Request one detection byte beyond the remaining allowance. Even
      --  at the exact limit, the decoder must still verify the trailer.
      function Chunk_Last return Stream_Element_Offset is
         Left : constant Natural := Max_Output_Bytes - Natural (Output.Length);
      begin
         return (if Left >= Out_Buffer'Length then Out_Buffer'Last else Stream_Element_Offset (Left + 1));
      end Chunk_Last;

      procedure Append_Output
        (Buffer : Ada.Streams.Stream_Element_Array;
         Last   : Ada.Streams.Stream_Element_Offset)
      is
         Count : constant Natural := Produced (Buffer, Last);
      begin
         if Count > Max_Output_Bytes - Natural (Output.Length) then
            raise Output_Exceeded;
         elsif Count = 0 then
            return;
         end if;

         for I in
           Buffer'First
           .. Buffer'First + Ada.Streams.Stream_Element_Offset (Count) - 1
         loop
            Output.Append (Byte (Buffer (I)));
         end loop;
      end Append_Output;

      function Empty_Result return Byte_Array is
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
      begin
         return Empty;
      end Empty_Result;
   begin
      Status := Ok;
      Inflate_Init
        (Filter => Filter, Header => Header, GZip_Mode => GZip_Mode);

      if Use_Dictionary then
         Inflate_Set_Dictionary (Filter, Dictionary);
      end if;

      while not Finished loop
         Made_Progress := False;

         if In_Buffer'Length > 0 and then Next_Input <= In_Buffer'Last then
            declare
               Before_Input : constant Ada.Streams.Stream_Element_Offset :=
                 Next_Input;
               Before_Count : constant Ada.Containers.Count_Type :=
                 Output.Length;
            begin
               Translate
                 (Filter   => Filter,
                  In_Data  => In_Buffer (Next_Input .. In_Buffer'Last),
                  In_Last  => In_Last,
                  Out_Data => Out_Buffer (1 .. Chunk_Last),
                  Out_Last => Out_Last,
                  Flush    => No_Flush);

               Append_Output (Out_Buffer, Out_Last);

               if In_Last >= Before_Input then
                  Next_Input := In_Last + 1;
                  Made_Progress := True;
               end if;

               if Output.Length /= Before_Count then
                  Made_Progress := True;
               end if;
            end;
         else
            declare
               Before_Count : constant Ada.Containers.Count_Type :=
                 Output.Length;
            begin
               Flush
                 (Filter   => Filter,
                  Out_Data => Out_Buffer (1 .. Chunk_Last),
                  Out_Last => Out_Last,
                  Flush    => Finish);

               Append_Output (Out_Buffer, Out_Last);

               if Output.Length /= Before_Count then
                  Made_Progress := True;
               end if;
            end;
         end if;

         Finished := Stream_End (Filter);

         if not Finished and then not Made_Progress then
            Filter.Last_Status := Unexpected_End_Of_Input;
            raise Zlib_Error;
         end if;
      end loop;

      if Header = Zlib.GZip
        and then GZip_Mode = Single_Member
        and then In_Buffer'Length > 0
        and then Next_Input <= In_Buffer'Last
      then
         Close (Filter, Ignore_Error => True);
         Status := Invalid_Header;
         return To_Byte_Array (Output);
      end if;

      if Require_All_Input
        and then In_Buffer'Length > 0
        and then Next_Input <= In_Buffer'Last
      then
         Close (Filter, Ignore_Error => True);
         Status := Extra_Input_Status;
         return To_Byte_Array (Output);
      end if;

      Close (Filter, Ignore_Error => True);
      Status := Ok;
      return To_Byte_Array (Output);

   exception
      when Zlib_Error =>
         Status := Filter.Last_Status;
         if Status = Ok then
            Status := Unexpected_End_Of_Input;
         end if;

         if Is_Open (Filter) then
            Close (Filter, Ignore_Error => True);
         end if;

         return To_Byte_Array (Output);

      when Status_Error =>
         Status := Unexpected_End_Of_Input;
         if Is_Open (Filter) then
            Close (Filter, Ignore_Error => True);
         end if;
         return Empty_Result;

      --  Running out of room for the decoded result says nothing about the
      --  input, so it must not be reported as a truncated stream. Empty_Result
      --  is returned rather than To_Byte_Array (Output) because materializing
      --  Output is exactly what failed.
      when Output_Exceeded | Storage_Error =>
         Status := Insufficient_Memory;
         if Is_Open (Filter) then
            Close (Filter, Ignore_Error => True);
         end if;
         return Empty_Result;

      when others =>
         Status := Unexpected_End_Of_Input;
         if Is_Open (Filter) then
            Close (Filter, Ignore_Error => True);
         end if;
         return Empty_Result;
   end Inflate_Internal;

   function Inflate
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      return Inflate_Auto (Input, Status);
   end Inflate;

   function Inflate_With_Header
     (Input : Byte_Array; Header : Header_Type; Status : out Status_Code)
      return Byte_Array is
   begin
      if Header = Default then
         return Inflate_Auto (Input, Status);
      end if;

      declare
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
         Mode  : constant GZip_Member_Mode :=
           (if Header = GZip then Multi_Member else Single_Member);
      begin
         return
           Inflate_Internal
             (Input, Header, Mode, Status, Empty, False);
      end;
   end Inflate_With_Header;

   function Inflate_Limited
     (Input            : Byte_Array;
      Header           : Header_Type;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array
   is
      Empty    : constant Byte_Array (1 .. 0) := [others => 0];
      Selected : constant Header_Type :=
        (if Header /= Default then Header
         elsif Looks_Like_Zlib_Header (Input) then Zlib_Header
         elsif Looks_Like_GZip_Header (Input) then GZip
         else Raw_Deflate);
   begin
      return
        Inflate_Internal
          (Input, Selected, Multi_Member, Status, Empty, False,
           Max_Output_Bytes => Max_Output_Bytes);
   end Inflate_Limited;

   function Inflate_Auto
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      if Looks_Like_Zlib_Header (Input) then
         --  A whole stream, decoded at once; one the fast decoder declines
         --  -- a dictionary, bytes after it, anything wrong -- by the
         --  streaming decoder, which says what.
         begin
            declare
               Done : Boolean;
               Buffer : Heap_Bytes.Holder;
               Length : Natural;
            begin
               Zlib.Fast_Inflate.Decode_Zlib (Input, Buffer, Length, Done);
               if Done then
                  Status := Ok;
                  return Result : Byte_Array (1 .. Length) do
                     Result := Buffer.Data (0 .. Length - 1);
                  end return;
               end if;
            end;
         exception
            --  Too large to hold here: the streaming decoder says so.
            when Storage_Error =>
               null;
         end;
         return Inflate_With_Header (Input, Zlib_Header, Status);
      elsif Looks_Like_GZip_Header (Input) then
         return Inflate_With_Header (Input, GZip, Multi_Member, Status);
      else
         return Inflate_Raw (Input, Status);
      end if;
   end Inflate_Auto;

   function Inflate_Raw
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      return
        Inflate_With_Header
          (Input => Input, Header => Raw_Deflate, Status => Status);
   end Inflate_Raw;

   function Inflate_Raw_Exact
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      declare
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
      begin
         return
           Inflate_Internal
             (Input              => Input,
              Header             => Raw_Deflate,
              GZip_Mode          => Single_Member,
              Status             => Status,
              Dictionary         => Empty,
              Use_Dictionary     => False,
              Require_All_Input  => True,
              Extra_Input_Status => Unsupported_Method);
      end;
   end Inflate_Raw_Exact;

   function Inflate_With_Header
     (Input     : Byte_Array;
      Header    : Header_Type;
      GZip_Mode : GZip_Member_Mode;
      Status    : out Status_Code) return Byte_Array is
   begin
      if Header = Default then
         if Looks_Like_Zlib_Header (Input) then
            return Inflate_With_Header (Input, Zlib_Header, GZip_Mode, Status);
         elsif Looks_Like_GZip_Header (Input) then
            return Inflate_With_Header (Input, GZip, GZip_Mode, Status);
         else
            return Inflate_With_Header (Input, Raw_Deflate, GZip_Mode, Status);
         end if;
      end if;

      declare
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
      begin
         return
           Inflate_Internal (Input, Header, GZip_Mode, Status, Empty, False);
      end;
   end Inflate_With_Header;

   function Inflate_With_Dictionary
     (Input : Byte_Array; Dictionary : Byte_Array; Status : out Status_Code)
      return Byte_Array is
   begin
      return
        Inflate_Internal
          (Input          => Input,
           Header         => Zlib_Header,
           GZip_Mode      => Single_Member,
           Status         => Status,
           Dictionary     => Dictionary,
           Use_Dictionary => True);
   end Inflate_With_Dictionary;

   function Read_File
     (Path : String; Status : out Status_Code) return Byte_Array
   is
      File : SIO.File_Type;
   begin
      if not Zlib.Native_Files.Exists (Path) then
         Status := Input_File_Error;
         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
      end if;

      Zlib.Native_Files.Open (File, SIO.In_File, Path, Form => "shared=no");

      declare
         Size : constant Natural := Natural (SIO.Size (File));
      begin
         if Size = 0 then
            SIO.Close (File);
            Status := Ok;

            declare
               Empty : constant Byte_Array (1 .. 0) := [others => 0];
            begin
               return Empty;
            end;
         end if;

         --  Read straight into the result through a small window. Holding a
         --  whole second copy of the file in a Stream_Element_Array first,
         --  which is what this used to do, doubled the memory every whole-file
         --  helper needs.
         declare
            Result_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Size);
            Result : Byte_Array renames Result_Store.Data.all;
            Window : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (64 * 1024);
            Chunk : Ada.Streams.Stream_Element_Array renames Window.Data.all;
            Last   : Ada.Streams.Stream_Element_Offset;
            Filled : Natural := 0;
         begin
            while Filled < Size loop
               SIO.Read (File, Chunk, Last);
               exit when Last < Chunk'First;

               for I in Chunk'First .. Last loop
                  exit when Filled = Size;
                  Filled := Filled + 1;
                  Result (Filled) := Byte (Chunk (I));
               end loop;
            end loop;
            SIO.Close (File);

            if Filled /= Size then
               Status := Input_File_Error;
               declare
                  Empty : constant Byte_Array (1 .. 0) := [others => 0];
               begin
                  return Empty;
               end;
            end if;

            Status := Ok;
            return Result;
         end;
      end;

   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;

         Status := Insufficient_Memory;

         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
      when others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;

         Status := Input_File_Error;

         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
   end Read_File;

   function LZ4
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) return Byte_Array is
   begin
      return LZ4_Decoder.Decode (Input, Max_Output_Bytes, Status, Preset, Dictionary_ID);
   end LZ4;

   procedure LZ4_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) renames
       LZ4_Decoder.Decode_Stream;

   procedure Brotli_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code) renames
       Brotli_Decoder.Decode_Stream;

   procedure BZip2_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code) renames
       BZip2_Decoder.Decode_Stream;

   function Brotli
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last) return Byte_Array is
   begin
      return Zlib.Brotli_Decoder.Decode (Input, Max_Output_Bytes, Status);
   end Brotli;

   procedure LZMA_Alone_Compress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code) is
      Bad_Count : exception;
      procedure Supply (Data : out Byte_Array; Count : out Natural) is
      begin
         Read (Data, Count);
         if Count > Data'Length then
            raise Bad_Count;
         end if;
      end Supply;
      procedure Emit (Data : Byte_Array) is
      begin
         if Data'Length > 0 then
            Write (Data);
         end if;
      end Emit;
   begin
      Write ([LZMA_Core.Default_Props, 0, 0, 1, 0, 255, 255, 255, 255, 255, 255, 255, 255]);
      LZMA_Encoder.Encode_ZIP (Supply'Access, Emit'Access, Include_Header => False, End_Marker => True);
      Status := Ok;
   exception
      when Bad_Count => Status := Input_File_Error;
      when Storage_Error => Status := Insufficient_Memory;
   end LZMA_Alone_Compress_Stream;

   function LZMA_Alone_Compress (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
      Output : Byte_Vectors.Vector;
      Offset : Natural := 0;
      Size : Interfaces.Unsigned_64 := Input'Length;
      procedure Read (Data : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Data'Length, Input'Length - Offset);
         if Count > 0 then
            Data (Data'First .. Data'First + Count - 1) :=
              Input (Input'First + Offset .. Input'First + Offset + (Count - 1));
            Offset := Offset + Count;
         end if;
      end Read;
      procedure Write (Data : Byte_Array) is
      begin
         if Data'Length > Natural'Last - Natural (Output.Length) then
            raise Storage_Error;
         end if;
         for B of Data loop
            Output.Append (B);
         end loop;
      end Write;
   begin
      Write ([LZMA_Core.Default_Props, 0, 0, 1, 0]);
      for I in 1 .. 8 loop
         Output.Append (Byte (Size and 255));
         Size := Interfaces.Shift_Right (Size, 8);
      end loop;
      LZMA_Encoder.Encode_ZIP (Read'Access, Write'Access, Include_Header => False);
      Status := Ok;
      return To_Byte_Array (Output);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [];
   end LZMA_Alone_Compress;

   procedure LZMA_Alone_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Window_Bytes : Natural := Natural'Last) renames LZMA_Decoder.Decode_Alone_Stream;

   function LZMA_Alone
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last) return Byte_Array is
      Offset : Natural := 0;
      Total : Interfaces.Unsigned_64;
      Output : Byte_Vectors.Vector;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Input'Length - Offset);
         if Count > 0 then
            Bytes (Bytes'First .. Bytes'First + Count - 1) :=
              Input (Input'First + Offset .. Input'First + Offset + Count - 1);
            Offset := Offset + Count;
         end if;
      end Read;
      procedure Consume (Bytes : Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
      begin
         for B of Bytes loop
            Output.Append (B);
         end loop;
      end Consume;
   begin
      LZMA_Alone_Decompress_Stream (Read'Access, Consume'Access, Max_Output_Bytes, Total, Status);
      if Status /= Ok then
         return [];
      end if;
      return To_Byte_Array (Output);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [];
   end LZMA_Alone;

   --  Archive writers read a link's own text, including for dangling
   --  links. Ordinary compression APIs keep their file-stream semantics.
   procedure BZip2_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code) is
   begin
      BZip2_File_To_Consumer (Input_Path, Max_Input_Bytes, Natural'Last, Consumer, Decoded_Size, Status);
   end BZip2_File_To_Consumer;

   overriding procedure Adjust (Dictionaries : in out Zstd_Dictionary_Set) is
   begin
      Zstd_Dictionaries.Retain (Dictionaries);
   end Adjust;

   overriding procedure Finalize (Dictionaries : in out Zstd_Dictionary_Set) is
   begin
      Zstd_Dictionaries.Release (Dictionaries);
   end Finalize;

   procedure Zstd_Add_Dictionary
     (Dictionaries : in out Zstd_Dictionary_Set; Dictionary : Byte_Array; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
     renames Zstd_Dictionaries.Add;

   procedure Zstd_Inspect
     (Input : Byte_Array;
      Info : out Zstd_Frame_Info;
      Status : out Status_Code;
      Magicless : Boolean := False;
      Header_Only : Boolean := False)
     renames Zstd_Decoder.Inspect;

   function Zstd_Compress_Bound
     (Input_Size : Interfaces.Unsigned_64;
      Workers : Zstd_Workers := 1;
      Frame_Size : Positive := 1_048_576;
      Seekable : Boolean := False;
      Single_Frame : Boolean := False) return Interfaces.Unsigned_64
   is
      subtype U64 is Interfaces.Unsigned_64;
      Frames : constant U64 :=
        (if (Workers = 1 and then not Seekable) or else Single_Frame or else Input_Size = 0 then 1
         else 1 + (Input_Size - 1) / U64 (Frame_Size));
      --  Per frame allow eighteen header bytes, four checksum bytes and an
      --  additional block header for a partial or empty final block.
      Fixed : constant U64 := (if Seekable then 17 else 0);
      Each : constant U64 := (if Seekable then 37 elsif Single_Frame then 28 else 25);
      Headers : constant U64 := 3 * (Input_Size / 131_072);
   begin
      if Input_Size > U64'Last - Fixed - Headers
        or else Frames > (U64'Last - Fixed - Headers - Input_Size) / Each
      then
         return U64'Last;
      end if;
      return Input_Size + Fixed + Headers + Frames * Each;
   end Zstd_Compress_Bound;

   function Zstd_Compress
     (Input : Byte_Array;
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Frame_Size : Positive := 1_048_576;
      Seekable : Boolean := False;
      Options : Zstd_Options := (others => <>)) return Byte_Array
     renames Zstd_Frames.Zstd_Compress;

   function Zstd_Decompress
     (Input : Byte_Array;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Options : Zstd_Options := (others => <>)) return Byte_Array is
   begin
      if Workers > 1 and then Options.Max_CPU_Time <= 0.0 then
         return Zstd_Frames.Parallel_Decode (Input, Status, Max_Output_Bytes, Max_Window_Bytes,
                                             Dictionary, Workers, Options);
      end if;
      return Zstd_Decoder.Decode (Input, Status, Max_Output_Bytes, Max_Window_Bytes, Dictionary, Options);
   end Zstd_Decompress;

   function Zstd_Read_Range
     (Input : Byte_Array;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array
     renames Zstd_Frames.Zstd_Read_Range;

   function Zstd_Read_File_Range
     (Input_Path : String;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array
     renames Zstd_Frames.Zstd_Read_File_Range;

   procedure Zstd_Open_Index
     (Index : in out Zstd_Seek_Index; Input_Path : String; Status : out Status_Code;
      Options : Zstd_Options := (others => <>))
     renames Zstd_Frames.Zstd_Open_Index;

   function Zstd_Read_Indexed
     (Index : in out Zstd_Seek_Index;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array
     renames Zstd_Frames.Zstd_Read_Indexed;

   procedure Zstd_Close_Index (Index : in out Zstd_Seek_Index)
     renames Zstd_Frames.Zstd_Close_Index;

   overriding procedure Finalize (Index : in out Zstd_Seek_Index) is
   begin
      Zstd_Close_Index (Index);
   end Finalize;

   procedure Zstd_Prepare
     (Workspace : in out Zstd_Workspace; Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
     renames Zstd_Workspaces.Zstd_Prepare;

   procedure Zstd_Compress_Stream
     (Workspace : in out Zstd_Workspace;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Level : Zstd_Level := 3;
      Options : Zstd_Options := (others => <>))
     renames Zstd_Workspaces.Zstd_Compress_Stream;

   procedure Zstd_Decompress_Stream
     (Workspace : in out Zstd_Workspace;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>))
     renames Zstd_Workspaces.Zstd_Decompress_Stream;

   procedure Zstd_Compress_Into
     (Workspace : in out Zstd_Workspace;
      Input : Byte_Array;
      Output : out Byte_Array;
      Produced : out Natural;
      Status : out Status_Code;
      Checksum : Boolean := True;
      Magicless : Boolean := False;
      Level : Zstd_Level := 3;
      Options : Zstd_Options := (others => <>))
     renames Zstd_Workspaces.Zstd_Compress_Into;

   procedure Zstd_Decompress_Into
     (Workspace : in out Zstd_Workspace;
      Input : Byte_Array;
      Output : out Byte_Array;
      Produced : out Natural;
      Status : out Status_Code;
      Options : Zstd_Options := (others => <>))
     renames Zstd_Workspaces.Zstd_Decompress_Into;

   procedure Zstd_Compress_Arena
     (Input : Byte_Array; Output : out Byte_Array; Arena : in out Byte_Array;
      Produced : out Natural; Status : out Status_Code)
     renames Zstd_Arenas.Zstd_Compress_Arena;

   procedure Zstd_Decompress_Arena
     (Input : Byte_Array; Output : out Byte_Array; Arena : aliased in out Byte_Array;
      Produced : out Natural; Status : out Status_Code; Options : Zstd_Options := (others => <>))
     renames Zstd_Decoder.Zstd_Decompress_Arena;

   procedure Zstd_Release (Workspace : in out Zstd_Workspace)
     renames Zstd_Workspaces.Zstd_Release;

   overriding procedure Finalize (Workspace : in out Zstd_Workspace) is
   begin
      Zstd_Release (Workspace);
   end Finalize;

   function Zstd_Train_Dictionary
     (Samples : Byte_Array;
      Content_Size : Positive;
      Status : out Status_Code;
      Sample_Sizes : Zstd_Sample_Sizes := [];
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last) return Byte_Array
   is
   begin
      return Zstd_Dictionaries.Train (Samples, Content_Size, Status, Sample_Sizes, Max_Memory_Bytes);
   end Zstd_Train_Dictionary;

   function Zstd_Optimize_Dictionary
     (Samples, Validation : Byte_Array; Content_Size : Positive; Report : out Zstd_Training_Report;
      Status : out Status_Code; Sample_Sizes : Zstd_Sample_Sizes := []) return Byte_Array
   is
      Best : Heap_Bytes.Holder;
      Sizes : constant array (1 .. 4) of Positive := [64, 128, 256, 512];
   begin
      Report := (others => <>);
      if Validation'Length = 0 then
         Status := Invalid_Header;
         return [];
      end if;
      Report.Baseline_Bytes := Zstd_Compress (Validation, Status)'Length;
      if Status /= Ok then
         return [];
      end if;
      for Size of Sizes loop
         declare
            Dict : constant Byte_Array :=
              Zstd_Dictionaries.Train (Samples, Content_Size, Status, Sample_Sizes, Segment_Size => Size);
         begin
            if Status /= Ok then
               return [];
            end if;
            for Policy in Zstd_Greedy .. Zstd_Optimal loop
               declare
                  N : constant Natural := Zstd_Compress
                    (Validation, Status, Dictionary => Dict, Options => (Strategy => Policy, others => <>))'Length;
               begin
                  if Status /= Ok then
                     return [];
                  end if;
                  if Report.Encoded_Bytes = 0 or else N < Report.Encoded_Bytes then
                     Report.Encoded_Bytes := N;
                     Report.Strategy := Policy;
                     Report.Segment_Bytes := Size;
                     Heap_Bytes.Allocate (Best, Dict'Length);
                     Best.Data.all := Dict;
                  end if;
               end;
            end loop;
         end;
      end loop;
      return Best.Data.all;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [];
   end Zstd_Optimize_Dictionary;

   procedure Zstd_Submit
     (Job : in out Zstd_Async; Mode : Zstd_Mode; Input : Byte_Array;
      Level : Zstd_Level := 3; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>))
     renames Zstd_Jobs.Zstd_Submit;
   function Zstd_Ready (Job : Zstd_Async) return Boolean
     renames Zstd_Jobs.Zstd_Ready;
   function Zstd_Wait (Job : in out Zstd_Async; Status : out Status_Code) return Byte_Array
     renames Zstd_Jobs.Zstd_Wait;

   overriding procedure Finalize (Job : in out Zstd_Async) is
   begin
      Zstd_Jobs.Close (Job);
   end Finalize;

   procedure Zstd_Init
     (Filter : in out Zstd_Filter;
      Mode : Zstd_Mode;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>))
     renames Zstd_Filters.Zstd_Init;

   procedure Zstd_Translate
     (Filter : in out Zstd_Filter;
      Input : Byte_Array;
      Consumed : out Natural;
      Output : out Byte_Array;
      Produced : out Natural;
      Flush : Flush_Mode := No_Flush)
   is
      From : constant Natural := Filter.Next;
   begin
      --  Only a partial drain can skip the session. The last bytes
      --  may complete a frame or leave room for the next input field.
      if Filter.Stop - From > Output'Length then
         Consumed := 0;
         Produced := Output'Length;
         if Produced > 0 then
            declare
               --  From .. Last - 1 is inside the committed history
               --  slice. Each copy is also bounded by the output length.
               pragma Suppress (Index_Check);
               pragma Suppress (Overflow_Check);
               pragma Suppress (Range_Check);
               pragma Suppress (Length_Check);
               Last : constant Natural := From + Produced;
            begin
               if Produced = 1 then
                  Output (Output'First) := Filter.History (From);
               elsif Produced in 4 .. 8 then
                  --  Overlapping moves write the same bytes twice.
                  Output (Output'First .. Output'First + 3) := Filter.History (From .. From + 3);
                  Output (Output'Last - 3 .. Output'Last) := Filter.History (Last - 4 .. Last - 1);
               else
                  Output := Filter.History (From .. Last - 1);
               end if;
               Filter.Next := Last;
            end;
         end if;
      else
         Zstd_Filters.Zstd_Translate (Filter, Input, Consumed, Output, Produced, Flush);
      end if;
   end Zstd_Translate;

   procedure Zstd_Flush
     (Filter : in out Zstd_Filter;
      Output : out Byte_Array;
      Produced : out Natural;
      Flush : Flush_Mode := Finish)
   is
      Consumed : Natural;
   begin
      Zstd_Translate (Filter, [1 .. 0 => 0], Consumed, Output, Produced, Flush);
   end Zstd_Flush;

   procedure Zstd_Close
     (Filter : in out Zstd_Filter;
      Ignore_Error : Boolean := False)
     renames Zstd_Filters.Zstd_Close;

   overriding procedure Finalize (Filter : in out Zstd_Filter) is
   begin
      Zstd_Close (Filter, Ignore_Error => True);
   end Finalize;

   procedure Zstd_Compress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>))
   is
      Status : Status_Code;
   begin
      Zstd_Encoder.Encode_Stream (Read, Write, Status, Level, Dictionary, Options);
      if Status /= Ok then
         raise Zlib_Error with Status'Image;
      end if;
   end Zstd_Compress_Stream;

   procedure Zstd_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>))
   is
      Status : Status_Code;
   begin
      Zstd_Frames.Decode_Stream (Read, Consumer, Max_Window_Bytes, Status, Max_Output_Bytes, Dictionary, Options);
      if Status /= Ok then
         raise Zlib_Error with Status'Image;
      end if;
   end Zstd_Decompress_Stream;

   type Codec_Input is new Ada.Finalization.Limited_Controlled with record
      File : SIO.File_Type;
      Remaining : Interfaces.Unsigned_64;
   end record;

   overriding procedure Finalize (Input : in out Codec_Input) is
   begin
      if SIO.Is_Open (Input.File) then
         SIO.Close (Input.File);
      end if;
   end Finalize;

   procedure Open_Codec_Input (Input : in out Codec_Input; Path : String; Limit : Interfaces.Unsigned_64) is
   begin
      Zlib.Native_Files.Open (Input.File, SIO.In_File, Path);
      if Interfaces.Unsigned_64 (SIO.Size (Input.File)) > Limit then
         raise SIO.Data_Error;
      end if;
      Input.Remaining := Limit;
   end Open_Codec_Input;

   procedure Read_Codec_Input
     (Input : in out Codec_Input; Bytes : out Byte_Array; Count : out Natural; Read_Limit : Positive := 32_768)
   is
      --  Read directly into the caller's chunk, keeping the per-read cap.
      pragma Compile_Time_Error
        (Byte_Array'Component_Size /= Stream_Element_Array'Component_Size
         or else Byte_Array'Alignment < Stream_Element_Array'Alignment,
         "incompatible byte and stream element arrays");
      Data : Stream_Element_Array (1 .. Stream_Element_Offset (Natural'Min (Bytes'Length, Read_Limit)))
        with Import, Address => Bytes'Address;
      Last : Stream_Element_Offset;
   begin
      SIO.Read (Input.File, Data, Last);
      Count := Natural (Last);
      if Interfaces.Unsigned_64 (Count) > Input.Remaining then
         raise SIO.Data_Error;
      end if;
      Input.Remaining := Input.Remaining - Interfaces.Unsigned_64 (Count);
   end Read_Codec_Input;

   package Archive_IO renames Interfaces.C_Streams;
   type Archive_Input is new Ada.Finalization.Limited_Controlled with record
      Stream : Archive_IO.FILEs := Archive_IO.NULL_Stream;
      Link : Heap_Bytes.Holder;
      Next : Natural := 0;
      Open : Boolean := False;
   end record;

   overriding procedure Finalize (Input : in out Archive_Input) is
      Handle : constant Archive_IO.FILEs := Input.Stream;
   begin
      Input.Stream := Archive_IO.NULL_Stream;
      if Handle /= Archive_IO.NULL_Stream and then Archive_IO.fclose (Handle) /= 0 then
         null;
      end if;
   end Finalize;

   procedure Open_Archive_Input (Input : in out Archive_Input; Path : String) is
   begin
      if Native_Files.Is_Link (Path) then
         Input.Link.Data := new Byte_Array'(Native_Files.Link_Data (Path));
         Input.Next := Input.Link.Data'First;
      else
         Input.Stream := Native_Files.Open_Reader (Path);
      end if;
      Input.Open := True;
   end Open_Archive_Input;

   procedure Close_Archive_Input (Input : in out Archive_Input) is
   begin
      Finalize (Input);
      Heap_Bytes.Finalize (Input.Link);
      Input.Open := False;
   end Close_Archive_Input;

   procedure Read_Archive_Input (Input : in out Archive_Input; Data : out Byte_Array; Count : out Natural) is
      use type Heap_Bytes.Byte_Array_Access;
   begin
      if Input.Link.Data = null then
         declare
            N : constant Natural := Natural'Min (Data'Length, 65_536);
         begin
            Count := Natural (Archive_IO.fread (Data'Address, 1, Archive_IO.size_t (N), Input.Stream));
            if Archive_IO.ferror (Input.Stream) /= 0 then
               raise SIO.Device_Error;
            end if;
         end;
      else
         Count := Natural'Min (Data'Length, Input.Link.Data'Last - Input.Next + 1);
         if Count > 0 then
            Data (Data'First .. Data'First + Count - 1) := Input.Link.Data (Input.Next .. Input.Next + Count - 1);
            Input.Next := Input.Next + Count;
         end if;
      end if;
   end Read_Archive_Input;

   procedure BZip2_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Max_Output_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code) is
      Input : Codec_Input;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Read_Codec_Input (Input, Bytes, Count);
      end Read;
   begin
      Decoded_Size := 0;
      Open_Codec_Input (Input, Input_Path, Interfaces.Unsigned_64 (Max_Input_Bytes));
      BZip2_Decoder.Decode_Stream (Read'Access, Consumer, Max_Output_Bytes, Decoded_Size, Status);
      SIO.Close (Input.File);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Input_File_Error;
   end BZip2_File_To_Consumer;

   procedure Deflate_Raw_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code; Workers : Compression_Workers := 1; Mode : Compression_Mode := Auto;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null) is separate;

   procedure Compress_File
     (Format : Stream_Format; Input_Path, Output_Path : String;
      Max_Input_Bytes : Interfaces.Unsigned_64; Status : out Status_Code; Workers : Compression_Workers := 1;
      Options : LZ4_Options := (others => <>); Brotli_Window : Brotli_Window_Log := 16;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>))
   is
      Input : Codec_Input;
      Output : Staged_Output.Staged_File;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Read_Codec_Input (Input, Bytes, Count, 65_536);
      end Read;
      procedure Write (Bytes : Byte_Array) is
      begin
         Staged_Output.Write (Output, Bytes);
      end Write;
   begin
      Open_Codec_Input (Input, Input_Path, Max_Input_Bytes);
      Staged_Output.Create (Output, Output_Path);
      Compress_Stream
        (Format, Read'Access, Write'Access, Status, Workers, Options, Brotli_Window, Preset, Dictionary_ID,
         XZ_Settings, XZ_Block_Bytes, Tuning, Filters, Check, Store_Sizes, Progress, Profile);
      SIO.Close (Input.File);
      if Status = Ok then
         Staged_Output.Commit (Output);
      end if;
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when Staged_Output.Output_Failed => Status := Output_File_Error;
      when others => Status := Input_File_Error;
   end Compress_File;

   function LZ4_Compress
     (Input : Byte_Array; Status : out Status_Code; Options : LZ4_Options := (others => <>);
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) return Byte_Array is
     (Stream_Encoders.Encode_Array
        (LZ4_Frame, Input, Status, Options, Preset => Preset, Dictionary_ID => Dictionary_ID));

   function Brotli_Compress
     (Input : Byte_Array; Status : out Status_Code; Brotli_Window : Brotli_Window_Log := 16) return Byte_Array is
     (Stream_Encoders.Encode_Array (Brotli_Stream, Input, Status, Brotli_Window => Brotli_Window));

   procedure Zstd_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code)
   is
   begin
      Zstd_File_To_Consumer_64
        (Input_Path, Interfaces.Unsigned_64 (Max_Input_Bytes), Consumer, Decoded_Size, Status);
   end Zstd_File_To_Consumer;

   procedure Zstd_File_To_Consumer_64
     (Input_Path : String;
      Max_Input_Bytes : Interfaces.Unsigned_64;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Decoded_Size : out Interfaces.Unsigned_64;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>))
   is
      Input : Codec_Input;

      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         --  A complete compressed block can include four checksum bytes.
         Read_Codec_Input (Input, Bytes, Count, Read_Limit => 131_072 + 4);
      end Read;

      procedure Deliver (Bytes : Byte_Array; Continue : in out Boolean) is
      begin
         Consumer (Bytes, Continue);
         Decoded_Size := Decoded_Size + Interfaces.Unsigned_64 (Bytes'Length);
      end Deliver;
   begin
      Decoded_Size := 0;
      Open_Codec_Input (Input, Input_Path, Max_Input_Bytes);
      Zlib.Zstd_Frames.Decode_Stream (Read'Access, Deliver'Access, Max_Window_Bytes, Status,
                                       Max_Output_Bytes, Dictionary, Options);
      SIO.Close (Input.File);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Input_File_Error;
   end Zstd_File_To_Consumer_64;

   procedure XZ_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Max_Output_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) is
      Input : Codec_Input;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Read_Codec_Input (Input, Bytes, Count);
      end Read;
   begin
      Decoded_Size := 0;
      Open_Codec_Input (Input, Input_Path, Interfaces.Unsigned_64 (Max_Input_Bytes));
      XZ_Decompress_Stream (Read'Access, Consumer, Max_Output_Bytes, Decoded_Size, Status, Progress => Progress);
      SIO.Close (Input.File);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Input_File_Error;
   end XZ_File_To_Consumer;

   procedure XZ_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) is
   begin
      XZ_File_To_Consumer (Input_Path, Max_Input_Bytes, Natural'Last, Consumer, Decoded_Size, Status, Progress);
   end XZ_File_To_Consumer;

   procedure LZ4_File_To_Consumer
     (Input_Path        : String;
      Max_Input_Bytes   : Natural;
      Max_Output_Bytes  : Natural;
      Consumer          : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size      : out Interfaces.Unsigned_64;
      Status            : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) is
      Input : Codec_Input;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Read_Codec_Input (Input, Bytes, Count);
      end Read;
   begin
      Decoded_Size := 0;
      Open_Codec_Input (Input, Input_Path, Interfaces.Unsigned_64 (Max_Input_Bytes));
      LZ4_Decoder.Decode_Stream
        (Read'Access, Consumer, Max_Output_Bytes, Decoded_Size, Status, Preset, Dictionary_ID);
      SIO.Close (Input.File);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Input_File_Error;
   end LZ4_File_To_Consumer;

   procedure LZMA_Alone_File_To_Consumer
     (Input_Path        : String;
      Max_Input_Bytes   : Natural;
      Max_Output_Bytes  : Natural;
      Consumer          : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size      : out Interfaces.Unsigned_64;
      Status            : out Status_Code) is
      Input : Codec_Input;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Read_Codec_Input (Input, Bytes, Count);
      end Read;
   begin
      Decoded_Size := 0;
      Open_Codec_Input (Input, Input_Path, Interfaces.Unsigned_64 (Max_Input_Bytes));
      LZMA_Alone_Decompress_Stream (Read'Access, Consumer, Max_Output_Bytes, Decoded_Size, Status);
      SIO.Close (Input.File);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Input_File_Error;
   end LZMA_Alone_File_To_Consumer;

   procedure BZip2_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Status_Code) is
   begin
      Compress_File (BZip2_Stream, Input_Path, Output_Path, Interfaces.Unsigned_64 (Max_Input_Bytes), Status);
   end BZip2_File;

   procedure Zstd_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Status_Code)
   is
   begin
      Zstd_File_64 (Input_Path, Output_Path, Interfaces.Unsigned_64 (Max_Input_Bytes), Status);
   end Zstd_File;

   procedure Zstd_File_64
     (Input_Path : String;
      Output_Path : String;
      Max_Input_Bytes : Interfaces.Unsigned_64;
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Frame_Size : Positive := 1_048_576;
      Seekable : Boolean := False;
      Options : Zstd_Options := (others => <>))
   is
      Input : Codec_Input;
      Output : Zlib.Staged_Output.Staged_File;

      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Read_Codec_Input (Input, Bytes, Count);
      end Read;

      procedure Write (Bytes : Byte_Array) is
      begin
         Zlib.Staged_Output.Write (Output, Bytes);
      end Write;
   begin
      Open_Codec_Input (Input, Input_Path, Max_Input_Bytes);
      Zlib.Staged_Output.Create (Output, Output_Path);
      if Workers = 1 and then not Seekable then
         Zlib.Zstd_Encoder.Encode_Stream
           (Read'Access, Write'Access, Status, Level, Dictionary, Options,
            Interfaces.Unsigned_64 (SIO.Size (Input.File)));
      else
         Zstd_Frames.Encode_Frames
           (Interfaces.Unsigned_64 (SIO.Size (Input.File)), Read'Access, Write'Access, Status,
            Level, Dictionary, Workers, Frame_Size, Seekable, Options);
         if Status = Ok and then not SIO.End_Of_File (Input.File) then
            Status := Input_File_Error;
         end if;
      end if;
      SIO.Close (Input.File);
      if Status = Ok then
         Zlib.Staged_Output.Commit (Output);
      end if;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when Zlib.Staged_Output.Output_Failed =>
         Status := Output_File_Error;
      when others =>
         Status := Input_File_Error;
   end Zstd_File_64;

   procedure XZ_LZMA2_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Status_Code;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>)) is
   begin
      Compress_File (XZ_Stream, Input_Path, Output_Path, Interfaces.Unsigned_64 (Max_Input_Bytes), Status,
                     XZ_Settings => XZ_Settings, XZ_Block_Bytes => XZ_Block_Bytes,
                     Tuning => Tuning, Filters => Filters, Check => Check,
                     Store_Sizes => Store_Sizes, Progress => Progress, Profile => Profile);
   end XZ_LZMA2_File;

   --  Write Data to Path through a temporary beside it that is renamed over
   --  Path only once it is complete (Zlib.Staged_Output): a write that fails
   --  -- at create, write, close (a full volume) or rename -- removes the
   --  temporary and leaves whatever was at Path as it was. Data is written a
   --  64 KiB chunk at a time, never copied whole.
   procedure Write_File
     (Path : String; Data : Byte_Array; Status : out Status_Code)
   is
      Output : Zlib.Staged_Output.Staged_File;
   begin
      Zlib.Staged_Output.Create (Output, Path);
      Zlib.Staged_Output.Write (Output, Data);
      Zlib.Staged_Output.Commit (Output);
      Status := Ok;

   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Zlib.Staged_Output.Discard (Output);
         Status := Insufficient_Memory;
      when others =>
         Zlib.Staged_Output.Discard (Output);
         Status := Output_File_Error;
   end Write_File;

   procedure Write_Extracted (Path : String; Data : Byte_Array; Status : out Status_Code) is
      Output : Staged_Output.Staged_File;
   begin
      Staged_Output.Create (Output, Path, Confined => True);
      Staged_Output.Write (Output, Data);
      Staged_Output.Commit (Output);
      Status := Ok;
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when others => Status := Output_File_Error;
   end Write_Extracted;

   function Is_ZIP_External_Method
     (Method : Interfaces.Unsigned_16) return Boolean
     with SPARK_Mode => On
   is
   begin
      return Method = 12
        or else Method = 14
        or else Method = 20
        or else Method = 93
        or else Method = 98;
   end Is_ZIP_External_Method;

   function ZIP_External_Method_Name
     (Method : Interfaces.Unsigned_16) return String
     with SPARK_Mode => On
   is
   begin
      case Method is
         when 12 =>
            return "BZip2";
         when 14 =>
            return "LZMA";
         when 20 | 93 =>
            return "ZSTD";
         when 98 =>
            return "PPMd";
         when others =>
            return "";
      end case;
   end ZIP_External_Method_Name;

   function ZIP_U16_At
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_16;

   function ZIP_U32_At
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_32;

   function ZIP_U64_At
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_64;

   function ZIP_Name_Equals
     (Data       : Byte_Array;
      Name_First : Natural;
      Name_Len   : Natural;
      Name       : String) return Boolean
   is
   begin
      if Name_Len /= Name'Length then
         return False;
      end if;

      for I in 0 .. Name_Len - 1 loop
         if Character'Val (Data (Name_First + I)) /= Name (Name'First + I) then
            return False;
         end if;
      end loop;

      return True;
   exception
      when others =>
         return False;
   end ZIP_Name_Equals;

   function ZIP_Find_Central
     (Archive  : Byte_Array;
      CD_First : out Natural;
      CD_Count : out Natural; Base : access Natural := null) return Boolean;

   type ZIP_Entry_Lookup is (ZIP_Entry_Found, ZIP_Entry_Absent, ZIP_Entry_Damaged);
   --  What a search of a ZIP's central directory for one member found: the
   --  member, a sound directory without it, or a damaged directory.

   --  Find the central-directory record for Entry_Name.
   --
   --  Walks the archive's real central directory -- located through the EOCD
   --  record, or the ZIP64 EOCD when the classic fields are escaped -- for at
   --  most the recorded entry count, and stops at the first record that is
   --  not a central header or runs past the image. The first record whose name
   --  matches wins, as in Extract_ZIP.
   --
   --  A byte scan for the central-header signature is not a substitute: a
   --  Stored member that is itself a ZIP carries central records of its own,
   --  and a scan from the front meets those first, so a same-named inner entry
   --  would be decoded against the outer archive's offsets.
   --
   --  @param Archive_Image The whole ZIP archive.
   --  @param Entry_Name The member name to look for, byte for byte.
   --  @param Record_Pos The index of the record's signature when found.
   --  @return ZIP_Entry_Found when the record was found and lies wholly
   --  inside the image; ZIP_Entry_Absent when the whole directory was walked
   --  (or Entry_Name is empty) without meeting it; ZIP_Entry_Damaged when
   --  there is no end record, or the directory breaks off -- a record cut
   --  short, a wrong signature, a name, extra field or comment running past
   --  the image -- before the member is met, as Extract_ZIP reports it.
   function ZIP_Find_Central_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Record_Pos    : out Natural; Base : access Natural := null) return ZIP_Entry_Lookup
   is
      CD_First : Natural := 0;
      CD_Count : Natural := 0;
      Pos      : Natural;
   begin
      Record_Pos := Archive_Image'First;
      if Entry_Name'Length = 0 then
         return ZIP_Entry_Absent;
      elsif not ZIP_Find_Central (Archive_Image, CD_First, CD_Count, Base) then
         return ZIP_Entry_Damaged;
      end if;

      Pos := CD_First;
      for I in 1 .. CD_Count loop
         if Pos < Archive_Image'First
           or else Pos > Archive_Image'Last - 45
           or else ZIP_U32_At (Archive_Image, Pos) /= 16#0201_4B50#
         then
            return ZIP_Entry_Damaged;
         end if;
         declare
            Name_Len   : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len  : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Cmt_Len    : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Name_First : constant Natural := Pos + 46;
            Record_Len : constant Natural := 46 + Name_Len + Extra_Len + Cmt_Len;
         begin
            if Record_Len - 1 > Archive_Image'Last - Pos then
               return ZIP_Entry_Damaged;
            end if;

            if ZIP_Name_Equals
              (Archive_Image, Name_First, Name_Len, Entry_Name)
            then
               Record_Pos := Pos;
               return ZIP_Entry_Found;
            end if;

            --  The record ends the image: only the last record may.
            if Record_Len > Archive_Image'Last - Pos then
               return (if I = CD_Count then ZIP_Entry_Absent else ZIP_Entry_Damaged);
            end if;
            Pos := Pos + Record_Len;
         end;
      end loop;

      return ZIP_Entry_Absent;
   exception
      when Constraint_Error =>
         return ZIP_Entry_Damaged;
   end ZIP_Find_Central_Entry;

   --  Does this member carry the traditional-encryption flag?
   --
   --  Asked so that a missing password can be reported as a missing password
   --  rather than as an unsupported method. Reads the central directory only.
   function ZIP_Entry_Is_Encrypted
     (Archive_Image : Byte_Array;
      Entry_Name    : String) return Boolean
   is
      Pos : Natural := Archive_Image'First;
   begin
      return ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos) = ZIP_Entry_Found
        and then (ZIP_U16_At (Archive_Image, Pos + 8) and 1) /= 0;
   exception
      when others =>
         return False;
   end ZIP_Entry_Is_Encrypted;

   function Resolve_ZIP64_Central_Fields
     (Data            : Byte_Array;
      Extra_First     : Natural;
      Extra_Len       : Natural;
      Compressed_32   : Interfaces.Unsigned_32;
      Uncompressed_32 : Interfaces.Unsigned_32;
      Local_Offset_32 : Interfaces.Unsigned_32;
      Compressed      : out Interfaces.Unsigned_64;
      Uncompressed    : out Interfaces.Unsigned_64;
      Local_Offset    : out Interfaces.Unsigned_64) return Boolean
   is
      Need_Compressed   : constant Boolean := Compressed_32 = 16#FFFF_FFFF#;
      Need_Uncompressed : constant Boolean := Uncompressed_32 = 16#FFFF_FFFF#;
      Need_Offset       : constant Boolean := Local_Offset_32 = 16#FFFF_FFFF#;
      Extra_After       : constant Natural := Extra_First + Extra_Len;
      Pos               : Natural := Extra_First;
   begin
      Compressed := Interfaces.Unsigned_64 (Compressed_32);
      Uncompressed := Interfaces.Unsigned_64 (Uncompressed_32);
      Local_Offset := Interfaces.Unsigned_64 (Local_Offset_32);

      if not Need_Compressed
        and then not Need_Uncompressed
        and then not Need_Offset
      then
         return True;
      end if;

      if Extra_Len = 0
        or else Extra_First < Data'First
        or else Extra_After - 1 > Data'Last
      then
         return False;
      end if;

      while Pos + 3 < Extra_After loop
         declare
            Header_ID : constant Interfaces.Unsigned_16 := ZIP_U16_At (Data, Pos);
            Field_Len : constant Natural := Natural (ZIP_U16_At (Data, Pos + 2));
            Field     : constant Natural := Pos + 4;
            Field_After : constant Natural := Field + Field_Len;
         begin
            if Field_After > Extra_After then
               return False;
            end if;

            if Header_ID = 16#0001# then
               declare
                  Cursor : Natural := Field;
               begin
                  if Need_Uncompressed then
                     if Cursor + 7 >= Field_After then
                        return False;
                     end if;
                     Uncompressed := ZIP_U64_At (Data, Cursor);
                     Cursor := Cursor + 8;
                  end if;

                  if Need_Compressed then
                     if Cursor + 7 >= Field_After then
                        return False;
                     end if;
                     Compressed := ZIP_U64_At (Data, Cursor);
                     Cursor := Cursor + 8;
                  end if;

                  if Need_Offset then
                     if Cursor + 7 >= Field_After then
                        return False;
                     end if;
                     Local_Offset := ZIP_U64_At (Data, Cursor);
                  end if;

                  return True;
               end;
            end if;

            Pos := Field_After;
         end;
      end loop;

      return False;
   exception
      when others =>
         return False;
   end Resolve_ZIP64_Central_Fields;

   function Extract_ZIP_Native_BZip2_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code; Check_CRC : Boolean) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Origin : aliased Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
      Found_BZip2_Name : Boolean := False;
   begin
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 or else Archive_Image'Length < 46 then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos, Origin'Access);
      --  A damaged directory is a verdict on the archive, not a reason for
      --  the caller to try its next method.
      if Lookup = ZIP_Entry_Damaged then
         Status := Invalid_Header;
         return Empty;
      end if;

      if Lookup = ZIP_Entry_Found then
         declare
            Flags            : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 8);
            Method           : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 10);
            Crc              : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 16);
            Compressed_32    : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 20);
            Uncompressed_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 24);
            Name_Len         : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len        : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Comment_Len      : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Local_Offset_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 42);
            Name_First       : constant Natural := Pos + 46;
            Record_After     : constant Natural :=
              Name_First + Name_Len + Extra_Len + Comment_Len;
         begin
            if Record_After - 1 > Archive_Image'Last then
               Status := Unexpected_End_Of_Input;
               return Empty;
            end if;

            if ZIP_Name_Equals
              (Archive_Image, Name_First, Name_Len, Entry_Name)
            then
               if Method /= 12 then
                  return Empty;
               end if;

               Found_BZip2_Name := True;
               if (Flags and 1) /= 0 then
                  Status := Password_Required;
                  return Empty;
               end if;

               declare
                  Compressed   : Interfaces.Unsigned_64 := 0;
                  Uncompressed : Interfaces.Unsigned_64 := 0;
                  Local_Offset : Interfaces.Unsigned_64 := 0;
               begin
                  if not Resolve_ZIP64_Central_Fields
                    (Archive_Image,
                     Name_First + Name_Len,
                     Extra_Len,
                     Compressed_32,
                     Uncompressed_32,
                     Local_Offset_32,
                     Compressed,
                     Uncompressed,
                     Local_Offset)
                    or else Compressed >
                      Interfaces.Unsigned_64 (Interfaces.C.unsigned'Last)
                    or else Uncompressed >
                      Interfaces.Unsigned_64 (Interfaces.C.unsigned'Last)
                    or else Local_Offset > Interfaces.Unsigned_64 (Natural'Last)
                  then
                     Status := Unsupported_Method;
                     return Empty;
                  end if;

                  declare
                     Local : constant Natural :=
                       Origin + Natural (Local_Offset);
                  begin
                     if Local < Archive_Image'First
                       or else Local + 29 > Archive_Image'Last
                       or else ZIP_U32_At (Archive_Image, Local) /=
                         16#0403_4B50#
                       or else ZIP_U16_At (Archive_Image, Local + 8) /= 12
                     then
                        Status := Unexpected_End_Of_Input;
                        return Empty;
                     end if;

                     declare
                        Local_Name_Len  : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 26));
                        Local_Extra_Len : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 28));
                        Payload_First   : constant Natural :=
                          Local + 30 + Local_Name_Len + Local_Extra_Len;
                        Payload_Len     : constant Natural :=
                          Natural (Compressed);
                        Plain_Len       : constant Natural :=
                          Natural (Uncompressed);
                     begin
                        if Payload_Len = 0
                          or else Payload_First > Archive_Image'Last
                          or else Payload_Len - 1 >
                            Archive_Image'Last - Payload_First
                        then
                           Status := Unexpected_End_Of_Input;
                           return Empty;
                        end if;

                        declare
                           Decode_Status : Status_Code;
                           Output        : constant Byte_Array :=
                             Zlib.BZip2_Decoder.Decode
                               (Archive_Image
                                  (Payload_First
                                   .. Payload_First + Payload_Len - 1),
                                Decode_Status);
                        begin
                           if Decode_Status = Insufficient_Memory then
                              Status := Insufficient_Memory;
                              return Empty;
                           elsif Decode_Status /= Ok
                             or else Output'Length /= Plain_Len
                           then
                              Status := Invalid_Block_Type;
                              return Empty;
                           end if;

                           if Plain_Len = 0 then
                              if Crc /= 0 then
                                 Status := Invalid_Checksum;
                              else
                                 Status := Ok;
                              end if;
                              return Empty;
                           end if;

                           declare
                              Plain_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Plain_Len);
                              Plain : Byte_Array renames Plain_Store.Data.all;
                           begin
                              for I in Plain'Range loop
                                 Plain (I) := Output (Output'First + I - 1);
                              end loop;

                              if Check_CRC and then Compute_CRC32 (Plain) /= Crc then
                                 Status := Invalid_Checksum;
                                 return Empty;
                              end if;

                              Status := Ok;
                              return Plain;
                           end;
                        end;
                     end;
                  end;
               end;
            end if;
         end;
      end if;

      Status := (if Found_BZip2_Name then Invalid_Block_Type else Unsupported_Method);
      return Empty;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Extract_ZIP_Native_BZip2_Entry;

   function Extract_ZIP_Native_Zstd_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code; Check_CRC : Boolean) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Origin : aliased Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
      Found_Zstd_Name : Boolean := False;
   begin
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 or else Archive_Image'Length < 46 then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos, Origin'Access);
      --  A damaged directory is a verdict on the archive, not a reason for
      --  the caller to try its next method.
      if Lookup = ZIP_Entry_Damaged then
         Status := Invalid_Header;
         return Empty;
      end if;

      if Lookup = ZIP_Entry_Found then
         declare
            Flags            : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 8);
            Method           : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 10);
            Crc              : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 16);
            Compressed_32    : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 20);
            Uncompressed_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 24);
            Name_Len         : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len        : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Comment_Len      : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Local_Offset_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 42);
            Name_First       : constant Natural := Pos + 46;
            Record_After     : constant Natural :=
              Name_First + Name_Len + Extra_Len + Comment_Len;
         begin
            if Record_After - 1 > Archive_Image'Last then
               Status := Unexpected_End_Of_Input;
               return Empty;
            end if;

            if ZIP_Name_Equals
              (Archive_Image, Name_First, Name_Len, Entry_Name)
            then
               if Method /= 20 and then Method /= 93 then
                  return Empty;
               end if;

               Found_Zstd_Name := True;
               if (Flags and 1) /= 0 then
                  Status := Password_Required;
                  return Empty;
               end if;

               declare
                  Compressed   : Interfaces.Unsigned_64 := 0;
                  Uncompressed : Interfaces.Unsigned_64 := 0;
                  Local_Offset : Interfaces.Unsigned_64 := 0;
               begin
                  if not Resolve_ZIP64_Central_Fields
                    (Archive_Image,
                     Name_First + Name_Len,
                     Extra_Len,
                     Compressed_32,
                     Uncompressed_32,
                     Local_Offset_32,
                    Compressed,
                    Uncompressed,
                    Local_Offset)
                    or else Compressed >
                      Interfaces.Unsigned_64 (Natural'Last)
                    or else Uncompressed >
                      Interfaces.Unsigned_64 (Natural'Last)
                    or else Local_Offset > Interfaces.Unsigned_64 (Natural'Last)
                  then
                     Status := Unsupported_Method;
                     return Empty;
                  end if;

                  declare
                     Local : constant Natural :=
                       Origin + Natural (Local_Offset);
                  begin
                     if Local < Archive_Image'First
                       or else Local + 29 > Archive_Image'Last
                       or else ZIP_U32_At (Archive_Image, Local) /=
                         16#0403_4B50#
                       or else ZIP_U16_At (Archive_Image, Local + 8) /=
                         Method
                     then
                        Status := Unexpected_End_Of_Input;
                        return Empty;
                     end if;

                     declare
                        Local_Name_Len  : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 26));
                        Local_Extra_Len : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 28));
                        Payload_First   : constant Natural :=
                          Local + 30 + Local_Name_Len + Local_Extra_Len;
                        Payload_Len     : constant Natural :=
                          Natural (Compressed);
                        Plain_Len       : constant Natural :=
                          Natural (Uncompressed);
                     begin
                        if Payload_Len = 0
                          or else Payload_First > Archive_Image'Last
                          or else Payload_Len - 1 >
                            Archive_Image'Last - Payload_First
                        then
                           Status := Unexpected_End_Of_Input;
                           return Empty;
                        end if;

                        declare
                           Decode_Status : Status_Code;
                           Output        : constant Byte_Array :=
                             Zlib.Zstd_Decoder.Decode
                               (Archive_Image
                                  (Payload_First
                                   .. Payload_First + Payload_Len - 1),
                                Decode_Status);
                        begin
                           if Decode_Status /= Ok
                             or else Output'Length /= Plain_Len
                           then
                              Status := Invalid_Block_Type;
                              return Empty;
                           end if;

                           if Plain_Len = 0 then
                              if Crc /= 0 then
                                 Status := Invalid_Checksum;
                              else
                                 Status := Ok;
                              end if;
                              return Empty;
                           end if;

                           declare
                              Plain_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Plain_Len);
                              Plain : Byte_Array renames Plain_Store.Data.all;
                           begin
                              for I in Plain'Range loop
                                 Plain (I) := Output (Output'First + I - 1);
                              end loop;

                              if Check_CRC and then Compute_CRC32 (Plain) /= Crc then
                                 Status := Invalid_Checksum;
                                 return Empty;
                              end if;

                              Status := Ok;
                              return Plain;
                           end;
                        end;
                     end;
                  end;
               end;
            end if;
         end;
      end if;

      Status := (if Found_Zstd_Name then Invalid_Block_Type else Unsupported_Method);
      return Empty;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      return Empty;
      when others =>
         Status := Unsupported_Method;
      return Empty;
   end Extract_ZIP_Native_Zstd_Entry;

   function Extract_ZIP_Native_PPMd_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code; Check_CRC : Boolean) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Origin : aliased Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
      Found_PPMd_Name : Boolean := False;
   begin
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 or else Archive_Image'Length < 46 then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos, Origin'Access);
      --  A damaged directory is a verdict on the archive, not a reason for
      --  the caller to try its next method.
      if Lookup = ZIP_Entry_Damaged then
         Status := Invalid_Header;
         return Empty;
      end if;

      if Lookup = ZIP_Entry_Found then
         declare
            Flags            : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 8);
            Method           : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 10);
            Crc              : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 16);
            Compressed_32    : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 20);
            Uncompressed_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 24);
            Name_Len         : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len        : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Comment_Len      : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Local_Offset_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 42);
            Name_First       : constant Natural := Pos + 46;
            Record_After     : constant Natural :=
              Name_First + Name_Len + Extra_Len + Comment_Len;
         begin
            if Record_After - 1 > Archive_Image'Last then
               Status := Unexpected_End_Of_Input;
               return Empty;
            end if;

            if ZIP_Name_Equals
              (Archive_Image, Name_First, Name_Len, Entry_Name)
            then
               if Method /= 98 then
                  return Empty;
               end if;

               Found_PPMd_Name := True;
               if (Flags and 1) /= 0 then
                  Status := Password_Required;
                  return Empty;
               end if;

               declare
                  Compressed   : Interfaces.Unsigned_64 := 0;
                  Uncompressed : Interfaces.Unsigned_64 := 0;
                  Local_Offset : Interfaces.Unsigned_64 := 0;
               begin
                  if not Resolve_ZIP64_Central_Fields
                    (Archive_Image,
                     Name_First + Name_Len,
                     Extra_Len,
                     Compressed_32,
                     Uncompressed_32,
                     Local_Offset_32,
                     Compressed,
                     Uncompressed,
                     Local_Offset)
                    or else Compressed >
                      Interfaces.Unsigned_64 (Natural'Last)
                    or else Uncompressed >
                      Interfaces.Unsigned_64 (Natural'Last)
                    or else Local_Offset > Interfaces.Unsigned_64 (Natural'Last)
                  then
                     Status := Unsupported_Method;
                     return Empty;
                  end if;

                  declare
                     Local : constant Natural :=
                       Origin + Natural (Local_Offset);
                  begin
                     if Local < Archive_Image'First
                       or else Local + 29 > Archive_Image'Last
                       or else ZIP_U32_At (Archive_Image, Local) /=
                         16#0403_4B50#
                       or else ZIP_U16_At (Archive_Image, Local + 8) /= 98
                     then
                        Status := Unexpected_End_Of_Input;
                        return Empty;
                     end if;

                     declare
                        Local_Name_Len  : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 26));
                        Local_Extra_Len : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 28));
                        Payload_First   : constant Natural :=
                          Local + 30 + Local_Name_Len + Local_Extra_Len;
                        Payload_Len     : constant Natural :=
                          Natural (Compressed);
                        Plain_Len       : constant Natural :=
                          Natural (Uncompressed);
                     begin
                        if Payload_Len = 0
                          or else Payload_First > Archive_Image'Last
                          or else Payload_Len - 1 >
                            Archive_Image'Last - Payload_First
                        then
                           Status := Unexpected_End_Of_Input;
                           return Empty;
                        end if;

                        declare
                           Decode_Status : Status_Code;
                           Output        : constant Byte_Array :=
                             Zlib.PPMd8.Decompress
                               (Archive_Image (Payload_First .. Payload_First + Payload_Len - 1),
                                Plain_Len, Decode_Status);
                        begin
                           if Decode_Status /= Ok then
                              Status := Decode_Status;
                              return Empty;
                           end if;

                           if Plain_Len = 0 then
                              if Crc /= 0 then
                                 Status := Invalid_Checksum;
                              else
                                 Status := Ok;
                              end if;
                              return Empty;
                           end if;

                           declare
                              Plain_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Plain_Len);
                              Plain : Byte_Array renames Plain_Store.Data.all;
                           begin
                              for I in Plain'Range loop
                                 Plain (I) := Output (Output'First + I - 1);
                              end loop;

                              if Check_CRC and then Compute_CRC32 (Plain) /= Crc then
                                 Status := Invalid_Checksum;
                                 return Empty;
                              end if;

                              Status := Ok;
                              return Plain;
                           end;
                        end;
                     end;
                  end;
               end;
            end if;
         end;
      end if;

      Status := (if Found_PPMd_Name then Invalid_Block_Type else Unsupported_Method);
      return Empty;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Extract_ZIP_Native_PPMd_Entry;

   LZMA_Default_Props   : constant Byte := Zlib.LZMA_Core.Default_Props;
   LZMA_Default_Dict    : constant Interfaces.Unsigned_32 := Zlib.LZMA_Core.Default_Dict;

   function Valid_LZMA_Props (Props : Byte) return Boolean
     renames Zlib.LZMA_Properties.Valid_Props;

   function LZMA_Encode_Selected_Impl is new
     Zlib.LZMA_Encoder_Selection (Zlib.LZMA_Encoder.Encode_Bounded);

   function LZMA_Encode_Selected
     (Plain : Byte_Array; Props : out Byte) return Byte_Array
     renames LZMA_Encode_Selected_Impl;

   function Decode_ZIP_LZMA_Payload
     (Payload    : Byte_Array;
      Plain_Len  : Natural;
      Has_End_Marker : Boolean;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return Zlib.LZMA_Decoder.Decode_Payload
        (Payload, Plain_Len, Require_Full_Stream => True,
         Initial_Rep_Distance => 1, Use_Matched_Literals => True,
         Status => Status, Allow_End_Marker => Has_End_Marker);
   end Decode_ZIP_LZMA_Payload;

   function Extract_ZIP_Native_LZMA_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code; Check_CRC : Boolean) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Origin : aliased Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
      Found_LZMA_Name : Boolean := False;
   begin
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 or else Archive_Image'Length < 46 then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos, Origin'Access);
      --  A damaged directory is a verdict on the archive, not a reason for
      --  the caller to try its next method.
      if Lookup = ZIP_Entry_Damaged then
         Status := Invalid_Header;
         return Empty;
      end if;

      if Lookup = ZIP_Entry_Found then
         declare
            Flags            : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 8);
            Method           : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 10);
            Crc              : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 16);
            Compressed_32    : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 20);
            Uncompressed_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 24);
            Name_Len         : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len        : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Comment_Len      : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Local_Offset_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 42);
            Name_First       : constant Natural := Pos + 46;
            Record_After     : constant Natural :=
              Name_First + Name_Len + Extra_Len + Comment_Len;
         begin
            if Record_After - 1 > Archive_Image'Last then
               Status := Unexpected_End_Of_Input;
               return Empty;
            end if;

            if ZIP_Name_Equals
              (Archive_Image, Name_First, Name_Len, Entry_Name)
            then
               if Method /= 14 then
                  return Empty;
               end if;

               Found_LZMA_Name := True;
               if (Flags and 1) /= 0 then
                  Status := Password_Required;
                  return Empty;
               end if;

               declare
                  Compressed   : Interfaces.Unsigned_64 := 0;
                  Uncompressed : Interfaces.Unsigned_64 := 0;
                  Local_Offset : Interfaces.Unsigned_64 := 0;
               begin
                  if not Resolve_ZIP64_Central_Fields
                    (Archive_Image,
                     Name_First + Name_Len,
                     Extra_Len,
                     Compressed_32,
                     Uncompressed_32,
                     Local_Offset_32,
                     Compressed,
                     Uncompressed,
                     Local_Offset)
                    or else Compressed >
                      Interfaces.Unsigned_64 (Natural'Last)
                    or else Uncompressed >
                      Interfaces.Unsigned_64 (Natural'Last)
                    or else Local_Offset > Interfaces.Unsigned_64 (Natural'Last)
                  then
                     Status := Unsupported_Method;
                     return Empty;
                  end if;

                  declare
                     Local : constant Natural :=
                       Origin + Natural (Local_Offset);
                  begin
                     if Local < Archive_Image'First
                       or else Local + 29 > Archive_Image'Last
                       or else ZIP_U32_At (Archive_Image, Local) /=
                         16#0403_4B50#
                       or else ZIP_U16_At (Archive_Image, Local + 8) /= 14
                     then
                        Status := Unexpected_End_Of_Input;
                        return Empty;
                     end if;

                     declare
                        Local_Name_Len  : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 26));
                        Local_Extra_Len : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 28));
                        Payload_First   : constant Natural :=
                          Local + 30 + Local_Name_Len + Local_Extra_Len;
                        Payload_Len     : constant Natural :=
                          Natural (Compressed);
                        Plain_Len       : constant Natural :=
                          Natural (Uncompressed);
                     begin
                        if Payload_First > Archive_Image'Last
                          or else (Payload_Len > 0
                                   and then Payload_Len - 1 >
                                     Archive_Image'Last - Payload_First)
                        then
                           Status := Unexpected_End_Of_Input;
                           return Empty;
                        end if;

                        declare
                           Payload_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Payload_Len);
                           Payload : Byte_Array renames Payload_Store.Data.all;
                        begin
                           for I in Payload'Range loop
                              Payload (I) := Archive_Image (Payload_First + I - 1);
                           end loop;

                           declare
                              Plain : constant Byte_Array :=
                                Decode_ZIP_LZMA_Payload
                                  (Payload, Plain_Len, (Flags and 2) /= 0, Status);
                           begin
                              if Status /= Ok then
                                 return Empty;
                              end if;

                              if Plain'Length /= Plain_Len
                                or else (Check_CRC and then Compute_CRC32 (Plain) /= Crc)
                              then
                                 Status := Invalid_Checksum;
                                 return Empty;
                              end if;

                              Status := Ok;
                              return Plain;
                           end;
                        end;
                     end;
                  end;
               end;
            end if;
         end;
      end if;

      Status := (if Found_LZMA_Name then Invalid_Block_Type else Unsupported_Method);
      return Empty;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Extract_ZIP_Native_LZMA_Entry;

   procedure ZIP_Put_U16
     (Data  : in out Byte_Array;
      Pos   : Natural;
      Value : Interfaces.Unsigned_16)
   is
   begin
      Data (Pos) := Byte (Value and 16#00FF#);
      Data (Pos + 1) := Byte (Interfaces.Shift_Right (Value, 8));
   end ZIP_Put_U16;

   procedure ZIP_Put_U32
     (Data  : in out Byte_Array;
      Pos   : Natural;
      Value : Interfaces.Unsigned_32)
   is
   begin
      for Offset in 0 .. 3 loop
         Data (Pos + Offset) :=
           Byte
             (Interfaces.Shift_Right (Value, Offset * 8) and 16#0000_00FF#);
      end loop;
   end ZIP_Put_U32;

   procedure ZIP_Put_Name
     (Data : in out Byte_Array;
      Pos  : Natural;
      Name : String)
   is
   begin
      for I in Name'Range loop
         Data (Pos + I - Name'First) := Byte (Character'Pos (Name (I)));
      end loop;
   end ZIP_Put_Name;

   function ZIP_Traditional_Decrypted_External_Image
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String;
      Status        : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Origin : aliased Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
   begin
      Status := Unsupported_Method;

      if Password'Length = 0
        or else Entry_Name'Length = 0
        or else Archive_Image'Length < 46
      then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos, Origin'Access);
      --  A damaged directory is a verdict on the archive, not a reason for
      --  the caller to try its next method.
      if Lookup = ZIP_Entry_Damaged then
         Status := Invalid_Header;
         return Empty;
      end if;

      if Lookup = ZIP_Entry_Found then
         declare
            Flags            : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 8);
            Method           : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 10);
            Crc              : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 16);
            Compressed_32    : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 20);
            Uncompressed_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 24);
            Name_Len         : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len        : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Comment_Len      : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Local_Offset_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 42);
            Name_First       : constant Natural := Pos + 46;
            Record_After     : constant Natural :=
              Name_First + Name_Len + Extra_Len + Comment_Len;
         begin
            if Record_After - 1 > Archive_Image'Last then
               Status := Unexpected_End_Of_Input;
               return Empty;
            end if;

            if ZIP_Name_Equals
              (Archive_Image, Name_First, Name_Len, Entry_Name)
            then
               --  Traditional ZIP encryption is independent of the
               --  compression method, so Stored and Deflate entries are
               --  decrypted here too. Restricting this to the methods the
               --  external bridge handles left the two commonest ones
               --  unextractable whatever the password.
               if not Is_ZIP_External_Method (Method)
                 and then Method not in 0 .. 6 | 8 | 9 | 95
               then
                  Status := Unsupported_Method;
                  return Empty;
               elsif (Flags and 1) = 0 then
                  Status := Ok;
                  return Archive_Image;
               elsif (Flags and 16#40#) /= 0 then
                  Status := Unsupported_Method;
                  return Empty;
               end if;

               declare
                  Compressed   : Interfaces.Unsigned_64 := 0;
                  Uncompressed : Interfaces.Unsigned_64 := 0;
                  Local_Offset : Interfaces.Unsigned_64 := 0;
               begin
                  if not Resolve_ZIP64_Central_Fields
                    (Archive_Image,
                     Name_First + Name_Len,
                     Extra_Len,
                     Compressed_32,
                     Uncompressed_32,
                     Local_Offset_32,
                     Compressed,
                     Uncompressed,
                     Local_Offset)
                    or else Compressed > Interfaces.Unsigned_64 (Natural'Last)
                    or else Uncompressed > Interfaces.Unsigned_64 (Natural'Last)
                    or else Local_Offset > Interfaces.Unsigned_64 (Natural'Last)
                    or else Compressed < 12
                  then
                     Status := Unsupported_Method;
                     return Empty;
                  end if;

                  declare
                     Local : constant Natural :=
                       Origin + Natural (Local_Offset);
                  begin
                     if Local < Archive_Image'First
                       or else Local + 29 > Archive_Image'Last
                       or else ZIP_U32_At (Archive_Image, Local) /=
                         16#0403_4B50#
                       or else ZIP_U16_At (Archive_Image, Local + 8) /=
                         Method
                     then
                        Status := Unexpected_End_Of_Input;
                        return Empty;
                     end if;

                     declare
                        Local_Name_Len  : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 26));
                        Local_Extra_Len : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 28));
                        Payload_First   : constant Natural :=
                          Local + 30 + Local_Name_Len + Local_Extra_Len;
                        Encrypted_Len   : constant Natural :=
                          Natural (Compressed);
                        Payload_Len     : constant Natural := Encrypted_Len - 12;
                        Plain_Len       : constant Natural :=
                          Natural (Uncompressed);
                     begin
                        if Payload_First > Archive_Image'Last
                          or else Encrypted_Len - 1 >
                            Archive_Image'Last - Payload_First
                        then
                           Status := Unexpected_End_Of_Input;
                           return Empty;
                        end if;

                        declare
                           Decrypted_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Encrypted_Len);
                           Decrypted : Byte_Array renames Decrypted_Store.Data.all;
                           Crypto    : Zip_AES.ZIP_Crypto_State :=
                             Zip_AES.ZIP_Initialized_Crypto (Password);
                        begin
                           for I in Decrypted'Range loop
                              Decrypted (I) :=
                                Archive_Image (Payload_First + I - 1);
                           end loop;

                           Zip_AES.ZIP_Decrypt_In_Place (Crypto, Decrypted);

                           --  The last byte of the decryption header is a
                           --  cheap pre-filter on the password. It normally
                           --  carries the high byte of the CRC, but when
                           --  general-purpose bit 3 is set the sizes and
                           --  CRC follow the payload in a data descriptor
                           --  and are not known here, so it carries the
                           --  high byte of the DOS modification time
                           --  instead. Info-ZIP's "zip -P" writes exactly
                           --  that, and checking it against the CRC turned
                           --  a correct password into Invalid_Checksum.
                           --
                           --  Either value is accepted: some writers set
                           --  bit 3 and still use the CRC. Nothing is lost
                           --  by allowing both, because this byte only
                           --  filters -- the CRC32 over the decoded member
                           --  is what actually decides.
                           declare
                              CRC_Check  : constant Byte :=
                                Byte
                                  (Interfaces.Shift_Right (Crc, 24)
                                   and 16#FF#);
                              Time_Check : constant Byte :=
                                Byte
                                  (Interfaces.Shift_Right
                                     (Interfaces.Unsigned_32
                                        (ZIP_U16_At
                                           (Archive_Image, Local + 10)),
                                      8)
                                   and 16#FF#);
                           begin
                              if Decrypted (12) /= CRC_Check
                                and then
                                  ((Flags and 8) = 0
                                   or else Decrypted (12) /= Time_Check)
                              then
                                 Status := Invalid_Password;
                                 return Empty;
                              end if;
                           end;

                           declare
                              Central_Offset : constant Natural :=
                                30 + Entry_Name'Length + Payload_Len;
                              Central_Size   : constant Natural :=
                                46 + Entry_Name'Length;
                              EOCD_Offset    : constant Natural :=
                                Central_Offset + Central_Size;
                              Total          : constant Natural :=
                                EOCD_Offset + 22;
                              Synthetic_Store : constant Heap_Bytes.Holder := Heap_Bytes.Filled (1, Total, 0);
                              Synthetic : Byte_Array renames Synthetic_Store.Data.all;
                           begin
                              ZIP_Put_U32 (Synthetic, 1, 16#0403_4B50#);
                              ZIP_Put_U16 (Synthetic, 5, 20);
                              ZIP_Put_U16 (Synthetic, 7, Flags and 6);
                              ZIP_Put_U16 (Synthetic, 9, Method);
                              ZIP_Put_U32 (Synthetic, 15, Crc);
                              ZIP_Put_U32
                                (Synthetic, 19,
                                 Interfaces.Unsigned_32 (Payload_Len));
                              ZIP_Put_U32
                                (Synthetic, 23,
                                 Interfaces.Unsigned_32 (Plain_Len));
                              ZIP_Put_U16
                                (Synthetic, 27,
                                 Interfaces.Unsigned_16 (Entry_Name'Length));
                              ZIP_Put_U16 (Synthetic, 29, 0);
                              ZIP_Put_Name (Synthetic, 31, Entry_Name);
                              for I in 1 .. Payload_Len loop
                                 Synthetic
                                   (30 + Entry_Name'Length + I) :=
                                   Decrypted (12 + I);
                              end loop;

                              ZIP_Put_U32
                                (Synthetic, Central_Offset + 1,
                                 16#0201_4B50#);
                              ZIP_Put_U16 (Synthetic, Central_Offset + 5, 20);
                              ZIP_Put_U16 (Synthetic, Central_Offset + 7, 20);
                              ZIP_Put_U16 (Synthetic, Central_Offset + 9, Flags and 6);
                              ZIP_Put_U16
                                (Synthetic, Central_Offset + 11, Method);
                              ZIP_Put_U32
                                (Synthetic, Central_Offset + 17, Crc);
                              ZIP_Put_U32
                                (Synthetic, Central_Offset + 21,
                                 Interfaces.Unsigned_32 (Payload_Len));
                              ZIP_Put_U32
                                (Synthetic, Central_Offset + 25,
                                 Interfaces.Unsigned_32 (Plain_Len));
                              ZIP_Put_U16
                                (Synthetic, Central_Offset + 29,
                                 Interfaces.Unsigned_16 (Entry_Name'Length));
                              ZIP_Put_U32
                                (Synthetic, Central_Offset + 43, 0);
                              ZIP_Put_Name
                                (Synthetic, Central_Offset + 47, Entry_Name);

                              ZIP_Put_U32
                                (Synthetic, EOCD_Offset + 1, 16#0605_4B50#);
                              ZIP_Put_U16 (Synthetic, EOCD_Offset + 9, 1);
                              ZIP_Put_U16 (Synthetic, EOCD_Offset + 11, 1);
                              ZIP_Put_U32
                                (Synthetic, EOCD_Offset + 13,
                                 Interfaces.Unsigned_32 (Central_Size));
                              ZIP_Put_U32
                                (Synthetic, EOCD_Offset + 17,
                                 Interfaces.Unsigned_32 (Central_Offset));
                              Status := Ok;
                              return Synthetic;
                           end;
                        end;
                     end;
                  end;
               end;
            end if;
         end;
      end if;

      Status := Unsupported_Method;
      return Empty;
   exception
      --  Running out of room says nothing about the method the entry uses, so
      --  it must not be reported as an unsupported one.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when Constraint_Error =>
         Status := Unsupported_Method;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end ZIP_Traditional_Decrypted_External_Image;

   --  Decrypt one WinZip-AES member (compression method 99) into a synthetic
   --  single-entry image carrying the member's *actual* method with the
   --  encryption flag cleared, exactly as the traditional-crypto path above
   --  does. That image then goes back through Extract_ZIP, so a decrypted
   --  Stored or Deflate member decodes through the ordinary reader.
   --
   --  Status is used to steer the caller: Unsupported_Method means "this is not
   --  an AES entry" (the named member was absent, or present but not method 99)
   --  and the caller should try its other paths; any other status is a definite
   --  verdict on an AES entry (Ok, Invalid_Password, Invalid_Checksum,
   --  Invalid_Header for a malformed 0x9901 field, Unexpected_End_Of_Input for
   --  truncation) and must not fall through.
   function ZIP_AES_Decrypted_External_Image
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String; Check_CRC : out Boolean;
      Status        : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Origin : aliased Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
   begin
      Check_CRC := True;
      Status := Unsupported_Method;

      if Password'Length = 0
        or else Entry_Name'Length = 0
        or else Archive_Image'Length < 46
      then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos, Origin'Access);
      --  A damaged directory is a verdict on the archive, not a reason for
      --  the caller to try its next method.
      if Lookup = ZIP_Entry_Damaged then
         Status := Invalid_Header;
         return Empty;
      end if;

      if Lookup = ZIP_Entry_Found then
         declare
            Method_Flags    : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 8) and 6;
            Method          : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 10);
            Crc             : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 16);
            Compressed_32   : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 20);
            Uncompressed_32 : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 24);
            Name_Len        : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len       : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Comment_Len     : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Local_Offset_32 : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 42);
            Name_First      : constant Natural := Pos + 46;
            Record_After    : constant Natural :=
              Name_First + Name_Len + Extra_Len + Comment_Len;
         begin
            if Record_After - 1 > Archive_Image'Last then
               Status := Unexpected_End_Of_Input;
               return Empty;
            end if;

            if ZIP_Name_Equals
              (Archive_Image, Name_First, Name_Len, Entry_Name)
            then
               --  Method 99 is the WinZip-AES marker; the real compression
               --  method lives in the 0x9901 extra field. Any other method
               --  is not an AES entry -- hand it back to the caller.
               if Method /= 99 then
                  Status := Unsupported_Method;
                  return Empty;
               end if;

               declare
                  AES : constant Zlib.Zip_AES.AES_Params :=
                    Zlib.Zip_AES.Parse_Extra
                      (Archive_Image, Name_First + Name_Len, Extra_Len);
               begin
                  --  Method 99 with no usable 0x9901 field is a malformed
                  --  entry, not something another path can decode.
                  if not AES.Present or else not AES.Valid then
                     Status := Invalid_Header;
                     return Empty;
                  end if;

                  declare
                     Compressed   : Interfaces.Unsigned_64 := 0;
                     Uncompressed : Interfaces.Unsigned_64 := 0;
                     Local_Offset : Interfaces.Unsigned_64 := 0;
                  begin
                     if not Resolve_ZIP64_Central_Fields
                       (Archive_Image,
                        Name_First + Name_Len,
                        Extra_Len,
                        Compressed_32,
                        Uncompressed_32,
                        Local_Offset_32,
                        Compressed,
                        Uncompressed,
                        Local_Offset)
                       or else Compressed > Interfaces.Unsigned_64 (Natural'Last)
                       or else Uncompressed >
                         Interfaces.Unsigned_64 (Natural'Last)
                       or else Local_Offset >
                         Interfaces.Unsigned_64 (Natural'Last)
                     then
                        Status := Unexpected_End_Of_Input;
                        return Empty;
                     end if;

                     declare
                        Local : constant Natural :=
                          Origin + Natural (Local_Offset);
                     begin
                        if Local < Archive_Image'First
                          or else Local + 29 > Archive_Image'Last
                          or else ZIP_U32_At (Archive_Image, Local) /=
                            16#0403_4B50#
                          or else ZIP_U16_At (Archive_Image, Local + 8) /=
                            Method
                        then
                           Status := Unexpected_End_Of_Input;
                           return Empty;
                        end if;

                        declare
                           Local_Name_Len  : constant Natural :=
                             Natural (ZIP_U16_At (Archive_Image, Local + 26));
                           Local_Extra_Len : constant Natural :=
                             Natural (ZIP_U16_At (Archive_Image, Local + 28));
                           Payload_First   : constant Natural :=
                             Local + 30 + Local_Name_Len + Local_Extra_Len;
                           Wire_Len        : constant Natural :=
                             Natural (Compressed);
                           Plain_Len       : constant Natural :=
                             Natural (Uncompressed);
                           Method_Actual   : constant Interfaces.Unsigned_16 :=
                             AES.Actual_Method;
                        begin
                           if Payload_First > Archive_Image'Last
                             or else Wire_Len = 0
                             or else Wire_Len - 1 >
                               Archive_Image'Last - Payload_First
                           then
                              Status := Unexpected_End_Of_Input;
                              return Empty;
                           end if;

                           declare
                              Wire_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Wire_Len);
                              Wire : Byte_Array renames Wire_Store.Data.all;
                              Decrypt_Status : Status_Code := Invalid_Header;
                           begin
                              for I in Wire'Range loop
                                 Wire (I) :=
                                   Archive_Image (Payload_First + I - 1);
                              end loop;

                              declare
                                 Plain : constant Byte_Array :=
                                   Zlib.Zip_AES.Decrypt
                                     (Wire, AES.Strength, Password,
                                      Decrypt_Status);
                              begin
                                 if Decrypt_Status /= Ok then
                                    Status := Decrypt_Status;
                                    return Empty;
                                 end if;

                                 declare
                                    Payload_Len    : constant Natural :=
                                      Plain'Length;
                                    Central_Offset : constant Natural :=
                                      30 + Entry_Name'Length + Payload_Len;
                                    Central_Size   : constant Natural :=
                                      46 + Entry_Name'Length;
                                    EOCD_Offset    : constant Natural :=
                                      Central_Offset + Central_Size;
                                    Total          : constant Natural :=
                                      EOCD_Offset + 22;
                                    Synthetic_Store : constant Heap_Bytes.Holder := Heap_Bytes.Filled (1, Total, 0);
                                    Synthetic : Byte_Array renames Synthetic_Store.Data.all;
                                 begin
                                    ZIP_Put_U32 (Synthetic, 1, 16#0403_4B50#);
                                    ZIP_Put_U16 (Synthetic, 5, 20);
                                    ZIP_Put_U16 (Synthetic, 7, Method_Flags);
                                    ZIP_Put_U16 (Synthetic, 9, Method_Actual);
                                    ZIP_Put_U32 (Synthetic, 15, Crc);
                                    ZIP_Put_U32
                                      (Synthetic, 19,
                                       Interfaces.Unsigned_32 (Payload_Len));
                                    ZIP_Put_U32
                                      (Synthetic, 23,
                                       Interfaces.Unsigned_32 (Plain_Len));
                                    ZIP_Put_U16
                                      (Synthetic, 27,
                                       Interfaces.Unsigned_16
                                         (Entry_Name'Length));
                                    ZIP_Put_U16 (Synthetic, 29, 0);
                                    ZIP_Put_Name (Synthetic, 31, Entry_Name);
                                    for I in 1 .. Payload_Len loop
                                       Synthetic
                                         (30 + Entry_Name'Length + I) :=
                                         Plain (Plain'First + I - 1);
                                    end loop;

                                    ZIP_Put_U32
                                      (Synthetic, Central_Offset + 1,
                                       16#0201_4B50#);
                                    ZIP_Put_U16
                                      (Synthetic, Central_Offset + 5, 20);
                                    ZIP_Put_U16
                                      (Synthetic, Central_Offset + 7, 20);
                                    ZIP_Put_U16
                                      (Synthetic, Central_Offset + 9, Method_Flags);
                                    ZIP_Put_U16
                                      (Synthetic, Central_Offset + 11,
                                       Method_Actual);
                                    ZIP_Put_U32
                                      (Synthetic, Central_Offset + 17, Crc);
                                    ZIP_Put_U32
                                      (Synthetic, Central_Offset + 21,
                                       Interfaces.Unsigned_32 (Payload_Len));
                                    ZIP_Put_U32
                                      (Synthetic, Central_Offset + 25,
                                       Interfaces.Unsigned_32 (Plain_Len));
                                    ZIP_Put_U16
                                      (Synthetic, Central_Offset + 29,
                                       Interfaces.Unsigned_16
                                         (Entry_Name'Length));
                                    ZIP_Put_U32
                                      (Synthetic, Central_Offset + 43, 0);
                                    ZIP_Put_Name
                                      (Synthetic, Central_Offset + 47,
                                       Entry_Name);

                                    ZIP_Put_U32
                                      (Synthetic, EOCD_Offset + 1,
                                       16#0605_4B50#);
                                    ZIP_Put_U16
                                      (Synthetic, EOCD_Offset + 9, 1);
                                    ZIP_Put_U16
                                      (Synthetic, EOCD_Offset + 11, 1);
                                    ZIP_Put_U32
                                      (Synthetic, EOCD_Offset + 13,
                                       Interfaces.Unsigned_32 (Central_Size));
                                    ZIP_Put_U32
                                      (Synthetic, EOCD_Offset + 17,
                                       Interfaces.Unsigned_32 (Central_Offset));
                                    Status := Ok;
                                    --  AE-2 authenticates the ciphertext and omits the plaintext CRC.
                                    Check_CRC := AES.Version /= 2 or else Crc /= 0;
                                    return Synthetic;
                                 end;
                              end;
                           end;
                        end;
                     end;
                  end;
               end;
            end if;
         end;
      end if;

      Status := Unsupported_Method;
      return Empty;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when Constraint_Error =>
         Status := Unsupported_Method;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end ZIP_AES_Decrypted_External_Image;

   function Extract_Checked
     (Archive_Image : Byte_Array; Entry_Name : String; Status : out Status_Code;
      Check_CRC : Boolean) return Byte_Array;

   function Extract_External
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String;
      Status        : out Status_Code; Check_CRC : Boolean) return Byte_Array
   is
      Empty        : constant Byte_Array (1 .. 0) := [others => 0];
   begin
      Status := Unsupported_Method;

      --  An encrypted entry reached without a password is a missing password,
      --  not an unsupported method. The distinction is the caller's to act on:
      --  a password can be asked for, a codec cannot.
      if Password'Length = 0
        and then ZIP_Entry_Is_Encrypted (Archive_Image, Entry_Name)
      then
         Status := Password_Required;
         return Empty;
      end if;

      if Password'Length /= 0 then
         --  WinZip-AES (method 99) first: it is the one strong scheme this
         --  reader decrypts. An Unsupported_Method verdict means the named
         --  entry is not AES, so fall through to the traditional path; any
         --  other verdict is definitive.
         declare
            Need_CRC : Boolean;
            AES_Status : Status_Code := Unsupported_Method;
            AES_Image  : constant Byte_Array :=
              ZIP_AES_Decrypted_External_Image
                (Archive_Image, Entry_Name, Password, Need_CRC, AES_Status);
         begin
            if AES_Status = Ok then
               return Extract_Checked (AES_Image, Entry_Name, Status, Need_CRC);
            elsif AES_Status /= Unsupported_Method then
               Status := AES_Status;
               return Empty;
            end if;
         end;

         declare
            Decode_Status : Status_Code := Unsupported_Method;
            Decode_Image  : constant Byte_Array :=
              ZIP_Traditional_Decrypted_External_Image
                (Archive_Image, Entry_Name, Password, Decode_Status);
         begin
            if Decode_Status /= Ok then
               Status := Decode_Status;
               return Empty;
            end if;

            --  The decrypted image carries the entry's real method with the
            --  encryption flag cleared, so it goes back through the ordinary
            --  entry point. Handing it to the external bridge instead left
            --  Stored and Deflate entries -- the common ones -- unextractable,
            --  because that bridge only knows the codecs it delegates.
            return Extract_ZIP (Decode_Image, Entry_Name, Status);
         end;
      end if;

      if Password'Length = 0 then
         declare
            Native_Status : Status_Code := Unsupported_Method;
            Native_Result : constant Byte_Array :=
              Extract_ZIP_Native_BZip2_Entry
                (Archive_Image, Entry_Name, Native_Status, Check_CRC);
         begin
            if Native_Status /= Unsupported_Method then
               Status := Native_Status;
               return Native_Result;
            end if;
         end;
         declare
            Native_Status : Status_Code := Unsupported_Method;
            Native_Result : constant Byte_Array :=
              Extract_ZIP_Native_LZMA_Entry
                (Archive_Image, Entry_Name, Native_Status, Check_CRC);
         begin
            if Native_Status /= Unsupported_Method then
               Status := Native_Status;
               return Native_Result;
            end if;
         end;
         declare
            Native_Status : Status_Code := Unsupported_Method;
            Native_Result : constant Byte_Array :=
              Extract_ZIP_Native_Zstd_Entry
                (Archive_Image, Entry_Name, Native_Status, Check_CRC);
         begin
            if Native_Status /= Unsupported_Method then
               Status := Native_Status;
               return Native_Result;
            end if;
         end;
         declare
            Native_Status : Status_Code := Unsupported_Method;
            Native_Result : constant Byte_Array :=
              Extract_ZIP_Native_PPMd_Entry
                (Archive_Image, Entry_Name, Native_Status, Check_CRC);
         begin
            if Native_Status /= Unsupported_Method then
               Status := Native_Status;
               return Native_Result;
            end if;
         end;
      end if;
      return Empty;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Extract_External;

   function Extract_ZIP_External_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String;
      Status        : out Status_Code) return Byte_Array
   is (Extract_External (Archive_Image, Entry_Name, Password, Status, True));

   function ZIP_U16_At
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_16
   is
   begin
      return Interfaces.Unsigned_16 (Data (Pos))
        or Interfaces.Shift_Left (Interfaces.Unsigned_16 (Data (Pos + 1)), 8);
   end ZIP_U16_At;

   function ZIP_U32_At
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_32
   is
   begin
      return Interfaces.Unsigned_32 (Data (Pos))
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Data (Pos + 1)), 8)
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Data (Pos + 2)), 16)
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Data (Pos + 3)), 24);
   end ZIP_U32_At;

   function ZIP_U64_At
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_64
   is
      Result : Interfaces.Unsigned_64 := 0;
   begin
      for I in 0 .. 7 loop
         Result :=
           Result
           or Interfaces.Shift_Left
             (Interfaces.Unsigned_64 (Data (Pos + I)), 8 * I);
      end loop;

      return Result;
   end ZIP_U64_At;

   function ZIP_Method_Id (Method_Name : String) return Interfaces.Unsigned_16
     with SPARK_Mode => On
   is
   begin
      if Method_Name = "BZip2" or else Method_Name = "bzip2" then
         return 12;
      elsif Method_Name = "LZMA" or else Method_Name = "lzma" then
         return 14;
      elsif Method_Name = "PPMd" or else Method_Name = "ppmd" then
         return 98;
      elsif Method_Name = "ZSTD" or else Method_Name = "Zstd" or else Method_Name = "zstd" then
         return 93;
      else
         return 0;
      end if;
   end ZIP_Method_Id;

   --  Locate the central directory: scan back for the EOCD record (0x06054B50)
   --  and, when its fields are ZIP64-escaped, follow the ZIP64 locator to the
   --  ZIP64 EOCD. Returns the first CD record position and the entry count.
   function ZIP_Find_Central
     (Archive  : Byte_Array;
      CD_First : out Natural;
      CD_Count : out Natural; Base : access Natural := null) return Boolean
   is
      subtype Size is Interfaces.Unsigned_64;
      Length : constant Size := Archive'Length;
      Located : ZIP_End_Records.End_Record;
      procedure Read (Offset : Size; Into : out Byte_Array; Ok : out Boolean) is
      begin
         Ok := Offset <= Length and then Size (Into'Length) <= Length - Offset;
         if Ok then
            declare
               First : constant Natural := Archive'First + Natural (Offset);
            begin
               Into := Archive (First .. First + (Into'Length - 1));
            end;
         end if;
      end Read;
   begin
      CD_First := 0;
      CD_Count := 0;
      ZIP_End_Records.Locate (Read'Access, Length, Located);
      if not Located.Found or else Located.Capped or else Located.Prefix > Length
        or else Located.CD_Offset > Length - Located.Prefix
        or else Located.CD_Size > Length - Located.Prefix - Located.CD_Offset
      then
         return False;
      end if;
      CD_Count := Located.Count;
      CD_First := Archive'First + Natural (Located.Prefix + Located.CD_Offset);
      if Base /= null then
         Base.all := Archive'First + Natural (Located.Prefix);
      end if;
      return True;
   end ZIP_Find_Central;

   function List_ZIP_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array
   is
      No       : constant Archive_Entry_Array (1 .. 0) :=
        [others => (others => <>)];
      CD_First : Natural := 0;
      CD_Count : Natural := 0;
   begin
      Status := Invalid_Header;
      if not ZIP_Find_Central (Archive_Image, CD_First, CD_Count)
        or else CD_Count > Archive_Image'Length / 46
      then
         return No;
      end if;

      declare
         subtype Entries is Archive_Entry_Array (1 .. CD_Count);
         package Entry_Storage is new Heap_Objects (Entries);
         Store : Entry_Storage.Holder;
         Result : Entries renames Store.Data.all;
         Pos    : Natural := CD_First;
      begin
         for I in 1 .. CD_Count loop
            if Pos < Archive_Image'First
              or else Pos + 45 > Archive_Image'Last
              or else ZIP_U32_At (Archive_Image, Pos) /= 16#0201_4B50#
            then
               return No;
            end if;
            declare
               Method   : constant Interfaces.Unsigned_16 :=
                 ZIP_U16_At (Archive_Image, Pos + 10);
               Crc      : constant Interfaces.Unsigned_32 :=
                 ZIP_U32_At (Archive_Image, Pos + 16);
               Comp_32  : constant Interfaces.Unsigned_32 :=
                 ZIP_U32_At (Archive_Image, Pos + 20);
               Unc_32   : constant Interfaces.Unsigned_32 :=
                 ZIP_U32_At (Archive_Image, Pos + 24);
               Name_Len : constant Natural :=
                 Natural (ZIP_U16_At (Archive_Image, Pos + 28));
               Extra_Len : constant Natural :=
                 Natural (ZIP_U16_At (Archive_Image, Pos + 30));
               Cmt_Len  : constant Natural :=
                 Natural (ZIP_U16_At (Archive_Image, Pos + 32));
               Off_32   : constant Interfaces.Unsigned_32 :=
                 ZIP_U32_At (Archive_Image, Pos + 42);
               Name_First : constant Natural := Pos + 46;
               Comp, Unc, Off : Interfaces.Unsigned_64 := 0;
            begin
               if Name_First + Name_Len + Extra_Len + Cmt_Len - 1 >
                    Archive_Image'Last
               then
                  return No;
               end if;
               if not Resolve_ZIP64_Central_Fields
                 (Archive_Image, Name_First + Name_Len, Extra_Len,
                  Comp_32, Unc_32, Off_32, Comp, Unc, Off)
               then
                  Comp := Interfaces.Unsigned_64 (Comp_32);
                  Unc  := Interfaces.Unsigned_64 (Unc_32);
               end if;
               declare
                  subtype Name_Buffer is String (1 .. Name_Len);
                  package Name_Storage is new Heap_Objects (Name_Buffer);
                  Text : Name_Storage.Holder;
                  Name_Str : Name_Buffer renames Text.Data.all;
               begin
                  for J in 1 .. Name_Len loop
                     Name_Str (J) :=
                       Character'Val
                         (Natural (Archive_Image (Name_First + J - 1)));
                  end loop;
                  Result (I) :=
                    (Name              =>
                       US.To_Unbounded_String (Name_Str),
                     Is_Directory      =>
                       Name_Len > 0 and then Name_Str (Name_Len) = '/',
                     Compression       => Method,
                     Uncompressed_Size => Unc,
                     Compressed_Size   => Comp,
                     CRC_32            => Crc,
                     Metadata          => Archive_Metadata.ZIP (Archive_Image, Pos));
               end;
               Pos := Name_First + Name_Len + Extra_Len + Cmt_Len;
            end;
         end loop;
         Status := Ok;
         return Result;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return No;
      when others =>
         Status := Invalid_Header;
         return No;
   end List_ZIP_Entries;

   function Extract_Checked
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code; Check_CRC : Boolean) return Byte_Array
   is
      Origin : aliased Natural := Archive_Image'First;
      Empty    : constant Byte_Array (1 .. 0) := [others => 0];
      CD_First : Natural := 0;
      CD_Count : Natural := 0;
      Pos      : Natural := 0;
   begin
      Status := Unsupported_Method;
      if Entry_Name'Length = 0
        or else not ZIP_Find_Central (Archive_Image, CD_First, CD_Count, Origin'Access)
      then
         Status := Invalid_Header;
         return Empty;
      end if;

      Pos := CD_First;
      for I in 1 .. CD_Count loop
         --  A record that does not fit is a damaged directory, which is not
         --  the same answer as a member it does not hold.
         if Pos + 45 > Archive_Image'Last
           or else ZIP_U32_At (Archive_Image, Pos) /= 16#0201_4B50#
         then
            Status := Invalid_Header;
            return Empty;
         end if;
         declare
            Flags    : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 8);
            Method   : constant Interfaces.Unsigned_16 :=
              ZIP_U16_At (Archive_Image, Pos + 10);
            Crc      : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 16);
            Comp_32  : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 20);
            Unc_32   : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 24);
            Name_Len : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 28));
            Extra_Len : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 30));
            Cmt_Len  : constant Natural :=
              Natural (ZIP_U16_At (Archive_Image, Pos + 32));
            Off_32   : constant Interfaces.Unsigned_32 :=
              ZIP_U32_At (Archive_Image, Pos + 42);
            Name_First : constant Natural := Pos + 46;
         begin
            if Name_First + Name_Len + Extra_Len + Cmt_Len - 1 >
              Archive_Image'Last
            then
               Status := Invalid_Header;
               return Empty;
            end if;

            if ZIP_Name_Equals
              (Archive_Image, Name_First, Name_Len, Entry_Name)
            then
               if (Flags and 1) /= 0 then
                  --  Encrypted. This entry point takes no password, so say
                  --  that one is needed rather than blaming the method: the
                  --  method is very often Stored or Deflate, which this
                  --  reader handles perfectly well once it can decrypt.
                  Status := Password_Required;
                  return Empty;
               end if;
               if Method not in 0 .. 6 | 8 | 9 | 95 then
                  --  Non-Deflate methods go through the codec bridge.
                  return Extract_External
                    (Archive_Image, Entry_Name, "", Status, Check_CRC);
               end if;

               declare
                  Comp, Unc, Off : Interfaces.Unsigned_64 := 0;
               begin
                  if not Resolve_ZIP64_Central_Fields
                    (Archive_Image, Name_First + Name_Len, Extra_Len,
                     Comp_32, Unc_32, Off_32, Comp, Unc, Off)
                  then
                     Comp := Interfaces.Unsigned_64 (Comp_32);
                     Unc  := Interfaces.Unsigned_64 (Unc_32);
                     Off  := Interfaces.Unsigned_64 (Off_32);
                  end if;
                  if Off > Interfaces.Unsigned_64 (Natural'Last)
                    or else Comp > Interfaces.Unsigned_64 (Natural'Last)
                    or else Unc > Interfaces.Unsigned_64 (Natural'Last)
                  then
                     Status := Unsupported_Method;
                     return Empty;
                  end if;

                  declare
                     Local : constant Natural :=
                       Origin + Natural (Off);
                  begin
                     if Local < Archive_Image'First
                       or else Local + 29 > Archive_Image'Last
                       or else ZIP_U32_At (Archive_Image, Local) /=
                         16#0403_4B50#
                     then
                        Status := Unexpected_End_Of_Input;
                        return Empty;
                     end if;
                     declare
                        L_Name : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 26));
                        L_Extra : constant Natural :=
                          Natural (ZIP_U16_At (Archive_Image, Local + 28));
                        Data_First : constant Natural :=
                          Local + 30 + L_Name + L_Extra;
                        Comp_Len   : constant Natural := Natural (Comp);
                        Unc_Len    : constant Natural := Natural (Unc);
                     begin
                        if Data_First > Archive_Image'Last + 1
                          or else (Comp_Len > 0
                                   and then Comp_Len - 1 >
                                     Archive_Image'Last - Data_First)
                        then
                           Status := Unexpected_End_Of_Input;
                           return Empty;
                        end if;
                        declare
                           Payload : Byte_Array renames Archive_Image (Data_First .. Data_First + Comp_Len - 1);
                           Dec_Status : Status_Code := Ok;
                           function Checked (Plain : Byte_Array) return Byte_Array is
                           begin
                              if Dec_Status /= Ok then
                                 Status := Dec_Status;
                                 return Empty;
                              elsif Plain'Length /= Unc_Len
                                or else (Check_CRC and then Compute_CRC32 (Plain) /= Crc)
                              then
                                 Status := Invalid_Checksum;
                                 return Empty;
                              end if;
                              Status := Ok;
                              return Plain;
                           end Checked;
                        begin
                           if Method = 0 then
                              if Comp_Len = 0 then
                                 return Checked (Empty);
                              end if;
                              return Checked (Payload);
                           elsif Method in 1 .. 6 then
                              return Checked (ZIP_Legacy.Expand (Payload, Method, Flags, Unc_Len, Dec_Status));
                           elsif Method = 95 then
                              return Checked (XZ (Payload, Unc_Len, Dec_Status));
                           elsif Method = 9 then
                              return Checked (Deflate64.Expand (Payload, Unc_Len, Dec_Status));
                           end if;
                           return Checked (Inflate_Raw (Payload, Dec_Status));
                        end;
                     end;
                  end;
               end;
            end if;
            Pos := Name_First + Name_Len + Extra_Len + Cmt_Len;
         end;
      end loop;

      Status := Unsupported_Method;
      return Empty;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Extract_Checked;

   function Extract_ZIP
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array
   is (Extract_Checked (Archive_Image, Entry_Name, Status, True));

   function List_CAB_Entries
     (Volume_Paths : Text_Array;
      Status        : out Status_Code; Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array is
   begin
      return Zlib.Cab_Reader.List_Entries (Volume_Paths, Status, Limits);
   end List_CAB_Entries;

   function List_CAB_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array is
   begin
      return Zlib.Cab_Reader.List_Entries (Archive_Image, Status);
   end List_CAB_Entries;

   procedure Extract_CAB
     (Volume_Paths : Text_Array; Entry_Name : String;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Limits : Archive_Limits := (others => <>))
   is
   begin
      Cab_Reader.Extract_Entry (Volume_Paths, Entry_Name, Consumer, Status, Limits);
   end Extract_CAB;

   function Extract_CAB
     (Volume_Paths : Text_Array;
      Entry_Name    : String;
      Status        : out Status_Code; Limits : Archive_Limits := (others => <>)) return Byte_Array is
   begin
      return Zlib.Cab_Reader.Extract_Entry (Volume_Paths, Entry_Name, Status, Limits);
   end Extract_CAB;

   function Extract_CAB
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array is
   begin
      return Zlib.Cab_Reader.Extract_Entry (Archive_Image, Entry_Name, Status);
   end Extract_CAB;

   function List_Ar_File_Entries
     (Archive_Path : String;
      Status       : out Status_Code) return Archive_Entry_Array is
   begin
      return Zlib.Ar_Reader.List_Entries (Archive_Path, Status);
   end List_Ar_File_Entries;

   procedure Extract_Ar_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code) is
   begin
      Zlib.Ar_Reader.Extract_Entry (Archive_Path, Entry_Name, Consumer, Status);
   end Extract_Ar_File_Entry;

   function List_Cpio_File_Entries
     (Archive_Path : String;
      Status       : out Status_Code) return Archive_Entry_Array is
   begin
      return Zlib.Cpio_Reader.List_Entries (Archive_Path, Status);
   end List_Cpio_File_Entries;

   procedure Extract_Cpio_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code) is
   begin
      Zlib.Cpio_Reader.Extract_Entry
        (Archive_Path, Entry_Name, Consumer, Status);
   end Extract_Cpio_File_Entry;

   function List_Iso_File_Entries
     (Archive_Path : String;
      Status       : out Status_Code) return Archive_Entry_Array is
   begin
      return Zlib.Iso_Reader.List_Entries (Archive_Path, Status);
   end List_Iso_File_Entries;

   procedure Extract_Iso_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code) is
   begin
      Zlib.Iso_Reader.Extract_Entry
        (Archive_Path, Entry_Name, Consumer, Status);
   end Extract_Iso_File_Entry;

   function List_Rar_File_Entries
     (Volume_Paths : Text_Array;
      Status       : out Status_Code; Password : String := "";
      Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array is
   begin
      return Zlib.Rar_Reader.List_Entries (Volume_Paths, Status, Password, Limits);
   end List_Rar_File_Entries;

   function List_Rar_File_Entries
     (Archive_Path : String;
      Status       : out Status_Code; Password : String := "";
      Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array is
   begin
      return Zlib.Rar_Reader.List_Entries
        (Text_Array'[1 => Ada.Strings.Unbounded.To_Unbounded_String (Archive_Path)], Status, Password, Limits);
   end List_Rar_File_Entries;

   procedure Extract_Rar_File_Entry
     (Volume_Paths : Text_Array;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code; Password : String := "";
      Max_Temporary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Limits : Archive_Limits := (others => <>);
      Allow_Unverified : Boolean := False) is
   begin
      Zlib.Rar_Reader.Extract_Entry
        (Volume_Paths, Entry_Name, Consumer, Status, Password, Max_Temporary_Bytes, Limits, Allow_Unverified);
   end Extract_Rar_File_Entry;

   procedure Extract_Rar_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code; Password : String := "";
      Max_Temporary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Limits : Archive_Limits := (others => <>);
      Allow_Unverified : Boolean := False) is
   begin
      Zlib.Rar_Reader.Extract_Entry
        (Text_Array'[1 => Ada.Strings.Unbounded.To_Unbounded_String (Archive_Path)],
         Entry_Name, Consumer, Status, Password, Max_Temporary_Bytes, Limits, Allow_Unverified);
   end Extract_Rar_File_Entry;

   function Compress_ZIP_Native_BZip2_File
     (Input_Path        : String;
      Method            : out Interfaces.Unsigned_16;
      Crc32             : out Interfaces.Unsigned_32;
      Uncompressed_Size : out Interfaces.Unsigned_64;
      Status            : out Status_Code) return Byte_Array
   is
      Empty       : constant Byte_Array (1 .. 0) := [others => 0];
      Read_Status : Status_Code := Ok;
   begin
      Method := 0;
      Crc32 := 0;
      Uncompressed_Size := 0;
      Status := Unsupported_Method;

      if not Zlib.Native_Files.Exists (Input_Path) then
         Status := Input_File_Error;
         return Empty;
      end if;

      declare
         Plain : constant Byte_Array := Read_File (Input_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return Empty;
         end if;

         if Interfaces.Unsigned_64 (Plain'Length) >
           Interfaces.Unsigned_64 (Interfaces.C.unsigned'Last)
         then
            Status := Unsupported_Method;
            return Empty;
         end if;

         declare
            Result     : Status_Code;
            Compressed : constant Byte_Array :=
              Zlib.BZip2_Encoder.Encode (Plain, 9, Result);
         begin
            if Result /= Ok then
               Status := Unsupported_Method;
               return Empty;
            end if;

            Method := 12;
            Crc32 := Compute_CRC32 (Plain);
            Uncompressed_Size := Interfaces.Unsigned_64 (Plain'Length);
            Status := Ok;
            return Compressed;
         end;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Compress_ZIP_Native_BZip2_File;

   function Compress_ZIP_Native_Zstd_File
     (Input_Path        : String;
      Method            : out Interfaces.Unsigned_16;
      Crc32             : out Interfaces.Unsigned_32;
      Uncompressed_Size : out Interfaces.Unsigned_64;
      Status            : out Status_Code) return Byte_Array
   is
      Empty       : constant Byte_Array (1 .. 0) := [others => 0];
      Read_Status : Status_Code := Ok;
   begin
      Method := 0;
      Crc32 := 0;
      Uncompressed_Size := 0;
      Status := Unsupported_Method;

      if not Zlib.Native_Files.Exists (Input_Path) then
         Status := Input_File_Error;
         return Empty;
      end if;

      declare
         Plain : constant Byte_Array := Read_File (Input_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return Empty;
         end if;

         declare
            Result     : Status_Code;
            Compressed : constant Byte_Array :=
              Zlib.Zstd_Encoder.Encode (Plain, Result);
         begin
            if Result /= Ok then
               Status := Unsupported_Method;
               return Empty;
            end if;

            Method := 93;
            Crc32 := Compute_CRC32 (Plain);
            Uncompressed_Size := Interfaces.Unsigned_64 (Plain'Length);
            Status := Ok;
            return Compressed;
         end;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      return Empty;
      when others =>
         Status := Unsupported_Method;
      return Empty;
   end Compress_ZIP_Native_Zstd_File;

   function ZIP_LZMA_Payload (Plain : Byte_Array) return Byte_Array is
      LZMA_Props : Byte := LZMA_Default_Props;
      Raw_Output : constant Byte_Array :=
        LZMA_Encode_Selected (Plain, LZMA_Props);
      Props : constant Byte_Array (1 .. 5) :=
        [1 => LZMA_Props,
         2 => Byte (LZMA_Default_Dict and 16#FF#),
         3 => Byte (Interfaces.Shift_Right (LZMA_Default_Dict, 8)
                    and 16#FF#),
         4 => Byte (Interfaces.Shift_Right (LZMA_Default_Dict, 16)
                    and 16#FF#),
         5 => Byte (Interfaces.Shift_Right (LZMA_Default_Dict, 24)
                    and 16#FF#)];
      Payload_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Raw_Output'Length + 9);
      Payload : Byte_Array renames Payload_Store.Data.all;
   begin
      Payload (1) := 9;
      Payload (2) := 4;
      Payload (3) := 5;
      Payload (4) := 0;
      for I in Props'Range loop
         Payload (I + 4) := Props (I);
      end loop;
      for I in Raw_Output'Range loop
         Payload (I - Raw_Output'First + 10) := Raw_Output (I);
      end loop;
      return Payload;
   end ZIP_LZMA_Payload;

   function Compress_ZIP_Native_LZMA_File
     (Input_Path        : String;
      Method            : out Interfaces.Unsigned_16;
      Crc32             : out Interfaces.Unsigned_32;
      Uncompressed_Size : out Interfaces.Unsigned_64;
      Status            : out Status_Code) return Byte_Array
   is
      Empty       : constant Byte_Array (1 .. 0) := [others => 0];
      Read_Status : Status_Code := Ok;
   begin
      Method := 0;
      Crc32 := 0;
      Uncompressed_Size := 0;
      Status := Unsupported_Method;

      if not Zlib.Native_Files.Exists (Input_Path) then
         Status := Input_File_Error;
         return Empty;
      end if;

      declare
         Plain : constant Byte_Array := Read_File (Input_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return Empty;
         end if;

         Method := 14;
         Crc32 := Compute_CRC32 (Plain);
         Uncompressed_Size := Interfaces.Unsigned_64 (Plain'Length);
         Status := Ok;
         return ZIP_LZMA_Payload (Plain);
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      return Empty;
      when others =>
         Status := Unsupported_Method;
      return Empty;
   end Compress_ZIP_Native_LZMA_File;

   function Compress_ZIP_Native_PPMd_File
     (Input_Path        : String;
      Method            : out Interfaces.Unsigned_16;
      Crc32             : out Interfaces.Unsigned_32;
      Uncompressed_Size : out Interfaces.Unsigned_64;
      Status            : out Status_Code) return Byte_Array
   is
      Empty       : constant Byte_Array (1 .. 0) := [others => 0];
      Read_Status : Status_Code := Ok;
   begin
      Method := 0;
      Crc32 := 0;
      Uncompressed_Size := 0;
      Status := Unsupported_Method;

      if not Zlib.Native_Files.Exists (Input_Path) then
         Status := Input_File_Error;
         return Empty;
      end if;

      declare
         Plain : constant Byte_Array := Read_File (Input_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return Empty;
         end if;

         declare
            Compressed : constant Byte_Array :=
              Zlib.PPMd8.Compress (Plain);
         begin
            Method := 98;
            Crc32 := Compute_CRC32 (Plain);
            Uncompressed_Size := Interfaces.Unsigned_64 (Plain'Length);
            Status := Ok;
            return Compressed;
         end;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Compress_ZIP_Native_PPMd_File;

   function Compress_ZIP_External_File
     (Input_Path        : String;
      Method_Name       : String;
      Method            : out Interfaces.Unsigned_16;
      Crc32             : out Interfaces.Unsigned_32;
      Uncompressed_Size : out Interfaces.Unsigned_64;
      Status            : out Status_Code) return Byte_Array
   is
      Empty        : constant Byte_Array (1 .. 0) := [others => 0];
      Expected     : constant Interfaces.Unsigned_16 := ZIP_Method_Id (Method_Name);
   begin
      Method := 0;
      Crc32 := 0;
      Uncompressed_Size := 0;
      Status := Unsupported_Method;

      if Expected = 12 then
         return
           Compress_ZIP_Native_BZip2_File
             (Input_Path, Method, Crc32, Uncompressed_Size, Status);
      elsif Expected = 93 then
         return
           Compress_ZIP_Native_Zstd_File
             (Input_Path, Method, Crc32, Uncompressed_Size, Status);
      elsif Expected = 14 then
         return
           Compress_ZIP_Native_LZMA_File
             (Input_Path, Method, Crc32, Uncompressed_Size, Status);
      elsif Expected = 98 then
         return
           Compress_ZIP_Native_PPMd_File
             (Input_Path, Method, Crc32, Uncompressed_Size, Status);
      end if;

      if Expected = 0 then
         return Empty;
      end if;
      return Empty;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Compress_ZIP_External_File;

   procedure Encode_ZIP_Payload
     (Method : Interfaces.Unsigned_16;
      Read : not null access procedure (B : out Byte_Array; Count : out Natural);
      Write : not null access procedure (B : Byte_Array);
      Status : out Status_Code) is
   begin
      Status := Ok;
      case Method is
         when 12 => Compress_Stream (BZip2_Stream, Read, Write, Status);
         when 14 => LZMA_Encoder.Encode_ZIP (Read, Write);
         when 20 | 93 => Zstd_Compress_Stream (Read, Write);
         when 95 => Compress_Stream (XZ_Stream, Read, Write, Status);
         when 1 .. 6 | 9 => ZIP_Legacy.Encode (Read, Write, Method);
         when 98 => PPMd8.Stream (Read, Write, True, 0, Status);
         when others => Status := Unsupported_Method;
      end case;
   end Encode_ZIP_Payload;

   procedure Compress_ZIP_External_File_To_File
     (Input_Path        : String;
      Output_Path       : String;
      Method_Name       : String;
      Method            : out Interfaces.Unsigned_16;
      Crc32             : out Interfaces.Unsigned_32;
      Uncompressed_Size : out Interfaces.Unsigned_64;
      Compressed_Size   : out Interfaces.Unsigned_64;
      Status            : out Status_Code)
   is
      Source : Codec_Input;
      Target : Staged_Output.Staged_File;
      CRC : CryptoLib.Checksums.CRC32_State;
      subtype U64 is Interfaces.Unsigned_64;
      Size : U64 := 0;
      procedure Read (B : out Byte_Array; Count : out Natural) is
      begin
         Read_Codec_Input (Source, B, Count, 65_536);
         for I in B'First .. B'First + Count - 1 loop
            CryptoLib.Checksums.CRC32_Update (CRC, Stream_Element (B (I)));
         end loop;
         Uncompressed_Size := Uncompressed_Size + U64 (Count);
      end Read;
      procedure Write (B : Byte_Array) is
      begin
         if U64 (B'Length) > U64'Last - Size then
            raise Storage_Error;
         end if;
         Staged_Output.Write (Target, B);
         Size := Size + U64 (B'Length);
      end Write;
   begin
      Method := ZIP_Method_Id (Method_Name);
      Crc32 := 0;
      Uncompressed_Size := 0;
      Compressed_Size := 0;
      if Method = 0 then
         Status := Unsupported_Method;
         return;
      end if;
      Open_Codec_Input (Source, Input_Path, U64'Last);
      Staged_Output.Create (Target, Output_Path);
      CryptoLib.Checksums.CRC32_Reset (CRC);
      Encode_ZIP_Payload (Method, Read'Access, Write'Access, Status);
      SIO.Close (Source.File);
      if Status = Ok then
         Staged_Output.Commit (Target);
         Compressed_Size := Size;
         Crc32 := CryptoLib.Checksums.CRC32_Value (CRC);
      end if;
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when Staged_Output.Output_Failed => Status := Output_File_Error;
      when others => Status := Input_File_Error;
   end Compress_ZIP_External_File_To_File;

   function Seven_Zip_Output_File_Writable (Output_Path : String) return Boolean;
   function Seven_Zip_Input_Path_Readable (Input_Path : String) return Boolean;

   function Seven_Zip_Entry_Name_Valid (Entry_Name : String) return Boolean
     with SPARK_Mode => On;

   function Read_Archive_Source (Path : String; Status : out Status_Code) return Byte_Array is
   begin
      if Native_Files.Is_Link (Path) then
         Status := Ok;
         return Native_Files.Link_Data (Path);
      end if;
      return Read_File (Path, Status);
   exception
      when Storage_Error => Status := Insufficient_Memory; return [];
      when others => Status := Input_File_Error; return [];
   end Read_Archive_Source;

   procedure Seven_Zip_PPMd_File
     (Input_Path  : String;
      Output_Path : String;
      Status      : out Status_Code)
   is
   begin
      Zlib.Seven_Zip_File_Writing.Write_PPMd_File_With_Basename
        (Input_Path, Output_Path, Read_Archive_Source'Access, Write_File'Access,
         Zlib.Seven_Zip_Properties.Source_Metadata'Access, Status);
   end Seven_Zip_PPMd_File;

   procedure Seven_Zip_PPMd_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code)
   is
   begin
      Zlib.Seven_Zip_File_Writing.Write_PPMd_File_Archive
        (Input_Path, Output_Path, Entry_Name, Read_Archive_Source'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Status);
   end Seven_Zip_PPMd_File;

   procedure Append_U32_LE
     (Output : in out Byte_Vectors.Vector;
      Value  : Interfaces.Unsigned_32)
   is
   begin
      Output.Append (Byte (Value and 16#FF#));
      Output.Append (Byte (Interfaces.Shift_Right (Value, 8) and 16#FF#));
      Output.Append (Byte (Interfaces.Shift_Right (Value, 16) and 16#FF#));
      Output.Append (Byte (Interfaces.Shift_Right (Value, 24) and 16#FF#));
   end Append_U32_LE;

   procedure Append_U16_LE
     (Output : in out Byte_Vectors.Vector;
      Value  : Interfaces.Unsigned_16)
   is
   begin
      Output.Append (Byte (Value and 16#FF#));
      Output.Append (Byte (Interfaces.Shift_Right (Value, 8) and 16#FF#));
   end Append_U16_LE;

   procedure Append_Bytes
     (Output : in out Byte_Vectors.Vector;
      Data   : Byte_Array)
   is
   begin
      for B of Data loop
         Output.Append (B);
      end loop;
   end Append_Bytes;

   procedure Append_ASCII
     (Output : in out Byte_Vectors.Vector;
      Text   : String)
   is
   begin
      for Ch of Text loop
         Output.Append (Byte (Character'Pos (Ch)));
      end loop;
   end Append_ASCII;

   overriding procedure Finalize (Workspace : in out XZ_Workspace) is
      procedure Free is new Ada.Unchecked_Deallocation (XZ_Positions, XZ_Positions_Access);
      procedure Release is new Ada.Unchecked_Deallocation (Byte_Array, XZ_Buffer);
   begin
      Free (Workspace.Positions);
      for Child of Workspace.Children loop
         declare
            Drop : XZ_Work_Access := Child;
            procedure Dispose is new Ada.Unchecked_Deallocation (XZ_Workspace, XZ_Work_Access);
         begin
            Child := null;
            Dispose (Drop);
         end;
      end loop;
      Release (Workspace.Models);
   end Finalize;

   function XZ_Property (Bytes : Natural; Log : Positive) return Byte is
   begin
      if Bytes = 0 then
         return Byte (2 * (Log - 12));
      end if;
      for J in 0 .. 36 loop
         if Bytes <= (2 + J mod 2) * 2 ** (11 + J / 2) then
            return Byte (J);
         end if;
      end loop;
      raise Constraint_Error;
   end XZ_Property;

   procedure XZ_Select_Settings
     (Sample : Byte_Array; Profile : XZ_Profile; Options : in out XZ_Options; Tuning : in out XZ_Tuning)
   is
      N : constant Natural := Natural'Min (8_192, Sample'Length);
      Distinct, Text : Natural := 0;
      Seen : array (Byte) of Boolean := [others => False];
      Matches : array (0 .. 4) of Natural := [others => 0];
      Best : Natural := 0;
      Noisy : Boolean;
   begin
      for I in 0 .. N - 1 loop
         declare
            B : constant Byte := Sample (Sample'First + I);
         begin
            if not Seen (B) then
               Seen (B) := True;
               Distinct := Distinct + 1;
            end if;
            if B in 9 | 10 | 13 | 32 .. 126 then
               Text := Text + 1;
            end if;
            for K in Matches'Range loop
               if I >= 2 ** K and then B = Sample (Sample'First + I - 2 ** K) then
                  Matches (K) := Matches (K) + 1;
               end if;
            end loop;
         end;
      end loop;
      for K in Matches'Range loop
         if Matches (K) > Matches (Best) then
            Best := K;
         end if;
      end loop;
      Noisy := Distinct >= 240 and then Matches (Best) * 32 < N;
      case Profile.Goal is
         when Manual => null;
         when Favor_Speed =>
            Options.Level := (if Noisy then 1 elsif Distinct < 96 then 4 else 3);
            Tuning.Finder := Hash_Chain_4;
            Tuning.Search_Depth := 0;
         when Favor_Ratio =>
            Options.Level := (if Noisy then 5 elsif N < 512 then 7 else 9);
            Tuning.Finder := Binary_Tree;
            Tuning.Search_Depth := 0;
         when Extreme | Extreme_Max =>
            Options.Level := 9;
            Tuning.Finder := Full_Optimal;
            Tuning.Nice_Length := 273;
            Tuning.Search_Depth := (if Profile.Goal = Extreme then 512 else 4_096);
      end case;
      if Profile.Adaptive_Properties and then N >= 32 then
         if Text * 10 >= N * 9 then
            Tuning.LC := 3;
            Tuning.LP := 0;
            Tuning.PB := 0;
         else
            Tuning.PB := (if Noisy then 0 else Best);
            Tuning.LP := Natural'Min (Tuning.PB, 2);
            Tuning.LC := (if Noisy then 0 else 4 - Tuning.LP);
         end if;
      end if;
      if Profile.Dictionary_Bytes /= 0 then
         Options.Dictionary_Log := 12 + (Natural (XZ_Property (Profile.Dictionary_Bytes, 12)) + 1) / 2;
      end if;
   end XZ_Select_Settings;

   function XZ_Select_Block (Sample : Byte_Array; Maximum : XZ_Block_Size) return XZ_Block_Size is
      O : XZ_Options;
      T : XZ_Tuning;
   begin
      XZ_Select_Settings (Sample, (Goal => Favor_Speed, others => <>), O, T);
      return (case O.Level is
                 when 1 => Positive'Min (Maximum, 65_536),
                 when 3 => Positive'Min (Maximum, Positive'Max (65_536, Maximum / 2)),
                 when others => Maximum);
   end XZ_Select_Block;

   function Model_Bytes (Method : XZ_Match_Finder) return Positive is
     (196_608 + (if Method = Full_Optimal then 65_536 * 32 else 0));

   XZ_Interrupted : exception;
   procedure XZ_Pack
     (Input : Byte_Array; Workspace : in out XZ_Workspace; Options : XZ_Options; Tuning : XZ_Tuning;
      Emit : not null access procedure (Data : Byte_Array); Arena : System.Address := System.Null_Address;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Dictionary : Natural := 0; Prefix : Natural := 0; Reset_Properties : Boolean := True) is separate;

   function U32_LE_At (Input : Byte_Array; Pos : Natural) return Interfaces.Unsigned_32 is
   begin
      if Pos < Input'First or else Pos + 3 > Input'Last then
         return 0;
      end if;
      return Interfaces.Unsigned_32 (Input (Pos))
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Input (Pos + 1)), 8)
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Input (Pos + 2)), 16)
        or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Input (Pos + 3)), 24);
   end U32_LE_At;

   function U64_LE_At (Input : Byte_Array; Pos : Natural) return Interfaces.Unsigned_64 is
   begin
      if Pos < Input'First or else Pos + 7 > Input'Last then
         return 0;
      end if;
      return Interfaces.Unsigned_64 (Input (Pos))
        or Interfaces.Shift_Left (Interfaces.Unsigned_64 (Input (Pos + 1)), 8)
        or Interfaces.Shift_Left (Interfaces.Unsigned_64 (Input (Pos + 2)), 16)
        or Interfaces.Shift_Left (Interfaces.Unsigned_64 (Input (Pos + 3)), 24)
        or Interfaces.Shift_Left (Interfaces.Unsigned_64 (Input (Pos + 4)), 32)
        or Interfaces.Shift_Left (Interfaces.Unsigned_64 (Input (Pos + 5)), 40)
        or Interfaces.Shift_Left (Interfaces.Unsigned_64 (Input (Pos + 6)), 48)
        or Interfaces.Shift_Left (Interfaces.Unsigned_64 (Input (Pos + 7)), 56);
   end U64_LE_At;

   procedure Append_Padding_4 (Output : in out Byte_Vectors.Vector) is
   begin
      while Natural (Output.Length) mod 4 /= 0 loop
         Output.Append (0);
      end loop;
   end Append_Padding_4;

   procedure Append_VLI
     (Output : in out Byte_Vectors.Vector;
      Value  : Interfaces.Unsigned_64)
   is
      Current : Interfaces.Unsigned_64 := Value;
   begin
      loop
         declare
            B : Byte := Byte (Current and 16#7F#);
         begin
            Current := Interfaces.Shift_Right (Current, 7);
            if Current /= 0 then
               B := B or 16#80#;
            end if;
            Output.Append (B);
            exit when Current = 0;
         end;
      end loop;
   end Append_VLI;

   function Read_VLI
     (Input : Byte_Array;
      Pos   : in out Natural;
      Last  : Natural;
      Value : out Interfaces.Unsigned_64) return Boolean
   is
      Shift  : Natural := 0;
      Result : Interfaces.Unsigned_64 := 0;
   begin
      Value := 0;
      while Pos <= Last and then Shift < 63 loop
         declare
            B : constant Byte := Input (Pos);
            Low : constant Interfaces.Unsigned_64 :=
              Interfaces.Unsigned_64 (B and 16#7F#);
         begin
            Result := Result or Interfaces.Shift_Left (Low, Shift);
            Pos := Pos + 1;
            if (B and 16#80#) = 0 then
               Value := Result;
               return Shift = 0 or else Low /= 0;
            end if;
            Shift := Shift + 7;
         end;
      end loop;
      return False;
   end Read_VLI;

   function XZ_Digest (Input : Byte_Array) return Byte_Array is
      Context : CryptoLib.Hashes.SHA256_Context;
      Chunk : Stream_Element_Array (1 .. 4_096);
      Used : Stream_Element_Offset := 0;
      Result : Byte_Array (1 .. 32);
   begin
      CryptoLib.Hashes.Initialize_SHA256 (Context);
      for B of Input loop
         Used := Used + 1;
         Chunk (Used) := Stream_Element (B);
         if Used = Chunk'Last then
            CryptoLib.Hashes.Update (Context, Chunk);
            Used := 0;
         end if;
      end loop;
      CryptoLib.Hashes.Update (Context, Chunk (1 .. Used));
      declare
         Digest : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (Context);
      begin
         for I in Result'Range loop
            Result (I) := Byte (Digest (I));
         end loop;
      end;
      return Result;
   end XZ_Digest;

   function Valid_XZ_Offset (F : XZ_Filter) return Boolean is
     (case F.Kind is
         when XZ_Delta => F.Start_Offset = 0,
         when XZ_X86 => True,
         when XZ_Thumb | XZ_RISCV => F.Start_Offset mod 2 = 0,
         when XZ_IA64 => F.Start_Offset mod 16 = 0,
         when others => F.Start_Offset mod 4 = 0);

   procedure XZ_Convert (Data : in out Byte_Array; Filters : XZ_Filter_Array; Encoding : Boolean) is
      use Zlib.Seven_Zip_Filters;
      Arches : constant array (XZ_X86 .. XZ_ARM64) of Branch_Arch :=
        [X86, PPC, IA64, ARM, ARMT, SPARC, ARM64];
      B : Byte_Array (0 .. Data'Length - 1) with Import, Address => Data'Address;
   begin
      for J in 0 .. Filters'Length - 1 loop
         declare
            F : XZ_Filter renames Filters (if Encoding then Filters'First + J else Filters'Last - J);
            Mask : Interfaces.Unsigned_32 := 0;
            Used : Natural;
         begin
            if F.Kind = XZ_Delta then
               if Encoding then
                  for I in reverse F.Distance .. B'Last loop
                     B (I) := B (I) - B (I - F.Distance);
                  end loop;
               else
                  for I in F.Distance .. B'Last loop
                     B (I) := B (I) + B (I - F.Distance);
                  end loop;
               end if;
            elsif F.Kind = XZ_RISCV then
               XZ_RISCV_Filter.Convert (B, F.Start_Offset, Encoding, Used);
            else
               Convert_Prefix (Arches (F.Kind), B, Encoding, F.Start_Offset, Mask, Used);
            end if;
         end;
      end loop;
   end XZ_Convert;

   procedure Parse_XZ_Header
     (Header : Byte_Array; Info : in out XZ_Block_Metadata;
      Declared_Packed, Declared_Plain : out Interfaces.Unsigned_64; Status : out Status_Code) is separate;

   function Check_Bytes (Id : Byte) return Natural is
     (case Id is when 0 => 0, when 1 => 4, when 4 => 8, when 10 => 32, when others => raise Constraint_Error);

   procedure XZ_Wide_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64;
      Status : out Status_Code;
      Max_Block_Bytes : Interfaces.Unsigned_64; Max_Index_Bytes : Natural := Natural'Last;
      History : access Byte_Array := null;
      Expected : Interfaces.Unsigned_64 := 0; Check_Id : Byte := 0;
      Workers : Compression_Workers := 1; Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null;
      Failure_Stage : access XZ_Failure_Stage := null;
      Counters : access XZ_Decode_Counters := null) is separate;

   function XZ_Reservation
     (Block_Limit : Interfaces.Unsigned_64; Index_Limit : Natural; Workers : Compression_Workers)
      return Interfaces.Unsigned_64
   is
      subtype U64 is Interfaces.Unsigned_64;
      MiB : constant := 1_048_576;
   begin
      return MiB + 6 * U64 (Index_Limit) +
        (if Workers = 1 then 2 * Block_Limit else U64 (Workers) * (2 * MiB + 12 * Block_Limit));
   end XZ_Reservation;

   function XZ_Compress_Bound
     (Input_Bytes : Natural; Block_Bytes : XZ_Block_Size := XZ_Block_Size'Last)
      return Interfaces.Unsigned_64
   is
      subtype U64 is Interfaces.Unsigned_64;
      N : constant U64 := U64 (Input_Bytes);
      Blocks : constant U64 := U64'Max (1, (N + U64 (Block_Bytes) - 1) / U64 (Block_Bytes));
   begin
      --  Even a one-byte stored chunk costs at most three header bytes.
      --  A compressed chunk is emitted only if it beats stored data.
      --  Include filter properties, two sizes, check, padding and index.
      return 48 + 4 * N + 128 * Blocks;
   end XZ_Compress_Bound;

   function XZ_Planned_Finder (Profile : XZ_Profile; Finder : XZ_Match_Finder) return XZ_Match_Finder is
     (case Profile.Goal is
         when Manual => Finder,
         when Favor_Speed => Hash_Chain_4,
         when Favor_Ratio => Binary_Tree,
         when Extreme | Extreme_Max => Full_Optimal);

   function XZ_Job_Memory (Block_Bytes : XZ_Block_Size; Finder : XZ_Match_Finder)
      return Interfaces.Unsigned_64 is
     (Interfaces.Unsigned_64'Max
        (16 * 1_048_576, (if Finder in Hash_Chain | Hash_Chain_4 then 16 else 24) *
           Interfaces.Unsigned_64 (Block_Bytes)));

   procedure XZ_Plan_Encoding
     (Budget : Interfaces.Unsigned_64; Plan : out XZ_Memory_Plan; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Block_Bytes : XZ_Block_Size := 65_536;
      Workers : Compression_Workers := 1; Finder : XZ_Match_Finder := Hash_Chain;
      Profile : XZ_Profile := (others => <>))
   is
      subtype U64 is Interfaces.Unsigned_64;
      MiB : constant := 1_048_576;
      B : XZ_Block_Size := Block_Bytes;
      Cost : U64;
      Method : constant XZ_Match_Finder := XZ_Planned_Finder (Profile, Finder);
   begin
      Plan := (Options, B, 1, 0, 0);
      if Budget < 17 * MiB then
         Status := Insufficient_Memory;
         return;
      end if;
      while XZ_Job_Memory (B, Method) > Budget - MiB loop
         B := B / 2;
      end loop;
      if Profile.Dictionary_Bytes /= 0 then
         Plan.Settings.Dictionary_Log := 12 + (Natural (XZ_Property (Profile.Dictionary_Bytes, 12)) + 1) / 2;
      end if;
      while Profile.Dictionary_Bytes = 0 and then Plan.Settings.Dictionary_Log > 12
        and then 2 ** Plan.Settings.Dictionary_Log > B
      loop
         Plan.Settings.Dictionary_Log := Plan.Settings.Dictionary_Log - 1;
      end loop;
      Cost := XZ_Job_Memory (B, Method);
      Plan.Block_Bytes := B;
      Plan.Workers := Compression_Workers (U64'Min (U64 (Workers), (Budget - MiB) / Cost));
      Plan.Reserved_Bytes := MiB + U64 (Plan.Workers) * Cost;
      Plan.Arena_Bytes := XZ_Arena_Size (True, B, Plan.Settings, Method, Filtered => True);
      Status := Ok;
   end XZ_Plan_Encoding;

   function XZ_Decode_Memory
     (Block_Bytes, Index_Bytes : Natural; Workers : Compression_Workers := 1) return Interfaces.Unsigned_64 is
     (XZ_Reservation (Interfaces.Unsigned_64 (Block_Bytes), Index_Bytes, Workers));

   procedure XZ_Verify
     (Input : Byte_Array; Max_Output_Bytes : Interfaces.Unsigned_64;
      Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Index_Bytes : Natural := 4_194_304;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null)
   is
      Pos : Natural := 0;
      procedure Read (B : out Byte_Array; N : out Natural) is
      begin
         N := Natural'Min (B'Length, Input'Length - Pos);
         if N > 0 then
            B (B'First .. B'First + N - 1) := Input (Input'First + Pos .. Input'First + (Pos + N - 1));
            Pos := Pos + N;
         end if;
      end Read;
      procedure Discard (B : Byte_Array; More : in out Boolean) is null;
   begin
      XZ_Wide_Stream (Read'Access, Discard'Access, Max_Output_Bytes, Decoded_Size, Status,
                      Max_Output_Bytes, Max_Index_Bytes, Progress => Progress,
                      Max_Dictionary_Bytes => Max_Dictionary_Bytes, Diagnostic => Diagnostic);
   end XZ_Verify;

   procedure XZ_Verify_File
     (Path : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Index_Bytes : Natural := 4_194_304;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null)
   is
      Input : Codec_Input;
      procedure Read (B : out Byte_Array; N : out Natural) is
      begin
         Read_Codec_Input (Input, B, N);
      end Read;
      procedure Discard (B : Byte_Array; More : in out Boolean) is null;
   begin
      Decoded_Size := 0;
      Open_Codec_Input (Input, Path, Interfaces.Unsigned_64'Last);
      XZ_Wide_Stream (Read'Access, Discard'Access, Max_Output_Bytes, Decoded_Size, Status,
                      Max_Output_Bytes, Max_Index_Bytes, Progress => Progress,
                      Max_Dictionary_Bytes => Max_Dictionary_Bytes, Diagnostic => Diagnostic);
      SIO.Close (Input.File);
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when others => Status := Input_File_Error;
   end XZ_Verify_File;

   procedure XZ_Plan_Decoding
     (Budget : Interfaces.Unsigned_64; Block_Bytes, Index_Bytes : Natural;
      Requested : Compression_Workers; Workers : out Compression_Workers;
      Reserved_Bytes : out Interfaces.Unsigned_64; Status : out Status_Code) is
   begin
      Workers := Requested;
      loop
         Reserved_Bytes := XZ_Decode_Memory (Block_Bytes, Index_Bytes, Workers);
         exit when Reserved_Bytes <= Budget or else Workers = 1;
         Workers := Workers - 1;
      end loop;
      Status := (if Reserved_Bytes <= Budget then Ok else Insufficient_Memory);
   end XZ_Plan_Decoding;

   procedure XZ_Decode_Stream_64
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64;
      Status : out Status_Code; Max_Block_Bytes : Natural := Natural'Last; Max_Index_Bytes : Natural := 4_194_304;
      Workers : Compression_Workers := 1; Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null) is
      Actual : Compression_Workers;
      Space : Interfaces.Unsigned_64;
      Limit : constant Interfaces.Unsigned_64 :=
        Interfaces.Unsigned_64'Min (Max_Output_Bytes, Interfaces.Unsigned_64 (Max_Block_Bytes));
   begin
      Decoded_Size := 0;
      XZ_Plan_Decoding (Max_Memory_Bytes, Natural (Limit), Max_Index_Bytes, Workers, Actual, Space, Status);
      if Status = Ok then
         XZ_Wide_Stream (Read, Consumer, Max_Output_Bytes, Decoded_Size, Status, Limit, Max_Index_Bytes,
                         Workers => Actual, Max_Dictionary_Bytes => Max_Dictionary_Bytes, Diagnostic => Diagnostic,
                         Progress => Progress);
      end if;
   end XZ_Decode_Stream_64;

   procedure XZ_File_To_Consumer_64
     (Path : String; Max_Input_Bytes, Max_Output_Bytes : Interfaces.Unsigned_64;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null) is
      Input : Codec_Input;
      procedure Read (B : out Byte_Array; N : out Natural) is
      begin
         Read_Codec_Input (Input, B, N);
      end Read;
   begin
      Decoded_Size := 0;
      Open_Codec_Input (Input, Path, Max_Input_Bytes);
      XZ_Decode_Stream_64 (Read'Access, Consumer, Max_Output_Bytes, Decoded_Size, Status,
                           Max_Dictionary_Bytes => Max_Dictionary_Bytes, Diagnostic => Diagnostic,
                           Progress => Progress);
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when SIO.Use_Error | SIO.Name_Error | SIO.Device_Error | SIO.End_Error | SIO.Data_Error =>
         Status := Input_File_Error;
   end XZ_File_To_Consumer_64;

   procedure XZ_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Block_Bytes : Natural := Natural'Last; Max_Index_Bytes : Natural := Natural'Last;
      Workers : Compression_Workers := 1;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) is
   begin
      if XZ_Reservation (Interfaces.Unsigned_64 (Natural'Min (Max_Output_Bytes, Max_Block_Bytes)),
                         Max_Index_Bytes, Workers) > Max_Memory_Bytes
      then
         Decoded_Size := 0;
         Status := Insufficient_Memory;
         return;
      end if;
      XZ_Wide_Stream (Read, Consumer, Interfaces.Unsigned_64 (Max_Output_Bytes), Decoded_Size, Status,
                      Interfaces.Unsigned_64 (Max_Block_Bytes), Max_Index_Bytes,
                      Workers => Workers, Cancel => Cancel, Progress => Progress);
   end XZ_Decompress_Stream;

   function XZ
     (Input : Byte_Array; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array is
     (XZ (Input, Natural'Last, Status, Progress));

   function XZ
     (Input : Byte_Array; Max_Output_Bytes : Natural; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array
   is
      Offset : Natural := 0;
      Total : Interfaces.Unsigned_64;
      Output : Byte_Vectors.Vector;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Input'Length - Offset);
         if Count > 0 then
            Bytes (Bytes'First .. Bytes'First + Count - 1) :=
              Input (Input'First + Offset .. Input'First + Offset + Count - 1);
            Offset := Offset + Count;
         end if;
      end Read;
      procedure Consume (Bytes : Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
      begin
         for B of Bytes loop
            Output.Append (B);
         end loop;
      end Consume;
   begin
      XZ_Decompress_Stream (Read'Access, Consume'Access, Max_Output_Bytes, Total, Status, Progress => Progress);
      if Status /= Ok then
         return [];
      end if;
      return To_Byte_Array (Output);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [];
   end XZ;

   procedure Append_XZ_Footer
     (Output, Index : in out Byte_Vectors.Vector; Id : Byte) is
   begin
      Append_Padding_4 (Index);
      Append_Bytes (Output, To_Byte_Array (Index));
      Append_U32_LE (Output, Compute_CRC32 (To_Byte_Array (Index)));

      declare
         Index_Total_Size : constant Interfaces.Unsigned_32 :=
           Interfaces.Unsigned_32 (Natural (Index.Length) + 4);
         Backward_Size : constant Interfaces.Unsigned_32 :=
           Index_Total_Size / 4 - 1;
         Footer : Byte_Vectors.Vector;
      begin
         Append_U32_LE (Footer, Backward_Size);
         Footer.Append (0);
         Footer.Append (Id);
         Append_U32_LE (Output, Compute_CRC32 (To_Byte_Array (Footer)));
         Append_Bytes (Output, To_Byte_Array (Footer));
         Output.Append (Byte (Character'Pos ('Y')));
         Output.Append (Byte (Character'Pos ('Z')));
      end;

   end Append_XZ_Footer;
   --  Scan chunk lengths without decoding or revisiting earlier payloads.
   --  Need is the next exact input boundary, zero for a complete block.
   procedure XZ_Measure
     (Data : Byte_Array; Id : Byte; Limit : Natural; Scan : in out XZ_Scan_State;
      Need : out Natural; Status : out Status_Code) is separate;

   procedure XZ_Verify
     (Data : Byte_Array; Id : Byte; Scan : XZ_Scan_State; Plain : in out Heap_Bytes.Holder;
      Status : out Status_Code)
   is
      Pos, Used : Natural := 0;
      Total : Interfaces.Unsigned_64;
      procedure Supply (B : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (B'Length, Data'Length - Pos);
         B (B'First .. B'First - 1 + Count) := Data (Data'First + Pos .. Data'First + Pos - 1 + Count);
         Pos := Pos + Count;
      end Supply;
      procedure Consume (B : Byte_Array; Continue : in out Boolean) is
      begin
         Plain.Data (Used + 1 .. Used + B'Length) := B;
         Used := Used + B'Length;
         Continue := True;
      end Consume;
   begin
      Heap_Bytes.Allocate (Plain, Scan.Plain);
      XZ_Wide_Stream (Supply'Access, Consume'Access, Interfaces.Unsigned_64 (Scan.Plain), Total, Status,
                      Interfaces.Unsigned_64 (Scan.Plain), Expected => Interfaces.Unsigned_64 (Scan.Unpadded),
                      Check_Id => Id);
      if Status = Ok and then Used /= Scan.Plain then
         Status := Invalid_Header;
      end if;
   end XZ_Verify;

   XZ_Magic : constant Byte_Array := [16#FD#, 55, 122, 88, 90, 0];
   procedure XZ_Salvage
     (Input : Byte_Array; Max_Output_Bytes : Natural;
      Consumer : not null access procedure
        (File_Offset : Natural; Data : Byte_Array; Code : Byte; Unpadded : Natural; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only) is separate;

   procedure XZ_Recover
     (Input : Byte_Array; Max_Output_Bytes : Natural;
      Consumer : not null access procedure (File_Offset : Natural; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only) is
      procedure Send (Offset : Natural; Data : Byte_Array; Code : Byte; Unpadded : Natural; More : in out Boolean) is
         pragma Unreferenced (Code, Unpadded);
      begin
         Consumer (Offset, Data, More);
      end Send;
   begin
      XZ_Salvage (Input, Max_Output_Bytes, Send'Access, Recovered, Status, Max_Block_Bytes, Progress, Policy);
   end XZ_Recover;

   function XZ_Rebuild_Index
     (Input : Byte_Array; Max_Output_Bytes : Natural; Recovered : out Natural; Status : out Status_Code;
      Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only)
      return Byte_Array is
      Output, Records : Byte_Vectors.Vector;
      Count : Natural := 0;
      Current : Byte := 255;
      procedure Finish is
         Fields : Byte_Vectors.Vector;
      begin
         if Count > 0 then
            Fields.Append (0);
            Append_VLI (Fields, Interfaces.Unsigned_64 (Count));
            Fields.Append (Records);
            Append_XZ_Footer (Output, Fields, Current);
            Count := 0;
            Records.Clear;
         end if;
      end Finish;
      procedure Keep (Offset : Natural; Data : Byte_Array; Code : Byte; Unpadded : Natural; More : in out Boolean) is
         pragma Unreferenced (More);
         First : constant Natural := Input'First + Offset;
      begin
         if Current /= Code then
            Finish;
            Current := Code;
            Append_Bytes (Output, XZ_Magic);
            Output.Append (0);
            Output.Append (Code);
            Append_U32_LE (Output, Compute_XZ_CRC32 ([0, Code]));
         end if;
         Append_Bytes (Output, Input (First .. First + ((Unpadded + 3) / 4 * 4 - 1)));
         Append_VLI (Records, Interfaces.Unsigned_64 (Unpadded));
         Append_VLI (Records, Interfaces.Unsigned_64 (Data'Length));
         Count := Count + 1;
      end Keep;
   begin
      XZ_Salvage (Input, Max_Output_Bytes, Keep'Access, Recovered, Status, Max_Block_Bytes, Progress, Policy);
      if Status /= Ok then
         return [];
      end if;
      Finish;
      return To_Byte_Array (Output);
   exception
      when Storage_Error | Constraint_Error =>
         Status := Insufficient_Memory;
         return [];
   end XZ_Rebuild_Index;

   procedure XZ_Open_Recovery (Index : in out XZ_Seek_Index; Path : String; Status : out Status_Code);

   function XZ_JSON (Stats : XZ_Decode_Statistics) return String is
     ("{""stream"":" & Stats.Location.Stream_Number'Image &
      ",""block"":" & Stats.Location.Block_Number'Image &
      ",""file_offset"":" & Stats.Location.File_Offset'Image &
      ",""plain_offset"":" & Stats.Location.Plain_Offset'Image &
      ",""packed_bytes"":" & Stats.Packed_Bytes'Image &
      ",""plain_bytes"":" & Stats.Plain_Bytes'Image &
      ",""produced_bytes"":" & Stats.Produced_Bytes'Image &
      ",""detection_offset"":" & Stats.Detection_Offset'Image &
      ",""literals"": " & Stats.Counters.Literals'Image &
      ",""matches"": " & Stats.Counters.Matches'Image &
      ",""repetitions"": " & Stats.Counters.Repetitions'Image &
      ",""short_reps"": " & Stats.Counters.Short_Reps'Image &
      ",""matched_bytes"": " & Stats.Counters.Matched_Bytes'Image &
      ",""stored_bytes"": " & Stats.Counters.Stored_Bytes'Image &
      ",""dictionary_resets"": " & Stats.Counters.Dictionary_Resets'Image &
      ",""maximum_distance"": " & Stats.Counters.Maximum_Distance'Image &
      ",""peak_history"": " & Stats.Counters.Peak_History'Image &
      ",""elapsed"":" & Stats.Elapsed'Image &
      ",""stage"": """ & Stats.Stage'Image & """" &
      ",""status"": """ & Stats.Result'Image & """}");

   function XZ_JSON (Event : XZ_Recovery_Event) return String is
     ("{""kind"": """ & Event.Kind'Image & """" &
      ",""reason"": """ & Event.Reason'Image & """" &
      ",""file_offset"":" & Event.File_Offset'Image &
      ",""packed_bytes"":" & Event.Packed_Bytes'Image &
      ",""recovered_offset"":" & Event.Recovered_Offset'Image &
      ",""plain_bytes"":" & Event.Plain_Bytes'Image & "}");

   function XZ_JSON (Extent : XZ_Fragment_Extent) return String is
     ("{""confidence"": """ & Extent.Confidence'Image & """" &
      ",""available"":" & (if Extent.Available then "true" else "false") &
      ",""file_offset"":" & Extent.File_Offset'Image &
      ",""packed_bytes"":" & Extent.Packed_Bytes'Image &
      ",""plain_offset"":" & Extent.Plain_Offset'Image &
      ",""plain_bytes"":" & Extent.Plain_Bytes'Image & "}");

   procedure XZ_Recover_Tail
     (Block : Byte_Array; Output : in out Byte_Array; Written : out Natural; Status : out Status_Code;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := 67_108_864) is separate;

   procedure XZ_Scan_File
     (Path : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Consumer : not null access procedure
        (File_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only;
      Report : access procedure (Event : XZ_Recovery_Event) := null; Byte_Scan : Boolean := False;
      Strict : Boolean := False;
      Copy : access procedure (Packed : Byte_Array; Code : Byte; Unpadded, Plain : Natural) := null;
      Boundary : access procedure (Code : Byte; Padding : Interfaces.Unsigned_64) := null) is separate;

   procedure XZ_Recover_File
     (Path : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Consumer : not null access procedure
        (File_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only;
      Report : access procedure (Event : XZ_Recovery_Event) := null; Byte_Scan : Boolean := False) is
   begin
      XZ_Scan_File (Path, Max_Output_Bytes, Consumer, Recovered, Status, Max_Block_Bytes,
                    Progress, Policy, Report, Byte_Scan);
   end XZ_Recover_File;

   procedure XZ_Rebuild_Index_File
     (Path, Destination : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only;
      Report : access procedure (Event : XZ_Recovery_Event) := null; Strict : Boolean := False;
      Preserve_Layout : Boolean := False) is
      Target : Staged_Output.Staged_File;
      procedure Ignore (Pos : Interfaces.Unsigned_64; Data : Byte_Array; More : in out Boolean) is null;
      Records : Byte_Vectors.Vector;
      Active : Byte := 255;
      Count : Natural := 0;
      procedure Boundary (Code : Byte; Padding : Interfaces.Unsigned_64) is
         Frame, Fields : Byte_Vectors.Vector;
         Left : Interfaces.Unsigned_64 := Padding;
         Zeros : constant Byte_Array (1 .. 4_096) := [others => 0];
      begin
         if Active /= 255 then
            Fields.Append (0);
            Append_VLI (Fields, Interfaces.Unsigned_64 (Count));
            Fields.Append (Records);
            Append_XZ_Footer (Frame, Fields, Active);
            Staged_Output.Write (Target, To_Byte_Array (Frame));
            Frame.Clear;
            Records.Clear;
            Count := 0;
            while Left > 0 loop
               declare
                  N : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Min (Left, Zeros'Length);
               begin
                  Staged_Output.Write (Target, Zeros (1 .. Natural (N)));
                  Left := Left - N;
               end;
            end loop;
         end if;
         Active := Code;
         if Code /= 255 then
            Append_Bytes (Frame, XZ_Magic);
            Frame.Append (0);
            Frame.Append (Code);
            Append_U32_LE (Frame, Compute_XZ_CRC32 ([0, Code]));
            Staged_Output.Write (Target, To_Byte_Array (Frame));
         end if;
      end Boundary;
      procedure Write_Block (Packed : Byte_Array; Code : Byte; Unpadded, Plain : Natural) is
      begin
         if Active /= Code then
            Boundary (Code, 0);
         end if;
         Staged_Output.Write (Target, Packed);
         Append_VLI (Records, Interfaces.Unsigned_64 (Unpadded));
         Append_VLI (Records, Interfaces.Unsigned_64 (Plain));
         Count := Count + 1;
         if not Preserve_Layout then
            Boundary (255, 0);
         end if;
      end Write_Block;
   begin
      Recovered := 0;
      Staged_Output.Create (Target, Destination);
      XZ_Scan_File (Path, Max_Output_Bytes, Ignore'Access, Recovered, Status, Max_Block_Bytes,
                    Progress, Policy, Report, False, Strict, Write_Block'Access,
                    (if Preserve_Layout then Boundary'Access else null));
      if Status = Ok then
         Staged_Output.Commit (Target);
      end if;
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when Staged_Output.Output_Failed => Status := Output_File_Error;
   end XZ_Rebuild_Index_File;

   procedure XZ_Repair_File
     (Path, Destination : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only;
      Report : access procedure (Event : XZ_Recovery_Event) := null; Strict : Boolean := False) is
      Target : Staged_Output.Staged_File;
      Session : XZ_Session;
      procedure Emit (Data : Byte_Array) is
      begin
         Staged_Output.Write (Target, Data);
      end Emit;
      procedure Keep (Offset : Interfaces.Unsigned_64; Data : Byte_Array; More : in out Boolean) is
         pragma Unreferenced (Offset, More);
      begin
         XZ_Update (Session, Data, Emit'Access);
      end Keep;
   begin
      Recovered := 0;
      Staged_Output.Create (Target, Destination);
      XZ_Start (Session, True, Check => XZ_CRC64, Single_Stream => True,
                Spill_Threshold => 65_536, Max_Index_Bytes => Positive'Last);
      XZ_Scan_File (Path, Max_Output_Bytes, Keep'Access, Recovered, Status, Max_Block_Bytes,
                    Progress, Policy, Report, False, Strict);
      if Status = Ok then
         XZ_Finish (Session, Emit'Access);
         Staged_Output.Commit (Target);
      end if;
   exception
      when Storage_Error | Zlib_Error => Status := Insufficient_Memory;
      when Staged_Output.Output_Failed => Status := Output_File_Error;
   end XZ_Repair_File;

   type XZ_Phase is
     (Signature, Block_Start, Block_Header, Payload, Block_Check, Trailer, Padding, Raw_End, Packed_Block);
   type XZ_Task_Job is record
      Input, Output, Arena : System.Address;
      N, Capacity, Scratch : Natural;
      Encoding : Boolean;
      Settings : XZ_Options;
      Tuning : XZ_Tuning;
      Check : XZ_Check;
   end record;
   type XZ_Operation is access procedure (Slot : Positive; Result : out Status_Code);
   task type XZ_Arena_Worker is
      entry Compute (Op : XZ_Operation; Slot : Positive);
      entry Start (Item : XZ_Task_Job);
      entry Join (Size : out Natural; Result : out Status_Code);
      entry Quit;
   end XZ_Arena_Worker;
   task body XZ_Arena_Worker is separate;
   type XZ_Thread is access XZ_Arena_Worker;
   type XZ_Threads is array (Compression_Workers) of XZ_Thread;
   type XZ_Pool_Data is limited record
      Threads : XZ_Threads;
      Width : Compression_Workers;
   end record;

   overriding procedure Finalize (Pool : in out XZ_Worker_Pool) is
      procedure Free is new Ada.Unchecked_Deallocation (XZ_Pool_Data, XZ_Pool_Access);
      procedure Delete is new Ada.Unchecked_Deallocation (XZ_Arena_Worker, XZ_Thread);
   begin
      if Pool.Data /= null then
         for T of Pool.Data.Threads loop
            if T /= null then
               begin
                  T.Quit;
               exception
                  when Tasking_Error => null;
               end;
               while not T'Terminated loop
                  delay 0.000_1;
               end loop;
               Delete (T);
            end if;
         end loop;
         Free (Pool.Data);
      end if;
   end Finalize;

   procedure XZ_Release (Pool : in out XZ_Worker_Pool) renames Finalize;

   procedure XZ_Prepare (Pool : in out XZ_Worker_Pool; Workers : Compression_Workers; Status : out Status_Code) is
   begin
      Finalize (Pool);
      Pool.Data := new XZ_Pool_Data;
      Pool.Data.Width := Workers;
      for J in 1 .. Workers loop
         Pool.Data.Threads (J) := new XZ_Arena_Worker;
      end loop;
      Status := Ok;
   exception
      when Storage_Error | Tasking_Error =>
         Finalize (Pool);
         Status := Insufficient_Memory;
   end XZ_Prepare;

   --  The operation can borrow its caller's frame. All started tasks must
   --  rendezvous before that frame is released, including on partial startup.
   procedure XZ_Execute
     (Pool : in out XZ_Worker_Pool; Count : Compression_Workers; Op : XZ_Operation; Status : out Status_Code)
   is
      Started, Joined, Dummy : Natural := 0;
      Local : Status_Code;
   begin
      Status := Ok;
      for I in 1 .. Count loop
         Pool.Data.Threads (I).Compute (Op, I);
         Started := I;
      end loop;
      for I in 1 .. Started loop
         Joined := I;
         Pool.Data.Threads (I).Join (Dummy, Local);
         if Status = Ok then
            Status := Local;
         end if;
      end loop;
   exception
      when Storage_Error | Tasking_Error =>
         for I in Joined + 1 .. Started loop
            begin
               Pool.Data.Threads (I).Join (Dummy, Local);
            exception
               when Tasking_Error => null;
            end;
         end loop;
         Status := Insufficient_Memory;
   end XZ_Execute;

   type XZ_Queued_Block is limited record
      Settings : XZ_Options;
      Profile : XZ_Profile;
      Data, Result : Heap_Bytes.Holder;
      Work : XZ_Workspace;
      Length, Count, Prefix : Natural := 0;
      Filters : XZ_Filter_Array (1 .. 3);
      Tuning : XZ_Tuning;
      Scan : XZ_Scan_State;
   end record;
   type XZ_Block_Queue is array (Compression_Workers) of XZ_Queued_Block;
   type XZ_Session_Data is limited record
      Queue : XZ_Block_Queue;
      Pool : XZ_Worker_Pool;
      Target_Rate, Trial_Budget, Trials : Interfaces.Unsigned_64 := 0;
      Rate_Scale : Long_Float := 1.0;
      Adaptive_Workers : Boolean := False;
      Active_Width : Compression_Workers := 1;
      Trial_Interval : Positive := 1;
      Exhaustive : Boolean := False;
      Observe : XZ_Block_Observer;
      Seeded : Boolean := False;
      Filled, Padding_Bytes : Natural := 0;
      Queued, Buffered : Interfaces.Unsigned_64 := 0;
      Boundary : Boolean := False;
      Scan : XZ_Scan_State;
      Workers : Compression_Workers;
      Profile : XZ_Profile;
      Policy : XZ_Reset_Policy;
      Props_Sent : Boolean := False;
      Prefix, Spill_Threshold : Natural := 0;
      Spool, Comparison : Codec_Input;
      Compare_Left : Interfaces.Unsigned_64 := 0;
      Spilled : Interfaces.Unsigned_64 := 0;
      Dictionary_Limit : Interfaces.Unsigned_64;
      Encoding, Busy, Sent, Single, Raw, Store_Sizes : Boolean := False;
      Input_Total, Output_Total, Packed : Interfaces.Unsigned_64 := 0;
      Header_Bytes, Plain, Window : Natural := 0;
      Declared_Packed, Declared_Plain : Interfaces.Unsigned_64;
      Info : XZ_Block_Metadata;
      Decoder : LZMA2_Decoder.Context;
      History : Heap_Bytes.Holder;
      Remaining : Interfaces.Unsigned_64;
      Bound : XZ_Block_Size;
      Settings : XZ_Options;
      Tuning : XZ_Tuning;
      Check : XZ_Check;
      Filters : XZ_Filter_Array (1 .. 3);
      Count : Natural := 0;
      Work : XZ_Workspace;
      Buffer : Heap_Bytes.Holder;
      Used : Natural := 0;
      Need : Positive := 12;
      Phase : XZ_Phase := Signature;
      Id : Byte := 0;
      Blocks : Interfaces.Unsigned_64 := 0;
      Max_Index : Positive;
      Records, Expected : Byte_Vectors.Vector;
   end record;
   procedure Free_Session is new Ada.Unchecked_Deallocation (XZ_Session_Data, XZ_Session_Access);

   overriding procedure Finalize (Session : in out XZ_Session) is
   begin
      Free_Session (Session.Data);
   end Finalize;

   function XZ_Active_Workers (Session : XZ_Session) return Compression_Workers is
     (if Session.Data = null then raise Status_Error else Session.Data.Active_Width);

   function XZ_Usage (Session : XZ_Session) return XZ_Statistics is (Session.Stats);

   procedure XZ_Close (Session : in out XZ_Session) is
   begin
      if Session.Data /= null and then Session.Data.Busy then
         raise Status_Error;
      end if;
      Free_Session (Session.Data);
   end XZ_Close;

   procedure XZ_Start
     (Session : in out XZ_Session; Encoding : Boolean;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Block_Bytes : XZ_Block_Size := 65_536; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Max_Index_Bytes : Positive := 4_194_304;
      Single_Stream : Boolean := False; Raw : Boolean := False; Store_Sizes : Boolean := False;
      Workers : Compression_Workers := 1; Profile : XZ_Profile := (others => <>);
      Raw_Reset : XZ_Reset_Policy := Reset_Dictionary; Spill_Threshold : Natural := 0;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Padding_Bytes : Natural := 0; Preset : Byte_Array := []; Observe : XZ_Block_Observer := null;
      Target_Rate : Interfaces.Unsigned_64 := 0; Trial_Budget : Interfaces.Unsigned_64 := 8_388_608;
      Trial_Interval : Positive := 16; Exhaustive : Boolean := False;
      Adaptive_Workers : Boolean := False)
   is
   begin
      if Session.Data /= null then
         raise Status_Error;
      elsif Raw and then (Filters'Length /= 0 or else Tuning.Auto_Filter or else Store_Sizes or else Single_Stream) then
         raise Zlib_Error with "raw LZMA2 framing";
      elsif Encoding and then
        (Filters'Length > 3 or else Tuning.LC + Tuning.LP > 4 or else
           (for some F of Filters => not Valid_XZ_Offset (F)))
      then
         raise Zlib_Error with "unsupported XZ encoder settings";
      end if;
      if (Preset'Length /= 0 and then not Raw) or else (Observe /= null and then (Raw or else not Encoding))
        or else Padding_Bytes mod 4 /= 0
        or else (Adaptive_Workers and then (not Encoding or else Target_Rate = 0))
        or else (Target_Rate > 0 and then (not Encoding or else Raw or else Filters'Length > 0))
        or else (Raw and then (Padding_Bytes /= 0
        or else (Workers > 1 and then not Encoding and then Preset'Length > 0)
        or else Profile /= XZ_Profile'(others => <>)))
        or else (Raw and then 2 ** Options.Dictionary_Log > Max_Dictionary_Bytes)
        or else (Spill_Threshold > 0 and then (Raw or else (Encoding and not Single_Stream)))
      then
         raise Zlib_Error with "incompatible XZ session policy";
      end if;
      Session.Stats := (others => <>);
      Session.Data := new XZ_Session_Data;
      declare
         S : XZ_Session_Data renames Session.Data.all;
      begin
         S.Encoding := Encoding;
         S.Observe := Observe;
         S.Target_Rate := Target_Rate;
         S.Adaptive_Workers := Adaptive_Workers;
         S.Active_Width := (if Adaptive_Workers then 1 else Workers);
         S.Trial_Budget := Trial_Budget;
         S.Trial_Interval := Trial_Interval;
         S.Exhaustive := Exhaustive;
         if Workers > 1 then
            declare
               Result : Status_Code;
            begin
               XZ_Prepare (S.Pool, Workers, Result);
               if Result /= Ok then
                  raise Storage_Error;
               end if;
            end;
         end if;
         S.Workers := Workers;
         S.Profile := Profile;
         S.Policy := Raw_Reset;
         S.Padding_Bytes := Padding_Bytes;
         S.Spill_Threshold := Spill_Threshold;
         S.Dictionary_Limit := Max_Dictionary_Bytes;
         S.Single := Single_Stream;
         S.Raw := Raw;
         S.Store_Sizes := Store_Sizes;
         S.Window := 2 ** Options.Dictionary_Log;
         if Preset'Length > 0 then
            declare
               N : constant Positive := Positive'Min (Preset'Length, S.Window);
            begin
               S.Seeded := True;
               Heap_Bytes.Allocate (S.History, N);
               S.History.Data.all := Preset (Preset'Last - (N - 1) .. Preset'Last);
               if Encoding then
                  S.Prefix := N;
               else
                  S.Plain := N;
                  LZMA2_Decoder.Seed (S.Decoder, Preset (Preset'Last));
               end if;
            end;
         end if;
         if Raw and then not Encoding then
            S.Phase := Payload;
            S.Need := 1;
         end if;
         S.Remaining := Max_Output_Bytes;
         S.Bound := Block_Bytes;
         S.Max_Index := Max_Index_Bytes;
         if Encoding then
            S.Settings := Options;
            S.Tuning := Tuning;
            S.Check := Check;
            S.Count := Filters'Length;
            S.Filters (1 .. S.Count) := Filters;
            S.Need := (if Profile.Adaptive_Blocks then Positive'Min (8_192, Block_Bytes) else Block_Bytes);
         end if;
      end;
   exception
      when Storage_Error =>
         Free_Session (Session.Data);
         raise;
   end XZ_Start;

   procedure XZ_Set_Tuning
     (Session : in out XZ_Session; Options : XZ_Options; Tuning : XZ_Tuning;
      Profile : XZ_Profile := (others => <>)) is
   begin
      if Session.Data = null or else Session.Data.Busy or else not Session.Data.Encoding
        or else Session.Data.Raw or else Session.Data.Used /= 0
      then
         raise Status_Error;
      elsif Tuning.LC + Tuning.LP > 4 then
         raise Zlib_Error with "invalid literal settings";
      end if;
      Session.Data.Target_Rate := 0;
      Session.Data.Adaptive_Workers := False;
      Session.Data.Active_Width := Session.Data.Workers;
      Session.Data.Settings := Options;
      Session.Data.Tuning := Tuning;
      Session.Data.Profile := Profile;
      Session.Data.Need := (if Profile.Adaptive_Blocks then Positive'Min (8_192, Session.Data.Bound)
                            else Session.Data.Bound);
   end XZ_Set_Tuning;

   procedure XZ_Set_Filters (Session : in out XZ_Session; Filters : XZ_Filter_Array) is
   begin
      if Session.Data = null or else Session.Data.Busy or else not Session.Data.Encoding
        or else Session.Data.Raw or else Session.Data.Used /= 0
      then
         raise Status_Error;
      elsif Filters'Length > 3 or else (for some F of Filters => not Valid_XZ_Offset (F)) then
         raise Zlib_Error with "invalid XZ filter chain";
      end if;
      Session.Data.Target_Rate := 0;
      Session.Data.Adaptive_Workers := False;
      Session.Data.Active_Width := Session.Data.Workers;
      Session.Data.Count := Filters'Length;
      Session.Data.Filters (1 .. Filters'Length) := Filters;
      Session.Data.Tuning.Auto_Filter := False;
   end XZ_Set_Filters;

   type XZ_Action is (Update_Data, Flush_Data, Boundary_Data, Finish_Data);
   procedure XZ_Process
     (Session : in out XZ_Session; Input : Byte_Array;
      Write : not null access procedure (Data : Byte_Array); Action : XZ_Action;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Failure : access Status_Code := null) is separate;

   procedure XZ_Update
     (Session : in out XZ_Session; Input : Byte_Array; Write : not null access procedure (Data : Byte_Array);
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) is
   begin
      XZ_Process (Session, Input, Write, Update_Data, Progress);
   end XZ_Update;

   procedure XZ_Flush (Session : in out XZ_Session; Write : not null access procedure (Data : Byte_Array);
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) is
   begin
      XZ_Process (Session, [], Write, Flush_Data, Progress);
   end XZ_Flush;

   procedure XZ_End_Stream
     (Session : in out XZ_Session; Write : not null access procedure (Data : Byte_Array)) is
   begin
      if Session.Data = null or else not Session.Data.Encoding or else Session.Data.Raw then
         raise Status_Error;
      end if;
      XZ_Process (Session, [], Write, Boundary_Data);
   end XZ_End_Stream;

   procedure XZ_Finish (Session : in out XZ_Session; Write : not null access procedure (Data : Byte_Array);
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) is
   begin
      XZ_Process (Session, [], Write, Finish_Data, Progress);
   end XZ_Finish;

   package XZ_Indexes is
      subtype U64 is Interfaces.Unsigned_64;
      procedure Inspect
     (Index : in out XZ_Seek_Index; Number : Positive; Info : out XZ_Block_Metadata; Status : out Status_Code);
      procedure Close (Index : in out XZ_Seek_Index);
      procedure Open
        (Index : in out XZ_Seek_Index; Path : String; Image : Byte_Array; Budget : U64;
         Cancel : access function return Boolean;
         Progress : access function (Input_Bytes, Output_Bytes : U64) return Boolean; Status : out Status_Code;
         Storage : XZ_Index_Storage; Remote : XZ_Read_At := null; Size : U64 := 0;
         Disk, Salvage : Boolean := False);
      function Read
        (Index : in out XZ_Seek_Index; Image : Byte_Array; Offset : U64; Length : Natural; Full : Boolean;
         Workers : Compression_Workers; Max_Block_Bytes : Natural; Status : out Status_Code;
         Cancel : access function return Boolean;
         Progress : access function (Input_Bytes, Output_Bytes : U64) return Boolean) return Byte_Array;
      function From_Image
        (Input : Byte_Array; Offset : U64; Length : Natural; Full : Boolean; Workers : Compression_Workers;
         Max_Block_Bytes : Natural; Budget : U64; Cancel : access function return Boolean;
         Progress : access function (Input_Bytes, Output_Bytes : U64) return Boolean;
         Status : out Status_Code) return Byte_Array;
      procedure Clear_Cache (Index : in out XZ_Seek_Index);
      procedure Release_History (Index : in out XZ_Seek_Index);
      procedure Fragments
     (Index : in out XZ_Seek_Index; Number : Positive;
      Consumer : not null access procedure
        (File_Offset, Plain_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code;
      Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Report : access procedure (Extent : XZ_Fragment_Extent) := null; Known_Prefix : Byte_Array := []);

      procedure Persist
        (Index : in out XZ_Seek_Index; Path, Sidecar : String; Loading : Boolean; Budget : U64;
         Status : out Status_Code; Trusted : Boolean := False;
         Remote : XZ_Read_At := null; Size : U64 := 0; Direct : Boolean := False;
         Paged : Boolean := False);

      procedure Visit
        (Index : in out XZ_Seek_Index; Requests : XZ_Intervals;
         Consumer : not null access procedure
           (Request : Positive; Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
         Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
         Diagnostic : access XZ_Diagnostic := null;
         Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
         Verify : Natural := 0; Workers : Compression_Workers := 1; Prefetch, Amount : Natural := 0;
      Shared : Boolean := False; Read_Ahead : Natural := 0;
      Observe : access procedure (Stats : XZ_Decode_Statistics) := null;
      Failure : access procedure (Location : XZ_Diagnostic; Reason : Status_Code; Stage : XZ_Failure_Stage) := null);
   end XZ_Indexes;
   package body XZ_Indexes is separate;

   procedure XZ_Recover_Fragments
     (Index : in out XZ_Seek_Index; Number : Positive;
      Consumer : not null access procedure
        (File_Offset, Plain_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code;
      Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Report : access procedure (Extent : XZ_Fragment_Extent) := null; Known_Prefix : Byte_Array := [])
     renames XZ_Indexes.Fragments;

   procedure XZ_Set_Cache
     (Index : in out XZ_Seek_Index; Bytes : Interfaces.Unsigned_64; Policy : XZ_Eviction := FIFO;
      Storage : XZ_Cache_Buffer := null; Slots : Compression_Workers := 16) is
   begin
      if not Index.Ready or else Index.Reading then
         raise Status_Error;
      end if;
      XZ_Indexes.Clear_Cache (Index);
      Index.Ahead := 0;
      Index.Last_End := 0;
      Index.Storage := Storage;
      Index.Slots := Slots;
      Index.Policy := Policy;
      Index.Cache_Limit := (if Storage = null then Bytes else Interfaces.Unsigned_64'Min
                              (Bytes, Interfaces.Unsigned_64 (Storage'Length)));
   end XZ_Set_Cache;

   function XZ_Index_Usage (Index : XZ_Seek_Index) return XZ_Statistics is (Index.Stats);

   procedure XZ_Read_Ranges
     (Index : in out XZ_Seek_Index; Requests : XZ_Intervals;
      Consumer : not null access procedure
        (Request : Positive; Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Diagnostic : access XZ_Diagnostic := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Workers : Compression_Workers := 1; Shared : Boolean := False;
      Observe : access procedure (Stats : XZ_Decode_Statistics) := null) is
   begin
      XZ_Indexes.Visit (Index, Requests, Consumer, Status, Max_Block_Bytes, Diagnostic, Progress,
                        Workers => Workers, Shared => Shared, Observe => Observe);
   end XZ_Read_Ranges;

   procedure XZ_Read_Into
     (Index : in out XZ_Seek_Index; Offset : Interfaces.Unsigned_64; Output : in out Byte_Array;
      Written : out Natural; Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Workers : Compression_Workers := 1) is
      procedure Copy
        (Request : Positive; Position : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean)
      is
         pragma Unreferenced (Request, Position, Continue);
      begin
         Output (Output'First + Written .. Output'First + (Written + Data'Length - 1)) := Data;
         Written := Written + Data'Length;
      end Copy;
   begin
      Written := 0;
      XZ_Read_Ranges (Index, [(Offset, Output'Length)], Copy'Access, Status, Max_Block_Bytes,
                      Workers => Workers);
      if Status /= Ok then
         Written := 0;
      end if;
   end XZ_Read_Into;

   procedure XZ_Prefetch
     (Index : in out XZ_Seek_Index; First_Block, Count : Positive; Status : out Status_Code;
      Workers : Compression_Workers := 1; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024) is
      procedure Skip (J : Positive; P : Interfaces.Unsigned_64; B : Byte_Array; More : in out Boolean) is null;
   begin
      if First_Block > Index.Count or else Count > Index.Count - First_Block + 1 or else Index.Cache_Limit = 0 then
         Status := Invalid_Header;
         return;
      end if;
      XZ_Indexes.Visit (Index, [], Skip'Access, Status, Max_Block_Bytes, Workers => Workers,
                        Prefetch => First_Block, Amount => Count);
   end XZ_Prefetch;

   protected body XZ_Index_Lock is
      entry Lock when not Busy is
      begin
         Busy := True;
      end Lock;
      procedure Unlock is
      begin
         Busy := False;
      end Unlock;
   end XZ_Index_Lock;

   procedure XZ_Read_Shared
     (Index : in out XZ_Seek_Index; Offset : Interfaces.Unsigned_64; Output : in out Byte_Array;
      Written : out Natural; Status : out Status_Code; Workers : Compression_Workers := 1;
      Max_Block_Bytes : Natural := 64 * 1_024 * 1_024; Read_Ahead : Natural := 0) is
      procedure Copy (J : Positive; P : Interfaces.Unsigned_64; B : Byte_Array; More : in out Boolean) is
         pragma Unreferenced (J, P, More);
      begin
         Output (Output'First + Written .. Output'First + (Written + B'Length - 1)) := B;
         Written := Written + B'Length;
      end Copy;
   begin
      Written := 0;
      XZ_Indexes.Visit (Index, [(Offset, Output'Length)], Copy'Access, Status, Max_Block_Bytes,
                        Workers => Workers, Shared => True, Read_Ahead => Read_Ahead);
      if Status /= Ok then
         Written := 0;
      end if;
   end XZ_Read_Shared;

   task body XZ_Prefetch_Request is
      First, N : Positive;
      Limit : Natural;
      Width : Compression_Workers;
      Local : Status_Code;
      Stop : XZ_Cancel_Check;
      function Continue_Work (A, B : Interfaces.Unsigned_64) return Boolean is
         pragma Unreferenced (A, B);
      begin
         return Stop = null or else not Stop.all;
      end Continue_Work;
      procedure Skip (J : Positive; P : Interfaces.Unsigned_64; B : Byte_Array; More : in out Boolean) is null;
   begin
      loop
         select
            accept Start (First_Block, Count : Positive; Workers : Compression_Workers := 1;
                          Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
                          Cancel : XZ_Cancel_Check := null) do
               Stop := Cancel;
               First := First_Block;
               N := Count;
               Width := Workers;
               Limit := Max_Block_Bytes;
            end Start;
         or
            terminate;
         end select;
         begin
            XZ_Indexes.Visit (Index.all, [], Skip'Access, Local, Limit, Workers => Width,
                              Prefetch => First, Amount => N, Shared => True, Progress => Continue_Work'Access);
         exception
            when Storage_Error => Local := Insufficient_Memory;
            when others => Local := Input_File_Error;
         end;
         select
            accept Wait (Status : out Status_Code) do
               Status := Local;
            end Wait;
         or
            terminate;
         end select;
      end loop;
   end XZ_Prefetch_Request;

   procedure XZ_Verify_Block
     (Index : in out XZ_Seek_Index; Number : Positive; Status : out Status_Code;
      Diagnostic : access XZ_Diagnostic := null; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024) is
      procedure Skip
        (Request : Positive; Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean)
      is null;
   begin
      XZ_Indexes.Visit (Index, [], Skip'Access, Status, Max_Block_Bytes, Diagnostic, Verify => Number);
   end XZ_Verify_Block;

   procedure XZ_Verify_All
     (Index : in out XZ_Seek_Index; Failures : out Natural; Status : out Status_Code;
      Report : not null access procedure (Location : XZ_Diagnostic; Reason : Status_Code);
      Max_Block_Bytes : Natural := 64 * 1_024 * 1_024; Workers : Compression_Workers := 1;
      Detail : access procedure (Location : XZ_Diagnostic; Reason : Status_Code; Stage : XZ_Failure_Stage) := null;
      Observe : access procedure (Stats : XZ_Decode_Statistics) := null) is
      First : Status_Code := Ok;
      procedure Skip (J : Positive; P : Interfaces.Unsigned_64; B : Byte_Array; More : in out Boolean) is null;
      procedure Record_Error (Location : XZ_Diagnostic; Reason : Status_Code; Stage : XZ_Failure_Stage) is
      begin
         Failures := Failures + 1;
         if First = Ok then
            First := Reason;
         end if;
         Report (Location, Reason);
         if Detail /= null then
            Detail (Location, Reason, Stage);
         end if;
      end Record_Error;
   begin
      Failures := 0;
      XZ_Indexes.Visit (Index, [], Skip'Access, Status, Max_Block_Bytes,
                        Workers => Workers, Failure => Record_Error'Access, Observe => Observe);
      if Status = Ok then
         Status := First;
      end if;
   end XZ_Verify_All;

   overriding procedure Finalize (Index : in out XZ_Seek_Index) is
   begin
      XZ_Indexes.Close (Index);
   end Finalize;

   procedure XZ_Open_Index
     (Index : in out XZ_Seek_Index; Read_At : not null XZ_Read_At; Size : Interfaces.Unsigned_64;
      Status : out Status_Code; Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Storage : XZ_Index_Storage := (others => <>)) is
   begin
      XZ_Indexes.Open (Index, "", [], Max_Memory_Bytes, null, null, Status, Storage, Read_At, Size);
   end XZ_Open_Index;

   procedure XZ_Open_Disk_Index
     (Index : in out XZ_Seek_Index; Read_At : not null XZ_Read_At; Size : Interfaces.Unsigned_64;
      Status : out Status_Code; Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null) is
   begin
      XZ_Indexes.Open (Index, "", [], Max_Memory_Bytes, Cancel, null, Status, (others => <>), Read_At, Size, True);
   end XZ_Open_Disk_Index;

   procedure XZ_Open_Disk_Index
     (Index : in out XZ_Seek_Index; Path : String; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null) is
   begin
      XZ_Indexes.Open (Index, Path, [], Max_Memory_Bytes, Cancel, null, Status, (others => <>), Disk => True);
   end XZ_Open_Disk_Index;

   procedure XZ_Open_Recovery (Index : in out XZ_Seek_Index; Path : String; Status : out Status_Code) is
   begin
      XZ_Indexes.Open (Index, Path, [], Interfaces.Unsigned_64'Last, null, null, Status,
                       (others => <>), Salvage => True);
   end XZ_Open_Recovery;

   procedure XZ_Save_Index
     (Index : in out XZ_Seek_Index; Sidecar : String; Status : out Status_Code; Disk_Backed : Boolean := False;
      Paged : Boolean := False) is
   begin
      XZ_Indexes.Persist (Index, "", Sidecar, False, 0, Status, Direct => Disk_Backed, Paged => Paged);
   end XZ_Save_Index;

   procedure XZ_Load_Index
     (Index : in out XZ_Seek_Index; Path, Sidecar : String; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last; Trusted : Boolean := False;
      Disk_Backed : Boolean := False) is
   begin
      XZ_Indexes.Persist (Index, Path, Sidecar, True, Max_Memory_Bytes, Status, Trusted, Direct => Disk_Backed);
   end XZ_Load_Index;

   procedure XZ_Load_Index
     (Index : in out XZ_Seek_Index; Read_At : not null XZ_Read_At; Size : Interfaces.Unsigned_64;
      Sidecar : String; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last; Trusted : Boolean := False;
      Disk_Backed : Boolean := False) is
   begin
      XZ_Indexes.Persist (Index, "", Sidecar, True, Max_Memory_Bytes, Status, Trusted, Read_At, Size, Disk_Backed);
   end XZ_Load_Index;

   procedure XZ_Close_Index (Index : in out XZ_Seek_Index) renames XZ_Indexes.Close;

   function XZ_Indexed_Size (Index : XZ_Seek_Index) return Interfaces.Unsigned_64 is (Index.Total);

   procedure XZ_Inspect_Stream
     (Index : XZ_Seek_Index; Number : Positive; Info : out XZ_Stream_Metadata; Status : out Status_Code) is
   begin
      if Number > Index.Streams then
         Info := (others => <>);
         Status := Invalid_Header;
      else
         Info := Index.Directory (Index.Streams - Number + 1);
         Status := Ok;
      end if;
   end XZ_Inspect_Stream;

   procedure XZ_Open_Index
     (Index : in out XZ_Seek_Index; Path : String; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Storage : XZ_Index_Storage := (others => <>)) is
   begin
      XZ_Indexes.Open (Index, Path, [], Max_Memory_Bytes, Cancel, Progress, Status, Storage);
   end XZ_Open_Index;

   procedure XZ_Open_Index
     (Index : in out XZ_Seek_Index; Image : Byte_Array; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Storage : XZ_Index_Storage := (others => <>)) is
   begin
      XZ_Indexes.Open (Index, "", Image, Max_Memory_Bytes, Cancel, Progress, Status, Storage);
   end XZ_Open_Index;

   function XZ_Read_Indexed
     (Index : in out XZ_Seek_Index; Offset : Interfaces.Unsigned_64; Length : Natural; Status : out Status_Code;
      Workers : Compression_Workers := 1; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array is
      subtype U64 is Interfaces.Unsigned_64;
      Output : Heap_Bytes.Holder;
      Saved : constant U64 := Index.Budget;
      function Poll (Packed, Plain : U64) return Boolean is
        ((Cancel = null or else not Cancel.all) and then (Progress = null or else Progress (Packed, Plain)));
      procedure Copy (Request : Positive; Position : U64; B : Byte_Array; More : in out Boolean) is
         pragma Unreferenced (Request, More);
         Pos : constant Natural := Natural (Position - Offset);
      begin
         Output.Data (Pos + 1 .. Pos + B'Length) := B;
      end Copy;
   begin
      if Index.Cache_Limit = 0 or else Length = 0 then
         return XZ_Indexes.Read (Index, [], Offset, Length, False, Workers, Max_Block_Bytes, Status, Cancel, Progress);
      elsif Index.Reading or else Offset > Index.Total or else U64 (Length) > Index.Total - Offset then
         Status := Invalid_Header;
         return [];
      end if;
      declare
         Fixed : constant U64 := 65_536 + 48 * U64 (Index.Blocks'Length) + 2 * U64 (Length);
      begin
         if Fixed > Saved then
            Status := Insufficient_Memory;
            return [];
         end if;
         if Index.Cached > Saved - Fixed then
            XZ_Indexes.Clear_Cache (Index);
         end if;
      end;
      XZ_Indexes.Release_History (Index);
      Heap_Bytes.Allocate (Output, Length);
      Index.Budget := Saved - 2 * U64 (Length);
      XZ_Read_Ranges (Index, [(Offset, U64 (Length))], Copy'Access, Status, Max_Block_Bytes,
                      Progress => Poll'Access, Workers => Workers);
      Index.Budget := Saved;
      if Status /= Ok then
         return [];
      end if;
      return Output.Data.all;
   exception
      when Storage_Error => Index.Budget := Saved; Status := Insufficient_Memory; return [];
      when others => Index.Budget := Saved; raise;
   end XZ_Read_Indexed;

   function XZ_Read_File_Range
     (Path : String; Offset : Interfaces.Unsigned_64; Length : Natural; Status : out Status_Code;
      Workers : Compression_Workers := 1; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array is
      Index : XZ_Seek_Index;
   begin
      XZ_Open_Index (Index, Path, Status, Max_Memory_Bytes, Cancel);
      if Status /= Ok then
         return [];
      end if;
      return XZ_Read_Indexed (Index, Offset, Length, Status, Workers, Max_Block_Bytes, Cancel, Progress);
   exception
      when Storage_Error => Status := Insufficient_Memory; return [];
   end XZ_Read_File_Range;

   function XZ
     (Input : Byte_Array; Max_Output_Bytes : Natural; Status : out Status_Code;
      Workers : Compression_Workers;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array is
     (XZ_Indexes.From_Image (Input, 0, Max_Output_Bytes, True, Workers, Max_Output_Bytes,
                             Max_Memory_Bytes, Cancel, Progress, Status));

   function XZ_Read_Range
     (Input : Byte_Array; Offset : Interfaces.Unsigned_64; Length : Natural; Status : out Status_Code;
      Workers : Compression_Workers := 1; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array is
     (XZ_Indexes.From_Image (Input, Offset, Length, False, Workers, Max_Block_Bytes,
                             Max_Memory_Bytes, Cancel, Progress, Status));

   function XZ_Stream_Count (Index : XZ_Seek_Index) return Natural is (Index.Streams);
   function XZ_Block_Count (Index : XZ_Seek_Index) return Natural is (Index.Count);
   procedure XZ_Inspect_Block
     (Index : in out XZ_Seek_Index; Number : Positive; Info : out XZ_Block_Metadata; Status : out Status_Code)
     renames XZ_Indexes.Inspect;

   --  Reuse the bounded history and chunk handling of a raw push session.
   --  Keep one-shot failures typed even when exception messages are disabled.
   function Raw_With_Preset
     (Encoding : Boolean; Input, Preset : Byte_Array; Options : XZ_Options; Tuning : XZ_Tuning;
      Limit : Interfaces.Unsigned_64; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean) return Byte_Array
   is
      Session : XZ_Session;
      Output : Byte_Vectors.Vector;
      Local : aliased Status_Code := Ok;
      procedure Emit (Data : Byte_Array) is
      begin
         Append_Bytes (Output, Data);
      end Emit;
   begin
      XZ_Start (Session, Encoding, Max_Output_Bytes => Limit, Options => Options, Tuning => Tuning, Raw => True,
                Raw_Reset => Reset_Models_And_Properties, Preset => Preset);
      XZ_Process (Session, Input, Emit'Access, Update_Data, Progress, Local'Access);
      if Local = Ok then
         XZ_Process (Session, [], Emit'Access, Finish_Data, Progress, Local'Access);
      end if;
      Status := Local;
      return (if Local = Ok then To_Byte_Array (Output) else []);
   end Raw_With_Preset;

   function LZMA2_Raw_Compress
     (Input : Byte_Array; Status : out Status_Code; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>);
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Preset : Byte_Array := []) return Byte_Array
   is
      Work : XZ_Workspace;
      Output : Byte_Vectors.Vector;
      procedure Emit (Data : Byte_Array) is
      begin
         Append_Bytes (Output, Data);
      end Emit;
   begin
      if Tuning.Auto_Filter or else Tuning.LC + Tuning.LP > 4 then
         Status := Unsupported_Method;
         return [];
      end if;
      if Preset'Length > 0 then
         return Raw_With_Preset (True, Input, Preset, Options, Tuning, Interfaces.Unsigned_64'Last,
                                 Status, Progress);
      end if;
      XZ_Pack (Input, Work, Options, Tuning, Emit'Access, Progress => Progress);
      Status := Ok;
      if Progress /= null and then not Progress
        (Interfaces.Unsigned_64 (Input'Length), Interfaces.Unsigned_64 (Output.Length))
      then
         raise XZ_Interrupted;
      end if;
      return To_Byte_Array (Output);
   exception
      when XZ_Interrupted => Status := Cancelled; return [];
      when Storage_Error => Status := Insufficient_Memory; return [];
   end LZMA2_Raw_Compress;

   function LZMA2_Raw_Decompress
     (Input : Byte_Array; Max_Output_Bytes : Natural; Status : out Status_Code;
      Dictionary_Log : Positive := 16;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Preset : Byte_Array := []) return Byte_Array
   is
      Output : Byte_Vectors.Vector;
      Pos : Natural := 0;
      Packed, Plain : Interfaces.Unsigned_64;
      Truncated : exception;
      function Get return Byte is
      begin
         if Pos mod 4_096 = 0 and then Progress /= null
           and then not Progress (Interfaces.Unsigned_64 (Pos), Interfaces.Unsigned_64 (Output.Length))
         then
            raise XZ_Interrupted;
         end if;
         if Pos = Input'Length then
            raise Truncated;
         end if;
         Pos := Pos + 1;
         return Input (Input'First + (Pos - 1));
      end Get;
      procedure Write (Data : Byte_Array) is
      begin
         Append_Bytes (Output, Data);
      end Write;
   begin
      if Dictionary_Log not in 12 .. 30 then
         Status := Unsupported_Method;
         return [];
      end if;
      if Preset'Length > 0 then
         return Raw_With_Preset (False, Input, Preset, (3, Dictionary_Log), (others => <>),
                                 Interfaces.Unsigned_64 (Max_Output_Bytes), Status, Progress);
      end if;
      LZMA2_Decoder.Decode_Stream
        (Get'Access, Write'Access, Interfaces.Unsigned_64 (Max_Output_Bytes), 2 ** Dictionary_Log,
         Packed, Plain, Status);
      if Status = Ok and then Pos /= Input'Length then
         Status := Invalid_Header;
      end if;
      if Status = Ok and then Progress /= null and then not Progress (Packed, Plain) then
         Status := Cancelled;
      end if;
      return (if Status = Ok then To_Byte_Array (Output) else []);
   exception
      when XZ_Interrupted => Status := Cancelled; return [];
      when Truncated => Status := Unexpected_End_Of_Input; return [];
      when Constraint_Error => Status := Invalid_Header; return [];
      when Storage_Error => Status := Insufficient_Memory; return [];
   end LZMA2_Raw_Decompress;

   function XZ_Arena_Size
     (Encoding : Boolean; Input_Bytes : Natural; Options : XZ_Options := (others => <>);
      Finder : XZ_Match_Finder := Hash_Chain;
      Filtered : Boolean := False; Preset_Bytes : Natural := 0) return Interfaces.Unsigned_64
   is
      subtype U64 is Interfaces.Unsigned_64;
      Slots : constant U64 := U64 (Natural'Min (Input_Bytes, 2 ** Options.Dictionary_Log));
   begin
      if Preset_Bytes > 0 then
         return XZ_Filter_Size (Encoding, Positive'Min (65_536, Positive'Max (Input_Bytes, 1)), 8,
                                Options, (Finder => Finder, others => <>), Raw => True, Preset_Bytes => Preset_Bytes);
      elsif not Encoding then
         return 15 + U64 (LZMA2_Decoder.Context'Object_Size / 8);
      end if;
      return 15 + U64 (Model_Bytes (Finder)) + (if Filtered then U64 (Input_Bytes) else 0) +
        U64 (XZ_Positions'Component_Size / 8) *
        (65_536 + Slots * (if Finder in Hash_Chain | Hash_Chain_4 then 1 else 2));
   end XZ_Arena_Size;

   function Suggested_Filter (Data : Byte_Array) return XZ_Filter_Array is separate;

   procedure XZ_Buffer_Code
     (Encoding : Boolean; Input : Byte_Array; Output, Arena : in out Byte_Array;
      Written : out Natural; Status : out Status_Code; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32; Raw : Boolean := False;
      Filters : XZ_Filter_Array := []; Block_Bytes : XZ_Block_Size := XZ_Block_Size'Last;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Dictionary : Natural := 0; Block_Only : Boolean := False;
      Prefix : Natural := 0) is separate;

   procedure XZ_Code_Into
     (Encoding : Boolean; Input : Byte_Array; Output, Arena : in out Byte_Array;
      Written : out Natural; Status : out Status_Code; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32; Raw : Boolean := False;
      Filters : XZ_Filter_Array := []; Block_Bytes : XZ_Block_Size := XZ_Block_Size'Last;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Preset : Byte_Array := []) is
   begin
      if Preset'Length > 0 then
         Written := 0;
         if not Raw or else Filters'Length > 0 or else Tuning.Auto_Filter or else Tuning.LC + Tuning.LP > 4 then
            Status := Unsupported_Method;
            return;
         end if;
         declare
            S : XZ_Filter_State;
            Result : XZ_Step_State;
            N, M : Natural;
         begin
            if Progress /= null and then not Progress (0, 0) then
               Status := Cancelled;
               return;
            end if;
            XZ_Filter_Start (S, Encoding,
                             Positive'Min (Block_Bytes, Positive'Min (65_536, Positive'Max (1, Input'Length))),
                             8, Options => Options, Tuning => Tuning, Raw => True);
            XZ_Step (S, Input, Output, Arena, N, M, Result, Status, Finish => True, Preset => Preset);
            if Status = Ok then
               if Result /= Stream_Done then
                  Status := Insufficient_Memory;
               elsif Progress /= null and then
                 not Progress (Interfaces.Unsigned_64 (N), Interfaces.Unsigned_64 (M))
               then
                  Status := Cancelled;
               else
                  Written := M;
               end if;
            end if;
         end;
         return;
      end if;
      XZ_Buffer_Code (Encoding, Input, Output, Arena, Written, Status, Options, Tuning, Check, Raw,
                      Filters, Block_Bytes, Progress);
   end XZ_Code_Into;

   procedure XZ_Run_Batch
     (Pool : in out XZ_Worker_Pool; Encoding : Boolean; Jobs : in out XZ_Batch;
      Input : Byte_Array; Output, Arena : in out Byte_Array; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32)
   is separate;

   function XZ_Parallel_Size
     (Encoding : Boolean; Workers : Compression_Workers; Block_Bytes : XZ_Block_Size;
      Max_Index_Bytes : Positive := 65_536; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>); Filtered : Boolean := False) return Interfaces.Unsigned_64 is
      subtype U64 is Interfaces.Unsigned_64;
   begin
      return U64 (Max_Index_Bytes) + 32 + U64 (Workers) *
        (U64 (Block_Bytes) + XZ_Compress_Bound (Block_Bytes) + 65_536 +
           XZ_Arena_Size (Encoding, Block_Bytes, Options, Tuning.Finder, Filtered or else Tuning.Auto_Filter));
   end XZ_Parallel_Size;

   function XZ_Parallel_Checkpoint_Size
     (Block_Bytes : XZ_Block_Size; Max_Index_Bytes : Positive := 65_536) return Interfaces.Unsigned_64 is
     (XZ_Compress_Bound (Block_Bytes) + Interfaces.Unsigned_64 (Max_Index_Bytes) + 65_696);

   procedure XZ_Parallel_Stream
     (Pool : in out XZ_Worker_Pool; Encoding : Boolean;
      Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array); Arena : in out Byte_Array;
      Block_Bytes : XZ_Block_Size; Status : out Status_Code; Max_Index_Bytes : Positive := 65_536;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>);
      Check : XZ_Check := XZ_CRC32; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null; Filters : XZ_Filter_Array := [];
      Blocks_Per_Stream : Natural := 0;
      Checkpoint : access procedure (Point : XZ_Parallel_Checkpoint; Continue : in out Boolean) := null;
      Resume : XZ_Parallel_Checkpoint := (others => <>);
      Pause_At : Interfaces.Unsigned_64 := 0; Checkpoint_Data : access Byte_Array := null;
      Raw : Boolean := False) is separate;

   type Stage is record
      Buffer : Byte_Array (0 .. 16_447);
      Pending : Natural := 0;
      Position : Interfaces.Unsigned_32 := 0;
      Mask : Interfaces.Unsigned_32 := 0;
      Delta_Window : Byte_Array (0 .. 255) := [others => 0];
      Next : Natural := 0;
   end record;
   type Pipeline is array (1 .. 3) of Stage;
   type XZ_Incremental_Check is record
      Stages : Pipeline;
      SHA : CryptoLib.Hashes.SHA256_Context;
      CRC32 : Interfaces.Unsigned_32 := 0;
      CRC64 : Interfaces.Unsigned_64 := 0;
   end record;
   Decoder_Space : constant Natural := (LZMA2_Decoder.Context'Object_Size / 8 + 15) / 16 * 16;
   Pipeline_Space : constant Natural := XZ_Incremental_Check'Object_Size / 8;
   Chunk_Space : constant := 2 ** 21 + 64;

   function XZ_Filter_Size
     (Encoding : Boolean; Block_Bytes : XZ_Block_Size; Max_Index_Bytes : Positive := 65_536;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>);
      Raw : Boolean := False; Filtered : Boolean := False; Profile : XZ_Profile := (others => <>);
      Early_Output : Boolean := False; Preset_Bytes : Natural := 0)
      return Interfaces.Unsigned_64 is
      subtype U64 is Interfaces.Unsigned_64;
      O : XZ_Options := Options;
      T : XZ_Tuning := Tuning;
   begin
      XZ_Select_Settings ([], Profile, O, T);
      declare
         Seed : constant Natural :=
           (if Raw and Encoding then Natural'Min (Preset_Bytes, 2 ** Options.Dictionary_Log) else 0);
      begin
         return U64 (Seed) + XZ_Arena_Size (Encoding, Block_Bytes + Seed, O, T.Finder, Filtered or else T.Auto_Filter)
        + (if Encoding then U64 (Block_Bytes) + XZ_Compress_Bound (Block_Bytes)
           else 65_542 + (if Raw or else Early_Output then 2 ** Options.Dictionary_Log + 2 ** 21 + 16
                          else U64 (Block_Bytes)))
        + (if Early_Output then U64 (Pipeline_Space) + Chunk_Space + 16 else 0)
        + U64 (Max_Index_Bytes) + 32;
      end;
   end XZ_Filter_Size;

   procedure XZ_Filter_Start
     (State : in out XZ_Filter_State; Encoding : Boolean; Block_Bytes : XZ_Block_Size;
      Max_Index_Bytes : Positive := 65_536; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32;
      Raw : Boolean := False; Single_Stream : Boolean := False; Filters : XZ_Filter_Array := [];
      Profile : XZ_Profile := (others => <>); Padding_Bytes : Natural := 0; Early_Output : Boolean := False) is
   begin
      if (Early_Output and then (Encoding or Raw)) or else Padding_Bytes mod 4 /= 0 or else Filters'Length > 3 or else
        (Raw and then (Single_Stream or else Filters'Length > 0 or else Tuning.Auto_Filter
          or else Padding_Bytes /= 0 or else Profile /= XZ_Profile'(others => <>)
          or else 2 ** Options.Dictionary_Log > Max_Dictionary_Bytes))
      then
         raise Zlib_Error with "incompatible XZ filter settings";
      end if;
      State.Phase := (if Encoding then Compressing elsif Raw then Chunk_Data else Header);
      State.Raw := Raw;
      State.Seed_Length := 0;
      State.Early := Early_Output;
      State.Decoded := 0;
      State.Input_Total := 0;
      State.Output_Total := 0;
      State.Alignment_Skip := 0;
      State.Single := Single_Stream;
      State.Profile := Profile;
      State.Padding := Padding_Bytes;
      State.Zeros := 0;
      State.First := 1;
      State.Window := 2 ** Options.Dictionary_Log;
      State.Packed := 0;
      State.Closing := False;
      State.Boundary := False;
      State.Index_Output := False;
      State.Filter_Count := Filters'Length;
      State.Filters := [others => (XZ_Delta, 1, 0)];
      State.Filters (1 .. Filters'Length) := Filters;
      State.Id := (case Check is when XZ_None => 0, when XZ_CRC32 => 1, when XZ_CRC64 => 4, when XZ_SHA256 => 10);
      State.Settings := Options;
      State.Tuning := Tuning;
      State.Block_Size := Block_Bytes;
      State.Index_Size := Max_Index_Bytes;
      State.Remaining := Max_Output_Bytes;
      State.Dictionary_Limit := Max_Dictionary_Bytes;
      State.Check := Check;
      State.Used := 0;
      State.Need := (if Encoding then (if Profile.Adaptive_Blocks then Positive'Min (Block_Bytes, 8192)
                                       else Block_Bytes) elsif Raw then 1 else 12);
      State.Pending := 0;
      State.Sent := 0;
      State.Count := 0;
      State.Records := (if Single_Stream then 6 else 0);
      State.Scan := (others => 0);
      State.Base := System.Null_Address;
   end XZ_Filter_Start;

   function State_Space (S : XZ_Filter_State) return Interfaces.Unsigned_64 is
     (XZ_Filter_Size (S.Phase = Compressing, S.Block_Size, S.Index_Size, S.Settings, S.Tuning, S.Raw,
                      S.Phase = Compressing and then S.Filter_Count > 0, S.Profile, S.Early, S.Seed_Length));

   function Prefix_Space (S : XZ_Filter_State) return Interfaces.Unsigned_64 is
      subtype U64 is Interfaces.Unsigned_64;
   begin
      return U64 (S.Index_Size) + 32 +
        (if S.Phase = Compressing then U64 (S.Block_Size + S.Seed_Length) + XZ_Compress_Bound (S.Block_Size)
         else 65_542 + (if S.Raw or else S.Early then 2 ** S.Settings.Dictionary_Log + 2 ** 21 + 16
                        else U64 (S.Block_Size)) + (if S.Early then Chunk_Space else 0));
   end Prefix_Space;

   procedure XZ_Step
     (State : in out XZ_Filter_State; Input : Byte_Array; Output, Arena : in out Byte_Array;
      Consumed, Written : out Natural; Result : out XZ_Step_State; Status : out Status_Code;
      Finish : Boolean := False; End_Stream : Boolean := False; Preset : Byte_Array := []) is separate;

   overriding procedure Finalize (Workspace : in out XZ_Decoder_Workspace) is
      procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, XZ_Buffer);
   begin
      Free (Workspace.Buffer);
   end Finalize;

   function XZ_Checkpoint_Size (State : XZ_Filter_State) return Interfaces.Unsigned_64 is
     (if State.Phase = Inactive then 0 else
        516 + Prefix_Space (State) + (if State.Phase = Compressing then 0
         else 65_536));

   type XZ_State_Stream is new Ada.Streams.Root_Stream_Type with record
      Data : Stream_Element_Array (1 .. 512) := [others => 0];
      Cursor : Stream_Element_Offset := 8;
   end record;
   overriding procedure Read
     (Stream : in out XZ_State_Stream; Item : out Stream_Element_Array; Last : out Stream_Element_Offset);
   overriding procedure Write (Stream : in out XZ_State_Stream; Item : Stream_Element_Array);
   overriding procedure Read
     (Stream : in out XZ_State_Stream; Item : out Stream_Element_Array; Last : out Stream_Element_Offset) is
   begin
      Item := Stream.Data (Stream.Cursor + 1 .. Stream.Cursor + Item'Length);
      Last := Item'Last;
      Stream.Cursor := Stream.Cursor + Item'Length;
   end Read;
   overriding procedure Write (Stream : in out XZ_State_Stream; Item : Stream_Element_Array) is
   begin
      Stream.Data (Stream.Cursor + 1 .. Stream.Cursor + Item'Length) := Item;
      Stream.Cursor := Stream.Cursor + Item'Length;
   end Write;

   State_Magic : constant Byte_Array := [88, 90, 83, 84, 65, 84, 69, 2];
   procedure XZ_Transfer_State
     (S : in out XZ_Filter_State; Address : System.Address; Loading, Models : Boolean) is separate;
   procedure XZ_Save_State
     (State : XZ_Filter_State; Arena : Byte_Array; Snapshot : in out Byte_Array;
      Written : out Natural; Status : out Status_Code) is separate;
   procedure XZ_Restore_State
     (State : in out XZ_Filter_State; Arena : in out Byte_Array; Snapshot : Byte_Array;
      Consumed, Produced : out Interfaces.Unsigned_64; Status : out Status_Code) is separate;
   procedure XZ_Read_Checkpoint
     (Snapshot : Byte_Array; Read_At : not null XZ_Read_At; Offset : Interfaces.Unsigned_64;
      Output, Arena : in out Byte_Array; Status : out Status_Code) is separate;

   procedure XZ_Verified_Into
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array); Temporary, Arena : in out Byte_Array;
      Block_Bytes : XZ_Block_Size; Status : out Status_Code; Max_Index_Bytes : Positive := 65_536;
      Options : XZ_Options := (others => <>); Cancel : access function return Boolean := null) is separate;
   procedure XZ_Verified_Stream
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Max_Temporary_Bytes : Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := 67_108_864;
      Max_Index_Bytes : Natural := 4_194_304; Cancel : access function return Boolean := null) is separate;
   procedure XZ_Build_Checkpoints
     (Path, Directory : String; Spacing : Positive; Max_Output_Bytes, Max_Directory_Bytes : Interfaces.Unsigned_64;
      Status : out Status_Code; Dictionary_Log : Positive := 16; Max_Index_Bytes : Positive := 65_536;
      Cancel : access function return Boolean := null;
      Source_Read : XZ_Read_At := null; Source_Size : Interfaces.Unsigned_64 := 0;
      Directory_Write : access procedure (Data : Byte_Array) := null; Incremental : Boolean := False) is separate;
   procedure XZ_Access_Saved
     (Reader : in out XZ_Checkpoint_Reader; Offset : Interfaces.Unsigned_64;
      Output : in out Byte_Array; Status : out Status_Code; Opening : Boolean; Cache : Boolean := False) is separate;

   overriding procedure Finalize (Reader : in out XZ_Checkpoint_Reader) is
      procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, XZ_Buffer);
   begin
      Reader.Ready := False;
      Reader.Slot := Interfaces.Unsigned_64'Last;
      Free (Reader.Cache);
      if SIO.Is_Open (Reader.Source) then
         SIO.Close (Reader.Source);
      end if;
      if SIO.Is_Open (Reader.Table) then
         SIO.Close (Reader.Table);
      end if;
   end Finalize;

   procedure XZ_Close_Checkpoints (Reader : in out XZ_Checkpoint_Reader) is
   begin
      if Reader.Reserved /= 0 then
         raise Status_Error;
      end if;
      Finalize (Reader);
   end XZ_Close_Checkpoints;

   procedure XZ_Open_Checkpoints
     (Reader : in out XZ_Checkpoint_Reader; Path, Directory : String; Max_Memory_Bytes : Interfaces.Unsigned_64;
      Status : out Status_Code; Source_Read, Directory_Read : XZ_Read_At := null;
      Source_Size, Directory_Size : Interfaces.Unsigned_64 := 0; Cache : Boolean := True)
   is
      Empty : Byte_Array (1 .. 0);
   begin
      XZ_Close_Checkpoints (Reader);
      Reader.Source_Read := Source_Read;
      Reader.Directory_Read := Directory_Read;
      Reader.Budget := Max_Memory_Bytes;
      Reader.Source_Size := Source_Size;
      Reader.Size := Directory_Size;
      if Source_Read = null then
         Native_Files.Open (Reader.Source, SIO.In_File, Path, Form => "shared=no");
         Reader.Source_Size := Interfaces.Unsigned_64 (SIO.Size (Reader.Source));
      end if;
      if Directory_Read = null then
         Native_Files.Open (Reader.Table, SIO.In_File, Directory, Form => "shared=no");
         Reader.Size := Interfaces.Unsigned_64 (SIO.Size (Reader.Table));
      end if;
      XZ_Access_Saved (Reader, 0, Empty, Status, True, Cache);
      if Status /= Ok then
         Finalize (Reader);
      end if;
   exception
      when Storage_Error => Finalize (Reader); Status := Insufficient_Memory;
      when SIO.Device_Error | SIO.Use_Error | SIO.Name_Error => Finalize (Reader); Status := Input_File_Error;
   end XZ_Open_Checkpoints;

   procedure XZ_Read_Saved_Range
     (Reader : in out XZ_Checkpoint_Reader; Offset : Interfaces.Unsigned_64;
      Output : in out Byte_Array; Status : out Status_Code) is
   begin
      XZ_Access_Saved (Reader, Offset, Output, Status, False);
   end XZ_Read_Saved_Range;
   procedure XZ_Read_Saved_Range
     (Path, Directory : String; Offset : Interfaces.Unsigned_64; Output : in out Byte_Array;
      Max_Memory_Bytes : Interfaces.Unsigned_64; Status : out Status_Code) is separate;
   procedure XZ_Decode_Step
     (State : in out XZ_Filter_State; Input : Byte_Array; Output : in out Byte_Array;
      Workspace : in out XZ_Decoder_Workspace; Consumed, Written : out Natural;
      Result : out XZ_Step_State; Status : out Status_Code; Finish : Boolean := False;
      Preset : Byte_Array := []) is
      Size : constant Interfaces.Unsigned_64 := XZ_Filter_Size
        (False, State.Block_Size, State.Index_Size, State.Settings, State.Tuning, State.Raw,
         Early_Output => State.Early);
   begin
      if State.Phase in Inactive | Compressing then
         raise Status_Error;
      end if;
      if Size > Interfaces.Unsigned_64 (Natural'Last) then
         raise Storage_Error;
      end if;
      if Workspace.Buffer = null or else Workspace.Buffer'Length < Natural (Size) then
         Finalize (Workspace);
         Workspace.Buffer := new Byte_Array (1 .. Natural (Size));
      end if;
      XZ_Step (State, Input, Output, Workspace.Buffer.all, Consumed, Written, Result, Status, Finish, Preset => Preset);
   exception
      when Storage_Error =>
         State.Phase := Inactive;
         Consumed := 0;
         Written := 0;
         Result := Step_Error;
         Status := Insufficient_Memory;
   end XZ_Decode_Step;

   function XZ_LZMA2
     (Input : Byte_Array; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array is
     (XZ_LZMA2 (Input, XZ_CRC32, Status, Progress));

   function XZ_LZMA2
     (Input : Byte_Array; Check : XZ_Check; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array is
     (XZ_LZMA2 (Input, [], Check, Status, Progress));

   function XZ_LZMA2
     (Input : Byte_Array; Filters : XZ_Filter_Array; Check : XZ_Check; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array
   is
      Workspace : XZ_Workspace;
   begin
      return XZ_LZMA2 (Input, Workspace, Status, Filters => Filters, Check => Check, Progress => Progress);
   end XZ_LZMA2;

   procedure XZ_Optimize
     (Sample : Byte_Array; Target_Bytes_Per_Second, Budget : Interfaces.Unsigned_64;
      Options : out XZ_Options; Tuning : out XZ_Tuning; Chain : out XZ_Block_Metadata;
      Measured_Rate : out Interfaces.Unsigned_64; Status : out Status_Code; Exhaustive : Boolean := False) is separate;

   function XZ_Last_Block (Workspace : XZ_Workspace) return XZ_Block_Statistics is (Workspace.Stats);

   procedure XZ_Analyze_Block
     (Input : Byte_Array; Stats : out XZ_Block_Statistics; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Filters : XZ_Filter_Array := [];
      Check : XZ_Check := XZ_CRC32; Tuning : XZ_Tuning := (others => <>);
      Profile : XZ_Profile := (others => <>)) is
      Work : XZ_Workspace;
      function Measure (Chain : XZ_Filter_Array; Settings : XZ_Tuning) return Natural is
        (XZ_LZMA2 (Input, Work, Status, Options, Chain, Check, Settings, Profile => Profile)'Length);
      N : Natural;
   begin
      N := Measure (Filters, Tuning);
      Stats := (others => <>);
      if Status = Ok and then N > 0 then
         Stats := Work.Stats;
         Stats.Unfiltered_Bytes := Measure ([], (Tuning with delta Auto_Filter => False));
      end if;
   end XZ_Analyze_Block;

   function XZ_LZMA2
     (Input : Byte_Array; Workspace : in out XZ_Workspace; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Filters : XZ_Filter_Array := [];
      Check : XZ_Check := XZ_CRC32; Tuning : XZ_Tuning := (others => <>);
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Profile : XZ_Profile := (others => <>);
      Workers : Compression_Workers := 1) return Byte_Array
   is
      Output : Byte_Vectors.Vector;
      Block_Header, Body_Bytes : Byte_Vectors.Vector;
      Index : Byte_Vectors.Vector;
      Valid : constant Boolean := Tuning.LC + Tuning.LP <= 4 and then Filters'Length <= 3
        and then (for all F of Filters => Valid_XZ_Offset (F));
      Id : constant Byte := (case Check is
        when XZ_None => 0, when XZ_CRC32 => 1, when XZ_CRC64 => 4, when XZ_SHA256 => 10);
      Size : constant Natural := (case Check is
        when XZ_None => 0, when XZ_CRC32 => 4, when XZ_CRC64 => 8, when XZ_SHA256 => 32);
      Unpadded_Size : Interfaces.Unsigned_64;
      procedure Emit (Data : Byte_Array) is
      begin
         if Store_Sizes then
            Append_Bytes (Body_Bytes, Data);
         else
            Append_Bytes (Output, Data);
         end if;
      end Emit;
      procedure Encode (Data : Byte_Array) is
         subtype U64 is Interfaces.Unsigned_64;
         Width : constant Compression_Workers :=
           Compression_Workers'Min (Workers, 1 + Natural'Max (0, Data'Length - 1) / 65_536);
         type Part is limited record
            Bytes : Byte_Vectors.Vector;
         end record;
         Parts : array (1 .. Width) of Part;
         function Cut (Number : Natural) return Natural is
           (Natural (U64 (Data'Length) * U64 (Number) / U64 (Width)));
         procedure Run (Slot : Positive; Result : out Status_Code) is
            Offset : constant Natural := Cut (Slot - 1);
            --  Preserve the last window and the low four position bits.
            Window : constant Natural := 2 ** Options.Dictionary_Log;
            Skip : constant Natural := Natural'Max (0, Offset - Window) / 16 * 16;
            procedure Collect (B : Byte_Array) is
            begin
               Append_Bytes (Parts (Slot).Bytes, B);
            end Collect;
         begin
            XZ_Pack (Data (Data'First + Skip .. Data'First + (Cut (Slot) - 1)), Workspace.Children (Slot).all,
                     Options, Tuning, Collect'Access, Dictionary => Profile.Dictionary_Bytes, Prefix => Offset - Skip);
            Result := Ok;
         exception
            when Storage_Error => Result := Insufficient_Memory;
         end Run;
      begin
         if Width = 1 then
            XZ_Pack (Data, Workspace, Options, Tuning, Emit'Access, Progress => Progress,
                     Dictionary => Profile.Dictionary_Bytes);
            return;
         end if;
         if Progress /= null and then not Progress (0, 0) then
            raise XZ_Interrupted;
         end if;
         for I in Parts'Range loop
            if Workspace.Children (I) = null then
               Workspace.Children (I) := new XZ_Workspace;
            end if;
         end loop;
         Parallel_Jobs.Run (Width, Run'Access, Status);
         if Status /= Ok then
            raise Storage_Error;
         end if;
         Workspace.Stats := (Plain_Bytes => Data'Length, others => <>);
         for I in Parts'Range loop
            declare
               A : XZ_Block_Statistics renames Workspace.Stats;
               V : XZ_Block_Statistics renames Workspace.Children (I).Stats;
            begin
               if I < Width then
                  Parts (I).Bytes.Delete_Last;
               end if;
               if Store_Sizes then
                  Body_Bytes.Append (Parts (I).Bytes);
               else
                  Output.Append (Parts (I).Bytes);
               end if;
               A.Literals := A.Literals + V.Literals;
               A.Stored_Bytes := A.Stored_Bytes + V.Stored_Bytes;
               A.Matches := A.Matches + V.Matches;
               A.Repeated_Matches := A.Repeated_Matches + V.Repeated_Matches;
               A.Matched_Bytes := A.Matched_Bytes + V.Matched_Bytes;
               A.Short_Reps := A.Short_Reps + V.Short_Reps;
            end;
         end loop;
      end Encode;
      procedure Pack is
      begin
         if Filters'Length = 0 then
            Encode (Input);
         else
            declare
               Copy : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Input'Length);
            begin
               Copy.Data.all := Input;
               XZ_Convert (Copy.Data.all, Filters, True);
               Encode (Copy.Data.all);
            end;
         end if;
      end Pack;
   begin
      if Profile.Goal /= Manual or else Profile.Adaptive_Properties or else
        (Profile.Dictionary_Bytes /= 0 and then
         Options.Dictionary_Log /= 12 + (Natural (XZ_Property (Profile.Dictionary_Bytes, 12)) + 1) / 2)
      then
         declare
            O : XZ_Options := Options;
            T : XZ_Tuning := Tuning;
         begin
            XZ_Select_Settings (Input, Profile, O, T);
            return XZ_LZMA2 (Input, Workspace, Status, O, Filters, Check, T, Store_Sizes, Progress,
                             (Dictionary_Bytes => Profile.Dictionary_Bytes, others => <>), Workers);
         end;
      end if;
      if Tuning.Auto_Filter and then Filters'Length = 0 then
         return XZ_LZMA2 (Input, Workspace, Status, Options, Suggested_Filter (Input), Check,
                          (Tuning with delta Auto_Filter => False), Store_Sizes, Progress, Profile, Workers);
      end if;
      if not Valid then
         Status := Unsupported_Method;
         return [];
      end if;
      Status := Ok;
      Output.Append (16#FD#);
      Output.Append (16#37#);
      Output.Append (16#7A#);
      Output.Append (16#58#);
      Output.Append (16#5A#);
      Output.Append (16#00#);
      Output.Append (0);
      Output.Append (Id);
      Append_U32_LE (Output, Compute_CRC32 ([1 => 0, 2 => Id]));

      Block_Header.Append (0);
      Block_Header.Append (Byte (Filters'Length) + (if Store_Sizes then 192 else 0));
      if Store_Sizes then
         Pack;
         Append_VLI (Block_Header, Interfaces.Unsigned_64 (Body_Bytes.Length));
         Append_VLI (Block_Header, Interfaces.Unsigned_64 (Input'Length));
      end if;
      for F of Filters loop
         Block_Header.Append (Byte (3 + XZ_Filter_Kind'Pos (F.Kind)));
         if F.Kind = XZ_Delta then
            Block_Header.Append (1);
            Block_Header.Append (Byte (F.Distance - 1));
         elsif F.Start_Offset /= 0 then
            Block_Header.Append (4);
            Append_U32_LE (Block_Header, F.Start_Offset);
         else
            Block_Header.Append (0);
         end if;
      end loop;
      Block_Header.Append (16#21#);
      Block_Header.Append (1);
      Block_Header.Append (XZ_Property (Profile.Dictionary_Bytes, Options.Dictionary_Log));
      Append_Padding_4 (Block_Header);
      Block_Header.Replace_Element (0, Byte (Natural (Block_Header.Length) / 4));
      --  Write chunks directly after the block header. The first 12
      --  bytes belong to the stream header and are excluded from the index.
      Append_Bytes (Output, To_Byte_Array (Block_Header));
      Append_U32_LE (Output, Compute_CRC32 (To_Byte_Array (Block_Header)));
      if Store_Sizes then
         Output.Append (Body_Bytes);
      else
         Pack;
      end if;
      Unpadded_Size := Interfaces.Unsigned_64 (Output.Length) - 12 + Interfaces.Unsigned_64 (Size);
      Append_Padding_4 (Output);
      case Check is
         when XZ_None => null;
         when XZ_CRC32 => Append_U32_LE (Output, Compute_XZ_CRC32 (Input));
         when XZ_CRC64 =>
            declare
               CRC : constant Interfaces.Unsigned_64 := Compute_XZ_CRC64 (Input);
            begin
               for I in 0 .. 7 loop
                  Output.Append (Byte (Interfaces.Shift_Right (CRC, 8 * I) and 255));
               end loop;
            end;
         when XZ_SHA256 => Append_Bytes (Output, XZ_Digest (Input));
      end case;

      Index.Append (0);
      Append_VLI (Index, 1);
      Append_VLI (Index, Unpadded_Size);
      Append_VLI (Index, Interfaces.Unsigned_64 (Input'Length));
      Append_XZ_Footer (Output, Index, Id);
      if Progress /= null and then not Progress
        (Interfaces.Unsigned_64 (Input'Length), Interfaces.Unsigned_64 (Output.Length))
      then
         raise XZ_Interrupted;
      end if;
      Workspace.Stats.Encoded_Bytes := Natural (Output.Length);
      if Input'Length > 0 then
         Workspace.Stats.Ratio := Long_Float (Output.Length) / Long_Float (Input'Length);
      end if;
      return To_Byte_Array (Output);
   exception
      when XZ_Interrupted => Status := Cancelled; return [];
      --  See ZIP_Traditional_Decrypted_External_Image: a memory limit is not
      --  an unsupported method.
      when Storage_Error =>
         Status := Insufficient_Memory;
         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
      when Constraint_Error =>
         Status := Unsupported_Method;
         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
   end XZ_LZMA2;

   procedure Process_Stream
     (Format : Stream_Format; Encoding : Boolean;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Limits : Codec_Limits; Usage : out Codec_Usage; Status : out Status_Code;
      Workers : Compression_Workers := 1; Options : LZ4_Options := (others => <>);
      Brotli_Window : Brotli_Window_Log := 16; Cancel : access function return Boolean := null;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>)) is separate;

   procedure Compress_Stream
     (Format : Stream_Format;
      Read   : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write  : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code; Workers : Compression_Workers := 1;
      Options : LZ4_Options := (others => <>); Brotli_Window : Brotli_Window_Log := 16;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>))
   is
      --  Keep a bounded batch of index records. Spill only the records,
      --  never the payload, when the stream outgrows this batch.
      Records : Byte_Vectors.Vector;
      Blocks, Spilled : Interfaces.Unsigned_64 := 0;
      Spool : SIO.File_Type;
      Spool_Error : exception;

      Interrupted : exception;
      Received, Sent : Interfaces.Unsigned_64 := 0;
      procedure Poll is
      begin
         if Progress /= null and then not Progress (Received, Sent) then
            raise Interrupted;
         end if;
      end Poll;
      procedure Supply (Data : out Byte_Array; Count : out Natural) is
      begin
         Poll;
         Read (Data, Count);
         Received := Received + Interfaces.Unsigned_64 (Count);
      end Supply;
      procedure Deliver (Data : Byte_Array) is
      begin
         Poll;
         Write (Data);
         Sent := Sent + Interfaces.Unsigned_64 (Data'Length);
         Poll;
      end Deliver;

      procedure Discard_Index is
      begin
         if SIO.Is_Open (Spool) then
            SIO.Close (Spool);
         end if;
      exception
         when SIO.Use_Error | SIO.Device_Error => null;
      end Discard_Index;

      procedure Spill is
         Data : constant Byte_Array := To_Byte_Array (Records);
         View : Stream_Element_Array (1 .. Stream_Element_Offset (Data'Length)) with Import, Address => Data'Address;
      begin
         if not SIO.Is_Open (Spool) then
            SIO.Create (Spool, SIO.Out_File);
         end if;
         SIO.Write (Spool, View);
         Spilled := Spilled + Interfaces.Unsigned_64 (Data'Length);
         Records.Clear;
      exception
         when Storage_Error => raise;
         when others => raise Spool_Error;
      end Spill;

      procedure Finish_XZ is
         Prefix, Trailer, Footer : Byte_Vectors.Vector;
         CRC : CryptoLib.Checksums.CRC32_State;
         Length : Interfaces.Unsigned_64 := 0;
         procedure Emit (Data : Byte_Array) is
         begin
            for B of Data loop
               CryptoLib.Checksums.CRC32_Update (CRC, Stream_Element (B));
            end loop;
            Length := Length + Interfaces.Unsigned_64 (Data'Length);
            if Data'Length /= 0 then
               Deliver (Data);
            end if;
         end Emit;
      begin
         if Blocks = 0 then
            return;
         end if;
         Prefix.Append (0);
         Append_VLI (Prefix, Blocks);
         CryptoLib.Checksums.CRC32_Reset (CRC);
         Emit (To_Byte_Array (Prefix));
         if Spilled > 0 then
            declare
               Buffer : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 16_384);
               View : Stream_Element_Array (1 .. 16_384) with Import, Address => Buffer.Data.all'Address;
               Last : Stream_Element_Offset;
            begin
               SIO.Reset (Spool, SIO.In_File);
               while Spilled > 0 loop
                  SIO.Read (Spool, View, Last);
                  if Last = 0 or else Interfaces.Unsigned_64 (Last) > Spilled then
                     raise Spool_Error;
                  end if;
                  Spilled := Spilled - Interfaces.Unsigned_64 (Last);
                  Emit (Buffer.Data (1 .. Natural (Last)));
               end loop;
               SIO.Close (Spool);
            exception
               when SIO.Use_Error | SIO.Device_Error | SIO.End_Error | SIO.Name_Error => raise Spool_Error;
            end;
         end if;
         Emit (To_Byte_Array (Records));
         while Length mod 4 /= 0 loop
            Emit ([0]);
         end loop;
         Append_U32_LE (Trailer, CryptoLib.Checksums.CRC32_Value (CRC));
         Append_U32_LE (Footer, Interfaces.Unsigned_32 (Length / 4));
         Footer.Append (0);
         Footer.Append ((case Check is
                           when XZ_None => 0, when XZ_CRC32 => 1, when XZ_CRC64 => 4, when XZ_SHA256 => 10));
         Append_U32_LE (Trailer, Compute_CRC32 (To_Byte_Array (Footer)));
         Append_Bytes (Trailer, To_Byte_Array (Footer));
         Trailer.Append (16#59#);
         Trailer.Append (16#5A#);
         Deliver (To_Byte_Array (Trailer));
      end Finish_XZ;

      procedure Write_XZ_Block (Image : Byte_Array) is
         Footer : constant Natural := Image'Last - 11;
         Index : constant Natural := Footer - 4 * (Natural (U32_LE_At (Image, Footer + 4)) + 1);
         Cursor : Natural := Index + 2;
         Unpadded, Plain : Interfaces.Unsigned_64;
      begin
         if Image (Index .. Index + 1) /= [0, 1]
           or else not Read_VLI (Image, Cursor, Footer - 5, Unpadded)
           or else not Read_VLI (Image, Cursor, Footer - 5, Plain)
         then
            raise Program_Error with "expected a single XZ block";
         end if;
         if Blocks = 0 then
            Deliver (Image (Image'First .. Image'First + 11));
         end if;
         Deliver (Image (Image'First + 12 .. Index - 1));
         Append_VLI (Records, Unpadded);
         Append_VLI (Records, Plain);
         Blocks := Blocks + 1;
         if Natural (Records.Length) >= 4_096 then
            if Spilled + Interfaces.Unsigned_64 (Records.Length) > 4 * 16#FFFF_FFFF# - 16 then
               raise Storage_Error;
            end if;
            Spill;
         end if;
      end Write_XZ_Block;
   begin
      if Format /= LZ4_Frame and then (Preset'Length /= 0 or else Dictionary_ID /= 0) then
         Status := Unsupported_Preset_Dictionary;
      elsif Format = XZ_Stream then
         Stream_Encoders.Encode
           (Format, Supply'Access, Write_XZ_Block'Access, Status, Workers, Options, Brotli_Window,
            XZ_Settings => XZ_Settings, XZ_Block_Bytes => XZ_Block_Bytes,
            Tuning => Tuning, Filters => Filters, Check => Check, Store_Sizes => Store_Sizes, Profile => Profile);
         if Status = Ok then
            Finish_XZ;
         else
            Discard_Index;
         end if;
      else
         Stream_Encoders.Encode (Format, Read, Write, Status, Workers, Options, Brotli_Window, Preset, Dictionary_ID);
      end if;
   exception
      when Storage_Error =>
         Discard_Index;
         Status := Insufficient_Memory;
      when Interrupted =>
         Discard_Index;
         Status := Cancelled;
      when Spool_Error =>
         Discard_Index;
         Status := Output_File_Error;
      when others =>
         Discard_Index;
         raise;
   end Compress_Stream;

   function Entry_Path_Name (Name : String) return String is
   begin
      if (for some C of Name => C = '/') then
         return Name;
      end if;
      return Path : String := Name do
         for C of Path loop
            if C = '\' then
               C := '/';
            end if;
         end loop;
      end return;
   end Entry_Path_Name;

   function Safe_Entry_Path (Path : String) return Boolean is
      Colon_Refused : constant Boolean := Zlib.Native_Files.Colon_Is_Path_Syntax;
      Segment_Start : Positive := Path'First;
   begin
      if Path'Length = 0 or else Path (Path'First) = '/' then
         return False;
      end if;
      for I in Path'First .. Path'Last + 1 loop
         if I > Path'Last or else Path (I) = '/' then
            if I = Segment_Start
              or else Path (Segment_Start .. I - 1) = "."
              or else Path (Segment_Start .. I - 1) = ".."
            then
               return False;
            end if;
            Segment_Start := I + 1;
         elsif Path (I) = Character'Val (0)
           or else Path (I) = '\'
           or else (Path (I) = ':' and then Colon_Refused)
         then
            return False;
         end if;
      end loop;
      return True;
   end Safe_Entry_Path;

   function Safe_ZIP_Entry_Name (Entry_Name : String) return Boolean is
      Segment_Length : Natural := 0;
      Segment_Start  : Natural := Entry_Name'First;

      function Segment_Is_Dot return Boolean is
      begin
         return Segment_Length = 1
           and then Entry_Name (Segment_Start) = '.';
      end Segment_Is_Dot;

      function Segment_Is_Dot_Dot return Boolean is
      begin
         return Segment_Length = 2
           and then Entry_Name (Segment_Start) = '.'
           and then Entry_Name (Segment_Start + 1) = '.';
      end Segment_Is_Dot_Dot;

      function Finish_Segment return Boolean is
      begin
         return Segment_Length > 0
           and then not Segment_Is_Dot
           and then not Segment_Is_Dot_Dot;
      end Finish_Segment;
   begin
      if Entry_Name'Length = 0
        or else Contains_NUL (Entry_Name)
        or else Entry_Name (Entry_Name'First) = '/'
      then
         return False;
      end if;

      for I in Entry_Name'Range loop
         case Entry_Name (I) is
            when '/' =>
               if not Finish_Segment then
                  return False;
               end if;
               Segment_Length := 0;
               Segment_Start := I + 1;
            when '\' | ':' =>
               return False;
            when others =>
               Segment_Length := Segment_Length + 1;
         end case;
      end loop;

      return Finish_Segment;
   end Safe_ZIP_Entry_Name;

   Method_Number : constant array (ZIP_Method) of Interfaces.Unsigned_16 :=
     [0, 8, 12, 14, 93, 98, 1, 2, 3, 4, 5, 6, 9, 95, 20];

   function ZIP_Version (Method : Interfaces.Unsigned_16; ZIP64 : Boolean)
     return Interfaces.Unsigned_16 is
     (case Method is
         when 12 => 46,
         when 14 | 20 | 93 | 95 | 98 => 63,
         when 9 => (if ZIP64 then 45 else 21),
         when others => (if ZIP64 then 45 else 20));

   function ZIP_Payload
     (Plain : Byte_Array; Codec : ZIP_Method; Mode : Compression_Mode; Status : out Status_Code)
      return Byte_Array is
   begin
      Status := Ok;
      case Codec is
         when ZIP_Store => return Plain;
         when ZIP_Deflate => return Deflate_Raw (Plain, Mode, Status);
         when ZIP_BZip2 => return BZip2_Encoder.Encode (Plain, 9, Status);
         when ZIP_LZMA => return ZIP_LZMA_Payload (Plain);
         when ZIP_PPMd => return PPMd8.Compress (Plain);
         when ZIP_Zstandard | ZIP_Zstandard_Legacy => return Zstd_Encoder.Encode (Plain, Status);
         when ZIP_XZ => return XZ_LZMA2 (Plain, Status);
         when ZIP_Shrink .. ZIP_Deflate64 =>
            return ZIP_Legacy.Pack (Plain, Method_Number (Codec));
      end case;
   end ZIP_Payload;

   function Header_Version (Method : Interfaces.Unsigned_16; ZIP64, Encrypted : Boolean)
     return Interfaces.Unsigned_16 is
     (Interfaces.Unsigned_16'Max (ZIP_Version (Method, ZIP64), (if Encrypted then 51 else 0)));

   procedure Append_AES_Extra (Output : in out Byte_Vectors.Vector; Method : Interfaces.Unsigned_16) is
   begin
      Append_Bytes (Output, [1, 16#99#, 7, 0, 2, 0, 65, 69, 3]);
      Append_U16_LE (Output, Method);
   end Append_AES_Extra;

   function Write_ZIP_Image
     (Input      : Byte_Array;
      Entry_Name : String;
      Codec      : ZIP_Method;
      Mode       : Compression_Mode;
      Status     : out Status_Code; Password : String := "") return Byte_Array
   is
      Encrypted : constant Boolean := Password /= "";
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
   begin
      Status := Unsupported_Method;

      if not Safe_ZIP_Entry_Name (Entry_Name)
        or else Entry_Name'Length > Natural (Interfaces.Unsigned_16'Last)
      then
         return Empty;
      end if;

      declare
         Payload_Status : Status_Code := Ok;
         Store_Raw : constant Boolean := Codec = ZIP_Store;
         Payload : constant Byte_Array :=
           (if Store_Raw then Empty else ZIP_Payload (Input, Codec, Mode, Payload_Status));
         Payload_Size : constant Natural := (if Store_Raw then Input'Length else Payload'Length);
      begin
         if Payload_Status /= Ok then
            Status := Payload_Status;
            return Empty;
         end if;

         declare
            Method         : constant Interfaces.Unsigned_16 :=
              Method_Number (Codec);
            Name_Length    : constant Interfaces.Unsigned_16 :=
              Interfaces.Unsigned_16 (Entry_Name'Length);
            CRC            : constant Interfaces.Unsigned_32 := (if Encrypted then 0 else Compute_CRC32 (Input));
            Compressed     : constant Interfaces.Unsigned_32 :=
              Interfaces.Unsigned_32 (Payload_Size) + (if Encrypted then 28 else 0);
            Uncompressed   : constant Interfaces.Unsigned_32 :=
              Interfaces.Unsigned_32 (Input'Length);
            Local_Offset   : constant Interfaces.Unsigned_32 := 0;
            Output         : Byte_Vectors.Vector;
            Central_Offset : Interfaces.Unsigned_32;
            Central_Size   : Interfaces.Unsigned_32;
            procedure Emit (Data : Byte_Array) is
            begin
               Append_Bytes (Output, Data);
            end Emit;
            procedure Produce (Write : not null access procedure (Data : Byte_Array)) is
            begin
               if Store_Raw then
                  Write (Input);
               else
                  Write (Payload);
               end if;
            end Produce;
         begin
            Append_U32_LE (Output, 16#0403_4B50#);
            Append_U16_LE (Output, Header_Version (Method, False, Encrypted));
            Append_U16_LE (Output, Boolean'Pos (Encrypted));
            Append_U16_LE (Output, (if Encrypted then 99 else Method));
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U32_LE (Output, CRC);
            Append_U32_LE (Output, Compressed);
            Append_U32_LE (Output, Uncompressed);
            Append_U16_LE (Output, Name_Length);
            Append_U16_LE (Output, (if Encrypted then 11 else 0));
            Append_ASCII (Output, Entry_Name);
            if Encrypted then
               Append_AES_Extra (Output, Method);
               Zip_AES.Encrypt (Password, Produce'Access, Emit'Access);
            else
               Produce (Emit'Access);
            end if;

            Central_Offset := Interfaces.Unsigned_32 (Output.Length);

            Append_U32_LE (Output, 16#0201_4B50#);
            Append_U16_LE (Output, Header_Version (Method, False, Encrypted));
            Append_U16_LE (Output, Header_Version (Method, False, Encrypted));
            Append_U16_LE (Output, Boolean'Pos (Encrypted));
            Append_U16_LE (Output, (if Encrypted then 99 else Method));
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U32_LE (Output, CRC);
            Append_U32_LE (Output, Compressed);
            Append_U32_LE (Output, Uncompressed);
            Append_U16_LE (Output, Name_Length);
            Append_U16_LE (Output, (if Encrypted then 11 else 0));
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U32_LE (Output, 0);
            Append_U32_LE (Output, Local_Offset);
            Append_ASCII (Output, Entry_Name);
            if Encrypted then
               Append_AES_Extra (Output, Method);
            end if;

            Central_Size :=
              Interfaces.Unsigned_32 (Output.Length) - Central_Offset;

            Append_U32_LE (Output, 16#0605_4B50#);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 1);
            Append_U16_LE (Output, 1);
            Append_U32_LE (Output, Central_Size);
            Append_U32_LE (Output, Central_Offset);
            Append_U16_LE (Output, 0);

            Status := Ok;
            return To_Byte_Array (Output);
         end;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Write_ZIP_Image;

   function ZIP
     (Input : Byte_Array; Entry_Name : String; Method : ZIP_Method; Status : out Status_Code;
      Password : String := "") return Byte_Array is
     (Write_ZIP_Image (Input, Entry_Name, Method, Auto, Status, Password));

   function ZIP
     (Input : Byte_Array; Entry_Name : String; Mode : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array is
     (Write_ZIP_Image (Input, Entry_Name, (if Mode = Stored then ZIP_Store else ZIP_Deflate), Mode, Status));

   procedure Append_U64_LE
     (Output : in out Byte_Vectors.Vector;
      Value  : Interfaces.Unsigned_64)
   is
      Current : Interfaces.Unsigned_64 := Value;
   begin
      for I in 1 .. 8 loop
         pragma Unreferenced (I);
         Output.Append (Byte (Current and 16#FF#));
         Current := Interfaces.Shift_Right (Current, 8);
      end loop;
   end Append_U64_LE;

   function ZIP_U32_Field
     (Value     : Interfaces.Unsigned_64;
      Use_ZIP64 : Boolean) return Interfaces.Unsigned_32
   is
   begin
      if Use_ZIP64 then
         return 16#FFFF_FFFF#;
      else
         return Interfaces.Unsigned_32 (Value);
      end if;
   end ZIP_U32_Field;

   function ZIP_U16_Count
     (Value     : Natural;
      Use_ZIP64 : Boolean) return Interfaces.Unsigned_16
   is
   begin
      if Use_ZIP64 then
         return 16#FFFF#;
      else
         return Interfaces.Unsigned_16 (Value);
      end if;
   end ZIP_U16_Count;

   function DOS_Stamp (Info : Seven_Zip_Entry_Metadata) return Interfaces.Unsigned_32 is
      use Ada.Calendar;
      Origin : constant Time := Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0);
      Year : Year_Number;
      Month : Month_Number;
      Day : Day_Number;
      Sec : Day_Duration;
      N : Natural;
   begin
      if not Info.Has_Modification_Time then
         return 0;
      end if;
      Split (Origin + Duration (Long_Long_Integer (Info.Modification_Time / 10_000_000) - 11_644_473_600),
             Year, Month, Day, Sec);
      if Year not in 1980 .. 2107 then
         return 0;
      end if;
      N := Natural (Sec);
      return Interfaces.Unsigned_32 ((Year - 1980) * 512 + Month * 32 + Day) * 65_536
        + Interfaces.Unsigned_32 (N / 3600 * 2048 + N / 60 mod 60 * 32 + N mod 60 / 2);
   exception
      when Time_Error | Constraint_Error => return 0;
   end DOS_Stamp;

   type ZIP_Entry_Info is record
      Source : Seven_Zip_Entry_Metadata := No_Seven_Zip_Entry_Metadata;
      Extended : US.Unbounded_String;
      Method       : Interfaces.Unsigned_16 := 0;
      CRC          : Interfaces.Unsigned_32 := 0;
      Compressed   : Interfaces.Unsigned_64 := 0;
      Uncompressed : Interfaces.Unsigned_64 := 0;
      Local_Offset : Interfaces.Unsigned_64 := 0;
   end record;

   type ZIP_Entry_Info_Array is array (Positive range <>) of ZIP_Entry_Info;

   procedure Append_ZIP64_Local_Extra
     (Output       : in out Byte_Vectors.Vector;
      Uncompressed : Interfaces.Unsigned_64;
      Compressed   : Interfaces.Unsigned_64)
   is
   begin
      Append_U16_LE (Output, 16#0001#);
      Append_U16_LE (Output, 16);
      Append_U64_LE (Output, Uncompressed);
      Append_U64_LE (Output, Compressed);
   end Append_ZIP64_Local_Extra;

   procedure Append_ZIP64_Central_Extra
     (Output       : in out Byte_Vectors.Vector;
      Uncompressed : Interfaces.Unsigned_64;
      Compressed   : Interfaces.Unsigned_64;
      Local_Offset : Interfaces.Unsigned_64)
   is
   begin
      Append_U16_LE (Output, 16#0001#);
      Append_U16_LE (Output, 24);
      Append_U64_LE (Output, Uncompressed);
      Append_U64_LE (Output, Compressed);
      Append_U64_LE (Output, Local_Offset);
   end Append_ZIP64_Central_Extra;

   --  The ZIP writer behind both ZIP_Files: the files first, then the
   --  directories, each as a zero-length stored member whose name ends in
   --  "/" and whose central record carries the DOS directory attribute.
   procedure Write_ZIP_Members
     (Input_Paths     : Text_Array;
      Output_Path     : String;
      Entry_Names     : Text_Array;
      Directory_Names : Text_Array;
      Mode            : Compression_Mode;
      Force_ZIP64     : Boolean;
      Status          : out Status_Code;
      Methods         : ZIP_Method_Array := [];
      Workers         : Compression_Workers := 1;
      Limits          : Archive_Limits := (others => <>);
      Cancel          : access function return Boolean := null; Password : String := "";
      Preserve_POSIX  : Boolean := False)
   is
      File_Count   : constant Natural := Input_Paths'Length;
      Count        : constant Natural := File_Count + Directory_Names'Length;
      Output       : Byte_Vectors.Vector;
      Target       : Staged_Output.Staged_File;
      Written      : Interfaces.Unsigned_64 := 0;
      Use_ZIP64    : Boolean := Force_ZIP64 or else Count >= Natural (Interfaces.Unsigned_16'Last);

      subtype U64 is Interfaces.Unsigned_64;
      Metadata, Reserved : U64 := 0;
      Budget_Error : exception;
      protected Counters is
         procedure Charge (Input : Boolean; Amount : U64; Temporary : Boolean := False);
         procedure Release (Amount : U64);
      private
         Read_Total, Packed_Total, Live : U64 := 0;
      end Counters;
      protected body Counters is
         procedure Release (Amount : U64) is
         begin
            Live := Live - Amount;
         end Release;
         procedure Charge (Input : Boolean; Amount : U64; Temporary : Boolean := False) is
         begin
            if Input then
               if Amount > Limits.Max_Input_Bytes - Read_Total then
                  raise Budget_Error;
               end if;
               Read_Total := Read_Total + Amount;
            else
               if Amount > Limits.Max_Output_Bytes - Packed_Total then
                  raise Budget_Error;
               end if;
               if Temporary then
                  if Amount > Limits.Max_Temporary_Bytes - Live then
                     raise Budget_Error;
                  end if;
                  Live := Live + Amount;
               end if;
               Packed_Total := Packed_Total + Amount;
            end if;
         end Charge;
      end Counters;
      procedure Drain is
      begin
         Counters.Charge (False, U64 (Output.Length));
         Staged_Output.Write (Target, To_Byte_Array (Output));
         Written := Written + Interfaces.Unsigned_64 (Output.Length);
         Output.Clear;
      end Drain;

      type Job is limited record
         Payload : Staged_Output.Staged_File;
         Info : ZIP_Entry_Info;
         Result : Status_Code := Unsupported_Method;
      end record;
      type Batch is array (Positive range <>) of Job;

      procedure Prepare (Offset : Natural; Item : in out Job) is
         Codec : constant ZIP_Method :=
           (if Offset >= File_Count or else Mode = Stored then ZIP_Store
            elsif Methods'Length > 0 then Methods (Methods'First + Offset)
            else ZIP_Deflate);
         Input : Archive_Input;
         CRC : CryptoLib.Checksums.CRC32_State;
         procedure Read (Data : out Byte_Array; Count : out Natural) is
         begin
            Read_Archive_Input (Input, Data, Count);
            if U64 (Count) > Limits.Max_Entry_Bytes - Item.Info.Uncompressed then
               raise Budget_Error;
            end if;
            Counters.Charge (True, U64 (Count));
            for I in Data'First .. Data'First + Count - 1 loop
               CryptoLib.Checksums.CRC32_Update (CRC, Stream_Element (Data (I)));
            end loop;
            Item.Info.Uncompressed := Item.Info.Uncompressed + Interfaces.Unsigned_64 (Count);
         end Read;
         procedure Write (Data : Byte_Array) is
         begin
            if Interfaces.Unsigned_64 (Data'Length) > Interfaces.Unsigned_64'Last - Item.Info.Compressed then
               raise Storage_Error;
            end if;
            Counters.Charge (False, U64 (Data'Length), True);
            Staged_Output.Write (Item.Payload, Data);
            Item.Info.Compressed := Item.Info.Compressed + Interfaces.Unsigned_64 (Data'Length);
         end Write;
         procedure Produce (Write : not null access procedure (Data : Byte_Array)) is
         begin
            case Codec is
               when ZIP_Store =>
                  declare
                     Room : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 65_536);
                     N : Natural;
                  begin
                     loop
                        Read (Room.Data.all, N);
                        exit when N = 0;
                        Write (Room.Data (1 .. N));
                     end loop;
                  end;
               when ZIP_Deflate =>
                  Deflate_Raw_Stream (Read'Access, Write, Item.Result, Mode => Mode);
               when ZIP_BZip2 .. ZIP_Zstandard_Legacy =>
                  Encode_ZIP_Payload (Item.Info.Method, Read'Access, Write, Item.Result);
            end case;
         end Produce;
      begin
         Item.Result := Ok;
         if Offset >= File_Count then
            return;
         end if;
         Item.Info.Method := Method_Number (Codec);
         CryptoLib.Checksums.CRC32_Reset (CRC);
         declare
            Name : constant String := US.To_String (Input_Paths (Input_Paths'First + Offset));
         begin
            Item.Info.Source := Seven_Zip_Properties.Source_Metadata (Name);
            Open_Archive_Input (Input, Name);
         end;
         Staged_Output.Create (Item.Payload, Output_Path);
         if Password = "" then
            Produce (Write'Access);
         else
            Zip_AES.Encrypt (Password, Produce'Access, Write'Access);
         end if;
         Item.Info.CRC := (if Password = "" then CryptoLib.Checksums.CRC32_Value (CRC) else 0);
         Close_Archive_Input (Input);
      exception
         when Budget_Error | Storage_Error => Item.Result := Insufficient_Memory;
         when Zip_AES.Encryption_Error | Staged_Output.Output_Failed => Item.Result := Output_File_Error;
         when Zlib_Error | Status_Error => Item.Result := Invalid_Block_Type;
         when others => Item.Result := Input_File_Error;
      end Prepare;

      --  The stored name of member Offset (0-based, files first).
      function Member_Name (Offset : Natural) return String is
        (if Offset < File_Count
         then US.To_String (Entry_Names (Entry_Names'First + Offset))
         else US.To_String (Directory_Names (Directory_Names'First + Offset - File_Count)) & "/");

      --  The name member Offset is checked and compared by: a directory's
      --  without its "/", so a file and a directory cannot share one.
      function Plain_Name (Offset : Natural) return String is
        (if Offset < File_Count
         then US.To_String (Entry_Names (Entry_Names'First + Offset))
         else US.To_String (Directory_Names (Directory_Names'First + Offset - File_Count)));

      function Encrypted (Offset : Natural) return Boolean is (Offset < File_Count and then Password /= "");
      --  General-purpose flags: a directory's name is marked UTF-8 (bit 11).
      function Member_Flags (Offset : Natural) return Interfaces.Unsigned_16 is
        (if Offset < File_Count then Boolean'Pos (Encrypted (Offset)) else 16#0800#);
   begin
      Status := Unsupported_Method;

      if Count = 0
        or else Entry_Names'Length /= File_Count
      then
         return;
      end if;

      if Count > Limits.Max_Entries then
         raise Budget_Error;
      end if;
      declare
         Seen : Archive_Paths.Registry;
      begin
         for Offset in 0 .. Count - 1 loop
            declare
               Entry_Name : constant String := Plain_Name (Offset);
               Length : constant U64 := U64 (Member_Name (Offset)'Length);
            begin
               if not Safe_ZIP_Entry_Name (Entry_Name) or else Length > 65_535 then
                  return;
               end if;
               if Length > Limits.Max_Metadata_Bytes - Metadata then
                  raise Budget_Error;
               end if;
               Metadata := Metadata + Length;
               if 262_144 + U64 (Count) * 640 + 5 * Metadata > Limits.Max_Memory_Bytes then
                  raise Budget_Error;
               end if;
               if not Archive_Paths.Register (Seen, Entry_Name, Offset >= File_Count) then
                  return;
               end if;
            end;
         end loop;
      end;

      Reserved := 262_144 + U64 (Count) * 640 + 5 * Metadata;
      if Reserved > Limits.Max_Memory_Bytes then
         raise Budget_Error;
      end if;
      declare
         subtype Info_Table is ZIP_Entry_Info_Array (1 .. Count);
         package Info_Storage is new Heap_Objects (Info_Table);
         Store : Info_Storage.Holder;
         Infos : Info_Table renames Store.Data.all;
      begin
         Staged_Output.Create (Target, Output_Path);
         for Group_Index in 0 .. (Count - 1) / Workers loop
            declare
               Base : constant Natural := Group_Index * Workers;
               Space : U64 := Limits.Max_Memory_Bytes - Reserved;
               --  Includes task stacks, transient table construction and I/O buffers.
               MiB : constant := 1_048_576;
               Scratch : constant array (ZIP_Method) of U64 :=
                 [3, 8, 8, 4, 36, 12, 2, 2, 2, 2, 2, 2, 2, 36, 36];
               Items : Batch (1 .. Natural'Min (Workers, Count - Base));
               procedure Work (Index : Positive; Status : out Status_Code) is
               begin
                  Prepare (Base + Index - 1, Items (Index));
                  Status := Items (Index).Result;
               end Work;
            begin
               if Cancel /= null and then Cancel.all then
                  Status := Cancelled;
                  return;
               end if;
               for I in Base .. Natural'Min (Base + Items'Length, File_Count) - 1 loop
                  declare
                     Codec : constant ZIP_Method :=
                       (if Methods'Length > 0 then Methods (Methods'First + I)
                        elsif Mode = Stored then ZIP_Store else ZIP_Deflate);
                     Cost : constant U64 := Scratch (Codec) * MiB;
                  begin
                     if Cost > Space then
                        raise Budget_Error;
                     end if;
                     Space := Space - Cost;
                  end;
               end loop;
               Parallel_Jobs.Run (Items'Length, Work'Access, Status);
               if Status /= Ok then
                  return;
               end if;
               for Slot in Items'Range loop
                  if Cancel /= null and then Cancel.all then
                     Status := Cancelled;
                     return;
                  end if;
                  declare
                     Offset : constant Natural := Base + Slot - 1;
                     Index : constant Positive := Offset + 1;
                     Entry_Name : constant String := Member_Name (Offset);
                     Name_Length : constant Interfaces.Unsigned_16 := Interfaces.Unsigned_16 (Entry_Name'Length);
                     Extra_Length : Interfaces.Unsigned_16;
                  begin
                     Infos (Index) := Items (Slot).Info;
                     if Preserve_POSIX and then Offset < File_Count then
                        declare
                           Raw : constant String :=
                             Archive_Unix.Capture (US.To_String (Input_Paths (Input_Paths'First + Offset)));
                        begin
                           if U64 (2 * Raw'Length + 64) > Limits.Max_Metadata_Bytes - Metadata
                             or else U64 (Raw'Length) > Limits.Max_Memory_Bytes - Reserved
                           then
                              raise Budget_Error;
                           end if;
                           Metadata := Metadata + U64 (2 * Raw'Length + 64);
                           Reserved := Reserved + U64 (Raw'Length);
                           Infos (Index).Extended := US.To_Unbounded_String (Raw);
                        end;
                     end if;
                     Infos (Index).Local_Offset := Written;
                     Use_ZIP64 := Use_ZIP64 or else Written >= 16#FFFF_FFFF#
                       or else Infos (Index).Compressed >= 16#FFFF_FFFF#
                       or else Infos (Index).Uncompressed >= 16#FFFF_FFFF#;
                     Extra_Length := (if Use_ZIP64 then 20 else 0) + (if Encrypted (Offset) then 11 else 0);
                     Append_U32_LE (Output, 16#0403_4B50#);
                     Append_U16_LE (Output, Header_Version
                    (Infos (Index).Method, Use_ZIP64, Encrypted (Offset)));
                     Append_U16_LE (Output, Member_Flags (Offset));
                     Append_U16_LE (Output, (if Encrypted (Offset) then 99 else Infos (Index).Method));
                     Append_U32_LE (Output, DOS_Stamp (Infos (Index).Source));
                     Append_U32_LE (Output, Infos (Index).CRC);
                     Append_U32_LE
                       (Output, ZIP_U32_Field (Infos (Index).Compressed, Use_ZIP64));
                     Append_U32_LE
                       (Output, ZIP_U32_Field (Infos (Index).Uncompressed, Use_ZIP64));
                     Append_U16_LE (Output, Name_Length);
                     Append_U16_LE (Output, Extra_Length);
                     Append_ASCII (Output, Entry_Name);
                     if Use_ZIP64 then
                        Append_ZIP64_Local_Extra
                          (Output,
                           Infos (Index).Uncompressed,
                           Infos (Index).Compressed);
                     end if;
                     if Encrypted (Offset) then
                        Append_AES_Extra (Output, Infos (Index).Method);
                     end if;
                     Drain;
                     if Offset < File_Count then
                        Staged_Output.Replay (Items (Slot).Payload, Target);
                        Counters.Release (Infos (Index).Compressed);
                     end if;
                     Written := Written + Infos (Index).Compressed;
                     Use_ZIP64 := Use_ZIP64 or else Written >= 16#FFFF_FFFF#;
                  end;
               end loop;
            end;
         end loop;

         declare
            Central_Offset : constant Interfaces.Unsigned_64 := Written;
         begin
            for Offset in 0 .. Count - 1 loop
               declare
                  Index        : constant Positive := Offset + 1;
                  Entry_Name   : constant String := Member_Name (Offset);
                  Name_Length  : constant Interfaces.Unsigned_16 :=
                    Interfaces.Unsigned_16 (Entry_Name'Length);
                  Raw : constant String := US.To_String (Infos (Index).Extended);
                  Extra_Length : constant Interfaces.Unsigned_16 :=
                    (if Raw = "" then 0 else Interfaces.Unsigned_16 (4 + Raw'Length + 15)) +
                    (if Use_ZIP64 then 28 else 0) + (if Encrypted (Offset) then 11 else 0)
                    + (if Infos (Index).Source.Has_Modification_Time then 36 else 0);
                  Attributes : constant Interfaces.Unsigned_32 :=
                    (if Offset >= File_Count then 16#10# else Infos (Index).Source.Windows_Attributes);
                  Unix : constant Boolean := (Attributes and 16#8000#) /= 0;
               begin
                  Append_U32_LE (Output, 16#0201_4B50#);
                  Append_U16_LE (Output, (if Unix then 16#0300# else 0) + Header_Version
                    (Infos (Index).Method, Use_ZIP64, Encrypted (Offset)));
                  Append_U16_LE (Output, Header_Version
                    (Infos (Index).Method, Use_ZIP64, Encrypted (Offset)));
                  Append_U16_LE (Output, Member_Flags (Offset));
                  Append_U16_LE (Output, (if Encrypted (Offset) then 99 else Infos (Index).Method));
                  Append_U32_LE (Output, DOS_Stamp (Infos (Index).Source));
                  Append_U32_LE (Output, Infos (Index).CRC);
                  Append_U32_LE
                    (Output, ZIP_U32_Field (Infos (Index).Compressed, Use_ZIP64));
                  Append_U32_LE
                    (Output, ZIP_U32_Field (Infos (Index).Uncompressed, Use_ZIP64));
                  Append_U16_LE (Output, Name_Length);
                  Append_U16_LE (Output, Extra_Length);
                  Append_U16_LE (Output, 0);
                  Append_U16_LE (Output, 0);
                  Append_U16_LE (Output, 0);
                  Append_U32_LE (Output, Attributes and 16#FFFF_7FFF#);
                  Append_U32_LE
                    (Output, ZIP_U32_Field (Infos (Index).Local_Offset, Use_ZIP64));
                  Append_ASCII (Output, Entry_Name);
                  if Use_ZIP64 then
                     Append_ZIP64_Central_Extra
                       (Output,
                        Infos (Index).Uncompressed,
                        Infos (Index).Compressed,
                        Infos (Index).Local_Offset);
                  end if;
                  if Infos (Index).Source.Has_Modification_Time then
                     --  NTFS time field preserves UTC and 100 ns fractions.
                     Append_U16_LE (Output, 10);
                     Append_U16_LE (Output, 32);
                     Append_U32_LE (Output, 0);
                     Append_U16_LE (Output, 1);
                     Append_U16_LE (Output, 24);
                     Append_U64_LE (Output, Infos (Index).Source.Modification_Time);
                     Append_U64_LE (Output, 0);
                     Append_U64_LE (Output, 0);
                  end if;
                  if Raw /= "" then
                     --  Info-ZIP version 1 UID/GID and the full versioned record.
                     Append_U16_LE (Output, 16#7875#);
                     Append_U16_LE (Output, 11);
                     Output.Append (1);
                     Output.Append (4);
                     Append_ASCII (Output, Raw (5 .. 8));
                     Output.Append (4);
                     Append_ASCII (Output, Raw (9 .. 12));
                     Append_U16_LE (Output, Archive_Unix.ZIP_Tag);
                     Append_U16_LE (Output, Interfaces.Unsigned_16 (Raw'Length));
                     Append_ASCII (Output, Raw);
                  end if;
                  if Encrypted (Offset) then
                     Append_AES_Extra (Output, Infos (Index).Method);
                  end if;
                  Drain;
               end;
            end loop;

            declare
               Central_Size : constant Interfaces.Unsigned_64 := Written - Central_Offset;
               ZIP64_EOCD_Offset : constant Interfaces.Unsigned_64 := Central_Offset + Central_Size;
            begin
               Use_ZIP64 := Use_ZIP64 or else Central_Size >= 16#FFFF_FFFF#;
               if Use_ZIP64 then
                  Append_U32_LE (Output, 16#0606_4B50#);
                  Append_U64_LE (Output, 44);
                  Append_U16_LE (Output, 45);
                  Append_U16_LE (Output, 45);
                  Append_U32_LE (Output, 0);
                  Append_U32_LE (Output, 0);
                  Append_U64_LE (Output, Interfaces.Unsigned_64 (Count));
                  Append_U64_LE (Output, Interfaces.Unsigned_64 (Count));
                  Append_U64_LE (Output, Central_Size);
                  Append_U64_LE (Output, Central_Offset);

                  Append_U32_LE (Output, 16#0706_4B50#);
                  Append_U32_LE (Output, 0);
                  Append_U64_LE (Output, ZIP64_EOCD_Offset);
                  Append_U32_LE (Output, 1);
               end if;

               Append_U32_LE (Output, 16#0605_4B50#);
               Append_U16_LE (Output, 0);
               Append_U16_LE (Output, 0);
               Append_U16_LE (Output, ZIP_U16_Count (Count, Use_ZIP64));
               Append_U16_LE (Output, ZIP_U16_Count (Count, Use_ZIP64));
               Append_U32_LE (Output, ZIP_U32_Field (Central_Size, Use_ZIP64));
               Append_U32_LE (Output, ZIP_U32_Field (Central_Offset, Use_ZIP64));
               Append_U16_LE (Output, 0);

               Drain;
               Staged_Output.Commit (Target);
               Status := Ok;
            end;
         end;
      end;
   exception
      when Staged_Output.Output_Failed =>
         Status := Output_File_Error;
      when Constraint_Error =>
         Status := Unsupported_Method;
      --  A memory limit is not a data, method or file error.
      when Budget_Error | Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Write_ZIP_Members;

   procedure ZIP_Files
     (Input_Paths : Text_Array; Output_Path : String; Entry_Names : Text_Array;
      Status : out Status_Code; Methods : ZIP_Method_Array;
      Force_ZIP64 : Boolean := False; Directory_Names : Text_Array := [];
      Workers : Compression_Workers := 1; Limits : Archive_Limits := (others => <>);
      Cancel : access function return Boolean := null;
      Password : String := ""; Preserve_POSIX : Boolean := False) is
   begin
      if Preserve_POSIX and then not Archive_Unix.Supported then
         Status := Unsupported_Method;
         return;
      end if;
      if Methods'Length /= Input_Paths'Length then
         Status := Unsupported_Method;
         return;
      end if;
      Write_ZIP_Members
        (Input_Paths, Output_Path, Entry_Names, Directory_Names, Auto, Force_ZIP64, Status,
         Methods, Workers, Limits, Cancel, Password, Preserve_POSIX);
   end ZIP_Files;

   procedure ZIP_File
     (Input_Path, Output_Path, Entry_Name : String; Method : ZIP_Method; Status : out Status_Code;
      Password : String := "") is
   begin
      ZIP_Files ([US.To_Unbounded_String (Input_Path)], Output_Path,
                 [US.To_Unbounded_String (Entry_Name)], Status, [Method], Password => Password);
   end ZIP_File;

   procedure ZIP_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Mode        : Compression_Mode := Auto;
      Force_ZIP64 : Boolean := False;
      Status      : out Status_Code)
   is
      No_Directories : constant Text_Array (1 .. 0) := [others => <>];
   begin
      if Input_Paths'Length = 0 then
         Status := Unsupported_Method;
         return;
      end if;
      Write_ZIP_Members
        (Input_Paths, Output_Path, Entry_Names, No_Directories, Mode, Force_ZIP64, Status);
   end ZIP_Files;

   procedure ZIP_Files
     (Input_Paths     : Text_Array;
      Output_Path     : String;
      Entry_Names     : Text_Array;
      Directory_Names : Text_Array;
      Mode            : Compression_Mode := Auto;
      Force_ZIP64     : Boolean := False;
      Status          : out Status_Code) is
   begin
      Write_ZIP_Members
        (Input_Paths, Output_Path, Entry_Names, Directory_Names, Mode, Force_ZIP64, Status);
   end ZIP_Files;

   function Seven_Zip_U32_At
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_32
      renames Zlib.Seven_Zip_Numbers.U32_At;

   function Read_Seven_Zip_Number
     (Data  : Byte_Array;
      Pos   : in out Natural;
      Last  : Natural;
      Value : out Interfaces.Unsigned_64) return Boolean
      renames Zlib.Seven_Zip_Numbers.Read_Number;

   function Seven_Zip_Read_Byte
     (Data : Byte_Array;
      Pos  : in out Natural;
      Last : Natural;
      B    : out Byte) return Boolean
      renames Zlib.Seven_Zip_Container.Read_Byte;

   function Seven_Zip_Expect_Byte
     (Data     : Byte_Array;
      Pos      : in out Natural;
      Last     : Natural;
      Expected : Byte) return Boolean
      renames Zlib.Seven_Zip_Container.Expect_Byte;

   function Seven_Zip_Has_Bytes
     (Pos   : Natural;
      Last  : Natural;
      Count : Natural) return Boolean is
     (Zlib.Seven_Zip_Container.Has_Bytes (Pos, Last, Count))
     with SPARK_Mode => On;

   function Seven_Zip_Find_Signature
     (Data : Byte_Array;
      Pos  : out Natural) return Boolean
      renames Zlib.Seven_Zip_Container.Find_Signature;

   function Seven_Zip_Skip_Properties
     (Data : Byte_Array;
      Pos  : in out Natural;
      Last : Natural) return Boolean
      renames Zlib.Seven_Zip_Container.Skip_Properties;

   subtype Seven_Zip_U32_Array is Zlib.Seven_Zip_Container.U32_Array;
   subtype Seven_Zip_U64_Array is Zlib.Seven_Zip_Container.U64_Array;
   type Seven_Zip_Coder_Method_Array is
     array (Positive range <>) of Seven_Zip_Coder_Method;
   type Seven_Zip_LZMA_Props is array (Positive range 1 .. 5) of Byte;
   type Seven_Zip_LZMA_Props_Array is
     array (Positive range <>) of Seven_Zip_LZMA_Props;
   type Seven_Zip_Entry_Kind is
     (Seven_Zip_File_Entry, Seven_Zip_Directory_Entry);
   function Seven_Zip_Valid_PPMd_Props
     (Order  : Natural;
      Memory : Interfaces.Unsigned_32) return Boolean
     with SPARK_Mode => On
   is
   begin
      return Order in 2 .. 64
        and then Memory >= 2 ** 11
        and then Memory <= Interfaces.Unsigned_32'Last - 36;
   end Seven_Zip_Valid_PPMd_Props;

   function BZip2_Compress (Plain : Byte_Array; Status : out Status_Code)
                            return Byte_Array
   is
      Empty  : constant Byte_Array (1 .. 0) := [others => 0];
      Result : Status_Code;
   begin
      Status := Unsupported_Method;

      declare
         Compressed : constant Byte_Array :=
           Zlib.BZip2_Encoder.Encode (Plain, 9, Result);
      begin
         if Result /= Ok then
            if Result = Insufficient_Memory then
               Status := Result;
            end if;
            return Empty;
         end if;

         Status := Ok;
         return Compressed;
      end;
   end BZip2_Compress;

   function BZip2_Decompress
     (Payload   : Byte_Array;
      Plain_Len : Natural;
      Status    : out Status_Code) return Byte_Array
   is
      Empty  : constant Byte_Array (1 .. 0) := [others => 0];
      Result : Status_Code;
   begin
      Status := Unsupported_Method;

      if Payload'Length = 0 then
         Status := Unexpected_End_Of_Input;
         return Empty;
      end if;

      declare
         Plain : constant Byte_Array :=
           Zlib.BZip2_Decoder.Decode (Payload, Result);
      begin
         if Result /= Ok or else Plain'Length /= Plain_Len then
            Status := (if Result = Ok then Unsupported_Method else Result);
            return Empty;
         end if;

         Status := Ok;
         return Plain;
      end;
   end BZip2_Decompress;

   function LZMA2_Encode is new
     Zlib.LZMA2_Encoder (LZMA_Encode_Selected);

   function LZMA_Decode_Raw
     (Stream    : Byte_Array;
      Props     : Seven_Zip_LZMA_Props;
      Plain_Len : Natural;
      Status    : out Status_Code) return Byte_Array;

   function LZMA_Decode_Raw_Encoded_Header
     (Stream    : Byte_Array;
      Props     : Seven_Zip_LZMA_Props;
      Plain_Len : Natural;
      Status    : out Status_Code) return Byte_Array;

   function LZMA_Decode_Raw
     (Stream    : Byte_Array;
      Props     : Seven_Zip_LZMA_Props;
      Plain_Len : Natural;
      Status    : out Status_Code) return Byte_Array
   is
   begin
      return Zlib.LZMA_Raw.Decode
        (Stream, Zlib.LZMA_Properties.LZMA_Properties (Props),
         Plain_Len, Status);
   end LZMA_Decode_Raw;

   function LZMA_Decode_Raw_Encoded_Header
     (Stream    : Byte_Array;
      Props     : Seven_Zip_LZMA_Props;
      Plain_Len : Natural;
      Status    : out Status_Code) return Byte_Array
   is
   begin
      return Zlib.LZMA_Raw.Decode_Encoded_Header
        (Stream, Zlib.LZMA_Properties.LZMA_Properties (Props),
         Plain_Len, Status);
   end LZMA_Decode_Raw_Encoded_Header;

   function LZMA2_Decode
     (Payload   : Byte_Array;
      Plain_Len : Natural;
      Status    : out Status_Code) return Byte_Array
     renames Zlib.LZMA2_Decoder.Decode;

   function Seven_Zip_Entry_Name_Valid (Entry_Name : String) return Boolean is
     (Zlib.Seven_Zip_Paths.Entry_Name_Valid (Entry_Name))
     with SPARK_Mode => On;

   function Seven_Zip_Output_File_Writable (Output_Path : String) return Boolean
      renames Zlib.Seven_Zip_Paths.Output_File_Writable;

   function Seven_Zip_Input_Path_Readable (Input_Path : String) return Boolean
      renames Zlib.Seven_Zip_Paths.Input_Path_Readable;

   --  Build a one-file .7z whose data is LZMA-compressed then AES-256
   --  encrypted (method 06F10701). Folder is [AES -> LZMA] with bind pair
   --  LZMA.in <- AES.out; the AES coder props carry numCyclesPower=19, no
   --  salt, and a 16-byte IV.
   function Seven_Zip_LZMA_Encrypted
     (Input      : Byte_Array;
      Entry_Name : String;
      Password   : String;
      Status     : out Status_Code) return Byte_Array
   is
      function Encode_LZMA
        (Input_Data : Byte_Array;
         LZMA_Props : in out Byte) return Byte_Array is
      begin
         return LZMA_Encode_Selected (Input_Data, LZMA_Props);
      end Encode_LZMA;
   begin
      return
        Zlib.Seven_Zip_Encrypted_Writing.Build_AES_LZMA
          (Input, Entry_Name, Password, Encode_LZMA'Access, Status);
   end Seven_Zip_LZMA_Encrypted;

   --  Build a one-file .7z whose data is BCJ2-filtered (method 0303011B): a
   --  single BCJ2 coder with four packed streams (main, call, jump, range),
   --  stored uncompressed, exactly as stock "7z a -m0=BCJ2" lays it out.
   function Seven_Zip_BCJ2
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return Zlib.Seven_Zip_BCJ2_Writing.Build_BCJ2
        (Input, Entry_Name, Status);
   end Seven_Zip_BCJ2;

   function Seven_Zip_Stored_With_Metadata
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Zlib.Seven_Zip_Codec_Writing.Build_Copy
          (Input, Entry_Name, Metadata, Status);
   end Seven_Zip_Stored_With_Metadata;

   function Seven_Zip_Stored
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Seven_Zip_Stored_With_Metadata
          (Input, Entry_Name, No_Seven_Zip_Entry_Metadata, Status);
   end Seven_Zip_Stored;

   function Seven_Zip_Stored
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return Seven_Zip_Stored_With_Metadata (Input, Entry_Name, Metadata, Status);
   end Seven_Zip_Stored;

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Mode       : Compression_Mode;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Seven_Zip_Deflate
          (Input, Entry_Name, Mode, No_Seven_Zip_Entry_Metadata, Status);
   end Seven_Zip_Deflate;

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Mode       : Compression_Mode;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array
   is
      function Compress_Deflate
        (Input_Data : Byte_Array;
         Status     : out Status_Code) return Byte_Array
      is
      begin
         return Deflate_Raw (Input_Data, Mode, Status);
      end Compress_Deflate;
   begin
      return
        Zlib.Seven_Zip_Codec_Writing.Build_Deflate
          (Input, Entry_Name, Metadata, Compress_Deflate'Access, Status);
   end Seven_Zip_Deflate;

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Level      : Compression_Level;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Seven_Zip_Deflate
          (Input, Entry_Name, Level, No_Seven_Zip_Entry_Metadata, Status);
   end Seven_Zip_Deflate;

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Level      : Compression_Level;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array
   is
      function Compress_Deflate
        (Input_Data : Byte_Array;
         Status     : out Status_Code) return Byte_Array
      is
      begin
         return Deflate_Raw (Input_Data, Level, Status);
      end Compress_Deflate;
   begin
      return
        Zlib.Seven_Zip_Codec_Writing.Build_Deflate
          (Input, Entry_Name, Metadata, Compress_Deflate'Access, Status);
   end Seven_Zip_Deflate;

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array is
   begin
      return Seven_Zip_Deflate (Input, Entry_Name, Auto, Status);
   end Seven_Zip_Deflate;

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array is
   begin
      return Seven_Zip_Deflate (Input, Entry_Name, Auto, Metadata, Status);
   end Seven_Zip_Deflate;

   function Seven_Zip_BZip2
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Seven_Zip_BZip2
          (Input, Entry_Name, No_Seven_Zip_Entry_Metadata, Status);
   end Seven_Zip_BZip2;

   function Seven_Zip_BZip2
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array
   is
      function Compress_BZip2
        (Input_Data : Byte_Array;
         Status     : out Status_Code) return Byte_Array
      is
      begin
         return BZip2_Compress (Input_Data, Status);
      end Compress_BZip2;
   begin
      return
        Zlib.Seven_Zip_Codec_Writing.Build_BZip2
          (Input, Entry_Name, Metadata, Compress_BZip2'Access, Status);
   end Seven_Zip_BZip2;

   function Seven_Zip_LZMA
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Seven_Zip_LZMA
          (Input, Entry_Name, No_Seven_Zip_Entry_Metadata, Status);
   end Seven_Zip_LZMA;

   function Seven_Zip_LZMA
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array
   is
      function Encode_LZMA
        (Input_Data : Byte_Array;
         LZMA_Props : in out Byte) return Byte_Array
      is
      begin
         return LZMA_Encode_Selected (Input_Data, LZMA_Props);
      end Encode_LZMA;
   begin
      return
        Zlib.Seven_Zip_Codec_Writing.Build_LZMA
          (Input, Entry_Name, Metadata, Encode_LZMA'Access, Status);
   end Seven_Zip_LZMA;

   function Seven_Zip_LZMA2
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Seven_Zip_LZMA2
          (Input, Entry_Name, No_Seven_Zip_Entry_Metadata, Status);
   end Seven_Zip_LZMA2;

   function Seven_Zip_LZMA2
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Zlib.Seven_Zip_Codec_Writing.Build_LZMA2
          (Input, Entry_Name, Metadata, LZMA2_Encode'Access, Status);
   end Seven_Zip_LZMA2;

   function Seven_Zip_PPMd
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Seven_Zip_PPMd
          (Input, Entry_Name, No_Seven_Zip_Entry_Metadata, Status);
   end Seven_Zip_PPMd;

   function Seven_Zip_PPMd
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Zlib.Seven_Zip_Codec_Writing.Build_PPMd
          (Input, Entry_Name, Metadata, Status);
   end Seven_Zip_PPMd;

   function Seven_Zip_Pack_Filtered
     (Input  : Byte_Array;
      Codec  : Seven_Zip_Codec_Method;
      LZMA_Props : out Byte;
      Status : out Status_Code) return Byte_Array
   is
      function Pack_Deflate
        (Input_Data : Byte_Array;
         Status     : out Status_Code) return Byte_Array is
      begin
         return Deflate_Raw (Input_Data, Auto, Status);
      end Pack_Deflate;

      function Pack_BZip2
        (Input_Data : Byte_Array;
         Status     : out Status_Code) return Byte_Array is
      begin
         return BZip2_Compress (Input_Data, Status);
      end Pack_BZip2;

      function Pack_LZMA
        (Input_Data : Byte_Array;
         Props      : in out Byte) return Byte_Array is
      begin
         return LZMA_Encode_Selected (Input_Data, Props);
      end Pack_LZMA;

      function Pack_LZMA2 (Input_Data : Byte_Array) return Byte_Array is
      begin
         return LZMA2_Encode (Input_Data);
      end Pack_LZMA2;
   begin
      return
        Zlib.Seven_Zip_Codec_Packing.Pack_Filtered
          (Input, Codec, LZMA_Default_Props, Pack_Deflate'Access,
           Pack_BZip2'Access, Pack_LZMA'Access, Pack_LZMA2'Access,
           LZMA_Props, Status);
   end Seven_Zip_Pack_Filtered;

   function Seven_Zip_Filtered
     (Input      : Byte_Array;
      Entry_Name : String;
      Filter     : Seven_Zip_Filter_Method;
      Codec      : Seven_Zip_Codec_Method := Seven_Zip_Codec_LZMA;
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return
        Seven_Zip_Filtered
          (Input, Entry_Name, Filter, Codec, 1,
           No_Seven_Zip_Entry_Metadata, Status);
   end Seven_Zip_Filtered;

   function Seven_Zip_Filtered
     (Input          : Byte_Array;
      Entry_Name     : String;
      Filter         : Seven_Zip_Filter_Method;
      Codec          : Seven_Zip_Codec_Method;
      Delta_Distance : Positive;
      Metadata       : Seven_Zip_Entry_Metadata;
      Status         : out Status_Code) return Byte_Array
   is
   begin
      return
        Zlib.Seven_Zip_Filtered_Writing.Build_Filtered
          (Input, Entry_Name, Filter, Codec, Delta_Distance, Metadata,
           Seven_Zip_Pack_Filtered'Access, Status);
   end Seven_Zip_Filtered;

   function Seven_Zip_Compress_Graph
     (Input : Byte_Array;
      Entry_Name : String;
      Coders : Seven_Zip_Graph_Coder_Array;
      Bind_Pairs : Seven_Zip_Bind_Pair_Array;
      Status : out Status_Code;
      Metadata : Seven_Zip_Entry_Metadata := No_Seven_Zip_Entry_Metadata) return Byte_Array is separate;

   function Seven_Zip_Method_Graph
     (Packed_Data    : Byte_Array;
      Entry_Name     : String;
      Coders         : Seven_Zip_Graph_Coder_Array;
      Bind_Pairs     : Seven_Zip_Bind_Pair_Array;
      Packed_Streams : Seven_Zip_Stream_Index_Array;
      Pack_Sizes     : Seven_Zip_Size_Array;
      Unpack_Sizes   : Seven_Zip_Size_Array;
      Unpacked_CRC   : Interfaces.Unsigned_32;
      Metadata       : Seven_Zip_Entry_Metadata;
      Status         : out Status_Code) return Byte_Array is
   begin
      return
        Zlib.Seven_Zip_Codec_Writing.Build_Method_Graph
          (Packed_Data, Entry_Name, Coders, Bind_Pairs, Packed_Streams,
           Pack_Sizes, Unpack_Sizes, Unpacked_CRC, Metadata, Status);
   end Seven_Zip_Method_Graph;

   procedure Seven_Zip_Stored_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code)
   is
   begin
      Zlib.Seven_Zip_File_Writing.Write_Stored_File_Archive
        (Input_Path, Output_Path, Entry_Name, Read_Archive_Source'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Status);
   end Seven_Zip_Stored_File;

   procedure Seven_Zip_Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Mode        : Compression_Mode;
      Status      : out Status_Code)
   is
      function Compress_Deflate
        (Input  : Byte_Array;
         Status : out Status_Code) return Byte_Array is
      begin
         return Deflate_Raw (Input, Mode, Status);
      end Compress_Deflate;
   begin
      Zlib.Seven_Zip_File_Writing.Write_Deflate_File_Archive
        (Input_Path, Output_Path, Entry_Name, Read_Archive_Source'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Compress_Deflate'Access, Status);
   end Seven_Zip_Deflate_File;

   procedure Seven_Zip_Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Level       : Compression_Level;
      Status      : out Status_Code)
   is
      function Compress_Deflate
        (Input  : Byte_Array;
         Status : out Status_Code) return Byte_Array is
      begin
         return Deflate_Raw (Input, Level, Status);
      end Compress_Deflate;
   begin
      Zlib.Seven_Zip_File_Writing.Write_Deflate_File_Archive
        (Input_Path, Output_Path, Entry_Name, Read_Archive_Source'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Compress_Deflate'Access, Status);
   end Seven_Zip_Deflate_File;

   procedure Seven_Zip_Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Deflate_File
        (Input_Path, Output_Path, Entry_Name, Auto, Status);
   end Seven_Zip_Deflate_File;

   procedure Seven_Zip_BZip2_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code)
   is
      function Compress_BZip2
        (Input  : Byte_Array;
         Status : out Status_Code) return Byte_Array is
      begin
         return BZip2_Compress (Input, Status);
      end Compress_BZip2;
   begin
      Zlib.Seven_Zip_File_Writing.Write_BZip2_File_Archive
        (Input_Path, Output_Path, Entry_Name, Read_Archive_Source'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Compress_BZip2'Access, Status);
   end Seven_Zip_BZip2_File;

   procedure Seven_Zip_LZMA_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code)
   is
      function Encode_LZMA
        (Input      : Byte_Array;
         LZMA_Props : in out Byte) return Byte_Array is
      begin
         return LZMA_Encode_Selected (Input, LZMA_Props);
      end Encode_LZMA;
   begin
      Zlib.Seven_Zip_File_Writing.Write_LZMA_File_Archive
        (Input_Path, Output_Path, Entry_Name, Read_Archive_Source'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Encode_LZMA'Access, Status);
   end Seven_Zip_LZMA_File;

   procedure Seven_Zip_LZMA2_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code)
   is
   begin
      Zlib.Seven_Zip_File_Writing.Write_LZMA2_File_Archive
        (Input_Path, Output_Path, Entry_Name, Read_Archive_Source'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         LZMA2_Encode'Access, Status);
   end Seven_Zip_LZMA2_File;

   procedure Write_Folders
     (Input_Paths : Text_Array; Output_Path : String; Entry_Names : Text_Array;
      Method : Seven_Zip_Coder_Method; Mode : Compression_Mode; Solid : Boolean;
      Workers : Compression_Workers; Limits : Archive_Limits; Status : out Status_Code;
      Cancel : access function return Boolean := null; Preserve_POSIX : Boolean := False) is separate;

   procedure Seven_Zip_Stored_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code)
   is
   begin
      Write_Folders (Input_Paths, Output_Path, Entry_Names, Seven_Zip_Copy, Auto, True, 1, (others => <>), Status);
   exception
      when Storage_Error => Status := Insufficient_Memory;
   end Seven_Zip_Stored_Files;

   procedure Seven_Zip_Compressed_Files_Internal
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Method      : Seven_Zip_Coder_Method;
      Mode        : Compression_Mode;
      Level       : Compression_Level;
      Use_Level   : Boolean;
      Solid       : Boolean;
      Password    : String;
      Status      : out Status_Code;
      Workers     : Compression_Workers := 1; Limits : Archive_Limits := (others => <>))
   is
      function Pack_Deflate_Mode
        (Input       : Byte_Array;
         Mode        : Compression_Mode;
         Pack_Status : out Status_Code) return Byte_Array is
      begin
         return Deflate_Raw (Input, Mode, Pack_Status);
      end Pack_Deflate_Mode;

      function Pack_Deflate_Level
        (Input       : Byte_Array;
         Level       : Compression_Level;
         Pack_Status : out Status_Code) return Byte_Array is
      begin
         return Deflate_Raw (Input, Level, Pack_Status);
      end Pack_Deflate_Level;

      function Pack_BZip2
        (Input       : Byte_Array;
         Pack_Status : out Status_Code) return Byte_Array is
      begin
         return BZip2_Compress (Input, Pack_Status);
      end Pack_BZip2;

      function Pack_LZMA
        (Input : Byte_Array;
         Props : in out Byte) return Byte_Array is
      begin
         return LZMA_Encode_Selected (Input, Props);
      end Pack_LZMA;

      function Pack_LZMA2 (Input : Byte_Array) return Byte_Array is
      begin
         return LZMA2_Encode (Input);
      end Pack_LZMA2;
      procedure Publish (Path : String; Data : Byte_Array; Result : out Status_Code) is
         Stage : Staged_Output.Staged_File;
      begin
         if Interfaces.Unsigned_64 (Data'Length) > Limits.Max_Output_Bytes then
            Result := Insufficient_Memory;
            return;
         end if;
         Staged_Output.Create (Stage, Path);
         Staged_Output.Write (Stage, Data);
         Staged_Output.Commit (Stage);
         Result := Ok;
      exception
         when Staged_Output.Output_Failed => Result := Output_File_Error;
      end Publish;
   begin
      if Password = "" and then not Use_Level then
         Write_Folders (Input_Paths, Output_Path, Entry_Names, Method, Mode, Solid, Workers, Limits, Status);
         return;
      end if;
      Zlib.Seven_Zip_File_Writing.Write_Compressed_File_List_Selected
        (Input_Paths, Output_Path, Entry_Names, Method, Mode, Level, Use_Level,
         Solid, Password, Read_Archive_Source'Access, Publish'Access,
         Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Pack_Deflate_Mode'Access, Pack_Deflate_Level'Access,
         Pack_BZip2'Access, Pack_LZMA'Access, Pack_LZMA2'Access,
         LZMA_Default_Props, Status);
   exception
      when Storage_Error => Status := Insufficient_Memory;
   end Seven_Zip_Compressed_Files_Internal;

   procedure Seven_Zip_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Codec       : Seven_Zip_Codec_Method;
      Status      : out Status_Code;
      Workers     : Compression_Workers := 1; Limits : Archive_Limits := (others => <>);
      Cancel      : access function return Boolean := null; Preserve_POSIX : Boolean := False) is
      Method : constant Seven_Zip_Coder_Method :=
        Seven_Zip_Methods.Method_For_Codec (Codec);
      subtype U64 is Interfaces.Unsigned_64;
      Total, Names : U64 := 0;
      Cost : U64 := U64 (Natural'Min (Workers, Input_Paths'Length)) * 40 * 1_048_576;
   begin
      if Preserve_POSIX and then not Archive_Unix.Supported then
         Status := Unsupported_Method;
         return;
      end if;
      if Input_Paths'Length > Limits.Max_Entries then
         Status := Insufficient_Memory;
         return;
      end if;
      for Name of Entry_Names loop
         if U64 (US.Length (Name)) > Limits.Max_Metadata_Bytes - Names then
            Status := Insufficient_Memory;
            return;
         end if;
         Names := Names + U64 (US.Length (Name));
      end loop;
      Cost := Cost + 12 * Names + U64 (Input_Paths'Length) * 512;
      for Path of Input_Paths loop
         declare
            Name : constant String := US.To_String (Path);
            use type Native_Files.File_Kind;
            N : constant U64 := (if Native_Files.Is_Link (Name) then U64 (Native_Files.Link_Data (Name)'Length)
                                 elsif Native_Files.Kind (Name) = Native_Files.Directory then 0
                                 else U64 (Native_Files.Size (Name)));
         begin
            if N > Limits.Max_Entry_Bytes or else N > Limits.Max_Input_Bytes - Total
              or else Cost > Limits.Max_Memory_Bytes
            then
               Status := Insufficient_Memory;
               return;
            end if;
            Total := Total + N;
         end;
      end loop;
      Write_Folders (Input_Paths, Output_Path, Entry_Names, Method, Auto, False, Workers, Limits, Status,
                     Cancel, Preserve_POSIX);
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when Ada.IO_Exceptions.Name_Error | Ada.IO_Exceptions.Use_Error => Status := Input_File_Error;
   end Seven_Zip_Files;

   procedure Seven_Zip_Deflate_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Mode        : Compression_Mode;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_Deflate_Method,
         Mode, Default_Level, False, False, "", Status);
   end Seven_Zip_Deflate_Files;

   procedure Seven_Zip_Deflate_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Level       : Compression_Level;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_Deflate_Method,
         Auto, Level, True, False, "", Status);
   end Seven_Zip_Deflate_Files;

   procedure Seven_Zip_Deflate_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Deflate_Files
        (Input_Paths, Output_Path, Entry_Names, Auto, Status);
   end Seven_Zip_Deflate_Files;

   procedure Seven_Zip_BZip2_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_BZip2_Method,
         Auto, Default_Level, False, False, "", Status);
   end Seven_Zip_BZip2_Files;

   procedure Seven_Zip_LZMA_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_LZMA_Method,
         Auto, Default_Level, False, False, "", Status);
   end Seven_Zip_LZMA_Files;

   procedure Seven_Zip_LZMA2_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_LZMA2_Method,
         Auto, Default_Level, False, False, "", Status);
   end Seven_Zip_LZMA2_Files;

   procedure Seven_Zip_PPMd_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_PPMd_Method,
         Auto, Default_Level, False, False, "", Status);
   end Seven_Zip_PPMd_Files;

   procedure Seven_Zip_LZMA_Solid_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_LZMA_Method,
         Auto, Default_Level, False, True, "", Status);
   end Seven_Zip_LZMA_Solid_Files;

   procedure Seven_Zip_LZMA2_Solid_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_LZMA2_Method,
         Auto, Default_Level, False, True, "", Status);
   end Seven_Zip_LZMA2_Solid_Files;

   procedure Seven_Zip_PPMd_Solid_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_PPMd_Method,
         Auto, Default_Level, False, True, "", Status);
   end Seven_Zip_PPMd_Solid_Files;

   procedure Seven_Zip_LZMA_Encrypted_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Password    : String;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_LZMA_Method,
         Auto, Default_Level, False, True, Password, Status);
   end Seven_Zip_LZMA_Encrypted_Files;

   procedure Seven_Zip_LZMA2_Encrypted_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Password    : String;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_LZMA2_Method,
         Auto, Default_Level, False, True, Password, Status);
   end Seven_Zip_LZMA2_Encrypted_Files;

   procedure Seven_Zip_PPMd_Encrypted_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Password    : String;
      Status      : out Status_Code) is
   begin
      Seven_Zip_Compressed_Files_Internal
        (Input_Paths, Output_Path, Entry_Names, Seven_Zip_PPMd_Method,
         Auto, Default_Level, False, True, Password, Status);
   end Seven_Zip_PPMd_Encrypted_Files;

   --  The cancel callback of an extraction its caller cannot cancel.
   function Never_Cancel return Boolean is (False);
   function Discover_Archive_Volumes
     (First_Path : String; Status : out Status_Code; Max_Volumes : Positive := 65_536) return Text_Array is separate;

   procedure Split_ZIP_File
     (Archive_Path, Output_Path : String; Volume_Size : Positive; Status : out Status_Code) renames
       ZIP_Streaming_Extraction.Split;

   function List_ZIP_File_Entries
     (Volume_Paths : Text_Array; Status : out Status_Code) return Archive_Entry_Array is
      Handled : Boolean;
   begin
      if Volume_Paths'Length = 0 then
         Status := Invalid_Header;
         return [];
      end if;
      return Result : constant Archive_Entry_Array := ZIP_Streaming_Extraction.List_Entries
        (Ada.Strings.Unbounded.To_String (Volume_Paths (Volume_Paths'Last)), Handled, Status, Volume_Paths)
      do
         if not Handled then
            Status := Invalid_Header;
         end if;
      end return;
   end List_ZIP_File_Entries;

   procedure Extract_ZIP_File_Entry_To_File
     (Volume_Paths : Text_Array; Entry_Name, Output_Path : String; Status : out Status_Code;
      Password : String := "") is
      Handled : Boolean;
   begin
      if Volume_Paths'Length = 0 then
         Status := Invalid_Header;
         return;
      end if;
      ZIP_Streaming_Extraction.Extract_Entry_To_File
        (Ada.Strings.Unbounded.To_String (Volume_Paths (Volume_Paths'Last)),
         Entry_Name, Output_Path, Password, Handled, Status, Volume_Paths);
      if not Handled then
         Status := Invalid_Header;
      end if;
   end Extract_ZIP_File_Entry_To_File;

   procedure Extract_ZIP_File_To_Directory
     (Volume_Paths : Text_Array; Destination_Dir : String; Status : out Status_Code;
      Password : String := ""; Limits : Archive_Limits := (others => <>)) is
      Handled : Boolean;
   begin
      if Volume_Paths'Length = 0 then
         Status := Invalid_Header;
         return;
      end if;
      ZIP_Streaming_Extraction.Extract_To_Directory
        (Ada.Strings.Unbounded.To_String (Volume_Paths (Volume_Paths'Last)),
         Destination_Dir, Safe_ZIP_Entry_Name'Access, Password, Never_Cancel'Access, Limits,
         Handled, Status, Volume_Paths);
      if not Handled then
         Status := Invalid_Header;
      end if;
   end Extract_ZIP_File_To_Directory;

   type Folder_Transform is record
      Method : Seven_Zip_Coder_Method := Seven_Zip_Copy;
      Distance : Natural := 0;
   end record;
   package Transform_Lists is new Ada.Containers.Vectors (Positive, Folder_Transform);
   type Folder_Cache (Cancel : not null access function return Boolean) is limited record
      Spool : Staged_Output.Staged_File;
      Transform_Count : Natural := 0;
      Transforms : Transform_Lists.Vector;
      Target : US.Unbounded_String;
      Relative : US.Unbounded_String;
      Folder : Natural := 0;
      Published : Boolean := False;
      Expected : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Room : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Temporary : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
   end record;

   subtype File_Pos is Interfaces.Unsigned_64;

   procedure Spool_Folder
     (Fetch : not null access function (First, Last : File_Pos) return Byte_Array;
      First, Length, Expected : File_Pos; Method : Seven_Zip_Coder_Method;
      Props : Seven_Zip_LZMA_Props; Order : Positive; Memory : Interfaces.Unsigned_32;
      Check_Packed : Boolean; Packed_CRC : Interfaces.Unsigned_32;
      Check_Plain : Boolean; Plain_CRC : Interfaces.Unsigned_32;
      Cache : in out Folder_Cache; Status : out Status_Code) is separate;

   type Graph_Pack is record
      Base, Size : File_Pos := 0;
      Check : Boolean := False;
      CRC : Interfaces.Unsigned_32 := 0;
   end record;
   type Graph_Packs is array (Positive range <>) of Graph_Pack;

   procedure Spool_Graph
     (Fetch : not null access function (First, Last : File_Pos) return Byte_Array;
      Packs : Graph_Packs; Inputs : Seven_Zip_Folder_Decoding.Input_Map;
      Coders : Seven_Zip_Folder_Decoding.Folder_Coder_Array; Final : Positive;
      Password : String; Verify : Boolean; CRC : Interfaces.Unsigned_32;
      Cache : in out Folder_Cache; Status : out Status_Code) is separate;

   function Decode_Header_Payload
     (Input          : Byte_Array;
      Method         : Seven_Zip_Coder_Method;
      LZMA_Props     : Byte_Array;
      Expected_Size  : Natural;
      Delta_Distance : Positive;
      PPMd_Order     : Natural;
      PPMd_Memory    : Interfaces.Unsigned_32;
      Decode_Status  : out Status_Code) return Byte_Array
   is separate;

   --  Archive_Image need only span the header region at its true archive
   --  offsets, and Signature_Region the signature header. A non-null
   --  Fetch_Packed supplies each folder's packed stream, so an archive can be
   --  extracted from without being held. Whole-image callers pass the same
   --  array twice and a null hook, which is what this did before.
   package Size_Lists is new Ada.Containers.Vectors (Positive, File_Pos, Interfaces."=");

   function Extract_Seven_Zip_Entry
     (Archive_Image    : Byte_Array;
      Entry_Name       : String;
      Password         : String;
      Signature_Region : Byte_Array;
      Fetch_Packed     : access function
        (First, Last : File_Pos) return Byte_Array;
      Use_Preset_Info  : Boolean;
      Preset_Info      : Zlib.Seven_Zip_Container.Start_Header_Info;
      Status           : out Status_Code;
      Kind             : out Seven_Zip_Entry_Kind;
      Metadata         : out Seven_Zip_Entry_Metadata;
      Cache : access Folder_Cache := null) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];

      function Packed_Region (First, Last : File_Pos) return Byte_Array
      is
      begin
         if Last < First then
            return Empty;
         elsif Fetch_Packed = null then
            return Archive_Image (Natural (First) .. Natural (Last));
         else
            return Fetch_Packed (First, Last);
         end if;
      end Packed_Region;
   begin
      Status := Unsupported_Method;
      Kind := Seven_Zip_File_Entry;
      Metadata := No_Seven_Zip_Entry_Metadata;

      if not Seven_Zip_Entry_Name_Valid (Entry_Name)
        or else Signature_Region'Length < 33
      then
         return Empty;
      end if;

      declare
         F : Natural := 0;
      begin
         if not Seven_Zip_Find_Signature (Signature_Region, F)
           or else Signature_Region'Last - F + 1 < 33
         then
            return Empty;
         end if;

         declare
            Info : Zlib.Seven_Zip_Container.Start_Header_Info;
         begin
            --  Read_Start_Header validates the header against the array it
            --  is handed. A caller reading from a file holds only a bounded
            --  prefix, so it resolves the two offsets against the file itself
            --  and passes the result in.
            if Use_Preset_Info then
               Info := Preset_Info;
            elsif not Zlib.Seven_Zip_Container.Read_Start_Header
              (Signature_Region, F, Info, Status)
            then
               return Empty;
            end if;

            declare
               Payload_First : constant Natural := Info.Payload_First;
               Payload_Count : constant File_Pos := Info.Payload_Count;
               Header_First  : constant Natural := Info.Header_First;
               Header_Last   : constant Natural := Info.Header_Last;
               Header_Count  : constant Natural := Info.Header_Count;
               Header : Byte_Array renames Archive_Image (Header_First .. Header_Last);
               Layout : Seven_Zip_Streams.Layout;
               Packed_Lengths : Size_Lists.Vector;
               Pack_Checks : Seven_Zip_Digests.Checks.Vector;
               procedure Remember (Index : Positive; Size : File_Pos) is
                  pragma Unreferenced (Index);
               begin
                  Packed_Lengths.Append (Size);
               end Remember;
               function Pack_Sizes (Index : Positive) return File_Pos is (Packed_Lengths.Element (Index));
               Pos           : Natural := Header_First;
               Value         : Interfaces.Unsigned_64 := 0;
               B             : Byte := 0;
            begin
                  if Archive_Image (Header_First) = 16#17# then
                     declare
                        Encoded_Header_Pack_Pos : File_Pos := 0;
                        Header_Status           : Status_Code := Ok;
                        Decoded_Header          : constant Byte_Array :=
                          Zlib.Seven_Zip_Header_Reading.Decode_Encoded_Header
                            (Archive_Image, Password, Info,
                             Decode_Header_Payload'Access,
                             Fetch_Packed => Fetch_Packed,
                             Pack_Pos => Encoded_Header_Pack_Pos,
                             Status   => Header_Status);
                     begin
                        if Header_Status /= Ok then
                           Status := Header_Status;
                           return Empty;
                        end if;

                        if Decoded_Header'Length = 0
                          or else Decoded_Header (Decoded_Header'First) /= 1
                        then
                           Status := Unsupported_Method;
                           return Empty;
                        end if;

                        declare
                           Normalized_Header : Byte_Array renames Decoded_Header;
                        begin
                           --  A caller reading from a file recurses on the
                           --  decoded header while keeping the archive's own
                           --  packed area. Rebuilding an image instead would
                           --  need the payload prefix, which is nearly the
                           --  whole archive, and would undo the point of
                           --  reading from a file at all.
                           if Fetch_Packed /= null then
                              return Extract_Seven_Zip_Entry
                                (Archive_Image    => Normalized_Header,
                                 Entry_Name       => Entry_Name,
                                 Password         => Password,
                                 Signature_Region => Signature_Region,
                                 Fetch_Packed     => Fetch_Packed,
                                 Use_Preset_Info  => True,
                                 Preset_Info      =>
                                   (Payload_First => Payload_First,
                                    Header_First  => Normalized_Header'First,
                                    Header_Last   => Normalized_Header'Last,
                                    --  The decoded header describes only the
                                    --  file streams, which end where the
                                    --  encoded header's own packed stream
                                    --  begins.
                                    Payload_Count => Encoded_Header_Pack_Pos,
                                    Header_Count  => Normalized_Header'Length,
                                    Header_CRC    => 0),
                                 Status           => Status,
                                 Kind             => Kind,
                                 Metadata         => Metadata, Cache => Cache);
                           end if;

                           declare
                              Synthetic_Payload : constant Byte_Array :=
                                Packed_Region
                                  (File_Pos (Payload_First), File_Pos (Payload_First) + Encoded_Header_Pack_Pos - 1);
                              Synthetic_Image : constant Byte_Array :=
                                Zlib.Seven_Zip_Container.Build_Archive
                                  (Normalized_Header, Synthetic_Payload);
                           begin
                              return Extract_Seven_Zip_Entry
                                (Synthetic_Image, Entry_Name, Password,
                                 Signature_Region => Synthetic_Image,
                                 Fetch_Packed     => null,
                                 Use_Preset_Info  => False,
                                 Preset_Info      => (others => <>),
                                 Status           => Status,
                                 Kind             => Kind,
                                 Metadata         => Metadata, Cache => Cache);
                           end;
                        end;
                     end;
                  end if;

                  if not Seven_Zip_Expect_Byte (Archive_Image, Pos, Header_Last, 16#01#)
                  then
                     return Empty;
                  end if;

                  if Pos <= Header_Last
                    and then Archive_Image (Pos) = 16#02#
                  then
                     Pos := Pos + 1;
                     if not Seven_Zip_Skip_Properties
                       (Archive_Image, Pos, Header_Last)
                     then
                        return Empty;
                     end if;
                  end if;

                  if Pos <= Header_Last and then Archive_Image (Pos) = 3 then
                     declare
                        Start, Length : File_Pos;
                        Inline : constant Byte_Array := Seven_Zip_External.Expand
                          (Archive_Image (Pos .. Header_Last), File_Pos (Payload_First), Payload_Count,
                           Password, Packed_Region'Access, Start, Length, Status);
                        function Main (First, Last : File_Pos) return Byte_Array is
                        begin
                           if First > Last or else First = 0 or else Last > Length then
                              return [];
                           end if;
                           return Packed_Region (File_Pos (Payload_First) + Start + (First - 1),
                                                 File_Pos (Payload_First) + Start + (Last - 1));
                        end Main;
                     begin
                        if Status /= Ok then
                           return Empty;
                        end if;
                        return Extract_Seven_Zip_Entry
                          (Inline, Entry_Name, Password, Signature_Region, Main'Access, True,
                           (Payload_First => 1, Payload_Count => Length, Header_First => Inline'First,
                            Header_Last => Inline'Last, Header_Count => Inline'Length, Header_CRC => 0),
                           Status, Kind, Metadata, Cache);
                     end;
                  end if;

                  if Pos <= Header_Last
                    and then Archive_Image (Pos) = 16#05#
                  then
                     Pos := Pos + 1;
                     if not Read_Seven_Zip_Number
                       (Archive_Image, Pos, Header_Last, Value)
                       or else Value = 0
                       or else Value > Interfaces.Unsigned_64 (Header_Last - Pos + 1)
                     then
                        return Empty;
                     end if;

                     declare
                        File_Count : constant Natural := Natural (Value);
                        Target_File : Zlib.Seven_Zip_Properties.Files_Info_Target;
                        Stream_Count : Natural := 0;
                     begin
                        if not Zlib.Seven_Zip_Properties.Read_Target_Entry
                          (Archive_Image, Pos, Header_Last, File_Count,
                           Entry_Name, Target_File, Stream_Count)
                          or else Stream_Count /= 0
                          or else not Seven_Zip_Read_Byte
                            (Archive_Image, Pos, Header_Last, B)
                          or else B /= 0
                          or else Pos /= Header_Last + 1
                          or else Target_File.Has_Stream
                        then
                           return Empty;
                        end if;

                        if Target_File.Is_Directory then
                           Kind := Seven_Zip_Directory_Entry;
                        else
                           Kind := Seven_Zip_File_Entry;
                        end if;

                        Metadata := Target_File.Metadata;

                        Status := Ok;
                        return Empty;
                     end;
                  end if;

                  if not Seven_Zip_Streams.Read_Layout (Header, Pos, Layout, Remember'Access, Pack_Checks)
                    or else Layout.Offset /= 0 or else Layout.Packed_Bytes /= Payload_Count
                  then
                     return Empty;
                  end if;

                  declare
                     Stream_Count : constant Positive := Layout.Streams;
                     package FD renames Seven_Zip_Folder_Decoding;
                     type Row (Count, Ports : Positive) is record
                        Info : FD.Folder_Graph_Info (Count, Ports);
                        Methods : FD.Folder_Method_Array (1 .. Count);
                        Nodes : FD.Folder_Coder_Array (1 .. Count);
                     end record;
                     type Row_Access is access Row;
                     procedure Free_Row is new Ada.Unchecked_Deallocation (Row, Row_Access);
                     type Rows is array (1 .. Stream_Count) of Row_Access;
                     type Owner is new Ada.Finalization.Limited_Controlled with record
                        Data : Rows;
                     end record;
                     overriding procedure Finalize (Item : in out Owner) is
                     begin
                        for Item_Row of Item.Data loop
                           Free_Row (Item_Row);
                        end loop;
                     end Finalize;
                     type Pack_CRC_Defined_Array is array (1 .. Stream_Count) of Boolean;
                     type Folder_Coder_Count_Array is array (1 .. Stream_Count) of Natural;
                     type Folder_Packed_Coder_Array is array (1 .. Stream_Count) of Natural;
                     type Folder_Terminal_Coder_Array is array (1 .. Stream_Count) of Natural;
                     type Folder_Reverse_Chain_Array is array (1 .. Stream_Count) of Boolean;
                     type Folder_Pack_First_Array is array (1 .. Stream_Count) of Natural;
                     type Folder_Pack_Count_Array is array (1 .. Stream_Count) of Natural;
                     type Folder_Pack_Indices_Read_Array is array (1 .. Stream_Count) of Boolean;
                     type Delta_Distances_Array is array (1 .. Stream_Count) of Natural;
                     type PPMd_Orders_Array is array (1 .. Stream_Count) of Natural;
                     subtype Unpack_CRC_Defined_Array is Seven_Zip_Container.Boolean_Array (1 .. Stream_Count);
                     subtype Substream_Folders_Array is Seven_Zip_Streams.Folder_Indices (1 .. Header_Count);
                     subtype Substream_CRC_Defined_Array is Seven_Zip_Container.Boolean_Array (1 .. Header_Count);
                     type Tables_Record is record
                        Folders : Owner;
                        Pack_CRCs : Seven_Zip_U32_Array (1 .. Stream_Count);
                        Pack_CRC_Defined : Pack_CRC_Defined_Array :=
                          [others => False];
                        Methods : Seven_Zip_Coder_Method_Array (1 .. Stream_Count);
                        Folder_Coder_Count : Folder_Coder_Count_Array :=
                          [others => 1];
                        Folder_Packed_Coder : Folder_Packed_Coder_Array :=
                          [others => 1];
                        Folder_Terminal_Coder : Folder_Terminal_Coder_Array :=
                          [others => 1];
                        Folder_Reverse_Chain : Folder_Reverse_Chain_Array := [others => False];
                        Folder_Pack_First : Folder_Pack_First_Array :=
                          [others => 0];
                        Folder_Pack_Count : Folder_Pack_Count_Array :=
                          [others => 1];
                        Folder_Pack_Indices_Read : Folder_Pack_Indices_Read_Array :=
                          [others => False];
                        Delta_Distances : Delta_Distances_Array :=
                          [others => 1];
                        PPMd_Orders : PPMd_Orders_Array :=
                          [others => 0];
                        PPMd_Memories : Seven_Zip_U32_Array (1 .. Stream_Count) :=
                          [others => 0];
                        LZMA_Props : Seven_Zip_LZMA_Props_Array (1 .. Stream_Count) :=
                          [others =>
                             Seven_Zip_LZMA_Props
                               (Zlib.LZMA_Properties.Default_Dict_Properties
                                  (LZMA_Default_Props))];
                        Unpack_Sizes : Seven_Zip_U64_Array (1 .. Stream_Count);
                        Unpack_CRCs : Seven_Zip_U32_Array (1 .. Stream_Count);
                        Unpack_CRC_Defined : Unpack_CRC_Defined_Array :=
                          [others => False];
                        Substream_Sizes : Seven_Zip_U64_Array (1 .. Header_Count) :=
                          [others => 0];
                        Substream_Folders : Substream_Folders_Array :=
                          [others => 0];
                        Substream_CRCs : Seven_Zip_U32_Array (1 .. Header_Count) :=
                          [others => 0];
                        Substream_CRC_Defined : Substream_CRC_Defined_Array :=
                          [others => False];
                     end record;
                     package Tables_Storage is new Heap_Objects (Tables_Record);
                     Tables : Tables_Storage.Holder;
                     R : Rows renames Tables.Data.Folders.Data;
                     Pack_CRCs : Seven_Zip_U32_Array renames Tables.Data.Pack_CRCs;
                     Pack_CRC_Defined : Pack_CRC_Defined_Array renames Tables.Data.Pack_CRC_Defined;
                     Methods : Seven_Zip_Coder_Method_Array renames Tables.Data.Methods;
                     Folder_Coder_Count : Folder_Coder_Count_Array renames Tables.Data.Folder_Coder_Count;
                     Folder_Packed_Coder : Folder_Packed_Coder_Array renames Tables.Data.Folder_Packed_Coder;
                     Folder_Terminal_Coder : Folder_Terminal_Coder_Array renames Tables.Data.Folder_Terminal_Coder;
                     Folder_Reverse_Chain : Folder_Reverse_Chain_Array renames Tables.Data.Folder_Reverse_Chain;
                     Folder_Pack_First : Folder_Pack_First_Array renames Tables.Data.Folder_Pack_First;
                     Folder_Pack_Count : Folder_Pack_Count_Array renames Tables.Data.Folder_Pack_Count;
                     Folder_Pack_Indices_Read : Folder_Pack_Indices_Read_Array renames
                       Tables.Data.Folder_Pack_Indices_Read;
                     Delta_Distances : Delta_Distances_Array renames Tables.Data.Delta_Distances;
                     PPMd_Orders : PPMd_Orders_Array renames Tables.Data.PPMd_Orders;
                     PPMd_Memories : Seven_Zip_U32_Array renames Tables.Data.PPMd_Memories;
                     LZMA_Props : Seven_Zip_LZMA_Props_Array renames Tables.Data.LZMA_Props;
                     Unpack_Sizes : Seven_Zip_U64_Array renames Tables.Data.Unpack_Sizes;
                     Unpack_CRCs : Seven_Zip_U32_Array renames Tables.Data.Unpack_CRCs;
                     Unpack_CRC_Defined : Unpack_CRC_Defined_Array renames Tables.Data.Unpack_CRC_Defined;
                     Substream_Sizes : Seven_Zip_U64_Array renames Tables.Data.Substream_Sizes;
                     Substream_Folders : Substream_Folders_Array renames Tables.Data.Substream_Folders;
                     Substream_CRCs : Seven_Zip_U32_Array renames Tables.Data.Substream_CRCs;
                     Substream_CRC_Defined : Substream_CRC_Defined_Array renames Tables.Data.Substream_CRC_Defined;
                     Folder_Count : constant Positive := Layout.Folders;
                     Substream_Count : Natural := Stream_Count;
                     Target_Index : Natural := 0;
                  begin
                     for I in 1 .. Pack_Checks.Last_Index loop
                        Pack_CRCs (I) := Pack_Checks (I).Value;
                        Pack_CRC_Defined (I) := Pack_Checks (I).Defined;
                     end loop;
                     Pack_Checks.Clear;

                     declare
                        Next_Pack_Index : Natural := 1;
                     begin
                        for I in 1 .. Folder_Count loop
                           if not Read_Seven_Zip_Number
                             (Archive_Image, Pos, Header_Last, Value)
                             or else Value < 1
                             or else Value >
                               Interfaces.Unsigned_64 ((Header_Last - Pos + 1) / 2)
                           then
                              return Empty;
                           end if;

                           declare
                              Coder_Count : constant Natural := Natural (Value);
                           begin
                              R (I) := new Row (Coder_Count, 4 * Coder_Count);
                              Folder_Coder_Count (I) := Coder_Count;
                              for C of R (I).Nodes loop
                                 C.LZMA_Props := Byte_Array
                                   (Zlib.LZMA_Properties.Default_Dict_Properties (LZMA_Default_Props));
                              end loop;

                              for Coder_Index in 1 .. Coder_Count loop
                                 declare
                                    Item : Seven_Zip_Streams.Coder;
                                    Has_Streams : Boolean renames Item.Explicit_Ports;
                                    Has_Props : Boolean renames Item.Properties;
                                    Prop_Size : Interfaces.Unsigned_64 := 0;
                                    Parsed_Method : Seven_Zip_Coder_Method;
                                 begin
                                    if not Seven_Zip_Streams.Read_Coder (Header, Pos, Item)
                                      or else Item.Length > Seven_Zip_Method_ID_Length'Last
                                      or else not Method_For_ID (Item.ID, Item.Length, Parsed_Method)
                                    then
                                       return Empty;
                                    end if;
                                    declare
                                       Desc : constant Seven_Zip_Coder_Descriptor := Descriptor (Parsed_Method);
                                    begin
                                       if Item.Inputs /= File_Pos (Desc.Input_Count)
                                         or else Item.Outputs /= File_Pos (Desc.Output_Count)
                                       then
                                          return Empty;
                                       end if;
                                    end;

                                    if Is_Propertyless_Coder (Parsed_Method) then
                                       if Has_Streams or else Has_Props then
                                          return Empty;
                                       end if;
                                    else
                                       case Parsed_Method is
                                          when Seven_Zip_LZMA_Method =>
                                          if Has_Streams
                                            or else not Has_Props
                                            or else not Read_Seven_Zip_Number
                                              (Archive_Image, Pos, Header_Last,
                                               Prop_Size)
                                            or else Prop_Size /= 5
                                          then
                                             return Empty;
                                          end if;

                                          for J in 1 .. 5 loop
                                             if not Seven_Zip_Read_Byte
                                               (Archive_Image, Pos, Header_Last,
                                                R (I).Nodes (Coder_Index).LZMA_Props (J))
                                             then
                                                return Empty;
                                             end if;
                                          end loop;

                                          if not Valid_LZMA_Props
                                            (R (I).Nodes (Coder_Index).LZMA_Props (1))
                                          then
                                             return Empty;
                                          end if;

                                          when Seven_Zip_PPMd_Method =>
                                          if Has_Streams
                                            or else not Has_Props
                                            or else not Read_Seven_Zip_Number
                                              (Archive_Image, Pos, Header_Last,
                                               Prop_Size)
                                            or else Prop_Size /= 5
                                            or else not Seven_Zip_Read_Byte
                                              (Archive_Image, Pos, Header_Last,
                                               B)
                                            or else not Seven_Zip_Has_Bytes
                                              (Pos, Header_Last, 4)
                                          then
                                             return Empty;
                                          end if;

                                          R (I).Nodes (Coder_Index).PPMd_Order :=
                                            Natural (B);
                                          R (I).Nodes (Coder_Index).PPMd_Memory :=
                                            Seven_Zip_U32_At
                                              (Archive_Image, Pos);
                                          if not Seven_Zip_Valid_PPMd_Props
                                            (R (I).Nodes (Coder_Index).PPMd_Order,
                                             R (I).Nodes (Coder_Index).PPMd_Memory)
                                          then
                                             return Empty;
                                          end if;
                                          Pos := Pos + 4;

                                          when Seven_Zip_LZMA2_Method =>
                                          if Has_Streams
                                            or else not Has_Props
                                            or else not Read_Seven_Zip_Number
                                              (Archive_Image, Pos, Header_Last,
                                               Prop_Size)
                                            or else Prop_Size /= 1
                                            or else not Seven_Zip_Read_Byte
                                              (Archive_Image, Pos, Header_Last,
                                               B)
                                            or else B > 40
                                          then
                                             return Empty;
                                          end if;

                                          R (I).Nodes (Coder_Index).LZMA_Props (1) := B;

                                          when Seven_Zip_Delta_Method =>
                                          if Has_Streams
                                            or else not Has_Props
                                            or else not Read_Seven_Zip_Number
                                              (Archive_Image, Pos, Header_Last,
                                               Prop_Size)
                                            or else Prop_Size /= 1
                                            or else not Seven_Zip_Read_Byte
                                              (Archive_Image, Pos, Header_Last,
                                               B)
                                          then
                                             return Empty;
                                          end if;
                                          R (I).Nodes (Coder_Index).Delta_Distance := Natural (B) + 1;

                                          when Seven_Zip_AES_Method =>
                                          --  7zAES (AES-256 + SHA-256).
                                          if Has_Streams
                                            or else not Has_Props
                                            or else not Read_Seven_Zip_Number
                                              (Archive_Image, Pos, Header_Last,
                                               Prop_Size)
                                            or else Prop_Size < 1
                                            or else not Seven_Zip_Has_Bytes
                                              (Pos, Header_Last,
                                               Natural (Prop_Size))
                                          then
                                             return Empty;
                                          end if;

                                          declare
                                             Storage : constant Heap_Bytes.Holder :=
                                               Heap_Bytes.Create (1, Natural (Prop_Size));
                                             PB : Byte_Array renames Storage.Data.all;
                                             B0, B1 : Natural := 0;
                                             Salt_Sz : Natural := 0;
                                             IV_Sz   : Natural := 0;
                                             PP      : Natural := 0;
                                          begin
                                             for J in PB'Range loop
                                                PB (J) := Archive_Image (Pos);
                                                Pos := Pos + 1;
                                             end loop;

                                             B0 := Natural (PB (1));
                                             R (I).Nodes (Coder_Index).AES_Cycles := B0 mod 64;
                                             if (B0 / 64) /= 0
                                               and then Natural (Prop_Size) >= 2
                                             then
                                                B1 := Natural (PB (2));
                                                PP := 3;
                                             else
                                                PP := 2;
                                             end if;

                                             Salt_Sz :=
                                               ((B0 / 128) mod 2) + (B1 / 16);
                                             IV_Sz :=
                                               ((B0 / 64) mod 2) + (B1 mod 16);
                                             if Salt_Sz > 16
                                               or else IV_Sz > 16
                                               or else Natural (Prop_Size) <
                                                 (PP - 1) + Salt_Sz + IV_Sz
                                             then
                                                return Empty;
                                             end if;

                                             R (I).Nodes (Coder_Index).AES_Salt_Len := Salt_Sz;
                                             R (I).Nodes (Coder_Index).AES_IV_Len := IV_Sz;
                                             for J in 1 .. Salt_Sz loop
                                                R (I).Nodes (Coder_Index).AES_Salt (J) :=
                                                  PB (PP + J - 1);
                                             end loop;
                                             for J in 1 .. IV_Sz loop
                                                R (I).Nodes (Coder_Index).AES_IV (J) :=
                                                  PB (PP + Salt_Sz + J - 1);
                                             end loop;
                                          end;

                                       when Seven_Zip_BCJ2_Method =>
                                          if not Has_Streams
                                            or else Has_Props
                                          then
                                             return Empty;
                                          end if;

                                          when others =>
                                             return Empty;
                                       end case;
                                    end if;

                                    R (I).Nodes (Coder_Index).Method :=
                                      Parsed_Method;

                                 end;
                              end loop;

                              declare
                                 Graph_Methods : FD.Folder_Method_Array renames R (I).Methods;
                                 Graph_Info : FD.Folder_Graph_Info renames R (I).Info;
                              begin
                                 for Coder_Index in 1 .. Coder_Count loop
                                    Graph_Methods (Coder_Index) :=
                                      R (I).Nodes (Coder_Index).Method;
                                 end loop;

                                 if not Zlib.Seven_Zip_Folder_Decoding
                                   .Analyze_Bind_Pairs
                                     (Archive_Image, Pos, Header_Last,
                                      Coder_Count, Graph_Methods, Graph_Info)
                                 then
                                    return Empty;
                                 end if;

                                 Folder_Packed_Coder (I) :=
                                   Graph_Info.Packed_Coder;
                                 Folder_Terminal_Coder (I) :=
                                   Graph_Info.Terminal_Coder;
                                 Folder_Reverse_Chain (I) :=
                                   Graph_Info.Reverse_Chain;
                                 Folder_Pack_Count (I) := Graph_Info.Pack_Count;
                                 Folder_Pack_Indices_Read (I) :=
                                   Graph_Info.Pack_Indices_Read;

                              end;

                              declare
                                 Packed_Coder : constant Natural :=
                                   Folder_Packed_Coder (I);
                              begin
                                 Methods (I) :=
                                   R (I).Nodes (Packed_Coder).Method;
                                 LZMA_Props (I) :=
                                   Seven_Zip_LZMA_Props (R (I).Nodes (Packed_Coder).LZMA_Props);
                                 PPMd_Orders (I) :=
                                   R (I).Nodes (Packed_Coder).PPMd_Order;
                                 PPMd_Memories (I) :=
                                   R (I).Nodes (Packed_Coder).PPMd_Memory;
                                 Delta_Distances (I) :=
                                   R (I).Nodes (Packed_Coder).Delta_Distance;
                              end;

                              Folder_Pack_First (I) := Next_Pack_Index;
                              if Folder_Pack_Count (I) >
                                Stream_Count - Next_Pack_Index + 1
                              then
                                 return Empty;
                              end if;

                              if Folder_Pack_Count (I) > 1
                                and then not Folder_Pack_Indices_Read (I)
                              then
                                 for J in 0 .. Folder_Pack_Count (I) - 1 loop
                                    if not Read_Seven_Zip_Number
                                      (Archive_Image, Pos, Header_Last, Value)
                                      or else Value /=
                                        Interfaces.Unsigned_64
                                          (Next_Pack_Index + J - 1)
                                    then
                                       return Empty;
                                    end if;
                                 end loop;
                              end if;

                              Next_Pack_Index :=
                                Next_Pack_Index + Folder_Pack_Count (I);
                           end;
                        end loop;

                        if Next_Pack_Index /= Stream_Count + 1 then
                           return Empty;
                        end if;
                     end;

                     if not Seven_Zip_Expect_Byte
                       (Archive_Image, Pos, Header_Last, 16#0C#)
                     then
                        return Empty;
                     end if;

                     for I in 1 .. Folder_Count loop
                        for Coder_Index in 1 .. Folder_Coder_Count (I) loop
                           if not Read_Seven_Zip_Number
                             (Archive_Image, Pos, Header_Last,
                              R (I).Nodes (Coder_Index).Expected_Size)
                           then
                              return Empty;
                           end if;
                        end loop;

                        Unpack_Sizes (I) :=
                          R (I).Nodes (Folder_Terminal_Coder (I)).Expected_Size;
                     end loop;

                     declare
                        Values : Seven_Zip_Digests.Checks.Vector;
                     begin
                        if not Seven_Zip_Streams.End_Section (Header, Pos, Folder_Count, Values) then
                           return Empty;
                        end if;
                        for I in 1 .. Values.Last_Index loop
                           Unpack_CRCs (I) := Values (I).Value;
                           Unpack_CRC_Defined (I) := Values (I).Defined;
                        end loop;
                     end;

                     if not Seven_Zip_Streams.Read_Substreams
                       (Header, Pos, Folder_Count, Unpack_Sizes, Unpack_CRCs, Unpack_CRC_Defined,
                        Substream_Sizes, Substream_Folders, Substream_CRCs, Substream_CRC_Defined,
                        Substream_Count, Value)
                     then
                        return Empty;
                     end if;

                     declare
                        File_Count : constant Natural := Natural (Value);
                        Target_File : Zlib.Seven_Zip_Properties.Files_Info_Target;
                        File_Stream_Count : Natural := 0;
                     begin
                        if not Zlib.Seven_Zip_Properties.Read_Target_Entry
                          (Archive_Image, Pos, Header_Last, File_Count,
                           Entry_Name, Target_File, File_Stream_Count)
                        then
                           return Empty;
                        end if;

                        if File_Stream_Count /= Substream_Count
                          or else not Seven_Zip_Read_Byte
                            (Archive_Image, Pos, Header_Last, B)
                          or else B /= 0
                          or else Pos /= Header_Last + 1
                        then
                           return Empty;
                        end if;

                        Metadata := Target_File.Metadata;

                        if not Target_File.Has_Stream then
                           if Target_File.Is_Directory then
                              Kind := Seven_Zip_Directory_Entry;
                           else
                              Kind := Seven_Zip_File_Entry;
                           end if;

                           Status := Ok;
                           return Empty;
                        end if;

                        Target_Index := Target_File.Stream_Index;

                        if Target_Index = 0 then
                           return Empty;
                        end if;
                     end;

                     declare
                        Target_Folder_Index : constant Natural :=
                          Substream_Folders (Target_Index);
                        Target_Pack_Index   : Natural := 0;
                        Target_Offset       : File_Pos := 0;
                        Streamable : Boolean := False;
                        AES_Index, Codec_Index : Natural := 0;
                        procedure Plan_Folder (F : Positive) is
                           J : Natural := Folder_Packed_Coder (F);
                        begin
                           Cache.Transforms.Clear;
                           Cache.Transform_Count := 0;
                           if Folder_Pack_Count (F) /= 1 or else J = 0 then
                              return;
                           end if;
                           if R (F).Nodes (J).Method = Seven_Zip_AES_Method then
                              AES_Index := J;
                              J := R (F).Info.Next_Coder (J);
                              if J = 0 then
                                 Streamable := Folder_Coder_Count (F) = 1;
                                 return;
                              end if;
                           end if;
                           Codec_Index := J;
                           if R (F).Nodes (J).Method not in
                             Seven_Zip_Copy | Seven_Zip_Deflate_Method | Seven_Zip_Deflate64_Method |
                             Seven_Zip_LZMA_Method |
                             Seven_Zip_LZMA2_Method | Seven_Zip_BZip2_Method | Seven_Zip_PPMd_Method
                           then
                              return;
                           end if;
                           for Step in 1 .. Folder_Coder_Count (F) - Boolean'Pos (AES_Index /= 0) loop
                              if J = 0 or else R (F).Nodes (J).Expected_Size /= Unpack_Sizes (F) then
                                 return;
                              end if;
                              if Step > 1 then
                                 declare
                                    Method : constant Seven_Zip_Coder_Method := R (F).Nodes (J).Method;
                                    Distance : constant Natural := R (F).Nodes (J).Delta_Distance;
                                 begin
                                    if not Is_Branch_Converter (Method)
                                      and then Method not in Seven_Zip_BCJ_X86_Method | Swap_Method
                                      and then (Method /= Seven_Zip_Delta_Method or else Distance not in 1 .. 256)
                                    then
                                       return;
                                    end if;
                                    Cache.Transform_Count := Step - 1;
                                    Cache.Transforms.Append (Folder_Transform'(Method, Distance));
                                 end;
                              end if;
                              J := R (F).Info.Next_Coder (J);
                           end loop;
                           Streamable := J = 0;
                        end Plan_Folder;

                        procedure Decode_Graph (F, K : Positive; Dest : in out Folder_Cache) is
                           Nodes : FD.Folder_Coder_Array renames R (F).Nodes;
                           Inputs : FD.Input_Map renames R (F).Info.Inputs;
                           subtype Pack_List is Graph_Packs (1 .. Folder_Pack_Count (F));
                           package Storage is new Heap_Objects (Pack_List);
                           Owner : Storage.Holder;
                           Packs : Pack_List renames Owner.Data.all;
                           Base : File_Pos := File_Pos (Payload_First) + Target_Offset;
                        begin
                           Status := Invalid_Header;
                           for I in 1 .. Folder_Pack_Count (F) loop
                              declare
                                 P : constant Positive := K + I - 1;
                              begin
                                 if Pack_Sizes (P) > File_Pos'Last - Base then
                                    return;
                                 end if;
                                 Packs (I) := (Base, Pack_Sizes (P), Pack_CRC_Defined (P),
                                               (if Pack_CRC_Defined (P) then Pack_CRCs (P) else 0));
                                 Base := Base + Packs (I).Size;
                              end;
                           end loop;
                           if Folder_Pack_Count (F) = 1 then
                              Inputs (Folder_Packed_Coder (F)) := -1;
                           end if;
                           for J in Nodes'Range loop
                              if R (F).Info.Next_Coder (J) > 0 then
                                 Inputs (R (F).Info.Next_Coder (J)) := J;
                              end if;
                           end loop;
                           Spool_Graph
                             (Packed_Region'Access, Packs, Inputs, Nodes, Folder_Terminal_Coder (F), Password,
                              Unpack_CRC_Defined (F), (if Unpack_CRC_Defined (F) then Unpack_CRCs (F) else 0),
                              Dest, Status);
                        end Decode_Graph;

                        procedure Decode_Encrypted (F, K : Positive) is
                           A : constant Positive := AES_Index;
                           J : constant Positive := (if Codec_Index = 0 then A else Codec_Index);
                           Base : constant File_Pos := File_Pos (Payload_First) + Target_Offset;
                           Length : constant Interfaces.Unsigned_64 := R (F).Nodes (A).Expected_Size;
                           Salt : constant Byte_Array := Byte_Array (R (F).Nodes (A).AES_Salt);
                           Key : Byte_Array (1 .. 32);
                           Initial : constant Byte_Array := Byte_Array (R (F).Nodes (A).AES_IV);
                           CRC : CryptoLib.Checksums.CRC32_State;
                           Seen : File_Pos := 0;

                           --  CBC can start at any block given the preceding
                           --  ciphertext. Count each packed byte only once.
                           function Decrypt (First, Last : File_Pos) return Byte_Array is
                              Start : constant File_Pos := (First - Base) / 16 * 16;
                              Stop : constant File_Pos := (Last - Base) / 16 * 16 + 15;
                              Skip : constant Natural := (if Start = 0 then 0 else 16);
                              Raw : constant Byte_Array := Fetch_Packed (Base + Start - File_Pos (Skip), Base + Stop);
                           begin
                              if Raw'Length /= Stop - Start + File_Pos (Skip) + 1 then
                                 return [];
                              end if;
                              declare
                                 IV : constant Byte_Array :=
                                   (if Skip = 0 then Initial else Raw (Raw'First .. Raw'First + 15));
                                 Data : constant Byte_Array := Seven_Zip_AES.Decrypt_CBC
                                   (Key, IV, Raw (Raw'First + Skip .. Raw'Last));
                                 Offset : constant Natural := Data'First + Natural (First - Base - Start);
                              begin
                                 if Pack_CRC_Defined (K) then
                                    for I in Seen .. Stop loop
                                       CryptoLib.Checksums.CRC32_Update
                                         (CRC, Stream_Element (Raw (Raw'First + Skip + Natural (I - Start))));
                                    end loop;
                                    Seen := Stop + 1;
                                 end if;
                                 if Data'Length /= Stop - Start + 1 then
                                    return [];
                                 end if;
                                 return Data (Offset .. Offset + Natural (Last - First));
                              end;
                           end Decrypt;
                        begin
                           if Password'Length = 0 then
                              Status := Password_Required;
                              return;
                           elsif Length > Pack_Sizes (K) or else Pack_Sizes (K) mod 16 /= 0
                             or else Pack_Sizes (K) - Length >= 16
                           then
                              Status := Invalid_Header;
                              return;
                           end if;
                           Key := Seven_Zip_AES.Derive_Key
                             (Password, Salt (1 .. R (F).Nodes (A).AES_Salt_Len), R (F).Nodes (A).AES_Cycles);
                           CryptoLib.Checksums.CRC32_Reset (CRC);
                           Spool_Folder
                             (Decrypt'Access, Base, Length, Unpack_Sizes (F),
                              (if Codec_Index = 0 then Seven_Zip_Copy else R (F).Nodes (J).Method),
                              Seven_Zip_LZMA_Props (R (F).Nodes (J).LZMA_Props),
                              Natural'Max (1, R (F).Nodes (J).PPMd_Order),
                              R (F).Nodes (J).PPMd_Memory, False, 0,
                              Unpack_CRC_Defined (F), (if Unpack_CRC_Defined (F) then Unpack_CRCs (F) else 0),
                              Cache.all, Status);
                           if Pack_CRC_Defined (K) and then Seen = Pack_Sizes (K)
                             and then CryptoLib.Checksums.CRC32_Value (CRC) /= Pack_CRCs (K)
                           then
                              Status := Invalid_Checksum;
                           elsif Status not in Ok | Insufficient_Memory | Output_File_Error | Cancelled then
                              Status := Invalid_Password;
                           end if;
                        end Decode_Encrypted;
                     begin
                        if Target_Folder_Index = 0
                          or else Target_Folder_Index > Folder_Count
                        then
                           return Empty;
                        end if;

                        Target_Pack_Index :=
                          Folder_Pack_First (Target_Folder_Index);

                        for I in 1 .. Folder_Pack_First (Target_Folder_Index) - 1 loop
                           if Pack_Sizes (I) >
                             File_Pos'Last - Target_Offset
                           then
                              Status := Unsupported_Method;
                              return Empty;
                           end if;
                           Target_Offset :=
                             Target_Offset + Pack_Sizes (I);
                        end loop;

                        if Cache = null and then Substream_Sizes (Target_Index) > File_Pos (Natural'Last) then
                           Status := Insufficient_Memory;
                           return Empty;
                        end if;
                        if Cache /= null and then Unpack_Sizes (Target_Folder_Index) > Cache.Temporary then
                           Status := Insufficient_Memory;
                           return Empty;
                        end if;
                        if Cache /= null and then Fetch_Packed /= null then
                           Plan_Folder (Target_Folder_Index);
                        end if;
                        if Cache /= null and then Cache.Room /= Interfaces.Unsigned_64'Last then
                           declare
                              subtype U64 is Interfaces.Unsigned_64;
                              F : constant Natural := Target_Folder_Index;
                              Expense : U64 := 0;
                              function History_Cost (J : Positive) return U64 is
                                 P : Byte_Array renames R (F).Nodes (J).LZMA_Props;
                                 Bytes : U64;
                              begin
                                 if R (F).Nodes (J).Method = Seven_Zip_LZMA_Method then
                                    Bytes := U64'Max (4_096, U64 (U32_LE_At (Byte_Array (P), 2)));
                                 else
                                    declare
                                       Prop : constant Natural := Natural (P (1));
                                    begin
                                       Bytes := (if Prop >= 38 then U64 (Natural'Last)
                                                 else U64 (2 + Prop mod 2) * 2 ** (11 + Prop / 2));
                                       --  One complete LZMA2 chunk and alignment tail
                                       --  may follow the retained dictionary.
                                       Bytes := Bytes + 2_097_152 + 15;
                                    end;
                                 end if;
                                 return 2 * U64'Min (Bytes, R (F).Nodes (J).Expected_Size);
                              end History_Cost;
                           begin
                              --  Intermediate coders are spooled sequentially.
                              for J in 1 .. Folder_Coder_Count (F) loop
                                 case R (F).Nodes (J).Method is
                                    when Seven_Zip_LZMA_Method | Seven_Zip_LZMA2_Method =>
                                       Expense := U64'Max (Expense, History_Cost (J));
                                    when Seven_Zip_PPMd_Method =>
                                       Expense := U64'Max (Expense, U64 (R (F).Nodes (J).PPMd_Memory));
                                    when Seven_Zip_BZip2_Method =>
                                       Expense := U64'Max (Expense, 5_242_880);
                                    when others => null;
                                 end case;
                              end loop;
                              if Expense + 2_097_152 > Cache.Room then
                                 Status := Insufficient_Memory;
                                 return Empty;
                              end if;
                           end;
                        end if;
                        if (Cache /= null and then Fetch_Packed /= null)
                          or else Folder_Pack_Count (Target_Folder_Index) > 1
                        then
                           declare
                              Scratch : aliased Folder_Cache (Never_Cancel'Access);
                              Active : constant access Folder_Cache :=
                                (if Cache = null then Scratch'Access else Cache);
                              Image : Heap_Bytes.Holder;
                              Cursor : Natural := 0;
                              F : constant Natural := Target_Folder_Index;
                              K : constant Natural := Target_Pack_Index;
                              Offset : File_Pos := 0;
                              Size : constant File_Pos := Substream_Sizes (Target_Index);
                              Output : Staged_Output.Staged_File;
                              CRC : CryptoLib.Checksums.CRC32_State;
                              Stopped : exception;
                              procedure Consume (B : Byte_Array) is
                              begin
                                 if Active.Cancel.all then
                                    raise Stopped;
                                 end if;
                                 for Item of B loop
                                    CryptoLib.Checksums.CRC32_Update (CRC, Stream_Element (Item));
                                 end loop;
                                 if Cache = null then
                                    Image.Data (Cursor + 1 .. Cursor + B'Length) := B;
                                    Cursor := Cursor + B'Length;
                                 else
                                    Staged_Output.Write (Output, B);
                                 end if;
                              end Consume;
                           begin
                              if Active.Folder /= F then
                                 Staged_Output.Discard (Active.Spool);
                                 Active.Folder := 0;
                                 if not Streamable then
                                    Decode_Graph (F, K, Active.all);
                                 elsif AES_Index /= 0 then
                                    Decode_Encrypted (F, K);
                                 else
                                    Spool_Folder
                                      (Fetch_Packed, File_Pos (Payload_First) + Target_Offset, Pack_Sizes (K),
                                       Unpack_Sizes (F), Methods (F), LZMA_Props (F),
                                       Natural'Max (1, PPMd_Orders (F)), PPMd_Memories (F),
                                       Pack_CRC_Defined (K), (if Pack_CRC_Defined (K) then Pack_CRCs (K) else 0),
                                       Unpack_CRC_Defined (F), (if Unpack_CRC_Defined (F) then Unpack_CRCs (F) else 0),
                                       Active.all, Status);
                                 end if;
                                 if Status /= Ok then
                                    return Empty;
                                 end if;
                                 Active.Folder := F;
                              end if;
                              for I in 1 .. Target_Index - 1 loop
                                 if Substream_Folders (I) = F then
                                    Offset := Offset + Substream_Sizes (I);
                                 end if;
                              end loop;
                              if Offset > Unpack_Sizes (F)
                                or else Size > Unpack_Sizes (F) - Offset
                                or else (Active.Expected /= Interfaces.Unsigned_64'Last
                                         and then Size /= Active.Expected)
                              then
                                 Status := Invalid_Header;
                                 return Empty;
                              end if;
                              CryptoLib.Checksums.CRC32_Reset (CRC);
                              if Cache = null then
                                 Heap_Bytes.Allocate (Image, Natural (Size));
                              else
                                 Staged_Output.Create (Output, US.To_String (Active.Target), True);
                              end if;
                              Staged_Output.Read_Slice (Active.Spool, Offset, Size, Consume'Access);
                              if Substream_CRC_Defined (Target_Index)
                                and then CryptoLib.Checksums.CRC32_Value (CRC) /= Substream_CRCs (Target_Index)
                              then
                                 Status := Invalid_Checksum;
                                 return Empty;
                              end if;
                              if Cache = null then
                                 Status := Ok;
                                 return Image.Data.all;
                              end if;
                              Archive_Metadata.Publish
                                (Output, US.To_String (Active.Target), US.To_String (Active.Relative),
                                 Archive_Metadata.Is_Link (Archive_Metadata.Seven (Metadata)), Size, Status);
                              Active.Published := Status = Ok;
                              return Empty;
                           exception
                              when Stopped =>
                                 Status := Cancelled;
                                 return Empty;
                              when Staged_Output.Output_Failed =>
                                 Status := Output_File_Error;
                                 return Empty;
                           end;
                        end if;

                        declare
                           Target_Size  : constant Natural :=
                             Natural
                               (Pack_Sizes
                                  (Target_Pack_Index));
                           Target_First : constant Natural :=
                             Payload_First + Natural (Target_Offset);
                           Target_Last  : constant Natural :=
                             (if Target_Size = 0
                              then Target_First - 1
                              else Target_First + Target_Size - 1);
                           Payload      : constant Byte_Array :=
                             Packed_Region (File_Pos (Target_First), File_Pos (Target_Last));

                           function Substream_Folder_At
                             (Index : Natural) return Natural is
                             (Substream_Folders (Index));

                           function Substream_Size_At
                             (Index : Natural) return Interfaces.Unsigned_64 is
                             (Substream_Sizes (Index));

                           function Substream_CRC_Defined_At
                             (Index : Natural) return Boolean is
                             (Substream_CRC_Defined (Index));

                           function Substream_CRC_At
                             (Index : Natural) return Interfaces.Unsigned_32 is
                             (Substream_CRCs (Index));

                           function Validate_And_Slice
                             (Plain : Byte_Array) return Byte_Array
                           is
                              Slice_Status : Status_Code := Ok;
                              Result       : constant Byte_Array :=
                                Zlib.Seven_Zip_Folder_Decoding
                                  .Validate_And_Slice_Substream
                                    (Plain, Target_Folder_Index, Target_Index,
                                     Unpack_Sizes (Target_Folder_Index),
                                     Unpack_CRC_Defined (Target_Folder_Index),
                                     Unpack_CRCs (Target_Folder_Index),
                                     Substream_Folder_At'Access,
                                     Substream_Size_At'Access,
                                     Substream_CRC_Defined_At'Access,
                                     Substream_CRC_At'Access,
                                     Slice_Status);
                           begin
                              if Slice_Status /= Ok then
                                 Status := Slice_Status;
                                 return Empty;
                              end if;

                              if Cache /= null then
                                 Staged_Output.Discard (Cache.Spool);
                                 Staged_Output.Create (Cache.Spool, US.To_String (Cache.Target), True);
                                 Staged_Output.Write (Cache.Spool, Plain);
                                 Cache.Folder := Target_Folder_Index;
                              end if;
                              Status := Ok;
                              return Result;
                           end Validate_And_Slice;

                           function Finish_Decoded_Payload
                             (Payload_Plain : Byte_Array;
                              First_Coder   : Natural :=
                                R (Target_Folder_Index).Info.Next_Coder (Folder_Packed_Coder
                                     (Target_Folder_Index));
                              Last_Coder    : Natural :=
                                Folder_Terminal_Coder (Target_Folder_Index))
                              return Byte_Array
                           is
                              pragma Unreferenced (Last_Coder);

                              Coders : FD.Folder_Coder_Array renames R (Target_Folder_Index).Nodes;
                              Links : FD.Coder_Link_Array renames R (Target_Folder_Index).Info.Next_Coder;

                              function Decode_Core_Coder
                                (Input         : Byte_Array;
                                 Method        : Seven_Zip_Coder_Method;
                                 Props_In      : Byte_Array;
                                 Expected_Size : Natural;
                                 Decode_Status : out Status_Code)
                                 return Byte_Array
                              is
                                 Props : Seven_Zip_LZMA_Props := [others => 0];
                              begin
                                 case Method is
                                    when Seven_Zip_Deflate64_Method =>
                                       return Deflate64.Expand (Input, Expected_Size, Decode_Status);

                                    when Seven_Zip_Deflate_Method =>
                                       return Inflate_Raw_Exact
                                         (Input, Decode_Status);

                                    when Seven_Zip_BZip2_Method =>
                                       return BZip2_Decompress
                                         (Input, Expected_Size, Decode_Status);

                                    when Seven_Zip_LZMA_Method =>
                                       if Props_In'Length /= Props'Length then
                                          Decode_Status := Unsupported_Method;
                                          return Empty;
                                       end if;

                                       for Offset in 0 .. Props'Length - 1 loop
                                          Props (Props'First + Offset) :=
                                            Props_In (Props_In'First + Offset);
                                       end loop;

                                       return LZMA_Decode_Raw
                                         (Input, Props, Expected_Size,
                                          Decode_Status);

                                    when Seven_Zip_LZMA2_Method =>
                                       return LZMA2_Decode
                                         (Input, Expected_Size, Decode_Status);

                                    when others =>
                                       Decode_Status := Unsupported_Method;
                                       return Empty;
                                 end case;
                              end Decode_Core_Coder;

                              Chain_Status : Status_Code := Ok;
                           begin
                              declare
                                 Plain : constant Byte_Array :=
                                   Zlib.Seven_Zip_Folder_Decoding
                                     .Decode_Coder_Chain
                                       (Payload_Plain, Password, Coders,
                                        First_Coder, Links,
                                        Decode_Core_Coder'Access,
                                        Chain_Status);
                              begin
                                 if Chain_Status /= Ok then
                                    Status := Chain_Status;
                                    return Empty;
                                 end if;

                                 return Validate_And_Slice (Plain);
                              end;
                           end Finish_Decoded_Payload;
                        begin
                           for Pack_Index in
                             Folder_Pack_First (Target_Folder_Index) ..
                             Folder_Pack_First (Target_Folder_Index)
                               + Folder_Pack_Count (Target_Folder_Index) - 1
                           loop
                              if Pack_CRC_Defined (Pack_Index) then
                                 declare
                                    Pack_Offset : Natural := 0;
                                 begin
                                    for Prior in 1 .. Pack_Index - 1 loop
                                       if Pack_Sizes (Prior) >
                                         Interfaces.Unsigned_64
                                           (Natural'Last - Pack_Offset)
                                       then
                                          Status := Unsupported_Method;
                                          return Empty;
                                       end if;
                                       Pack_Offset :=
                                         Pack_Offset
                                         + Natural (Pack_Sizes (Prior));
                                    end loop;

                                    declare
                                       Pack_Size : constant Natural :=
                                         Natural (Pack_Sizes (Pack_Index));
                                       Pack_First : constant Natural :=
                                         Payload_First + Pack_Offset;
                                       Pack_Last : constant Natural :=
                                         (if Pack_Size = 0
                                          then Pack_First - 1
                                          else Pack_First + Pack_Size - 1);
                                       Pack_Data : constant Byte_Array :=
                                         Packed_Region (File_Pos (Pack_First), File_Pos (Pack_Last));
                                    begin
                                       if Compute_CRC32 (Pack_Data) /=
                                         Pack_CRCs (Pack_Index)
                                       then
                                          Status := Invalid_Checksum;
                                          return Empty;
                                       end if;
                                    end;
                                 end;
                              end if;
                           end loop;

                           case Methods (Target_Folder_Index) is
                              when Seven_Zip_Copy =>
                                 if Folder_Pack_Count (Target_Folder_Index) /= 1
                                   or else Pack_Sizes
                                     (Folder_Pack_First
                                        (Target_Folder_Index)) /=
                                   R (Target_Folder_Index).Nodes (Folder_Packed_Coder
                                        (Target_Folder_Index)).Expected_Size
                                 then
                                    Status := Invalid_Checksum;
                                    return Empty;
                                 end if;

                                 return Finish_Decoded_Payload (Payload);

                              when Seven_Zip_AES_Method =>
                                 --  Encrypted chain: AES is the packed coder.
                                 --  Decrypt the pack, then apply the inner
                                 --  coder(s) via Finish_Decoded_Payload.
                                 declare
                                    C : constant Natural :=
                                      Folder_Packed_Coder (Target_Folder_Index);
                                    Salt_Len : constant Natural :=
                                      R (Target_Folder_Index).Nodes (C).AES_Salt_Len;
                                    IV_Len : constant Natural :=
                                      R (Target_Folder_Index).Nodes (C).AES_IV_Len;
                                    Salt : Byte_Array (1 .. Salt_Len);
                                    IV   : Byte_Array (1 .. 16) := [others => 0];
                                 begin
                                    for J in 1 .. Salt_Len loop
                                       Salt (J) := R (Target_Folder_Index).Nodes (C).AES_Salt (J);
                                    end loop;
                                    for J in 1 .. IV_Len loop
                                       IV (J) := R (Target_Folder_Index).Nodes (C).AES_IV (J);
                                    end loop;
                                    if Password'Length = 0 then
                                       Status := Password_Required;
                                       return Empty;
                                    elsif Payload'Length mod 16 /= 0 then
                                       Status := Unsupported_Method;
                                       return Empty;
                                    end if;
                                    declare
                                       Decrypted : constant Byte_Array :=
                                         Zlib.Seven_Zip_AES.Decrypt_CBC
                                           (Zlib.Seven_Zip_AES.Derive_Key
                                              (Password, Salt,
                                               R (Target_Folder_Index).Nodes (C).AES_Cycles),
                                            IV, Payload);
                                       AES_Out : constant Natural :=
                                         Natural
                                           (R (Target_Folder_Index).Nodes (C).Expected_Size);
                                    begin
                                       if AES_Out > Decrypted'Length then
                                          Status := Invalid_Checksum;
                                          return Empty;
                                       end if;
                                       --  Drop the AES block padding; the inner
                                       --  coder gets exactly the AES output.
                                       declare
                                          Plain : constant Byte_Array :=
                                            Finish_Decoded_Payload
                                              (Decrypted
                                                 (Decrypted'First ..
                                                  Decrypted'First
                                                  + AES_Out - 1));
                                       begin
                                          --  A wrong password decrypts to
                                          --  noise, and the inner coder can
                                          --  only report what it made of the
                                          --  noise -- typically an unsupported
                                          --  method, which is untrue and
                                          --  unactionable. Here it is known
                                          --  that an AES folder was decrypted
                                          --  under a supplied password, so the
                                          --  password is the explanation worth
                                          --  giving. A genuinely damaged
                                          --  archive lands here too; there is
                                          --  no MAC in this format to tell the
                                          --  two apart, and stock 7z hedges
                                          --  the same way.
                                          if Status /= Ok then
                                             Status := Invalid_Password;
                                             return Empty;
                                          end if;
                                          return Plain;
                                       end;
                                    end;
                                 end;

                              when Seven_Zip_Deflate_Method | Seven_Zip_Deflate64_Method =>
                                 declare
                                    Node : constant Positive := Folder_Packed_Coder (Target_Folder_Index);
                                    Inflate_Status : Status_Code := Ok;
                                    Plain : constant Byte_Array :=
                                      (if R (Target_Folder_Index).Nodes (Node).Method = Seven_Zip_Deflate64_Method
                                       then Deflate64.Expand
                                         (Payload, Natural (R (Target_Folder_Index).Nodes (Node).Expected_Size),
                                          Inflate_Status)
                                       else Inflate_Raw_Exact (Payload, Inflate_Status));
                                 begin
                                    if Inflate_Status /= Ok then
                                       Status := Inflate_Status;
                                       return Empty;
                                    end if;

                                    return Finish_Decoded_Payload (Plain);
                                 end;

                              when Seven_Zip_BZip2_Method =>
                                 declare
                                    BZip2_Status : Status_Code := Ok;
                                    Plain        : constant Byte_Array :=
                                      BZip2_Decompress
                                         (Payload,
                                          Natural
                                            (R (Target_Folder_Index).Nodes (Folder_Packed_Coder
                                                  (Target_Folder_Index)).Expected_Size),
                                         BZip2_Status);
                                 begin
                                    if BZip2_Status /= Ok then
                                       Status := BZip2_Status;
                                       return Empty;
                                    end if;

                                    return Finish_Decoded_Payload (Plain);
                                 end;

                              when Seven_Zip_LZMA_Method =>
                                 declare
                                    LZMA_Status : Status_Code := Ok;
                                    Plain       : constant Byte_Array :=
                                     LZMA_Decode_Raw
                                         (Payload,
                                         LZMA_Props (Target_Folder_Index),
                                         Natural
                                           (R (Target_Folder_Index).Nodes (Folder_Packed_Coder
                                                 (Target_Folder_Index)).Expected_Size),
                                         LZMA_Status);
                                 begin
                                    if LZMA_Status /= Ok then
                                       Status := LZMA_Status;
                                       return Empty;
                                    end if;

                                    return Finish_Decoded_Payload (Plain);
                                 end;

                              when Seven_Zip_LZMA2_Method =>
                                 declare
                                    LZMA2_Status : Status_Code := Ok;
                                    Plain        : constant Byte_Array :=
                                     LZMA2_Decode
                                         (Payload,
                                         Natural
                                           (R (Target_Folder_Index).Nodes (Folder_Packed_Coder
                                                 (Target_Folder_Index)).Expected_Size),
                                         LZMA2_Status);
                                 begin
                                    if LZMA2_Status /= Ok then
                                       Status := LZMA2_Status;
                                       return Empty;
                                    end if;

                                    return Finish_Decoded_Payload (Plain);
                                 end;

                              when Swap_Method =>
                                 declare
                                    J : constant Positive := Folder_Packed_Coder (Target_Folder_Index);
                                    Width : constant Positive := Word_Size (R (Target_Folder_Index).Nodes (J).Method);
                                 begin
                                    return Finish_Decoded_Payload (Seven_Zip_Filters.Swapped (Payload, Width));
                                 end;

                              when Seven_Zip_Delta_Method =>
                                 declare
                                    Delta_Status : Status_Code := Ok;
                                    Plain        : constant Byte_Array :=
                                      Zlib.Seven_Zip_Filters
                                        .Delta_Decode_Checked
                                        (Payload,
                                         Delta_Distances
                                           (Target_Folder_Index),
                                         Delta_Status);
                                 begin
                                    if Delta_Status /= Ok then
                                       Status := Delta_Status;
                                       return Empty;
                                    end if;

                                    return Finish_Decoded_Payload (Plain);
                                 end;

                              when Seven_Zip_BCJ_X86_Method =>
                                 if Folder_Reverse_Chain
                                   (Target_Folder_Index)
                                 then
                                    declare
                                       BCJ_Status : Status_Code := Ok;
                                       Plain      : constant Byte_Array :=
                                         Zlib.Seven_Zip_Filters
                                           .X86_BCJ_Decode
                                           (Payload, BCJ_Status);
                                    begin
                                       if BCJ_Status /= Ok then
                                          Status := BCJ_Status;
                                          return Empty;
                                       end if;

                                       return Finish_Decoded_Payload (Plain);
                                    end;
                                 elsif Folder_Coder_Count (Target_Folder_Index) = 2
                                   and then R (Target_Folder_Index).Nodes (2).Method =
                                       Seven_Zip_PPMd_Method
                                 then
                                    declare
                                       Expected_Size : constant Natural :=
                                         Natural
                                           (R (Target_Folder_Index).Nodes (2).Expected_Size);
                                       Local_Status  : Status_Code := Ok;
                                       Plain         : constant Byte_Array :=
                                         Zlib.PPMd7.Decompress
                                           (Payload, Expected_Size,
                                            R (Target_Folder_Index).Nodes (2).PPMd_Order,
                                            R (Target_Folder_Index).Nodes (2).PPMd_Memory,
                                            Local_Status);
                                    begin
                                       if Local_Status = Ok
                                         and then Plain'Length = Expected_Size
                                       then
                                          if not Unpack_CRC_Defined
                                              (Target_Folder_Index)
                                            or else Compute_CRC32 (Plain) =
                                              Unpack_CRCs (Target_Folder_Index)
                                          then
                                             return Finish_Decoded_Payload
                                               (Plain, 1, 1);
                                          end if;
                                          Local_Status := Invalid_Checksum;
                                       end if;

                                       Status := Local_Status;
                                       return Empty;
                                    end;
                                 end if;

                                 Status := Unsupported_Method;
                                 return Empty;

                              when Seven_Zip_PPMd_Method =>
                                 declare
                                    PPMd_Output_Size : constant Natural :=
                                      Natural
                                        (R (Target_Folder_Index).Nodes (Folder_Packed_Coder
                                              (Target_Folder_Index)).Expected_Size);
                                    PPMd_Final_Status : Status_Code := Ok;

                                    function Finish_PPMd_Plain
                                      (Plain         : Byte_Array;
                                       Finish_Status : out Status_Code)
                                       return Byte_Array
                                    is
                                       Result : constant Byte_Array :=
                                         Finish_Decoded_Payload (Plain);
                                    begin
                                       Finish_Status := Status;
                                       return Result;
                                    end Finish_PPMd_Plain;
                                 begin
                                    declare
                                       Result : constant Byte_Array :=
                                         Zlib.Seven_Zip_Folder_Decoding
                                           .Decode_PPMd_With_Fallback
                                             (Payload,
                                              PPMd_Output_Size,
                                              Natural
                                                (Unpack_Sizes
                                                   (Target_Folder_Index)),
                                              PPMd_Orders (Target_Folder_Index),
                                              PPMd_Memories
                                                (Target_Folder_Index),
                                              R (Target_Folder_Index).Info.Next_Coder (Folder_Packed_Coder
                                                   (Target_Folder_Index)) /= 0,
                                              Unpack_CRC_Defined
                                                (Target_Folder_Index),
                                              Unpack_CRCs (Target_Folder_Index),
                                              Substream_CRC_Defined
                                                (Target_Index),
                                              Substream_CRCs (Target_Index),
                                              Substream_Sizes (Target_Index),
                                              Finish_PPMd_Plain'Access,
                                              PPMd_Final_Status);
                                    begin
                                       if PPMd_Final_Status /= Ok then
                                          Status := PPMd_Final_Status;
                                       end if;

                                       return Result;
                                    end;
                                 end;

                                          when others =>
                                             if Is_Branch_Converter
                                               (Methods (Target_Folder_Index))
                                             then
                                                return Finish_Decoded_Payload
                                                  (Zlib.Seven_Zip_Filters
                                                     .Branch_Convert
                                                       (Branch_Arch_Of
                                                          (Methods
                                                             (Target_Folder_Index)),
                                                        Payload,
                                                        Encoding => False));
                                             end if;

                                             Status := Unsupported_Method;
                                             return Empty;
                           end case;
                        end;
                     end;
                  end;
            end;
         end;
      end;
   exception
      when Constraint_Error =>
         Status := Unexpected_End_Of_Input;
         return Empty;
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Extract_Seven_Zip_Entry;

   function Extract_Seven_Zip_Stored
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array
   is
      Kind : Seven_Zip_Entry_Kind := Seven_Zip_File_Entry;
      Metadata : Seven_Zip_Entry_Metadata;
   begin
      return Extract_Seven_Zip_Entry
        (Archive_Image, Entry_Name, "",
         Signature_Region => Archive_Image, Fetch_Packed => null,
            Use_Preset_Info => False,
            Preset_Info     => (others => <>),
         Status => Status, Kind => Kind, Metadata => Metadata);
   end Extract_Seven_Zip_Stored;

   function Extract_Seven_Zip
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array is
      Kind : Seven_Zip_Entry_Kind := Seven_Zip_File_Entry;
      Metadata : Seven_Zip_Entry_Metadata;
   begin
      return Extract_Seven_Zip_Entry
        (Archive_Image, Entry_Name, "",
         Signature_Region => Archive_Image, Fetch_Packed => null,
            Use_Preset_Info => False,
            Preset_Info     => (others => <>),
         Status => Status, Kind => Kind, Metadata => Metadata);
   end Extract_Seven_Zip;

   function Extract_Seven_Zip
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String;
      Status        : out Status_Code) return Byte_Array is
   begin
      declare
         Kind     : Seven_Zip_Entry_Kind := Seven_Zip_File_Entry;
         Metadata : Seven_Zip_Entry_Metadata;
      begin
         return Extract_Seven_Zip_Entry
           (Archive_Image, Entry_Name, Password,
            Signature_Region => Archive_Image, Fetch_Packed => null,
            Use_Preset_Info => False,
            Preset_Info     => (others => <>),
            Status => Status, Kind => Kind, Metadata => Metadata);
      end;
   end Extract_Seven_Zip;

   --  Multi-volume (split) .7z: the archive byte-stream cut into fixed-size
   --  volumes name.001, name.002, ...; concatenating them reproduces the .7z.

   function Read_Seven_Zip_Volumes
     (First_Volume_Path : String;
      Status            : out Status_Code) return Byte_Array
   is
   begin
      return
        Zlib.Seven_Zip_Volumes.Read
          (First_Volume_Path, Read_File'Access, Status);
   end Read_Seven_Zip_Volumes;

   procedure Write_Seven_Zip_Volumes
     (Archive     : Byte_Array;
      Base_Path   : String;
      Volume_Size : Positive;
      Status      : out Status_Code)
   is
   begin
      Zlib.Seven_Zip_Volumes.Write
        (Archive, Base_Path, Volume_Size, Write_File'Access, Status);
   end Write_Seven_Zip_Volumes;

   function Encrypt_Seven_Zip_Header
     (Archive  : Byte_Array;
      Password : String;
      Status   : out Status_Code) return Byte_Array
   is
      function Encode_Header
        (Input      : Byte_Array;
         LZMA_Props : in out Byte) return Byte_Array is
      begin
         return LZMA_Encode_Selected (Input, LZMA_Props);
      end Encode_Header;
   begin
      return
        Zlib.Seven_Zip_Header_Encryption.Encrypt_Header
          (Archive, Password, Encode_Header'Access, Status);
   end Encrypt_Seven_Zip_Header;

   --  Catalogue every member of a 7z archive through the internal native
   --  listing package. Root-only LZMA encoded-header decoding remains a
   --  callback because it depends on root-body codec entry points.
   function List_Seven_Zip_Entries_With_Password
     (Archive_Image : Byte_Array;
      Password      : String;
      Status        : out Status_Code) return Archive_Entry_Array
   is
   begin
      return
        Zlib.Seven_Zip_Listing.List
          (Archive_Image, Password, Decode_Header_Payload'Access, Status);
   end List_Seven_Zip_Entries_With_Password;

   function List_Seven_Zip_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array
   is
   begin
      return List_Seven_Zip_Entries_With_Password (Archive_Image, "", Status);
   end List_Seven_Zip_Entries;

   function Is_Seven_Zip_Image (Image : Byte_Array) return Boolean is
      First, Count : Natural;
   begin
      --  An outer ZIP can itself contain a stored 7z member.
      return Seven_Zip_Container.Has_Archive_Signature (Image)
        or else (not ZIP_Find_Central (Image, First, Count)
                 and then Seven_Zip_Find_Signature (Image, First));
   end Is_Seven_Zip_Image;

   function Extract_Seven_Zip_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Password     : String;
      Handled      : out Boolean;
      Status       : out Status_Code;
      Kind         : out Seven_Zip_Entry_Kind;
      Metadata     : out Seven_Zip_Entry_Metadata;
      Cache : access Folder_Cache := null; Paths : Text_Array := []) return Byte_Array;
   --  Declared ahead of its first caller; defined below.

   procedure Finish_Named_Entry
     (Path : String; Data : Byte_Array; Fields : US.Unbounded_String; Published, Folder : Boolean;
      Status : out Status_Code)
   is
   begin
      Status := Ok;
      if not Published then
         if Native_Files.Is_Link (Path) then
            Status := Output_File_Error;
         elsif Archive_Metadata.Is_Link (Fields) then
            Archive_Metadata.Write_Link (Path, "", Data, Status);
         elsif Folder then
            Native_Files.Create_Extraction_Path (Path);
         else
            Write_Extracted (Path, Data, Status);
         end if;
      end if;
      if Status = Ok then
         Archive_Metadata.Apply (Path, Fields);
      end if;
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when others => Status := Output_File_Error;
   end Finish_Named_Entry;

   procedure Extract_Archive_File_Entry_To_File
     (Archive_Path : String;
      Entry_Name   : String;
      Output_Path  : String;
      Password     : String;
      Status       : out Status_Code)
   is
      Handled : Boolean := False;
      Cache : aliased Folder_Cache (Never_Cancel'Access);
   begin
      Cache.Target := US.To_Unbounded_String (Output_Path);
      --  The streaming reader decrypts through the same bridge, so a password
      --  no longer forces the whole image.
      begin
         Zlib.ZIP_Streaming_Extraction.Extract_Entry_To_File
           (Archive_Path  => Archive_Path,
            Entry_Name    => Entry_Name,
            Output_Path   => Output_Path,
            Password      => Password,
            Handled       => Handled,
            Status        => Status);
         if Handled then
            return;
         end if;
      end;

      declare
         Seven_Handled : Boolean := False;
         Seven_Kind    : Seven_Zip_Entry_Kind := Seven_Zip_File_Entry;
         Seven_Meta    : Seven_Zip_Entry_Metadata;
         Decoded       : constant Byte_Array :=
           Extract_Seven_Zip_File_Entry
             (Archive_Path, Entry_Name, Password, Seven_Handled, Status,
              Seven_Kind, Seven_Meta, Cache'Access);
      begin
         if Seven_Handled then
            if Status = Ok then
               Finish_Named_Entry
                 (Output_Path, Decoded, Archive_Metadata.Seven (Seven_Meta), Cache.Published,
                  Seven_Kind /= Seven_Zip_File_Entry, Status);
            end if;
            return;
         end if;
      end;

      declare
         Read_Status : Status_Code := Ok;
         Image       : constant Byte_Array :=
           Read_File (Archive_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return;
         end if;

         declare
            Is_7z : constant Boolean :=
              Is_Seven_Zip_Image (Image);
            Decoded : constant Byte_Array :=
              (if Is_7z
               then Extract_Seven_Zip (Image, Entry_Name, Password, Status)
               elsif Password'Length > 0
               then Extract_ZIP_External_Entry
                      (Image, Entry_Name, Password, Status)
               else Extract_ZIP (Image, Entry_Name, Status));
         begin
            if Status /= Ok then
               return;
            end if;
            for E of List_Archive_Entries (Image, Password, Status) loop
               if US.To_String (E.Name) = Entry_Name then
                  Finish_Named_Entry (Output_Path, Decoded, E.Metadata, False, E.Is_Directory, Status);
                  return;
               end if;
            end loop;
            if Status = Ok then
               Status := Invalid_Header;
            end if;
         end;
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_Archive_File_Entry_To_File;

   --  Keep the start header in one window even when a stub ends
   --  across a read boundary. Both consumers use the physical index.
   function Seven_Zip_Start
     (Read_Region : not null access function (First, Last : File_Pos) return Byte_Array;
      File_Size : File_Pos) return Natural
   is
      Limit : constant Natural := Natural (File_Pos'Min (File_Size, File_Pos (Natural'Last)));
      First : Natural := 0;
      Found : Natural;
   begin
      while Limit - First >= 32 loop
         declare
            N : constant Natural := Natural'Min (Limit - First, 65_536);
            Chunk : constant Byte_Array := Read_Region (File_Pos (First), File_Pos (First + N - 1));
         begin
            exit when Chunk'Length /= N;
            if First = 0 and then Seven_Zip_Container.Has_Archive_Signature (Chunk) then
               return 0;
            elsif Seven_Zip_Find_Signature (Chunk, Found) then
               return Found;
            end if;
            exit when N = Limit - First;
            First := First + N - 31;
         end;
      end loop;
      return Natural'Last;
   end Seven_Zip_Start;

   --  File offsets are independent of the array bounds of a single read.
   function Read_Seven_Zip_Range
     (Map : access Archive_Parts.Layout; File : in out SIO.File_Type;
      First, Last : File_Pos; Compact : Boolean := False) return Byte_Array
   is
      Start : constant Natural := (if Compact or else Last >= File_Pos (Natural'Last) then 0 else Natural (First));
      Good : Boolean;
   begin
      if Last < First or else Last - First >= File_Pos (Natural'Last) then
         return [];
      end if;
      declare
         Target : constant Heap_Bytes.Holder := Heap_Bytes.Create (Start, Start + Natural (Last - First));
      begin
         Archive_Parts.Read_At (Map, File, First, Target.Data.all, Good);
         if not Good then
            return [];
         end if;
         return Target.Data.all;
      end;
   end Read_Seven_Zip_Range;

   function Extract_Seven_Zip_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Password     : String;
      Handled      : out Boolean;
      Status       : out Status_Code;
      Kind         : out Seven_Zip_Entry_Kind;
      Metadata     : out Seven_Zip_Entry_Metadata;
      Cache : access Folder_Cache := null; Paths : Text_Array := []) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      File  : SIO.File_Type;

      Map : aliased Archive_Parts.Layout;
      function Read_Region (First, Last : File_Pos) return Byte_Array is
        (Read_Seven_Zip_Range (Map'Access, File, First, Last));
   begin
      Handled := False;
      Status := Unsupported_Method;
      Kind := Seven_Zip_File_Entry;
      Metadata := No_Seven_Zip_Entry_Metadata;

      if not Zlib.Native_Files.Exists (Archive_Path) then
         return Empty;
      end if;

      Archive_Parts.Open (Map, File, Archive_Path, Paths);

      declare
         File_Size : constant File_Pos := Map.Total;
      begin
         if File_Size < 33 then
            SIO.Close (File);
            return Empty;
         end if;

         declare
            Signature_At : constant Natural := Seven_Zip_Start (Read_Region'Access, File_Size);
            Prefix : constant Byte_Array :=
              (if Signature_At /= Natural'Last and then File_Pos (Signature_At + 32) < File_Size
               then Read_Region (File_Pos (Signature_At), File_Pos (Signature_At + 32))
               else Empty);
            F      : Natural := 0;
            Info   : Zlib.Seven_Zip_Container.Start_Header_Info;
            Location : File_Pos;
         begin
            if Prefix'Length = 0
              or else not Seven_Zip_Find_Signature (Prefix, F)
              or else Prefix'Last - F + 1 < 33
            then
               SIO.Close (File);
               return Empty;
            end if;

            Status := Seven_Zip_Container.Validate_Start (Prefix);
            if Status /= Ok then
               Handled := True;
               SIO.Close (File);
               return Empty;
            end if;
            Status := Invalid_Header;
            declare
               Base : constant Natural := F + 32;
               NHO : constant File_Pos := Zlib.Seven_Zip_Numbers.U64_At (Prefix, F + 12);
               NHS  : constant Natural :=
                 Natural (Zlib.Seven_Zip_Numbers.U64_At (Prefix, F + 20));
            begin
               if NHS = 0 or else NHO > File_Size - File_Pos (Base)
                 or else File_Pos (NHS) > File_Size - File_Pos (Base) - NHO
               then
                  SIO.Close (File);
                  return Empty;
               end if;

               Location := File_Pos (Base) + NHO;
               Info :=
                 (Payload_First => Base,
                  Header_First  => 0,
                  Header_Last   => NHS - 1,
                  Payload_Count => NHO,
                  Header_Count  => NHS,
                  Header_CRC    =>
                    Interfaces.Unsigned_32 (Prefix (F + 28))
                    or Interfaces.Shift_Left
                         (Interfaces.Unsigned_32 (Prefix (F + 29)), 8)
                    or Interfaces.Shift_Left
                         (Interfaces.Unsigned_32 (Prefix (F + 30)), 16)
                    or Interfaces.Shift_Left
                         (Interfaces.Unsigned_32 (Prefix (F + 31)), 24));
            end;

            declare
               Header : constant Byte_Array :=
                 Read_Seven_Zip_Range
                   (Map'Access, File, Location, Location + File_Pos (Info.Header_Last), Compact => True);
            begin
               Status := Seven_Zip_Container.Validate_Next (Prefix, Header);
               if Status /= Ok then
                  Handled := True;
                  SIO.Close (File);
                  return Empty;
               end if;

               declare
                  Payload : constant Byte_Array :=
                    Extract_Seven_Zip_Entry
                      (Archive_Image    => Header,
                       Entry_Name       => Entry_Name,
                       Password         => Password,
                       Signature_Region => Prefix,
                       Fetch_Packed     => Read_Region'Access,
                       Use_Preset_Info  => True,
                       Preset_Info      => Info,
                       Status           => Status,
                       Kind             => Kind,
                       Metadata         => Metadata, Cache => Cache);
               begin
                  SIO.Close (File);
                  Handled := True;
                  return Payload;
               end;
            end;
         end;
      end;
   exception
      when Storage_Error =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := True;
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := False;
         return Empty;
   end Extract_Seven_Zip_File_Entry;

   function List_Seven_Zip_File_Entries
     (Archive_Path : String;
      Password     : String;
      Handled      : out Boolean;
      Status       : out Status_Code; Paths : Text_Array := []) return Archive_Entry_Array
   is
      No   : constant Archive_Entry_Array (1 .. 0) :=
        [others => (others => <>)];
      File : SIO.File_Type;

      Map : aliased Archive_Parts.Layout;
      function Read_Region (First, Last : File_Pos) return Byte_Array is
        (Read_Seven_Zip_Range (Map'Access, File, First, Last));

   begin
      Handled := False;
      Status := Unsupported_Method;

      if not Zlib.Native_Files.Exists (Archive_Path) then
         return No;
      end if;

      Archive_Parts.Open (Map, File, Archive_Path, Paths);

      declare
         File_Size : constant File_Pos := Map.Total;
      begin
         if File_Size < 32 then
            SIO.Close (File);
            return No;
         end if;

         declare
            F : constant Natural := Seven_Zip_Start (Read_Region'Access, File_Size);
            Base : constant File_Pos := File_Pos (F) + 32;
            Signature : constant Byte_Array :=
              (if F = Natural'Last then [] else Read_Region (File_Pos (F), Base - 1));
         begin
            if Signature'Length /= 32 then
               SIO.Close (File);
               return No;
            end if;

            Status := Seven_Zip_Container.Validate_Start (Signature);
            if Status /= Ok then
               Handled := True;
               SIO.Close (File);
               return No;
            end if;
            declare
               NHO : constant File_Pos := Zlib.Seven_Zip_Numbers.U64_At (Signature, F + 12);
               NHS : constant Natural :=
                 Natural (Zlib.Seven_Zip_Numbers.U64_At (Signature, F + 20));
            begin
               if NHO > File_Size - Base or else File_Pos (NHS) > File_Size - Base - NHO then
                  SIO.Close (File);
                  Handled := True;
                  Status := Invalid_Header;
                  return No;
               end if;

               declare
                  Next_Header : constant Byte_Array :=
                    (if NHS = 0 then [] else Read_Region (Base + NHO, Base + NHO + File_Pos (NHS) - 1));
                  Listed      : constant Archive_Entry_Array :=
                    Zlib.Seven_Zip_Listing.List_From_Parts
                      (Signature                  => Signature,
                       Next_Header                => Next_Header,
                       Password                   => Password,
                       Decode_Header =>
                         Decode_Header_Payload'Access,
                       Fetch_Packed               => Read_Region'Access,
                       Status                     => Status);
               begin
                  SIO.Close (File);
                  Handled := True;
                  return Listed;
               end;
            end;
         end;
      end;
   exception
      when Storage_Error =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := True;
         Status := Insufficient_Memory;
         return No;
      when others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := False;
         return No;
   end List_Seven_Zip_File_Entries;

   function List_Seven_Zip_Volumes
     (Volume_Paths : Text_Array; Password : String; Status : out Status_Code) return Archive_Entry_Array is
      Handled : Boolean;
   begin
      if Volume_Paths'Length = 0 then
         Status := Input_File_Error;
         return [];
      end if;
      return List_Seven_Zip_File_Entries
        (US.To_String (Volume_Paths (Volume_Paths'Last)), Password, Handled, Status, Volume_Paths);
   end List_Seven_Zip_Volumes;

   procedure Extract_Seven_Zip_Volumes_To_File
     (Volume_Paths : Text_Array; Entry_Name, Output_Path, Password : String; Status : out Status_Code) is
      Cache : aliased Folder_Cache (Never_Cancel'Access);
      Handled : Boolean;
      Kind : Seven_Zip_Entry_Kind;
      Meta : Seven_Zip_Entry_Metadata;
   begin
      if Volume_Paths'Length = 0 then
         Status := Input_File_Error;
         return;
      end if;
      Cache.Target := US.To_Unbounded_String (Output_Path);
      declare
         Data : constant Byte_Array := Extract_Seven_Zip_File_Entry
           (US.To_String (Volume_Paths (Volume_Paths'Last)), Entry_Name, Password, Handled, Status,
            Kind, Meta, Cache'Access, Volume_Paths);
      begin
         if not Handled then
            Status := Invalid_Header;
         elsif Status = Ok then
            Finish_Named_Entry
              (Output_Path, Data, Archive_Metadata.Seven (Meta), Cache.Published,
               Kind /= Seven_Zip_File_Entry, Status);
         end if;
      end;
   end Extract_Seven_Zip_Volumes_To_File;

   function Extract_Seven_Zip_Volumes
     (First_Volume_Path : String;
      Entry_Name        : String;
      Password          : String;
      Status            : out Status_Code) return Byte_Array
   is
      Paths : constant Text_Array := Discover_Archive_Volumes (First_Volume_Path, Status, Positive'Last);
      Handled : Boolean;
      Kind : Seven_Zip_Entry_Kind;
      Meta : Seven_Zip_Entry_Metadata;
   begin
      if Status /= Ok or else Paths'Length = 0 then
         return [];
      end if;
      return Extract_Seven_Zip_File_Entry
        (US.To_String (Paths (Paths'Last)), Entry_Name, Password, Handled, Status, Kind, Meta, Paths => Paths);
   end Extract_Seven_Zip_Volumes;

   function List_Archive_File_Entries
     (Archive_Path : String;
      Password     : String;
      Status       : out Status_Code) return Archive_Entry_Array
   is
      None    : constant Archive_Entry_Array (1 .. 0) :=
        [others => (others => <>)];
      Handled : Boolean := False;
   begin
      --  A ZIP's catalogue lives in its central directory, which is not
      --  encrypted whatever its members are, so a password is beside the
      --  point here and must not cost the whole image.
      declare
         Listed : constant Archive_Entry_Array :=
           Zlib.ZIP_Streaming_Extraction.List_Entries
             (Archive_Path, Handled, Status);
      begin
         if Handled then
            return Listed;
         end if;
      end;

      --  A native 7z catalogue is also reachable from a few regions rather
      --  than the whole file.
      declare
         Seven_Handled : Boolean := False;
         Listed        : constant Archive_Entry_Array :=
           List_Seven_Zip_File_Entries
             (Archive_Path, Password, Seven_Handled, Status);
      begin
         if Seven_Handled then
            return Listed;
         end if;
      end;

      declare
         Read_Status : Status_Code := Ok;
         Image       : constant Byte_Array :=
           Read_File (Archive_Path, Read_Status);
      begin
         if Read_Status /= Ok then
            Status := Read_Status;
            return None;
         end if;

         return List_Archive_Entries (Image, Password, Status);
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return None;
      when others =>
         Status := Unsupported_Method;
         return None;
   end List_Archive_File_Entries;

   procedure Count_ZIP_File_Entries
     (Archive_Path : String;
      Count        : out Natural;
      Capped       : out Boolean;
      Status       : out Status_Code)
   is
      use type Zlib.Native_Files.File_Kind;
      File    : Ada.Streams.Stream_IO.File_Type;
      Located : Zlib.ZIP_End_Records.End_Record;
   begin
      Count := 0;
      Capped := False;
      --  Only an ordinary file: opening a pipe or a device would wait for
      --  a writer rather than fail.
      if Zlib.Native_Files.Kind (Archive_Path) /= Zlib.Native_Files.Ordinary_File then
         Status := Input_File_Error;
         return;
      end if;
      Zlib.Native_Files.Open (File, In_File, Archive_Path, Form => "shared=no");
      begin
         Zlib.ZIP_End_Records.Locate
           (File, Interfaces.Unsigned_64 (Size (File)), Located);
      exception
         when others =>
            Close (File);
            raise;
      end;
      Close (File);
      if Located.Found then
         Count := Located.Count;
         Capped := Located.Capped;
         Status := Ok;
      else
         Status := Invalid_Header;
      end if;
   exception
      when others =>
         Count := 0;
         Capped := False;
         Status := Input_File_Error;
   end Count_ZIP_File_Entries;

   --  Extract_Archive_To_Directory with a cancel callback, polled once before
   --  each member.
   procedure Extract_Limited_Image
     (Archive_Image   : Byte_Array;
      Destination_Dir : String;
      Password        : String;
      Limits          : Archive_Limits;
      Cancel          : not null access function return Boolean;
      Status          : out Status_Code)
   is
      Is_7z : constant Boolean :=
        Is_Seven_Zip_Image (Archive_Image);

      function List_Seven_Zip_With_Password
        (Image       : Byte_Array;
         Password_In : String;
         Status      : out Status_Code) return Archive_Entry_Array
      is
         No : constant Archive_Entry_Array (1 .. 0) :=
           [others => (others => <>)];
      begin
         return List_Seven_Zip_Entries_With_Password (Image, Password_In, Status);
      exception
         when Storage_Error =>
            Status := Insufficient_Memory;
            return No;
         when others =>
            Status := Unsupported_Method;
            return No;
      end List_Seven_Zip_With_Password;

      Cache : aliased Folder_Cache (Cancel);
      function Extract_Seven_Zip_With_Password
        (Image : Byte_Array; Entry_Name, Password_In, Target : String; Expected : Interfaces.Unsigned_64;
         Published : out Boolean; Status : out Status_Code) return Byte_Array
      is
         Kind : Seven_Zip_Entry_Kind;
         Meta : Seven_Zip_Entry_Metadata;
         function Fetch (First, Last : File_Pos) return Byte_Array is
           (Image (Natural (First) .. Natural (Last)));
      begin
         Cache.Target := US.To_Unbounded_String (Target);
         Cache.Relative := US.To_Unbounded_String (Entry_Path_Name (Entry_Name));
         Cache.Expected := Expected;
         Cache.Published := False;
         return Data : constant Byte_Array :=
           Extract_Seven_Zip_Entry
             (Image, Entry_Name, Password_In, Image, Fetch'Access, False, (others => <>),
              Status, Kind, Meta, Cache'Access)
         do
            Published := Cache.Published;
         end return;
      end Extract_Seven_Zip_With_Password;

      --  Extract_ZIP has no password of its own, so an encrypted member would
      --  fail however the caller was called. The traditional-encryption entry
      --  point handles both, and falls back to the plain one when there is no
      --  password to apply.
      function Extract_ZIP_With_Password
        (Image      : Byte_Array;
         Entry_Name : String;
         Status     : out Status_Code) return Byte_Array
      is
      begin
         if Password'Length = 0 then
            return Extract_ZIP (Image, Entry_Name, Status);
         end if;

         return Extract_ZIP_External_Entry
           (Image, Entry_Name, Password, Status);
      end Extract_ZIP_With_Password;

      procedure Release_Cache is
      begin
         Staged_Output.Discard (Cache.Spool);
      end Release_Cache;
   begin
      if Destination_Dir'Length = 0 then
         Status := Output_File_Error;
         return;
      end if;

      Cache.Room := Limits.Max_Memory_Bytes;
      Cache.Temporary := Limits.Max_Temporary_Bytes;
      Zlib.Archive_Directory_Extraction.Extract_To_Directory
        (Archive_Image       => Archive_Image,
         Destination_Dir     => Destination_Dir,
         Password            => Password,
         Is_Seven_Zip        => Is_7z,
         Limits              => Limits,
         List_Seven_Zip      => List_Seven_Zip_With_Password'Access,
         List_ZIP            => List_ZIP_Entries'Access,
         Extract_Seven_Zip   => Extract_Seven_Zip_With_Password'Access,
         Extract_ZIP         => Extract_ZIP_With_Password'Access,
         Safe_Entry_Name     => Safe_Entry_Path'Access,
         Write_File          => Write_Extracted'Access,
         Release_Cache       => Release_Cache'Access,
         Cancel              => Cancel,
         Status              => Status);
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_Limited_Image;

   procedure Extract_Image_To_Directory
     (Archive_Image : Byte_Array; Destination_Dir, Password : String;
      Cancel : not null access function return Boolean; Status : out Status_Code) is
   begin
      Extract_Limited_Image (Archive_Image, Destination_Dir, Password, (others => <>), Cancel, Status);
   end Extract_Image_To_Directory;

   procedure Extract_Archive_To_Directory
     (Archive_Image : Byte_Array; Destination_Dir, Password : String;
      Limits : Archive_Limits; Status : out Status_Code)
   is
      First, Count : Natural;
   begin
      if Interfaces.Unsigned_64 (Archive_Image'Length) > Limits.Max_Input_Bytes
        or else Interfaces.Unsigned_64 (Archive_Image'Length) > Limits.Max_Memory_Bytes
        or else (not Is_Seven_Zip_Image (Archive_Image)
                 and then ZIP_Find_Central (Archive_Image, First, Count)
                 and then Count > Limits.Max_Entries)
      then
         Status := Insufficient_Memory;
         return;
      end if;
      Extract_Limited_Image (Archive_Image, Destination_Dir, Password, Limits, Never_Cancel'Access, Status);
   exception
      when Constraint_Error => Status := Invalid_Header;
      when Storage_Error => Status := Insufficient_Memory;
   end Extract_Archive_To_Directory;

   procedure Extract_Archive_To_Directory
     (Archive_Image   : Byte_Array;
      Destination_Dir : String;
      Password        : String;
      Status          : out Status_Code) is
   begin
      Extract_Image_To_Directory
        (Archive_Image, Destination_Dir, Password, Never_Cancel'Access, Status);
   end Extract_Archive_To_Directory;

   procedure Extract_Limited_File
     (Archive_Path, Destination_Dir, Password : String; Limits : Archive_Limits;
      Cancel : not null access function return Boolean; Status : out Status_Code)
   is
      Handled : Boolean := False;
      procedure Extract_Image
        (Image : Byte_Array; Destination, Key : String;
         Stop : not null access function return Boolean; Result : out Status_Code) is
      begin
         if Interfaces.Unsigned_64 (Image'Length) > Limits.Max_Input_Bytes then
            Result := Insufficient_Memory;
            return;
         end if;
         Extract_Limited_Image (Image, Destination, Key, Limits, Stop, Result);
      end Extract_Image;
   begin
      if Destination_Dir'Length = 0 then
         Status := Output_File_Error;
         return;
      end if;

      --  Prefer the seek-based ZIP reader: it streams each member from the
      --  archive file straight to its output file, so a large archive no
      --  longer has to fit in memory. Encrypted members use the image bridge.
      --  The streaming reader decrypts through the same bridge, so a password
      --  no longer forces the whole image.
      begin
         Zlib.ZIP_Streaming_Extraction.Extract_To_Directory
           (Archive_Path    => Archive_Path,
            Destination_Dir => Destination_Dir,
            Safe_Entry_Name => Safe_Entry_Path'Access,
            Password        => Password,
            Cancel          => Cancel,
            Limits          => Limits,
            Handled         => Handled,
            Status          => Status);
         if Handled then
            return;
         end if;
      end;

      --  A native 7z is catalogued from its header and then taken one member
      --  at a time, so the archive is never read whole. Each member still
      --  costs its folder, which is the format's own bound.
      declare
         List_Handled : Boolean := False;
         List_Status  : Status_Code := Ok;
         Entries      : constant Archive_Entry_Array :=
           List_Seven_Zip_File_Entries
             (Archive_Path, Password, List_Handled, List_Status);
         Pending : Archive_Metadata.Directories.Map;
         All_Handled  : Boolean := True;
         Cache : aliased Folder_Cache (Cancel);
      begin
         if List_Status = Insufficient_Memory then
            Status := List_Status;
            return;
         elsif List_Handled and then List_Status = Ok then
            if not Archive_Directory_Extraction.Within_Limits (Entries, Limits) then
               Status := Insufficient_Memory;
               return;
            end if;
            if not Archive_Directory_Extraction.Valid_Paths (Entries, Safe_Entry_Path'Access) then
               Status := Unsupported_Method;
               return;
            end if;
            Cache.Room := Limits.Max_Memory_Bytes;
            Cache.Temporary := Limits.Max_Temporary_Bytes;
            if Cache.Room /= Interfaces.Unsigned_64'Last then
               for E of Entries loop
                  Cache.Room := Cache.Room - 512 - 2 *
                    (Interfaces.Unsigned_64 (US.Length (E.Name)) + Interfaces.Unsigned_64 (US.Length (E.Metadata)));
               end loop;
            end if;
            for E of Entries loop
               if Cancel.all then
                  Status := Cancelled;
                  return;
               end if;

               declare
                  Name : constant String :=
                    Ada.Strings.Unbounded.To_String (E.Name);
                  --  The path it goes to; the member is read by its name.
                  Path : constant String := Entry_Path_Name (Name);
                  Rel : String renames Path
                    (Path'First .. Path'Last - Boolean'Pos (Path'Length > 0 and then Path (Path'Last) = '/'));
               begin
                  declare
                     Target : constant String :=
                       Archive_Directory_Extraction.Joined (Destination_Dir, Rel);
                     Folder : constant Boolean :=
                       E.Is_Directory or else Path (Path'Last) = '/';
                  begin
                     if not Archive_Metadata.Safe_Path (Destination_Dir, Rel)
                       or else (Folder and then Archive_Metadata.Is_Link (E.Metadata))
                     then
                        Status := Unsupported_Method;
                        return;
                     end if;
                     --  A folder that cannot be made is an output failure.
                     begin
                        Zlib.Native_Files.Create_Extraction_Path
                          (if Folder then Target
                           else Zlib.Native_Files.Containing_Directory (Target));
                     exception
                        when Storage_Error =>
                           raise;
                        when others =>
                           Status := Output_File_Error;
                           return;
                     end;

                     if Folder then
                        if US.Length (E.Metadata) > 0 then
                           Pending.Include (Rel, E.Metadata);
                        end if;
                     else
                        Cache.Target := US.To_Unbounded_String (Target);
                        Cache.Relative := US.To_Unbounded_String (Rel);
                        Cache.Published := False;
                        Cache.Expected := E.Uncompressed_Size;
                        declare
                           Entry_Handled : Boolean := False;
                           Entry_Kind    : Seven_Zip_Entry_Kind :=
                             Seven_Zip_File_Entry;
                           Entry_Meta    : Seven_Zip_Entry_Metadata;
                           Payload       : constant Byte_Array :=
                             Extract_Seven_Zip_File_Entry
                               (Archive_Path, Name, Password, Entry_Handled,
                                Status, Entry_Kind, Entry_Meta, Cache'Access);
                           Write_Status  : Status_Code := Ok;
                        begin
                           --  Declining is a property of the archive, not
                           --  of one member, so the whole extraction goes
                           --  back to the image path.
                           if not Entry_Handled then
                              All_Handled := False;
                              exit;
                           end if;

                           if Status /= Ok then
                              return;
                           end if;

                           if not Cache.Published and then Interfaces.Unsigned_64 (Payload'Length) /=
                             E.Uncompressed_Size
                           then
                              Status := Invalid_Header;
                              return;
                           end if;
                           if not Cache.Published then
                              if Archive_Metadata.Is_Link (E.Metadata) then
                                 Archive_Metadata.Write_Link (Target, Rel, Payload, Write_Status);
                              else
                                 Write_Extracted (Target, Payload, Write_Status);
                              end if;
                           end if;
                           if Write_Status /= Ok then
                              Status := Write_Status;
                              return;
                           end if;
                           Archive_Metadata.Apply (Target, E.Metadata);
                        end;
                     end if;
                  end;
               end;
            end loop;

            if All_Handled then
               Staged_Output.Discard (Cache.Spool);
               Archive_Metadata.Finish (Destination_Dir, Pending);
               Status := Ok;
               return;
            end if;
         end if;
      end;

      Zlib.Archive_Directory_Extraction.Extract_File_To_Directory
        (Archive_Path, Destination_Dir, Password, Read_File'Access,
         Extract_Image'Access, Cancel, Status);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_Limited_File;

   procedure Extract_Archive_File_To_Directory
     (Archive_Path, Destination_Dir, Password : String;
      Limits : Archive_Limits; Status : out Status_Code) is
   begin
      Extract_Limited_File (Archive_Path, Destination_Dir, Password, Limits, Never_Cancel'Access, Status);
   end Extract_Archive_File_To_Directory;

   procedure Extract_Archive_File_To_Directory
     (Archive_Path    : String;
      Destination_Dir : String;
      Password        : String;
      Status          : out Status_Code) is
   begin
      Extract_Archive_File_To_Directory
        (Archive_Path, Destination_Dir, Password, Never_Cancel'Access, Status);
   end Extract_Archive_File_To_Directory;

   procedure Extract_Archive_File_To_Directory
     (Archive_Path    : String;
      Destination_Dir : String;
      Password        : String;
      Cancel          : not null access function return Boolean;
      Status          : out Status_Code)
   is
   begin
      Extract_Limited_File (Archive_Path, Destination_Dir, Password, (others => <>), Cancel, Status);
   end Extract_Archive_File_To_Directory;

   procedure Restore_POSIX_Attributes
     (Destination_Dir : String; Entries : Archive_Entry_Array; Status : out Status_Code) is
   begin
      Archive_Unix.Restore (Destination_Dir, Entries, Status);
   end Restore_POSIX_Attributes;

   function List_Archive_Entries
     (Archive_Image : Byte_Array;
      Password      : String;
      Status        : out Status_Code) return Archive_Entry_Array
   is
      Is_7z : constant Boolean :=
        Is_Seven_Zip_Image (Archive_Image);

      function List_Seven_Zip_With_Password
        (Image       : Byte_Array;
         Password_In : String;
         Status      : out Status_Code) return Archive_Entry_Array
      is
         No : constant Archive_Entry_Array (1 .. 0) :=
           [others => (others => <>)];
      begin
         return List_Seven_Zip_Entries_With_Password (Image, Password_In, Status);
      exception
         when others =>
            Status := Unsupported_Method;
            return No;
      end List_Seven_Zip_With_Password;
   begin
      return
        Zlib.Archive_Listing.List_Entries
          (Archive_Image, Password, Is_7z, List_Seven_Zip_With_Password'Access,
           List_ZIP_Entries'Access, Status);
   end List_Archive_Entries;

   function Extract_Seven_Zip_File_Callback
     (Archive      : Byte_Array;
      Entry_Name   : String;
      Status       : out Status_Code;
      Is_Directory : out Boolean;
      Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;

   function Extract_Seven_Zip_Metadata
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Seven_Zip_Entry_Metadata
   is
   begin
      return
        Zlib.Seven_Zip_File_Extraction.Extract_Metadata
          (Archive_Image, Entry_Name, Extract_Seven_Zip_File_Callback'Access,
           Status);
   end Extract_Seven_Zip_Metadata;

   function Extract_Seven_Zip_File_Callback
     (Archive      : Byte_Array;
      Entry_Name   : String;
      Status       : out Status_Code;
      Is_Directory : out Boolean;
      Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array
   is
      Entry_Kind : Seven_Zip_Entry_Kind := Seven_Zip_File_Entry;
      Payload    : constant Byte_Array :=
        Extract_Seven_Zip_Entry
          (Archive, Entry_Name, "",
           Signature_Region => Archive, Fetch_Packed => null,
            Use_Preset_Info => False,
            Preset_Info     => (others => <>),
           Status => Status, Kind => Entry_Kind, Metadata => Metadata);
   begin
      Is_Directory := Entry_Kind = Seven_Zip_Directory_Entry;
      return Payload;
   end Extract_Seven_Zip_File_Callback;

   procedure Extract_Seven_Zip_Stored_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code) is
   begin
      Zlib.Seven_Zip_File_Extraction.Extract_File
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
         Write_Extracted'Access, Extract_Seven_Zip_File_Callback'Access, Status);
   end Extract_Seven_Zip_Stored_File;

   procedure Extract_Seven_Zip_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code) is
   begin
      Zlib.Seven_Zip_File_Extraction.Extract_File
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
         Write_Extracted'Access, Extract_Seven_Zip_File_Callback'Access, Status);
   end Extract_Seven_Zip_File;

   procedure Extract_Seven_Zip_Files_Impl
     (Input_Path   : String;
      Output_Dir   : String;
      Entry_Names  : Text_Array;
      Status       : out Status_Code)
   is
   begin
      Zlib.Seven_Zip_File_Extraction.Extract_Files
        (Input_Path, Output_Dir, Entry_Names, Read_File'Access,
         Write_Extracted'Access, Extract_Seven_Zip_File_Callback'Access, Status);
   end Extract_Seven_Zip_Files_Impl;

   procedure Extract_Seven_Zip_Stored_Files
     (Input_Path   : String;
      Output_Dir   : String;
      Entry_Names  : Text_Array;
      Status       : out Status_Code) is
   begin
      Extract_Seven_Zip_Files_Impl
        (Input_Path, Output_Dir, Entry_Names, Status);
   end Extract_Seven_Zip_Stored_Files;

   procedure Extract_Seven_Zip_Files
     (Input_Path   : String;
      Output_Dir   : String;
      Entry_Names  : Text_Array;
      Status       : out Status_Code) is
   begin
      Extract_Seven_Zip_Files_Impl
        (Input_Path, Output_Dir, Entry_Names, Status);
   end Extract_Seven_Zip_Files;

   function U32_To_Byte
     (Value : Interfaces.Unsigned_32; Shift : Natural) return Byte
     with
       SPARK_Mode => On,
       Pre        => Shift <= 31
   is
   begin
      return Byte (Interfaces.Shift_Right (Value, Shift) and 16#FF#);
   end U32_To_Byte;

   function Deflate_Stored
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array
   is
      Max_Block_Size : constant Natural := Max_Compress_Block_Size;
      Block_Count    : constant Natural :=
        (if Input'Length = 0
         then 1
         else (Input'Length + Max_Block_Size - 1) / Max_Block_Size);

      Output_Length : constant Natural :=
        2 + Block_Count * 5 + Input'Length + 4;

      Out_I  : Natural := 1;
      In_I   : Natural := Input'First;
      Adler  : constant Interfaces.Unsigned_32 := Compute_Adler32 (Input);

      Remaining : Natural := Input'Length;
      This_Len  : Natural;
      Final     : Boolean;
      Len       : Natural;
      NLen      : Natural;
   begin
      return Output : Byte_Array (1 .. Output_Length) do
         Output (Out_I) := 16#78#;
         Out_I := Out_I + 1;

         Output (Out_I) := 16#01#;
         Out_I := Out_I + 1;

         for Block in 1 .. Block_Count loop
            if Remaining > Max_Block_Size then
               This_Len := Max_Block_Size;
            else
               This_Len := Remaining;
            end if;

            Final := Block = Block_Count;

            Output (Out_I) := (if Final then 16#01# else 16#00#);
            Out_I := Out_I + 1;

            Len := This_Len;
            NLen := 16#FFFF# - Len;

            Output (Out_I) := Byte (Len mod 256);
            Out_I := Out_I + 1;

            Output (Out_I) := Byte (Len / 256);
            Out_I := Out_I + 1;

            Output (Out_I) := Byte (NLen mod 256);
            Out_I := Out_I + 1;

            Output (Out_I) := Byte (NLen / 256);
            Out_I := Out_I + 1;

            for J in 1 .. This_Len loop
               Output (Out_I) := Input (In_I);
               Out_I := Out_I + 1;
               In_I := In_I + 1;
            end loop;

            Remaining := Remaining - This_Len;
         end loop;

         Output (Out_I) := U32_To_Byte (Adler, 24);
         Out_I := Out_I + 1;

         Output (Out_I) := U32_To_Byte (Adler, 16);
         Out_I := Out_I + 1;

         Output (Out_I) := U32_To_Byte (Adler, 8);
         Out_I := Out_I + 1;

         Output (Out_I) := U32_To_Byte (Adler, 0);

         Status := Ok;
      end return;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
   end Deflate_Stored;

   function Deflate_Fixed
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      return Zlib.Fixed_Compress.Deflate_Fixed (Input, Status);
   end Deflate_Fixed;

   function Deflate_Dynamic
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      return
        Compress_With_Header
          (Input  => Input,
           Header => Zlib_Header,
           Mode   => Dynamic,
           Status => Status);
   end Deflate_Dynamic;

   function Deflate
     (Input  : Byte_Array;
      Mode   : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array
   is
      function Empty_Result return Byte_Array is
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
      begin
         return Empty;
      end Empty_Result;
   begin
      case Mode is
         when Stored  =>
            return Deflate_Stored (Input, Status);

         when Fixed   =>
            return Deflate_Fixed (Input, Status);

         when Dynamic =>
            return Deflate_Dynamic (Input, Status);

         when Auto    =>
            return
              Compress_With_Header
                (Input  => Input,
                 Header => Zlib_Header,
                 Mode   => Auto,
                 Status => Status);
      end case;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty_Result;
      when others =>
         Status := Unexpected_End_Of_Input;
         return Empty_Result;
   end Deflate;

   function Deflate_Bound (Input_Length : Natural) return Natural
     with SPARK_Mode => On
   is
   begin
      return Saturating_Compression_Bound (Input_Length, Wrapper_Size => 6);
   end Deflate_Bound;

   function Deflate
     (Input : Byte_Array; Level : Compression_Level; Status : out Status_Code)
      return Byte_Array is
   begin
      return
        Compress_With_Header
          (Input  => Input,
           Header => Zlib_Header,
           Mode   => Mode_For_Level (Level),
           Status => Status,
           Level  => Level);
   end Deflate;

   function Deflate_With_Dictionary
     (Input      : Byte_Array;
      Dictionary : Byte_Array;
      Mode       : Compression_Mode := Auto;
      Status     : out Status_Code) return Byte_Array is
   begin
      return
        Compress_With_Header
          (Input          => Input,
           Header         => Zlib_Header,
           Mode           => Mode,
           Status         => Status,
           Dictionary_Set => True,
           Dictionary     => Dictionary);
   end Deflate_With_Dictionary;

   function Deflate_Raw
     (Input  : Byte_Array;
      Mode   : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array is
   begin
      return
        Compress_With_Header
          (Input  => Input,
           Header => Raw_Deflate,
           Mode   => Mode,
          Status => Status);
   end Deflate_Raw;

   function Deflate_Raw_Bound (Input_Length : Natural) return Natural
     with SPARK_Mode => On
   is
   begin
      return Saturating_Compression_Bound (Input_Length, Wrapper_Size => 0);
   end Deflate_Raw_Bound;

   function Deflate_Raw
     (Input : Byte_Array; Level : Compression_Level; Status : out Status_Code)
      return Byte_Array is
   begin
      return
        Compress_With_Header
          (Input  => Input,
           Header => Raw_Deflate,
           Mode   => Mode_For_Level (Level),
           Status => Status,
           Level  => Level);
   end Deflate_Raw;

   function GZip
     (Input  : Byte_Array;
      Mode   : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array is
   begin
      return
        GZip
          (Input    => Input,
           Mode     => Mode,
           Metadata => No_GZip_Metadata,
          Status   => Status);
   end GZip;

   function GZip_Bound (Input_Length : Natural) return Natural
     with SPARK_Mode => On
   is
   begin
      return Saturating_Compression_Bound (Input_Length, Wrapper_Size => 18);
   end GZip_Bound;

   function GZip
     (Input    : Byte_Array;
      Mode     : Compression_Mode;
      Metadata : GZip_Metadata;
      Status   : out Status_Code) return Byte_Array
   is
      function Empty_Result return Byte_Array is
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
      begin
         return Empty;
      end Empty_Result;
   begin
      if not Metadata.Valid then
         Status := Invalid_Header;
         return Empty_Result;
      end if;

      return
        Compress_With_Header
          (Input    => Input,
           Header   => Zlib.GZip,
           Mode     => Mode,
           Status   => Status,
           Metadata => Metadata);

   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty_Result;
      when others =>
         Status := Unexpected_End_Of_Input;
         return Empty_Result;
   end GZip;

   function GZip
     (Input : Byte_Array; Level : Compression_Level; Status : out Status_Code)
      return Byte_Array is
   begin
      return
        Compress_With_Header
          (Input  => Input,
           Header => Zlib.GZip,
           Mode   => Mode_For_Level (Level),
           Status => Status,
           Level  => Level);
   end GZip;

   function GZip
     (Input    : Byte_Array;
      Level    : Compression_Level;
      Metadata : GZip_Metadata;
      Status   : out Status_Code) return Byte_Array is
   begin
      return
        Compress_With_Header
          (Input    => Input,
           Header   => Zlib.GZip,
           Mode     => Mode_For_Level (Level),
           Status   => Status,
           Metadata => Metadata,
           Level    => Level);
   end GZip;

   function Text_Bytes (Text : String) return Byte_Array
     with SPARK_Mode => On
   is
   begin
      if Text'Length = 0 then
         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
      end if;

      declare
         Result : Byte_Array (Text'Range);
      begin
         for I in Text'Range loop
            Result (I) :=
              Byte (Character'Pos (Text (I)));
         end loop;
         return Result;
      end;
   end Text_Bytes;

   function GZip_Members
     (Inputs : Text_Array;
      Mode   : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array
   is
      Output : Byte_Vectors.Vector;

      function Empty_Result return Byte_Array is
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
      begin
         return Empty;
      end Empty_Result;
   begin
      if Inputs'Length = 0 then
         Status := Unsupported_Method;
         return Empty_Result;
      end if;

      for I in Inputs'Range loop
         declare
            Member : constant Byte_Array :=
              GZip (Text_Bytes (US.To_String (Inputs (I))), Mode, Status);
         begin
            if Status /= Ok then
               return Empty_Result;
            end if;
            Append_Bytes (Output, Member);
         end;
      end loop;

      Status := Ok;
      return To_Byte_Array (Output);
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty_Result;
      when others =>
         Status := Unsupported_Method;
         return Empty_Result;
   end GZip_Members;

   Streaming_File_Buffer_Size : constant Ada.Streams.Stream_Element_Offset :=
     65_536;

   --  A file streaming buffer held on the heap and let go when its holder
   --  ends, however its scope ends. Two in a deflater's frame beside its
   --  filter made it 278 KB, past an eighth of a task's default stack.
   type Stream_Buffer_Access is access Ada.Streams.Stream_Element_Array;
   procedure Free is new Ada.Unchecked_Deallocation
     (Ada.Streams.Stream_Element_Array, Stream_Buffer_Access);

   type Stream_Buffer_Room is new Ada.Finalization.Limited_Controlled with record
      Data : Stream_Buffer_Access;
   end record;

   overriding procedure Initialize (Item : in out Stream_Buffer_Room);
   overriding procedure Finalize (Item : in out Stream_Buffer_Room);

   overriding procedure Initialize (Item : in out Stream_Buffer_Room) is
   begin
      Item.Data := new Ada.Streams.Stream_Element_Array (1 .. Streaming_File_Buffer_Size);
   end Initialize;

   overriding procedure Finalize (Item : in out Stream_Buffer_Room) is
   begin
      Free (Item.Data);
   end Finalize;

   procedure Write_Produced
     (File   : in out SIO.File_Type;
      Buffer : Ada.Streams.Stream_Element_Array;
      Last   : Ada.Streams.Stream_Element_Offset)
   is
      Count : constant Natural := Produced (Buffer, Last);
   begin
      if Count > 0 then
         SIO.Write
           (File,
            Buffer
              (Buffer'First
               ..
                 Buffer'First
                 + Ada.Streams.Stream_Element_Offset (Count)
                 - 1));
      end if;
   end Write_Produced;

   procedure Inflate_File_Streaming_Internal
     (Input_Path      : String;
      Output_Path     : String;
      Header          : Header_Type := Zlib_Header;
      Dictionary      : Byte_Array;
      Use_Dictionary  : Boolean;
      Status          : out Status_Code)
   is
      Input_File    : SIO.File_Type;
      Output_File   : Staged_Output.Staged_File;
      Filter        : Filter_Type;
      In_Buffer_Room : Stream_Buffer_Room;
      In_Buffer     : Ada.Streams.Stream_Element_Array renames In_Buffer_Room.Data.all;
      Out_Buffer_Room : Stream_Buffer_Room;
      Out_Buffer    : Ada.Streams.Stream_Element_Array renames Out_Buffer_Room.Data.all;
      Last_Read     : Ada.Streams.Stream_Element_Offset;
      In_Last       : Ada.Streams.Stream_Element_Offset;
      Out_Last      : Ada.Streams.Stream_Element_Offset;
      Operation     : Status_Code := Input_File_Error;
      Finished      : Boolean := False;
      Made_Progress : Boolean;
   begin
      Status := Ok;

      begin
         Zlib.Native_Files.Open (Input_File, SIO.In_File, Input_Path, Form => "shared=no");
      exception
         --  A memory limit is not a data, method or file error.
         when Storage_Error =>
            Status := Insufficient_Memory;
            return;
         when others =>
            Status := Input_File_Error;
            return;
      end;

      begin
         Staged_Output.Create (Output_File, Output_Path);
      exception
         --  A memory limit is not a data, method or file error.
         when Storage_Error =>
            if SIO.Is_Open (Input_File) then
               SIO.Close (Input_File);
            end if;
            Status := Insufficient_Memory;
            return;
         when others =>
            if SIO.Is_Open (Input_File) then
               SIO.Close (Input_File);
            end if;
            Status := Output_File_Error;
            return;
      end;

      Inflate_Init (Filter, Header);

      if Use_Dictionary then
         Inflate_Set_Dictionary (Filter, Dictionary);
      end if;

      while not Finished and then not SIO.End_Of_File (Input_File) loop
         Operation := Input_File_Error;
         SIO.Read (Input_File, In_Buffer, Last_Read);

         if Last_Read >= In_Buffer'First then
            declare
               Next_Input : Ada.Streams.Stream_Element_Offset :=
                 In_Buffer'First;
            begin
               while not Finished and then Next_Input <= Last_Read loop
                  Made_Progress := False;

                  declare
                     Before_Input :
                       constant Ada.Streams.Stream_Element_Offset :=
                         Next_Input;
                  begin
                     Translate
                       (Filter   => Filter,
                        In_Data  => In_Buffer (Next_Input .. Last_Read),
                        In_Last  => In_Last,
                        Out_Data => Out_Buffer,
                        Out_Last => Out_Last,
                        Flush    => No_Flush);

                     Operation := Output_File_Error;
                     Staged_Output.Write (Output_File, Out_Buffer (Out_Buffer'First .. Out_Last));

                     if Produced (Out_Buffer, Out_Last) > 0 then
                        Made_Progress := True;
                     end if;

                     if In_Last >= Before_Input then
                        Next_Input := In_Last + 1;
                        Made_Progress := True;
                     end if;
                  end;

                  Finished := Stream_End (Filter);

                  if Finished
                    and then Header = GZip
                    and then
                      (Next_Input <= Last_Read
                       or else not SIO.End_Of_File (Input_File))
                  then
                     Status := Invalid_Header;
                     Close (Filter, Ignore_Error => True);
                     SIO.Close (Input_File);
                     Staged_Output.Discard (Output_File);
                     return;
                  end if;

                  if not Finished and then not Made_Progress then
                     Filter.Last_Status := Unexpected_End_Of_Input;
                     raise Zlib_Error;
                  end if;
               end loop;
            end;
         end if;
      end loop;

      while not Stream_End (Filter) loop
         Made_Progress := False;
         Flush
           (Filter   => Filter,
            Out_Data => Out_Buffer,
            Out_Last => Out_Last,
            Flush    => Finish);

         Operation := Output_File_Error;
         Staged_Output.Write (Output_File, Out_Buffer (Out_Buffer'First .. Out_Last));

         if Produced (Out_Buffer, Out_Last) > 0 then
            Made_Progress := True;
         end if;

         if not Stream_End (Filter) and then not Made_Progress then
            Filter.Last_Status := Unexpected_End_Of_Input;
            raise Zlib_Error;
         end if;
      end loop;

      Close (Filter, Ignore_Error => True);
      SIO.Close (Input_File);
      Staged_Output.Commit (Output_File);
      Status := Ok;

   exception
      when Zlib_Error =>
         Status := Filter.Last_Status;
         if Status = Ok then
            Status := Unexpected_End_Of_Input;
         end if;
         if Is_Open (Filter) then
            Close (Filter, Ignore_Error => True);
         end if;
         if SIO.Is_Open (Input_File) then
            SIO.Close (Input_File);
         end if;

      when Status_Error =>
         Status := Unexpected_End_Of_Input;
         if Is_Open (Filter) then
            Close (Filter, Ignore_Error => True);
         end if;
         if SIO.Is_Open (Input_File) then
            SIO.Close (Input_File);
         end if;

      --  Operation records which file was being touched, so that a genuine IO
      --  failure names the right side. Resource exhaustion is not an IO
      --  failure: reporting it as Operation blames the input or output file
      --  for what is a memory limit.
      when E : others =>
         Status :=
           (if Ada.Exceptions.Exception_Identity (E) = Storage_Error'Identity
            then Insufficient_Memory
            else Operation);
         if Is_Open (Filter) then
            Close (Filter, Ignore_Error => True);
         end if;
         if SIO.Is_Open (Input_File) then
            SIO.Close (Input_File);
         end if;

   end Inflate_File_Streaming_Internal;

   procedure Inflate_File_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Header      : Header_Type := Zlib_Header;
      Status      : out Status_Code)
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
   begin
      Inflate_File_Streaming_Internal
        (Input_Path     => Input_Path,
         Output_Path    => Output_Path,
         Header         => Header,
         Dictionary     => Empty,
         Use_Dictionary => False,
         Status         => Status);
   exception
      --  See Deflate_File_Streaming: a frame too large to establish raises
      --  before the callee has a handler of its own.
      when Storage_Error =>
         Status := Insufficient_Memory;
   end Inflate_File_Streaming;

   procedure Inflate_File_With_Dictionary_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Dictionary  : Byte_Array;
      Status      : out Status_Code) is
   begin
      Inflate_File_Streaming_Internal
        (Input_Path     => Input_Path,
         Output_Path    => Output_Path,
         Header         => Zlib_Header,
         Dictionary     => Dictionary,
         Use_Dictionary => True,
         Status         => Status);
   end Inflate_File_With_Dictionary_Streaming;

   procedure Deflate_File_Streaming_Internal
     (Input_Path     : String;
      Output_Path    : String;
      Header         : Header_Type := Zlib_Header;
      Mode           : Compression_Mode := Auto;
      Dictionary     : Byte_Array;
      Use_Dictionary : Boolean;
      Status         : out Status_Code;
      Metadata       : GZip_Metadata := No_GZip_Metadata;
      Shared         : access Staged_Output.Staged_File := null)
   is
      Input_File    : SIO.File_Type;
      Local : aliased Staged_Output.Staged_File;
      Target : constant access Staged_Output.Staged_File := (if Shared = null then Local'Access else Shared);
      Output_File : Staged_Output.Staged_File renames Target.all;
      Filter        : Compression_Filter_Type;
      In_Buffer_Room : Stream_Buffer_Room;
      In_Buffer     : Ada.Streams.Stream_Element_Array renames In_Buffer_Room.Data.all;
      Out_Buffer_Room : Stream_Buffer_Room;
      Out_Buffer    : Ada.Streams.Stream_Element_Array renames Out_Buffer_Room.Data.all;
      Last_Read     : Ada.Streams.Stream_Element_Offset;
      In_Last       : Ada.Streams.Stream_Element_Offset;
      Out_Last      : Ada.Streams.Stream_Element_Offset;
      Operation     : Status_Code := Input_File_Error;
      Made_Progress : Boolean;
   begin
      Status := Ok;

      begin
         Zlib.Native_Files.Open (Input_File, SIO.In_File, Input_Path, Form => "shared=no");
      exception
         when Storage_Error => raise;
         when others =>
            Status := Input_File_Error;
            return;
      end;

      begin
         if Shared = null then
            Staged_Output.Create (Output_File, Output_Path);
         end if;
      exception
         when Storage_Error => raise;
         when others =>
            if SIO.Is_Open (Input_File) then
               SIO.Close (Input_File);
            end if;
            Status := Output_File_Error;
            return;
      end;

      Deflate_Init (Filter, Header, Mode, Metadata);

      if Use_Dictionary then
         Deflate_Set_Dictionary (Filter, Dictionary);
      end if;

      while not SIO.End_Of_File (Input_File) loop
         Operation := Input_File_Error;
         SIO.Read (Input_File, In_Buffer, Last_Read);

         if Last_Read >= In_Buffer'First then
            declare
               Next_Input : Ada.Streams.Stream_Element_Offset :=
                 In_Buffer'First;
            begin
               while Next_Input <= Last_Read loop
                  Made_Progress := False;

                  declare
                     Before_Input :
                       constant Ada.Streams.Stream_Element_Offset :=
                         Next_Input;
                  begin
                     Compress
                       (Filter   => Filter,
                        In_Data  => In_Buffer (Next_Input .. Last_Read),
                        In_Last  => In_Last,
                        Out_Data => Out_Buffer,
                        Out_Last => Out_Last,
                        Flush    => No_Flush);

                     Operation := Output_File_Error;
                     Staged_Output.Write (Output_File, Out_Buffer (Out_Buffer'First .. Out_Last));

                     if Produced (Out_Buffer, Out_Last) > 0 then
                        Made_Progress := True;
                     end if;

                     if In_Last >= Before_Input then
                        Next_Input := In_Last + 1;
                        Made_Progress := True;
                     end if;
                  end;

                  if not Made_Progress then
                     raise Status_Error;
                  end if;
               end loop;
            end;
         end if;
      end loop;

      while not Compress_Stream_End (Filter) loop
         Made_Progress := False;

         Compress_Flush
           (Filter   => Filter,
            Out_Data => Out_Buffer,
            Out_Last => Out_Last,
            Flush    => Finish);

         Operation := Output_File_Error;
         Staged_Output.Write (Output_File, Out_Buffer (Out_Buffer'First .. Out_Last));

         if Produced (Out_Buffer, Out_Last) > 0 then
            Made_Progress := True;
         end if;

         if not Compress_Stream_End (Filter) and then not Made_Progress then
            raise Status_Error;
         end if;
      end loop;

      Compress_Close (Filter, Ignore_Error => True);
      SIO.Close (Input_File);
      if Shared = null then
         Staged_Output.Commit (Output_File);
      end if;
      Status := Ok;

   exception
      when Zlib_Error | Status_Error =>
         Status := Unexpected_End_Of_Input;
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         if SIO.Is_Open (Input_File) then
            SIO.Close (Input_File);
         end if;

      --  See Inflate_File_Streaming_Internal: a memory limit is not an IO
      --  failure and must not be reported as one.
      when E : others =>
         Status :=
           (if Ada.Exceptions.Exception_Identity (E) = Storage_Error'Identity
            then Insufficient_Memory
            else Operation);
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         if SIO.Is_Open (Input_File) then
            SIO.Close (Input_File);
         end if;

   end Deflate_File_Streaming_Internal;

   procedure Deflate_File_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Header      : Header_Type := Zlib_Header;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code)
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
   begin
      Deflate_File_Streaming_Internal
        (Input_Path     => Input_Path,
         Output_Path    => Output_Path,
         Header         => Header,
         Mode           => Mode,
         Dictionary     => Empty,
         Use_Dictionary => False,
         Status         => Status);
   exception
      --  The callee's frame carries the streaming buffers and filter. When it
      --  is too large to establish, Storage_Error is raised before that frame
      --  has a handler, so it must be caught here to keep the status contract.
      when Storage_Error =>
         Status := Insufficient_Memory;
   end Deflate_File_Streaming;

   procedure Deflate_File_With_Dictionary_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Dictionary  : Byte_Array;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code) is
   begin
      Deflate_File_Streaming_Internal
        (Input_Path     => Input_Path,
         Output_Path    => Output_Path,
         Header         => Zlib_Header,
         Mode           => Mode,
         Dictionary     => Dictionary,
         Use_Dictionary => True,
         Status         => Status);
   end Deflate_File_With_Dictionary_Streaming;

   procedure GZip_File_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code) is
   begin
      Deflate_File_Streaming
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Header      => GZip,
         Mode        => Mode,
         Status      => Status);
   end GZip_File_Streaming;

   procedure Deflate_Raw_File_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code) is
   begin
      Deflate_File_Streaming
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Header      => Raw_Deflate,
         Mode        => Mode,
         Status      => Status);
   end Deflate_Raw_File_Streaming;

   procedure Deflate_Raw_File_To_Stream_Internal
     (Input_Path      : String;
      Output          : in out Ada.Streams.Stream_IO.File_Type;
      Write_Output    : Boolean;
      Mode            : Compression_Mode;
      Compressed_Size : out Interfaces.Unsigned_64;
      Status          : out Status_Code)
   is
      Input_File    : SIO.File_Type;
      Filter        : Compression_Filter_Type;
      In_Buffer_Room : Stream_Buffer_Room;
      In_Buffer     : Ada.Streams.Stream_Element_Array renames In_Buffer_Room.Data.all;
      Out_Buffer_Room : Stream_Buffer_Room;
      Out_Buffer    : Ada.Streams.Stream_Element_Array renames Out_Buffer_Room.Data.all;
      Last_Read     : Ada.Streams.Stream_Element_Offset;
      In_Last       : Ada.Streams.Stream_Element_Offset;
      Out_Last      : Ada.Streams.Stream_Element_Offset;
      Operation     : Status_Code := Input_File_Error;
      Made_Progress : Boolean;

      procedure Account_Produced is
         Count : constant Natural := Produced (Out_Buffer, Out_Last);
      begin
         if Count > 0 then
            if Write_Output then
               Operation := Output_File_Error;
               Write_Produced (Output, Out_Buffer, Out_Last);
            end if;
            if Compressed_Size > Interfaces.Unsigned_64'Last - Interfaces.Unsigned_64 (Count) then
               raise Constraint_Error;
            end if;
            Compressed_Size := Compressed_Size + Interfaces.Unsigned_64 (Count);
         end if;
      end Account_Produced;
   begin
      Status := Ok;
      Compressed_Size := 0;

      begin
         Zlib.Native_Files.Open (Input_File, SIO.In_File, Input_Path, Form => "shared=no");
      exception
         --  A memory limit is not a data, method or file error.
         when Storage_Error =>
            Status := Insufficient_Memory;
            return;
         when others =>
            Status := Input_File_Error;
            return;
      end;

      Deflate_Init (Filter, Raw_Deflate, Mode);

      while not SIO.End_Of_File (Input_File) loop
         Operation := Input_File_Error;
         SIO.Read (Input_File, In_Buffer, Last_Read);

         if Last_Read >= In_Buffer'First then
            declare
               Next_Input : Ada.Streams.Stream_Element_Offset :=
                 In_Buffer'First;
            begin
               while Next_Input <= Last_Read loop
                  Made_Progress := False;

                  declare
                     Before_Input :
                       constant Ada.Streams.Stream_Element_Offset :=
                         Next_Input;
                  begin
                     Compress
                       (Filter   => Filter,
                        In_Data  => In_Buffer (Next_Input .. Last_Read),
                        In_Last  => In_Last,
                        Out_Data => Out_Buffer,
                        Out_Last => Out_Last,
                        Flush    => No_Flush);

                     Account_Produced;

                     if Produced (Out_Buffer, Out_Last) > 0 then
                        Made_Progress := True;
                     end if;

                     if In_Last >= Before_Input then
                        Next_Input := In_Last + 1;
                        Made_Progress := True;
                     end if;
                  end;

                  if not Made_Progress then
                     raise Status_Error;
                  end if;
               end loop;
            end;
         end if;
      end loop;

      while not Compress_Stream_End (Filter) loop
         Made_Progress := False;

         Compress_Flush
           (Filter   => Filter,
            Out_Data => Out_Buffer,
            Out_Last => Out_Last,
            Flush    => Finish);

         Account_Produced;

         if Produced (Out_Buffer, Out_Last) > 0 then
            Made_Progress := True;
         end if;

         if not Compress_Stream_End (Filter) and then not Made_Progress then
            raise Status_Error;
         end if;
      end loop;

      Compress_Close (Filter, Ignore_Error => True);
      SIO.Close (Input_File);
      Status := Ok;

   exception
      when Zlib_Error | Status_Error =>
         Status := Unexpected_End_Of_Input;
         Compressed_Size := 0;
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         if SIO.Is_Open (Input_File) then
            SIO.Close (Input_File);
         end if;

      --  See Inflate_File_Streaming_Internal: a memory limit is not an IO
      --  failure and must not be reported as one.
      when E : others =>
         Status :=
           (if Ada.Exceptions.Exception_Identity (E) = Storage_Error'Identity
            then Insufficient_Memory
            else Operation);
         Compressed_Size := 0;
         if Is_Open (Filter) then
            Compress_Close (Filter, Ignore_Error => True);
         end if;
         if SIO.Is_Open (Input_File) then
            SIO.Close (Input_File);
         end if;
   end Deflate_Raw_File_To_Stream_Internal;

   procedure Deflate_Raw_File_Size
     (Input_Path      : String;
      Mode            : Compression_Mode := Auto;
      Compressed_Size : out Interfaces.Unsigned_64;
      Status          : out Status_Code)
   is
      Dummy : SIO.File_Type;
   begin
      Deflate_Raw_File_To_Stream_Internal
        (Input_Path      => Input_Path,
         Output          => Dummy,
         Write_Output    => False,
         Mode            => Mode,
         Compressed_Size => Compressed_Size,
         Status          => Status);
   end Deflate_Raw_File_Size;

   procedure Deflate_Raw_File_To_Stream
     (Input_Path      : String;
      Output          : in out Ada.Streams.Stream_IO.File_Type;
      Mode            : Compression_Mode := Auto;
      Compressed_Size : out Interfaces.Unsigned_64;
      Status          : out Status_Code)
   is
   begin
      Deflate_Raw_File_To_Stream_Internal
        (Input_Path      => Input_Path,
         Output          => Output,
         Write_Output    => True,
         Mode            => Mode,
         Compressed_Size => Compressed_Size,
         Status          => Status);
   end Deflate_Raw_File_To_Stream;

   procedure Deflate_Raw_Stored_File_To_Stream
     (Input_Path       : String;
      Output           : in out Ada.Streams.Stream_IO.File_Type;
      Compressed_Size  : out Interfaces.Unsigned_64;
      Status           : out Status_Code)
   is
   begin
      Deflate_Raw_File_To_Stream
        (Input_Path      => Input_Path,
         Output          => Output,
         Mode            => Stored,
         Compressed_Size => Compressed_Size,
         Status          => Status);
   end Deflate_Raw_Stored_File_To_Stream;

   procedure Inflate_Raw_File_Streaming
     (Input_Path : String; Output_Path : String; Status : out Status_Code) is
   begin
      Inflate_File_Streaming
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Header      => Raw_Deflate,
         Status      => Status);
   end Inflate_Raw_File_Streaming;

   procedure Inflate_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code) is
   begin
      --  Header => Default is the same wrapper auto-detection Inflate applies,
      --  so this decodes exactly what the buffered path decoded while keeping
      --  working memory independent of the file size.
      Inflate_File_Streaming
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Header      => Default,
         Status      => Status);
   end Inflate_File;

   procedure Inflate_Raw_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code) is
   begin
      Inflate_Raw_File_Streaming (Input_Path, Output_Path, Status);
   end Inflate_Raw_File;

   procedure Deflate_Stored_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code)
   is
   begin
      Deflate_File_Streaming (Input_Path, Output_Path, Zlib_Header, Stored, Status);
   end Deflate_Stored_File;

   procedure Deflate_Fixed_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code)
   is
   begin
      Deflate_File_Streaming (Input_Path, Output_Path, Zlib_Header, Fixed, Status);
   end Deflate_Fixed_File;

   procedure Deflate_Dynamic_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code)
   is
   begin
      Deflate_File_Streaming (Input_Path, Output_Path, Zlib_Header, Dynamic, Status);
   end Deflate_Dynamic_File;

   procedure Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Level       : Compression_Level;
      Status      : out Status_Code) is
   begin
      Deflate_File_Streaming
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Header      => Zlib_Header,
         Mode        => Mode_For_Level (Level),
         Status      => Status);
   end Deflate_File;

   procedure Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code) is
   begin
      Deflate_File_Streaming
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Header      => Zlib_Header,
         Mode        => Mode,
         Status      => Status);
   end Deflate_File;

   procedure Deflate_Raw_File
     (Input_Path  : String;
      Output_Path : String;
      Level       : Compression_Level;
      Status      : out Status_Code) is
   begin
      Deflate_Raw_File_Streaming
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Mode        => Mode_For_Level (Level),
         Status      => Status);
   end Deflate_Raw_File;

   procedure Deflate_Raw_File
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code) is
   begin
      Deflate_Raw_File_Streaming
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Mode        => Mode,
         Status      => Status);
   end Deflate_Raw_File;

   procedure ZIP_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code)
   is
   begin
      ZIP_Files ([US.To_Unbounded_String (Input_Path)], Output_Path,
                 [US.To_Unbounded_String (Entry_Name)], Mode, False, Status);
   end ZIP_File;

   procedure GZip_File
     (Input_Path  : String;
      Output_Path : String;
      Level       : Compression_Level;
      Status      : out Status_Code) is
   begin
      GZip_File
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Level       => Level,
         Metadata    => No_GZip_Metadata,
         Status      => Status);
   end GZip_File;

   procedure GZip_File
     (Input_Path  : String;
      Output_Path : String;
      Level       : Compression_Level;
      Metadata    : GZip_Metadata;
      Status      : out Status_Code)
   is
   begin
      Deflate_File_Streaming_Internal
        (Input_Path, Output_Path, GZip, Mode_For_Level (Level), [], False, Status, Metadata);
   exception
      when Storage_Error => Status := Insufficient_Memory;
   end GZip_File;

   procedure GZip_File
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code) is
   begin
      GZip_File
        (Input_Path  => Input_Path,
         Output_Path => Output_Path,
         Mode        => Mode,
         Metadata    => No_GZip_Metadata,
         Status      => Status);
   end GZip_File;

   procedure GZip_File
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode;
      Metadata    : GZip_Metadata;
      Status      : out Status_Code)
   is
   begin
      Deflate_File_Streaming_Internal
        (Input_Path, Output_Path, GZip, Mode, [], False, Status, Metadata);
   exception
      when Storage_Error => Status := Insufficient_Memory;
   end GZip_File;

   procedure GZip_File_Members
     (Input_Paths : Text_Array;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code)
   is
      Target : aliased Staged_Output.Staged_File;
   begin
      if Input_Paths'Length = 0 then
         Status := Unsupported_Method;
         return;
      end if;
      Staged_Output.Create (Target, Output_Path);
      for Path of Input_Paths loop
         Deflate_File_Streaming_Internal
           (US.To_String (Path), Output_Path, GZip, Mode, [], False, Status, Shared => Target'Access);
         if Status /= Ok then
            return;
         end if;
      end loop;
      Staged_Output.Commit (Target);
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Output_File_Error;
   end GZip_File_Members;

end Zlib;
