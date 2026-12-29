with Ada.Unchecked_Conversion;
#if ZSTD_X86'Defined or XZ_ARM'Defined then
with System.Machine_Code;
#end if;
package body Zlib.XZ_Acceleration is
   use type Interfaces.Unsigned_64;
#if ZSTD_X86'Defined then
   use System.Machine_Code;
   subtype Word is Interfaces.Unsigned_64;
   type Pair is array (0 .. 1) of Word with Alignment => 16;
   pragma Machine_Attribute (Pair, "vector_type");
   function Load is new Ada.Unchecked_Conversion (Stripe, Pair);
   function Store is new Ada.Unchecked_Conversion (Pair, Stripe);

   function Available return Boolean is
      use type Interfaces.Unsigned_32;
      Dummy, Features : Interfaces.Unsigned_32;
   begin
      Asm ("cpuid", Outputs => [Interfaces.Unsigned_32'Asm_Output ("=a", Dummy),
                                Interfaces.Unsigned_32'Asm_Output ("=c", Features)],
           Inputs => Interfaces.Unsigned_32'Asm_Input ("0", 1), Clobber => "rbx,rdx,cc");
      return (Features and 2) /= 0;
   end Available;

   Enabled : constant Boolean := Available;
   --  Advance the reflected unit remainder by 64 and 128 bits. The two
   --  products fold the previous stripe into the next in little-endian order.
   function Factors (Polynomial : Word) return Pair is
      R : Word := 1;
      K : Pair;
   begin
      for J in reverse K'Range loop
         for Bit in 1 .. 64 loop
            R := Interfaces.Shift_Right (R, 1) xor (if (R and 1) = 0 then 0 else Polynomial);
         end loop;
         K (J) := R;
      end loop;
      return K;
   end Factors;
   Narrow : constant Pair := Factors (16#EDB8_8320#);
   Broad : constant Pair := Factors (16#C96C_5795_D787_0F42#);
#end if;

#if XZ_ARM'Defined then
   use System.Machine_Code;
   function Aux (Key : Interfaces.Unsigned_64) return Interfaces.Unsigned_64
     with Import, Convention => C, External_Name => "getauxval";
   use type System.Bit_Order;
   Have_CRC : constant Boolean := (Aux (16) and 128) /= 0;
#end if;
   procedure ARM_Check (Input : Byte_Array; CRC : in out Interfaces.Unsigned_32; Used : out Natural) is
#if XZ_ARM'Defined then
      subtype Octet_Group is Byte_Array (1 .. 8);
      function Read is new Ada.Unchecked_Conversion (Octet_Group, Interfaces.Unsigned_64);
#else
      pragma Unreferenced (CRC, Input);
#end if;
   begin
      Used := 0;
#if XZ_ARM'Defined then
      if Have_CRC and then System.Default_Bit_Order = System.Low_Order_First then
         while Input'Length - Used >= 8 loop
            Asm (".arch_extension crc" & ASCII.LF & "crc32x %w0, %w1, %x2",
                 Outputs => Interfaces.Unsigned_32'Asm_Output ("=r", CRC),
                 Inputs => [Interfaces.Unsigned_32'Asm_Input ("r", CRC),
                            Interfaces.Unsigned_64'Asm_Input
                              ("r", Read (Input (Input'First + Used .. Input'First + (Used + 7))))]);
            Used := Used + 8;
         end loop;
      end if;
#end if;
   end ARM_Check;

   function Compare (Data : Byte_Array; A, B, Limit : Natural) return Natural;
#if ZSTD_X86'Defined then
   pragma Machine_Attribute (Compare, "target_clones", "avx512f,avx2,default");
#end if;
   function Compare (Data : Byte_Array; A, B, Limit : Natural) return Natural is
#if not XZ_ARM'Defined then
      subtype Block is Byte_Array (1 .. 64);
      type Words_8 is array (1 .. 8) of Interfaces.Unsigned_64;
      function Read is new Ada.Unchecked_Conversion (Block, Words_8);
#end if;
      N : Natural := 0;
   begin
      while Limit - N >= 64 loop
#if XZ_ARM'Defined then
         declare
            Different : Interfaces.Unsigned_32;
            LF : constant Character := ASCII.LF;
         begin
            Asm ("ld1 %{v0.16b-v3.16b%}, [%1]" & LF & "ld1 %{v4.16b-v7.16b%}, [%2]" & LF &
                 "eor v0.16b, v0.16b, v4.16b" & LF & "eor v1.16b, v1.16b, v5.16b" & LF &
                 "eor v2.16b, v2.16b, v6.16b" & LF & "eor v3.16b, v3.16b, v7.16b" & LF &
                 "orr v0.16b, v0.16b, v1.16b" & LF & "orr v2.16b, v2.16b, v3.16b" & LF &
                 "orr v0.16b, v0.16b, v2.16b" & LF & "umaxv b0, v0.16b" & LF & "umov %w0, v0.b[0]",
                 Outputs => Interfaces.Unsigned_32'Asm_Output ("=r", Different),
                 Inputs => [System.Address'Asm_Input ("r", Data (A + N)'Address),
                            System.Address'Asm_Input ("r", Data (B + N)'Address)],
                 Clobber => "v0,v1,v2,v3,v4,v5,v6,v7,memory");
            exit when Natural (Different) /= 0;
         end;
#else
         declare
            Left : constant Words_8 := Read (Data (A + N .. A + N + 63));
            Right : constant Words_8 := Read (Data (B + N .. B + N + 63));
            Bits : Interfaces.Unsigned_64 := 0;
         begin
            for J in Words_8'Range loop
               Bits := Bits or (Left (J) xor Right (J));
            end loop;
            exit when Bits /= 0;
         end;
#end if;
         N := N + 64;
      end loop;
      return N;
   end Compare;

   function Wide_Length (Data : Byte_Array; A, B, Limit : Natural) return Natural is
     (Compare (Data, A, B, Limit));

   procedure Fold
     (Input : Byte_Array; CRC : Interfaces.Unsigned_64; Wide : Boolean;
      Consumed : out Natural; Tail : out Stripe)
   is
#if ZSTD_X86'Defined then
      K : constant Pair := (if Wide then Broad else Narrow);
      V, Low, High : Pair;
#else
      pragma Unreferenced (Input, CRC, Wide);
#end if;
   begin
      Consumed := 0;
      Tail := [others => 0];
#if ZSTD_X86'Defined then
      if not Enabled or else Input'Length < 128 then
         return;
      end if;
      V := Load (Input (Input'First .. Input'First + 15));
      V (0) := V (0) xor CRC;
      Consumed := 16;
      while Input'Length - Consumed >= 16 loop
         Asm ("pclmulqdq $0, %2, %0", Outputs => Pair'Asm_Output ("=x", Low),
              Inputs => [Pair'Asm_Input ("0", V), Pair'Asm_Input ("x", K)]);
         Asm ("pclmulqdq $17, %2, %0", Outputs => Pair'Asm_Output ("=x", High),
              Inputs => [Pair'Asm_Input ("0", V), Pair'Asm_Input ("x", K)]);
         V := Load (Input (Input'First + Consumed .. Input'First + (Consumed + 15)));
         for J in V'Range loop
            V (J) := V (J) xor Low (J) xor High (J);
         end loop;
         Consumed := Consumed + 16;
      end loop;
      Tail := Store (V);
#end if;
   end Fold;
end Zlib.XZ_Acceleration;
