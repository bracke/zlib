separate (Zlib.Cab_Reader.Expand)
procedure Decode_LZX is
   Slots : constant Numbers (15 .. 21) := [30, 32, 34, 36, 38, 42, 50];
   Last : constant Natural := 255 + 8 * Slots (F.Bits);

   procedure Read_Lengths (Lens : in out Lengths) is
      Codes : Lengths (0 .. 19);
      I : Natural := Lens'First;
      Code, Count, Value : Natural;
   begin
      for L of Codes loop
         L := Take (4);
      end loop;
      Build (T.Pre, Codes, Complete => True);
      while I <= Lens'Last loop
         Code := Symbol (T.Pre);
         Count := 1;
         Value := 0;
         case Code is
            when 17 => Count := 4 + Take (4);
            when 18 => Count := 20 + Take (5);
            when others =>
               if Code = 19 then
                  Count := 4 + Take (1);
                  Code := Symbol (T.Pre);
                  if Code > 16 then
                     raise Bad_Code;
                  end if;
               end if;
               Value := (Lens (I) - Code) mod 17;
         end case;
         if Count > Lens'Last - I + 1 then
            raise Bad_Code;
         end if;
         Lens (I .. I + Count - 1) := [others => Value];
         I := I + Count;
      end loop;
   end Read_Lengths;

   procedure Start_Block is
      Lens : Lengths (0 .. 7);
   begin
      Pos := Pos + Padding;
      Padding := 0;
      Kind := Take (3);
      Remaining := Take (24);
      if Remaining = 0 or else U64 (Remaining) + U64 (Produced) > F.Plain - Total then
         raise Bad_Code;
      end if;
      case Kind is
         when 1 | 2 =>
            if Kind = 2 then
               for L of Lens loop
                  L := Take (3);
               end loop;
               Build (T.Aligned, Lens);
            end if;
            Read_Lengths (T.Main_Lens (0 .. 255));
            Read_Lengths (T.Main_Lens (256 .. Last));
            Build (T.Main, T.Main_Lens (0 .. Last), Complete => True);
            Read_Lengths (T.Secondary_Lens);
            Build (T.Secondary, T.Secondary_Lens);
         when 3 =>
            Pos := (Pos / 16 + 1) * 16;
            if Pos + 96 > Bits then
               raise Bad_Code;
            end if;
            for D of Recent loop
               D := Natural (U32 (Image, Start - Image'First + Pos / 8));
               Pos := Pos + 32;
            end loop;
            Padding := 8 * (Remaining mod 2);
         when others => raise Bad_Code;
      end case;
   end Start_Block;

   --  Undo the x86 translation only in the delivered frame. Back-references
   --  in later frames still refer to the untranslated bytes.
   procedure Translate is
      I : Natural := 0;
      Target, Here : Long_Long_Integer;
   begin
      while I + 10 < Limit loop
         if Frame (I) = 16#E8# then
            Target := Long_Long_Integer (U32 (Frame, I + 1));
            if Target >= 2 ** 31 then
               Target := Target - 2 ** 32;
            end if;
            Here := Long_Long_Integer (Total) + Long_Long_Integer (I);
            if Target >= -Here and then Target < File_Size then
               Target := (if Target < 0 then Target + File_Size else Target - Here) mod 2 ** 32;
               for J in 1 .. 4 loop
                  Frame (I + J) := Byte (Target mod 256);
                  Target := Target / 256;
               end loop;
            end if;
            I := I + 5;
         else
            I := I + 1;
         end if;
      end loop;
   end Translate;

   Code, Slot, Count, Distance : Natural;
begin
   if Total = 0 and then Take (1) /= 0 then
      File_Size := Long_Long_Integer (Take (16)) * 65_536;
      File_Size := File_Size + Long_Long_Integer (Take (16));
   end if;
   while Produced < Limit loop
      if Remaining = 0 then
         Start_Block;
      end if;
      Count := 1;
      if Kind = 3 then
         if Pos + 8 > Bits then
            raise Bad_Code;
         end if;
         Put (Image (Start + Pos / 8));
         Pos := Pos + 8;
      else
         Code := Symbol (T.Main);
         if Code < 256 then
            Put (Byte (Code));
         else
            Slot := (Code - 256) / 8;
            Count := 2 + Code mod 8;
            if Count = 9 then
               Count := Count + Symbol (T.Secondary);
            end if;
            if Slot < 3 then
               Distance := Recent (Slot);
               Recent (Slot) := Recent (0);
            else
               Distance := Distance_Code (Slot, Kind = 2) - 2;
               Recent (2) := Recent (1);
               Recent (1) := Recent (0);
            end if;
            Recent (0) := Distance;
            if Count > Remaining then
               raise Bad_Code;
            end if;
            Copy (Distance, Count);
         end if;
      end if;
      Remaining := Remaining - Count;
   end loop;
   if File_Size /= 0 and then Total < 2 ** 30 then
      Translate;
   end if;
end Decode_LZX;
