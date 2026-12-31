separate (Zlib)
procedure XZ_Read_Checkpoint
     (Snapshot : Byte_Array; Read_At : not null XZ_Read_At; Offset : Interfaces.Unsigned_64;
      Output, Arena : in out Byte_Array; Status : out Status_Code)
is
   subtype U64 is Interfaces.Unsigned_64;
   S : XZ_Filter_State;
   Pos, Decoded : U64;
   Input, Part : Byte_Array (1 .. 8_192);
   N, Used, Wrote, Done, Skip, Take : Natural := 0;
   Result : XZ_Step_State;
begin
   XZ_Restore_State (S, Arena, Snapshot, Pos, Decoded, Status);
   if Status /= Ok then
      return;
   elsif S.Phase = Compressing or else Offset < Decoded or else U64 (Output'Length) > U64'Last - Offset then
      Status := Invalid_Header;
      return;
   end if;
   Result := Need_Output;
   while Done < Output'Length loop
      if Result = Need_Input then
         Read_At (Pos, Input, N);
         if N = 0 or else N > Input'Length then
            Status := Input_File_Error;
            return;
         end if;
      else
         N := 0;
      end if;
      XZ_Step (S, Input (1 .. N), Part, Arena, Used, Wrote, Result, Status);
      if Status /= Ok then
         return;
      end if;
      Pos := Pos + U64 (Used);
      Skip := (if Decoded >= Offset then 0 else Natural (U64'Min (Offset - Decoded, U64 (Wrote))));
      Take := Natural'Min (Wrote - Skip, Output'Length - Done);
      Output (Output'First + Done .. Output'First + Done + Take - 1) := Part (1 + Skip .. Skip + Take);
      Done := Done + Take;
      Decoded := Decoded + U64 (Wrote);
   end loop;
end XZ_Read_Checkpoint;
