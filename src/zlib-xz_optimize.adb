with Ada.Real_Time;
separate (Zlib)
procedure XZ_Optimize
     (Sample : Byte_Array; Target_Bytes_Per_Second, Budget : Interfaces.Unsigned_64;
      Options : out XZ_Options; Tuning : out XZ_Tuning; Chain : out XZ_Block_Metadata;
      Measured_Rate : out Interfaces.Unsigned_64; Status : out Status_Code; Exhaustive : Boolean := False)
is
   use Ada.Real_Time;
   subtype U64 is Interfaces.Unsigned_64;
   N : constant Natural := Natural'Min (65_536, Sample'Length);
   Data : constant Byte_Array (1 .. N) with Import, Address => Sample'Address;
   Best : Natural := Natural'Last;
   Output, Scratch : Heap_Bytes.Holder;
   Bound : constant Natural := Natural (XZ_Compress_Bound (N));
   O : XZ_Options := (1, 12);
   T : XZ_Tuning;
   procedure Trial (Filters : XZ_Filter_Array) is
      Size : Natural;
      Start : constant Time := Clock;
      Rate : U64;
      Good : Boolean;
   begin
      XZ_Code_Into (True, Data, Output.Data.all, Scratch.Data.all, Size, Status, O, T, Filters => Filters);
      if Status /= Ok then
         raise Storage_Error;
      end if;
      Rate := U64 (Long_Float (N) / Long_Float (Duration'Max (0.000_000_001, To_Duration (Clock - Start))));
      Good := Rate >= Target_Bytes_Per_Second;
      if Best = Natural'Last or else
        (if Good then Measured_Rate < Target_Bytes_Per_Second or else Size < Best
         else Rate > Measured_Rate)
      then
         Options := O;
         Tuning := T;
         Chain.Filter_Count := Filters'Length;
         Chain.Filters (1 .. Filters'Length) := Filters;
         Chain.Dictionary_Bytes := 2 ** O.Dictionary_Log;
         Chain.Plain_Bytes := U64 (N);
         Chain.Check := XZ_CRC32;
         Best := Size;
         Measured_Rate := Rate;
      end if;
   end Trial;
   Path : XZ_Filter_Array (1 .. 3);
   procedure Explore (Depth : Natural) is
   begin
      Trial (Path (1 .. Depth));
      if Depth < Path'Length then
         for Kind in XZ_Delta .. XZ_ARM64 loop
            Path (Depth + 1) := (Kind, 1, 0);
            Explore (Depth + 1);
         end loop;
      end if;
   end Explore;
   --  Rank all Delta strides on the same suffix by circular residual size.
   function Distance return Positive is
      Score, Best_Score : Natural := Natural'Last;
      Choice : Positive := 1;
   begin
      for D in 1 .. Natural'Min (256, N / 2) loop
         Score := 0;
         for I in Natural'Max (Natural'Min (256, N / 2), N - 4_096) + 1 .. N loop
            declare
               Diff : constant Byte := Data (I) - Data (I - D);
            begin
               Score := Score + Natural (Byte'Min (Diff, -Diff));
            end;
         end loop;
         if Score < Best_Score then
            Best_Score := Score;
            Choice := D;
         end if;
      end loop;
      return Choice;
   end Distance;
   Stride : constant Positive := Distance;
   Needed : U64;
begin
   Options := O;
   Tuning := T;
   Chain := (others => <>);
   Measured_Rate := 0;
   Status := Insufficient_Memory;
   if N = 0 then
      Status := Invalid_Header;
      return;
   end if;
   while O.Dictionary_Log < 16 and then 2 ** O.Dictionary_Log < N loop
      O.Dictionary_Log := O.Dictionary_Log + 1;
   end loop;
   loop
      Needed := XZ_Arena_Size (True, N, O, Hash_Chain, True);
      exit when Needed + U64 (Bound) <= Budget;
      if O.Dictionary_Log = 12 then
         return;
      end if;
      O.Dictionary_Log := O.Dictionary_Log - 1;
   end loop;
   Heap_Bytes.Allocate (Output, Bound);
   Heap_Bytes.Allocate (Scratch, Natural (Needed));
   for Level in 1 .. 7 loop
      if Level in 1 | 3 | 5 | 7 then
         O.Level := Level;
         if Exhaustive then
            Explore (0);
         else
            Trial ([]);
         end if;
         Trial (Suggested_Filter (Data));
         for D in 1 .. 4 loop
            Trial ([(XZ_Delta, D, 0)]);
         end loop;
         if Stride > 4 then
            Trial ([(XZ_Delta, Stride, 0)]);
         end if;
         for Arch in XZ_X86 .. XZ_ARM64 loop
            Trial ([(Arch, 1, 0)]);
            Trial ([(Arch, 1, 16#1000#)]);
            Trial ([(Arch, 1, 16#40_0000#)]);
            Trial ([(Arch, 1, 0 - Interfaces.Unsigned_32 (N / 16 * 16))]);
            Trial ([(Arch, 1, 0), (XZ_Delta, 1, 0)]);
         end loop;
      end if;
   end loop;
exception
   when Storage_Error => Status := Insufficient_Memory;
end XZ_Optimize;
