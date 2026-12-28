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
with Zlib.LZMA2_Framing;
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
with Zlib.Seven_Zip_Coders;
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
   use type Zlib.Native_Files.File_Size;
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

   function Compute_XZ_CRC64 (Input : Byte_Array) return Interfaces.Unsigned_64 is
      Poly : constant Interfaces.Unsigned_64 := 16#C96C_5795_D787_0F42#;
      CRC  : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
   begin
      for B of Input loop
         CRC := CRC xor Interfaces.Unsigned_64 (B);
         for Bit in 1 .. 8 loop
            if (CRC and 1) = 1 then
               CRC := Interfaces.Shift_Right (CRC, 1) xor Poly;
            else
               CRC := Interfaces.Shift_Right (CRC, 1);
            end if;
         end loop;
      end loop;
      return CRC xor Interfaces.Unsigned_64'Last;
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

      procedure Ensure_Allocated (Owner : in out Scratch_Owner) is
      begin
         if Owner.Buffer = null then
            Owner.Buffer := new Compression_Scratch;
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
         Block_Data : Byte_Array renames Filter.Scratch.Data.Block (1 .. Filter.Block_Count);
         Fixed : constant Zlib.LZ77_Matcher.Token_Buffer :=
           Zlib.LZ77_Matcher.Collect
             (Block_Data, Zlib.LZ77_Matcher.Chain_Limit_For_Level (1));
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
           Zlib.Block_Chooser.Collect_Dynamic (Filter.Scratch.Data.Block (1 .. Filter.Block_Count), Filter.Level);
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
      Block_Data : Byte_Array renames Filter.Scratch.Data.Block (1 .. Filter.Block_Count);
      Stored_Allowed : constant Boolean :=
        Filter.Bit_Index = 0 and then not Filter.Pending_Bit_Valid;

      Parsed : constant Zlib.LZ77_Matcher.Token_Buffer :=
        Zlib.Block_Chooser.Collect_Dynamic
          (Block_Data (1 .. (if Filter.Level >= 2 then Filter.Block_Count else 0)), Filter.Level);
      Tokens : Zlib.LZ77_Matcher.Token_Array renames
        Parsed.Data (Parsed.Data'First .. Parsed.Data'First + Parsed.Count - 1);

      Choice : constant Zlib.Block_Chooser.Candidate_Score :=
        Zlib.Block_Chooser.Choose
          (Input              => Block_Data,
           Dynamic_Tokens     => Tokens,
           Allow_Dynamic      => Filter.Level >= 2,
           Allow_Stored       => Stored_Allowed,
           Starting_Bit_Index => Filter.Bit_Index);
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
                 (Out_Data, Out_Last, Stream_Element (Filter.Scratch.Data.Block (Filter.Data_Index + 1)));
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
                       (Filter, Natural (Filter.Scratch.Data.Block (Filter.Data_Index + 1)));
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
         Filter.Scratch.Data.Block (Filter.Block_Count + 1) := Byte (In_Data (Next_Input));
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
      Dictionary_ID  : Interfaces.Unsigned_32 := 0) return Byte_Array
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
         Filter.Dictionary_Set := True;
         Filter.Dictionary_ID := Dictionary_ID;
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

   function Read_File_Bounded
     (Path      : String;
      Max_Bytes : Natural;
      Status    : out Status_Code) return Byte_Array
   is
   begin
      if not Zlib.Native_Files.Exists (Path)
        or else Zlib.Native_Files.Size (Path) > Zlib.Native_Files.File_Size (Max_Bytes)
      then
         Status := Input_File_Error;
         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
      end if;

      return Read_File (Path, Status);

   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
      when others =>
         Status := Input_File_Error;
         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
   end Read_File_Bounded;

   type Standalone_Decoder is access function
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array;

   type Bounded_Standalone_Decoder is access function
     (Input            : Byte_Array;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array;

   type Standalone_Encoder is access function
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array;

   procedure Decode_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Decoder         : not null Standalone_Decoder;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code)
   is
      Read_Status : Status_Code := Ok;
      Input       : constant Byte_Array :=
        Read_File_Bounded (Input_Path, Max_Input_Bytes, Read_Status);
      Decode_Status : Status_Code := Ok;
      Continue      : Boolean := True;

      function Run_Decoder return Byte_Array;
      --  The decoder's result, with an exception it lets out mapped to a
      --  status the way every other decode path maps it: running out of
      --  memory is not a data error, and anything else the decoder raises
      --  means the stream did not hold together. Neither is a file error --
      --  the file was read whole before the decoder saw it.

      function Run_Decoder return Byte_Array is
      begin
         return Decoder.all (Input, Decode_Status);
      exception
         when Storage_Error =>
            Decode_Status := Insufficient_Memory;
            declare
               Empty : constant Byte_Array (1 .. 0) := [others => 0];
            begin
               return Empty;
            end;
         when others =>
            Decode_Status := Invalid_Block_Type;
            declare
               Empty : constant Byte_Array (1 .. 0) := [others => 0];
            begin
               return Empty;
            end;
      end Run_Decoder;

   begin
      Decoded_Size := 0;
      Status := Read_Status;

      if Read_Status /= Ok then
         return;
      end if;

      declare
         Decoded : constant Byte_Array := Run_Decoder;
      begin
         Status := Decode_Status;
         if Decode_Status /= Ok then
            return;
         end if;

         if Decoded'Length > 0 then
            Consumer.all (Decoded, Continue);
            Decoded_Size := Interfaces.Unsigned_64 (Decoded'Length);
         end if;
      end;

   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         Decoded_Size := 0;
      when others =>
         Status := Input_File_Error;
         Decoded_Size := 0;
   end Decode_File_To_Consumer;

   procedure Decode_File_To_Consumer
     (Input_Path        : String;
      Max_Input_Bytes   : Natural;
      Max_Output_Bytes  : Natural;
      Decoder           : not null Bounded_Standalone_Decoder;
      Consumer          : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size      : out Interfaces.Unsigned_64;
      Status            : out Status_Code)
   is
      Read_Status : Status_Code := Ok;
      Input       : constant Byte_Array :=
        Read_File_Bounded (Input_Path, Max_Input_Bytes, Read_Status);
      Continue    : Boolean := True;
   begin
      Decoded_Size := 0;
      Status := Read_Status;
      if Read_Status /= Ok then
         return;
      end if;
      declare
         Decoded : constant Byte_Array :=
           Decoder.all (Input, Max_Output_Bytes, Status);
      begin
         if Status = Ok and then Decoded'Length > 0 then
            Consumer.all (Decoded, Continue);
            Decoded_Size := Interfaces.Unsigned_64 (Decoded'Length);
         end if;
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         Decoded_Size := 0;
      when others =>
         Status := Input_File_Error;
         Decoded_Size := 0;
   end Decode_File_To_Consumer;

   function Decode_XZ
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      return XZ (Input, Status);
   end Decode_XZ;

   function Decode_LZ4
     (Input            : Byte_Array;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array is
   begin
      return Zlib.LZ4_Decoder.Decode (Input, Max_Output_Bytes, Status);
   end Decode_LZ4;

   function LZ4
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last) return Byte_Array is
   begin
      return Decode_LZ4 (Input, Max_Output_Bytes, Status);
   end LZ4;

   function Brotli
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last) return Byte_Array is
   begin
      return Zlib.Brotli_Decoder.Decode (Input, Max_Output_Bytes, Status);
   end Brotli;

   function Decode_LZMA_Alone
     (Input            : Byte_Array;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Unknown_Size : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
   begin
      if Input'Length < 13 then
         Status := Unexpected_End_Of_Input;
         return Empty;
      end if;
      declare
         First : constant Natural := Input'First;
         Props : Zlib.LZMA_Properties.LZMA_Properties;
         Plain_Size : Interfaces.Unsigned_64 := 0;
         Store : Zlib.Heap_Bytes.Holder;
      begin
         for I in 0 .. 4 loop
            Props (I + 1) := Input (First + I);
         end loop;
         if not Zlib.LZMA_Properties.Valid_Props (Props (1)) then
            Status := Unsupported_Method;
            return Empty;
         end if;
         for I in reverse 0 .. 7 loop
            Plain_Size := Interfaces.Shift_Left (Plain_Size, 8)
              + Interfaces.Unsigned_64 (Input (First + 5 + I));
         end loop;

         declare
            Prefix : constant Zlib.LZMA_Properties.LZMA_Raw_Header :=
              Zlib.LZMA_Properties.Raw_Stream_Header (Props);
            Stream_First : constant Natural := First + 13;
            Stream_Length : constant Natural :=
              (if Stream_First > Input'Last then 0 else Input'Last - Stream_First + 1);
            Out_Pos : Natural := 1;
         begin
            Zlib.Heap_Bytes.Allocate (Store, Prefix'Length + Stream_Length);
            for Item of Prefix loop
               Store.Data (Out_Pos) := Item;
               Out_Pos := Out_Pos + 1;
            end loop;
            if Stream_Length > 0 then
               for I in Stream_First .. Input'Last loop
                  Store.Data (Out_Pos) := Input (I);
                  Out_Pos := Out_Pos + 1;
               end loop;
            end if;

            if Plain_Size /= Unknown_Size then
               if Plain_Size > Interfaces.Unsigned_64 (Max_Output_Bytes)
                 or else Plain_Size > Interfaces.Unsigned_64 (Natural'Last)
               then
                  Status := Insufficient_Memory;
                  return Empty;
               end if;
               return Zlib.LZMA_Decoder.Decode_Payload
                 (Store.Data.all, Natural (Plain_Size),
                  Require_Full_Stream  => False,
                  Initial_Rep_Distance => 1,
                  Use_Matched_Literals => True,
                  Status               => Status);
            end if;

            declare
               Capacity : Natural := Natural'Min (Max_Output_Bytes, 64 * 1024);
            begin
               if Capacity = 0 then
                  Capacity := 1;
               end if;
               loop
                  declare
                     Result : constant Byte_Array :=
                       Zlib.LZMA_Decoder.Decode_Payload
                         (Store.Data.all, Capacity,
                          Require_Full_Stream  => True,
                          Initial_Rep_Distance => 1,
                          Use_Matched_Literals => True,
                          Status               => Status,
                          Allow_End_Marker     => True);
                  begin
                     if Status = Ok then
                        return Result;
                     elsif Status /= Insufficient_Memory
                       or else Capacity >= Max_Output_Bytes
                     then
                        return Empty;
                     end if;
                  end;
                  Capacity := Natural'Min
                    (Max_Output_Bytes,
                     (if Capacity > Natural'Last / 2 then Natural'Last else Capacity * 2));
               end loop;
            end;
         end;
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Invalid_Block_Type;
         return Empty;
   end Decode_LZMA_Alone;

   function LZMA_Alone
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last) return Byte_Array is
   begin
      return Decode_LZMA_Alone (Input, Max_Output_Bytes, Status);
   end LZMA_Alone;

   procedure BZip2_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code) is
   begin
      Decode_File_To_Consumer
        (Input_Path      => Input_Path,
         Max_Input_Bytes => Max_Input_Bytes,
         Decoder         => Zlib.BZip2_Decoder.Decode'Access,
         Consumer        => Consumer,
         Decoded_Size    => Decoded_Size,
         Status          => Status);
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

   type Zstd_Input is limited record
      File : SIO.File_Type;
      Remaining : Interfaces.Unsigned_64;
   end record;

   procedure Open_Zstd_Input (Input : in out Zstd_Input; Path : String; Limit : Interfaces.Unsigned_64) is
   begin
      Zlib.Native_Files.Open (Input.File, SIO.In_File, Path);
      if Interfaces.Unsigned_64 (SIO.Size (Input.File)) > Limit then
         raise SIO.Data_Error;
      end if;
      Input.Remaining := Limit;
   end Open_Zstd_Input;

   procedure Read_Zstd_Input
     (Input : in out Zstd_Input; Bytes : out Byte_Array; Count : out Natural; Read_Limit : Positive := 32_768)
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
   end Read_Zstd_Input;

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
      Input : Zstd_Input;

      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         --  A complete compressed block can include four checksum bytes.
         Read_Zstd_Input (Input, Bytes, Count, Read_Limit => 131_072 + 4);
      end Read;

      procedure Deliver (Bytes : Byte_Array; Continue : in out Boolean) is
      begin
         Consumer (Bytes, Continue);
         Decoded_Size := Decoded_Size + Interfaces.Unsigned_64 (Bytes'Length);
      end Deliver;
   begin
      Decoded_Size := 0;
      Open_Zstd_Input (Input, Input_Path, Max_Input_Bytes);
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
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code) is
   begin
      Decode_File_To_Consumer
        (Input_Path      => Input_Path,
         Max_Input_Bytes => Max_Input_Bytes,
         Decoder         => Decode_XZ'Access,
         Consumer        => Consumer,
         Decoded_Size    => Decoded_Size,
         Status          => Status);
   end XZ_File_To_Consumer;

   procedure LZ4_File_To_Consumer
     (Input_Path        : String;
      Max_Input_Bytes   : Natural;
      Max_Output_Bytes  : Natural;
      Consumer          : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size      : out Interfaces.Unsigned_64;
      Status            : out Status_Code) is
   begin
      Decode_File_To_Consumer
        (Input_Path       => Input_Path,
         Max_Input_Bytes  => Max_Input_Bytes,
         Max_Output_Bytes => Max_Output_Bytes,
         Decoder          => Decode_LZ4'Access,
         Consumer         => Consumer,
         Decoded_Size     => Decoded_Size,
         Status           => Status);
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
   begin
      Decode_File_To_Consumer
        (Input_Path       => Input_Path,
         Max_Input_Bytes  => Max_Input_Bytes,
         Max_Output_Bytes => Max_Output_Bytes,
         Decoder          => Decode_LZMA_Alone'Access,
         Consumer         => Consumer,
         Decoded_Size     => Decoded_Size,
         Status           => Status);
   end LZMA_Alone_File_To_Consumer;

   function Encode_BZip2
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      return Zlib.BZip2_Encoder.Encode (Input, Status => Status);
   end Encode_BZip2;

   function Encode_XZ_LZMA2
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array is
   begin
      return XZ_LZMA2 (Input, Status);
   end Encode_XZ_LZMA2;

   procedure Write_File
     (Path : String; Data : Byte_Array; Status : out Status_Code);

   procedure Encode_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Encoder         : not null Standalone_Encoder;
      Status          : out Status_Code)
   is
      Read_Status   : Status_Code := Ok;
      Input         : constant Byte_Array :=
        Read_File_Bounded (Input_Path, Max_Input_Bytes, Read_Status);
      Encode_Status : Status_Code := Ok;
   begin
      Status := Read_Status;
      if Read_Status /= Ok then
         return;
      end if;

      declare
         Encoded : constant Byte_Array := Encoder.all (Input, Encode_Status);
         Write_Status : Status_Code := Ok;
      begin
         Status := Encode_Status;
         if Encode_Status /= Ok then
            return;
         end if;

         Write_File (Output_Path, Encoded, Write_Status);
         Status := Write_Status;
      end;

   exception
      when Storage_Error =>
         Status := Output_File_Error;
      when others =>
         Status := Output_File_Error;
   end Encode_File;

   procedure BZip2_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Status_Code) is
   begin
      Encode_File
        (Input_Path      => Input_Path,
         Output_Path     => Output_Path,
         Max_Input_Bytes => Max_Input_Bytes,
         Encoder         => Encode_BZip2'Access,
         Status          => Status);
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
      Input : Zstd_Input;
      Output : Zlib.Staged_Output.Staged_File;

      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Read_Zstd_Input (Input, Bytes, Count);
      end Read;

      procedure Write (Bytes : Byte_Array) is
      begin
         Zlib.Staged_Output.Write (Output, Bytes);
      end Write;
   begin
      Open_Zstd_Input (Input, Input_Path, Max_Input_Bytes);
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
      Status          : out Status_Code) is
   begin
      Encode_File
        (Input_Path      => Input_Path,
         Output_Path     => Output_Path,
         Max_Input_Bytes => Max_Input_Bytes,
         Encoder         => Encode_XZ_LZMA2'Access,
         Status          => Status);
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
      CD_Count : out Natural) return Boolean;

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
      Record_Pos    : out Natural) return ZIP_Entry_Lookup
   is
      CD_First : Natural := 0;
      CD_Count : Natural := 0;
      Pos      : Natural;
   begin
      Record_Pos := Archive_Image'First;
      if Entry_Name'Length = 0 then
         return ZIP_Entry_Absent;
      elsif not ZIP_Find_Central (Archive_Image, CD_First, CD_Count) then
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

   type ZIP_Crypto_State is record
      Key0 : Interfaces.Unsigned_32 := 16#1234_5678#;
      Key1 : Interfaces.Unsigned_32 := 16#2345_6789#;
      Key2 : Interfaces.Unsigned_32 := 16#3456_7890#;
   end record;

   function ZIP_Crypto_CRC32_Update
     (Current : Interfaces.Unsigned_32;
      Value   : Byte) return Interfaces.Unsigned_32
   is
      C : Interfaces.Unsigned_32 := Current xor Interfaces.Unsigned_32 (Value);
   begin
      for Bit in 1 .. 8 loop
         if (C and 1) = 1 then
            C := Interfaces.Shift_Right (C, 1) xor 16#EDB8_8320#;
         else
            C := Interfaces.Shift_Right (C, 1);
         end if;
      end loop;
      return C;
   end ZIP_Crypto_CRC32_Update;

   procedure ZIP_Update_Crypto_Key
     (State : in out ZIP_Crypto_State;
      Plain : Byte)
   is
   begin
      State.Key0 := ZIP_Crypto_CRC32_Update (State.Key0, Plain);
      State.Key1 := (State.Key1 + (State.Key0 and 16#FF#)) * 134_775_813 + 1;
      State.Key2 :=
        ZIP_Crypto_CRC32_Update
          (State.Key2,
           Byte (Interfaces.Shift_Right (State.Key1, 24) and 16#FF#));
   end ZIP_Update_Crypto_Key;

   function ZIP_Initialized_Crypto (Password : String) return ZIP_Crypto_State is
      State : ZIP_Crypto_State;
   begin
      for Ch of Password loop
         ZIP_Update_Crypto_Key (State, Byte (Character'Pos (Ch)));
      end loop;
      return State;
   end ZIP_Initialized_Crypto;

   function ZIP_Crypto_Byte (State : ZIP_Crypto_State) return Byte is
      Temp : constant Interfaces.Unsigned_32 := State.Key2 or 2;
   begin
      return Byte
        (Interfaces.Shift_Right ((Temp * (Temp xor 1)), 8) and 16#FF#);
   end ZIP_Crypto_Byte;

   procedure ZIP_Decrypt_In_Place
     (State : in out ZIP_Crypto_State;
      Bytes : in out Byte_Array)
   is
   begin
      for Index in Bytes'Range loop
         declare
            Plain : constant Byte := Bytes (Index) xor ZIP_Crypto_Byte (State);
         begin
            Bytes (Index) := Plain;
            ZIP_Update_Crypto_Key (State, Plain);
         end;
      end loop;
   end ZIP_Decrypt_In_Place;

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
      Status        : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
      Found_BZip2_Name : Boolean := False;
   begin
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 or else Archive_Image'Length < 46 then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos);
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
                       Archive_Image'First + Natural (Local_Offset);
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

                              if Compute_CRC32 (Plain) /= Crc then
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
      Status        : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
      Found_Zstd_Name : Boolean := False;
   begin
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 or else Archive_Image'Length < 46 then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos);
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
                       Archive_Image'First + Natural (Local_Offset);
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

                              if Compute_CRC32 (Plain) /= Crc then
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
      Status        : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
      Found_PPMd_Name : Boolean := False;
   begin
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 or else Archive_Image'Length < 46 then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos);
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
                       Archive_Image'First + Natural (Local_Offset);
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
                             Zlib.PPMd7.Decompress
                               (Archive_Image
                                  (Payload_First
                                   .. Payload_First + Payload_Len - 1),
                                Plain_Len,
                                Zlib.Seven_Zip_Coders.PPMd_Default_Order,
                                Zlib.Seven_Zip_Coders.PPMd_Default_Memory,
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

                              if Compute_CRC32 (Plain) /= Crc then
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
      Status     : out Status_Code) return Byte_Array
   is
   begin
      return Zlib.LZMA_Decoder.Decode_Payload
        (Payload, Plain_Len, Require_Full_Stream => True,
         Initial_Rep_Distance => 1, Use_Matched_Literals => True,
         Status => Status);
   end Decode_ZIP_LZMA_Payload;

   function Extract_ZIP_Native_LZMA_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
      Found_LZMA_Name : Boolean := False;
   begin
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 or else Archive_Image'Length < 46 then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos);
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
                       Archive_Image'First + Natural (Local_Offset);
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
                                  (Payload, Plain_Len, Status);
                           begin
                              if Status /= Ok then
                                 return Empty;
                              end if;

                              if Compute_CRC32 (Plain) /= Crc then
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
      Lookup : ZIP_Entry_Lookup;
   begin
      Status := Unsupported_Method;

      if Password'Length = 0
        or else Entry_Name'Length = 0
        or else Archive_Image'Length < 46
      then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos);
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
                 and then Method /= 0
                 and then Method /= 8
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
                       Archive_Image'First + Natural (Local_Offset);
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
                           Crypto    : ZIP_Crypto_State :=
                             ZIP_Initialized_Crypto (Password);
                        begin
                           for I in Decrypted'Range loop
                              Decrypted (I) :=
                                Archive_Image (Payload_First + I - 1);
                           end loop;

                           ZIP_Decrypt_In_Place (Crypto, Decrypted);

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
                              ZIP_Put_U16 (Synthetic, 7, 0);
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
                              ZIP_Put_U16 (Synthetic, Central_Offset + 9, 0);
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
      Password      : String;
      Status        : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      Pos   : Natural := Archive_Image'First;
      Lookup : ZIP_Entry_Lookup;
   begin
      Status := Unsupported_Method;

      if Password'Length = 0
        or else Entry_Name'Length = 0
        or else Archive_Image'Length < 46
      then
         return Empty;
      end if;

      Lookup := ZIP_Find_Central_Entry (Archive_Image, Entry_Name, Pos);
      --  A damaged directory is a verdict on the archive, not a reason for
      --  the caller to try its next method.
      if Lookup = ZIP_Entry_Damaged then
         Status := Invalid_Header;
         return Empty;
      end if;

      if Lookup = ZIP_Entry_Found then
         declare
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
                          Archive_Image'First + Natural (Local_Offset);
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
                                    ZIP_Put_U16 (Synthetic, 7, 0);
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
                                      (Synthetic, Central_Offset + 9, 0);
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

   function Extract_ZIP_External_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String;
      Status        : out Status_Code) return Byte_Array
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
            AES_Status : Status_Code := Unsupported_Method;
            AES_Image  : constant Byte_Array :=
              ZIP_AES_Decrypted_External_Image
                (Archive_Image, Entry_Name, Password, AES_Status);
         begin
            if AES_Status = Ok then
               return Extract_ZIP (AES_Image, Entry_Name, Status);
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
                (Archive_Image, Entry_Name, Native_Status);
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
                (Archive_Image, Entry_Name, Native_Status);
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
                (Archive_Image, Entry_Name, Native_Status);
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
                (Archive_Image, Entry_Name, Native_Status);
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
   end Extract_ZIP_External_Entry;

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
      CD_Count : out Natural) return Boolean
   is
      Last : constant Natural := Archive'Last;
   begin
      CD_First := 0;
      CD_Count := 0;
      if Archive'Length < 22 then
         return False;
      end if;
      for P in reverse Archive'First .. Last - 21 loop
         if ZIP_U32_At (Archive, P) = 16#0605_4B50# then
            declare
               Count16 : constant Interfaces.Unsigned_16 :=
                 ZIP_U16_At (Archive, P + 10);
               Off32   : constant Interfaces.Unsigned_32 :=
                 ZIP_U32_At (Archive, P + 16);
            begin
               if (Count16 = 16#FFFF# or else Off32 = 16#FFFF_FFFF#)
                 and then P - 20 >= Archive'First
                 and then ZIP_U32_At (Archive, P - 20) = 16#0706_4B50#
               then
                  declare
                     Z64_Off : constant Interfaces.Unsigned_64 :=
                       ZIP_U64_At (Archive, P - 20 + 8);
                  begin
                     if Z64_Off <= Interfaces.Unsigned_64 (Natural'Last) then
                        declare
                           Z64 : constant Natural :=
                             Archive'First + Natural (Z64_Off);
                        begin
                           if Z64 >= Archive'First
                             and then Z64 + 55 <= Last
                             and then ZIP_U32_At (Archive, Z64) = 16#0606_4B50#
                           then
                              if ZIP_U64_At (Archive, Z64 + 32) <=
                                   Interfaces.Unsigned_64 (Natural'Last)
                                and then ZIP_U64_At (Archive, Z64 + 48) <=
                                  Interfaces.Unsigned_64 (Natural'Last)
                              then
                                 CD_Count :=
                                   Natural (ZIP_U64_At (Archive, Z64 + 32));
                                 CD_First :=
                                   Archive'First +
                                   Natural (ZIP_U64_At (Archive, Z64 + 48));
                                 return CD_First <= Last + 1;
                              end if;
                           end if;
                        end;
                     end if;
                  end;
               end if;
               CD_Count := Natural (Count16);
               CD_First := Archive'First + Natural (Off32);
               return CD_First <= Last + 1;
            end;
         end if;
      end loop;
      return False;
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
      if not ZIP_Find_Central (Archive_Image, CD_First, CD_Count) then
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
                     Metadata          => <>);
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

   function Extract_ZIP
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array
   is
      Empty    : constant Byte_Array (1 .. 0) := [others => 0];
      CD_First : Natural := 0;
      CD_Count : Natural := 0;
      Pos      : Natural := 0;
   begin
      Status := Unsupported_Method;
      if Entry_Name'Length = 0
        or else not ZIP_Find_Central (Archive_Image, CD_First, CD_Count)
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
               if Method /= 0 and then Method /= 8 then
                  --  Non-Deflate methods go through the codec bridge.
                  return Extract_ZIP_External_Entry
                    (Archive_Image, Entry_Name, "", Status);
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
                       Archive_Image'First + Natural (Off);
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
                              elsif Plain'Length /= Unc_Len or else Compute_CRC32 (Plain) /= Crc then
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
   end Extract_ZIP;

   function List_CAB_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array is
   begin
      return Zlib.Cab_Reader.List_Entries (Archive_Image, Status);
   end List_CAB_Entries;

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
     (Archive_Path : String;
      Status       : out Status_Code) return Archive_Entry_Array is
   begin
      return Zlib.Rar_Reader.List_Entries (Archive_Path, Status);
   end List_Rar_File_Entries;

   procedure Extract_Rar_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code) is
   begin
      Zlib.Rar_Reader.Extract_Entry
        (Archive_Path, Entry_Name, Consumer, Status);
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

         declare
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

            Method := 14;
            Crc32 := Compute_CRC32 (Plain);
            Uncompressed_Size := Interfaces.Unsigned_64 (Plain'Length);
            Status := Ok;
            return Payload;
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
              Zlib.PPMd7.Compress
                (Plain,
                 Zlib.Seven_Zip_Coders.PPMd_Default_Order,
                 Zlib.Seven_Zip_Coders.PPMd_Default_Memory);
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
      when others =>
      Status := Unsupported_Method;
      return Empty;
   end Compress_ZIP_External_File;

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
      Output : File_Type;
      Payload : constant Byte_Array :=
        Compress_ZIP_External_File
          (Input_Path, Method_Name, Method, Crc32, Uncompressed_Size, Status);
      Data_Store : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (Stream_Element_Offset (Payload'Length));
      Data : Stream_Element_Array renames Data_Store.Data.all;
   begin
      Compressed_Size := 0;
      if Status /= Ok then
         return;
      end if;

      for Index in Payload'Range loop
         Data (Stream_Element_Offset (Index - Payload'First + 1)) :=
           Stream_Element (Payload (Index));
      end loop;

      Zlib.Native_Files.Create (Output, Out_File, Output_Path, Form => "shared=no");
      if Payload'Length > 0 then
         Write (Output, Data);
      end if;
      Close (Output);
      Compressed_Size := Interfaces.Unsigned_64 (Payload'Length);
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         if Is_Open (Output) then
            Close (Output);
         end if;
         Status := Insufficient_Memory;
         Compressed_Size := 0;
      when others =>
         if Is_Open (Output) then
            Close (Output);
         end if;
         Status := Output_File_Error;
         Compressed_Size := 0;
   end Compress_ZIP_External_File_To_File;

   function Seven_Zip_Output_File_Writable (Output_Path : String) return Boolean;
   function Seven_Zip_Input_Path_Readable (Input_Path : String) return Boolean;

   function Seven_Zip_Entry_Name_Valid (Entry_Name : String) return Boolean
     with SPARK_Mode => On;

   procedure Seven_Zip_PPMd_File
     (Input_Path  : String;
      Output_Path : String;
      Status      : out Status_Code)
   is
   begin
      Zlib.Seven_Zip_File_Writing.Write_PPMd_File_With_Basename
        (Input_Path, Output_Path, Read_File'Access, Write_File'Access,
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
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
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

   function XZ_LZMA2_Encode is new
     Zlib.LZMA2_Encoder (LZMA_Encode_Selected);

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

   function Slice
     (Input : Byte_Array;
      First : Natural;
      Count : Natural) return Byte_Array
   is
   begin
      if Count = 0 then
         declare
            Empty : constant Byte_Array (1 .. 0) := [others => 0];
         begin
            return Empty;
         end;
      end if;

      declare
         Result_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Count);
         Result : Byte_Array renames Result_Store.Data.all;
      begin
         for Offset in 0 .. Count - 1 loop
            Result (Offset + 1) := Input (First + Offset);
         end loop;
         return Result;
      end;
   end Slice;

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
      while Pos <= Last and then Shift <= 63 loop
         declare
            B : constant Byte := Input (Pos);
            Low : constant Interfaces.Unsigned_64 :=
              Interfaces.Unsigned_64 (B and 16#7F#);
         begin
            Result := Result or Interfaces.Shift_Left (Low, Shift);
            Pos := Pos + 1;
            if (B and 16#80#) = 0 then
               Value := Result;
               return True;
            end if;
            Shift := Shift + 7;
         end;
      end loop;
      return False;
   end Read_VLI;

   function XZ
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
   begin
      Status := Invalid_Header;
      if Input'Length < 32
        or else Input (Input'First) /= 16#FD#
        or else Input (Input'First + 1) /= 16#37#
        or else Input (Input'First + 2) /= 16#7A#
        or else Input (Input'First + 3) /= 16#58#
        or else Input (Input'First + 4) /= 16#5A#
        or else Input (Input'First + 5) /= 16#00#
      then
         return Empty;
      end if;

      declare
         Header_Flags : constant Byte_Array := Input (Input'First + 6 .. Input'First + 7);
         Check_Id : constant Byte := Header_Flags (Header_Flags'First + 1) and 16#0F#;
         Header_CRC : constant Interfaces.Unsigned_32 :=
           U32_LE_At (Input, Input'First + 8);
         Footer_First : constant Natural := Input'Last - 11;
         Footer_CRC : constant Interfaces.Unsigned_32 := U32_LE_At (Input, Footer_First);
         Backward_Size_Field : constant Interfaces.Unsigned_32 :=
           U32_LE_At (Input, Footer_First + 4);
         Index_Size : constant Natural :=
           Natural (Backward_Size_Field + 1) * 4;
         Index_First : constant Natural := Footer_First - Index_Size;
      begin
         if Header_Flags (Header_Flags'First) /= 0 then
            return Empty;
         end if;

         if Check_Id not in 0 | 1 | 4 then
            Status := Unsupported_Method;
            return Empty;
         end if;

         if Compute_CRC32 (Header_Flags) /= Header_CRC then
            Status := Invalid_Checksum;
            return Empty;
         end if;

         if Input (Footer_First + 10) /= Byte (Character'Pos ('Y'))
           or else Input (Footer_First + 11) /= Byte (Character'Pos ('Z'))
           or else Input (Footer_First + 8) /= Header_Flags (Header_Flags'First)
           or else Input (Footer_First + 9) /= Header_Flags (Header_Flags'First + 1)
           or else Index_First <= Input'First + 12
           or else Index_First > Footer_First - 4
         then
            return Empty;
         end if;

         if Compute_CRC32 (Input (Footer_First + 4 .. Footer_First + 9)) /= Footer_CRC then
            Status := Invalid_Checksum;
            return Empty;
         end if;

         declare
            Index_Last : constant Natural := Footer_First - 1;
            Index_CRC_Pos : constant Natural := Index_Last - 3;
            Index_Pos : Natural := Index_First;
            Block_Pos : Natural := Input'First + 12;
            Record_Count : Interfaces.Unsigned_64;
            Output : Byte_Vectors.Vector;
            Check_Size : constant Natural :=
              (case Check_Id is
                  when 0 => 0,
                  when 1 => 4,
                  when 4 => 8,
                  when others => 0);
         begin
            if Input (Index_Pos) /= 0
              or else Compute_CRC32 (Input (Index_First .. Index_CRC_Pos - 1)) /=
                U32_LE_At (Input, Index_CRC_Pos)
            then
               Status := Invalid_Checksum;
               return Empty;
            end if;
            Index_Pos := Index_Pos + 1;
            if not Read_VLI (Input, Index_Pos, Index_CRC_Pos - 1, Record_Count)
              or else Record_Count > Interfaces.Unsigned_64 (Natural'Last)
            then
               Status := Invalid_Header;
               return Empty;
            end if;

            for Entry_Index in 1 .. Natural (Record_Count) loop
               declare
                  Unpadded_Size : Interfaces.Unsigned_64;
                  Uncompressed_Size : Interfaces.Unsigned_64;
               begin
                  if not Read_VLI (Input, Index_Pos, Index_CRC_Pos - 1, Unpadded_Size)
                    or else not Read_VLI
                      (Input, Index_Pos, Index_CRC_Pos - 1, Uncompressed_Size)
                  then
                     Status := Invalid_Header;
                     return Empty;
                  elsif Uncompressed_Size > Interfaces.Unsigned_64 (Natural'Last)
                    or else Unpadded_Size > Interfaces.Unsigned_64 (Natural'Last)
                    or else Block_Pos >= Index_First
                  then
                     Status := Unsupported_Method;
                     return Empty;
                  end if;

                  declare
                     Header_Size : constant Natural :=
                       Natural (Input (Block_Pos) + 1) * 4;
                     Header_CRC_Pos : constant Natural := Block_Pos + Header_Size;
                  begin
                     if Header_Size < 8
                       or else Header_CRC_Pos + 3 >= Index_First
                       or else Natural (Unpadded_Size) < Header_Size + 4 + Check_Size
                       or else Compute_CRC32 (Input (Block_Pos .. Header_CRC_Pos - 1)) /=
                         U32_LE_At (Input, Header_CRC_Pos)
                       or else Input (Block_Pos + 1) /= 0
                       or else Input (Block_Pos + 2) /= 16#21#
                       or else Input (Block_Pos + 3) /= 1
                       or else Input (Block_Pos + 4) /=
                         Zlib.LZMA2_Framing.Default_Props
                     then
                        Status := Unsupported_Method;
                        return Empty;
                     end if;

                     for Pos in Block_Pos + 5 .. Header_CRC_Pos - 1 loop
                        if Input (Pos) /= 0 then
                           Status := Invalid_Header;
                           return Empty;
                        end if;
                     end loop;

                     declare
                        Compressed_Size : constant Natural :=
                          Natural (Unpadded_Size) - Header_Size - 4 - Check_Size;
                        Payload_First : constant Natural := Header_CRC_Pos + 4;
                        Check_Pos : constant Natural := Payload_First + Compressed_Size;
                        Padded_Size : constant Natural :=
                          ((Natural (Unpadded_Size) + 3) / 4) * 4;
                        Local_Status : Status_Code := Ok;
                        Plain : constant Byte_Array :=
                          Zlib.LZMA2_Decoder.Decode
                            (Slice (Input, Payload_First, Compressed_Size),
                             Natural (Uncompressed_Size),
                             Local_Status);
                     begin
                        if Check_Pos + Check_Size > Index_First
                          or else Block_Pos + Padded_Size > Index_First
                        then
                           Status := Invalid_Header;
                           return Empty;
                        elsif Local_Status /= Ok then
                           Status := Local_Status;
                           return Empty;
                        elsif Check_Id = 1
                          and then Compute_CRC32 (Plain) /= U32_LE_At (Input, Check_Pos)
                        then
                           Status := Invalid_Checksum;
                           return Empty;
                        elsif Check_Id = 4
                          and then Compute_XZ_CRC64 (Plain) /= U64_LE_At (Input, Check_Pos)
                        then
                           Status := Invalid_Checksum;
                           return Empty;
                        end if;

                        for Pos in Check_Pos + Check_Size .. Block_Pos + Padded_Size - 1 loop
                           if Input (Pos) /= 0 then
                              Status := Invalid_Header;
                              return Empty;
                           end if;
                        end loop;
                        Append_Bytes (Output, Plain);
                        Block_Pos := Block_Pos + Padded_Size;
                     end;
                  end;
               end;
            end loop;

            while Index_Pos < Index_CRC_Pos loop
               if Input (Index_Pos) /= 0 then
                  Status := Invalid_Header;
                  return Empty;
               end if;
               Index_Pos := Index_Pos + 1;
            end loop;

            if Block_Pos /= Index_First then
               Status := Invalid_Header;
               return Empty;
            end if;

            Status := Ok;
            return To_Byte_Array (Output);
         end;
      end;
   exception
      --  See ZIP_Traditional_Decrypted_External_Image: a memory limit is not
      --  an unsupported method.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when Constraint_Error =>
         Status := Unsupported_Method;
         return Empty;
   end XZ;

   function XZ_LZMA2
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array
   is
      Output : Byte_Vectors.Vector;
      Block_Header : Byte_Vectors.Vector;
      Index : Byte_Vectors.Vector;
      LZMA2 : constant Byte_Array := XZ_LZMA2_Encode (Input);
      Check : constant Interfaces.Unsigned_32 := Compute_CRC32 (Input);
      Unpadded_Size : constant Interfaces.Unsigned_64 :=
        Interfaces.Unsigned_64 (8 + 4 + LZMA2'Length + 4);
   begin
      Status := Ok;
      Output.Append (16#FD#);
      Output.Append (16#37#);
      Output.Append (16#7A#);
      Output.Append (16#58#);
      Output.Append (16#5A#);
      Output.Append (16#00#);
      Output.Append (0);
      Output.Append (1);
      Append_U32_LE (Output, Compute_CRC32 ([1 => 0, 2 => 1]));

      Block_Header.Append (1);
      Block_Header.Append (0);
      Block_Header.Append (16#21#);
      Block_Header.Append (1);
      Block_Header.Append (Zlib.LZMA2_Framing.Default_Props);
      Append_Padding_4 (Block_Header);
      Append_Bytes (Output, To_Byte_Array (Block_Header));
      Append_U32_LE (Output, Compute_CRC32 (To_Byte_Array (Block_Header)));
      Append_Bytes (Output, LZMA2);
      Append_U32_LE (Output, Check);
      Append_Padding_4 (Output);

      Index.Append (0);
      Append_VLI (Index, 1);
      Append_VLI (Index, Unpadded_Size);
      Append_VLI (Index, Interfaces.Unsigned_64 (Input'Length));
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
         Footer.Append (1);
         Append_U32_LE (Output, Compute_CRC32 (To_Byte_Array (Footer)));
         Append_Bytes (Output, To_Byte_Array (Footer));
         Output.Append (Byte (Character'Pos ('Y')));
         Output.Append (Byte (Character'Pos ('Z')));
      end;

      return To_Byte_Array (Output);
   exception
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

   function ZIP
     (Input      : Byte_Array;
      Entry_Name : String;
      Mode       : Compression_Mode := Auto;
      Status     : out Status_Code) return Byte_Array
   is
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
         Store_Raw : constant Boolean := Mode = Stored;
         Payload : constant Byte_Array :=
           (if Store_Raw then Empty else Deflate_Raw (Input, Mode, Payload_Status));
         Payload_Size : constant Natural := (if Store_Raw then Input'Length else Payload'Length);
      begin
         if Payload_Status /= Ok then
            Status := Payload_Status;
            return Empty;
         end if;

         declare
            Method         : constant Interfaces.Unsigned_16 :=
              (if Mode = Stored then 0 else 8);
            Name_Length    : constant Interfaces.Unsigned_16 :=
              Interfaces.Unsigned_16 (Entry_Name'Length);
            CRC            : constant Interfaces.Unsigned_32 := Compute_CRC32 (Input);
            Compressed     : constant Interfaces.Unsigned_32 :=
              Interfaces.Unsigned_32 (Payload_Size);
            Uncompressed   : constant Interfaces.Unsigned_32 :=
              Interfaces.Unsigned_32 (Input'Length);
            Local_Offset   : constant Interfaces.Unsigned_32 := 0;
            Output         : Byte_Vectors.Vector;
            Central_Offset : Interfaces.Unsigned_32;
            Central_Size   : Interfaces.Unsigned_32;
         begin
            Append_U32_LE (Output, 16#0403_4B50#);
            Append_U16_LE (Output, 20);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, Method);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U32_LE (Output, CRC);
            Append_U32_LE (Output, Compressed);
            Append_U32_LE (Output, Uncompressed);
            Append_U16_LE (Output, Name_Length);
            Append_U16_LE (Output, 0);
            Append_ASCII (Output, Entry_Name);
            if Store_Raw then
               Append_Bytes (Output, Input);
            else
               Append_Bytes (Output, Payload);
            end if;

            Central_Offset := Interfaces.Unsigned_32 (Output.Length);

            Append_U32_LE (Output, 16#0201_4B50#);
            Append_U16_LE (Output, 20);
            Append_U16_LE (Output, 20);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, Method);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U32_LE (Output, CRC);
            Append_U32_LE (Output, Compressed);
            Append_U32_LE (Output, Uncompressed);
            Append_U16_LE (Output, Name_Length);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U16_LE (Output, 0);
            Append_U32_LE (Output, 0);
            Append_U32_LE (Output, Local_Offset);
            Append_ASCII (Output, Entry_Name);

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
   end ZIP;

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

   type ZIP_Entry_Info is record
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
      Status          : out Status_Code)
   is
      File_Count   : constant Natural := Input_Paths'Length;
      Count        : constant Natural := File_Count + Directory_Names'Length;
      Output       : Byte_Vectors.Vector;
      Read_Status  : Status_Code := Ok;
      Write_Status : Status_Code := Ok;
      Use_ZIP64    : constant Boolean := Force_ZIP64;
      No_Bytes     : constant Byte_Array (1 .. 0) := [others => 0];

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

      --  General-purpose flags: a directory's name is marked UTF-8 (bit 11).
      function Member_Flags (Offset : Natural) return Interfaces.Unsigned_16 is
        (if Offset < File_Count then 0 else 16#0800#);
   begin
      Status := Unsupported_Method;

      if Count = 0
        or else Entry_Names'Length /= File_Count
        or else (not Use_ZIP64 and then Count > Natural (Interfaces.Unsigned_16'Last))
      then
         return;
      end if;

      for Offset in 0 .. Count - 1 loop
         declare
            Entry_Name : constant String := Plain_Name (Offset);
         begin
            if not Safe_ZIP_Entry_Name (Entry_Name)
              or else Member_Name (Offset)'Length > Natural (Interfaces.Unsigned_16'Last)
            then
               return;
            end if;

            if Offset > 0 then
               for Previous_Offset in 0 .. Offset - 1 loop
                  if Entry_Name = Plain_Name (Previous_Offset) then
                     return;
                  end if;
               end loop;
            end if;
         end;
      end loop;

      declare
         subtype Info_Table is ZIP_Entry_Info_Array (1 .. Count);
         package Info_Storage is new Heap_Objects (Info_Table);
         Store : Info_Storage.Holder;
         Infos : Info_Table renames Store.Data.all;
      begin
         for Offset in 0 .. Count - 1 loop
            declare
               Index        : constant Positive := Offset + 1;
               Entry_Name   : constant String := Member_Name (Offset);
               Name_Length  : constant Interfaces.Unsigned_16 :=
                 Interfaces.Unsigned_16 (Entry_Name'Length);
               Extra_Length : constant Interfaces.Unsigned_16 :=
                 (if Use_ZIP64 then 20 else 0);
               Input_Data   : constant Byte_Array :=
                 (if Offset < File_Count
                  then Read_File (US.To_String (Input_Paths (Input_Paths'First + Offset)), Read_Status)
                  else No_Bytes);
            begin
               if Read_Status /= Ok then
                  Status := Read_Status;
                  return;
               end if;

               declare
                  Payload_Status : Status_Code := Ok;
                  Store_Raw : constant Boolean := Mode = Stored or else Offset >= File_Count;
                  Payload : constant Byte_Array :=
                    (if Store_Raw then No_Bytes else Deflate_Raw (Input_Data, Mode, Payload_Status));
                  Payload_Size : constant Natural := (if Store_Raw then Input_Data'Length else Payload'Length);
               begin
                  if Payload_Status /= Ok then
                     Status := Payload_Status;
                     return;
                  end if;

                  Infos (Index) :=
                    (Method       => (if Mode = Stored or else Offset >= File_Count then 0 else 8),
                     CRC          => (if Offset < File_Count then Compute_CRC32 (Input_Data) else 0),
                     Compressed   => Interfaces.Unsigned_64 (Payload_Size),
                     Uncompressed => Interfaces.Unsigned_64 (Input_Data'Length),
                     Local_Offset => Interfaces.Unsigned_64 (Output.Length));

                  Append_U32_LE (Output, 16#0403_4B50#);
                  Append_U16_LE (Output, (if Use_ZIP64 then 45 else 20));
                  Append_U16_LE (Output, Member_Flags (Offset));
                  Append_U16_LE (Output, Infos (Index).Method);
                  Append_U16_LE (Output, 0);
                  Append_U16_LE (Output, 0);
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
                  if Store_Raw then
                     Append_Bytes (Output, Input_Data);
                  else
                     Append_Bytes (Output, Payload);
                  end if;
               end;
            end;
         end loop;

         declare
            Central_Offset : constant Interfaces.Unsigned_64 :=
              Interfaces.Unsigned_64 (Output.Length);
         begin
            for Offset in 0 .. Count - 1 loop
               declare
                  Index        : constant Positive := Offset + 1;
                  Entry_Name   : constant String := Member_Name (Offset);
                  Name_Length  : constant Interfaces.Unsigned_16 :=
                    Interfaces.Unsigned_16 (Entry_Name'Length);
                  Extra_Length : constant Interfaces.Unsigned_16 :=
                    (if Use_ZIP64 then 28 else 0);
               begin
                  Append_U32_LE (Output, 16#0201_4B50#);
                  Append_U16_LE (Output, (if Use_ZIP64 then 45 else 20));
                  Append_U16_LE (Output, (if Use_ZIP64 then 45 else 20));
                  Append_U16_LE (Output, Member_Flags (Offset));
                  Append_U16_LE (Output, Infos (Index).Method);
                  Append_U16_LE (Output, 0);
                  Append_U16_LE (Output, 0);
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
                  --  External attributes: the DOS directory bit for a directory.
                  Append_U32_LE (Output, (if Offset < File_Count then 0 else 16#10#));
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
               end;
            end loop;

            declare
               Central_Size : constant Interfaces.Unsigned_64 :=
                 Interfaces.Unsigned_64 (Output.Length) - Central_Offset;
               ZIP64_EOCD_Offset : constant Interfaces.Unsigned_64 :=
                 Interfaces.Unsigned_64 (Output.Length);
            begin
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

               Write_File (Output_Path, To_Byte_Array (Output), Write_Status);
               Status := Write_Status;
            end;
         end;
      end;
   exception
      when Constraint_Error =>
         Status := Unsupported_Method;
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Write_ZIP_Members;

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

   function Seven_Zip_Bit_Is_Set
     (Data  : Byte_Array;
      First : Natural;
      Index : Natural) return Boolean
      renames Zlib.Seven_Zip_Properties.Bit_Is_Set;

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
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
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
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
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
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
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
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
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
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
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
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         LZMA2_Encode'Access, Status);
   end Seven_Zip_LZMA2_File;

   procedure Seven_Zip_Stored_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code)
   is
   begin
      Zlib.Seven_Zip_File_Writing.Write_Stored_File_List
        (Input_Paths, Output_Path, Entry_Names, Read_File'Access,
         Write_File'Access, Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Status);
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
      Status      : out Status_Code)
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
   begin
      Zlib.Seven_Zip_File_Writing.Write_Compressed_File_List_Selected
        (Input_Paths, Output_Path, Entry_Names, Method, Mode, Level, Use_Level,
         Solid, Password, Read_File'Access, Write_File'Access,
         Zlib.Seven_Zip_Properties.Source_Metadata'Access,
         Pack_Deflate_Mode'Access, Pack_Deflate_Level'Access,
         Pack_BZip2'Access, Pack_LZMA'Access, Pack_LZMA2'Access,
         LZMA_Default_Props, Status);
   end Seven_Zip_Compressed_Files_Internal;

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

   --  Archive_Image need only span the header region at its true archive
   --  offsets, and Signature_Region the signature header. A non-null
   --  Fetch_Packed supplies each folder's packed stream, so an archive can be
   --  extracted from without being held. Whole-image callers pass the same
   --  array twice and a null hook, which is what this did before.
   function Extract_Seven_Zip_Entry
     (Archive_Image    : Byte_Array;
      Entry_Name       : String;
      Password         : String;
      Signature_Region : Byte_Array;
      Fetch_Packed     : access function
        (First : Natural; Last : Natural) return Byte_Array;
      Use_Preset_Info  : Boolean;
      Preset_Info      : Zlib.Seven_Zip_Container.Start_Header_Info;
      Status           : out Status_Code;
      Kind             : out Seven_Zip_Entry_Kind;
      Metadata         : out Seven_Zip_Entry_Metadata) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];

      function Packed_Region (First : Natural; Last : Natural) return Byte_Array
      is
      begin
         if Last < First then
            return Empty;
         elsif Fetch_Packed = null then
            return Archive_Image (First .. Last);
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
               Payload_Count : constant Natural := Info.Payload_Count;
               Header_First  : constant Natural := Info.Header_First;
               Header_Last   : constant Natural := Info.Header_Last;
               Header_Count  : constant Natural := Info.Header_Count;
               Pos           : Natural := Header_First;
               Value         : Interfaces.Unsigned_64 := 0;
               B             : Byte := 0;
            begin
                  if Archive_Image (Header_First) = 16#17# then
                     declare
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

                              when Seven_Zip_Deflate_Method =>
                                 return Inflate_Raw_Exact (Input, Decode_Status);

                              when Seven_Zip_BZip2_Method =>
                                 return BZip2_Decompress
                                   (Input, Expected_Size, Decode_Status);

                              when Seven_Zip_LZMA_Method =>
                                 if LZMA_Props'Length /= Props'Length then
                                    Decode_Status := Unsupported_Method;
                                    return Empty;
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
                                 return Empty;
                           end case;
                        end Decode_Header_Payload;

                        Encoded_Header_Pack_Pos : Natural := 0;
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
                          or else Decoded_Header (Decoded_Header'First) not in
                            16#01# | 16#04#
                        then
                           Status := Unsupported_Method;
                           return Empty;
                        end if;

                        declare
                           Add_Tag : constant Boolean := Decoded_Header (Decoded_Header'First) /= 16#01#;
                           Storage : constant Heap_Bytes.Holder :=
                             Heap_Bytes.Create (1, Decoded_Header'Length + Boolean'Pos (Add_Tag));
                           Normalized_Header : Byte_Array renames Storage.Data.all;
                        begin
                           if Add_Tag then
                              Normalized_Header (1) := 16#01#;
                           end if;
                           Normalized_Header (1 + Boolean'Pos (Add_Tag) .. Normalized_Header'Last) := Decoded_Header;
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
                                 Metadata         => Metadata);
                           end if;

                           declare
                              Synthetic_Payload : constant Byte_Array :=
                                Packed_Region
                                  (Payload_First,
                                   Payload_First
                                   + Encoded_Header_Pack_Pos - 1);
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
                                 Metadata         => Metadata);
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

                  if Pos <= Header_Last
                    and then Archive_Image (Pos) = 16#05#
                  then
                     Pos := Pos + 1;
                     if not Read_Seven_Zip_Number
                       (Archive_Image, Pos, Header_Last, Value)
                       or else Value = 0
                       or else Value > Interfaces.Unsigned_64 (Natural'Last)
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
                          or else Stream_Count > File_Count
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

                  if not Seven_Zip_Expect_Byte (Archive_Image, Pos, Header_Last, 16#04#)
                    or else not Seven_Zip_Expect_Byte (Archive_Image, Pos, Header_Last, 16#06#)
                    or else not Read_Seven_Zip_Number (Archive_Image, Pos, Header_Last, Value)
                    or else Value /= 0
                    or else not Read_Seven_Zip_Number (Archive_Image, Pos, Header_Last, Value)
                    or else Value = 0
                    or else Value > Interfaces.Unsigned_64 (Natural'Last)
                    or else Value > Interfaces.Unsigned_64 (Header_Count)
                  then
                     return Empty;
                  end if;

                  declare
                     Max_Folder_Coders : constant :=
                       Zlib.Seven_Zip_Folder_Decoding.Max_Folder_Coders;
                     type Seven_Zip_Folder_Method_Table is
                       array (Positive range <>, Positive range <>)
                         of Seven_Zip_Coder_Method;
                     type Seven_Zip_Folder_LZMA_Props_Table is
                       array (Positive range <>, Positive range <>)
                         of Seven_Zip_LZMA_Props;
                     type Seven_Zip_Folder_Natural_Table is
                       array (Positive range <>, Positive range <>) of Natural;
                     type Seven_Zip_Folder_U32_Table is
                       array (Positive range <>, Positive range <>)
                         of Interfaces.Unsigned_32;
                     type Seven_Zip_Folder_U64_Table is
                       array (Positive range <>, Positive range <>)
                         of Interfaces.Unsigned_64;
                     type Seven_Zip_AES_Block is array (1 .. 16) of Byte;
                     type Seven_Zip_Folder_AES_Block_Table is
                       array (Positive range <>, Positive range <>)
                         of Seven_Zip_AES_Block;
                     Stream_Count : constant Natural := Natural (Value);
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
                     type Unpack_CRC_Defined_Array is array (1 .. Stream_Count) of Boolean;
                     type Substream_Folders_Array is array (1 .. Header_Count) of Natural;
                     type Substream_CRC_Defined_Array is array (1 .. Header_Count) of Boolean;
                     type Tables_Record is record
                        Pack_Sizes : Seven_Zip_U64_Array (1 .. Stream_Count);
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
                        Folder_Next_Coder : Seven_Zip_Folder_Natural_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => 0]];
                        Folder_Reverse_Chain : Folder_Reverse_Chain_Array :=
                          [others => False];
                        Folder_Methods : Seven_Zip_Folder_Method_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => Seven_Zip_Copy]];
                        Folder_LZMA_Props : Seven_Zip_Folder_LZMA_Props_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others =>
                               [others =>
                                  Seven_Zip_LZMA_Props
                                    (Zlib.LZMA_Properties.Default_Dict_Properties
                                       (LZMA_Default_Props))]];
                        Folder_Delta_Distances : Seven_Zip_Folder_Natural_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => 1]];
                        Folder_PPMd_Orders : Seven_Zip_Folder_Natural_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => 0]];
                        Folder_AES_Cycles : Seven_Zip_Folder_Natural_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => 0]];
                        Folder_AES_Salt_Len : Seven_Zip_Folder_Natural_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => 0]];
                        Folder_AES_IV_Len : Seven_Zip_Folder_Natural_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => 0]];
                        Folder_AES_Salt : Seven_Zip_Folder_AES_Block_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => [others => 0]]];
                        Folder_AES_IV : Seven_Zip_Folder_AES_Block_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => [others => 0]]];
                        Folder_PPMd_Memories : Seven_Zip_Folder_U32_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => 0]];
                        Folder_Unpack_Sizes : Seven_Zip_Folder_U64_Table
                          (1 .. Stream_Count, 1 .. Max_Folder_Coders) :=
                            [others => [others => 0]];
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
                     Pack_Sizes : Seven_Zip_U64_Array renames Tables.Data.Pack_Sizes;
                     Pack_CRCs : Seven_Zip_U32_Array renames Tables.Data.Pack_CRCs;
                     Pack_CRC_Defined : Pack_CRC_Defined_Array renames Tables.Data.Pack_CRC_Defined;
                     Methods : Seven_Zip_Coder_Method_Array renames Tables.Data.Methods;
                     Folder_Coder_Count : Folder_Coder_Count_Array renames Tables.Data.Folder_Coder_Count;
                     Folder_Packed_Coder : Folder_Packed_Coder_Array renames Tables.Data.Folder_Packed_Coder;
                     Folder_Terminal_Coder : Folder_Terminal_Coder_Array renames Tables.Data.Folder_Terminal_Coder;
                     Folder_Next_Coder : Seven_Zip_Folder_Natural_Table renames Tables.Data.Folder_Next_Coder;
                     Folder_Reverse_Chain : Folder_Reverse_Chain_Array renames Tables.Data.Folder_Reverse_Chain;
                     Folder_Methods : Seven_Zip_Folder_Method_Table renames Tables.Data.Folder_Methods;
                     Folder_LZMA_Props : Seven_Zip_Folder_LZMA_Props_Table renames Tables.Data.Folder_LZMA_Props;
                     Folder_Delta_Distances : Seven_Zip_Folder_Natural_Table renames Tables.Data.Folder_Delta_Distances;
                     Folder_PPMd_Orders : Seven_Zip_Folder_Natural_Table renames Tables.Data.Folder_PPMd_Orders;
                     Folder_AES_Cycles : Seven_Zip_Folder_Natural_Table renames Tables.Data.Folder_AES_Cycles;
                     Folder_AES_Salt_Len : Seven_Zip_Folder_Natural_Table renames Tables.Data.Folder_AES_Salt_Len;
                     Folder_AES_IV_Len : Seven_Zip_Folder_Natural_Table renames Tables.Data.Folder_AES_IV_Len;
                     Folder_AES_Salt : Seven_Zip_Folder_AES_Block_Table renames Tables.Data.Folder_AES_Salt;
                     Folder_AES_IV : Seven_Zip_Folder_AES_Block_Table renames Tables.Data.Folder_AES_IV;
                     Folder_PPMd_Memories : Seven_Zip_Folder_U32_Table renames Tables.Data.Folder_PPMd_Memories;
                     Folder_Unpack_Sizes : Seven_Zip_Folder_U64_Table renames Tables.Data.Folder_Unpack_Sizes;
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
                     Folder_Count : Natural := Stream_Count;
                     Substream_Count : Natural := Stream_Count;
                     Total_Size   : Interfaces.Unsigned_64 := 0;
                     Target_Index : Natural := 0;
                  begin
                     if not Seven_Zip_Expect_Byte
                       (Archive_Image, Pos, Header_Last, 16#09#)
                     then
                        return Empty;
                     end if;

                     for I in Pack_Sizes'Range loop
                        if not Read_Seven_Zip_Number
                          (Archive_Image, Pos, Header_Last, Pack_Sizes (I))
                        then
                           return Empty;
                        end if;
                        if Pack_Sizes (I) >
                          Interfaces.Unsigned_64'Last - Total_Size
                        then
                           return Empty;
                        end if;
                        Total_Size := Total_Size + Pack_Sizes (I);
                     end loop;

                     if Total_Size /= Interfaces.Unsigned_64 (Payload_Count)
                     then
                        return Empty;
                     end if;

                     if Pos <= Header_Last
                       and then Archive_Image (Pos) = 16#0A#
                     then
                        Pos := Pos + 1;
                        if not Seven_Zip_Expect_Byte
                          (Archive_Image, Pos, Header_Last, 1)
                          or else Stream_Count > Natural'Last / 4
                          or else not Seven_Zip_Has_Bytes
                            (Pos, Header_Last, 4 * Stream_Count)
                        then
                           return Empty;
                        end if;

                        for I in Pack_CRCs'Range loop
                           Pack_CRCs (I) := Seven_Zip_U32_At (Archive_Image, Pos);
                           Pack_CRC_Defined (I) := True;
                           Pos := Pos + 4;
                        end loop;
                     end if;

                     if not Seven_Zip_Expect_Byte
                       (Archive_Image, Pos, Header_Last, 0)
                       or else not Seven_Zip_Expect_Byte
                         (Archive_Image, Pos, Header_Last, 16#07#)
                       or else not Seven_Zip_Expect_Byte
                         (Archive_Image, Pos, Header_Last, 16#0B#)
                       or else not Read_Seven_Zip_Number
                         (Archive_Image, Pos, Header_Last, Value)
                       or else Value = 0
                       or else Value > Interfaces.Unsigned_64 (Stream_Count)
                       or else not Seven_Zip_Expect_Byte
                         (Archive_Image, Pos, Header_Last, 0)
                     then
                        return Empty;
                     end if;

                     Folder_Count := Natural (Value);

                     declare
                        Next_Pack_Index : Natural := 1;
                     begin
                        for I in 1 .. Folder_Count loop
                           if not Read_Seven_Zip_Number
                             (Archive_Image, Pos, Header_Last, Value)
                             or else Value < 1
                             or else Value >
                               Interfaces.Unsigned_64 (Max_Folder_Coders)
                           then
                              return Empty;
                           end if;

                           declare
                              Coder_Count : constant Natural := Natural (Value);
                           begin
                              Folder_Coder_Count (I) := Coder_Count;

                              for Coder_Index in 1 .. Coder_Count loop
                                 declare
                                    Flags       : Byte := 0;
                                    ID_Size     : Natural;
                                    Has_Streams : Boolean;
                                    Has_Props   : Boolean;
                                    In_Streams  : Interfaces.Unsigned_64 := 1;
                                    Out_Streams : Interfaces.Unsigned_64 := 1;
                                    Prop_Size   : Interfaces.Unsigned_64 := 0;
                                    Parsed_Method : Seven_Zip_Coder_Method :=
                                      Seven_Zip_Copy;
                                    ID          : Byte_Array (1 .. 15) :=
                                      [others => 0];
                                 begin
                                    if not Seven_Zip_Read_Byte
                                      (Archive_Image, Pos, Header_Last, Flags)
                                    then
                                       return Empty;
                                    end if;

                                    ID_Size := Natural (Flags and 16#0F#);
                                    Has_Streams := (Flags and 16#10#) /= 0;
                                    Has_Props := (Flags and 16#20#) /= 0;

                                    if ID_Size = 0
                                      or else ID_Size > ID'Length
                                      or else (Flags and 16#C0#) /= 0
                                      or else not Seven_Zip_Has_Bytes
                                        (Pos, Header_Last, ID_Size)
                                    then
                                       return Empty;
                                    end if;

                                    for J in 1 .. ID_Size loop
                                       ID (J) := Archive_Image (Pos);
                                       Pos := Pos + 1;
                                    end loop;

                                    if Has_Streams then
                                       if not Read_Seven_Zip_Number
                                         (Archive_Image, Pos, Header_Last,
                                          In_Streams)
                                         or else not Read_Seven_Zip_Number
                                           (Archive_Image, Pos, Header_Last,
                                            Out_Streams)
                                       then
                                          return Empty;
                                       end if;
                                    end if;

                                    if not Method_For_ID
                                      (ID, ID_Size, Parsed_Method)
                                    then
                                       return Empty;
                                    end if;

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
                                                Folder_LZMA_Props
                                                  (I, Coder_Index) (J))
                                             then
                                                return Empty;
                                             end if;
                                          end loop;

                                          if not Valid_LZMA_Props
                                            (Folder_LZMA_Props
                                               (I, Coder_Index) (1))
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

                                          Folder_PPMd_Orders (I, Coder_Index) :=
                                            Natural (B);
                                          Folder_PPMd_Memories
                                            (I, Coder_Index) :=
                                            Seven_Zip_U32_At
                                              (Archive_Image, Pos);
                                          if not Seven_Zip_Valid_PPMd_Props
                                            (Folder_PPMd_Orders
                                               (I, Coder_Index),
                                             Folder_PPMd_Memories
                                               (I, Coder_Index))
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
                                          Folder_Delta_Distances
                                            (I, Coder_Index) := Natural (B) + 1;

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
                                             Folder_AES_Cycles
                                               (I, Coder_Index) := B0 mod 64;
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

                                             Folder_AES_Salt_Len
                                               (I, Coder_Index) := Salt_Sz;
                                             Folder_AES_IV_Len
                                               (I, Coder_Index) := IV_Sz;
                                             for J in 1 .. Salt_Sz loop
                                                Folder_AES_Salt
                                                  (I, Coder_Index) (J) :=
                                                  PB (PP + J - 1);
                                             end loop;
                                             for J in 1 .. IV_Sz loop
                                                Folder_AES_IV
                                                  (I, Coder_Index) (J) :=
                                                  PB (PP + Salt_Sz + J - 1);
                                             end loop;
                                          end;

                                       when Seven_Zip_BCJ2_Method =>
                                          if not Has_Streams
                                            or else Has_Props
                                            or else In_Streams /= 4
                                            or else Out_Streams /= 1
                                            or else (Coder_Count /= 1
                                                     and then
                                                       (Coder_Index /=
                                                          Coder_Count
                                                        or else Coder_Count /= 5))
                                          then
                                             return Empty;
                                          end if;

                                          when others =>
                                             return Empty;
                                       end case;
                                    end if;

                                    Folder_Methods (I, Coder_Index) :=
                                      Parsed_Method;

                                    if Folder_Methods (I, Coder_Index) /=
                                      Seven_Zip_BCJ2_Method
                                      and then (In_Streams /= 1
                                                or else Out_Streams /= 1)
                                    then
                                       return Empty;
                                    end if;
                                 end;
                              end loop;

                              declare
                                 Graph_Methods :
                                   Zlib.Seven_Zip_Folder_Decoding
                                     .Folder_Method_Array (1 .. Coder_Count);
                                 Graph_Info :
                                   Zlib.Seven_Zip_Folder_Decoding
                                     .Folder_Graph_Info;
                              begin
                                 for Coder_Index in 1 .. Coder_Count loop
                                    Graph_Methods (Coder_Index) :=
                                      Folder_Methods (I, Coder_Index);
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

                                 for Coder_Index in 1 .. Coder_Count loop
                                    Folder_Next_Coder (I, Coder_Index) :=
                                      Graph_Info.Next_Coder (Coder_Index);
                                 end loop;
                              end;

                              declare
                                 Packed_Coder : constant Natural :=
                                   Folder_Packed_Coder (I);
                              begin
                                 Methods (I) :=
                                   Folder_Methods (I, Packed_Coder);
                                 LZMA_Props (I) :=
                                   Folder_LZMA_Props (I, Packed_Coder);
                                 PPMd_Orders (I) :=
                                   Folder_PPMd_Orders (I, Packed_Coder);
                                 PPMd_Memories (I) :=
                                   Folder_PPMd_Memories (I, Packed_Coder);
                                 Delta_Distances (I) :=
                                   Folder_Delta_Distances (I, Packed_Coder);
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
                              Folder_Unpack_Sizes (I, Coder_Index))
                           then
                              return Empty;
                           end if;
                        end loop;

                        Unpack_Sizes (I) :=
                          Folder_Unpack_Sizes (I, Folder_Terminal_Coder (I));
                     end loop;

                     if Pos <= Header_Last
                       and then Archive_Image (Pos) = 16#0A#
                     then
                        Pos := Pos + 1;
                        if not Seven_Zip_Expect_Byte
                          (Archive_Image, Pos, Header_Last, 1)
                          or else Folder_Count > Natural'Last / 4
                          or else not Seven_Zip_Has_Bytes
                            (Pos, Header_Last, 4 * Folder_Count)
                        then
                           return Empty;
                        end if;

                        for I in 1 .. Folder_Count loop
                           Unpack_CRCs (I) :=
                             Seven_Zip_U32_At (Archive_Image, Pos);
                           Unpack_CRC_Defined (I) := True;
                           Pos := Pos + 4;
                        end loop;
                     end if;

                     if not Seven_Zip_Expect_Byte
                       (Archive_Image, Pos, Header_Last, 0)
                     then
                        return Empty;
                     end if;

                     Substream_Count := Folder_Count;
                     for I in 1 .. Folder_Count loop
                        Substream_Sizes (I) := Unpack_Sizes (I);
                        Substream_Folders (I) := I;
                     end loop;

                     if Pos <= Header_Last
                       and then Archive_Image (Pos) = 16#08#
                     then
                        Pos := Pos + 1;

                        declare
                           type Streams_Per_Folder_Array is array (1 .. Stream_Count) of Natural;
                           type Counts_Record is record
                              Streams_Per_Folder : Streams_Per_Folder_Array :=
                                [others => 1];
                           end record;
                           package Counts_Storage is new Heap_Objects (Counts_Record);
                           Counts : Counts_Storage.Holder;
                           Streams_Per_Folder : Streams_Per_Folder_Array renames Counts.Data.Streams_Per_Folder;
                           Need_Size_Property : Boolean := False;
                           Seen_Size_Property : Boolean := False;

                           procedure Rebuild_Default_Substreams is
                              Out_Index : Natural := 0;
                           begin
                              for Folder in 1 .. Folder_Count loop
                                 for J in 1 .. Streams_Per_Folder (Folder) loop
                                    Out_Index := Out_Index + 1;
                                    Substream_Folders (Out_Index) := Folder;
                                    if Streams_Per_Folder (Folder) = 1 then
                                       Substream_Sizes (Out_Index) :=
                                         Unpack_Sizes (Folder);
                                    else
                                       Substream_Sizes (Out_Index) := 0;
                                    end if;
                                 end loop;
                              end loop;
                              Substream_Count := Out_Index;
                           end Rebuild_Default_Substreams;
                        begin
                           loop
                              if not Seven_Zip_Read_Byte
                                (Archive_Image, Pos, Header_Last, B)
                              then
                                 return Empty;
                              end if;

                              exit when B = 0;

                              case B is
                                 when 16#0D# =>
                                    Substream_Count := 0;
                                    Need_Size_Property := False;
                                    for Folder in 1 .. Folder_Count loop
                                       if not Read_Seven_Zip_Number
                                         (Archive_Image, Pos, Header_Last, Value)
                                         or else Value = 0
                                         or else Value >
                                           Interfaces.Unsigned_64 (Header_Count)
                                         or else Substream_Count >
                                           Header_Count - Natural (Value)
                                       then
                                          return Empty;
                                       end if;

                                       Streams_Per_Folder (Folder) :=
                                         Natural (Value);
                                       Substream_Count :=
                                         Substream_Count + Natural (Value);
                                       if Value > 1 then
                                          Need_Size_Property := True;
                                       end if;
                                    end loop;

                                    Rebuild_Default_Substreams;

                                 when 16#09# =>
                                    declare
                                       Out_Index : Natural := 0;
                                    begin
                                       for Folder in 1 .. Folder_Count loop
                                          declare
                                             Folder_Total : Interfaces.Unsigned_64 := 0;
                                          begin
                                             for J in 1 .. Streams_Per_Folder (Folder) loop
                                                Out_Index := Out_Index + 1;
                                                Substream_Folders (Out_Index) := Folder;

                                                if J < Streams_Per_Folder (Folder) then
                                                   if not Read_Seven_Zip_Number
                                                     (Archive_Image, Pos,
                                                      Header_Last, Value)
                                                     or else Value >
                                                       Unpack_Sizes (Folder)
                                                     or else Folder_Total >
                                                       Unpack_Sizes (Folder) - Value
                                                   then
                                                      return Empty;
                                                   end if;

                                                   Substream_Sizes (Out_Index) :=
                                                     Value;
                                                   Folder_Total :=
                                                     Folder_Total + Value;
                                                else
                                                   Substream_Sizes (Out_Index) :=
                                                     Unpack_Sizes (Folder) -
                                                       Folder_Total;
                                                end if;
                                             end loop;
                                          end;
                                       end loop;

                                       Seen_Size_Property := True;
                                    end;

                                 when 16#0A# =>
                                    declare
                                       All_Defined : Byte := 0;
                                       type Defined_Array is array (1 .. Header_Count) of Boolean;
                                       type Flags_Record is record
                                          Defined : Defined_Array :=
                                            [others => False];
                                       end record;
                                       package Flags_Storage is new Heap_Objects (Flags_Record);
                                       Flags : Flags_Storage.Holder;
                                       Defined : Defined_Array renames Flags.Data.Defined;
                                    begin
                                       if not Seven_Zip_Read_Byte
                                         (Archive_Image, Pos, Header_Last,
                                          All_Defined)
                                       then
                                          return Empty;
                                       end if;

                                       if All_Defined = 0 then
                                          if not Seven_Zip_Has_Bytes
                                            (Pos, Header_Last,
                                             (Substream_Count + 7) / 8)
                                          then
                                             return Empty;
                                          end if;

                                          declare
                                             Bits_First : constant Natural := Pos;
                                          begin
                                             Pos :=
                                               Pos + (Substream_Count + 7) / 8;
                                             for I in 1 .. Substream_Count loop
                                                if Seven_Zip_Bit_Is_Set
                                                  (Archive_Image, Bits_First, I)
                                                then
                                                   Defined (I) := True;
                                                end if;
                                             end loop;
                                          end;
                                       elsif All_Defined = 1 then
                                          for I in 1 .. Substream_Count loop
                                             Defined (I) := True;
                                          end loop;
                                       else
                                          return Empty;
                                       end if;

                                       for I in 1 .. Substream_Count loop
                                          Substream_CRC_Defined (I) :=
                                            Defined (I);

                                          if Defined (I) then
                                             if not Seven_Zip_Has_Bytes
                                               (Pos, Header_Last, 4)
                                             then
                                                return Empty;
                                             end if;

                                             Substream_CRCs (I) :=
                                               Seven_Zip_U32_At
                                                 (Archive_Image, Pos);
                                             Pos := Pos + 4;
                                          end if;
                                       end loop;
                                    end;

                                 when others =>
                                    if not Read_Seven_Zip_Number
                                      (Archive_Image, Pos, Header_Last, Value)
                                      or else Value >
                                        Interfaces.Unsigned_64 (Natural'Last)
                                      or else Value >
                                        Interfaces.Unsigned_64
                                          (Header_Last - Pos + 1)
                                    then
                                       return Empty;
                                    end if;

                                    Pos := Pos + Natural (Value);
                              end case;
                           end loop;

                           if Need_Size_Property and then not Seen_Size_Property then
                              return Empty;
                           end if;
                        end;
                     end if;

                     if not Seven_Zip_Expect_Byte
                       (Archive_Image, Pos, Header_Last, 0)
                       or else not Seven_Zip_Expect_Byte
                         (Archive_Image, Pos, Header_Last, 16#05#)
                       or else not Read_Seven_Zip_Number
                         (Archive_Image, Pos, Header_Last, Value)
                       or else Value > Interfaces.Unsigned_64 (Natural'Last)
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

                        if File_Stream_Count /= Substream_Count
                          or else Target_Index = 0
                          or else not Seven_Zip_Read_Byte
                            (Archive_Image, Pos, Header_Last, B)
                          or else B /= 0
                          or else Pos /= Header_Last + 1
                        then
                           return Empty;
                        end if;
                     end;

                     declare
                        Target_Folder_Index : constant Natural :=
                          Substream_Folders (Target_Index);
                        Target_Pack_Index   : Natural := 0;
                        Target_Offset       : Natural := 0;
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
                             Interfaces.Unsigned_64 (Natural'Last - Target_Offset)
                           then
                              Status := Unsupported_Method;
                              return Empty;
                           end if;
                           Target_Offset :=
                             Target_Offset + Natural (Pack_Sizes (I));
                        end loop;

                        if Pack_Sizes (Target_Pack_Index) >
                          Interfaces.Unsigned_64 (Natural'Last)
                          or else Unpack_Sizes (Target_Folder_Index) >
                            Interfaces.Unsigned_64 (Natural'Last)
                          or else Substream_Sizes (Target_Index) >
                            Interfaces.Unsigned_64 (Natural'Last)
                        then
                           Status := Unsupported_Method;
                           return Empty;
                        end if;

                        declare
                           Target_Size  : constant Natural :=
                             Natural
                               (Pack_Sizes
                                  (Target_Pack_Index));
                           Target_First : constant Natural :=
                             Payload_First + Target_Offset;
                           Target_Last  : constant Natural :=
                             (if Target_Size = 0
                              then Target_First - 1
                              else Target_First + Target_Size - 1);
                           Payload      : constant Byte_Array :=
                             Packed_Region (Target_First, Target_Last);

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

                              Status := Ok;
                              return Result;
                           end Validate_And_Slice;

                           function Finish_Decoded_Payload
                             (Payload_Plain : Byte_Array;
                              First_Coder   : Natural :=
                                Folder_Next_Coder
                                  (Target_Folder_Index,
                                   Folder_Packed_Coder
                                     (Target_Folder_Index));
                              Last_Coder    : Natural :=
                                Folder_Terminal_Coder (Target_Folder_Index))
                              return Byte_Array
                           is
                              pragma Unreferenced (Last_Coder);

                              Coder_Count : constant Natural :=
                                Folder_Coder_Count (Target_Folder_Index);
                              Coders :
                                Zlib.Seven_Zip_Folder_Decoding
                                  .Folder_Coder_Array (1 .. Coder_Count);
                              Links :
                                Zlib.Seven_Zip_Folder_Decoding
                                  .Coder_Link_Array := [others => 0];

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
                              for Coder_Index in 1 .. Coder_Count loop
                                 Coders (Coder_Index) :=
                                   (Method         => Folder_Methods
                                                        (Target_Folder_Index,
                                                         Coder_Index),
                                    LZMA_Props     =>
                                      Zlib.Seven_Zip_Folder_Decoding
                                        .LZMA_Props
                                          (Folder_LZMA_Props
                                             (Target_Folder_Index,
                                              Coder_Index)),
                                    Expected_Size  => Natural
                                      (Folder_Unpack_Sizes
                                         (Target_Folder_Index, Coder_Index)),
                                    Delta_Distance => Folder_Delta_Distances
                                                        (Target_Folder_Index,
                                                         Coder_Index),
                                    PPMd_Order     => Folder_PPMd_Orders
                                                        (Target_Folder_Index,
                                                         Coder_Index),
                                    PPMd_Memory    => Folder_PPMd_Memories
                                                        (Target_Folder_Index,
                                                         Coder_Index),
                                    AES_Cycles     => Folder_AES_Cycles
                                                        (Target_Folder_Index,
                                                         Coder_Index),
                                    AES_Salt_Len   => Folder_AES_Salt_Len
                                                        (Target_Folder_Index,
                                                         Coder_Index),
                                    AES_IV_Len     => Folder_AES_IV_Len
                                                        (Target_Folder_Index,
                                                         Coder_Index),
                                    AES_Salt       =>
                                      Zlib.Seven_Zip_Folder_Decoding.AES_Block
                                        (Folder_AES_Salt
                                           (Target_Folder_Index, Coder_Index)),
                                    AES_IV         =>
                                      Zlib.Seven_Zip_Folder_Decoding.AES_Block
                                        (Folder_AES_IV
                                           (Target_Folder_Index, Coder_Index)));
                                 Links (Coder_Index) :=
                                   Folder_Next_Coder
                                     (Target_Folder_Index, Coder_Index);
                              end loop;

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
                                         Packed_Region (Pack_First, Pack_Last);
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
                                   Folder_Unpack_Sizes
                                     (Target_Folder_Index,
                                      Folder_Packed_Coder
                                        (Target_Folder_Index))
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
                                      Folder_AES_Salt_Len
                                        (Target_Folder_Index, C);
                                    IV_Len : constant Natural :=
                                      Folder_AES_IV_Len (Target_Folder_Index, C);
                                    Salt : Byte_Array (1 .. Salt_Len);
                                    IV   : Byte_Array (1 .. 16) := [others => 0];
                                 begin
                                    for J in 1 .. Salt_Len loop
                                       Salt (J) := Folder_AES_Salt
                                         (Target_Folder_Index, C) (J);
                                    end loop;
                                    for J in 1 .. IV_Len loop
                                       IV (J) := Folder_AES_IV
                                         (Target_Folder_Index, C) (J);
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
                                               Folder_AES_Cycles
                                                 (Target_Folder_Index, C)),
                                            IV, Payload);
                                       AES_Out : constant Natural :=
                                         Natural
                                           (Folder_Unpack_Sizes
                                              (Target_Folder_Index, C));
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

                              when Seven_Zip_Deflate_Method =>
                                 declare
                                    Inflate_Status : Status_Code := Ok;
                                    Plain          : constant Byte_Array :=
                                      Inflate_Raw_Exact
                                        (Payload, Inflate_Status);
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
                                            (Folder_Unpack_Sizes
                                               (Target_Folder_Index,
                                                Folder_Packed_Coder
                                                  (Target_Folder_Index))),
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
                                           (Folder_Unpack_Sizes
                                              (Target_Folder_Index,
                                               Folder_Packed_Coder
                                                 (Target_Folder_Index))),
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
                                           (Folder_Unpack_Sizes
                                              (Target_Folder_Index,
                                               Folder_Packed_Coder
                                                 (Target_Folder_Index))),
                                         LZMA2_Status);
                                 begin
                                    if LZMA2_Status /= Ok then
                                       Status := LZMA2_Status;
                                       return Empty;
                                    end if;

                                    return Finish_Decoded_Payload (Plain);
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
                                   and then Folder_Methods
                                     (Target_Folder_Index, 2) =
                                       Seven_Zip_PPMd_Method
                                 then
                                    declare
                                       Expected_Size : constant Natural :=
                                         Natural
                                           (Folder_Unpack_Sizes
                                              (Target_Folder_Index, 2));
                                       Local_Status  : Status_Code := Ok;
                                       Plain         : constant Byte_Array :=
                                         Zlib.PPMd7.Decompress
                                           (Payload, Expected_Size,
                                            Folder_PPMd_Orders
                                              (Target_Folder_Index, 2),
                                            Folder_PPMd_Memories
                                              (Target_Folder_Index, 2),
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
                                        (Folder_Unpack_Sizes
                                           (Target_Folder_Index,
                                            Folder_Packed_Coder
                                              (Target_Folder_Index)));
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
                                              Folder_Next_Coder
                                                (Target_Folder_Index,
                                                 Folder_Packed_Coder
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

                              when Seven_Zip_BCJ2_Method =>
                                 declare
                                    BCJ2_Status : Status_Code := Ok;
                                    Coder_Count : constant Natural :=
                                      Folder_Coder_Count (Target_Folder_Index);
                                    Coders :
                                      Zlib.Seven_Zip_Folder_Decoding
                                        .Folder_Coder_Array (1 .. Coder_Count);

                                    function Pack_Data
                                      (Relative_Index : Natural)
                                       return Byte_Array
                                    is
                                       Pack_Index : constant Natural :=
                                         Folder_Pack_First
                                           (Target_Folder_Index)
                                         + Relative_Index;
                                       Pack_Offset : Natural := 0;
                                    begin
                                       if Relative_Index >=
                                         Folder_Pack_Count
                                           (Target_Folder_Index)
                                       then
                                          return Empty;
                                       end if;

                                       for Prior in 1 .. Pack_Index - 1 loop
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
                                       begin
                                          return
                                            Packed_Region (Pack_First, Pack_Last);
                                       end;
                                    end Pack_Data;

                                    function Decode_Core_Coder
                                      (Input         : Byte_Array;
                                       Method        : Seven_Zip_Coder_Method;
                                       Props_In      : Byte_Array;
                                       Expected_Size : Natural;
                                       Decode_Status : out Status_Code)
                                       return Byte_Array
                                    is
                                       Props : Seven_Zip_LZMA_Props :=
                                         [others => 0];
                                    begin
                                       case Method is
                                          when Seven_Zip_Deflate_Method =>
                                             return Inflate_Raw_Exact
                                               (Input, Decode_Status);

                                          when Seven_Zip_BZip2_Method =>
                                             return BZip2_Decompress
                                               (Input, Expected_Size,
                                                Decode_Status);

                                          when Seven_Zip_LZMA_Method =>
                                             if Props_In'Length /=
                                               Props'Length
                                             then
                                                Decode_Status :=
                                                  Unsupported_Method;
                                                return Empty;
                                             end if;

                                             for Offset in
                                               0 .. Props'Length - 1
                                             loop
                                                Props (Props'First + Offset) :=
                                                  Props_In
                                                    (Props_In'First + Offset);
                                             end loop;

                                             return LZMA_Decode_Raw
                                               (Input, Props, Expected_Size,
                                                Decode_Status);

                                          when Seven_Zip_LZMA2_Method =>
                                             return LZMA2_Decode
                                               (Input, Expected_Size,
                                                Decode_Status);

                                          when others =>
                                             Status := Unsupported_Method;
                                             Decode_Status := Unsupported_Method;
                                             return Empty;
                                       end case;
                                    end Decode_Core_Coder;
                                 begin
                                    if Folder_Pack_Count
                                      (Target_Folder_Index) /= 4
                                    then
                                       Status := Unsupported_Method;
                                       return Empty;
                                    end if;

                                    for Coder_Index in 1 .. Coder_Count loop
                                       Coders (Coder_Index) :=
                                         (Method         => Folder_Methods
                                            (Target_Folder_Index, Coder_Index),
                                          LZMA_Props     =>
                                            Zlib.Seven_Zip_Folder_Decoding
                                              .LZMA_Props
                                                (Folder_LZMA_Props
                                                   (Target_Folder_Index,
                                                    Coder_Index)),
                                          Expected_Size  => Natural
                                            (Folder_Unpack_Sizes
                                               (Target_Folder_Index,
                                                Coder_Index)),
                                          Delta_Distance =>
                                            Folder_Delta_Distances
                                              (Target_Folder_Index,
                                               Coder_Index),
                                          PPMd_Order     => Folder_PPMd_Orders
                                            (Target_Folder_Index,
                                             Coder_Index),
                                          PPMd_Memory    => Folder_PPMd_Memories
                                            (Target_Folder_Index,
                                             Coder_Index),
                                          AES_Cycles     => 0,
                                          AES_Salt_Len   => 0,
                                          AES_IV_Len     => 0,
                                          AES_Salt       => [others => 0],
                                          AES_IV         => [others => 0]);
                                    end loop;

                                    declare
                                       Plain : constant Byte_Array :=
                                         Zlib.Seven_Zip_Folder_Decoding
                                           .Decode_BCJ2_Graph
                                             (Pack_Data (0), Pack_Data (1),
                                              Pack_Data (2), Pack_Data (3),
                                              Coders,
                                              Natural
                                                (Unpack_Sizes
                                                   (Target_Folder_Index)),
                                              Decode_Core_Coder'Access,
                                              BCJ2_Status);
                                    begin
                                       if BCJ2_Status /= Ok then
                                          if Coder_Count = 5 then
                                             Status := Unsupported_Method;
                                          else
                                             Status := BCJ2_Status;
                                          end if;
                                          return Empty;
                                       end if;

                                       return Validate_And_Slice (Plain);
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

   function Extract_Seven_Zip_Volumes
     (First_Volume_Path : String;
      Entry_Name        : String;
      Password          : String;
      Status            : out Status_Code) return Byte_Array
   is
   begin
      return
        Zlib.Seven_Zip_Volumes.Extract
          (First_Volume_Path, Entry_Name, Password, Read_File'Access,
           Extract_Seven_Zip'Access, Extract_Seven_Zip'Access, Status);
   end Extract_Seven_Zip_Volumes;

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
      function Decode_LZMA_Listing_Header
        (Input         : Byte_Array;
         LZMA_Props    : Byte_Array;
         Expected_Size : Natural;
         Decode_Status : out Status_Code) return Byte_Array
      is
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
         Props : Seven_Zip_LZMA_Props := [others => 0];
      begin
         if LZMA_Props'Length /= Props'Length then
            Decode_Status := Unsupported_Method;
            return Empty;
         end if;

         for Offset in 0 .. Props'Length - 1 loop
            Props (Props'First + Offset) :=
              LZMA_Props (LZMA_Props'First + Offset);
         end loop;

         return
           LZMA_Decode_Raw_Encoded_Header
             (Input, Props, Expected_Size, Decode_Status);
      end Decode_LZMA_Listing_Header;
   begin
      return
        Zlib.Seven_Zip_Listing.List
          (Archive_Image, Password, Decode_LZMA_Listing_Header'Access, Status);
   end List_Seven_Zip_Entries_With_Password;

   function List_Seven_Zip_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array
   is
   begin
      return List_Seven_Zip_Entries_With_Password (Archive_Image, "", Status);
   end List_Seven_Zip_Entries;

   function Extract_Seven_Zip_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Password     : String;
      Handled      : out Boolean;
      Status       : out Status_Code;
      Kind         : out Seven_Zip_Entry_Kind;
      Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
   --  Declared ahead of its first caller; defined below.

   --  The streaming reader hands rebuilt single-entry images here. Encrypted
   --  ones need the password; the plain entry point handles the rest.
   function Extract_ZIP_Entry_Image
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String;
      Status        : out Status_Code) return Byte_Array
   is
   begin
      if Password'Length = 0 then
         return Extract_ZIP (Archive_Image, Entry_Name, Status);
      end if;

      return Extract_ZIP_External_Entry
        (Archive_Image, Entry_Name, Password, Status);
   end Extract_ZIP_Entry_Image;

   procedure Extract_Archive_File_Entry_To_File
     (Archive_Path : String;
      Entry_Name   : String;
      Output_Path  : String;
      Password     : String;
      Status       : out Status_Code)
   is
      Handled : Boolean := False;
   begin
      --  The streaming reader decrypts through the same bridge, so a password
      --  no longer forces the whole image.
      begin
         Zlib.ZIP_Streaming_Extraction.Extract_Entry_To_File
           (Archive_Path  => Archive_Path,
            Entry_Name    => Entry_Name,
            Output_Path   => Output_Path,
            Password      => Password,
            Extract_Image => Extract_ZIP_Entry_Image'Access,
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
              Seven_Kind, Seven_Meta);
         Write_Status  : Status_Code := Ok;
      begin
         if Seven_Handled then
            if Status = Ok then
               Write_File (Output_Path, Decoded, Write_Status);
               Status := Write_Status;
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
              Zlib.Seven_Zip_Container.Has_Archive_Signature (Image);
            Decoded : constant Byte_Array :=
              (if Is_7z
               then Extract_Seven_Zip (Image, Entry_Name, Password, Status)
               elsif Password'Length > 0
               then Extract_ZIP_External_Entry
                      (Image, Entry_Name, Password, Status)
               else Extract_ZIP (Image, Entry_Name, Status));
            Write_Status : Status_Code := Ok;
         begin
            if Status /= Ok then
               return;
            end if;

            Write_File (Output_Path, Decoded, Write_Status);
            Status := Write_Status;
         end;
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_Archive_File_Entry_To_File;

   --  Catalogue a native 7z from its file, reading only the regions a
   --  catalogue needs: the signature header, the next header, and the packed
   --  stream of an encoded header. Handled is False when the file is not a 7z,
   --  so the caller can try another container.
   --  Extract one entry of a native 7z from its file, reading the signature
   --  region, the header, and the packed streams of the folders involved --
   --  not the archive. Handled is False when this reader cannot take the file,
   --  so the caller falls back to whole-image extraction.
   Seven_Zip_Prefix_Scan : constant := 1024 * 1024;

   function Extract_Seven_Zip_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Password     : String;
      Handled      : out Boolean;
      Status       : out Status_Code;
      Kind         : out Seven_Zip_Entry_Kind;
      Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
      File  : SIO.File_Type;

      function Read_Region (First : Natural; Last : Natural) return Byte_Array
      is
      begin
         if Last < First then
            return Empty;
         end if;

         declare
            Window : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (64 * 1024);
            Buffer : Ada.Streams.Stream_Element_Array renames Window.Data.all;
            Storage : constant Heap_Bytes.Holder := Heap_Bytes.Create (First, Last);
            Result : Byte_Array renames Storage.Data.all;
            Filled : Natural := 0;
            Wanted : constant Natural := Last - First + 1;
            Final  : Ada.Streams.Stream_Element_Offset;
         begin
            SIO.Set_Index (File, SIO.Positive_Count (First + 1));
            while Filled < Wanted loop
               SIO.Read (File, Buffer, Final);
               exit when Final < Buffer'First;
               for I in Buffer'First .. Final loop
                  exit when Filled = Wanted;
                  Result (First + Filled) := Byte (Buffer (I));
                  Filled := Filled + 1;
               end loop;
            end loop;
            if Filled /= Wanted then
               return Empty;
            end if;
            return Result;
         end;
      end Read_Region;
   begin
      Handled := False;
      Status := Unsupported_Method;
      Kind := Seven_Zip_File_Entry;
      Metadata := No_Seven_Zip_Entry_Metadata;

      if not Zlib.Native_Files.Exists (Archive_Path) then
         return Empty;
      end if;

      Zlib.Native_Files.Open (File, SIO.In_File, Archive_Path, Form => "shared=no");

      declare
         File_Size : constant Natural := Natural (SIO.Size (File));
      begin
         if File_Size < 33 then
            SIO.Close (File);
            return Empty;
         end if;

         declare
            --  The signature may sit behind an SFX stub, so a bounded prefix is
            --  searched for it -- in windows, and not read whole.
            --
            --  How far this is willing to search is a megabyte. Reading that in
            --  one piece put a megabyte on the caller's stack before any work
            --  began, so extracting a single small member cost the width of the
            --  search rather than the size of what was being extracted, and a
            --  task with a megabyte to spend ran out on the first read.
            --
            --  What is kept afterwards is 33 bytes: the signature and the start
            --  header behind it, which is all any of this is read for.
            Scan_Window : constant := 64 * 1024;
            Scan_Limit  : constant Natural :=
              Natural'Min (File_Size, Seven_Zip_Prefix_Scan);

            function Signature_Offset return Natural;

            function Signature_Offset return Natural is
               First : Natural := 0;
            begin
               loop
                  declare
                     Last : constant Natural :=
                       Natural'Min (Scan_Limit, First + Scan_Window) - 1;
                     Chunk : constant Byte_Array := Read_Region (First, Last);
                     Found : Natural := 0;
                  begin
                     exit when Chunk'Length = 0;

                     --  Read_Region indexes by position in the file, so what
                     --  comes back is already the offset in the archive.
                     if Seven_Zip_Find_Signature (Chunk, Found) then
                        return Found;
                     end if;
                  end;

                  exit when First + Scan_Window >= Scan_Limit;

                  --  Overlap by the start header's length, so a signature lying
                  --  across a window boundary is still seen whole.
                  First := First + Scan_Window - 32;
               end loop;

               return File_Size;
            end Signature_Offset;

            Signature_At : constant Natural := Signature_Offset;
            Prefix : constant Byte_Array :=
              (if Signature_At + 32 < File_Size
               then Read_Region (Signature_At, Signature_At + 32)
               else Empty);
            F      : Natural := 0;
            Info   : Zlib.Seven_Zip_Container.Start_Header_Info;
         begin
            if Prefix'Length = 0
              or else not Seven_Zip_Find_Signature (Prefix, F)
              or else Prefix'Last - F + 1 < 33
            then
               SIO.Close (File);
               return Empty;
            end if;

            declare
               Base : constant Natural := F + 32;
               NHO  : constant Natural :=
                 Natural (Zlib.Seven_Zip_Numbers.U64_At (Prefix, F + 12));
               NHS  : constant Natural :=
                 Natural (Zlib.Seven_Zip_Numbers.U64_At (Prefix, F + 20));
            begin
               if NHS = 0 or else Base + NHO + NHS > File_Size then
                  SIO.Close (File);
                  return Empty;
               end if;

               Info :=
                 (Payload_First => Base,
                  Header_First  => Base + NHO,
                  Header_Last   => Base + NHO + NHS - 1,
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
                 Read_Region (Info.Header_First, Info.Header_Last);
            begin
               if Header'Length = 0 then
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
                       Metadata         => Metadata);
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
      Status       : out Status_Code) return Archive_Entry_Array
   is
      No   : constant Archive_Entry_Array (1 .. 0) :=
        [others => (others => <>)];
      File : SIO.File_Type;

      function Read_Region (First : Natural; Last : Natural) return Byte_Array
      is
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
      begin
         if Last < First then
            return Empty;
         end if;

         declare
            Buffer_Store : constant Heap_Bytes.Stream_Holder :=
              Heap_Bytes.Stream (Ada.Streams.Stream_Element_Offset (Last - First + 1));
            Buffer : Ada.Streams.Stream_Element_Array renames Buffer_Store.Data.all;
            Final  : Ada.Streams.Stream_Element_Offset;
            Storage : constant Heap_Bytes.Holder := Heap_Bytes.Create (First, Last);
            Result : Byte_Array renames Storage.Data.all;
         begin
            SIO.Set_Index (File, SIO.Positive_Count (First + 1));
            SIO.Read (File, Buffer, Final);
            if Final /= Buffer'Last then
               return Empty;
            end if;
            for I in Buffer'Range loop
               Result (First + Natural (I - Buffer'First)) := Byte (Buffer (I));
            end loop;
            return Result;
         end;
      end Read_Region;

      function Decode_LZMA_Listing_Header
        (Input         : Byte_Array;
         LZMA_Props    : Byte_Array;
         Expected_Size : Natural;
         Decode_Status : out Status_Code) return Byte_Array
      is
         Empty : constant Byte_Array (1 .. 0) := [others => 0];
         Props : Seven_Zip_LZMA_Props := [others => 0];
      begin
         if LZMA_Props'Length /= Props'Length then
            Decode_Status := Unsupported_Method;
            return Empty;
         end if;

         for Offset in 0 .. Props'Length - 1 loop
            Props (Props'First + Offset) :=
              LZMA_Props (LZMA_Props'First + Offset);
         end loop;

         return
           LZMA_Decode_Raw_Encoded_Header
             (Input, Props, Expected_Size, Decode_Status);
      end Decode_LZMA_Listing_Header;
   begin
      Handled := False;
      Status := Unsupported_Method;

      if not Zlib.Native_Files.Exists (Archive_Path) then
         return No;
      end if;

      Zlib.Native_Files.Open (File, SIO.In_File, Archive_Path, Form => "shared=no");

      declare
         File_Size : constant Natural := Natural (SIO.Size (File));
      begin
         if File_Size < 32 then
            SIO.Close (File);
            return No;
         end if;

         declare
            Signature : constant Byte_Array := Read_Region (0, 31);
         begin
            if Signature'Length /= 32
              or else Signature (0) /= 16#37#
              or else Signature (1) /= 16#7A#
            then
               SIO.Close (File);
               return No;
            end if;

            declare
               NHO : constant Natural :=
                 Natural (Zlib.Seven_Zip_Numbers.U64_At (Signature, 12));
               NHS : constant Natural :=
                 Natural (Zlib.Seven_Zip_Numbers.U64_At (Signature, 20));
            begin
               if NHS = 0 or else 32 + NHO + NHS > File_Size then
                  SIO.Close (File);
                  Handled := True;
                  Status := Invalid_Header;
                  return No;
               end if;

               declare
                  Next_Header : constant Byte_Array :=
                    Read_Region (32 + NHO, 32 + NHO + NHS - 1);
                  Listed      : constant Archive_Entry_Array :=
                    Zlib.Seven_Zip_Listing.List_From_Parts
                      (Signature                  => Signature,
                       Next_Header                => Next_Header,
                       Password                   => Password,
                       Decode_LZMA_Encoded_Header =>
                         Decode_LZMA_Listing_Header'Access,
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

   --  The cancel callback of an extraction its caller cannot cancel.
   function Never_Cancel return Boolean is (False);

   --  Extract_Archive_To_Directory with a cancel callback, polled once before
   --  each member.
   procedure Extract_Image_To_Directory
     (Archive_Image   : Byte_Array;
      Destination_Dir : String;
      Password        : String;
      Cancel          : not null access function return Boolean;
      Status          : out Status_Code)
   is
      Is_7z : constant Boolean :=
        Zlib.Seven_Zip_Container.Has_Archive_Signature (Archive_Image);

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

      function Extract_Seven_Zip_With_Password
        (Image       : Byte_Array;
         Entry_Name  : String;
         Password_In : String;
         Status      : out Status_Code) return Byte_Array
      is
      begin
         return Extract_Seven_Zip (Image, Entry_Name, Password_In, Status);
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
   begin
      if Destination_Dir'Length = 0 then
         Status := Output_File_Error;
         return;
      end if;

      Zlib.Archive_Directory_Extraction.Extract_To_Directory
        (Archive_Image       => Archive_Image,
         Destination_Dir     => Destination_Dir,
         Password            => Password,
         Is_Seven_Zip        => Is_7z,
         List_Seven_Zip      => List_Seven_Zip_With_Password'Access,
         List_ZIP            => List_ZIP_Entries'Access,
         Extract_Seven_Zip   => Extract_Seven_Zip_With_Password'Access,
         Extract_ZIP         => Extract_ZIP_With_Password'Access,
         Safe_Entry_Name     => Safe_Entry_Path'Access,
         Write_File          => Write_File'Access,
         Cancel              => Cancel,
         Status              => Status);
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_Image_To_Directory;

   procedure Extract_Archive_To_Directory
     (Archive_Image   : Byte_Array;
      Destination_Dir : String;
      Password        : String;
      Status          : out Status_Code) is
   begin
      Extract_Image_To_Directory
        (Archive_Image, Destination_Dir, Password, Never_Cancel'Access, Status);
   end Extract_Archive_To_Directory;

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
      Handled : Boolean := False;
   begin
      if Destination_Dir'Length = 0 then
         Status := Output_File_Error;
         return;
      end if;

      --  Prefer the seek-based ZIP reader: it streams each member from the
      --  archive file straight to its output file, so a large archive no
      --  longer has to fit in memory. It declines archives it cannot stream
      --  (encrypted members, or methods other than Stored and Deflate), and
      --  those fall back to whole-image extraction below.
      --  The streaming reader decrypts through the same bridge, so a password
      --  no longer forces the whole image.
      begin
         Zlib.ZIP_Streaming_Extraction.Extract_To_Directory
           (Archive_Path    => Archive_Path,
            Destination_Dir => Destination_Dir,
            Safe_Entry_Name => Safe_Entry_Path'Access,
            Password        => Password,
            Extract_Image   => Extract_ZIP_Entry_Image'Access,
            Cancel          => Cancel,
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
         All_Handled  : Boolean := True;
      begin
         if List_Handled and then List_Status = Ok then
            if not Archive_Directory_Extraction.Valid_Paths (Entries, Safe_Entry_Path'Access) then
               Status := Unsupported_Method;
               return;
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
                     --  A folder that cannot be made is an output failure.
                     begin
                        Zlib.Native_Files.Create_Path
                          (if Folder then Target
                           else Zlib.Native_Files.Containing_Directory (Target));
                     exception
                        when Storage_Error =>
                           raise;
                        when others =>
                           Status := Output_File_Error;
                           return;
                     end;

                     if not Folder then
                        declare
                           Entry_Handled : Boolean := False;
                           Entry_Kind    : Seven_Zip_Entry_Kind :=
                             Seven_Zip_File_Entry;
                           Entry_Meta    : Seven_Zip_Entry_Metadata;
                           Payload       : constant Byte_Array :=
                             Extract_Seven_Zip_File_Entry
                               (Archive_Path, Name, Password, Entry_Handled,
                                Status, Entry_Kind, Entry_Meta);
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

                           Write_File (Target, Payload, Write_Status);
                           if Write_Status /= Ok then
                              Status := Write_Status;
                              return;
                           end if;
                        end;
                     end if;
                  end;
               end;
            end loop;

            if All_Handled then
               Status := Ok;
               return;
            end if;
         end if;
      end;

      Zlib.Archive_Directory_Extraction.Extract_File_To_Directory
        (Archive_Path, Destination_Dir, Password, Read_File'Access,
         Extract_Image_To_Directory'Access, Cancel, Status);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Unsupported_Method;
   end Extract_Archive_File_To_Directory;

   function List_Archive_Entries
     (Archive_Image : Byte_Array;
      Password      : String;
      Status        : out Status_Code) return Archive_Entry_Array
   is
      Is_7z : constant Boolean :=
        Zlib.Seven_Zip_Container.Has_Archive_Signature (Archive_Image);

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
         Write_File'Access, Extract_Seven_Zip_File_Callback'Access, Status);
   end Extract_Seven_Zip_Stored_File;

   procedure Extract_Seven_Zip_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code) is
   begin
      Zlib.Seven_Zip_File_Extraction.Extract_File
        (Input_Path, Output_Path, Entry_Name, Read_File'Access,
         Write_File'Access, Extract_Seven_Zip_File_Callback'Access, Status);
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
         Write_File'Access, Extract_Seven_Zip_File_Callback'Access, Status);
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
           Dictionary_ID  => Compute_Adler32 (Dictionary));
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
      Output_File   : SIO.File_Type;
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
         Zlib.Native_Files.Create (Output_File, SIO.Out_File, Output_Path, Form => "shared=no");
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
                     Write_Produced (Output_File, Out_Buffer, Out_Last);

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
                     SIO.Close (Output_File);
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
         Write_Produced (Output_File, Out_Buffer, Out_Last);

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
      SIO.Close (Output_File);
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
         if SIO.Is_Open (Output_File) then
            SIO.Close (Output_File);
         end if;

      when Status_Error =>
         Status := Unexpected_End_Of_Input;
         if Is_Open (Filter) then
            Close (Filter, Ignore_Error => True);
         end if;
         if SIO.Is_Open (Input_File) then
            SIO.Close (Input_File);
         end if;
         if SIO.Is_Open (Output_File) then
            SIO.Close (Output_File);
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
         if SIO.Is_Open (Output_File) then
            SIO.Close (Output_File);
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
      Status         : out Status_Code)
   is
      Input_File    : SIO.File_Type;
      Output_File   : SIO.File_Type;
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
         when others =>
            Status := Input_File_Error;
            return;
      end;

      begin
         Zlib.Native_Files.Create (Output_File, SIO.Out_File, Output_Path, Form => "shared=no");
      exception
         when others =>
            if SIO.Is_Open (Input_File) then
               SIO.Close (Input_File);
            end if;
            Status := Output_File_Error;
            return;
      end;

      Deflate_Init (Filter, Header, Mode);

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
                     Write_Produced (Output_File, Out_Buffer, Out_Last);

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
         Write_Produced (Output_File, Out_Buffer, Out_Last);

         if Produced (Out_Buffer, Out_Last) > 0 then
            Made_Progress := True;
         end if;

         if not Compress_Stream_End (Filter) and then not Made_Progress then
            raise Status_Error;
         end if;
      end loop;

      Compress_Close (Filter, Ignore_Error => True);
      SIO.Close (Input_File);
      SIO.Close (Output_File);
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
         if SIO.Is_Open (Output_File) then
            SIO.Close (Output_File);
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
         if SIO.Is_Open (Output_File) then
            SIO.Close (Output_File);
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
      Input_Status  : Status_Code;
      Output_Status : Status_Code;
      Input         : constant Byte_Array :=
        Read_File (Input_Path, Input_Status);
   begin
      if Input_Status /= Ok then
         Status := Input_Status;
         return;
      end if;

      declare
         Output : constant Byte_Array := Deflate_Stored (Input, Status);
      begin
         if Status /= Ok then
            return;
         end if;

         Write_File (Output_Path, Output, Output_Status);
         Status := Output_Status;
      end;
   end Deflate_Stored_File;

   procedure Deflate_Fixed_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code)
   is
      Input_Status  : Status_Code;
      Output_Status : Status_Code;
      Input         : constant Byte_Array :=
        Read_File (Input_Path, Input_Status);
   begin
      if Input_Status /= Ok then
         Status := Input_Status;
         return;
      end if;

      declare
         Output : constant Byte_Array := Deflate_Fixed (Input, Status);
      begin
         if Status /= Ok then
            return;
         end if;

         Write_File (Output_Path, Output, Output_Status);
         Status := Output_Status;
      end;
   end Deflate_Fixed_File;

   procedure Deflate_Dynamic_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code)
   is
      Input_Status  : Status_Code;
      Output_Status : Status_Code;
      Input         : constant Byte_Array :=
        Read_File (Input_Path, Input_Status);
   begin
      if Input_Status /= Ok then
         Status := Input_Status;
         return;
      end if;

      declare
         Output : constant Byte_Array := Deflate_Dynamic (Input, Status);
      begin
         if Status /= Ok then
            return;
         end if;

         Write_File (Output_Path, Output, Output_Status);
         Status := Output_Status;
      end;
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
      Input_Status  : Status_Code;
      Output_Status : Status_Code;
      Input         : constant Byte_Array :=
        Read_File (Input_Path, Input_Status);
   begin
      if Input_Status /= Ok then
         Status := Input_Status;
         return;
      end if;

      declare
         Archive : constant Byte_Array := ZIP (Input, Entry_Name, Mode, Status);
      begin
         if Status /= Ok then
            return;
         end if;

         Write_File (Output_Path, Archive, Output_Status);
         Status := Output_Status;
      end;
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
      Input_Status  : Status_Code;
      Output_Status : Status_Code;
   begin
      --  With nothing to add to the header, the streaming encoder emits the
      --  same deterministic minimal gzip stream byte for byte, so prefer it:
      --  it keeps working memory independent of the input size instead of
      --  reading the whole file. Requested metadata still needs the buffered
      --  path, because the streaming encoder emits a minimal header only.
      if Metadata = No_GZip_Metadata then
         GZip_File_Streaming
           (Input_Path  => Input_Path,
            Output_Path => Output_Path,
            Mode        => Mode_For_Level (Level),
            Status      => Status);
         return;
      end if;

      declare
         Input : constant Byte_Array := Read_File (Input_Path, Input_Status);
      begin
         if Input_Status /= Ok then
            Status := Input_Status;
            return;
         end if;

         declare
            Output : constant Byte_Array :=
              GZip (Input, Level, Metadata, Status);
         begin
            if Status /= Ok then
               return;
            end if;

            Write_File (Output_Path, Output, Output_Status);
            Status := Output_Status;
         end;
      end;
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
      Input_Status  : Status_Code;
      Output_Status : Status_Code;
   begin
      --  See the Level-based overload above: with no metadata to emit, the
      --  streaming encoder produces the same bytes without reading the whole
      --  input into memory.
      if Metadata = No_GZip_Metadata then
         GZip_File_Streaming
           (Input_Path  => Input_Path,
            Output_Path => Output_Path,
            Mode        => Mode,
            Status      => Status);
         return;
      end if;

      declare
         Input : constant Byte_Array := Read_File (Input_Path, Input_Status);
      begin
         if Input_Status /= Ok then
            Status := Input_Status;
            return;
         end if;

         declare
            Output : constant Byte_Array :=
              GZip (Input, Mode, Metadata, Status);
         begin
            if Status /= Ok then
               return;
            end if;

            Write_File (Output_Path, Output, Output_Status);
            Status := Output_Status;
         end;
      end;
   end GZip_File;

   procedure GZip_File_Members
     (Input_Paths : Text_Array;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code)
   is
      Output        : Byte_Vectors.Vector;
      Read_Status   : Status_Code := Ok;
      Member_Status : Status_Code := Ok;
      Write_Status  : Status_Code := Ok;
   begin
      if Input_Paths'Length = 0 then
         Status := Unsupported_Method;
         return;
      end if;

      for I in Input_Paths'Range loop
         declare
            Input : constant Byte_Array :=
              Read_File (US.To_String (Input_Paths (I)), Read_Status);
         begin
            if Read_Status /= Ok then
               Status := Read_Status;
               return;
            end if;

            declare
               Member : constant Byte_Array := GZip (Input, Mode, Member_Status);
            begin
               if Member_Status /= Ok then
                  Status := Member_Status;
                  return;
               end if;
               Append_Bytes (Output, Member);
            end;
         end;
      end loop;

      Write_File (Output_Path, To_Byte_Array (Output), Write_Status);
      Status := Write_Status;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
      when others =>
         Status := Output_File_Error;
   end GZip_File_Members;

end Zlib;
