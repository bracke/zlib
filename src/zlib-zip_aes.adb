with CryptoLib.Random;
with Zlib.Heap_Bytes;
with Ada.Streams;
with CryptoLib.Ciphers;
with CryptoLib.Errors;
with CryptoLib.Macs;

package body Zlib.Zip_AES is

   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Ada.Streams.Stream_Element_Offset;
   use type CryptoLib.Errors.Status;

   --  WinZip-AES fixed lengths: a 10-byte truncated HMAC-SHA1 trailer and a
   --  2-byte password verifier, independent of the strength.
   Authentication_Length : constant := 10;
   Verifier_Length       : constant := 2;

   ---------------------------------------------------------------------------
   --  Little-endian readers over an in-memory window. The root body's
   --  ZIP_U*_At helpers are not visible to a child package.
   ---------------------------------------------------------------------------

   function U16 (Bytes : Byte_Array; Pos : Natural) return Interfaces.Unsigned_16
   is
   begin
      return Interfaces.Unsigned_16 (Bytes (Pos))
        or Interfaces.Shift_Left (Interfaces.Unsigned_16 (Bytes (Pos + 1)), 8);
   end U16;

   ---------------------------------------------------------------------------
   --  Byte_Array <-> Stream_Element_Array bridges for the cryptolib calls.
   ---------------------------------------------------------------------------

   function To_Stream
     (Bytes : Byte_Array) return Ada.Streams.Stream_Element_Array
   is
      Result_Store : constant Heap_Bytes.Stream_Holder :=
        Heap_Bytes.Stream (Ada.Streams.Stream_Element_Offset (Bytes'Length));
      Result : Ada.Streams.Stream_Element_Array renames Result_Store.Data.all;
   begin
      for Index in Bytes'Range loop
         Result (Ada.Streams.Stream_Element_Offset (Index - Bytes'First + 1)) :=
           Ada.Streams.Stream_Element (Bytes (Index));
      end loop;
      return Result;
   end To_Stream;

   function To_Bytes
     (Bytes : Ada.Streams.Stream_Element_Array) return Byte_Array
   is
      Result_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Natural (Bytes'Length));
      Result : Byte_Array renames Result_Store.Data.all;
   begin
      for Index in Result'Range loop
         Result (Index) :=
           Byte
             (Bytes
                (Bytes'First
                 + Ada.Streams.Stream_Element_Offset (Index - Result'First)));
      end loop;
      return Result;
   end To_Bytes;

   function Password_Stream
     (Password : String) return Ada.Streams.Stream_Element_Array
   is
      Result_Store : constant Heap_Bytes.Stream_Holder :=
        Heap_Bytes.Stream (Ada.Streams.Stream_Element_Offset (Password'Length));
      Result : Ada.Streams.Stream_Element_Array renames Result_Store.Data.all;
   begin
      for Index in Password'Range loop
         Result
           (Ada.Streams.Stream_Element_Offset (Index - Password'First + 1)) :=
             Ada.Streams.Stream_Element (Character'Pos (Password (Index)));
      end loop;
      return Result;
   end Password_Stream;

   ---------------------------------------------------------------------------
   --  Strength-derived sizes and the cryptolib algorithm name.
   ---------------------------------------------------------------------------

   function Salt_Length (Strength : Natural) return Natural is
   begin
      case Strength is
         when 1 => return 8;
         when 2 => return 12;
         when 3 => return 16;
         when others => return 0;
      end case;
   end Salt_Length;

   function Key_Length (Strength : Natural) return Natural is
   begin
      case Strength is
         when 1 => return 16;
         when 2 => return 24;
         when 3 => return 32;
         when others => return 0;
      end case;
   end Key_Length;

   function Algorithm (Strength : Natural) return String is
   begin
      case Strength is
         when 1 => return "aes128";
         when 2 => return "aes192";
         when 3 => return "aes256";
         when others => return "";
      end case;
   end Algorithm;

   ---------------------------------------------------------------------------
   --  Extra-field parsing.
   ---------------------------------------------------------------------------

   function Parse_Extra
     (Bytes  : Byte_Array;
      Offset : Natural;
      Length : Natural) return AES_Params
   is
      Cursor : Natural := Offset;
      Result : AES_Params;

      function In_Range (Pos : Natural; Count : Natural) return Boolean is
        (Pos >= Bytes'First
         and then Count <= Bytes'Last - Pos + 1);
   begin
      if Length = 0 then
         return Result;
      end if;

      while Cursor < Offset + Length loop
         if not In_Range (Cursor, 4) then
            Result.Valid := False;
            return Result;
         end if;

         declare
            Header_Id : constant Interfaces.Unsigned_16 := U16 (Bytes, Cursor);
            Data_Len  : constant Natural := Natural (U16 (Bytes, Cursor + 2));
            Data_Off  : constant Natural := Cursor + 4;
         begin
            if Data_Off > Offset + Length
              or else Data_Len > Offset + Length - Data_Off
            then
               Result.Valid := False;
               return Result;
            elsif Header_Id = 16#9901# then
               Result.Present := True;
               if Data_Len < 7
                 or else not In_Range (Data_Off, 7)
                 or else Character'Val (Natural (Bytes (Data_Off + 2))) /= 'A'
                 or else Character'Val (Natural (Bytes (Data_Off + 3))) /= 'E'
               then
                  Result.Valid := False;
                  return Result;
               end if;

               Result.Version := Natural (U16 (Bytes, Data_Off));
               Result.Strength := Natural (Bytes (Data_Off + 4));
               Result.Actual_Method := U16 (Bytes, Data_Off + 5);
               Result.Valid :=
                 Result.Version in 1 | 2
                 and then Result.Strength in 1 | 2 | 3;
               return Result;
            end if;
            Cursor := Data_Off + Data_Len;
         end;
      end loop;
      return Result;
   end Parse_Extra;

   ---------------------------------------------------------------------------
   --  Payload decryption.
   ---------------------------------------------------------------------------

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

   procedure Next_Block
     (Cipher : in out CryptoLib.Ciphers.Cipher_State; Stream : in out Ada.Streams.Stream_Element_Array;
      Counter : in out Interfaces.Unsigned_64)
   is
      use Ada.Streams;
      use type Interfaces.Unsigned_64;
      Block : Stream_Element_Array (1 .. 16);
      V : Interfaces.Unsigned_64;
   begin
      --  WinZip counts in little-endian order. Cancel CBC chaining
      --  with the previous output to encrypt each counter directly.
      Counter := Counter + 1;
      V := Counter;
      Block := Stream;
      for I in Stream_Element_Offset range 1 .. 8 loop
         Block (I) := Block (I) xor Stream_Element (V mod 256);
         V := V / 256;
      end loop;
      if CryptoLib.Ciphers.Encrypt (Cipher, Block, Stream) /= CryptoLib.Errors.Ok then
         raise Encryption_Error;
      end if;
   end Next_Block;

   procedure Decrypt_Stream
     (Password : String; Strength : Natural; Length : Interfaces.Unsigned_64;
      Read : not null access procedure (Data : out Byte_Array);
      Emit : not null access procedure (Data : Byte_Array); Status : out Status_Code)
   is
      use Ada.Streams;
      use type Interfaces.Unsigned_64;
      subtype U64 is Interfaces.Unsigned_64;
      Cipher : CryptoLib.Ciphers.Cipher_State;
      MAC : CryptoLib.Macs.HMAC_SHA1_Context;
      Stream : Stream_Element_Array (1 .. 16) := [others => 0];
      Counter : U64 := 0;
      N : constant Natural := Salt_Length (Strength);
      K : constant Stream_Element_Offset := Stream_Element_Offset (Key_Length (Strength));
      Header : Byte_Array (1 .. N + 2);
      Tag : Byte_Array (1 .. Authentication_Length);
      Buffer : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 65_536);
      Left : U64;
      Diff : Byte := 0;
   begin
      Status := Unexpected_End_Of_Input;
      if N = 0 or else Length < U64 (Header'Length + Tag'Length) then
         return;
      end if;
      Read (Header);
      declare
         Key : constant Stream_Element_Array (1 .. 2 * K + 2) :=
           CryptoLib.Macs.PBKDF2_HMAC_SHA1
             (Password_Stream (Password), To_Stream (Header (1 .. N)), 1_000, Natural (2 * K + 2));
      begin
         if Byte (Key (2 * K + 1)) /= Header (N + 1) or else Byte (Key (2 * K + 2)) /= Header (N + 2) then
            Status := Invalid_Password;
            return;
         end if;
         if CryptoLib.Ciphers.Initialize
           (Cipher, Algorithm (Strength) & "-cbc", CryptoLib.Ciphers.Client_To_Server,
            Key (1 .. K), Stream) /= CryptoLib.Errors.Ok
         then
            Status := Unsupported_Method;
            return;
         end if;
         CryptoLib.Macs.Initialize_HMAC_SHA1 (MAC, Key (K + 1 .. 2 * K));
      end;
      Left := Length - U64 (Header'Length + Tag'Length);
      while Left > 0 loop
         declare
            Count : constant Natural := Natural (U64'Min (Left, U64 (Buffer.Data'Length)));
            Data : Byte_Array renames Buffer.Data (1 .. Count);
            View : Stream_Element_Array (1 .. Stream_Element_Offset (Count)) with Import, Address => Data'Address;
         begin
            Read (Data);
            CryptoLib.Macs.Update (MAC, View);
            for I in View'Range loop
               if I mod 16 = 1 then
                  Next_Block (Cipher, Stream, Counter);
               end if;
               View (I) := View (I) xor Stream (1 + (I - 1) mod 16);
            end loop;
            Emit (Data);
            Left := Left - U64 (Count);
         end;
      end loop;
      Read (Tag);
      declare
         Digest : constant CryptoLib.Macs.HMAC_SHA1_Digest := CryptoLib.Macs.Finalize (MAC);
      begin
         for I in Tag'Range loop
            Diff := Diff or (Tag (I) xor Byte (Digest (I)));
         end loop;
      end;
      Status := (if Diff = 0 then Ok else Invalid_Checksum);
   end Decrypt_Stream;

   procedure Encrypt
     (Password : String;
      Produce : not null access procedure (Write : not null access procedure (Data : Byte_Array));
      Emit : not null access procedure (Data : Byte_Array))
   is
      use Ada.Streams;
      Source : CryptoLib.Random.Random_Source;
      Salt : Stream_Element_Array (1 .. 16);
      Cipher : CryptoLib.Ciphers.Cipher_State;
      MAC : CryptoLib.Macs.HMAC_SHA1_Context;
      Stream : Stream_Element_Array (1 .. 16) := [others => 0];
      Counter : Interfaces.Unsigned_64 := 0;
      Index : Stream_Element_Offset := 17;
      Buffer : Stream_Element_Array (1 .. 4096);
      Used : Stream_Element_Offset := 0;

      procedure Flush is
         Bytes : Byte_Array (1 .. Natural (Used)) with Import, Address => Buffer'Address;
      begin
         if Used > 0 then
            CryptoLib.Macs.Update (MAC, Buffer (1 .. Used));
            Emit (Bytes);
            Used := 0;
         end if;
      end Flush;

      procedure Write (Data : Byte_Array) is
      begin
         for B of Data loop
            if Index = 17 then
               Next_Block (Cipher, Stream, Counter);
               Index := 1;
            end if;
            Used := Used + 1;
            Buffer (Used) := Stream (Index) xor Stream_Element (B);
            Index := Index + 1;
            if Used = Buffer'Last then
               Flush;
            end if;
         end loop;
      end Write;
   begin
      CryptoLib.Random.Initialize_Production (Source);
      if CryptoLib.Random.Fill (Source, Salt) /= CryptoLib.Errors.Ok then
         raise Encryption_Error;
      end if;
      declare
         Key : constant Stream_Element_Array (1 .. 66) :=
           CryptoLib.Macs.PBKDF2_HMAC_SHA1 (Password_Stream (Password), Salt, 1_000, 66);
      begin
         if CryptoLib.Ciphers.Initialize
           (Cipher, "aes256-cbc", CryptoLib.Ciphers.Client_To_Server, Key (1 .. 32), Stream) /= CryptoLib.Errors.Ok
         then
            raise Encryption_Error;
         end if;
         CryptoLib.Macs.Initialize_HMAC_SHA1 (MAC, Key (33 .. 64));
         Emit (To_Bytes (Salt & Key (65 .. 66)));
      end;
      Produce (Write'Access);
      Flush;
      declare
         Auth : constant CryptoLib.Macs.HMAC_SHA1_Digest := CryptoLib.Macs.Finalize (MAC);
         Tag : Byte_Array (1 .. Authentication_Length);
      begin
         for I in Tag'Range loop
            Tag (I) := Byte (Auth (I));
         end loop;
         Emit (Tag);
      end;
   end Encrypt;

   function Decrypt
     (Wire     : Byte_Array;
      Strength : Natural;
      Password : String;
      Status   : out Status_Code) return Byte_Array
   is
      Empty       : constant Byte_Array (1 .. 0) := [others => 0];
      Salt_Len    : constant Natural := Salt_Length (Strength);
      Key_Len     : constant Natural := Key_Length (Strength);
      Header_Len  : constant Natural := Salt_Len + Verifier_Length;
   begin
      Status := Invalid_Header;

      if Salt_Len = 0 or else Key_Len = 0 then
         Status := Invalid_Header;
         return Empty;
      end if;

      if Wire'Length < Header_Len + Authentication_Length then
         Status := Unexpected_End_Of_Input;
         return Empty;
      end if;

      declare
         Cipher_Length : constant Natural :=
           Wire'Length - Header_Len - Authentication_Length;
         Salt : constant Ada.Streams.Stream_Element_Array :=
           To_Stream (Wire (Wire'First .. Wire'First + Salt_Len - 1));
         Ciphertext : constant Ada.Streams.Stream_Element_Array :=
           To_Stream
             (Wire
                (Wire'First + Header_Len
                 .. Wire'First + Header_Len + Cipher_Length - 1));
         Password_Data : constant Ada.Streams.Stream_Element_Array :=
           Password_Stream (Password);
         --  PBKDF2 output packs, in order: the AES key (Key_Len), the HMAC
         --  authentication key (Key_Len), then the 2-byte password verifier.
         Derived : constant Ada.Streams.Stream_Element_Array :=
           CryptoLib.Macs.PBKDF2_HMAC_SHA1
             (Password_Data, Salt, 1_000, Key_Len * 2 + 2);
         Auth : constant CryptoLib.Macs.HMAC_SHA1_Digest :=
           CryptoLib.Macs.HMAC_SHA1
             (Derived
                (Derived'First + Ada.Streams.Stream_Element_Offset (Key_Len)
                 .. Derived'First
                    + Ada.Streams.Stream_Element_Offset (Key_Len * 2 - 1)),
              Ciphertext);
         Plain_Store : constant Heap_Bytes.Stream_Holder :=
           Heap_Bytes.Stream (Ada.Streams.Stream_Element_Offset (Cipher_Length));
         Plain : Ada.Streams.Stream_Element_Array renames Plain_Store.Data.all;
         Crypto_Status : CryptoLib.Errors.Status;
      begin
         --  The 2-byte verifier is a cheap pre-filter on the password. It
         --  cannot by itself confirm the password (1 in 65536 collide), so a
         --  match still goes on to the authentication check below.
         if Byte (Derived (Derived'Last - 1)) /= Wire (Wire'First + Salt_Len)
           or else Byte (Derived (Derived'Last)) /=
             Wire (Wire'First + Salt_Len + 1)
         then
            Status := Invalid_Password;
            return Empty;
         end if;

         --  The truncated HMAC-SHA1 over the ciphertext is authoritative: it
         --  rejects a wrong password that slipped past the verifier and any
         --  corruption of the encrypted bytes.
         declare
            Difference : Byte := 0;
         begin
            for Index in 1 .. Authentication_Length loop
               Difference := Difference or
                 (Byte (Auth (Index)) xor Wire (Wire'First + Header_Len + Cipher_Length + Index - 1));
            end loop;
            if Difference /= 0 then
               Status := Invalid_Checksum;
               return Empty;
            end if;
         end;

         Crypto_Status :=
           CryptoLib.Ciphers.Apply_ZIP_AES_CTR
             (Algorithm (Strength),
              Derived
                (Derived'First
                 .. Derived'First
                    + Ada.Streams.Stream_Element_Offset (Key_Len - 1)),
              Ciphertext,
              Plain);
         if Crypto_Status /= CryptoLib.Errors.Ok then
            Status := Invalid_Header;
            return Empty;
         end if;

         Status := Ok;
         return To_Bytes (Plain);
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Invalid_Header;
         return Empty;
   end Decrypt;

end Zlib.Zip_AES;
