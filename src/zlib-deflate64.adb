with Zlib.Canonical_Codes;
with Zlib.Deflate_Tables;
with Zlib.Heap_Bytes;
with Zlib.Heap_Objects;

package body Zlib.Deflate64 is
   use type Interfaces.Unsigned_64;
   package Tables renames Zlib.Deflate_Tables;
   use Canonical_Codes;
   type Workspace is record
      History : Byte_Array (0 .. 65_535);
      Buffer : Byte_Array (1 .. 8_192);
      Lit, Dist, Codes : Tree;
      Lens : Lengths (0 .. 319);
   end record;
   package Storage is new Heap_Objects (Workspace);
   Truncated, Bad_Distance, Bad_Size, Bad_Block : exception;

   procedure Decode
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Size : Interfaces.Unsigned_64; Status : out Status_Code)
   is
      Owner : Storage.Holder;
      W : Workspace renames Owner.Data.all;
      Pos, Last, Bits, Available, Cursor : Natural := 0;
      Total : Interfaces.Unsigned_64 := 0;
      Final : Boolean;
      function Take (Width : Natural) return Natural is
         Value : Natural;
      begin
         while Available < Width loop
            if Pos = Last then
               Read (W.Buffer, Last);
               if Last = 0 or else Last > W.Buffer'Length then
                  raise Truncated;
               end if;
               Pos := 0;
            end if;
            Pos := Pos + 1;
            Bits := Bits + Natural (W.Buffer (Pos)) * 2 ** Available;
            Available := Available + 8;
         end loop;
         Value := Bits mod 2 ** Width;
         Bits := Bits / 2 ** Width;
         Available := Available - Width;
         return Value;
      end Take;

      function Symbol is new Read_Symbol (Take);

      procedure Put (B : Byte) is
      begin
         if Total = Size then
            raise Bad_Size;
         end if;
         W.History (Cursor) := B;
         Cursor := Cursor + 1;
         Total := Total + 1;
         if Cursor = W.History'Length then
            Write (W.History);
            Cursor := 0;
         end if;
      end Put;

      procedure Dynamic is
         Literals : constant Natural := 257 + Take (5);
         Distances : constant Natural := 1 + Take (5);
         N : constant Natural := 4 + Take (4);
         Index, Value, Run : Natural := 0;
      begin
         if Literals > 286 then
            raise Bad_Code;
         end if;
         W.Lens := [others => 0];
         for I in 0 .. N - 1 loop
            W.Lens (Tables.Code_Length_Order (I)) := Take (3);
         end loop;
         Build (W.Codes, W.Lens (0 .. 18), True);
         while Index < Literals + Distances loop
            Value := Symbol (W.Codes);
            case Value is
               when 16 =>
                  if Index = 0 then
                     raise Bad_Code;
                  end if;
                  Value := W.Lens (Index - 1);
                  Run := 3 + Take (2);
               when 17 => Value := 0; Run := 3 + Take (3);
               when 18 => Value := 0; Run := 11 + Take (7);
               when others => Run := 1;
            end case;
            if Run > Literals + Distances - Index then
               raise Bad_Code;
            end if;
            W.Lens (Index .. Index + Run - 1) := [others => Value];
            Index := Index + Run;
         end loop;
         if W.Lens (256) = 0 then
            raise Bad_Code;
         end if;
         Build (W.Lit, W.Lens (0 .. Literals - 1));
         Build (W.Dist, W.Lens (Literals .. Index - 1));
      end Dynamic;

      procedure Compressed is
         S, Length, Distance : Natural;
      begin
         loop
            S := Symbol (W.Lit);
            exit when S = 256;
            if S < 256 then
               Put (Byte (S));
            elsif S > 285 then
               raise Bad_Code;
            else
               --  Method 9 extends code 285 and adds two distance codes.
               Length := (if S = 285 then 3 + Take (16)
                          else Tables.Length_Base (S) + Take (Tables.Length_Extra (S)));
               S := Symbol (W.Dist);
               Distance := (if S >= 30 then 32_769 + (S - 30) * 16_384 + Take (14)
                            else Tables.Distance_Base (S) + Take (Tables.Distance_Extra (S)));
               if Interfaces.Unsigned_64 (Distance) > Total then
                  raise Bad_Distance;
               end if;
               for I in 1 .. Length loop
                  Put (W.History ((Cursor - Distance) mod 65_536));
               end loop;
            end if;
         end loop;
      end Compressed;
   begin
      loop
         Final := Take (1) = 1;
         case Take (2) is
            when 0 =>
               Bits := 0;
               Available := 0;
               declare
                  N : constant Natural := Take (16);
               begin
                  if Take (16) /= 65_535 - N then
                     raise Bad_Block;
                  end if;
                  for I in 1 .. N loop
                     Put (Byte (Take (8)));
                  end loop;
               end;
            when 1 =>
               Build (W.Lit, [0 .. 143 => 8, 144 .. 255 => 9, 256 .. 279 => 7, 280 .. 287 => 8]);
               Build (W.Dist, [0 .. 31 => 5]);
               Compressed;
            when 2 =>
               Dynamic;
               Compressed;
            when others => raise Bad_Block;
         end case;
         exit when Final;
      end loop;
      if Pos /= Last or else Total /= Size then
         raise Bad_Size;
      end if;
      if Cursor > 0 then
         Write (W.History (0 .. Cursor - 1));
      end if;
      Status := Ok;
   exception
      when Bad_Size => Status := Invalid_Checksum;
      when Bad_Block => Status := Invalid_Block_Type;
      when Bad_Distance => Status := Invalid_Distance;
      when Bad_Code => Status := Invalid_Huffman_Code;
      when Truncated => Status := Unexpected_End_Of_Input;
      when Storage_Error => Status := Insufficient_Memory;
   end Decode;

   function Expand (Data : Byte_Array; Size : Natural; Status : out Status_Code) return Byte_Array is
      Result : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Size);
      Pos, Used : Natural := 0;
      procedure Read (B : out Byte_Array; N : out Natural) is
      begin
         N := Natural'Min (Data'Length - Pos, B'Length);
         if N > 0 then
            B (B'First .. B'First + N - 1) := Data (Data'First + Pos .. Data'First + (Pos + N - 1));
            Pos := Pos + N;
         end if;
      end Read;
      procedure Write (B : Byte_Array) is
      begin
         Result.Data (Used + 1 .. Used + B'Length) := B;
         Used := Used + B'Length;
      end Write;
   begin
      Decode (Read'Access, Write'Access, Interfaces.Unsigned_64 (Size), Status);
      if Pos /= Data'Length and then Status = Ok then
         Status := Invalid_Checksum;
      end if;
      if Status /= Ok then
         return [];
      end if;
      return Result.Data.all;
   end Expand;
end Zlib.Deflate64;
