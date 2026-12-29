with Zlib.PPMd7;
with Zlib.Canonical_Codes;

separate (Zlib.Rar_Reader)
procedure Decode
  (Paths : Text_Array; Members : Member_Vectors.Vector; Target : Positive;
   Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
   Status : out Status_Code; Password : String; Budget : Size_Type; Allow_Unverified : Boolean)
is
   use Canonical_Codes;
   package IO renames Ada.Streams.Stream_IO;
   subtype U32 is Interfaces.Unsigned_32;
   Bad_Data, Unsupported, Stopped, Bad_CRC : exception;
   type Filter is record
      Start : Wide;
      Length, Kind, Channels, Red : Natural;
   end record;
   package Filters is new Ada.Containers.Vectors (Positive, Filter);
   type Program is record
      Kind, Size : Natural;
   end record;
   package Programs is new Ada.Containers.Vectors (Natural, Program);
   Known : Programs.Vector;
   Recent_Filter : Natural := 0;
   type Tables is record
      Main, Dist, Low, Rep, Codes : Tree;
      Lens : Lengths (0 .. 445) := [others => 0];
   end record;
   package Table_Storage is new Heap_Objects (Tables);
   Owner : Table_Storage.Holder;
   T : Tables renames Owner.Data.all;
   Ready : Boolean := False;
   Previous_Low, Repeats : Natural := 0;
   File, Pending_Output : IO.File_Type;
   --  Legacy RAR has no password verifier. Keep encrypted output private
   --  until all the available integrity checks have succeeded.
   procedure Close_Files is
   begin
      if IO.Is_Open (File) then
         IO.Close (File);
      end if;
      if IO.Is_Open (Pending_Output) then
         IO.Close (Pending_Output);
      end if;
   end Close_Files;
   First : Positive := Target;
   Available, Next : Wide := 0;
   Last_Length, Model_Limit : Natural := 0;
   Recent : array (0 .. 3) of Wide := [others => 0];
   Model : PPMd7.RAR_Model;
   History : Heap_Bytes.Stream_Holder;
   Room, Maximum : Wide := 0;
   function Previous (Distance : Wide) return Byte is
     (Byte (History.Data (SE (1 + (Next - Distance) mod Room))));

   --  Grow only as bytes arrive. Until the declared window fills there is
   --  no wrap, so a resize preserves the order of every pending match.
   procedure Grow is
      Size : constant Wide := Room + Wide'Min (Room, Maximum - Room);
      Buffer : Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (SE (Size));
      Old : constant Heap_Bytes.Stream_Access := History.Data;
   begin
      Buffer.Data (1 .. SE (Room)) := Old.all;
      History.Data := Buffer.Data;
      Buffer.Data := Old;
      Next := Room;
      Room := Size;
   end Grow;

   Input : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (16_384);
   Output : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 16_384);

   procedure Unpack (M : Member; Deliver : Boolean) is
      Key : RC.Context;
      Left : Wide := M.Packed;
      Pos, Last, Bits_Left, Pending, Used : Natural := 0;
      Produced : Wide := 0;
      Current : Natural := 0;
      End_File : Boolean := False;
      Queue : Filters.Vector;
      Head : Positive := 1;
      Boundary : Wide := M.Payload;
      Group_End : Wide := M.Payload;
      Group_Last : Positive := 1;
      CRC : CryptoLib.Checksums.CRC32_State;
      Part_Index : Natural := 0;
      Part_Left : Wide := 0;
      Packed_CRC : CryptoLib.Checksums.CRC32_State;

      procedure Read_Parts (Data : out RC.Bytes) is
         Cursor : SE := Data'First;
      begin
         while Cursor <= Data'Last loop
            if Part_Left = 0 then
               Part_Index := Part_Index + 1;
               declare
                  P : Segment renames M.Parts (Part_Index);
               begin
                  if IO.Is_Open (File) then
                     IO.Close (File);
                  end if;
                  Zlib.Native_Files.Open (File, IO.In_File, To_String (Paths (P.Volume)), Form => "shared=no");
                  IO.Set_Index (File, IO.Count (P.Offset + 1));
                  Part_Left := P.Size;
                  CryptoLib.Checksums.CRC32_Reset (Packed_CRC);
               end;
            end if;
            declare
               P : Segment renames M.Parts (Part_Index);
               N : constant Natural := Natural (Wide'Min (Part_Left, Wide (Data'Last - Cursor + 1)));
               Chunk : RC.Bytes renames Data (Cursor .. Cursor + SE (N) - 1);
            begin
               if not Read_Exact (File, N, Chunk) then
                  raise Bad_Data;
               end if;
               Part_Left := Part_Left - Wide (N);
               Cursor := Cursor + SE (N);
               if P.Check then
                  CryptoLib.Checksums.CRC32_Update (Packed_CRC, Chunk);
                  if Part_Left = 0 and then CryptoLib.Checksums.CRC32_Value (Packed_CRC) /= P.CRC then
                     raise Bad_CRC;
                  end if;
               end if;
            end;
         end loop;
      end Read_Parts;

      function Octet return Natural is
      begin
         if Pos = Last then
            Last := Natural (Wide'Min (Left, Input.Data'Length));
            if Last = 0 then
               raise Bad_Data;
            end if;
            Read_Parts (Input.Data (1 .. SE (Last)));
            if Key.Mode /= RC.Clear then
               RC.Decrypt (Key, Input.Data (1 .. SE (Last)));
            end if;
            Left := Left - Wide (Last);
            Pos := 0;
         end if;
         Pos := Pos + 1;
         return Natural (Input.Data (Ada.Streams.Stream_Element_Offset (Pos)));
      end Octet;

      function Take (Width : Natural) return Natural is
         Value : Natural := 0;
         N : Natural := Width;
         K : Natural;
      begin
         if not M.Legacy and then N > Bits_Left then
            raise Bad_Data;
         end if;
         if not M.Legacy then
            Bits_Left := Bits_Left - N;
         end if;
         while N > 0 loop
            if Pending = 0 then
               Current := Octet;
               Pending := 8;
            end if;
            K := Natural'Min (N, Pending);
            Pending := Pending - K;
            Value := Value * 2 ** K + Current / 2 ** Pending mod 2 ** K;
            N := N - K;
         end loop;
         return Value;
      end Take;

      function Symbol is new Read_Symbol (Take);
      procedure Put (B : Byte);
      procedure Legacy_Filter (Read : not null access function return Natural) is
         Flags : constant Natural := Read.all;
         Size : Natural := Flags mod 8 + 1;
         Data : Heap_Bytes.Holder;
         Bit : Natural := 0;
         Index : Natural := Recent_Filter;
         Start : Wide;
         N, Kind, Mask : Natural;
         Reg : array (0 .. 6) of Natural := [others => 0];

         function Bits (Width : Natural) return Natural is
            Result : Natural := 0;
         begin
            if Width > Size * 8 - Bit then
               raise Bad_Data;
            end if;
            for J in 1 .. Width loop
               Result := Result * 2 + Natural (Data.Data (Bit / 8 + 1)) / 2 ** (7 - Bit mod 8) mod 2;
               Bit := Bit + 1;
            end loop;
            return Result;
         end Bits;

         function Number return Natural is
            X : Natural;
         begin
            case Bits (2) is
               when 0 => return Bits (4);
               when 1 =>
                  X := Bits (8);
                  if X < 16 then
                     raise Unsupported;
                  end if;
                  return X;
               when 2 => return Bits (16);
               when others =>
                  if Bits (1) /= 0 then
                     raise Unsupported;
                  end if;
                  return Bits (31);
            end case;
         end Number;

         --  Recognize the standard RAR programs by their length and CRC.
         --  The program itself is never executed.
         function Identify return Natural is
            Length : constant Natural := Number;
            CRC : CryptoLib.Checksums.CRC32_State;
            Sum, B : Byte := 0;
            ID : Interfaces.Unsigned_64;
         begin
            if Length not in 1 .. (Size * 8 - Bit) / 8 then
               raise Bad_Data;
            end if;
            CryptoLib.Checksums.CRC32_Reset (CRC);
            for J in 1 .. Length loop
               B := Byte (Bits (8));
               Sum := Sum xor B;
               CryptoLib.Checksums.CRC32_Update (CRC, Ada.Streams.Stream_Element (B));
            end loop;
            if Sum /= 0 then
               raise Bad_Data;
            end if;
            ID := Interfaces.Shift_Left (Interfaces.Unsigned_64 (Length), 32)
              or Interfaces.Unsigned_64 (CryptoLib.Checksums.CRC32_Value (CRC));
            case ID is
               when 16#1D_0E06_077D# => return 0;
               when 16#35_AD57_6887# => return 1;
               when 16#39_3CD7_E57E# => return 2;
               when 16#95_1C2C_5DC8# => return 4;
               when 16#D8_BC85_E701# => return 5;
               when 16#78_3769_893F# => return 6;
               when others => raise Unsupported;
            end case;
         end Identify;
      begin
         if Size = 7 then
            Size := 7 + Read.all;
         elsif Size = 8 then
            Size := 256 * Read.all;
            Size := Size + Read.all;
         end if;
         Heap_Bytes.Allocate (Data, Size);
         for B of Data.Data.all loop
            B := Byte (Read.all);
         end loop;
         if Flags >= 128 then
            Index := Number;
            if Index = 0 then
               Known.Clear;
            else
               Index := Index - 1;
            end if;
            Recent_Filter := Index;
         end if;
         if Index > Natural (Known.Length) or else Index >= 1_024 then
            raise Bad_Data;
         end if;
         Start := Wide (Number);
         if Flags / 64 mod 2 = 1 then
            Start := Start + 258;
         end if;
         if Flags / 32 mod 2 = 1 then
            N := Number;
         elsif Index < Natural (Known.Length) then
            N := Known (Index).Size;
         else
            raise Bad_Data;
         end if;
         if Start > M.Payload - Produced or else Wide (N) not in 1 ..
           Wide'Min (Maximum, M.Payload - Produced - Start)
         then
            raise Bad_Data;
         end if;
         Start := Start + Produced;
         Reg (4) := N;
         if Flags / 16 mod 2 = 1 then
            Mask := Bits (7);
            for I in Reg'Range loop
               if Mask / 2 ** I mod 2 = 1 then
                  Reg (I) := Number;
               end if;
            end loop;
         end if;
         if Index = Natural (Known.Length) then
            Kind := Identify;
            Known.Append (Program'(Kind, N));
         else
            Kind := Known (Index).Kind;
            Known (Index).Size := N;
         end if;
         if Reg (4) /= N or else (Kind in 0 | 5 and then Reg (0) not in 1 .. 128)
           or else (Kind = 4 and then (Reg (0) not in 4 .. N or else Reg (1) > 2))
         then
            raise Bad_Data;
         end if;
         if Flags / 8 mod 2 = 1 and then Number > (Size * 8 - Bit) / 8 then
            raise Bad_Data;
         end if;
         if Head > Queue.Last_Index then
            Queue.Clear;
            Head := 1;
            Boundary := Start;
            Group_End := Boundary + Wide (N);
            Group_Last := 1;
         elsif Start < Queue.Last_Element.Start then
            raise Bad_Data;
         end if;
         Queue.Append (Filter'(Start, N, Kind, Reg (0), Reg (1)));
      end Legacy_Filter;
      procedure Read_PPMd is
         Local : Status_Code;
         procedure Copy (Distance, Length : Positive) is
         begin
            if Wide (Distance) > Available or else Wide (Length) > M.Payload - Produced then
               raise Bad_Data;
            end if;
            for I in 1 .. Length loop
               Put (Previous (Wide (Distance)));
            end loop;
         end Copy;
         function Get return Natural is (if Pending = 7 then Take (7) else Octet);
      begin
         PPMd7.Decode_RAR (Model, Get'Access, Put'Access, Copy'Access, Legacy_Filter'Access, End_File, Local,
                           Model_Limit);
         if Local = Insufficient_Memory then
            raise Storage_Error;
         elsif Local = Unsupported_Method then
            raise Unsupported;
         elsif Local /= Ok then
            raise Bad_Data;
         end if;
         Ready := False;
      end Read_PPMd;

      procedure Read_Tables is
         I, B, Run : Natural := 0;
         Header : Lengths (0 .. 19);
         Count : constant Natural := (if M.Legacy then 404 elsif M.Extended then 446 else 430);
      begin
         if M.Legacy then
            Pending := 0;
            while Take (1) /= 0 loop
               Read_PPMd;
               if End_File then
                  return;
               end if;
            end loop;
            if Take (1) = 0 then
               T.Lens := [others => 0];
            end if;
            Previous_Low := 0;
            Repeats := 0;
         end if;
         while I < 20 loop
            B := Take (4);
            Run := 1;
            if B = 15 then
               Run := Take (4);
               if Run = 0 then
                  Run := 1;
               else
                  Run := Run + 2;
                  B := 0;
               end if;
            end if;
            if Run > 20 - I then
               raise Bad_Code;
            end if;
            Header (I .. I + Run - 1) := [others => B];
            I := I + Run;
         end loop;
         Build (T.Codes, Header);
         I := 0;
         while I < Count loop
            B := Symbol (T.Codes);
            Run := 1;
            if B >= 16 then
               Run := (if B mod 2 = 0 then Take (3) + 3 else Take (7) + 11);
               if B >= 18 then
                  B := 0;
               elsif I = 0 then
                  raise Bad_Code;
               else
                  B := T.Lens (I - 1);
               end if;
            elsif M.Legacy then
               B := (B + T.Lens (I)) mod 16;
            end if;
            if Run > Count - I then
               raise Bad_Code;
            end if;
            T.Lens (I .. I + Run - 1) := [others => B];
            I := I + Run;
         end loop;
         if M.Legacy then
            Build (T.Main, T.Lens (0 .. 298));
            Build (T.Dist, T.Lens (299 .. 358));
            Build (T.Low, T.Lens (359 .. 375));
            Build (T.Rep, T.Lens (376 .. 403));
         else
            Build (T.Main, T.Lens (0 .. 305));
            Build (T.Dist, T.Lens (306 .. Count - 61));
            Build (T.Low, T.Lens (Count - 60 .. Count - 45));
            Build (T.Rep, T.Lens (Count - 44 .. Count - 1));
         end if;
         Ready := True;
      end Read_Tables;

      procedure Flush is
         Continue : Boolean := True;
      begin
         if Used > 0 then
            for I in 1 .. Used loop
               CryptoLib.Checksums.CRC32_Update (CRC, Ada.Streams.Stream_Element (Output.Data (I)));
            end loop;
            if Deliver and then Key.Mode /= RC.Clear then
               declare
                  View : RC.Bytes (1 .. SE (Used)) with Import, Address => Output.Data.all'Address;
               begin
                  if not IO.Is_Open (Pending_Output) then
                     IO.Create (Pending_Output, IO.Out_File);
                  end if;
                  IO.Write (Pending_Output, View);
               end;
            elsif Deliver then
               Consumer (Output.Data (1 .. Used), Continue);
               if not Continue then
                  raise Stopped;
               end if;
            end if;
            Used := 0;
         end if;
      end Flush;

      procedure Send (B : Byte) is
      begin
         Used := Used + 1;
         Output.Data (Used) := B;
         if Used = Output.Data'Length then
            Flush;
         end if;
      end Send;

      procedure Transform (F : Filter; Data : in out Byte_Array) is
         function Raw (J : Natural) return Byte is (Data (Data'First + J));
         Block : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, F.Length - 1);
         B : Byte_Array renames Block.Data.all;
         I, Source : Natural := 0;
         V, Origin : U32;
         procedure Media is
            function Signed (B : Byte) return Integer is (if B < 128 then Integer (B) else Integer (B) - 256);
            procedure Audio (Channel : Natural) is
               D, Weight : array (1 .. 3) of Integer := [others => 0];
               Cost : array (0 .. 6) of Natural := [others => 0];
               Previous, Change, Count, Predicted, Residual, Best : Integer := 0;
            begin
               I := Channel;
               while I < F.Length loop
                  D := [Change, Change - D (1), D (2)];
                  Predicted := 8 * Previous;
                  Residual := 8 * Signed (Raw (Source));
                  Cost (0) := Cost (0) + abs Residual;
                  for K in D'Range loop
                     Predicted := Predicted + Weight (K) * D (K);
                     Cost (2 * K - 1) := Cost (2 * K - 1) + abs (Residual - D (K));
                     Cost (2 * K) := Cost (2 * K) + abs (Residual + D (K));
                  end loop;
                  B (I) := Byte ((Predicted mod 2048) / 8) - Raw (Source);
                  Change := Signed (B (I) - Byte (Previous));
                  Previous := Natural (B (I));
                  if Count mod 32 = 0 then
                     Best := 0;
                     for K in 1 .. 6 loop
                        if Cost (K) < Cost (Best) then
                           Best := K;
                        end if;
                     end loop;
                     if Best > 0 then
                        declare
                           W : Integer renames Weight ((Best + 1) / 2);
                        begin
                           if Best mod 2 = 1 and then W >= -16 then
                              W := W - 1;
                           elsif Best mod 2 = 0 and then W < 16 then
                              W := W + 1;
                           end if;
                        end;
                     end if;
                     Cost := [others => 0];
                  end if;
                  Count := Count + 1;
                  I := I + F.Channels;
                  Source := Source + 1;
               end loop;
            end Audio;
         begin
            case F.Kind is
               when 4 =>
                  for Channel in 0 .. 2 loop
                     declare
                        Pixel : Byte := 0;
                        Above, Corner, A, C, D : Integer;
                     begin
                        I := Channel;
                        while I < F.Length loop
                           if I >= F.Channels then
                              Above := Integer (B (I - F.Channels + 3));
                              Corner := Integer (B (I - F.Channels));
                              A := abs (Above - Corner);
                              C := abs (Integer (Pixel) - Corner);
                              D := abs (Above + Integer (Pixel) - 2 * Corner);
                              if A > Integer'Min (C, D) then
                                 Pixel := Byte (if C <= D then Above else Corner);
                              end if;
                           end if;
                           Pixel := Pixel - Raw (Source);
                           B (I) := Pixel;
                           Source := Source + 1;
                           I := I + 3;
                        end loop;
                     end;
                  end loop;
                  I := F.Red;
                  while I + 2 < F.Length loop
                     B (I) := B (I) + B (I + 1);
                     B (I + 2) := B (I + 2) + B (I + 1);
                     I := I + 3;
                  end loop;
               when 5 =>
                  for Channel in 0 .. F.Channels - 1 loop
                     Audio (Channel);
                  end loop;
               when 6 =>
                  for J in B'Range loop
                     B (J) := Raw (J);
                  end loop;
                  --  RAR's IA-64 transform modifies the low 20 displacement bits.
                  declare
                     subtype U64 is Interfaces.Unsigned_64;
                     Masks : constant array (16 .. 31) of Natural := [4, 4, 6, 6, 0, 0, 7, 7, 4, 4, 0, 0, 4, 4, 0, 0];
                     Mask, Start, Shift : Natural;
                     Bits, Address : U64;
                  begin
                     while I + 21 < F.Length loop
                        Mask := Natural (B (I) and 31);
                        if Mask >= 16 then
                           for K in 0 .. 2 loop
                              if Masks (Mask) / 2 ** K mod 2 = 1 then
                                 Start := I + (5 + 41 * K) / 8;
                                 Shift := (5 + 41 * K) mod 8;
                                 Bits := 0;
                                 for J in reverse 0 .. 5 loop
                                    Bits := 256 * Bits + U64 (B (Start + J));
                                 end loop;
                                 if Interfaces.Shift_Right (Bits, Shift + 37) mod 16 = 5 then
                                    Address := Interfaces.Shift_Right (Bits, Shift + 13);
                                    Address := (Address - U64 ((F.Start + Wide (I)) / 16)) mod 2 ** 20;
                                    Bits := (Bits and not Interfaces.Shift_Left (U64'(16#FFFFF#), Shift + 13))
                                      or Interfaces.Shift_Left (Address, Shift + 13);
                                    for J in 0 .. 5 loop
                                       B (Start + J) := Byte (Bits mod 256);
                                       Bits := Bits / 256;
                                    end loop;
                                 end if;
                              end if;
                           end loop;
                        end if;
                        I := I + 16;
                     end loop;
                  end;
               when others => raise Unsupported;
            end case;
         end Media;
      begin
         if F.Kind in 4 .. 6 then
            Media;
         elsif F.Kind = 0 then
            for Channel in 0 .. F.Channels - 1 loop
               declare
                  Prev : Byte := 0;
               begin
                  I := Channel;
                  while I < F.Length loop
                     Prev := Prev - Raw (Source);
                     B (I) := Prev;
                     I := I + F.Channels;
                     Source := Source + 1;
                  end loop;
               end;
            end loop;
         else
            for J in B'Range loop
               B (J) := Raw (J);
            end loop;
            while I + 4 <= F.Length loop
               if F.Kind /= 3 then
                  while I + 5 <= F.Length and then B (I) /= 16#E8#
                    and then (F.Kind /= 2 or else B (I) /= 16#E9#)
                  loop
                     I := I + 1;
                  end loop;
                  exit when I + 5 > F.Length;
                  I := I + 1;
               end if;
               V := 0;
               for J in reverse 0 .. 3 loop
                  V := 256 * V + U32 (B (I + J));
               end loop;
               if F.Kind = 3 then
                  if B (I + 3) = 16#EB# then
                     V := ((V - U32 ((F.Start + Wide (I)) / 4)) and 16#FF_FFFF#) or 16#EB00_0000#;
                  end if;
               else
                  Origin := U32 (if M.Legacy then (Wide (I) + F.Start) mod 2 ** 32
                                 else (Wide (I) + F.Start) mod 16#100_0000#);
                  if V < 16#100_0000# then
                     V := V - Origin;
                  elsif V >= 16#8000_0000# and then V + Origin < 16#8000_0000# then
                     V := V + 16#100_0000#;
                  end if;
               end if;
               for J in 0 .. 3 loop
                  B (I + J) := Byte (V mod 256);
                  V := V / 256;
               end loop;
               I := I + 4;
            end loop;
         end if;
         Data := B;
      end Transform;

      --  Apply filters in archive order to a private view. The original LZ
      --  history must remain intact for later dictionary references.
      procedure Finish_Group is
         Stop : Natural := Group_Last;
         Limit : Wide := Group_End;
      begin
         while Stop < Queue.Last_Index and then Queue (Stop + 1).Start < Limit loop
            Stop := Stop + 1;
            Limit := Wide'Max (Limit, Queue (Stop).Start + Wide (Queue (Stop).Length));
         end loop;
         if Limit - Boundary > Maximum then
            raise Bad_Data;
         elsif Produced < Limit then
            Group_End := Limit;
            Group_Last := Stop;
            return;
         end if;
         declare
            Size : constant Natural := Natural (Limit - Boundary);
            Group : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, Size - 1);
         begin
            for J in Group.Data'Range loop
               Group.Data (J) := Previous (Wide (Size - J));
            end loop;
            for J in Head .. Stop loop
               declare
                  F : constant Filter := Queue (J);
                  Base : constant Natural := Natural (F.Start - Boundary);
                  Slice : Byte_Array renames Group.Data (Base .. Base + F.Length - 1);
               begin
                  Transform (F, Slice);
               end;
            end loop;
            for B of Group.Data.all loop
               Send (B);
            end loop;
         end;
         Head := Stop + 1;
         Boundary := (if Head > Queue.Last_Index then M.Payload else Queue (Head).Start);
         Group_End := (if Head > Queue.Last_Index then M.Payload else Boundary + Wide (Queue (Head).Length));
         Group_Last := Head;
      end Finish_Group;

      procedure Put (B : Byte) is
      begin
         if Produced >= M.Payload then
            raise Bad_Data;
         end if;
         if Available = Room and then Room < Maximum then
            Grow;
         end if;
         History.Data (SE (Next + 1)) := Ada.Streams.Stream_Element (B);
         Next := (Next + 1) mod Room;
         Available := Wide'Min (Room, Available + 1);
         Produced := Produced + 1;
         if Produced <= Boundary then
            Send (B);
         elsif Produced = Group_End then
            Finish_Group;
         end if;
      end Put;

      function Filter_Field return Natural is
         V : U32 := 0;
         N : constant Natural := Take (2);
      begin
         for I in 0 .. N loop
            V := V or Interfaces.Shift_Left (U32 (Take (8)), 8 * I);
         end loop;
         if V > U32 (Natural'Last) then
            raise Bad_Data;
         end if;
         return Natural (V);
      end Filter_Field;

      procedure Add_Filter is
         Start : constant Wide := Wide (Filter_Field);
         N : constant Natural := Filter_Field;
         Kind : constant Natural := Take (3);
         Channels : constant Natural := (if Kind = 0 then Take (5) + 1 else 1);
      begin
         if Kind > 3 then
            raise Unsupported;
         elsif Start > M.Payload - Produced or else Wide (N) > M.Payload - Produced - Start
           or else N = 0 or else Wide (N) > Maximum
         then
            raise Bad_Data;
         end if;
         if Head > Queue.Last_Index then
            Queue.Clear;
            Head := 1;
            Boundary := Produced + Start;
            Group_End := Boundary + Wide (N);
            Group_Last := 1;
         elsif Produced + Start < Queue.Last_Element.Start then
            raise Bad_Data;
         end if;
         Queue.Append (Filter'(Produced + Start, N, Kind, Channels, 0));
      end Add_Filter;

      function Length (Slot : Natural) return Natural is
         Width : constant Integer := Slot / 4 - 1;
      begin
         return (if Slot < 8 then Slot + 2 else 2 + (4 + Slot mod 4) * 2 ** Width + Take (Width));
      end Length;

      procedure Decode_Item is
         function Get return Natural is (Take (8));
         S : Natural := Symbol (T.Main);
         Short_Base : constant array (0 .. 7) of Natural := [0, 4, 8, 16, 32, 64, 128, 192];
         Short_Width : constant array (0 .. 7) of Natural := [2, 2, 3, 4, 5, 6, 6, 6];
         N, Slot, Width : Natural;
         D : Wide;
      begin
         if S < 256 then
            Put (Byte (S));
            return;
         elsif M.Legacy and then S = 256 then
            if Take (1) = 0 then
               End_File := True;
               Ready := Take (1) = 0;
            else
               Read_Tables;
            end if;
            return;
         elsif M.Legacy and then S = 257 then
            Legacy_Filter (Get'Access);
            return;
         elsif S = 256 then
            Add_Filter;
            return;
         end if;
         if M.Legacy and then S in 258 .. 262 then
            S := S - 1;
         end if;
         if S = 257 then
            N := Last_Length;
            D := Recent (0);
         elsif S < 262 then
            D := Recent (S - 258);
            for I in reverse 1 .. S - 258 loop
               Recent (I) := Recent (I - 1);
            end loop;
            Recent (0) := D;
            N := Length (Symbol (T.Rep));
         elsif M.Legacy and then S in 263 .. 270 then
            N := 2;
            D := Wide (Short_Base (S - 263) + 1 + Take (Short_Width (S - 263)));
            Recent (1 .. 3) := Recent (0 .. 2);
            Recent (0) := D;
         else
            N := (if M.Legacy then Length (S - 271) + 1 else Length (S - 262));
            Slot := Symbol (T.Dist);
            if Slot < 4 then
               D := Wide (Slot + 1);
            else
               if M.Legacy and then Slot >= 34 then
                  Width := (if Slot < 48 then 16 else 18);
                  D := 1 + Wide (if Slot < 48 then (Slot - 32) * 65_536 else (Slot - 44) * 262_144);
               else
                  Width := Slot / 2 - 1;
                  D := 1 + Wide (2 + Slot mod 2) * 2 ** Width;
               end if;
               if Width >= 4 then
                  if Width > 28 then
                     D := D + Wide (Take (Width - 28)) * 2 ** 28;
                     Width := 28;
                  end if;
                  D := D + 16 * Wide (Take (Width - 4));
                  if Repeats > 0 then
                     Repeats := Repeats - 1;
                  else
                     Slot := Symbol (T.Low);
                     if Slot = 16 then
                        Repeats := 15;
                     else
                        Previous_Low := Slot;
                     end if;
                  end if;
                  D := D + Wide (Previous_Low);
               else
                  D := D + Wide (Take (Width));
               end if;
            end if;
            if M.Legacy then
               N := N + Boolean'Pos (D >= 8192) + Boolean'Pos (D >= 262_144);
            else
               N := N + Boolean'Pos (D > 256) + Boolean'Pos (D > 8192) + Boolean'Pos (D > 262_144);
            end if;
            Recent (1 .. 3) := Recent (0 .. 2);
            Recent (0) := D;
         end if;
         if D = 0 or else D > Available or else N = 0 or else Wide (N) > M.Payload - Produced then
            raise Bad_Data;
         end if;
         Last_Length := N;
         for I in 1 .. N loop
            Put (Previous (D));
         end loop;
      end Decode_Item;

      Flags, Count, Sum, N, B : Natural;
      Check : Byte;
   begin
      CryptoLib.Checksums.CRC32_Reset (CRC);
      RC.Initialize (Key, M.Security, Password);
      if not Allow_Unverified and then Key.Mode /= RC.Clear and then not M.Has_CRC and then not M.Security.Check
      then
         raise Unsupported;
      end if;
      if M.Streamable and then Deliver and then Key.Mode = RC.Clear then
         --  The selected member has no successors needing its history.
         if Left /= M.Payload then
            raise Bad_Data;
         end if;
         while Left > 0 loop
            declare
               Length : constant Natural := Natural (Wide'Min (Left, Input.Data'Length));
               Raw : RC.Bytes renames Input.Data (1 .. SE (Length));
               Data : Byte_Array (1 .. Length) with Import, Address => Raw'Address;
               Continue : Boolean := True;
            begin
               Read_Parts (Raw);
               CryptoLib.Checksums.CRC32_Update (CRC, Raw);
               Consumer (Data, Continue);
               if not Continue then
                  raise Stopped;
               end if;
               Left := Left - Wide (Length);
               Produced := Produced + Wide (Length);
            end;
         end loop;
      elsif M.Streamable then
         for I in 1 .. M.Payload loop
            Put (Byte (Octet));
         end loop;
      elsif M.Legacy then
         if not Ready then
            Read_Tables;
         end if;
         while not End_File loop
            Decode_Item;
         end loop;
      else
         loop
            Flags := Octet;
            Sum := Octet;
            Check := Byte (Flags) xor 16#5A#;
            Count := Flags / 8 mod 8 + 1;
            if Count > 3 then
               raise Bad_Data;
            end if;
            N := 0;
            for I in 0 .. Count - 1 loop
               B := Octet;
               Check := Check xor Byte (B);
               N := N + B * 2 ** (I * 8);
            end loop;
            if Check /= Byte (Sum) or else Wide (N) > Left + Wide (Last - Pos) then
               raise Bad_Data;
            end if;
            Pending := 0;
            Bits_Left := (if N = 0 then 0 else (N - 1) * 8 + 1 + Flags mod 8);
            if Flags >= 128 then
               Read_Tables;
            elsif not Ready and then N > 0 then
               raise Bad_Code;
            end if;
            while Bits_Left > 0 loop
               Decode_Item;
            end loop;
            exit when Flags / 64 mod 2 = 1;
         end loop;
      end if;
      --  RAR 4 may leave range-coder flush bytes after the file end
      --  symbol. The packed extent locates the next header independently.
      if Produced /= M.Payload or else Head <= Queue.Last_Index
        or else (not M.Legacy and then Left + Wide (Last - Pos) > (if Key.Mode = RC.Clear then 0 else 15))
      then
         raise Bad_Data;
      end if;
      Flush;
      if M.Has_CRC and then RC.File_CRC (Key, CryptoLib.Checksums.CRC32_Value (CRC)) /= M.CRC then
         raise Bad_CRC;
      end if;
   end Unpack;

begin
   while Members (First).Solid loop
      if First = 1 then
         raise Bad_Data;
      end if;
      First := First - 1;
   end loop;
   for I in First .. Target loop
      if Members (I).Link /= 0 then
         null;
      elsif not Members (I).Compressed and then not Members (I).Streamable then
         raise Unsupported;
      end if;
      Maximum := Maximum + Wide'Min (Members (I).Payload, Members (Target).Window - Maximum);
   end loop;
   if Members (Target).Streamable and then First = Target then
      Maximum := 1;
   end if;
   if Budget < 262_144 + 3 * Size_Type (Maximum) then
      raise Storage_Error;
   end if;
   Model_Limit := Natural (Size_Type'Min (268_435_456, Budget - 262_144 - 3 * Size_Type (Maximum)));
   Room := Wide'Max (1, Wide'Min (Maximum, 65_536));
   History.Data := new Ada.Streams.Stream_Element_Array (1 .. SE (Room));
   for I in First .. Target loop
      if Members (I).Link = 0 then
         Unpack (Members (I), I = Target);
      end if;
   end loop;
   if IO.Is_Open (Pending_Output) then
      declare
         Left : Wide := Members (Target).Payload;
         Continue : Boolean := True;
      begin
         IO.Reset (Pending_Output, IO.In_File);
         while Left > 0 and then Continue loop
            declare
               N : constant Natural := Natural (Wide'Min (Left, Output.Data'Length));
               View : RC.Bytes (1 .. SE (N)) with Import, Address => Output.Data.all'Address;
            begin
               if not Read_Exact (Pending_Output, N, View) then
                  raise IO.Device_Error;
               end if;
               Consumer (Output.Data (1 .. N), Continue);
               Left := Left - Wide (N);
            end;
         end loop;
      end;
   end if;
   Close_Files;
   Status := Ok;
exception
   when RC.Wrong_Password =>
      Close_Files;
      Status := (if Password = "" then Password_Required else Invalid_Password);
   when RC.Malformed =>
      Close_Files;
      Status := Invalid_Header;
   when RC.Not_Supported =>
      Close_Files;
      Status := Unsupported_Method;
   when Bad_Code | Bad_Data | Constraint_Error =>
      Close_Files;
      Status := Invalid_Block_Type;
   when Bad_CRC =>
      Close_Files;
      Status := Invalid_Checksum;
   when Unsupported =>
      Close_Files;
      Status := Unsupported_Method;
   when Stopped =>
      Close_Files;
      Status := Ok;
   when Storage_Error =>
      Close_Files;
      Status := Insufficient_Memory;
   when IO.End_Error | IO.Use_Error | IO.Device_Error | IO.Name_Error =>
      Close_Files;
      Status := Input_File_Error;
   when others =>
      Close_Files;
      raise;
end Decode;
