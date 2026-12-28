with Zlib.Zstd_Bits;
with Zlib.Zstd_FSE;
with Zlib.Zstd_Matches;
with Zlib.Zstd_Tables;
with Zlib.Zstd_XXH64;

package body Zlib.Zstd_Arenas is
   package Bits renames Zstd_Bits;
   package FSE renames Zstd_FSE;
   package Tables renames Zstd_Tables;
   subtype U32 is Interfaces.Unsigned_32;
   subtype U64 is Interfaces.Unsigned_64;
   use type U64;

   procedure Zstd_Compress_Arena
     (Input : Byte_Array; Output : out Byte_Array; Arena : in out Byte_Array;
      Produced : out Natural; Status : out Status_Code)
   is
      --  Partition scratch into 4-byte hash slots followed by triples of
      --  4-byte values. Byte access avoids alignment and endian assumptions.
      Capacity : constant Natural := Natural'Min (1024, Arena'Length / 16);
      Slots : constant Natural := Natural'Min (65_536, (Arena'Length - 12 * Capacity) / 4);
      Base : constant Natural := Slots * 4;
      Written, Taken : Natural := 0;
      No_Space : exception;
      LL, ML, OFT : FSE.Encode_Table;
      --  Each sequence uses at most 49 extra bits and 17 state bits.
      Writer : Bits.Backward_Writer (9 * 1024 + 1);

      procedure Put (Value : U64; Width : Positive) is
      begin
         if Width > Output'Length - Written then
            raise No_Space;
         end if;
         for I in 0 .. Width - 1 loop
            Output (Output'First + Written) := Byte (Interfaces.Shift_Right (Value, 8 * I) and 255);
            Written := Written + 1;
         end loop;
      end Put;

      procedure Copy (Data : Byte_Array) is
      begin
         if Data'Length > Output'Length - Written then
            raise No_Space;
         elsif Data'Length > 0 then
            Output (Output'First + Written .. Output'First + (Written + Data'Length - 1)) := Data;
            Written := Written + Data'Length;
         end if;
      end Copy;

      procedure Save (Offset, Value : Natural) is
         V : Natural := Value;
      begin
         for I in 0 .. 3 loop
            Arena (Arena'First + Offset + I) := Byte (V mod 256);
            V := V / 256;
         end loop;
      end Save;

      function Get (Offset : Natural) return Natural is
         V : Natural := 0;
      begin
         for I in reverse 0 .. 3 loop
            V := V * 256 + Natural (Arena (Arena'First + Offset + I));
         end loop;
         return V;
      end Get;

      procedure Block (Data : Byte_Array; Last : Boolean) is
         Final : constant U64 := Boolean'Pos (Last);
         Count, Cursor, Start, Saved : Natural := 0;
         LS, MS, OS, Size : Natural := 0;
         N : constant Natural := Data'Length;
         Literals, Width, Packed : Natural;
      begin
         Arena (Arena'First .. Arena'First + (Base - 1)) := [others => 0];
         while Cursor + 4 <= N and then Count < Capacity loop
            declare
               I : constant Natural := Data'First + Cursor;
               Key : constant Natural :=
                 (Natural (Data (I)) * 65_537 + Natural (Data (I + 1)) * 257 + Natural (Data (I + 2))) mod Slots;
               Previous : constant Natural := Get (4 * Key);
               Length : constant Natural :=
                 (if Previous = 0 then 0 else Zstd_Matches.Common
                    (Data, Data'First + (Previous - 1), I, N - Cursor, True));
            begin
               Save (4 * Key, Cursor + 1);
               if Length >= 5 then
                  Save (Base + Count * 12, Cursor - Start);
                  Save (Base + Count * 12 + 4, Length);
                  Save (Base + Count * 12 + 8, Cursor + 1 - Previous + 3);
                  Count := Count + 1;
                  Cursor := Cursor + Length;
                  Start := Cursor;
                  Saved := Saved + Length;
               else
                  Cursor := Cursor + 1;
               end if;
            end;
         end loop;
         Bits.Reset (Writer);
         for I in reverse 0 .. Count - 1 loop
            declare
               L : constant Natural := Get (Base + I * 12);
               M : constant Natural := Get (Base + I * 12 + 4);
               O : constant Natural := Get (Base + I * 12 + 8);
               LC : constant Natural := Tables.Literal_Code (L);
               MC : constant Natural := Tables.Match_Code (M);
               OC : constant Natural := Tables.Highest_Bit (O);
            begin
               if I = Count - 1 then
                  FSE.Init_Encode (LL, LC, LS, Writer);
                  FSE.Init_Encode (OFT, OC, OS, Writer);
                  FSE.Init_Encode (ML, MC, MS, Writer);
               else
                  FSE.Encode (OFT, OC, OS, Writer);
                  FSE.Encode (ML, MC, MS, Writer);
                  FSE.Encode (LL, LC, LS, Writer);
               end if;
               Bits.Write (Writer, U32 (L - Tables.Literal_Baseline (LC)), Tables.Literal_Extra_Bits (LC));
               Bits.Write (Writer, U32 (M - Tables.Match_Baseline (MC)), Tables.Match_Extra_Bits (MC));
               Bits.Write (Writer, U32 (O - 2 ** OC), OC);
            end;
         end loop;
         if Count > 0 then
            FSE.Flush_Encode (ML, MS, Writer);
            FSE.Flush_Encode (OFT, OS, Writer);
            FSE.Flush_Encode (LL, LS, Writer);
            Bits.Finish (Writer, Size);
         end if;
         Literals := N - Saved;
         Width := (if Literals < 32 then 1 elsif Literals < 4096 then 2 else 3);
         Packed := Width + Literals + (if Count < 128 then 2 else 3) + Size;
         if Count = 0 or else Packed >= N then
            Put (8 * U64 (N) + Final, 3);
            Copy (Data);
            return;
         end if;
         Put (8 * U64 (Packed) + 4 + Final, 3);
         Put (U64 (case Width is
                      when 1 => 8 * Literals,
                      when 2 => 16 * Literals + 4,
                      when others => 16 * Literals + 12), Width);
         Cursor := 0;
         for I in 0 .. Count - 1 loop
            declare
               L : constant Natural := Get (Base + I * 12);
            begin
               if L > 0 then
                  Copy (Data (Data'First + Cursor .. Data'First + (Cursor + L - 1)));
               end if;
               Cursor := Cursor + L + Get (Base + I * 12 + 4);
            end;
         end loop;
         if Cursor < N then
            Copy (Data (Data'First + Cursor .. Data'Last));
         end if;
         if Count >= 128 then
            Put (128 + U64 (Count / 256), 1);
         end if;
         Put (U64 (Count mod 256), 1);
         Put (0, 1);
         for I in 1 .. Size loop
            Put (U64 (Bits.Octet (Writer, I)), 1);
         end loop;
      end Block;
   begin
      Produced := 0;
      if Capacity = 0 then
         Status := Insufficient_Memory;
         return;
      end if;
      FSE.Build_Encode (Tables.Literal_Default, Tables.Literal_Log, LL, Status);
      if Status /= Ok then
         return;
      end if;
      FSE.Build_Encode (Tables.Match_Default, Tables.Match_Log, ML, Status);
      if Status /= Ok then
         return;
      end if;
      FSE.Build_Encode (Tables.Offset_Default, Tables.Offset_Log, OFT, Status);
      if Status /= Ok then
         return;
      end if;
      Put (16#FD2F_B528#, 4);
      Put (16#84#, 1);
      Put (56, 1);
      Put (Input'Length, 4);
      if Input'Length = 0 then
         Put (1, 3);
      end if;
      while Taken < Input'Length loop
         declare
            N : constant Positive := Positive'Min (131_072, Input'Length - Taken);
         begin
            Block (Input (Input'First + Taken .. Input'First + (Taken + N - 1)), Taken + N = Input'Length);
            Taken := Taken + N;
         end;
      end loop;
      Put (Zstd_XXH64.Compute (Input), 4);
      Produced := Written;
   exception
      when No_Space =>
         Status := Insufficient_Memory;
   end Zstd_Compress_Arena;
end Zlib.Zstd_Arenas;
