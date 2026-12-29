separate (Zlib)
task body XZ_Arena_Worker is
   J : XZ_Task_Job;
   Work_Item : XZ_Operation;
   Number : Positive;
   Written : Natural;
   Status : Status_Code;
begin
   loop
      Work_Item := null;
      select
         accept Compute (Op : XZ_Operation; Slot : Positive) do
            Work_Item := Op;
            Number := Slot;
         end Compute;
      or
         accept Start (Item : XZ_Task_Job) do
            J := Item;
         end Start;
      or
         accept Quit;
         exit;
      or
         terminate;
      end select;
      begin
         if Work_Item /= null then
            Written := 0;
            Work_Item (Number, Status);
         else
            declare
               Src : constant Byte_Array (1 .. J.N) with Import, Address => J.Input;
               Dest : Byte_Array (1 .. J.Capacity) with Import, Address => J.Output;
               Work : Byte_Array (1 .. J.Scratch) with Import, Address => J.Arena;
            begin
               XZ_Code_Into (J.Encoding, Src, Dest, Work, Written, Status, J.Settings, J.Tuning, J.Check);
            end;
         end if;
      exception
         when Storage_Error => Written := 0; Status := Insufficient_Memory;
         when others => Written := 0; Status := Invalid_Header;
      end;
      select
         accept Join (Size : out Natural; Result : out Status_Code) do
            Size := Written;
            Result := Status;
         end Join;
      or
         accept Quit;
         exit;
      or
         terminate;
      end select;
   end loop;
end XZ_Arena_Worker;
