separate (Zlib)
procedure XZ_Save_State
     (State : XZ_Filter_State; Arena : Byte_Array; Snapshot : in out Byte_Array;
      Written : out Natural; Status : out Status_Code)
is
   subtype U64 is Interfaces.Unsigned_64;
   S : XZ_Filter_State := State;
   A : constant Byte_Array (1 .. Arena'Length) with Import, Address => Arena'Address;
   B : Byte_Array (1 .. Snapshot'Length) with Import, Address => Snapshot'Address;
   Bytes, Prefix, N, Start : Natural;
   CRC : Interfaces.Unsigned_32;
   procedure Copy (First, Count : Natural) is
   begin
      if Count /= 0 then
         B (512 + First .. 511 + First + Count) := A (First .. First + Count - 1);
      end if;
   end Copy;
begin
   Written := 0;
   Status := Invalid_Header;
   if S.Phase = Inactive or else S.Base = System.Null_Address or else S.Base /= Arena'Address then
      return;
   elsif XZ_Checkpoint_Size (S) > U64 (B'Length) or else State_Space (S) > U64 (A'Length) then
      Status := Insufficient_Memory;
      return;
   end if;
   Bytes := Natural (XZ_Checkpoint_Size (S));
   Prefix := Natural (Prefix_Space (S));
   N := (if S.Phase = Compressing then S.Block_Size + S.Seed_Length else 65_542);
   B (1 .. 8) := State_Magic;
   B (9 .. 512) := [others => 0];
   XZ_Transfer_State (S, B (9)'Address, False, False);
   --  Exclude unused arena bytes, model pointers and encoder scratch.
   B (513 .. Bytes - 4) := [others => 0];
   if S.Phase /= Index_Data then
      Copy (1, S.Used + (if S.Phase = Compressing then S.Seed_Length else 0));
   end if;
   if S.Phase /= Compressing then
      Copy (N + 1, S.Scan.Plain);
   end if;
   if not S.Index_Output then
      Copy (N + S.First, S.Pending);
   end if;
   Start := Prefix - S.Index_Size - 31;
   if S.Records >= 6 and then not S.Index_Output and then S.Phase /= Index_Data then
      Copy (Start + 6, S.Records - 6);
   else
      Copy (Start, S.Records);
   end if;
   if S.Phase /= Compressing and then (S.Phase in Chunk_Data | Check_Data) then
      XZ_Transfer_State (S, B (513 + Prefix)'Address, False, True);
   end if;
   CRC := Compute_XZ_CRC32 (B (1 .. Bytes - 4));
   for I in 0 .. 3 loop
      B (Bytes - 3 + I) := Byte (Interfaces.Shift_Right (CRC, 8 * I) and 255);
   end loop;
   Written := Bytes;
   Status := Ok;
exception
   when Storage_Error => Status := Insufficient_Memory;
   when Constraint_Error => Status := Invalid_Header;
end XZ_Save_State;
