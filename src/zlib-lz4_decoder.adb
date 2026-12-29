with Ada.Containers;
with Ada.Containers.Vectors;

with Zlib.Heap_Bytes;

package body Zlib.LZ4_Decoder is
   use type Ada.Containers.Count_Type;
   use type Interfaces.Unsigned_64;

   package Byte_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Natural,
      Element_Type => Byte);

   function To_Array is new Zlib.Heap_Bytes.Vector_To_Array (Byte_Vectors);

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

   procedure Update (State : in out Hash_State; Data : Byte_Array) is
      function Round (Accumulator, Value : Interfaces.Unsigned_32) return Interfaces.Unsigned_32 is
        (Rotate_Left (Accumulator + Value * Prime_2, 13) * Prime_1);
   begin
      State.Total := State.Total + Interfaces.Unsigned_32 (Data'Length);
      for B of Data loop
         State.Used := State.Used + 1;
         State.Tail (State.Used) := B;
         if State.Used = 16 then
            State.V1 := Round (State.V1, U32_LE (State.Tail, 1));
            State.V2 := Round (State.V2, U32_LE (State.Tail, 5));
            State.V3 := Round (State.V3, U32_LE (State.Tail, 9));
            State.V4 := Round (State.V4, U32_LE (State.Tail, 13));
            State.Used := 0;
            State.Striped := True;
         end if;
      end loop;
   end Update;

   function Digest (State : Hash_State) return Interfaces.Unsigned_32 is
      Data : Byte_Array renames State.Tail (1 .. State.Used);
      Pos : Natural := 1;
      Hash : Interfaces.Unsigned_32 :=
        (if State.Striped then Rotate_Left (State.V1, 1) + Rotate_Left (State.V2, 7)
           + Rotate_Left (State.V3, 12) + Rotate_Left (State.V4, 18)
         else State.V3 + Prime_5);
   begin
      Hash := Hash + State.Total;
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
   end Digest;

   function XXH32
     (Data : Byte_Array;
      Seed : Interfaces.Unsigned_32 := 0) return Interfaces.Unsigned_32
   is
      State : Hash_State;
   begin
      State.V1 := State.V1 + Seed;
      State.V2 := State.V2 + Seed;
      State.V3 := Seed;
      State.V4 := State.V4 + Seed;
      Update (State, Data);
      return Digest (State);
   end XXH32;

   procedure Decode_Wide_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0)
   is
      Truncated : exception;
      State : Hash_State;
      Header : Byte_Array (1 .. 19);
      Word : Byte_Array (1 .. 4);
      Last : Natural := 7;
      Count : Natural;
      Continue : Boolean := True;
      Packed : Heap_Bytes.Holder;
      procedure Fill (Bytes : out Byte_Array) is
         Next : Natural := Bytes'First;
         Got : Natural;
      begin
         while Next <= Bytes'Last loop
            Read (Bytes (Next .. Bytes'Last), Got);
            Check_Read_Count (Got, Bytes'Last - Next + 1);
            if Got = 0 then
               raise Truncated;
            end if;
            Next := Next + Got;
         end loop;
      end Fill;

      Output : Byte_Vectors.Vector;

      FLG    : Byte;
      BD     : Byte;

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
         elsif Interfaces.Unsigned_64 (Output.Length - Block_Base) >= Max_Output_Bytes - Decoded_Size
         then
            Status := Insufficient_Memory;
            Ok := False;
         else
            Output.Append (Value);
         end if;
      end Append;

      procedure Decode_Block
        (Input : Byte_Array; First, Last : Natural;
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
                  if Offset = 0 or else Ada.Containers.Count_Type (Offset) > Output.Length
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
      Decoded_Size := 0;
      Fill (Header (1 .. 7));
      if U32_LE (Header, 1) /= 16#184D_2204# then
         return;
      end if;
      FLG := Header (5);
      BD := Header (6);
      if FLG / 64 /= 1 or else (FLG and 2#0000_0010#) /= 0
        or else (BD and 2#1000_1111#) /= 0
      then
         return;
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
         when others => return;
      end case;
      if Has_Content_Size then
         Fill (Header (8 .. 15));
         Last := 15;
         Content_Size := U64_LE (Header, 7);
         if Content_Size > Max_Output_Bytes then
            Status := Insufficient_Memory;
            return;
         end if;
      end if;
      if (FLG and 1) /= 0 then
         if Preset'Length = 0 then
            Status := Unsupported_Preset_Dictionary;
            return;
         end if;
         Fill (Header (Last + 1 .. Last + 4));
         if U32_LE (Header, Last) /= Dictionary_ID then
            Status := Unsupported_Preset_Dictionary;
            return;
         end if;
         Last := Last + 4;
      elsif Dictionary_ID /= 0 then
         Status := Unsupported_Preset_Dictionary;
         return;
      end if;
      if Header (Last) /= Byte (Interfaces.Shift_Right (XXH32 (Header (5 .. Last - 1)), 8) and 255) then
         Status := Invalid_Checksum;
         return;
      end if;
      loop
         Fill (Word);
         declare
            Code : constant Interfaces.Unsigned_32 := U32_LE (Word, 1);
            Size : constant Natural := Natural (Code and 16#7FFF_FFFF#);
            Valid : Boolean := True;
         begin
            exit when Code = 0;
            if Size > Max_Block then
               Status := Invalid_Block_Type;
               return;
            end if;
            Heap_Bytes.Allocate (Packed, Size);
            Fill (Packed.Data.all);
            if Has_Block_Checksum then
               Fill (Word);
               if U32_LE (Word, 1) /= XXH32 (Packed.Data.all) then
                  Status := Invalid_Checksum;
                  return;
               end if;
            end if;
            if Output.Is_Empty and then Preset'Length > 0 then
               for I in Preset'Last - Natural'Min (Preset'Length, 65_535) + 1 .. Preset'Last loop
                  Output.Append (Preset (I));
               end loop;
            end if;
            Block_Base := Output.Length;
            if (Code and 16#8000_0000#) /= 0 then
               for B of Packed.Data.all loop
                  Append (B, Valid);
                  exit when not Valid;
               end loop;
            else
               Decode_Block (Packed.Data.all, 1, Size, Valid);
            end if;
            if not Valid then
               return;
            end if;
            if Output.Length > Block_Base then
               declare
                  Image : constant Byte_Array := To_Array (Output);
                  Plain : Byte_Array renames Image (Image'First + Natural (Block_Base) .. Image'Last);
               begin
                  if Has_Content_Checksum then
                     Update (State, Plain);
                  end if;
                  if Has_Content_Size and then Interfaces.Unsigned_64 (Plain'Length) > Content_Size - Decoded_Size then
                     Status := Invalid_Header;
                     return;
                  end if;
                  Consumer (Plain, Continue);
                  Decoded_Size := Decoded_Size + Interfaces.Unsigned_64 (Plain'Length);
                  if not Continue then
                     Status := Ok;
                     return;
                  end if;
               end;
               if Independent then
                  Output.Clear;
               elsif Output.Length > 65_535 then
                  Output.Delete_First (Output.Length - 65_535);
               end if;
            end if;
         end;
      end loop;
      if Has_Content_Size and then Decoded_Size /= Content_Size then
         Status := Invalid_Header;
         return;
      end if;
      if Has_Content_Checksum then
         Fill (Word);
         if U32_LE (Word, 1) /= Digest (State) then
            Status := Invalid_Checksum;
            return;
         end if;
      end if;
      Read (Word, Count);
      Check_Read_Count (Count, Word'Length);
      Status := (if Count = 0 then Ok else Invalid_Header);
   exception
      when Invalid_Read_Count => Status := Input_File_Error;
      when Truncated => Status := Unexpected_End_Of_Input;
      when Storage_Error => Status := Insufficient_Memory;
      when Constraint_Error => Status := Invalid_Block_Type;
   end Decode_Wide_Stream;

   procedure Decode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) is
   begin
      Decode_Wide_Stream
        (Read, Consumer, Interfaces.Unsigned_64 (Max_Output_Bytes), Decoded_Size, Status, Preset, Dictionary_ID);
   end Decode_Stream;

   function Decode
     (Input : Byte_Array; Max_Output_Bytes : Natural; Status : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) return Byte_Array
   is
      Offset : Natural := 0;
      Output : Byte_Vectors.Vector;
      Total : Interfaces.Unsigned_64;
      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Input'Length - Offset);
         if Count > 0 then
            Bytes (Bytes'First .. Bytes'First + Count - 1) :=
              Input (Input'First + Offset .. Input'First + Offset + Count - 1);
            Offset := Offset + Count;
         end if;
      end Read;
      procedure Append (Bytes : Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
      begin
         for B of Bytes loop
            Output.Append (B);
         end loop;
      end Append;
   begin
      Decode_Stream (Read'Access, Append'Access, Max_Output_Bytes, Total, Status, Preset, Dictionary_ID);
      if Status /= Ok then
         return [];
      end if;
      return To_Array (Output);
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [];
   end Decode;
end Zlib.LZ4_Decoder;
