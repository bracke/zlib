separate (Zlib)
function XZ_Indexed
  (Input : Byte_Array; Offset : Interfaces.Unsigned_64; Length : Natural; Full : Boolean;
   Workers : Compression_Workers; Max_Block_Bytes : Natural; Status : out Status_Code)
   return Byte_Array
is
   subtype U64 is Interfaces.Unsigned_64;
   Data : constant Byte_Array (1 .. Input'Length) with Import, Address => Input'Address;
   Invalid, Corrupt, Unsupported, Over_Budget : exception;
   type Stream_Info is record
      Header, First_Record, Count : Natural;
   end record;
   package Streams is new Ada.Containers.Vectors (Positive, Stream_Info);
   Catalogue : Streams.Vector;
   Total, Stop : U64 := 0;
   Output : Heap_Bytes.Holder;

   function Field (Cursor : in out Natural; Last : Natural) return U64 is
      V : U64;
   begin
      if not Read_VLI (Data, Cursor, Last, V) then
         raise Invalid;
      end if;
      return V;
   end Field;

   procedure Check_CRC (First, Last, Word : Natural) is
   begin
      if Compute_CRC32 (Data (First .. Last)) /= U32_LE_At (Data, Word) then
         raise Corrupt;
      end if;
   end Check_CRC;

   --  Locate concatenated streams from the end. Store only one descriptor
   --  per stream, then walk its records forwards in bounded batches.
   procedure Scan is
      Last : Natural := Data'Last;
      Footer, Index, Cursor, First, Header, Count : Natural;
      Size, N, Packed, Plain, Padded : U64;
   begin
      if Last < 32 or else Last mod 4 /= 0 then
         raise Invalid;
      end if;
      while Last > 0 loop
         while Last >= 4 and then Data (Last - 3 .. Last) = [0, 0, 0, 0] loop
            Last := Last - 4;
         end loop;
         if Last < 32 or else Data (Last - 1 .. Last) /= [16#59#, 16#5A#] then
            raise Invalid;
         end if;
         Footer := Last - 11;
         Check_CRC (Footer + 4, Footer + 9, Footer);
         Size := 4 * (1 + U64 (U32_LE_At (Data, Footer + 4)));
         if Size < 8 or else Size > U64 (Last - 24) then
            raise Invalid;
         end if;
         Index := Footer - Natural (Size);
         Check_CRC (Index, Footer - 5, Footer - 4);
         if Data (Index) /= 0 then
            raise Invalid;
         end if;
         Cursor := Index + 1;
         N := Field (Cursor, Footer - 5);
         if N > U64 ((Footer - 4 - Cursor) / 2) then
            raise Invalid;
         end if;
         Count := Natural (N);
         First := Cursor;
         Header := Index - 12;
         for I in 1 .. Count loop
            Packed := Field (Cursor, Footer - 5);
            Plain := Field (Cursor, Footer - 5);
            Padded := (Packed + 3) / 4 * 4;
            if Packed < 5 or else Padded >= U64 (Header) or else Plain > U64'Last - Total then
               raise Invalid;
            end if;
            Header := Header - Natural (Padded);
            Total := Total + Plain;
         end loop;
         if Footer - 4 - Cursor > 3 or else (for some I in Cursor .. Footer - 5 => Data (I) /= 0)
           or else Data (Header .. Header + 5) /= [16#FD#, 16#37#, 16#7A#, 16#58#, 16#5A#, 0]
           or else Data (Header + 6) /= 0
           or else Data (Header + 6 .. Header + 7) /= Data (Footer + 8 .. Footer + 9)
         then
            raise Invalid;
         end if;
         Check_CRC (Header + 6, Header + 7, Header + 8);
         if Data (Header + 7) not in 0 | 1 | 4 | 10 then
            raise Unsupported;
         end if;
         Catalogue.Append (Stream_Info'(Header, First, Count));
         Last := Header - 1;
      end loop;
   end Scan;

   type Job is record
      Header, Start, Packed, Plain : Natural;
      Position : U64;
   end record;
   Batch : array (1 .. Workers) of Job;
   Filled : Natural := 0;

   procedure Decode (Slot : Positive; Result : out Status_Code) is
      Item : Job renames Batch (Slot);
      Cursor : Natural := Item.Header;
      Last : Natural := Cursor + 11;
      Phase : Natural := 0;
      Position : U64 := Item.Position;
      Size : U64;
      Records, Trailer : Byte_Vectors.Vector;

      --  Supply a virtual one-block stream to the normal decoder. Its index
      --  check verifies both observed sizes against the original record.
      procedure Read (B : out Byte_Array; Count : out Natural) is
      begin
         if Cursor > Last then
            Phase := Phase + 1;
            if Phase = 1 then
               Cursor := Item.Start;
               Last := Cursor + (Item.Packed + 3) / 4 * 4 - 1;
            elsif Phase = 2 then
               Count := Natural (Trailer.Length);
               B (B'First .. B'First + Count - 1) := To_Byte_Array (Trailer);
               return;
            else
               Count := 0;
               return;
            end if;
         end if;
         Count := Natural'Min (B'Length, Last - Cursor + 1);
         B (B'First .. B'First + Count - 1) := Data (Cursor .. Cursor + Count - 1);
         Cursor := Cursor + Count;
      end Read;

      --  Each job owns a disjoint interval. Publish only after all checks pass.
      procedure Consume (B : Byte_Array; Continue : in out Boolean) is
         First : constant U64 := U64'Max (Position, Offset);
         After : constant U64 := U64'Min (Position + U64 (B'Length), Stop);
      begin
         if First < After then
            Output.Data (1 + Natural (First - Offset) .. Natural (After - Offset)) :=
              B (B'First + Natural (First - Position) .. B'First + Natural (After - Position) - 1);
         end if;
         Position := Position + U64 (B'Length);
         Continue := True;
      end Consume;
   begin
      Append_Bytes (Records, [0, 1]);
      Append_VLI (Records, U64 (Item.Packed));
      Append_VLI (Records, U64 (Item.Plain));
      Append_XZ_Footer (Trailer, Records, Data (Item.Header + 7));
      XZ_Decompress_Stream (Read'Access, Consume'Access, Item.Plain, Size, Result, Item.Plain);
      if Result = Ok and then (Size /= U64 (Item.Plain) or else Position /= Item.Position + Size) then
         Result := Invalid_Header;
      end if;
   end Decode;

   Position : U64 := 0;
   Cursor, Start : Natural;
   Packed, Plain : U64;
begin
   Scan;
   if Full then
      if Total > U64 (Length) then
         raise Over_Budget;
      end if;
      Stop := Total;
   else
      if Offset > Total or else U64 (Length) > Total - Offset then
         raise Invalid;
      end if;
      Stop := Offset + U64 (Length);
   end if;
   Heap_Bytes.Allocate (Output, Natural (Stop - Offset));
   Status := Ok;
   for Stream of reverse Catalogue loop
      Cursor := Stream.First_Record;
      Start := Stream.Header + 12;
      for I in 1 .. Stream.Count loop
         Packed := Field (Cursor, Data'Last);
         Plain := Field (Cursor, Data'Last);
         if Full or else (Length > 0 and then Plain > 0 and then Position < Stop and then Position + Plain > Offset)
         then
            if Plain > U64 (Max_Block_Bytes) then
               raise Over_Budget;
            end if;
            Filled := Filled + 1;
            Batch (Filled) := (Stream.Header, Start, Natural (Packed), Natural (Plain), Position);
            if Filled = Workers then
               Parallel_Jobs.Run (Filled, Decode'Access, Status);
               if Status /= Ok then
                  return [];
               end if;
               Filled := 0;
            end if;
         end if;
         Start := Start + (Natural (Packed) + 3) / 4 * 4;
         Position := Position + Plain;
      end loop;
   end loop;
   if Filled > 0 then
      Parallel_Jobs.Run (Filled, Decode'Access, Status);
   end if;
   if Status /= Ok then
      return [];
   end if;
   return Output.Data.all;
exception
   when Invalid | Constraint_Error => Status := Invalid_Header; return [];
   when Corrupt => Status := Invalid_Checksum; return [];
   when Unsupported => Status := Unsupported_Method; return [];
   when Storage_Error | Over_Budget => Status := Insufficient_Memory; return [];
end XZ_Indexed;
