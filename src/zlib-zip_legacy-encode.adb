with Zlib.Deflate_Tables;
with Zlib.Heap_Objects;

separate (Zlib.ZIP_Legacy)
procedure Encode
  (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
   Write : not null access procedure (Data : Byte_Array);
   Method : Interfaces.Unsigned_16)
is
   package T renames Zlib.Deflate_Tables;
   type Slots is array (0 .. 65_535) of Natural;
   package Storage is new Heap_Objects (Slots);
   Dictionary : Storage.Holder;
   Head : Slots renames Dictionary.Data.all;
   Input : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 65_536);
   Data : Byte_Array renames Input.Data.all;
   Output : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 16_384);
   Used, Bits, Pool, Last : Natural := 0;

   procedure Put (Value, Width : Natural) is
   begin
      Pool := Pool + Value * 2 ** Bits;
      Bits := Bits + Width;
      while Bits >= 8 loop
         Used := Used + 1;
         Output.Data (Used) := Byte (Pool mod 256);
         Pool := Pool / 256;
         Bits := Bits - 8;
         if Used = Output.Data'Length then
            Write (Output.Data.all);
            Used := 0;
         end if;
      end loop;
   end Put;

   procedure Code (Value, Width : Natural) is
      V : Natural := Value;
      Result : Natural := 0;
   begin
      for I in 1 .. Width loop
         Result := Result * 2 + V mod 2;
         V := V / 2;
      end loop;
      Put (Result, Width);
   end Code;

   --  LZW codes are allocated in the order in which the decoder sees pairs.
   --  Keep the full dictionary frozen once the 13-bit code space fills.
   procedure Shrink is
      Width : Natural := 9;
      Next : Natural := 257;
      Old : Natural := 256;
      Keys : Storage.Holder;
      procedure Send (Item : Natural) is
      begin
         while Item >= 2 ** Width loop
            Put (256, Width);
            Put (1, Width);
            Width := Width + 1;
         end loop;
         Put (Item, Width);
      end Send;
   begin
      Head := [others => 0];
      loop
         Read (Data, Last);
         exit when Last = 0;
         for I in 1 .. Last loop
            declare
               B : constant Natural := Natural (Data (I));
               Key : constant Natural := 256 * Old + B;
               Index : Natural := (Old * 251 + B) mod Head'Length;
            begin
               while Head (Index) /= 0 and then Keys.Data (Index) /= Key loop
                  Index := (Index + 1) mod Head'Length;
               end loop;
               if Old = 256 then
                  Old := B;
               elsif Head (Index) /= 0 then
                  Old := Head (Index);
               else
                  Send (Old);
                  if Next < 8192 then
                     Keys.Data (Index) := Key;
                     Head (Index) := Next;
                     Next := Next + 1;
                  end if;
                  Old := B;
               end if;
            end;
         end loop;
      end loop;
      if Old /= 256 then
         Send (Old);
      end if;
   end Shrink;

   procedure Fixed (Symbol : Natural) is
   begin
      case Symbol is
         when 0 .. 143 => Code (48 + Symbol, 8);
         when 144 .. 255 => Code (400 + Symbol - 144, 9);
         when 256 .. 279 => Code (Symbol - 256, 7);
         when others => Code (192 + Symbol - 280, 8);
      end case;
   end Fixed;

   procedure Match (Distance, Length : Positive) is
      D : constant Natural := Distance - 1;
   begin
      case Method is
         when 9 =>
            if Length >= 258 then
               Fixed (285);
               Put (Length - 3, 16);
            else
               for I in reverse 257 .. 284 loop
                  if Length >= T.Length_Base (I) then
                     Fixed (I);
                     Put (Length - T.Length_Base (I), T.Length_Extra (I));
                     exit;
                  end if;
               end loop;
            end if;
            if Distance > 32_768 then
               Code (28 + D / 16_384, 5);
               Put (D mod 16_384, 14);
            else
               for I in reverse 0 .. 29 loop
                  if Distance >= T.Distance_Base (I) then
                     Code (I, 5);
                     Put (Distance - T.Distance_Base (I), T.Distance_Extra (I));
                     exit;
                  end if;
               end loop;
            end if;
         when 6 =>
            Put (0, 1);
            Put (D mod 64, 6);
            Code (63 - D / 64, 6);
            Code (63 - Natural'Min (63, Length - 2), 6);
            if Length >= 65 then
               Put (Length - 65, 8);
            end if;
         when others =>
            declare
               Mask : constant Natural := 2 ** (9 - Natural (Method)) - 1;
            begin
               Put (144, 8);
               Put ((D / 256) * (Mask + 1) + Natural'Min (Length - 3, Mask), 8);
               if Length - 3 >= Mask then
                  Put (Length - 3 - Mask, 8);
               end if;
               Put (D mod 256, 8);
            end;
      end case;
   end Match;

   procedure Literal (B : Natural) is
   begin
      if Method = 9 then
         Fixed (B);
      else
         if Method = 6 then
            Put (1, 1);
         end if;
         Put (B, 8);
         if Method /= 6 and then B = 144 then
            Put (0, 8);
         end if;
      end if;
   end Literal;

   procedure Block is
      Window : constant Natural := (case Method is
                                      when 9 => 65_536, when 6 => 4096,
                                      when others => 2 ** (7 + Natural (Method)));
      Limit : constant Natural := (case Method is
                                     when 9 => 65_536, when 6 => 320,
                                     when others => 257 + 2 ** (9 - Natural (Method)));
      Pos : Natural := 1;
      H, Prior, Length : Natural;
   begin
      Head := [others => 0];
      while Pos <= Last loop
         Length := 0;
         Prior := 0;
         if Last - Pos >= 3 then
            H := (Natural (Data (Pos)) * 251 + Natural (Data (Pos + 1)) * 31 + Natural (Data (Pos + 2))) mod 65_536;
            Prior := Head (H);
            Head (H) := Pos;
            if Prior > 0 and then Pos - Prior <= Window then
               while Length < Limit and then Pos + Length <= Last and then Data (Prior + Length) = Data (Pos + Length)
               loop
                  Length := Length + 1;
               end loop;
            end if;
         end if;
         if Length >= 4 then
            Match (Pos - Prior, Length);
            Pos := Pos + Length;
         else
            Literal (Natural (Data (Pos)));
            Pos := Pos + 1;
         end if;
      end loop;
   end Block;
begin
   if Method = 1 then
      Shrink;
   else
      if Method = 6 then
         --  Two complete six-bit trees with sixteen symbols per run.
         for Tree in 1 .. 2 loop
            Put (3, 8);
            for Run in 1 .. 4 loop
               Put (245, 8);
            end loop;
         end loop;
      elsif Method = 9 then
         Put (3, 3);
      else
         --  Empty follower lists leave the DLE match stream byte-aligned.
         for I in 1 .. 192 loop
            Put (0, 8);
         end loop;
      end if;
      loop
         Read (Data, Last);
         exit when Last = 0;
         Block;
      end loop;
      if Method = 9 then
         Fixed (256);
      end if;
   end if;
   if Bits > 0 then
      Put (0, 8 - Bits);
   end if;
   if Used > 0 then
      Write (Output.Data (1 .. Used));
   end if;
end Encode;
