package body Zlib.Parallel_Jobs is
   procedure Run
     (Count : Compression_Workers;
      Work : not null access procedure (Index : Positive; Status : out Status_Code);
      Status : out Status_Code)
   is
      Results : array (1 .. Count) of Status_Code := [others => Insufficient_Memory]
        with Independent_Components;
   begin
      if Count = 1 then
         Work (1, Status);
         return;
      end if;
      declare
         protected Slots is
            procedure Claim (Index : out Positive);
         private
            Next : Positive := 1;
         end Slots;
         protected body Slots is
            procedure Claim (Index : out Positive) is
            begin
               Index := Next;
               Next := Next + 1;
            end Claim;
         end Slots;
         task type Worker;
         task body Worker is
            Index : Positive;
         begin
            Slots.Claim (Index);
            begin
               Work (Index, Results (Index));
            exception
               when Storage_Error => Results (Index) := Insufficient_Memory;
               when others => Results (Index) := Unsupported_Method;
            end;
         end Worker;
         Pool : array (1 .. Count) of Worker;
      begin
         null;
      end;
      for Result of Results loop
         if Result /= Ok then
            Status := Result;
            return;
         end if;
      end loop;
      Status := Ok;
   exception
      when Storage_Error | Tasking_Error => Status := Insufficient_Memory;
   end Run;
end Zlib.Parallel_Jobs;
