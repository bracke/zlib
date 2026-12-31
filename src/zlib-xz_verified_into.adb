separate (Zlib)
procedure XZ_Verified_Into
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array); Temporary, Arena : in out Byte_Array;
      Block_Bytes : XZ_Block_Size; Status : out Status_Code; Max_Index_Bytes : Positive := 65_536;
      Options : XZ_Options := (others => <>); Cancel : access function return Boolean := null)
is
   State : XZ_Filter_State;
   Input : Byte_Array (1 .. 8_192);
   Output : Byte_Array (1 .. Temporary'Length) with Import, Address => Temporary'Address;
   Result : XZ_Step_State;
   N, P, Used, Wrote, Last : Natural := 0;
begin
   XZ_Filter_Start (State, False, Block_Bytes, Max_Index_Bytes, Interfaces.Unsigned_64 (Output'Length),
                    Options => Options, Early_Output => True);
   loop
      if Cancel /= null and then Cancel.all then
         Status := Cancelled;
         return;
      end if;
      if P = N then
         Read (Input, N);
         if N > Input'Length then
            Status := Input_File_Error;
            return;
         end if;
         P := 0;
      end if;
      XZ_Step (State, Input (P + 1 .. N), Output (Last + 1 .. Output'Last), Arena,
               Used, Wrote, Result, Status, Finish => N = 0);
      if Status /= Ok then
         return;
      end if;
      P := P + Used;
      Last := Last + Wrote;
      exit when Result = Stream_Done;
      if Result = Need_Output then
         Status := Insufficient_Memory;
         return;
      end if;
   end loop;
   if Cancel /= null and then Cancel.all then
      Status := Cancelled;
   elsif Last > 0 then
      Write (Output (1 .. Last));
   end if;
end XZ_Verified_Into;
