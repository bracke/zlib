separate (Zlib)
procedure XZ_Verified_Stream
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Max_Temporary_Bytes : Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := 67_108_864;
      Max_Index_Bytes : Natural := 4_194_304; Cancel : access function return Boolean := null)
is
   Spool : Staged_Output.Staged_File;
   Total : Interfaces.Unsigned_64;
   procedure Buffer (B : Byte_Array; More : in out Boolean) is
   begin
      Staged_Output.Write (Spool, B);
      More := True;
   end Buffer;
   procedure Deliver (B : Byte_Array) is
   begin
      if Cancel /= null and then Cancel.all then
         raise XZ_Interrupted;
      end if;
      Write (B);
   end Deliver;
begin
   Staged_Output.Scratch (Spool);
   XZ_Wide_Stream (Read, Buffer'Access, Max_Temporary_Bytes, Total, Status, Max_Temporary_Bytes,
                   Max_Index_Bytes, Max_Dictionary_Bytes => Max_Dictionary_Bytes, Cancel => Cancel);
   if Status = Ok then
      Staged_Output.Read_Slice (Spool, 0, Total, Deliver'Access);
   end if;
exception
   when XZ_Interrupted => Status := Cancelled;
   when Storage_Error => Status := Insufficient_Memory;
   when Staged_Output.Output_Failed => Status := Output_File_Error;
end XZ_Verified_Stream;
