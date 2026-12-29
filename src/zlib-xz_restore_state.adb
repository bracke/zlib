with System.Storage_Elements;
separate (Zlib)
procedure XZ_Restore_State
     (State : in out XZ_Filter_State; Arena : in out Byte_Array; Snapshot : Byte_Array;
      Consumed, Produced : out Interfaces.Unsigned_64; Status : out Status_Code)
is
   use System.Storage_Elements;
   subtype U64 is Interfaces.Unsigned_64;
   Saved : XZ_Filter_State;
   A : Byte_Array (1 .. Arena'Length) with Import, Address => Arena'Address;
   B : constant Byte_Array (1 .. Snapshot'Length) with Import, Address => Snapshot'Address;
   Prefix, Start : Natural;
begin
   Consumed := 0;
   Produced := 0;
   Status := Invalid_Header;
   if B'Length < 516 or else B (1 .. 8) /= State_Magic then
      return;
   elsif Compute_XZ_CRC32 (B (1 .. B'Last - 4)) /= U32_LE_At (B, B'Last - 3) then
      Status := Invalid_Checksum;
      return;
   end if;
   XZ_Transfer_State (Saved, B (9)'Address, True, False);
   if Saved.Phase = Inactive or else XZ_Checkpoint_Size (Saved) /= U64 (B'Length) then
      return;
   elsif State_Space (Saved) > U64 (Arena'Length) then
      Status := Insufficient_Memory;
      return;
   end if;
   Prefix := Natural (Prefix_Space (Saved));
   A (1 .. Prefix) := B (513 .. 512 + Prefix);
   Saved.Base := Arena'Address;
   Saved.Alignment_Skip := Natural ((-To_Integer (A (Prefix + 1)'Address)) mod 16);
   Start := Prefix + Saved.Alignment_Skip;
   if Saved.Phase /= Compressing then
      A (Start + 1 .. Start + (if Saved.Early then Decoder_Space + Pipeline_Space
                             else LZMA2_Decoder.Context'Object_Size / 8)) := [others => 0];
      if Saved.Phase in Chunk_Data | Check_Data then
         XZ_Transfer_State (Saved, B (513 + Prefix)'Address, True, True);
      end if;
   end if;
   Consumed := Saved.Input_Total;
   Produced := Saved.Output_Total;
   State := Saved;
   Status := Ok;
exception
   when Storage_Error => Status := Insufficient_Memory;
   when Constraint_Error | Ada.Streams.Stream_IO.Data_Error => Status := Invalid_Header;
end XZ_Restore_State;
