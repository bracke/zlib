with Zlib.Canonical_Codes; use Zlib.Canonical_Codes;

separate (Zlib.Cab_Reader)
procedure Expand
  (F : Folder; Needed : U64;
   Next_Block : not null access procedure (Data : out Byte_Array; Packed, Plain : out Natural);
   Emit : not null access procedure (Data : Byte_Array); Status : out Status_Code)
is
   Quantum : constant Boolean := F.Compression = 2;
   Capacity : constant Natural := 2 ** F.Bits;
   Window : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, Capacity - 1);
   Buffer : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 32_767);
   Frame : Byte_Array renames Buffer.Data.all;
   Input : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 65_534);
   Image : Byte_Array renames Input.Data.all;
   Start : constant Natural := 0;
   Total : U64 := 0;
   Produced, Limit, Bits, Pos, Packed : Natural := 0;
   type Numbers is array (Natural range <>) of Natural;
   type Model is record
      Size : Natural;
      Scales : Positive := 4;
      Values, Sums : Numbers (0 .. 64);
   end record;
   type Models is array (0 .. 8) of Model;
   type Tables is record
      Main, Secondary, Aligned, Pre : Tree;
      Main_Lens : Lengths (0 .. 655) := [others => 0];
      Secondary_Lens : Lengths (0 .. 248) := [others => 0];
      Adaptive : Models;
   end record;
   package Storage is new Heap_Objects (Tables);
   Work : Storage.Holder;
   T : Tables renames Work.Data.all;
   Recent : Numbers (0 .. 2) := [others => 1];
   Remaining, Kind, Padding : Natural := 0;
   File_Size : Long_Long_Integer := 0;

   --  LZX takes high bits first from little-endian words. Quantum uses
   --  bytes in wire order and can look ahead through its final code.
   function Take (Width : Natural) return Natural is
      V : Natural := 0;
      Index : Natural;
   begin
      for I in 1 .. Width loop
         Index := (if Quantum then Pos / 8 else Pos / 16 * 2 + 1 - Pos / 8 mod 2);
         V := V * 2;
         if Index < Bits / 8 then
            V := V + Natural (Image (Start + Index)) / (2 ** (7 - Pos mod 8)) mod 2;
         elsif not Quantum or else Pos >= Bits + 16 then
            raise Bad_Code;
         end if;
         Pos := Pos + 1;
      end loop;
      return V;
   end Take;
   function Symbol is new Read_Symbol (Take);

   procedure Put (B : Byte) is
   begin
      if Produced >= Limit then
         raise Bad_Code;
      end if;
      Window.Data (Natural ((Total + U64 (Produced)) mod U64 (Capacity))) := B;
      Frame (Produced) := B;
      Produced := Produced + 1;
   end Put;

   procedure Copy (Distance, Count : Natural) is
   begin
      if Distance not in 1 .. Natural (U64'Min (Total + U64 (Produced), U64 (Capacity)))
        or else Count > Limit - Produced
      then
         raise Bad_Code;
      end if;
      for I in 1 .. Count loop
         Put (Window.Data (Natural ((Total + U64 (Produced) - U64 (Distance)) mod U64 (Capacity))));
      end loop;
   end Copy;

   function Distance_Code (Slot : Natural; Align : Boolean := False) return Natural is
      Extra : constant Natural := (if Slot < 4 then 0 else Natural'Min (Slot / 2 - 1, (if Quantum then 19 else 17)));
      Base : Natural;
   begin
      if Slot < 4 then
         return Slot;
      end if;
      Base := (if Slot >= 36 and then not Quantum then (Slot - 34) * 2 ** 17
               else (2 + Slot mod 2) * 2 ** Extra);
      if Align and then Extra >= 3 then
         Base := Base + 8 * Take (Extra - 3);
         return Base + Symbol (T.Aligned);
      end if;
      return Base + Take (Extra);
   end Distance_Code;

   procedure Decode_Quantum is separate;
   procedure Decode_LZX is separate;
   History : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 32_768);
   Used : Natural := 0;
   procedure MSZIP is
      Lo : constant Byte := Byte (Used mod 256);
      Hi : constant Byte := Byte (Used / 256);
      Buffer : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Used + Packed + 3);
      Data : Byte_Array renames Buffer.Data.all;
      Local : Status_Code;
   begin
      if Image (0 .. 1) /= [16#43#, 16#4B#] then
         raise Bad_Code;
      end if;
      --  Supply the previous 32 KiB through a non-final stored block.
      Data (1 .. 5) := [0, Lo, Hi, not Lo, not Hi];
      Data (6 .. Used + 5) := History.Data (1 .. Used);
      Data (Used + 6 .. Data'Last) := Image (2 .. Packed - 1);
      declare
         Plain : constant Byte_Array := Inflate_Limited (Data, Raw_Deflate, Used + Limit, Local);
         Keep : constant Natural := Natural'Min (Used, 32_768 - Limit);
      begin
         if Local = Insufficient_Memory then
            raise Storage_Error;
         elsif Local /= Ok or else Plain'Length /= Used + Limit then
            raise Bad_Code;
         end if;
         Frame (0 .. Limit - 1) := Plain (Plain'First + Used .. Plain'Last);
         History.Data (1 .. Keep + Limit) := Plain (Plain'First + Used - Keep .. Plain'Last);
         Used := Keep + Limit;
      end;
   end MSZIP;
begin
   for Block in 1 .. F.Blocks loop
      exit when Total >= Needed;
      Next_Block (Image, Packed, Limit);
      Bits := Packed * 8;
      Pos := 0;
      Produced := 0;
      if F.Compression = 0 then
         Frame (0 .. Limit - 1) := Image (0 .. Limit - 1);
      elsif F.Compression = 1 then
         MSZIP;
      elsif Quantum then
         Decode_Quantum;
      else
         Decode_LZX;
      end if;
      Emit (Frame (0 .. Limit - 1));
      Total := Total + U64 (Limit);
   end loop;
   Status := Ok;
exception
   when Bad_Code | Constraint_Error =>
      Status := Invalid_Header;
end Expand;
