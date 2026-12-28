with Ada.Containers;
with Ada.Containers.Vectors;
with Interfaces;

with Zlib.Heap_Bytes;

package body Zlib.LZ4_Decoder is
   use type Ada.Containers.Count_Type;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   package Byte_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Natural,
      Element_Type => Byte);

   function To_Array is new Zlib.Heap_Bytes.Vector_To_Array (Byte_Vectors);

   Prime_1 : constant Interfaces.Unsigned_32 := 16#9E37_79B1#;
   Prime_2 : constant Interfaces.Unsigned_32 := 16#85EB_CA77#;
   Prime_3 : constant Interfaces.Unsigned_32 := 16#C2B2_AE3D#;
   Prime_4 : constant Interfaces.Unsigned_32 := 16#27D4_EB2F#;
   Prime_5 : constant Interfaces.Unsigned_32 := 16#1656_67B1#;

   function Rotate_Left
     (Value : Interfaces.Unsigned_32;
      Count : Natural) return Interfaces.Unsigned_32 is
     (Interfaces.Shift_Left (Value, Count)
      or Interfaces.Shift_Right (Value, 32 - Count));

   function U32_LE (Data : Byte_Array; Pos : Natural) return Interfaces.Unsigned_32 is
     (Interfaces.Unsigned_32 (Data (Pos))
      + Interfaces.Shift_Left (Interfaces.Unsigned_32 (Data (Pos + 1)), 8)
      + Interfaces.Shift_Left (Interfaces.Unsigned_32 (Data (Pos + 2)), 16)
      + Interfaces.Shift_Left (Interfaces.Unsigned_32 (Data (Pos + 3)), 24));

   function U64_LE (Data : Byte_Array; Pos : Natural) return Interfaces.Unsigned_64 is
      Result : Interfaces.Unsigned_64 := 0;
   begin
      for I in reverse 0 .. 7 loop
         Result := Interfaces.Shift_Left (Result, 8)
           + Interfaces.Unsigned_64 (Data (Pos + I));
      end loop;
      return Result;
   end U64_LE;

   function XXH32
     (Data : Byte_Array;
      Seed : Interfaces.Unsigned_32 := 0) return Interfaces.Unsigned_32
   is
      Pos : Natural := Data'First;
      Hash : Interfaces.Unsigned_32;

      function Round
        (Accumulator : Interfaces.Unsigned_32;
         Value       : Interfaces.Unsigned_32) return Interfaces.Unsigned_32 is
        (Rotate_Left (Accumulator + Value * Prime_2, 13) * Prime_1);
   begin
      if Data'Length >= 16 then
         declare
            V1 : Interfaces.Unsigned_32 := Seed + Prime_1 + Prime_2;
            V2 : Interfaces.Unsigned_32 := Seed + Prime_2;
            V3 : Interfaces.Unsigned_32 := Seed;
            V4 : Interfaces.Unsigned_32 := Seed - Prime_1;
         begin
            while Pos + 15 <= Data'Last loop
               V1 := Round (V1, U32_LE (Data, Pos));
               V2 := Round (V2, U32_LE (Data, Pos + 4));
               V3 := Round (V3, U32_LE (Data, Pos + 8));
               V4 := Round (V4, U32_LE (Data, Pos + 12));
               Pos := Pos + 16;
            end loop;
            Hash := Rotate_Left (V1, 1) + Rotate_Left (V2, 7)
              + Rotate_Left (V3, 12) + Rotate_Left (V4, 18);
         end;
      else
         Hash := Seed + Prime_5;
      end if;

      Hash := Hash + Interfaces.Unsigned_32 (Data'Length);
      while Pos + 3 <= Data'Last loop
         Hash := Rotate_Left (Hash + U32_LE (Data, Pos) * Prime_3, 17) * Prime_4;
         Pos := Pos + 4;
      end loop;
      while Pos <= Data'Last loop
         Hash := Rotate_Left
           (Hash + Interfaces.Unsigned_32 (Data (Pos)) * Prime_5, 11) * Prime_1;
         Pos := Pos + 1;
      end loop;
      Hash := Hash xor Interfaces.Shift_Right (Hash, 15);
      Hash := Hash * Prime_2;
      Hash := Hash xor Interfaces.Shift_Right (Hash, 13);
      Hash := Hash * Prime_3;
      return Hash xor Interfaces.Shift_Right (Hash, 16);
   end XXH32;

   function Decode
     (Input            : Byte_Array;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array
   is
      Empty  : constant Byte_Array (1 .. 0) := [others => 0];
      Output : Byte_Vectors.Vector;
      Pos    : Natural := Input'First;
      FLG    : Byte;
      BD     : Byte;
      Descriptor_First : Natural;
      Content_Size : Interfaces.Unsigned_64 := 0;
      Has_Content_Size : Boolean := False;
      Has_Block_Checksum : Boolean := False;
      Has_Content_Checksum : Boolean := False;
      Max_Block : Natural := 0;
      Block_Base : Ada.Containers.Count_Type := 0;
      Independent : Boolean;

      procedure Append (Value : Byte; Ok : in out Boolean) is
      begin
         if Output.Length - Block_Base >= Ada.Containers.Count_Type (Max_Block) then
            Status := Invalid_Block_Type;
            Ok := False;
         elsif Output.Length >= Ada.Containers.Count_Type (Max_Output_Bytes) then
            Status := Insufficient_Memory;
            Ok := False;
         else
            Output.Append (Value);
         end if;
      end Append;

      procedure Decode_Block
        (First, Last : Natural;
         Ok          : in out Boolean)
      is
         P : Natural := First;
      begin
         while Ok and then P <= Last loop
            declare
               Token : constant Byte := Input (P);
               Literal_Length : Natural := Natural (Token / 16);
               Match_Length   : Natural := Natural (Token mod 16) + 4;
            begin
               P := P + 1;
               if Literal_Length = 15 then
                  loop
                     if P > Last then
                        Status := Unexpected_End_Of_Input;
                        Ok := False;
                        return;
                     end if;
                     declare
                        Extra : constant Natural := Natural (Input (P));
                     begin
                        P := P + 1;
                        if Literal_Length > Natural'Last - Extra then
                           Status := Insufficient_Memory;
                           Ok := False;
                           return;
                        end if;
                        Literal_Length := Literal_Length + Extra;
                        exit when Extra /= 255;
                     end;
                  end loop;
               end if;
               if Literal_Length > Last - P + 1 then
                  Status := Unexpected_End_Of_Input;
                  Ok := False;
                  return;
               end if;
               if Literal_Length > 0 then
                  for I in 0 .. Literal_Length - 1 loop
                     Append (Input (P + I), Ok);
                     exit when not Ok;
                  end loop;
               end if;
               P := P + Literal_Length;
               exit when not Ok or else P > Last;
               if P + 1 > Last then
                  Status := Unexpected_End_Of_Input;
                  Ok := False;
                  return;
               end if;
               declare
                  Offset : constant Natural :=
                    Natural (Input (P)) + 256 * Natural (Input (P + 1));
               begin
                  P := P + 2;
                  if Offset = 0
                    or else Ada.Containers.Count_Type (Offset) >
                      Output.Length - (if Independent then Block_Base else 0)
                  then
                     Status := Invalid_Distance;
                     Ok := False;
                     return;
                  end if;
                  if Match_Length = 19 then
                     loop
                        if P > Last then
                           Status := Unexpected_End_Of_Input;
                           Ok := False;
                           return;
                        end if;
                        declare
                           Extra : constant Natural := Natural (Input (P));
                        begin
                           P := P + 1;
                           if Match_Length > Natural'Last - Extra then
                              Status := Insufficient_Memory;
                              Ok := False;
                              return;
                           end if;
                           Match_Length := Match_Length + Extra;
                           exit when Extra /= 255;
                        end;
                     end loop;
                  end if;
                  for I in 1 .. Match_Length loop
                     pragma Unreferenced (I);
                     Append
                       (Output.Element (Output.Last_Index - Offset + 1), Ok);
                     exit when not Ok;
                  end loop;
               end;
            end;
         end loop;
      end Decode_Block;
   begin
      Status := Invalid_Header;
      if Input'Length < 7
        or else Input (Pos) /= 16#04#
        or else Input (Pos + 1) /= 16#22#
        or else Input (Pos + 2) /= 16#4D#
        or else Input (Pos + 3) /= 16#18#
      then
         return Empty;
      end if;
      Pos := Pos + 4;
      Descriptor_First := Pos;
      FLG := Input (Pos);
      BD := Input (Pos + 1);
      Pos := Pos + 2;
      if FLG / 64 /= 1 or else (FLG and 2#0000_0010#) /= 0
        or else (BD and 2#1000_1111#) /= 0
      then
         return Empty;
      end if;
      Independent := (FLG and 16#20#) /= 0;
      Has_Block_Checksum := (FLG and 2#0001_0000#) /= 0;
      Has_Content_Size := (FLG and 2#0000_1000#) /= 0;
      Has_Content_Checksum := (FLG and 2#0000_0100#) /= 0;
      case Natural (BD / 16) mod 8 is
         when 4 => Max_Block := 64 * 1024;
         when 5 => Max_Block := 256 * 1024;
         when 6 => Max_Block := 1024 * 1024;
         when 7 => Max_Block := 4 * 1024 * 1024;
         when others => return Empty;
      end case;
      if Has_Content_Size then
         if Pos + 7 > Input'Last then
            Status := Unexpected_End_Of_Input;
            return Empty;
         end if;
         Content_Size := U64_LE (Input, Pos);
         Pos := Pos + 8;
         if Content_Size > Interfaces.Unsigned_64 (Max_Output_Bytes) then
            Status := Insufficient_Memory;
            return Empty;
         end if;
      end if;
      if (FLG and 1) /= 0 then
         Status := Unsupported_Preset_Dictionary;
         return Empty;
      end if;
      if Pos > Input'Last
        or else Input (Pos) /= Byte (Interfaces.Shift_Right
          (XXH32 (Input (Descriptor_First .. Pos - 1)), 8) and 16#FF#)
      then
         Status := Invalid_Checksum;
         return Empty;
      end if;
      Pos := Pos + 1;

      loop
         if Pos + 3 > Input'Last then
            Status := Unexpected_End_Of_Input;
            return Empty;
         end if;
         declare
            Header : constant Interfaces.Unsigned_32 := U32_LE (Input, Pos);
            Raw_Block : constant Boolean := (Header and 16#8000_0000#) /= 0;
            Block_Size : constant Natural := Natural (Header and 16#7FFF_FFFF#);
         begin
            Pos := Pos + 4;
            --  An empty raw block still has a block checksum when enabled.
            exit when Header = 0;
            Block_Base := Output.Length;
            if Block_Size > Max_Block then
               Status := Invalid_Block_Type;
               return Empty;
            elsif Block_Size > Input'Last - Pos + 1 then
               Status := Unexpected_End_Of_Input;
               return Empty;
            end if;
            declare
               Block_First : constant Natural := Pos;
               Block_Last  : constant Natural := Pos + Block_Size - 1;
               Ok          : Boolean := True;
            begin
               if Raw_Block then
                  for I in Block_First .. Block_Last loop
                     Append (Input (I), Ok);
                     exit when not Ok;
                  end loop;
               else
                  Decode_Block (Block_First, Block_Last, Ok);
               end if;
               if not Ok then
                  return Empty;
               end if;
               Pos := Block_Last + 1;
               if Has_Block_Checksum then
                  if Pos + 3 > Input'Last then
                     Status := Unexpected_End_Of_Input;
                     return Empty;
                  elsif U32_LE (Input, Pos) /= XXH32 (Input (Block_First .. Block_Last)) then
                     Status := Invalid_Checksum;
                     return Empty;
                  end if;
                  Pos := Pos + 4;
               end if;
            end;
         end;
      end loop;

      declare
         Result : constant Byte_Array := To_Array (Output);
      begin
         if Has_Content_Size
           and then Interfaces.Unsigned_64 (Result'Length) /= Content_Size
         then
            Status := Invalid_Header;
            return Empty;
         end if;
         if Has_Content_Checksum then
            if Pos + 3 > Input'Last then
               Status := Unexpected_End_Of_Input;
               return Empty;
            elsif U32_LE (Input, Pos) /= XXH32 (Result) then
               Status := Invalid_Checksum;
               return Empty;
            end if;
            Pos := Pos + 4;
         end if;
         if Pos <= Input'Last then
            Status := Invalid_Header;
            return Empty;
         end if;
         Status := Ok;
         return Result;
      end;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty;
      when others =>
         Status := Invalid_Block_Type;
         return Empty;
   end Decode;

end Zlib.LZ4_Decoder;
