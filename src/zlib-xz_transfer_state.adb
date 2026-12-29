with System.Storage_Elements;
separate (Zlib)
procedure XZ_Transfer_State
  (S : in out XZ_Filter_State; Address : System.Address; Loading, Models : Boolean)
is
   use System.Storage_Elements;
   subtype U32 is Interfaces.Unsigned_32;
   subtype U64 is Interfaces.Unsigned_64;
   Size : constant Positive := (if Models then 65_536 else 504);
   Data : Byte_Array (1 .. Size) with Import, Address => Address;
   Pos : Natural := 0;
   --  Wire version 2 uses little-endian integers and explicit enum positions.
   generic
      type Scalar is (<>);
      Width : Positive := 4;
   procedure Field (V : in out Scalar);
   procedure Field (V : in out Scalar) is
      N : U64 := 0;
   begin
      if Loading then
         for J in reverse 1 .. Width loop
            N := 256 * N + U64 (Data (Pos + J));
         end loop;
         V := Scalar'Val (N);
      else
         N := Scalar'Pos (V);
         for J in 1 .. Width loop
            Data (Pos + J) := Byte (N mod 256);
            N := N / 256;
         end loop;
      end if;
      Pos := Pos + Width;
   end Field;
   procedure Word is new Field (U32);
   procedure Long is new Field (U64, 8);
   procedure Number is new Field (Natural);
   procedure Flag is new Field (Boolean, 1);
   procedure Octet is new Field (Byte, 1);
   procedure Phase is new Field (XZ_Filter_Phase);
   procedure Goal is new Field (XZ_Goal);
   procedure Method is new Field (XZ_Match_Finder);
   procedure Check is new Field (XZ_Check);
   procedure Kind is new Field (XZ_Filter_Kind);

   procedure Pipeline_State (C : in out XZ_Incremental_Check) is
      use type System.Bit_Order;
      Stream : aliased XZ_State_Stream;
      --  CryptoLib streams eight state words, 64 pending bytes, the used
      --  count and the total length. Normalize each scalar separately.
      procedure Transfer (Count, Width : Positive) is
      begin
         for I in 1 .. Count loop
            for J in 1 .. Width loop
               declare
                  K : constant Stream_Element_Offset := Stream.Cursor + Stream_Element_Offset
                    (if System.Default_Bit_Order = System.Low_Order_First then J else Width + 1 - J);
               begin
                  Pos := Pos + 1;
                  if Loading then
                     Stream.Data (K) := Stream_Element (Data (Pos));
                  else
                     Data (Pos) := Byte (Stream.Data (K));
                  end if;
               end;
            end loop;
            Stream.Cursor := Stream.Cursor + Stream_Element_Offset (Width);
         end loop;
      end Transfer;
   begin
      Word (C.CRC32);
      Long (C.CRC64);
      for Lane of C.Stages loop
         Number (Lane.Pending);
         Word (Lane.Position);
         Word (Lane.Mask);
         Number (Lane.Next);
         for B of Lane.Delta_Window loop
            Octet (B);
         end loop;
         for I in 0 .. Lane.Pending - 1 loop
            Octet (Lane.Buffer (I));
         end loop;
      end loop;
      if S.Check = XZ_SHA256 then
         if not Loading then
            CryptoLib.Hashes.SHA256_Context'Write (Stream'Access, C.SHA);
            if Stream.Cursor /= 116 then
               raise Constraint_Error;
            end if;
            Stream.Cursor := 8;
         end if;
         Transfer (8, 4);
         Transfer (64, 1);
         Transfer (1, 4);
         Transfer (1, 8);
         if Loading then
            Stream.Cursor := 8;
            CryptoLib.Hashes.SHA256_Context'Read (Stream'Access, C.SHA);
         end if;
      end if;
   end Pipeline_State;
begin
   if Models then
      declare
         Base : constant System.Address :=
           S.Base + Storage_Offset (Prefix_Space (S)) + Storage_Offset (S.Alignment_Skip);
         Decoder : LZMA2_Decoder.Context with Import, Address => Base;
         C : XZ_Incremental_Check with Import, Address => Base + Storage_Offset (Decoder_Space);
         procedure Move (V : in out U32) is
         begin
            Word (V);
         end Move;
      begin
         LZMA2_Decoder.Transfer (Decoder, Loading, Move'Access);
         if S.Early then
            Pipeline_State (C);
         end if;
      end;
      return;
   end if;
   Phase (S.Phase);
   Number (S.Seed_Length);
   Flag (S.Early);
   Long (S.Input_Total);
   Long (S.Output_Total);
   Long (S.Decoded);
   Flag (S.Raw);
   Flag (S.Single);
   Flag (S.Closing);
   Flag (S.Boundary);
   Flag (S.Index_Output);
   Number (S.Padding);
   Number (S.Zeros);
   Number (S.First);
   Number (S.Header_Size);
   Number (S.Window);
   Number (S.Filter_Count);
   Long (S.Packed);
   Long (S.Expected_Packed);
   Long (S.Expected_Plain);
   for F of S.Filters loop
      Kind (F.Kind);
      Number (F.Distance);
      Word (F.Start_Offset);
   end loop;
   Goal (S.Profile.Goal);
   Flag (S.Profile.Adaptive_Properties);
   Flag (S.Profile.Adaptive_Blocks);
   Number (S.Profile.Dictionary_Bytes);
   Number (S.Settings.Level);
   Number (S.Settings.Dictionary_Log);
   Number (S.Tuning.LC);
   Number (S.Tuning.LP);
   Number (S.Tuning.PB);
   Method (S.Tuning.Finder);
   Number (S.Tuning.Nice_Length);
   Number (S.Tuning.Search_Depth);
   Flag (S.Tuning.Auto_Filter);
   Check (S.Check);
   Number (S.Block_Size);
   Number (S.Index_Size);
   Long (S.Remaining);
   Long (S.Dictionary_Limit);
   Number (S.Used);
   Number (S.Need);
   Number (S.Pending);
   Number (S.Sent);
   Number (S.Records);
   Number (S.Count);
   Number (S.Scan.Next);
   Number (S.Scan.Plain);
   Number (S.Scan.Unpadded);
   Octet (S.Id);
end XZ_Transfer_State;
