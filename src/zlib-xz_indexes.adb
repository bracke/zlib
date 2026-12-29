separate (Zlib)
package body XZ_Indexes is
   Invalid, Corrupt, Unsupported, Over_Budget, Interrupted, File_Error : exception;
   procedure Free is new Ada.Unchecked_Deallocation (XZ_Block_Table, XZ_Table_Access);
   procedure Free_Buffer is new Ada.Unchecked_Deallocation (Byte_Array, XZ_Buffer);
   MiB : constant := 1_048_576;
   Base : constant := 65_536;
   Record_Bytes : constant := 48;
   pragma Compile_Time_Error (XZ_Block_Info'Size > 8 * Record_Bytes, "XZ index reservation too small");

   procedure Release (Index : in out XZ_Seek_Index) is
   begin
      for Buffer of Index.History loop
         Free_Buffer (Buffer);
      end loop;
   end Release;

   procedure Close (Index : in out XZ_Seek_Index) is
   begin
      Release (Index);
      Free (Index.Blocks);
      Index.Ready := False;
      Index.Count := 0;
      Index.Total := 0;
      if SIO.Is_Open (Index.File) then
         SIO.Close (Index.File);
      end if;
   exception
      when SIO.Device_Error | SIO.Use_Error => null;
   end Close;

   --  One-based positions in both the array view and the open file.
   procedure Fetch (Index : in out XZ_Seek_Index; Image : Byte_Array; Pos : U64; B : out Byte_Array) is
      Bytes : Stream_Element_Array (1 .. B'Length) with Import, Address => B'Address;
      Last : Stream_Element_Offset;
   begin
      if B'Length = 0 then
         return;
      elsif Image'Length /= 0 then
         B := Image (Natural (Pos) .. Natural (Pos + U64 (B'Length) - 1));
      else
         SIO.Set_Index (Index.File, SIO.Positive_Count (Pos));
         SIO.Read (Index.File, Bytes, Last);
         if Last /= Bytes'Last then
            raise File_Error;
         end if;
      end if;
   exception
      when SIO.Use_Error | SIO.End_Error | SIO.Device_Error | SIO.Status_Error => raise File_Error;
   end Fetch;

   procedure Scan
     (Index : in out XZ_Seek_Index; Image : Byte_Array; Size, Budget : U64;
      Cancel : access function return Boolean)
   is
      Page : Byte_Array (1 .. 8192);
      Origin, Limit : U64 := 0;
      Cursor : U64;
      CRC : CryptoLib.Checksums.CRC32_State;

      function Octet (P : U64) return Byte is
      begin
         if P = 0 or else P > Size then
            raise Invalid;
         end if;
         if P < Origin or else P > Limit then
            if Cancel /= null and then Cancel.all then
               raise Interrupted;
            end if;
            Origin := (P - 1) / Page'Length * Page'Length + 1;
            Limit := U64'Min (Size, Origin + Page'Length - 1);
            Fetch (Index, Image, Origin, Page (1 .. Natural (Limit - Origin + 1)));
         end if;
         return Page (Natural (P - Origin) + 1);
      end Octet;

      function Word (P : U64) return Interfaces.Unsigned_32 is
         V : Interfaces.Unsigned_32 := 0;
      begin
         for J in 0 .. 3 loop
            V := V or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Octet (P + U64 (J))), 8 * J);
         end loop;
         return V;
      end Word;

      procedure Verify (First, Last, Target : U64) is
      begin
         CryptoLib.Checksums.CRC32_Reset (CRC);
         for P in First .. Last loop
            CryptoLib.Checksums.CRC32_Update (CRC, Stream_Element (Octet (P)));
         end loop;
         if CryptoLib.Checksums.CRC32_Value (CRC) /= Word (Target) then
            raise Corrupt;
         end if;
      end Verify;

      function Field (Last : U64) return U64 is
         Value : U64 := 0;
         B : Byte;
      begin
         for J in 0 .. 8 loop
            if Cursor > Last then
               raise Invalid;
            end if;
            B := Octet (Cursor);
            Cursor := Cursor + 1;
            Value := Value or Interfaces.Shift_Left (U64 (B and 127), J * 7);
            if B < 128 then
               if B = 0 and then J > 0 then
                  raise Invalid;
               end if;
               return Value;
            end if;
         end loop;
         raise Invalid;
      end Field;

      procedure Grow (N : U64) is
         Old : constant Natural := (if Index.Blocks = null then 0 else Index.Blocks'Length);
         Needed : constant U64 := U64 (Index.Count) + N;
         Cap : U64;
         Next : XZ_Table_Access;
      begin
         if Needed <= U64 (Old) then
            return;
         end if;
         Cap := U64'Max (Needed, 2 * U64 (Old));
         if Cap > U64 (Natural'Last) or else Cap + U64 (Old) > (Budget - Base) / Record_Bytes then
            raise Over_Budget;
         end if;
         Next := new XZ_Block_Table (1 .. Natural (Cap));
         if Index.Count > 0 then
            Next (1 .. Index.Count) := Index.Blocks (1 .. Index.Count);
         end if;
         Free (Index.Blocks);
         Index.Blocks := Next;
      end Grow;

      Last : U64 := Size;
      Footer, First, Header, Bytes, N, Packed, Plain, Padded, Start : U64;
      Check : Byte;
      Previous : Natural;
   begin
      if Budget < Base then
         raise Over_Budget;
      end if;
      Index.Budget := Budget;
      if Size < 32 or else Size mod 4 /= 0 then
         raise Invalid;
      end if;
      while Last > 0 loop
         while Last >= 4 and then Word (Last - 3) = 0 loop
            Last := Last - 4;
         end loop;
         if Last < 32 or else Octet (Last - 1) /= 16#59# or else Octet (Last) /= 16#5A# then
            raise Invalid;
         end if;
         Footer := Last - 11;
         Verify (Footer + 4, Footer + 9, Footer);
         Bytes := 4 * (1 + U64 (Word (Footer + 4)));
         if Bytes < 8 or else Bytes > Last - 24 then
            raise Invalid;
         end if;
         First := Footer - Bytes;
         Verify (First, Footer - 5, Footer - 4);
         if Octet (First) /= 0 then
            raise Invalid;
         end if;
         Cursor := First + 1;
         N := Field (Footer - 5);
         if N > (Footer - 4 - Cursor) / 2 then
            raise Invalid;
         end if;
         Grow (N);
         Previous := Index.Count;
         Header := First - 12;
         Check := Octet (Footer + 9);
         --  Streams are discovered backwards. Store their records in reverse
         --  order too, then reverse once to obtain a searchable file index.
         for J in reverse 1 .. Natural (N) loop
            Packed := Field (Footer - 5);
            Plain := Field (Footer - 5);
            Padded := (Packed + 3) / 4 * 4;
            if Packed < 5 or else Padded >= Header or else Plain > U64'Last - Index.Total then
               raise Invalid;
            end if;
            Header := Header - Padded;
            Index.Blocks (Previous + J) := (0, 0, Packed, Plain, Check);
            Index.Total := Index.Total + Plain;
         end loop;
         if Footer - 4 - Cursor > 3 or else (for some P in Cursor .. Footer - 5 => Octet (P) /= 0)
           or else Word (Header) /= 16#587A_37FD# or else Word (Header + 4) /= 16#5A# +
             Interfaces.Shift_Left (Interfaces.Unsigned_32 (Check), 24)
           or else Octet (Footer + 8) /= 0
         then
            raise Invalid;
         end if;
         Verify (Header + 6, Header + 7, Header + 8);
         if Check not in 0 | 1 | 4 | 10 then
            raise Unsupported;
         end if;
         Index.Count := Previous + Natural (N);
         Start := Header + 12;
         for J in reverse Previous + 1 .. Index.Count loop
            Index.Blocks (J).Start := Start;
            Start := Start + (Index.Blocks (J).Packed + 3) / 4 * 4;
         end loop;
         Last := Header - 1;
      end loop;
      for J in 1 .. Index.Count / 2 loop
         declare
            Other : constant Positive := Index.Count - J + 1;
            Temp : constant XZ_Block_Info := Index.Blocks (Other);
         begin
            Index.Blocks (Other) := Index.Blocks (J);
            Index.Blocks (J) := Temp;
         end;
      end loop;
      Start := 0;
      for J in 1 .. Index.Count loop
         Index.Blocks (J).Position := Start;
         Start := Start + Index.Blocks (J).Plain;
      end loop;
      Index.Ready := True;
   end Scan;

   procedure Open
     (Index : in out XZ_Seek_Index; Path : String; Budget : U64;
      Cancel : access function return Boolean; Status : out Status_Code) is
   begin
      Close (Index);
      begin
         if Cancel /= null and then Cancel.all then
            raise Interrupted;
         end if;
         Native_Files.Open (Index.File, SIO.In_File, Path, Form => "shared=no");
         Scan (Index, [], U64 (SIO.Size (Index.File)), Budget, Cancel);
         Status := Ok;
         return;
      exception
         when Invalid | Constraint_Error => Status := Invalid_Header;
         when Unsupported => Status := Unsupported_Method;
         when Corrupt => Status := Invalid_Checksum;
         when Interrupted => Status := Cancelled;
         when Over_Budget | Storage_Error => Status := Insufficient_Memory;
         when others => Status := Input_File_Error;
      end;
      Close (Index);
   end Open;

   function Read
     (Index : in out XZ_Seek_Index; Image : Byte_Array; Offset : U64; Length : Natural; Full : Boolean;
      Workers : Compression_Workers; Max_Block_Bytes : Natural; Status : out Status_Code;
      Cancel : access function return Boolean) return Byte_Array
   is
      Output : Heap_Bytes.Holder;
      Stop, Reserved, Retained : U64 := 0;
      First, After, Next : Natural;
      Need : array (1 .. Workers) of Natural := [others => 0];

      --  Workers share one open file. Serialize only seek/read pairs and
      --  keep potentially blocking I/O outside the protected operation.
      protected Gate is
         entry Lock;
         procedure Unlock;
      private
         Busy : Boolean := False;
      end Gate;
      protected body Gate is
         entry Lock when not Busy is
         begin
            Busy := True;
         end Lock;
         procedure Unlock is
         begin
            Busy := False;
         end Unlock;
      end Gate;

      procedure Decode (Slot : Positive; Result : out Status_Code) is
         Item : XZ_Block_Info renames Index.Blocks (Next + Slot - 1);
         Cursor : U64 := Item.Start;
         Last : constant U64 := Cursor + (Item.Packed + 3) / 4 * 4;
         Position : U64 := Item.Position;
         Size : U64;
         procedure Supply (B : out Byte_Array; Count : out Natural) is
         begin
            Count := Natural (U64'Min (B'Length, Last - Cursor));
            if Count > 0 then
               if Image'Length = 0 then
                  Gate.Lock;
                  begin
                     Fetch (Index, Image, Cursor, B (B'First .. B'First + Count - 1));
                  exception
                     when others => Gate.Unlock; raise;
                  end;
                  Gate.Unlock;
               else
                  Fetch (Index, Image, Cursor, B (B'First .. B'First + Count - 1));
               end if;
               Cursor := Cursor + U64 (Count);
            end if;
         end Supply;
         procedure Consume (B : Byte_Array; Continue : in out Boolean) is
            Left : constant U64 := U64'Max (Position, Offset);
            Right : constant U64 := U64'Min (Position + U64 (B'Length), Stop);
         begin
            if Left < Right then
               Output.Data (1 + Natural (Left - Offset) .. Natural (Right - Offset)) :=
                 B (B'First + Natural (Left - Position) .. B'First + Natural (Right - Position) - 1);
            end if;
            Position := Position + U64 (B'Length);
            Continue := True;
         end Consume;
      begin
         if not Full and then Item.Plain = 0 then
            Result := Ok;
            return;
         end if;
         XZ_Wide_Stream (Supply'Access, Consume'Access, Item.Plain, Size, Result, Item.Plain,
                         History => Index.History (Slot), Expected => Item.Packed, Check_Id => Item.Check);
         if Result = Ok and then (Size /= Item.Plain or else Position /= Item.Position + Size) then
            Result := Invalid_Header;
         end if;
      exception
         when File_Error => Result := Input_File_Error;
      end Decode;
   begin
      if not Index.Ready then
         raise Invalid;
      end if;
      if Cancel /= null and then Cancel.all then
         raise Interrupted;
      end if;
      if Full then
         if Index.Total > U64 (Length) then
            raise Over_Budget;
         end if;
         Stop := Index.Total;
      else
         if Offset > Index.Total or else U64 (Length) > Index.Total - Offset then
            raise Invalid;
         end if;
         if Length = 0 then
            Status := Ok;
            return [];
         end if;
         Stop := Offset + U64 (Length);
      end if;
      First := 1;
      After := Index.Count + 1;
      if not Full then
         while First < After loop
            declare
               Mid : constant Positive := First + (After - First) / 2;
               Item : XZ_Block_Info renames Index.Blocks (Mid);
            begin
               if Item.Position + Item.Plain <= Offset then
                  First := Mid + 1;
               else
                  After := Mid;
               end if;
            end;
         end loop;
      end if;
      After := First;
      while After <= Index.Count and then (Full or else Index.Blocks (After).Position < Stop) loop
         declare
            Slot : constant Positive := 1 + (After - First) mod Workers;
            Plain : constant U64 := Index.Blocks (After).Plain;
         begin
            if Plain > U64 (Max_Block_Bytes) then
               raise Over_Budget;
            end if;
            Need (Slot) := Natural'Max (Need (Slot), Natural (Plain));
         end;
         After := After + 1;
      end loop;

      Reserved := Base + 2 * (Stop - Offset) + MiB * U64 (Natural'Min (Workers, After - First));
      if Index.Blocks /= null then
         Reserved := Reserved + Record_Bytes * U64 (Index.Blocks'Length);
      end if;
      for N of Need loop
         Reserved := Reserved + U64 (N);
      end loop;
      if Reserved > Index.Budget then
         raise Over_Budget;
      end if;
      for I in Index.History'Range loop
         if Index.History (I) /= null then
            if I > Workers or else Index.History (I)'Length < Need (I) then
               Free_Buffer (Index.History (I));
            else
               Retained := Retained + U64 (Index.History (I)'Length - Need (I));
            end if;
         end if;
      end loop;
      if Retained > Index.Budget - Reserved then
         Release (Index);
      end if;
      for I in Need'Range loop
         if Index.History (I) = null and then Need (I) > 0 then
            Index.History (I) := new Byte_Array (1 .. Need (I));
         end if;
      end loop;
      Heap_Bytes.Allocate (Output, Natural (Stop - Offset));
      Next := First;
      while Next < After loop
         if Cancel /= null and then Cancel.all then
            raise Interrupted;
         end if;
         declare
            N : constant Positive := Positive'Min (Workers, After - Next);
         begin
            Parallel_Jobs.Run (N, Decode'Access, Status);
            if Status /= Ok then
               return [];
            end if;
            Next := Next + N;
         end;
      end loop;
      if Cancel /= null and then Cancel.all then
         raise Interrupted;
      end if;
      Status := Ok;
      return Output.Data.all;
   exception
      when Invalid | Constraint_Error => Status := Invalid_Header; return [];
      when Over_Budget | Storage_Error => Status := Insufficient_Memory; return [];
      when Interrupted => Status := Cancelled; return [];
   end Read;

   function From_Image
     (Input : Byte_Array; Offset : U64; Length : Natural; Full : Boolean; Workers : Compression_Workers;
      Max_Block_Bytes : Natural; Budget : U64; Cancel : access function return Boolean;
      Status : out Status_Code) return Byte_Array
   is
      Data : constant Byte_Array (1 .. Input'Length) with Import, Address => Input'Address;
      Index : XZ_Seek_Index;
   begin
      Scan (Index, Data, U64 (Data'Length), Budget, Cancel);
      return Read (Index, Data, Offset, Length, Full, Workers, Max_Block_Bytes, Status, Cancel);
   exception
      when Invalid | Constraint_Error => Status := Invalid_Header; return [];
      when Corrupt => Status := Invalid_Checksum; return [];
      when Unsupported => Status := Unsupported_Method; return [];
      when Interrupted => Status := Cancelled; return [];
      when Storage_Error | Over_Budget => Status := Insufficient_Memory; return [];
   end From_Image;
end XZ_Indexes;
