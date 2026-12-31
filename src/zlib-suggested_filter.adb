separate (Zlib)
function Suggested_Filter (Data : Byte_Array) return XZ_Filter_Array is
   N : constant Natural := Natural'Min (Data'Length, 8_192);
   B : constant Byte_Array (1 .. N) with Import, Address => Data'Address;
   type Strides is array (Positive range <>) of Positive;
   Steps : constant Strides := [1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 128, 256];
   Best, Distance, Calls : Natural := 0;
begin
   if N < 64 then
      return [];
   end if;
   --  ELF e_machine, or a dense run of relative x86 calls and jumps.
   if B (1 .. 4) = [127, 69, 76, 70] and then B (6) = 1 and then B (20) = 0 then
      case B (19) is
         when 3 | 62 => return [(XZ_X86, 1, 0)];
         when 183 => return [(XZ_ARM64, 1, 0)];
         when 40 => return [(XZ_ARM, 1, 0)];
         when others => null;
      end case;
   end if;
   --  PE offsets are measured from the beginning of the DOS stub.
   if B (1 .. 2) = [77, 90] and then U32_LE_At (B, 61) <= Interfaces.Unsigned_32 (N - 6) then
      declare
         P : constant Positive := 1 + Natural (U32_LE_At (B, 61));
      begin
         if B (P .. P + 3) = [80, 69, 0, 0] then
            case Natural (B (P + 4)) + 256 * Natural (B (P + 5)) is
               when 16#014C# | 16#8664# => return [(XZ_X86, 1, 0)];
               when 16#AA64# => return [(XZ_ARM64, 1, 0)];
               when 16#01C4# => return [(XZ_Thumb, 1, 0)];
               when others => null;
            end case;
         end if;
      end;
   elsif B (1 .. 4) = [207, 250, 237, 254] or else B (1 .. 4) = [206, 250, 237, 254] then
      case U32_LE_At (B, 5) is
         when 7 | 16#0100_0007# => return [(XZ_X86, 1, 0)];
         when 16#0100_000C# => return [(XZ_ARM64, 1, 0)];
         when 12 => return [(XZ_ARM, 1, 0)];
         when others => null;
      end case;
   elsif B (1 .. 4) = [82, 73, 70, 70] and then B (9 .. 12) = [87, 65, 86, 69]
     and then B (13 .. 16) = [102, 109, 116, 32] and then B (21 .. 22) = [1, 0]
     and then B (33) /= 0 and then B (34) = 0
   then
      return [(XZ_Delta, Natural (B (33)), 0)];
   elsif B (1 .. 2) = [66, 77] and then U32_LE_At (B, 31) = 0 and then B (29) in 24 | 32 and then B (30) = 0 then
      return [(XZ_Delta, Natural (B (29)) / 8, 0)];
   end if;
   for I in 1 .. N - 4 loop
      if B (I) in 16#E8# | 16#E9# and then B (I + 4) in 0 | 255 then
         Calls := Calls + 1;
      end if;
   end loop;
   if Calls >= 3 and then Calls * 128 >= N then
      return [(XZ_X86, 1, 0)];
   end if;
   --  Small modular differences at a fixed stride suggest interleaved
   --  numeric channels. Ignore constant runs and weak correlations.
   for D of Steps loop
      declare
         Score, Changes : Natural := 0;
      begin
         for I in D + 1 .. N loop
            declare
               Diff : constant Byte := B (I) - B (I - D);
            begin
               if Diff <= 4 or else Diff >= 252 then
                  Score := Score + 1;
                  if Diff /= 0 then
                     Changes := Changes + 1;
                  end if;
               end if;
            end;
         end loop;
         if N >= D + 32 and then Changes * 8 >= N - D and then Score * N / (N - D) > Best then
            Best := Score * N / (N - D);
            Distance := D;
         end if;
      end;
   end loop;
   if Best * 4 >= 3 * N then
      return [(XZ_Delta, Distance, 0)];
   end if;
   return [];
end Suggested_Filter;
