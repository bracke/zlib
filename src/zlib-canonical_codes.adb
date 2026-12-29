package body Zlib.Canonical_Codes is
   procedure Build (T : out Tree; Lens : Lengths; Complete : Boolean := False) is
      Free : Integer := 1;
      Next : Counts;
      Used : Natural := 0;
   begin
      T.Frequencies := [others => 0];
      for L of Lens loop
         if L > 0 then
            T.Frequencies (L) := T.Frequencies (L) + 1;
         end if;
      end loop;
      for L in Counts'Range loop
         Free := Free * 2 - T.Frequencies (L);
         if Free < 0 then
            raise Bad_Code;
         end if;
         T.Starts (L) := Used;
         Used := Used + T.Frequencies (L);
      end loop;
      if Free /= 0 and then (Complete or else (Used > 0 and then (Used /= 1 or else T.Frequencies (1) /= 1))) then
         raise Bad_Code;
      end if;
      Next := T.Starts;
      for I in Lens'Range loop
         if Lens (I) /= 0 then
            T.Symbols (Next (Lens (I))) := I - Lens'First;
            Next (Lens (I)) := Next (Lens (I)) + 1;
         end if;
      end loop;
   end Build;

   function Read_Symbol (T : Tree) return Natural is
      Code : Natural := 0;
   begin
      for L in Counts'Range loop
         Code := 2 * Code + Take (1);
         if Code < T.Frequencies (L) then
            return T.Symbols (T.Starts (L) + Code);
         end if;
         Code := Code - T.Frequencies (L);
      end loop;
      raise Bad_Code;
   end Read_Symbol;
end Zlib.Canonical_Codes;
