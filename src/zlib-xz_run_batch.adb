with System.Storage_Elements;
separate (Zlib)
procedure XZ_Run_Batch
     (Pool : in out XZ_Worker_Pool; Encoding : Boolean; Jobs : in out XZ_Batch;
      Input : Byte_Array; Output, Arena : in out Byte_Array; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32)
is
   use System.Storage_Elements;
   subtype U64 is Interfaces.Unsigned_64;
   Requests : array (Compression_Workers) of XZ_Task_Job;
   Source, Target, Scratch : U64 := 0;
   Launched, Joined : Natural := 0;
begin
   if Pool.Data = null then
      raise Status_Error;
   end if;
   Status := Ok;
   for J of Jobs loop
      J.Written := 0;
      J.Status := Invalid_Header;
   end loop;
   if Jobs'Length > Pool.Data.Width then
      Status := Insufficient_Memory;
      return;
   end if;
   for I in 1 .. Jobs'Length loop
      declare
         J : XZ_Batch_Job renames Jobs (Jobs'First + (I - 1));
         Needed : constant U64 := XZ_Arena_Size (Encoding, J.Input_Bytes, Options, Tuning.Finder, Tuning.Auto_Filter);
      begin
         if Source + U64 (J.Input_Bytes) > U64 (Input'Length) or else
           Target + U64 (J.Output_Capacity) > U64 (Output'Length) or else Scratch + Needed > U64 (Arena'Length)
         then
            Status := Insufficient_Memory;
            return;
         end if;
         Requests (I) := (Input'Address + Storage_Offset (Source), Output'Address + Storage_Offset (Target),
                          Arena'Address + Storage_Offset (Scratch), J.Input_Bytes, J.Output_Capacity,
                          Natural (Needed), Encoding, Options, Tuning, Check);
         Source := Source + U64 (J.Input_Bytes);
         Target := Target + U64 (J.Output_Capacity);
         Scratch := Scratch + Needed;
      end;
   end loop;
   if Source /= U64 (Input'Length) then
      Status := Invalid_Header;
      return;
   end if;
   for I in 1 .. Jobs'Length loop
      Pool.Data.Threads (I).Start (Requests (I));
      Launched := I;
   end loop;
   for I in 1 .. Launched loop
      declare
         J : XZ_Batch_Job renames Jobs (Jobs'First + (I - 1));
      begin
         Joined := I;
         Pool.Data.Threads (I).Join (J.Written, J.Status);
         if Status = Ok then
            Status := J.Status;
         end if;
      end;
   end loop;
exception
   when Storage_Error | Tasking_Error =>
      for I in Joined + 1 .. Launched loop
         declare
            N : Natural;
            Local : Status_Code;
         begin
            Pool.Data.Threads (I).Join (N, Local);
         exception
            when Tasking_Error => null;
         end;
      end loop;
      Status := Insufficient_Memory;
end XZ_Run_Batch;
