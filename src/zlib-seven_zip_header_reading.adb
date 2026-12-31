with Zlib.Seven_Zip_External;
with Zlib.Seven_Zip_Digests;
with Zlib.Heap_Bytes;
with Ada.Streams;
with CryptoLib.Checksums;
with Zlib.LZMA_Properties;
with Zlib.Seven_Zip_AES;
with Zlib.Seven_Zip_Numbers;

package body Zlib.Seven_Zip_Header_Reading is
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Zlib.Seven_Zip_Methods.Seven_Zip_Coder_Method;

   Empty : constant Byte_Array (1 .. 0) := [others => 0];

   function Read_Number
     (Data  : Byte_Array;
      Pos   : in out Natural;
      Last  : Natural;
      Value : out Interfaces.Unsigned_64) return Boolean
      renames Zlib.Seven_Zip_Numbers.Read_Number;

   function Read_Byte
     (Data : Byte_Array;
      Pos  : in out Natural;
      Last : Natural;
      B    : out Byte) return Boolean
      renames Zlib.Seven_Zip_Container.Read_Byte;

   function Expect_Byte
     (Data     : Byte_Array;
      Pos      : in out Natural;
      Last     : Natural;
      Expected : Byte) return Boolean
      renames Zlib.Seven_Zip_Container.Expect_Byte;

   function Has_Bytes
     (Pos   : Natural;
      Last  : Natural;
      Count : Natural) return Boolean is
     (Zlib.Seven_Zip_Container.Has_Bytes (Pos, Last, Count))
     with SPARK_Mode => On;

   function U32_At
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_32
      renames Zlib.Seven_Zip_Numbers.U32_At;

   function Valid_PPMd_Props
     (Order  : Natural;
      Memory : Interfaces.Unsigned_32) return Boolean
     with SPARK_Mode => On
   is
   begin
      return Order in 2 .. 64
        and then Memory >= 2 ** 11
        and then Memory <= Interfaces.Unsigned_32'Last - 36;
   end Valid_PPMd_Props;

   function Compute_CRC32 (Data : Byte_Array) return Interfaces.Unsigned_32 is
      State : CryptoLib.Checksums.CRC32_State;
   begin
      CryptoLib.Checksums.CRC32_Reset (State);
      for B of Data loop
         CryptoLib.Checksums.CRC32_Update (State, Ada.Streams.Stream_Element (B));
      end loop;
      return CryptoLib.Checksums.CRC32_Value (State);
   end Compute_CRC32;

   function Parse_AES_Properties
     (Data     : Byte_Array;
      Pos      : in out Natural;
      Last     : Natural;
      Cycles   : out Natural;
      Salt_Len : out Natural;
      IV_Len   : out Natural;
      Salt     : out Byte_Array;
      IV       : out Byte_Array) return Boolean
   is
      Prop_Size : Interfaces.Unsigned_64 := 0;
   begin
      Cycles := 0;
      Salt_Len := 0;
      IV_Len := 0;
      Salt := [others => 0];
      IV := [others => 0];

      if not Read_Number (Data, Pos, Last, Prop_Size)
        or else Prop_Size < 1
        or else Prop_Size > Interfaces.Unsigned_64 (Natural'Last)
        or else not Has_Bytes (Pos, Last, Natural (Prop_Size))
      then
         return False;
      end if;

      declare
         PB_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Natural (Prop_Size));
         PB : Byte_Array renames PB_Store.Data.all;
         B0, B1, P : Natural := 0;
      begin
         for J in PB'Range loop
            PB (J) := Data (Pos);
            Pos := Pos + 1;
         end loop;

         B0 := Natural (PB (1));
         Cycles := B0 mod 64;
         if (B0 / 64) /= 0 and then PB'Length >= 2 then
            B1 := Natural (PB (2));
            P := 3;
         else
            P := 2;
         end if;

         Salt_Len := ((B0 / 128) mod 2) + (B1 / 16);
         IV_Len := ((B0 / 64) mod 2) + (B1 mod 16);
         if Salt_Len > Salt'Length
           or else IV_Len > IV'Length
           or else PB'Length < (P - 1) + Salt_Len + IV_Len
         then
            return False;
         end if;

         for J in 1 .. Salt_Len loop
            Salt (J) := PB (P + J - 1);
         end loop;
         for J in 1 .. IV_Len loop
            IV (J) := PB (P + Salt_Len + J - 1);
         end loop;
      end;

      return True;
   end Parse_AES_Properties;

   --  The packed stream an encoded header names is the only part of the
   --  archive outside the header itself that decoding needs. Fetch_Packed
   --  supplies it when the caller does not hold the archive.
   function Packed_Slice
     (Archive_Image : Byte_Array;
      Fetch_Packed  : access function
        (First, Last : Interfaces.Unsigned_64) return Byte_Array;
      First, Last   : Interfaces.Unsigned_64) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];
   begin
      if Last < First then
         return Empty;
      elsif Fetch_Packed = null then
         return Archive_Image (Natural (First) .. Natural (Last));
      else
         return Fetch_Packed (First, Last);
      end if;
   end Packed_Slice;

   procedure Read_Check
     (Data : Byte_Array; P : in out Natural; Last : Natural; Check : out Seven_Zip_Digests.Digest)
   is
      Values : Seven_Zip_Digests.Checks.Vector;
   begin
      Check := (others => <>);
      if P <= Last and then Data (P) = 16#0A# then
         P := P + 1;
         Seven_Zip_Digests.Read (Data (Data'First .. Last), P, 1, Values);
         Check := Values.Element (1);
      end if;
   end Read_Check;

   function Decode_AES_Header
     (Archive_Image : Byte_Array;
      Password      : String;
      Info          : Zlib.Seven_Zip_Container.Start_Header_Info;
      Decode        : not null access function
        (Input          : Byte_Array;
         Method         : Zlib.Seven_Zip_Methods.Seven_Zip_Coder_Method;
         LZMA_Props     : Byte_Array;
         Expected_Size  : Natural;
         Delta_Distance : Positive;
         PPMd_Order     : Natural;
         PPMd_Memory    : Interfaces.Unsigned_32;
         Status         : out Status_Code) return Byte_Array;
      Fetch_Packed  : access function
        (First, Last : Interfaces.Unsigned_64) return Byte_Array;
      Pack_Pos_Out  : out Interfaces.Unsigned_64;
      Status        : out Status_Code) return Byte_Array
   is
      P         : Natural := Info.Header_First;
      V         : Interfaces.Unsigned_64 := 0;
      B         : Byte := 0;
      Pack_Pos  : Interfaces.Unsigned_64 := 0;
      Pack_Size : Interfaces.Unsigned_64 := 0;
      HC_Size   : Interfaces.Unsigned_64 := 0;
      Hdr_Size  : Interfaces.Unsigned_64 := 0;
      Cycles    : Natural := 0;
      Salt_Len  : Natural := 0;
      IV_Len    : Natural := 0;
      Salt      : Byte_Array (1 .. 16) := [others => 0];
      IV        : Byte_Array (1 .. 16) := [others => 0];
      LZMA_P    : LZMA_Props := [others => 0];
      Num_Coders : Natural := 0;
      Pack_CRC, Unpack_CRC : Seven_Zip_Digests.Digest;
   begin
      Pack_Pos_Out := 0;
      Status := Unsupported_Method;

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#17#) then
         return Empty;
      end if;
      if P <= Info.Header_Last and then Archive_Image (P) = 16#04# then
         P := P + 1;
      end if;

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#06#)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, Pack_Pos)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, V)
        or else V /= 1
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#09#)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, Pack_Size)
      then
         return Empty;
      end if;

      Read_Check (Archive_Image, P, Info.Header_Last, Pack_CRC);

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 0)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#07#)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#0B#)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, V)
        or else V /= 1
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 0)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, V)
        or else V not in 1 | 2
      then
         return Empty;
      end if;
      Num_Coders := Natural (V);

      if not Read_Byte (Archive_Image, P, Info.Header_Last, B)
        or else (B and 16#0F#) /= 4
        or else (B and 16#20#) = 0
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#06#)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#F1#)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#07#)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#01#)
        or else not Parse_AES_Properties
          (Archive_Image, P, Info.Header_Last, Cycles, Salt_Len, IV_Len, Salt, IV)
      then
         return Empty;
      end if;

      if Num_Coders = 2 then
         if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#23#)
           or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#03#)
           or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#01#)
           or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#01#)
           or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 5)
         then
            return Empty;
         end if;

         for J in LZMA_P'Range loop
            if not Read_Byte (Archive_Image, P, Info.Header_Last, LZMA_P (J)) then
               return Empty;
            end if;
         end loop;
         if not Zlib.LZMA_Properties.Valid_Props (LZMA_P (1)) then
            return Empty;
         end if;

         if not Read_Number (Archive_Image, P, Info.Header_Last, V)
           or else V /= 1
           or else not Read_Number (Archive_Image, P, Info.Header_Last, V)
           or else V /= 0
         then
            return Empty;
         end if;
      end if;

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#0C#)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, HC_Size)
      then
         return Empty;
      end if;
      if Num_Coders = 2 then
         if not Read_Number (Archive_Image, P, Info.Header_Last, Hdr_Size) then
            return Empty;
         end if;
      else
         Hdr_Size := HC_Size;
      end if;

      Read_Check (Archive_Image, P, Info.Header_Last, Unpack_CRC);

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 0)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 0)
      then
         return Empty;
      end if;

      if Pack_Size > Interfaces.Unsigned_64 (Natural'Last)
        or else Pack_Pos > Info.Payload_Count
        or else Pack_Size > Info.Payload_Count - Pack_Pos
        or else Natural (Pack_Size) mod 16 /= 0
        or else Natural (Pack_Size) = 0
      then
         return Empty;
      end if;

      --  Reaching here means the header really is AES-encrypted, so a missing
      --  password is a missing password. Kept apart from the structural tests
      --  above, which are about a malformed header and must stay
      --  Unsupported_Method.
      if Password'Length = 0 then
         Status := Password_Required;
         return Empty;
      end if;

      Pack_Pos_Out := Pack_Pos;
      declare
         Enc_First : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Info.Payload_First) + Pack_Pos;
         Enc       : constant Byte_Array :=
           Packed_Slice
             (Archive_Image, Fetch_Packed, Enc_First,
              Enc_First + Pack_Size - 1);
         Key       : constant Byte_Array :=
           Zlib.Seven_Zip_AES.Derive_Key (Password, Salt (1 .. Salt_Len), Cycles);
         Dec       : constant Byte_Array := Zlib.Seven_Zip_AES.Decrypt_CBC (Key, IV, Enc);
         Local     : Status_Code := Ok;
      begin
         if Pack_CRC.Defined and then Compute_CRC32 (Enc) /= Pack_CRC.Value then
            Status := Invalid_Checksum;
            return Empty;
         end if;
         if Natural (HC_Size) > Dec'Length then
            return Empty;
         end if;

         declare
            --  Borrow the decrypted header without a header-sized stack copy.
            Trunc : Byte_Array renames
              Dec (Dec'First .. Dec'First + Natural (HC_Size) - 1);
            Plain : constant Byte_Array :=
              Decode
                (Trunc,
                 (if Num_Coders = 2
                  then Zlib.Seven_Zip_Methods.Seven_Zip_LZMA_Method
                  else Zlib.Seven_Zip_Methods.Seven_Zip_Copy),
                 LZMA_P, Natural (Hdr_Size), 1, 0, 0, Local);
         begin
            if Local = Insufficient_Memory then
               Status := Local;
               return Empty;
            elsif Local /= Ok or else Plain'Length /= Hdr_Size
              or else (Unpack_CRC.Defined and then Compute_CRC32 (Plain) /= Unpack_CRC.Value)
            then
               --  The header decrypted under this password into something
               --  that is not a header. With no MAC in the format that means
               --  the password, as far as anything here can tell.
               Status := Invalid_Password;
               return Empty;
            end if;
            Status := Ok;
            return Plain;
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
   end Decode_AES_Header;

   function Decode_Generic_Header
     (Archive_Image : Byte_Array;
      Info          : Zlib.Seven_Zip_Container.Start_Header_Info;
      Decode        : not null access function
        (Input          : Byte_Array;
         Method         : Zlib.Seven_Zip_Methods.Seven_Zip_Coder_Method;
         LZMA_Props     : Byte_Array;
         Expected_Size  : Natural;
         Delta_Distance : Positive;
         PPMd_Order     : Natural;
         PPMd_Memory    : Interfaces.Unsigned_32;
         Status         : out Status_Code) return Byte_Array;
      Fetch_Packed  : access function
        (First, Last : Interfaces.Unsigned_64) return Byte_Array;
      Pack_Pos_Out  : out Interfaces.Unsigned_64;
      Status        : out Status_Code) return Byte_Array
   is
      use Zlib.Seven_Zip_Methods;

      P             : Natural := Info.Header_First;
      V             : Interfaces.Unsigned_64 := 0;
      B             : Byte := 0;
      Pack_Pos      : Interfaces.Unsigned_64 := 0;
      Pack_Size     : Interfaces.Unsigned_64 := 0;
      Pack_CRC, Unpack_CRC : Seven_Zip_Digests.Digest;
      Method        : Seven_Zip_Coder_Method := Seven_Zip_Copy;
      Delta_Distance : Positive := 1;
      PPMd_Order    : Natural := 0;
      PPMd_Memory   : Interfaces.Unsigned_32 := 0;
      LZMA_P        : LZMA_Props :=
        LZMA_Props
          (Zlib.LZMA_Properties.Default_Dict_Properties
             (Zlib.LZMA_Properties.Default_Props));
      Unpack_Size   : Interfaces.Unsigned_64 := 0;
   begin
      Pack_Pos_Out := 0;
      Status := Unsupported_Method;

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#17#) then
         return Empty;
      end if;
      if P <= Info.Header_Last and then Archive_Image (P) = 16#04# then
         P := P + 1;
      end if;

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#06#)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, Pack_Pos)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, V)
        or else V /= 1
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#09#)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, Pack_Size)
      then
         return Empty;
      end if;

      Read_Check (Archive_Image, P, Info.Header_Last, Pack_CRC);

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 0)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#07#)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#0B#)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, V)
        or else V /= 1
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 0)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, V)
        or else V /= 1
        or else not Read_Byte (Archive_Image, P, Info.Header_Last, B)
      then
         return Empty;
      end if;

      if B = 1 then
         if not Expect_Byte (Archive_Image, P, Info.Header_Last, 0) then
            return Empty;
         end if;
         Method := Seven_Zip_Copy;
      elsif B = 3 then
         if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#04#)
           or else not Read_Byte (Archive_Image, P, Info.Header_Last, B)
         then
            return Empty;
         end if;

         if B = 16#01# then
            if not Read_Byte (Archive_Image, P, Info.Header_Last, B) or else B not in 8 .. 9 then
               return Empty;
            end if;
            Method := (if B = 8 then Seven_Zip_Deflate_Method else Seven_Zip_Deflate64_Method);
         elsif B = 16#02# then
            if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#02#) then
               return Empty;
            end if;
            Method := Seven_Zip_BZip2_Method;
         else
            return Empty;
         end if;
      elsif B = 16#23# then
         if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#03#)
           or else not Read_Byte (Archive_Image, P, Info.Header_Last, B)
         then
            return Empty;
         end if;

         if B = 16#01# then
            if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#01#)
              or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 5)
            then
               return Empty;
            end if;

            for J in LZMA_P'Range loop
               if not Read_Byte (Archive_Image, P, Info.Header_Last, LZMA_P (J)) then
                  return Empty;
               end if;
            end loop;
            if not Zlib.LZMA_Properties.Valid_Props (LZMA_P (1)) then
               return Empty;
            end if;
            Method := Seven_Zip_LZMA_Method;
         elsif B = 16#04# then
            if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#01#)
              or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 5)
              or else not Read_Byte (Archive_Image, P, Info.Header_Last, B)
              or else not Has_Bytes (P, Info.Header_Last, 4)
            then
               return Empty;
            end if;

            PPMd_Order := Natural (B);
            PPMd_Memory := U32_At (Archive_Image, P);
            if not Valid_PPMd_Props (PPMd_Order, PPMd_Memory) then
               return Empty;
            end if;
            P := P + 4;
            Method := Seven_Zip_PPMd_Method;
         else
            return Empty;
         end if;
      elsif B = 16#21# then
         if not Read_Byte (Archive_Image, P, Info.Header_Last, B) then
            return Empty;
         end if;

         if B = 16#21# then
            if not Expect_Byte (Archive_Image, P, Info.Header_Last, 1)
              or else not Read_Byte (Archive_Image, P, Info.Header_Last, B)
              or else B > 40
            then
               return Empty;
            end if;
            Method := Seven_Zip_LZMA2_Method;
         elsif B = 16#03# then
            if not Expect_Byte (Archive_Image, P, Info.Header_Last, 1)
              or else not Read_Byte (Archive_Image, P, Info.Header_Last, B)
            then
               return Empty;
            end if;
            Delta_Distance := Natural (B) + 1;
            Method := Seven_Zip_Delta_Method;
         else
            return Empty;
         end if;
      else
         return Empty;
      end if;

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 16#0C#)
        or else not Read_Number (Archive_Image, P, Info.Header_Last, Unpack_Size)
      then
         return Empty;
      end if;

      Read_Check (Archive_Image, P, Info.Header_Last, Unpack_CRC);

      if not Expect_Byte (Archive_Image, P, Info.Header_Last, 0)
        or else not Expect_Byte (Archive_Image, P, Info.Header_Last, 0)
      then
         return Empty;
      end if;

      if P /= Info.Header_Last + 1
        or else Pack_Size > Interfaces.Unsigned_64 (Natural'Last)
        or else Unpack_Size > Interfaces.Unsigned_64 (Natural'Last)
        or else Pack_Pos > Info.Payload_Count
        or else Pack_Size > Info.Payload_Count - Pack_Pos
      then
         return Empty;
      end if;

      Pack_Pos_Out := Pack_Pos;
      declare
         Enc_First : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Info.Payload_First) + Pack_Pos;
         Enc_Size  : constant Natural := Natural (Pack_Size);
         Enc_Last  : constant Interfaces.Unsigned_64 :=
           (if Enc_Size = 0 then Enc_First - 1 else Enc_First + Interfaces.Unsigned_64 (Enc_Size) - 1);
         Encoded   : constant Byte_Array :=
           Packed_Slice (Archive_Image, Fetch_Packed, Enc_First, Enc_Last);
         Local     : Status_Code := Ok;
         Decoded   : constant Byte_Array :=
           Decode
             (Encoded, Method, LZMA_P, Natural (Unpack_Size), Delta_Distance,
              PPMd_Order, PPMd_Memory, Local);
      begin
         if Pack_CRC.Defined and then Compute_CRC32 (Encoded) /= Pack_CRC.Value then
            Status := Invalid_Checksum;
            return Empty;
         end if;

         if Local /= Ok then
            Status := Local;
            return Empty;
         end if;

         if Decoded'Length /= Natural (Unpack_Size)
           or else (Unpack_CRC.Defined and then Compute_CRC32 (Decoded) /= Unpack_CRC.Value)
         then
            Status := Invalid_Checksum;
            return Empty;
         end if;

         Status := Ok;
         return Decoded;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Unsupported_Method;
         return Empty;
   end Decode_Generic_Header;

   function Decode_Encoded_Header
     (Archive_Image : Byte_Array;
      Password      : String;
      Info          : Zlib.Seven_Zip_Container.Start_Header_Info;
      Decode        : not null access function
        (Input          : Byte_Array;
         Method         : Zlib.Seven_Zip_Methods.Seven_Zip_Coder_Method;
         LZMA_Props     : Byte_Array;
         Expected_Size  : Natural;
         Delta_Distance : Positive;
         PPMd_Order     : Natural;
         PPMd_Memory    : Interfaces.Unsigned_32;
         Status         : out Status_Code) return Byte_Array;
      Fetch_Packed  : access function
        (First, Last : Interfaces.Unsigned_64) return Byte_Array := null;
      Pack_Pos      : out Interfaces.Unsigned_64;
      Status        : out Status_Code) return Byte_Array
   is
      AES_Status     : Status_Code := Ok;
      AES_Pack_Pos   : Interfaces.Unsigned_64 := 0;
      AES_Header     : constant Byte_Array :=
        Decode_AES_Header
          (Archive_Image, Password, Info, Decode, Fetch_Packed, AES_Pack_Pos,
           AES_Status);
      Generic_Status : Status_Code := Ok;
      Generic_Pos    : Interfaces.Unsigned_64 := 0;
      Generic_Header : constant Byte_Array :=
        (if AES_Status in Ok | Insufficient_Memory
         then Empty
         else Decode_Generic_Header
           (Archive_Image, Info, Decode, Fetch_Packed, Generic_Pos,
            Generic_Status));

      function Normalize (Data : Byte_Array) return Byte_Array is
      begin
         if Data'Length /= 0 and then Data (Data'First) = 4 then
            --  Some encoders start directly with kMainStreamsInfo.
            return Result : Byte_Array (1 .. Data'Length + 1) do
               Result (1) := 1;
               Result (2 .. Result'Last) := Data;
            end return;
         end if;
         return Data;
      end Normalize;
   begin
      if AES_Status = Ok then
         Pack_Pos := AES_Pack_Pos;
         Status := Ok;
         return Normalize (AES_Header);
      end if;

      --  Preserve actionable errors from the encrypted header reader.
      if AES_Status in Password_Required | Invalid_Password | Invalid_Checksum | Insufficient_Memory then
         Pack_Pos := AES_Pack_Pos;
         Status := AES_Status;
         return Empty;
      end if;

      if Generic_Status = Unsupported_Method then
         declare
            subtype Offset is Interfaces.Unsigned_64;
            function Fetch (First, Last : Offset) return Byte_Array is
              (Packed_Slice (Archive_Image, Fetch_Packed, First, Last));
            Start, Length : Offset;
            Local : Status_Code;
            Header : constant Byte_Array := Seven_Zip_External.Expand
              (Archive_Image (Info.Header_First .. Info.Header_Last), Offset (Info.Payload_First),
               Info.Payload_Count, Password, Fetch'Access, Start, Length, Local, Encoded => True);
         begin
            if Local in Ok | Invalid_Checksum | Password_Required | Invalid_Password | Insufficient_Memory then
               Pack_Pos := Start;
               Status := Local;
               return Normalize (Header);
            end if;
         end;
      end if;
      Pack_Pos := Generic_Pos;
      Status := Generic_Status;
      return Normalize (Generic_Header);
   end Decode_Encoded_Header;

end Zlib.Seven_Zip_Header_Reading;
