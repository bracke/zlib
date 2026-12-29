with Ada.Containers.Vectors;
with Zlib.Heap_Bytes;

package body Zlib.ZIP_Legacy is
   use type Interfaces.Unsigned_16;
   subtype Wide is Interfaces.Unsigned_64;
   use type Wide;
   Malformed, Short : exception;

   procedure Encode
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Method : Interfaces.Unsigned_16) is separate;

   package Bytes is new Ada.Containers.Vectors (Positive, Byte);
   function Image is new Heap_Bytes.Vector_To_Array (Bytes);

   function Pack (Plain : Byte_Array; Method : Interfaces.Unsigned_16) return Byte_Array is
      Offset : Natural := 0;
      Output : Bytes.Vector;
      procedure Read (Data : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Data'Length, Plain'Length - Offset);
         if Count > 0 then
            Data (Data'First .. Data'First + Count - 1) :=
              Plain (Plain'First + Offset .. Plain'First + Offset + Count - 1);
            Offset := Offset + Count;
         end if;
      end Read;
      procedure Write (Data : Byte_Array) is
      begin
         for B of Data loop
            Output.Append (B);
         end loop;
      end Write;
   begin
      Encode (Read'Access, Write'Access, Method);
      return Image (Output);
   end Pack;

   procedure Decode
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Method, Flags : Interfaces.Unsigned_16; Size : Wide; Status : out Status_Code)
   is
      Source : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 8192);
      Window : constant Heap_Bytes.Holder := Heap_Bytes.Filled (0, 8191, 0);
      Next, Last, Pool, Bits, Cursor : Natural := 0;
      Total : Wide := 0;

      function Take (Width : Natural) return Natural is
         Value : Natural;
      begin
         while Bits < Width loop
            if Next = Last then
               Read (Source.Data.all, Last);
               if Last = 0 then
                  raise Short;
               end if;
               Next := 0;
            end if;
            Next := Next + 1;
            Pool := Pool + 2 ** Bits * Natural (Source.Data (Next));
            Bits := Bits + 8;
         end loop;
         Value := Pool mod 2 ** Width;
         Pool := Pool / 2 ** Width;
         Bits := Bits - Width;
         return Value;
      end Take;

      procedure Emit (Value : Natural) is
      begin
         if Total = Size then
            raise Malformed;
         end if;
         Window.Data (Cursor) := Byte (Value);
         Total := Total + 1;
         Cursor := (Cursor + 1) mod 8192;
         if Cursor = 0 then
            Write (Window.Data.all);
         end if;
      end Emit;

      procedure Copy (Distance, Length : Positive) is
      begin
         for I in 1 .. Length loop
            Emit (Natural (Window.Data ((8192 + Cursor - Distance) mod 8192)));
         end loop;
      end Copy;

      procedure Shrink is
         --  A partial clear releases leaves only. Codes are reused in ascending order.
         Prefix : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 16383);
         Suffix : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 8191);
         State : constant Heap_Bytes.Holder := Heap_Bytes.Filled (0, 8191, 0);
         Stack : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 8192);
         Width : Natural := 9;
         Free : Natural := 257;
         Old : Natural := 256;
         First : Natural := 0;

         function Parent (I : Natural) return Natural is
           (Natural (Prefix.Data (2 * I)) + 256 * Natural (Prefix.Data (2 * I + 1)));

         procedure Clear is
         begin
            for I in 257 .. 8191 loop
               if State.Data (I) /= 0 and then Parent (I) > 256 then
                  State.Data (Parent (I)) := 2;
               end if;
            end loop;
            for I in 257 .. 8191 loop
               State.Data (I) := (if State.Data (I) = 2 then 1 else 0);
            end loop;
            Free := 257;
         end Clear;
      begin
         while Total < Size loop
            declare
               Code : constant Natural := Take (Width);
               Item : Natural := Code;
               Depth : Natural := 0;
            begin
               if Code = 256 then
                  case Take (Width) is
                     when 1 =>
                        if Width = 13 then
                           raise Malformed;
                        end if;
                        Width := Width + 1;
                     when 2 => Clear;
                     when others => raise Malformed;
                  end case;
               else
                  while Free < 8192 and then State.Data (Free) /= 0 loop
                     Free := Free + 1;
                  end loop;
                  if Item > 256 and then State.Data (Item) = 0 then
                     if Item /= Free or else Old = 256 then
                        raise Malformed;
                     end if;
                     Depth := 1;
                     Stack.Data (1) := Byte (First);
                     Item := Old;
                  end if;
                  while Item > 256 loop
                     if Depth = 8192 or else State.Data (Item) = 0 then
                        raise Malformed;
                     end if;
                     Depth := Depth + 1;
                     Stack.Data (Depth) := Suffix.Data (Item);
                     Item := Parent (Item);
                  end loop;
                  First := Item;
                  Emit (First);
                  for I in reverse 1 .. Depth loop
                     Emit (Natural (Stack.Data (I)));
                  end loop;
                  if Old /= 256 and then Free < 8192 then
                     Prefix.Data (2 * Free) := Byte (Old mod 256);
                     Prefix.Data (2 * Free + 1) := Byte (Old / 256);
                     Suffix.Data (Free) := Byte (First);
                     State.Data (Free) := 1;
                  end if;
                  Old := Code;
               end if;
            end;
         end loop;
      end Shrink;

      procedure Reduce is
         Lists : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 16383);
         Previous : Natural := 0;
         Base : constant Positive := 2 ** (9 - Natural (Method));
         function Symbol return Natural is
            At_List : constant Natural := Previous * 64;
            N : constant Natural := Natural (Lists.Data (At_List));
            Width : Positive := 1;
            Index : Natural;
         begin
            if N = 0 or else Take (1) = 1 then
               Previous := Take (8);
            else
               while 2 ** Width < N loop
                  Width := Width + 1;
               end loop;
               Index := Take (Width);
               if Index >= N then
                  raise Malformed;
               end if;
               Previous := Natural (Lists.Data (At_List + 1 + Index));
            end if;
            return Previous;
         end Symbol;
      begin
         for I in reverse 0 .. 255 loop
            Lists.Data (64 * I) := Byte (Take (6));
            for J in 1 .. Natural (Lists.Data (64 * I)) loop
               Lists.Data (64 * I + J) := Byte (Take (8));
            end loop;
         end loop;
         while Total < Size loop
            declare
               Value : constant Natural := Symbol;
            begin
               if Value /= 144 then
                  Emit (Value);
               else
                  declare
                     Code : constant Natural := Symbol;
                     Length : Natural := Code mod Base;
                  begin
                     if Code = 0 then
                        Emit (144);
                     else
                        if Length = Base - 1 then
                           Length := Length + Symbol;
                        end if;
                        Copy (256 * (Code / Base) + Symbol + 1, Length + 3);
                     end if;
                  end;
               end if;
            end;
         end loop;
      end Reduce;

      procedure Implode is
         Coded : constant Boolean := (Flags and 4) /= 0;
         Low : constant Positive := (if (Flags and 2) /= 0 then 7 else 6);
         type Array_Of_Counts is array (1 .. 16) of Natural;
         type Tree is record
            Counts : Array_Of_Counts;
            Symbols : Byte_Array (0 .. 255);
         end record;
         Literals, Lengths, Distances : Tree;

         procedure Load (T : out Tree; N : Positive) is
            Lens : Byte_Array (0 .. 255);
            Pos : Natural := 0;
            Space : Natural := 1;
         begin
            T.Counts := [others => 0];
            for I in 1 .. Take (8) + 1 loop
               declare
                  Value : constant Natural := Take (8);
                  Len : constant Positive := 1 + Value mod 16;
                  Run : constant Positive := 1 + Value / 16;
               begin
                  if Run > N - Pos then
                     raise Malformed;
                  end if;
                  Lens (Pos .. Pos + Run - 1) := [others => Byte (Len)];
                  T.Counts (Len) := T.Counts (Len) + Run;
                  Pos := Pos + Run;
               end;
            end loop;
            if Pos /= N then
               raise Malformed;
            end if;
            Pos := 0;
            for Len in T.Counts'Range loop
               if 2 * Space < T.Counts (Len) then
                  raise Malformed;
               end if;
               Space := Space * 2 - T.Counts (Len);
               for I in 0 .. N - 1 loop
                  if Lens (I) = Byte (Len) then
                     T.Symbols (Pos) := Byte (I);
                     Pos := Pos + 1;
                  end if;
               end loop;
            end loop;
            if Space /= 0 then
               raise Malformed;
            end if;
         end Load;

         function Symbol (T : Tree) return Natural is
            Code, Pos : Natural := 0;
         begin
            for Count of T.Counts loop
               Code := Code * 2 + 1 - Take (1);
               if Code < Count then
                  return Natural (T.Symbols (Pos + Code));
               end if;
               Pos := Pos + Count;
               Code := Code - Count;
            end loop;
            raise Malformed;
         end Symbol;
      begin
         if Coded then
            Load (Literals, 256);
         end if;
         Load (Lengths, 64);
         Load (Distances, 64);
         while Total < Size loop
            if Take (1) = 1 then
               Emit (if Coded then Symbol (Literals) else Take (8));
            else
               declare
                  Bottom : constant Natural := Take (Low);
                  Distance : constant Positive := 1 + Bottom + Symbol (Distances) * 2 ** Low;
                  Length : Natural := Symbol (Lengths);
               begin
                  if Length = 63 then
                     Length := Length + Take (8);
                  end if;
                  Copy (Distance, Length + (if Coded then 3 else 2));
               end;
            end if;
         end loop;
      end Implode;
   begin
      case Method is
         when 1 => Shrink;
         when 2 .. 5 => Reduce;
         when 6 => Implode;
         when others => Status := Unsupported_Method; return;
      end case;
      if Next /= Last then
         raise Malformed;
      end if;
      if Cursor > 0 then
         Write (Window.Data (0 .. Cursor - 1));
      end if;
      Status := Ok;
   exception
      when Malformed => Status := Invalid_Huffman_Code;
      when Short => Status := Unexpected_End_Of_Input;
      when Storage_Error => Status := Insufficient_Memory;
   end Decode;

   function Expand
     (Data : Byte_Array; Method, Flags : Interfaces.Unsigned_16; Size : Natural;
      Status : out Status_Code) return Byte_Array is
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
      Decode (Read'Access, Write'Access, Method, Flags, Wide (Size), Status);
      if Pos /= Data'Length and then Status = Ok then
         Status := Invalid_Checksum;
      end if;
      if Status /= Ok then
         return [];
      end if;
      return Result.Data.all;
   end Expand;
end Zlib.ZIP_Legacy;
