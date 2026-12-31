separate (Zlib.Cab_Reader.Expand)
procedure Decode_Quantum is
   Sizes : constant Numbers (0 .. 8) :=
     [64, 64, 64, 64, Natural'Min (24, F.Bits * 2), Natural'Min (36, F.Bits * 2), F.Bits * 2, 7, 27];
   Low : Natural := 0;
   High : Natural := 65_535;
   Tag : Natural := Take (16);

   procedure Rescale (M : in out Model) is
      Last : constant Natural := M.Size - 1;
   begin
      if M.Scales > 1 then
         M.Scales := M.Scales - 1;
         for I in reverse 0 .. Last loop
            M.Sums (I) := Natural'Max (M.Sums (I + 1) + 1, M.Sums (I) / 2);
         end loop;
         return;
      end if;
      --  On a full rebuild the order of exchanges determines the next
      --  symbol mapping, including the relative order of equal counts.
      M.Scales := 50;
      for I in 0 .. Last loop
         M.Sums (I) := (M.Sums (I) - M.Sums (I + 1) + 1) / 2;
      end loop;
      for I in 0 .. Last loop
         for J in I + 1 .. Last loop
            if M.Sums (J) > M.Sums (I) then
               declare
                  Count : constant Natural := M.Sums (I);
                  Value : constant Natural := M.Values (I);
               begin
                  M.Sums (I) := M.Sums (J);
                  M.Values (I) := M.Values (J);
                  M.Sums (J) := Count;
                  M.Values (J) := Value;
               end;
            end if;
         end loop;
      end loop;
      for I in reverse 0 .. Last loop
         M.Sums (I) := M.Sums (I) + M.Sums (I + 1);
      end loop;
   end Rescale;

   function Read (Index : Natural) return Natural is
      M : Model renames T.Adaptive (Index);
      Span : constant Positive := High - Low + 1;
      Scale : constant Positive := M.Sums (0);
      Point : constant Natural := ((Tag - Low + 1) * Scale - 1) / Span;
      I, Value, Shift : Natural := 0;
   begin
      while M.Sums (I + 1) > Point loop
         I := I + 1;
      end loop;
      Value := M.Values (I);
      High := Low + Span * M.Sums (I) / Scale - 1;
      Low := Low + Span * M.Sums (I + 1) / Scale;
      for J in 0 .. I loop
         M.Sums (J) := M.Sums (J) + 8;
      end loop;
      if M.Sums (0) > 3_800 then
         Rescale (M);
      end if;
      loop
         if High < 32_768 then
            Shift := 0;
         elsif Low >= 32_768 then
            Shift := 32_768;
         elsif Low >= 16_384 and then High < 49_152 then
            Shift := 16_384;
         else
            exit;
         end if;
         High := 2 * (High - Shift) + 1;
         Low := 2 * (Low - Shift);
         Tag := 2 * (Tag - Shift) + Take (1);
      end loop;
      return Value;
   end Read;

   Selector, Count, Slot, Width : Natural;
begin
   if Total = 0 then
      for I in Sizes'Range loop
         T.Adaptive (I).Size := Sizes (I);
         for J in 0 .. Sizes (I) loop
            T.Adaptive (I).Sums (J) := Sizes (I) - J;
            T.Adaptive (I).Values (J) := J;
         end loop;
      end loop;
   end if;
   while Produced < Limit loop
      Selector := Read (7);
      if Selector < 4 then
         Put (Byte (Selector * 64 + Read (Selector)));
      else
         Count := Selector - 1;
         if Selector = 6 then
            Slot := Read (8);
            if Slot < 6 then
               Count := Slot + 5;
            elsif Slot = 26 then
               Count := 259;
            else
               Width := (Slot - 2) / 4;
               Count := 3 + (4 + (Slot - 2) mod 4) * 2 ** Width + Take (Width);
            end if;
         end if;
         Slot := Read (Selector);
         Copy (Distance_Code (Slot) + 1, Count);
      end if;
   end loop;
end Decode_Quantum;
