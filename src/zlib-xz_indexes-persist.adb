separate (Zlib.XZ_Indexes)
procedure Persist
  (Index : in out XZ_Seek_Index; Path, Sidecar : String; Loading : Boolean; Budget : U64;
   Status : out Status_Code; Trusted : Boolean := False;
         Remote : XZ_Read_At := null; Size : U64 := 0; Direct : Boolean := False;
         Paged : Boolean := False)
is
   Input : Codec_Input;
   Target : Staged_Output.Staged_File;
   Streams, Blocks, Source_Size, Version : U64;
   V1 : constant U64 := 16#585A_494E_4445_5801#;
   V2 : constant U64 := V1 + 1;
   V3 : constant U64 := V2 + 1;
   V4 : constant U64 := V3 + 1;
   V5 : constant U64 := V4 + 1;
   CRC : Interfaces.Unsigned_32 := 0;
   function Get return U64 is
      Bytes : Stream_Element_Array (1 .. 8);
      Last : Stream_Element_Offset;
      V : U64 := 0;
   begin
      if Direct then
         SIO.Read (Index.Disk, Bytes, Last);
      else
         SIO.Read (Input.File, Bytes, Last);
      end if;
      if Last /= Bytes'Last then
         raise Invalid;
      end if;
      for B of Bytes loop
         V := Interfaces.Shift_Left (V, 8) or U64 (B);
      end loop;
      declare
         Data : Byte_Array (1 .. 8) with Import, Address => Bytes'Address;
      begin
         CRC := Compute_XZ_CRC32 (Data, CRC);
      end;
      return V;
   end Get;
   procedure Field (V : U64) is
      Bytes : Byte_Array (1 .. 8);
   begin
      if Loading then
         if Get /= V then
            raise Invalid;
         end if;
      else
         for I in Bytes'Range loop
            Bytes (I) := Byte (Interfaces.Shift_Right (V, 8 * (8 - I)) and 255);
         end loop;
         Staged_Output.Write (Target, Bytes);
         CRC := Compute_XZ_CRC32 (Bytes, CRC);
      end if;
   end Field;

   procedure Fingerprint is
      Ctx : CryptoLib.Hashes.SHA256_Context;
      Page : Byte_Array (1 .. 8_192);
      Bytes : Stream_Element_Array (1 .. 8_192) with Import, Address => Page'Address;
      Pos : U64 := 0;
      N : Natural;
   begin
      if Trusted then
         for J in 1 .. 4 loop
            declare
               Ignored : constant U64 := Get;
               pragma Unreferenced (Ignored);
            begin
               null;
            end;
         end loop;
         return;
      end if;
      CryptoLib.Hashes.Initialize_SHA256 (Ctx);
      while Pos < Source_Size loop
         N := Natural (U64'Min (Page'Length, Source_Size - Pos));
         Fetch (Index, [], Pos + 1, Page (1 .. N));
         CryptoLib.Hashes.Update (Ctx, Bytes (1 .. Stream_Element_Offset (N)));
         Pos := Pos + U64 (N);
      end loop;
      declare
         Digest : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (Ctx);
         V : U64 := 0;
      begin
         for I in Digest'Range loop
            V := V * 256 + U64 (Digest (I));
            if I mod 8 = 0 then
               if Loading then
                  if Get /= V then
                     raise Corrupt;
                  end if;
               else
                  Field (V);
               end if;
               V := 0;
            end if;
         end loop;
      end;
   end Fingerprint;

   function Length (V : U64) return U64 is
      X : U64 := V;
      N : U64 := 1;
   begin
      while X >= 128 loop
         N := N + 1;
         X := X / 128;
      end loop;
      return N;
   end Length;

   --  Reconstruct positions using canonical VLI widths. No source bytes are
   --  read here. Require every extent to fit before advancing the cursor.
   procedure Restore is
      File_Pos, Plain_Pos : U64 := 0;
      Next : Natural := 0;
      procedure Advance (N : U64) is
      begin
         if N > Source_Size - File_Pos then
            raise Invalid;
         end if;
         File_Pos := File_Pos + N;
      end Advance;
   begin
      for D of Index.Directory.all loop
         D.File_Offset := Get;
         D.Padding_Bytes := Get;
         D.Block_Count := Natural (Get);
         D.Check := XZ_Check'Val (Get);
         if Version = V5 then
            D.Packed_Bytes := Get;
            D.Plain_Bytes := Get;
         end if;
      end loop;
      for I in reverse Index.Directory'Range loop
         declare
            D : XZ_Stream_Metadata renames Index.Directory (I);
            Code : constant Byte := (case D.Check is when XZ_None => 0, when XZ_CRC32 => 1,
                                     when XZ_CRC64 => 4, when XZ_SHA256 => 10);
            Bytes : U64 := 1 + Length (U64 (D.Block_Count));
            Packed, Plain : U64;
         begin
            if File_Pos /= D.File_Offset or else D.Padding_Bytes mod 4 /= 0 or else
              D.Block_Count > Natural (Blocks) - Next
            then
               raise Invalid;
            end if;
            D.Plain_Offset := Plain_Pos;
            D.First_Block := (if D.Block_Count = 0 then 0 else Next + 1);
            if Version = V5 then
               if D.Packed_Bytes < 32 or else D.Plain_Bytes > U64'Last - Plain_Pos then
                  raise Invalid;
               end if;
               Advance (D.Packed_Bytes);
               Plain_Pos := Plain_Pos + D.Plain_Bytes;
               Next := Next + D.Block_Count;
            else
               Advance (12);
               for J in 1 .. D.Block_Count loop
                  Packed := Get;
                  Plain := Get;
                  if Packed not in 5 .. 2 ** 63 - 1 or else Plain >= 2 ** 63 or else Plain > U64'Last - Plain_Pos then
                     raise Invalid;
                  end if;
                  Next := Next + 1;
                  if Direct then
                     Field (U64 (I) * 256 + U64 (Code));
                     Field (File_Pos + 1);
                     Field (Plain_Pos);
                  else
                     Index.Blocks (Next) := (I, File_Pos + 1, Plain_Pos, Packed, Plain, Code);
                  end if;
                  Advance ((Packed + 3) / 4 * 4);
                  Plain_Pos := Plain_Pos + Plain;
                  Bytes := Bytes + Length (Packed) + Length (Plain);
               end loop;
               Advance ((Bytes + 3) / 4 * 4 + 16);
               D.Packed_Bytes := File_Pos - D.File_Offset;
               D.Plain_Bytes := Plain_Pos - D.Plain_Offset;
            end if;
            Advance (D.Padding_Bytes);
         end;
      end loop;
      if Next /= Natural (Blocks) or else File_Pos /= Source_Size then
         raise Invalid;
      end if;
      Index.Count := Next;
      Index.Streams := Natural (Streams);
      Index.Total := Plain_Pos;
      Index.Budget := Budget - 64 * Streams;
      Index.Ready := True;
   end Restore;
