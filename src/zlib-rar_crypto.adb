with Zlib.Heap_Bytes;
with Ada.Strings.UTF_Encoding.Wide_Strings;
with CryptoLib.Ciphers;
with CryptoLib.Hashes;
with CryptoLib.Macs;
with CryptoLib.Errors;

package body Zlib.Rar_Crypto is
   use Ada.Streams;
   use type CryptoLib.Errors.Status;
   use type Interfaces.Unsigned_32;
   subtype Offset is Stream_Element_Offset;

   procedure Legacy (C : in out Context; P : Parameters; Password : String) is
      Text : constant Wide_String := Ada.Strings.UTF_Encoding.Wide_Strings.Decode (Password);
      N : constant Offset := 2 * Text'Length + (if P.Salted then 8 else 0);
      Part : Bytes (1 .. N + 3);
      Hash, Snapshot : CryptoLib.Hashes.SHA1_Context;
      Digest : CryptoLib.Hashes.SHA1_Digest;
      J : Offset := 1;
   begin
      for Ch of Text loop
         Part (J) := Stream_Element (Wide_Character'Pos (Ch) mod 256);
         Part (J + 1) := Stream_Element (Wide_Character'Pos (Ch) / 256);
         J := J + 2;
      end loop;
      if P.Salted then
         Part (J .. N) := P.Salt (1 .. 8);
      end if;
      CryptoLib.Hashes.Initialize_SHA1 (Hash);
      for I in 0 .. 2 ** 18 - 1 loop
         Part (N + 1 .. N + 3) :=
           [Stream_Element (I mod 256), Stream_Element (I / 256 mod 256), Stream_Element (I / 65_536)];
         CryptoLib.Hashes.Update (Hash, Part);
         if I mod 16_384 = 0 then
            Snapshot := Hash;
            Digest := CryptoLib.Hashes.Finalize (Snapshot);
            C.IV (Offset (1 + I / 16_384)) := Digest (20);
         end if;
      end loop;
      Digest := CryptoLib.Hashes.Finalize (Hash);
      for I in 0 .. 15 loop
         C.Key (Offset (I + 1)) := Digest (4 * (I / 4) + 4 - I mod 4);
      end loop;
   exception
      when Ada.Strings.UTF_Encoding.Encoding_Error => raise Wrong_Password;
   end Legacy;

   procedure Initialize (C : out Context; P : Parameters; Password : String) is
   begin
      C := (Mode => P.Mode, IV => P.IV, Keyed_CRC => P.Keyed_CRC, others => <>);
      if P.Mode = Clear then
         return;
      elsif Password = "" then
         raise Wrong_Password;
      elsif Password'Length > 1_024 or else P.Log > 24 then
         raise Not_Supported;
      elsif P.Mode = RAR4 then
         Legacy (C, P, Password);
         return;
      end if;
      declare
         Secret : Bytes (1 .. Password'Length);
         Part, Sum : Bytes (1 .. 32);
         D : CryptoLib.Hashes.SHA256_Digest;
         Expected : Bytes (1 .. 8) := [others => 0];
         Difference : Stream_Element := 0;
         --  RAR5 takes three snapshots of the same PBKDF2 block.
         procedure Advance (Rounds : Natural) is
         begin
            for I in 1 .. Rounds loop
               D := CryptoLib.Macs.HMAC_SHA256 (Secret, Part);
               for J in Part'Range loop
                  Part (J) := D (Integer (J));
                  Sum (J) := Sum (J) xor Part (J);
               end loop;
            end loop;
         end Advance;
      begin
         for I in Secret'Range loop
            Secret (I) := Character'Pos (Password (Password'First + Integer (I) - 1));
         end loop;
         D := CryptoLib.Macs.HMAC_SHA256 (Secret, P.Salt & Bytes'[0, 0, 0, 1]);
         for I in Part'Range loop
            Part (I) := D (Integer (I));
         end loop;
         Sum := Part;
         Advance (2 ** P.Log - 1);
         C.Key := Sum;
         Advance (16);
         C.MAC := Sum;
         if P.Check then
            D := CryptoLib.Hashes.SHA256 (P.Verifier (1 .. 8));
            for I in 1 .. 4 loop
               if D (I) /= P.Verifier (Offset (8 + I)) then
                  raise Malformed;
               end if;
            end loop;
            Advance (16);
            for I in Sum'Range loop
               Expected ((I - 1) mod 8 + 1) := Expected ((I - 1) mod 8 + 1) xor Sum (I);
            end loop;
            for I in Expected'Range loop
               Difference := Difference or (Expected (I) xor P.Verifier (I));
            end loop;
            if Difference /= 0 then
               raise Wrong_Password;
            end if;
         end if;
      end;
   end Initialize;

   procedure Decrypt (C : in out Context; Data : in out Bytes) is
      Temp : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (Data'Length);
      Last : constant Offset := (if C.Mode = RAR4 then 16 else 32);
   begin
      if Data'Length = 0 or else Data'Length mod 16 /= 0 or else C.Mode = Clear then
         raise Malformed;
      end if;
      if CryptoLib.Ciphers.Decrypt_CBC_Raw
        ((if C.Mode = RAR4 then "aes128-cbc" else "aes256-cbc"),
         C.Key (1 .. Last), C.IV, Data, Temp.Data.all) /= CryptoLib.Errors.Ok
      then
         raise Malformed;
      end if;
      C.IV := Data (Data'Last - 15 .. Data'Last);
      Data := Temp.Data.all;
   end Decrypt;

   function File_CRC (C : Context; Value : Interfaces.Unsigned_32) return Interfaces.Unsigned_32 is
      Raw : Bytes (1 .. 4);
      D : CryptoLib.Hashes.SHA256_Digest;
      Result : Interfaces.Unsigned_32 := 0;
   begin
      if not C.Keyed_CRC then
         return Value;
      end if;
      for I in Raw'Range loop
         Raw (I) := Stream_Element (Interfaces.Shift_Right (Value, 8 * (Natural (I) - 1)) and 255);
      end loop;
      D := CryptoLib.Macs.HMAC_SHA256 (C.MAC, Raw);
      for I in D'Range loop
         Result := Result xor Interfaces.Shift_Left (Interfaces.Unsigned_32 (D (I)), 8 * ((I - 1) mod 4));
      end loop;
      return Result;
   end File_CRC;
end Zlib.Rar_Crypto;
