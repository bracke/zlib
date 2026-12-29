with Ada.Command_Line;
with Ada.Text_IO;
with Interfaces;
with Zlib; use Zlib;

procedure Fuzz_XZ is
   use Ada.Command_Line;
   use type Interfaces.Unsigned_32;
   Runs : constant Positive := (if Argument_Count > 0 then Positive'Value (Argument (1)) else 100);
   Seed : constant Interfaces.Unsigned_32 :=
     (if Argument_Count > 1 then Interfaces.Unsigned_32'Value (Argument (2)) else 76);
   State : Interfaces.Unsigned_32 := Seed;
   Work : XZ_Workspace;
   function Draw (Bound : Positive) return Natural is
   begin
      State := State * 1_664_525 + 1_013_904_223;
      return Natural (Interfaces.Shift_Right (State, 8)) mod Bound;
   end Draw;

   procedure Trial (Step : Positive) is
      Data : Byte_Array (1 .. 4_096);
      N : constant Natural := (if Step = 1 then 0 else Draw (Data'Length + 1));
      Plain : Byte_Array renames Data (1 .. N);
      Status : Status_Code;
      Options : constant XZ_Options := (1 + Step mod 9, 12 + Step mod 19);
      Tuning : constant XZ_Tuning :=
        (LC => Step mod 5, LP => 4 - Step mod 5, PB => Step / 5 mod 5,
         Finder => XZ_Match_Finder'Val ((Step / 7) mod (XZ_Match_Finder'Pos (XZ_Match_Finder'Last) + 1)),
         Auto_Filter => Step mod 3 = 0, others => <>);
      Alphabet : constant Positive := 2 ** (1 + Draw (8));

      procedure Compare (Image : Byte_Array; Valid : Boolean) is
         A : constant Byte_Array := XZ (Image, 8192, Status);
         First : constant Status_Code := Status;
         B : constant Byte_Array := XZ (Image, 8192, Status, Workers => 2);
      begin
         if (First = Ok) /= (Status = Ok) or else A /= B
           or else (Valid and then (Status /= Ok or else A /= Plain & Plain))
         then
            raise Program_Error with "XZ decoder disagreement " & First'Image & " / " & Status'Image;
         end if;
      end Compare;
   begin
      for B of Plain loop
         B := Byte (Draw (Alphabet));
      end loop;
      declare
         Part : constant Byte_Array := XZ_LZMA2 (Plain, Work, Status, Options, Tuning => Tuning,
                                                  Store_Sizes => Step mod 2 = 0,
                                                  Profile => (Dictionary_Bytes => (if Step mod 5 = 0 then 6_144 else 0),
                                                              Adaptive_Properties => Step mod 11 = 0, others => <>));
         Image : Byte_Array := Part & Part;
         Offset : constant Natural := Draw (2 * N + 1);
         Length : constant Natural := Draw (2 * N - Offset + 1);
         All_Data : constant Byte_Array := Plain & Plain;
         P : constant Positive := Image'First + Draw (Image'Length);
      begin
         if Status /= Ok then
            raise Program_Error with "XZ encoder " & Status'Image;
         end if;
         Compare (Image, True);
         if XZ_Read_Range (Image, Interfaces.Unsigned_64 (Offset), Length, Status, 2) /=
           All_Data (1 + Offset .. Offset + Length) or else Status /= Ok
         then
            raise Program_Error with "XZ range";
         end if;
         Compare (Image (Image'First .. P - 1), False);
         Image (P) := Image (P) xor Byte (2 ** Draw (8));
         Compare (Image, False);
      end;
   exception
      when others =>
         Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "replay fuzz_xz" & Step'Image & Seed'Image);
         raise;
   end Trial;
begin
   for Step in 1 .. Runs loop
      Trial (Step);
   end loop;
   Ada.Text_IO.Put_Line ("XZ fuzz passed" & Runs'Image & " seed" & Seed'Image);
end Fuzz_XZ;
