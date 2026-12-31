separate (Zlib)
procedure XZ_Read_Saved_Range
     (Path, Directory : String; Offset : Interfaces.Unsigned_64; Output : in out Byte_Array;
      Max_Memory_Bytes : Interfaces.Unsigned_64; Status : out Status_Code)
is
   Reader : XZ_Checkpoint_Reader;
begin
   XZ_Open_Checkpoints (Reader, Path, Directory, Max_Memory_Bytes, Status, Cache => False);
   if Status = Ok then
      XZ_Read_Saved_Range (Reader, Offset, Output, Status);
   end if;
end XZ_Read_Saved_Range;