begin
   Status := Invalid_Header;
   if Index.Reading then
      return;
   end if;
   if Loading then
      Close (Index);
      if Direct then
         Native_Files.Open (Index.Disk, SIO.In_File, Sidecar, Form => "shared=no");
      else
         Native_Files.Open (Input.File, SIO.In_File, Sidecar, Form => "shared=no");
      end if;
   elsif Index.Ready then
      if SIO.Is_Open (Index.File) and then Native_Files.Same_File (Index.File, Sidecar) then
         return;
      end if;
      Staged_Output.Create (Target, Sidecar);
   else
      return;
   end if;
   if Loading then
      Version := Get;
      if Version not in V1 | V2 | V3 | V4 | V5 or else Direct /= (Version in V4 | V5)
        or else (Trusted and then Version = V1)
      then
         raise Invalid;
      end if;
      Streams := Get;
      Blocks := Get;
      if Streams not in 1 .. U64 (Natural'Last) or else Blocks > U64 (Natural'Last)
        or else U64 (if Direct then SIO.Size (Index.Disk) else SIO.Size (Input.File)) /=
          (if Version in V3 | V4 | V5 then 64 elsif Version = V2 then 32 else 24) + 32 * Streams
            + (if Direct then 40 else 16) * Blocks
            + (if Version = V5 then 16 * Streams + 8 * ((Blocks + 63) / 64) else 0)
      then
         raise Invalid;
      elsif Base + 64 * Streams + (if Direct then 0 else Record_Bytes * Blocks) > Budget then
         raise Over_Budget;
      end if;
      Index.Directory := new XZ_Stream_Table (1 .. Natural (Streams));
      Index.Blocks := new XZ_Block_Table (1 .. (if Direct then 0 else Natural (Blocks)));
      if Direct then
         Index.Paged := Version = V5;
         Index.Row_Start := (if Index.Paged then 65 + Streams * 48 else 25 + Streams * 32);
      end if;
      if Remote /= null then
         Index.Remote := Remote;
         Source_Size := Size;
      else
         Native_Files.Open (Index.File, SIO.In_File, Path, Form => "shared=no");
         Source_Size := U64 (SIO.Size (Index.File));
      end if;
      if Trusted or else Direct then
         Restore;
      else
         Scan (Index, [], Source_Size, Budget, null, null);
         if U64 (Index.Count) /= Blocks or else U64 (Index.Streams) /= Streams then
            raise Invalid;
         end if;
      end if;
   else
      if Paged and then not Direct then
         raise Invalid;
      end if;
      Version := (if Paged then V5 elsif Direct then V4 else V3);
      declare
         D : XZ_Stream_Metadata renames Index.Directory (1);
      begin
         Source_Size := D.File_Offset + D.Packed_Bytes + D.Padding_Bytes;
      end;
      Field (Version);
      Field (U64 (Index.Streams));
      Field (U64 (Index.Count));
   end if;
   if not Trusted and then not (Direct and Loading) then
      for I in 1 .. Index.Streams loop
         declare
            D : XZ_Stream_Metadata renames Index.Directory (I);
         begin
            Field (D.File_Offset);
            Field (D.Padding_Bytes);
            Field (U64 (D.Block_Count));
            Field (XZ_Check'Pos (D.Check));
            if Paged then
               Field (D.Packed_Bytes);
               Field (D.Plain_Bytes);
            end if;
         end;
      end loop;
      if Paged then
         Fingerprint;
         Field (U64 (CRC));
         CRC := 0;
      end if;
      for I in 1 .. Index.Count loop
         declare
            Item : constant XZ_Block_Info := Get_Block (Index, I);
         begin
            Field (Item.Packed);
            Field (Item.Plain);
            if Direct then
               Field (U64 (Item.Stream) * 256 + U64 (Item.Check));
               Field (Item.Start);
               Field (Item.Position);
               if Paged and then (I mod 64 = 0 or else I = Index.Count) then
                  Field (U64 (CRC));
                  CRC := 0;
               end if;
            end if;
         end;
      end loop;
   end if;
   if Version in V3 | V4 or else (Loading and then Version = V5) then
      Fingerprint;
   end if;
   if Version in V2 | V3 | V4 or else (Loading and then Version = V5) then
      declare
         Expected : constant U64 := U64 (CRC);
      begin
         if not Loading then
            Field (Expected);
         elsif Get /= Expected then
            raise Corrupt;
         end if;
      end;
   end if;
   if not Loading then
      Staged_Output.Commit (Target);
   end if;
   Status := Ok;
exception
   when Staged_Output.Output_Failed => Status := Output_File_Error;
   when E : others =>
      if Loading then
         Close (Index);
      end if;
      declare
         use Ada.Exceptions;
         Id : constant Exception_Id := Exception_Identity (E);
      begin
         if Id = Over_Budget'Identity or else Id = Storage_Error'Identity then
            Status := Insufficient_Memory;
         elsif Id = Corrupt'Identity then
            Status := Invalid_Checksum;
         elsif Id = Unsupported'Identity then
            Status := Unsupported_Method;
         elsif Id = Invalid'Identity or else Id = Constraint_Error'Identity or else Id = SIO.End_Error'Identity then
            Status := Invalid_Header;
         else
            Status := Input_File_Error;
         end if;
      end;
end Persist;
