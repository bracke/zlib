separate (Zlib)
procedure XZ_Access_Saved
     (Reader : in out XZ_Checkpoint_Reader; Offset : Interfaces.Unsigned_64;
      Output : in out Byte_Array; Status : out Status_Code; Opening : Boolean; Cache : Boolean := False)
is
   subtype U64 is Interfaces.Unsigned_64;
   Size : U64 renames Reader.Size;
   Bytes : U64 renames Reader.Bytes;
   Step : U64 renames Reader.Step;
   Total : U64 renames Reader.Total;
   Records : U64 renames Reader.Records;
   Locked : Boolean := False;
   Charge : U64 := 0;
   procedure Acquire is
   begin
      Reader.Lock.Lock;
      Locked := True;
   end Acquire;
   procedure Release is
   begin
      if Locked then
         Reader.Lock.Unlock;
         Locked := False;
      end if;
   end Release;
   procedure Finish is
   begin
      if Charge > 0 then
         if not Locked then
            Acquire;
         end if;
         Reader.Reserved := Reader.Reserved - Charge;
      end if;
      Release;
   end Finish;
   procedure Get (Remote : XZ_Read_At; File : SIO.File_Type; Pos : U64; B : out Byte_Array) is
      V : Stream_Element_Array (1 .. B'Length) with Import, Address => B'Address;
      Last : Stream_Element_Offset;
      Done, N : Natural := 0;
   begin
      if Remote = null then
         SIO.Read (File, V, Last, SIO.Positive_Count (Pos + 1));
         if Last /= V'Last then
            raise SIO.End_Error;
         end if;
      else
         while Done < B'Length loop
            Remote (Pos + U64 (Done), B (B'First + Done .. B'Last), N);
            if N not in 1 .. B'Length - Done then
               raise SIO.End_Error;
            end if;
            Done := Done + N;
         end loop;
      end if;
   end Get;
   procedure Load (Pos : U64; B : out Byte_Array) is
   begin
      Get (Reader.Directory_Read, Reader.Table, Pos, B);
   end Load;
   procedure Fetch (Pos : U64; B : out Byte_Array; N : out Natural) is
   begin
      if Pos > Reader.Source_Size then
         raise SIO.End_Error;
      end if;
      N := Natural (U64'Min (B'Length, Reader.Source_Size - Pos));
      if N > 0 then
         Acquire;
         Get (Reader.Source_Read, Reader.Source, Pos, B (B'First .. B'First + N - 1));
         Release;
      end if;
   end Fetch;
   procedure Run is
      A, Image : Heap_Bytes.Holder;
      Footer : Byte_Array (1 .. 84);
      Limit, Cursor, Slot, Capacity, Start : U64;
      S : XZ_Filter_State;
      function Address (Number : U64) return U64 is
         B : Byte_Array (1 .. 8);
      begin
         if Number = Records then
            return Size;
         end if;
         Load (Size + 8 * Number, B);
         return U64_LE_At (B, 1);
      end Address;
      function Matches return Boolean is
         Hash : CryptoLib.Hashes.SHA256_Context;
         B : Stream_Element_Array (1 .. 8_192);
         Page : Byte_Array (1 .. B'Length) with Import, Address => B'Address;
         Pos : U64 := 0;
         N : Natural;
      begin
         CryptoLib.Hashes.Initialize_SHA256 (Hash);
         while Pos < Reader.Source_Size loop
            N := Natural (U64'Min (Reader.Source_Size - Pos, Page'Length));
            Get (Reader.Source_Read, Reader.Source, Pos, Page (1 .. N));
            CryptoLib.Hashes.Update (Hash, B (1 .. Stream_Element_Offset (N)));
            Pos := Pos + U64 (N);
         end loop;
         declare
            Digest : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (Hash);
         begin
            return (for all I in Digest'Range => Byte (Digest (I)) = Footer (40 + I));
         end;
      end Matches;
      procedure Expand is
         Mask : Byte_Array (1 .. 8);
         Page : Byte_Array (1 .. 4_096);
         First : Positive := 1;
         Used, N : Natural;
         function Present (K : Natural) return Boolean is
           ((Mask (K / 8 + 1) and 2 ** (K mod 8)) /= 0);
      begin
         while First <= Image.Data'Last loop
            if Limit - Cursor < 8 then
               raise Constraint_Error;
            end if;
            Load (Cursor, Mask);
            Cursor := Cursor + 8;
            Used := 0;
            for K in 0 .. 63 loop
               if Present (K) then
                  N := First + 64 * K;
                  if N > Image.Data'Last then
                     raise Constraint_Error;
                  end if;
                  Used := Used + Natural'Min (64, Image.Data'Last - N + 1);
               end if;
            end loop;
            if U64 (Used) > Limit - Cursor then
               raise Constraint_Error;
            elsif Used > 0 then
               Load (Cursor, Page (1 .. Used));
               Cursor := Cursor + U64 (Used);
            end if;
            Used := 0;
            for K in 0 .. 63 loop
               exit when First > Image.Data'Last;
               N := Natural'Min (64, Image.Data'Last - First + 1);
               if Present (K) then
                  for J in 0 .. N - 1 loop
                     Image.Data (First + J) := Image.Data (First + J) xor Page (Used + J + 1);
                  end loop;
                  Used := Used + N;
               end if;
               First := First + N;
            end loop;
         end loop;
         if Cursor /= Limit then
            raise Constraint_Error;
         end if;
      end Expand;
   begin
      Status := Invalid_Header;
      Acquire;
      if Opening then
         if Size < Footer'Length then
            return;
         end if;
         Size := Size - Footer'Length;
         Load (Size, Footer);
         if Compute_XZ_CRC32 (Footer (1 .. 80)) /= U32_LE_At (Footer, 81) then
            Status := Invalid_Checksum;
            return;
         end if;
         Records := U64_LE_At (Footer, 73);
         Bytes := U64_LE_At (Footer, 9);
         Step := U64_LE_At (Footer, 17);
         Total := U64_LE_At (Footer, 33);
         Reader.Incremental := U64_LE_At (Footer, 1) = 16#5843_5044_4952_0004#;
         if (not Reader.Incremental and then U64_LE_At (Footer, 1) /= 16#5843_5044_4952_0003#)
           or else Bytes < 516 or else Step = 0
           or else U64_LE_At (Footer, 25) /= Reader.Source_Size
           or else Records = 0 or else Records > Size / 8
         then
            return;
         end if;
         Size := Size - 8 * Records;
         if not Matches then
            Status := Invalid_Checksum;
            return;
         end if;
         if Cache and then Bytes <= U64 (Natural'Last)
           and then Reader.Budget >= Bytes * 3 + 262_144
         then
            Reader.Cache := new Byte_Array (1 .. Natural (Bytes));
            Reader.Budget := Reader.Budget - Bytes;
         end if;
         Reader.Ready := True;
         Status := Ok;
         return;
      elsif not Reader.Ready or else Offset > Total or else U64 (Output'Length) > Total - Offset then
         return;
      elsif Output'Length = 0 then
         Status := Ok;
         return;
      end if;
      Slot := Offset / Step;
      if Slot >= Records then
         return;
      elsif Bytes > U64'Min (Reader.Budget - Reader.Reserved, U64 (Natural'Last)) then
         raise Storage_Error;
      end if;
      Heap_Bytes.Allocate (Image, Natural (Bytes));
      Start := (if Reader.Incremental then Slot - Slot mod 8 else Slot);
      if Reader.Cache /= null and then Reader.Slot in Start .. Slot then
         Image.Data.all := Reader.Cache.all;
         Start := Reader.Slot + 1;
      else
         Image.Data.all := [others => 0];
      end if;
      for J in Start .. Slot loop
         Cursor := Address (J);
         Limit := Address (J + 1);
         if Cursor >= Limit or else Limit > Size then
            return;
         end if;
         Expand;
      end loop;
      if Image.Data (1 .. 8) /= State_Magic or else
        Compute_XZ_CRC32 (Image.Data (1 .. Natural (Bytes) - 4)) /= U32_LE_At (Image.Data.all, Natural (Bytes) - 3)
      then
         Status := Invalid_Checksum;
         return;
      end if;
      XZ_Transfer_State (S, Image.Data (9)'Address, True, False);
      if S.Output_Total /= Slot * Step or else XZ_Checkpoint_Size (S) /= Bytes then
         return;
      end if;
      Capacity := State_Space (S);
      if Capacity > U64'Min (Reader.Budget - Reader.Reserved - Bytes, U64 (Natural'Last)) then
         raise Storage_Error;
      end if;
      if Reader.Cache /= null and then Reader.Slot /= Slot then
         Reader.Cache.all := Image.Data.all;
         Reader.Slot := Slot;
      end if;
      Charge := Capacity + Bytes;
      Reader.Reserved := Reader.Reserved + Charge;
      Release;
      Heap_Bytes.Allocate (A, Natural (Capacity));
      XZ_Read_Checkpoint (Image.Data.all, Fetch'Unrestricted_Access, Offset, Output, A.Data.all, Status);
   end Run;
begin
   Run;
   Finish;
exception
   when Constraint_Error => Finish; Status := Invalid_Header;
   when Storage_Error => Finish; Status := Insufficient_Memory;
   when SIO.Device_Error | SIO.Use_Error | SIO.Name_Error | SIO.End_Error => Finish; Status := Input_File_Error;
   when others => Finish; raise;
end XZ_Access_Saved;
