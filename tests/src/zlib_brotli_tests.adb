with AUnit.Assertions; use AUnit.Assertions;
with Interfaces;
with Zlib;
with Zlib.Brotli_Tables;

package body Zlib_Brotli_Tests is
   use type Interfaces.Unsigned_32;
   use type Zlib.Byte;
   use type Zlib.Byte_Array;
   use type Zlib.Status_Code;

   --  Streams are written here bit by bit, least significant bit first, as
   --  RFC 7932 lays them out.
   type Bit_Stream is record
      Data  : Zlib.Byte_Array (0 .. 255) := [others => 0];
      Count : Natural := 0;
   end record;

   procedure Put (S : in out Bit_Stream; Width : Natural; Value : Natural) is
   begin
      for I in 0 .. Width - 1 loop
         if (Value / 2 ** I) mod 2 = 1 then
            S.Data (S.Count / 8) := S.Data (S.Count / 8) or Zlib.Byte (2 ** (S.Count mod 8));
         end if;
         S.Count := S.Count + 1;
      end loop;
   end Put;

   --  A prefix code is read from its most significant bit.
   procedure Put_Code (S : in out Bit_Stream; Width : Natural; Code : Natural) is
   begin
      for I in reverse 0 .. Width - 1 loop
         Put (S, 1, (Code / 2 ** I) mod 2);
      end loop;
   end Put_Code;

   procedure Align (S : in out Bit_Stream) is
   begin
      S.Count := (S.Count + 7) / 8 * 8;
   end Align;

   function Bytes (S : Bit_Stream) return Zlib.Byte_Array is (S.Data (0 .. (S.Count + 7) / 8 - 1));

   function Text (Value : String) return Zlib.Byte_Array is
      Result : Zlib.Byte_Array (0 .. Value'Length - 1);
   begin
      for I in Result'Range loop
         Result (I) := Character'Pos (Value (Value'First + I));
      end loop;
      return Result;
   end Text;

   --  A one-symbol simple prefix code over an alphabet whose symbols take Width bits.
   procedure Put_Single (S : in out Bit_Stream; Width, Symbol : Natural) is
   begin
      Put (S, 2, 1);
      Put (S, 2, 0);
      Put (S, Width, Symbol);
   end Put_Single;

   --  The header of a last compressed meta-block of Size bytes with one block
   --  type and one prefix code of each kind, in a stream with a 4 MiB window.
   procedure Put_Header (S : in out Bit_Stream; Size : Positive) is
   begin
      Put (S, 1, 1);
      Put (S, 3, 5);
      Put (S, 1, 1);
      Put (S, 1, 0);
      Put (S, 2, 0);
      Put (S, 16, Size - 1);
      Put (S, 3, 0);
      Put (S, 6, 0);
      Put (S, 2, 0);
      Put (S, 2, 0);
   end Put_Header;

   procedure Check
     (Input   : Zlib.Byte_Array;
      Want    : Zlib.Byte_Array;
      Message : String;
      Limit   : Natural := Natural'Last;
      Expect  : Zlib.Status_Code := Zlib.Ok)
   is
      Status : Zlib.Status_Code;
      Got : constant Zlib.Byte_Array := Zlib.Brotli (Input, Status, Limit);
   begin
      Assert (Status = Expect, Message & " status " & Status'Image);
      Assert (Got = Want, Message & " output");
   end Check;

   procedure Test_Empty_And_Uncompressed (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      S : Bit_Stream;
   begin
      Check ([16#06#], [], "an empty stream");
      declare
         Status : Zlib.Status_Code;
      begin
         Assert (Zlib.Brotli ([6, 255], Status)'Length = 0 and then Status = Zlib.Invalid_Block_Type,
                 "trailing bytes after the last meta-block");
      end;

      --  A metadata block that is skipped, an uncompressed block, then the end.
      Put (S, 1, 0);
      Put (S, 1, 0);
      Put (S, 2, 3);
      Put (S, 1, 0);
      Put (S, 2, 1);
      Put (S, 8, 2);
      Align (S);
      Put (S, 24, 16#FF_FFFF#);
      Put (S, 1, 0);
      Put (S, 2, 0);
      Put (S, 16, 4);
      Put (S, 1, 1);
      Align (S);
      for B of Text ("Hello") loop
         Put (S, 8, Natural (B));
      end loop;
      Put (S, 1, 1);
      Put (S, 1, 1);
      Check (Bytes (S), Text ("Hello"), "metadata and uncompressed blocks");
   end Test_Empty_And_Uncompressed;

   --  Literals from a complex prefix code whose lengths use both repeat codes,
   --  then a copy that overlaps its own output.
   procedure Test_Complex_Code_And_Copy (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      S : Bit_Stream;
   begin
      Put_Header (S, 12);
      --  The code length code: length 2 for 2 and 16, 1 for 17.
      Put (S, 2, 0);
      Put (S, 2, 0);
      Put (S, 3, 3);
      Put (S, 2, 0);
      Put (S, 2, 0);
      Put (S, 2, 0);
      Put (S, 2, 0);
      Put (S, 4, 7);
      Put (S, 2, 0);
      Put (S, 3, 3);
      --  97 zeros as three chained 17 codes, a 2, and three more by a 16.
      Put_Code (S, 1, 0);
      Put (S, 3, 0);
      Put_Code (S, 1, 0);
      Put (S, 3, 2);
      Put_Code (S, 1, 0);
      Put (S, 3, 6);
      Put_Code (S, 2, 2);
      Put_Code (S, 2, 3);
      Put (S, 2, 0);
      --  One insert-and-copy command (insert 4, copy 8, last distance) and
      --  one distance symbol, the last distance.
      Put_Single (S, 10, 128 + 4 * 8 + 6);
      Put_Single (S, 6, 0);
      for I in 0 .. 3 loop
         Put_Code (S, 2, I);
      end loop;
      Check (Bytes (S), Text ("abcdabcdabcd"), "complex code and copy");
   end Test_Complex_Code_And_Copy;

   --  Word Index of Length bytes from the static dictionary under Transform.
   procedure Check_Word
     (Length, Index, Transform : Natural;
      Want   : String;
      Expect : Zlib.Status_Code := Zlib.Ok)
   is
      S : Bit_Stream;
      Bits : constant Natural := Zlib.Brotli_Tables.Dictionary_Bits (Length);
      Distance : constant Natural := Transform * 2 ** Bits + Index + 1;
      Code : Natural := 0;
      Offset : Natural;
   begin
      Put_Header (S, Natural'Max (1, Want'Length));
      Put_Single (S, 8, 0);
      Put_Single (S, 10, 128 + Length - 2);
      loop
         Offset := (2 + Code mod 2) * 2 ** (1 + Code / 2) - 4;
         exit when Distance <= Offset + 2 ** (1 + Code / 2);
         Code := Code + 1;
      end loop;
      Put_Single (S, 6, 16 + Code);
      Put (S, 1 + Code / 2, Distance - Offset - 1);
      Check (Bytes (S), (if Expect = Zlib.Ok then Text (Want) else []), "word" & Length'Image & Index'Image
             & Transform'Image, Expect => Expect);
   end Check_Word;

   procedure Test_Dictionary (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Sum : Interfaces.Unsigned_32 := 16#FFFF_FFFF#;
      Total : Natural := 0;
   begin
      for B of Zlib.Brotli_Tables.Dictionary loop
         Sum := Sum xor Interfaces.Unsigned_32 (B);
         for I in 1 .. 8 loop
            Sum := (if (Sum and 1) = 1 then Interfaces.Shift_Right (Sum, 1) xor 16#EDB8_8320#
                    else Interfaces.Shift_Right (Sum, 1));
         end loop;
      end loop;
      Assert ((Sum xor 16#FFFF_FFFF#) = 16#5136_CB04#, "dictionary CRC-32");
      for Length in 4 .. 24 loop
         Total := Total + Length * 2 ** Zlib.Brotli_Tables.Dictionary_Bits (Length);
      end loop;
      Assert (Total = Zlib.Brotli_Tables.Dictionary'Length, "dictionary word counts");

      Check_Word (4, 0, 0, "time");
      Check_Word (4, 0, 4, "Time ");
      Check_Word (4, 0, 3, "ime");
      Check_Word (4, 0, 44, "TIME");
      Check_Word (4, 0, 12, "tim");
      Check_Word (4, 0, 49, "timing ");
      Check_Word (6, 0, 8, "&quot; of ");
      Check_Word (4, 0, 121, "xxxx", Zlib.Invalid_Distance);
   end Test_Dictionary;

   procedure Test_Failures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      S : Bit_Stream;
   begin
      Put (S, 1, 0);
      Put (S, 1, 0);
      Put (S, 2, 0);
      Put (S, 16, 99);
      Put (S, 1, 1);
      Align (S);
      Check (Bytes (S), [], "truncated", Expect => Zlib.Unexpected_End_Of_Input);
      Check ([16#11#, 16#01#], [], "large window", Expect => Zlib.Invalid_Block_Type);
      declare
         Plain : Bit_Stream;
      begin
         Put (Plain, 1, 0);
         Put (Plain, 1, 0);
         Put (Plain, 2, 0);
         Put (Plain, 16, 4);
         Put (Plain, 1, 1);
         Align (Plain);
         Put (Plain, 20, 0);
         Put (Plain, 20, 0);
         Put (Plain, 2, 3);
         Check (Bytes (Plain), [], "output limit", 4, Zlib.Insufficient_Memory);
         Check (Bytes (Plain), [0, 0, 0, 0, 0], "output at the limit", 5);
      end;
   end Test_Failures;

   overriding function Name (T : Test_Case) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib Brotli decoder");
   end Name;

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Test_Empty_And_Uncompressed'Access, "empty, metadata and uncompressed meta-blocks");
      Register_Routine (T, Test_Complex_Code_And_Copy'Access, "complex prefix codes, repeats and copies");
      Register_Routine (T, Test_Dictionary'Access, "static dictionary words and transforms");
      Register_Routine (T, Test_Failures'Access, "truncation, large windows and output limits");
   end Register_Tests;

end Zlib_Brotli_Tests;
