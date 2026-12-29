separate (Zlib)
package body XZ_Indexes is
   Invalid, Corrupt, Unsupported, Over_Budget, Interrupted, File_Error : exception;
   procedure Free is new Ada.Unchecked_Deallocation (XZ_Block_Table, XZ_Table_Access);
   procedure Free_Streams is new Ada.Unchecked_Deallocation (XZ_Stream_Table, XZ_Stream_Access);
   procedure Free_Buffer is new Ada.Unchecked_Deallocation (Byte_Array, XZ_Buffer);
   MiB : constant := 1_048_576;
   Base : constant := 65_536;
   Record_Bytes : constant := 48;
   pragma Compile_Time_Error (XZ_Block_Info'Size > 8 * Record_Bytes, "XZ index reservation too small");

   procedure Clear_Cache (Index : in out XZ_Seek_Index) is
   begin
      for B of Index.Cache loop
         Free_Buffer (B);
      end loop;
      Index.Keys := [others => 0];
      Index.Clock := 0;
      Index.Cached := 0;
   end Clear_Cache;

   procedure Release (Index : in out XZ_Seek_Index) is
   begin
      for Buffer of Index.History loop
         Free_Buffer (Buffer);
      end loop;
   end Release;

   procedure Release_History (Index : in out XZ_Seek_Index) renames Release;

   procedure Close (Index : in out XZ_Seek_Index) is
   begin
      if Index.Reading then
         raise Status_Error;
      end if;
      Clear_Cache (Index);
      Index.Cache_Limit := 0;
      Index.Stats := (others => <>);
      Release (Index);
      if Index.Borrowed then
         Index.Directory := null;
         Index.Blocks := null;
         Index.Borrowed := False;
      else
         Free_Streams (Index.Directory);
         Free (Index.Blocks);
      end if;
      Index.Storage := null;
      Index.Remote := null;
      Free_Buffer (Index.Snapshot);
      Index.Ready := False;
      Index.Row_Start := 0;
      Index.Paged := False;
      Index.Last_End := 0;
      Index.Ahead := 0;
      Index.Count := 0;
      Index.Streams := 0;
      Index.Total := 0;
      if SIO.Is_Open (Index.Disk) then
         SIO.Close (Index.Disk);
      end if;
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
      elsif Index.Remote /= null then
         declare
            Done, N : Natural := 0;
            Was_Reading : constant Boolean := Index.Reading;
         begin
            Index.Reading := True;
            while Done < B'Length loop
               Index.Remote (Pos - 1 + U64 (Done), B (B'First + Done .. B'Last), N);
               if N = 0 or else N > B'Length - Done then
                  raise File_Error;
               end if;
               Done := Done + N;
            end loop;
            Index.Reading := Was_Reading;
         exception
            when others =>
               Index.Reading := Was_Reading;
               raise;
         end;
      elsif Index.Snapshot /= null then
         B := Index.Snapshot (Natural (Pos) .. Natural (Pos + U64 (B'Length) - 1));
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

   --  Temporary block records are written in reverse stream and block order.
   --  Store distance from the decoded end until the full size becomes known.
   subtype Row is Stream_Element_Array (1 .. 40);
   procedure Put_Row (Index : in out XZ_Seek_Index; Number : Positive; B : XZ_Block_Info) is
      Bytes : Row;
      procedure Put (At_Byte : Stream_Element_Offset; Value : U64) is
      begin
         for I in 0 .. 7 loop
            Bytes (At_Byte + Stream_Element_Offset (I)) :=
              Stream_Element (Interfaces.Shift_Right (Value, 8 * I) and 255);
         end loop;
      end Put;
   begin
      Put (1, U64 (B.Stream) * 256 + U64 (B.Check));
      Put (9, B.Start);
      Put (17, B.Position);
      Put (25, B.Packed);
      Put (33, B.Plain);
      SIO.Write (Index.Disk, Bytes, SIO.Positive_Count (1 + U64 (Number - 1) * 40));
   end Put_Row;

   function Get_Block (Index : in out XZ_Seek_Index; Number : Positive) return XZ_Block_Info is
      Bytes : Row;
      Data : Byte_Array (1 .. 40) with Import, Address => Bytes'Address;
      Last : Stream_Element_Offset;
   begin
      if not SIO.Is_Open (Index.Disk) then
         return Index.Blocks (Number);
      end if;
      Index.Disk_Mutex.Lock;
      begin
         if Index.Paged then
            declare
               Page : constant Natural := (Number - 1) / 64;
               Size : constant Natural := Natural'Min (64, Index.Count - Page * 64) * 40;
               Offset : constant Natural := (Number - 1) mod 64 * 40;
               Buffer : Stream_Element_Array (1 .. 2_568);
               View : Byte_Array (1 .. 2_568) with Import, Address => Buffer'Address;
               Expected : U64 := 0;
            begin
               SIO.Read (Index.Disk, Buffer (1 .. Stream_Element_Offset (Size + 8)), Last,
                         SIO.Positive_Count (Index.Row_Start + U64 (Page) * 2_568));
               if Last /= Stream_Element_Offset (Size + 8) then
                  raise File_Error;
               end if;
               for B of View (Size + 1 .. Size + 8) loop
                  Expected := Expected * 256 + U64 (B);
               end loop;
               if Expected /= U64 (Compute_XZ_CRC32 (View (1 .. Size))) then
                  raise Corrupt;
               end if;
               Data := View (Offset + 1 .. Offset + 40);
               Last := Bytes'Last;
            end;
         else
            SIO.Read (Index.Disk, Bytes, Last, SIO.Positive_Count
                      (if Index.Row_Start = 0 then 1 + U64 (Index.Count - Number) * 40
                       else Index.Row_Start + U64 (Number - 1) * 40));
         end if;
      exception
         when others =>
            Index.Disk_Mutex.Unlock;
            raise;
      end;
      Index.Disk_Mutex.Unlock;
      if Last /= Bytes'Last then
         raise File_Error;
      end if;
      if Index.Row_Start > 0 then
         --  Persistent records are forward ordered and use network byte order.
         for K in 0 .. 4 loop
            for I in 1 .. 4 loop
               declare
                  L : Byte renames Data (K * 8 + I);
                  R : Byte renames Data (K * 8 + 9 - I);
                  Tmp : constant Byte := L;
               begin
                  L := R;
                  R := Tmp;
               end;
            end loop;
         end loop;
         return (Natural (U64_LE_At (Data, 17) / 256), U64_LE_At (Data, 25), U64_LE_At (Data, 33),
                 U64_LE_At (Data, 1), U64_LE_At (Data, 9), Data (17));
      end if;
      return (Natural (U64_LE_At (Data, 1) / 256), U64_LE_At (Data, 9), Index.Total - U64_LE_At (Data, 17),
              U64_LE_At (Data, 25), U64_LE_At (Data, 33), Data (1));
   exception
      when SIO.Device_Error | SIO.Use_Error | SIO.End_Error => raise File_Error;
   end Get_Block;

   procedure Inspect
     (Index : in out XZ_Seek_Index; Number : Positive; Info : out XZ_Block_Metadata; Status : out Status_Code) is
      Header : Byte_Array (1 .. 1_024);
      Len : Natural;
      Packed, Plain : U64;
   begin
      Info := (others => <>);
      if not Index.Ready or else Index.Reading or else Number > Index.Count then
         raise Invalid;
      end if;
      declare
         Item : constant XZ_Block_Info := Get_Block (Index, Number);
      begin
         Fetch (Index, [], Item.Start, Header (1 .. 1));
         Len := 4 * Natural (Header (1));
         if Len = 0 or else U64 (Len + 4 + Check_Bytes (Item.Check)) >= Item.Packed then
            raise Invalid;
         end if;
         Fetch (Index, [], Item.Start + 1, Header (2 .. Len + 4));
         if Compute_XZ_CRC32 (Header (1 .. Len)) /= U32_LE_At (Header, Len + 1) then
            raise Corrupt;
         end if;
         Parse_XZ_Header (Header (1 .. Len), Info, Packed, Plain, Status);
         if Status /= Ok then
            return;
         end if;
         if (Plain /= U64'Last and then Plain /= Item.Plain)
           or else (Packed /= U64'Last and then Packed /= Item.Packed - U64 (Len + 4 + Check_Bytes (Item.Check)))
         then
            raise Invalid;
         end if;
         Info.Stream_Number := Index.Streams - Item.Stream + 1;
         Info.File_Offset := Item.Start - 1;
         Info.Plain_Offset := Item.Position;
         Info.Unpadded_Bytes := Item.Packed;
         Info.Plain_Bytes := Item.Plain;
         Info.Check := (case Item.Check is when 0 => XZ_None, when 1 => XZ_CRC32,
                        when 4 => XZ_CRC64, when others => XZ_SHA256);
      end;
   exception
      when Invalid | Constraint_Error => Status := Invalid_Header;
      when Corrupt => Status := Invalid_Checksum;
      when File_Error => Status := Input_File_Error;
      when Storage_Error => Status := Insufficient_Memory;
   end Inspect;

   procedure Scan
     (Index : in out XZ_Seek_Index; Image : Byte_Array; Size, Budget : U64;
      Cancel : access function return Boolean;
         Progress : access function (Input_Bytes, Output_Bytes : U64) return Boolean;
      Salvage : Boolean := False)
   is
      Disk : constant Boolean := SIO.Is_Open (Index.Disk);
      Keep : constant Boolean := Image'Length = 0;
      Directory_Bytes, Tail, Before : U64 := 0;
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

      procedure Add_Stream is
         Old : constant Natural := Index.Streams;
         Cap : constant U64 := U64'Max (1, 2 * U64 (Old));
         Others_Bytes : constant U64 :=
           (if Index.Blocks = null then 0 else Record_Bytes * U64 (Index.Blocks'Length));
         Next : XZ_Stream_Access;
      begin
         if Keep and then (Index.Directory = null or else Old = Index.Directory'Length) then
            if Index.Borrowed then
               raise Over_Budget;
            end if;
            if Cap > U64 (Natural'Last) or else
              Base + Others_Bytes + Directory_Bytes + Cap * 64 > Budget
            then
               raise Over_Budget;
            end if;
            Next := new XZ_Stream_Table (1 .. Natural (Cap));
            if Old > 0 then
               Next (1 .. Old) := Index.Directory.all;
            end if;
            Free_Streams (Index.Directory);
            Index.Directory := Next;
            Directory_Bytes := 64 * Cap;
         end if;
         Index.Streams := Old + 1;
      end Add_Stream;

      procedure Grow (N : U64) is
         Old : constant Natural := (if Index.Blocks = null then 0 else Index.Blocks'Length);
         Needed : constant U64 := U64 (Index.Count) + N;
         Cap : U64;
         Next : XZ_Table_Access;
      begin
         if Needed <= U64 (Old) then
            return;
         end if;
         if Index.Borrowed then
            raise Over_Budget;
         end if;
         Cap := U64'Max (Needed, 2 * U64 (Old));
         if Cap > U64 (Natural'Last) or else Cap + U64 (Old) > (Budget - Base - Directory_Bytes) / Record_Bytes then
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
      if Index.Directory /= null then
         Directory_Bytes := 64 * U64 (Index.Directory'Length);
         if Base + Directory_Bytes + Record_Bytes * U64 (Index.Blocks'Length) > Budget then
            raise Over_Budget;
         end if;
      end if;
      Index.Budget := Budget;
      if Size < 32 or else Size mod 4 /= 0 then
         raise Invalid;
      end if;
      while Last > 0 loop
         Tail := Last;
         Before := Index.Total;
         if Progress /= null and then not Progress (Size - Last, 0) then
            raise Interrupted;
         end if;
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
         if not Disk then
            Grow (N);
         elsif N > U64 (Natural'Last - 1 - Index.Count) then
            raise Over_Budget;
         end if;
         Add_Stream;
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
            if not Disk then
               Index.Blocks (Previous + J) := (Index.Streams, 0, 0, Packed, Plain, Check);
            end if;
            Index.Total := Index.Total + Plain;
         end loop;
         if Footer - 4 - Cursor > 3 or else (for some P in Cursor .. Footer - 5 => Octet (P) /= 0)
           or else (not Salvage and then
             (Word (Header) /= 16#587A_37FD# or else Word (Header + 4) /= 16#5A# +
             Interfaces.Shift_Left (Interfaces.Unsigned_32 (Check), 24)))
           or else Octet (Footer + 8) /= 0
         then
            raise Invalid;
         end if;
         if not Salvage then
            Verify (Header + 6, Header + 7, Header + 8);
         end if;
         if Check not in 0 | 1 | 4 | 10 then
            raise Unsupported;
         end if;
         Index.Count := Previous + Natural (N);
         Start := Header + 12;
         if Disk then
            declare
               Distance : U64 := Index.Total;
            begin
               Cursor := First + 1;
               N := Field (Footer - 5);
               for J in reverse Previous + 1 .. Index.Count loop
                  Packed := Field (Footer - 5);
                  Plain := Field (Footer - 5);
                  Put_Row (Index, J, (Index.Streams, Start, Distance, Packed, Plain, Check));
                  Distance := Distance - Plain;
                  Start := Start + (Packed + 3) / 4 * 4;
               end loop;
            end;
         else
            for J in reverse Previous + 1 .. Index.Count loop
               Index.Blocks (J).Start := Start;
               Start := Start + (Index.Blocks (J).Packed + 3) / 4 * 4;
            end loop;
         end if;
         if Keep then
            Index.Directory (Index.Streams) :=
              (Header - 1, Last - Header + 1, Index.Total, Index.Total - Before, Tail - Last, Index.Count, Natural (N),
               (case Check is when 0 => XZ_None, when 1 => XZ_CRC32, when 4 => XZ_CRC64, when others => XZ_SHA256));
         end if;
         Last := Header - 1;
      end loop;
      if Disk then
         SIO.Reset (Index.Disk, SIO.In_File);
      else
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
      end if;
      if Keep then
         for J in 1 .. Index.Streams loop
            declare
               D : XZ_Stream_Metadata renames Index.Directory (J);
            begin
               D.Plain_Offset := Index.Total - D.Plain_Offset;
               D.First_Block := (if D.Block_Count = 0 then 0 else Index.Count - D.First_Block + 1);
            end;
         end loop;
         if Progress /= null and then not Progress (Size, 0) then
            raise Interrupted;
         end if;
      end if;
      Index.Budget := Budget - Directory_Bytes;
      Index.Ready := True;
   end Scan;

   procedure Open
     (Index : in out XZ_Seek_Index; Path : String; Image : Byte_Array; Budget : U64;
      Cancel : access function return Boolean;
         Progress : access function (Input_Bytes, Output_Bytes : U64) return Boolean; Status : out Status_Code;
         Storage : XZ_Index_Storage; Remote : XZ_Read_At := null; Size : U64 := 0;
         Disk, Salvage : Boolean := False) is
   begin
      Close (Index);
      begin
         if Cancel /= null and then Cancel.all then
            raise Interrupted;
         end if;
         if Storage.Blocks /= null or else Storage.Directory /= null then
            if Storage.Blocks = null or else Storage.Directory = null or else Storage.Blocks'First /= 1
              or else Storage.Directory'First /= 1
            then
               raise Invalid;
            end if;
            Index.Borrowed := True;
            Index.Blocks := Storage.Blocks;
            Index.Directory := Storage.Directory;
         end if;
         if Disk then
            SIO.Create (Index.Disk, SIO.Out_File);
            Index.Blocks := new XZ_Block_Table (1 .. 0);
         end if;
         if Remote /= null then
            Index.Remote := Remote;
            Scan (Index, [], Size, Budget, Cancel, Progress);
         elsif Image'Length > 0 then
            if U64 (Image'Length) + Base > Budget then
               raise Over_Budget;
            end if;
            Index.Snapshot := new Byte_Array (1 .. Image'Length);
            Index.Snapshot.all := Image;
            Scan (Index, [], U64 (Image'Length), Budget - U64 (Image'Length), Cancel, Progress);
         elsif Path'Length = 0 then
            raise Invalid;
         else
            Native_Files.Open (Index.File, SIO.In_File, Path, Form => "shared=no");
            Scan (Index, [], U64 (SIO.Size (Index.File)), Budget, Cancel, Progress, Salvage);
         end if;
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

   function Locate (Index : in out XZ_Seek_Index; Offset : U64) return Positive is
      First : Positive := 1;
      After : Positive := Index.Count + 1;
   begin
      while First < After loop
         declare
            Mid : constant Positive := First + (After - First) / 2;
            Item : constant XZ_Block_Info := Get_Block (Index, Mid);
         begin
            if Item.Position + Item.Plain <= Offset then
               First := Mid + 1;
            else
               After := Mid;
            end if;
         end;
      end loop;
      return First;
   end Locate;

   procedure Fragments
     (Index : in out XZ_Seek_Index; Number : Positive;
      Consumer : not null access procedure
        (File_Offset, Plain_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code;
      Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Report : access procedure (Extent : XZ_Fragment_Extent) := null; Known_Prefix : Byte_Array := []) is separate;

   procedure Persist
        (Index : in out XZ_Seek_Index; Path, Sidecar : String; Loading : Boolean; Budget : U64;
         Status : out Status_Code; Trusted : Boolean := False;
         Remote : XZ_Read_At := null; Size : U64 := 0; Direct : Boolean := False;
         Paged : Boolean := False) is separate;

   procedure Visit
     (Index : in out XZ_Seek_Index; Requests : XZ_Intervals;
      Consumer : not null access procedure
        (Request : Positive; Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Diagnostic : access XZ_Diagnostic := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Verify : Natural := 0; Workers : Compression_Workers := 1; Prefetch, Amount : Natural := 0;
      Shared : Boolean := False; Read_Ahead : Natural := 0;
      Observe : access procedure (Stats : XZ_Decode_Statistics) := null;
      Failure : access procedure (Location : XZ_Diagnostic; Reason : Status_Code; Stage : XZ_Failure_Stage) := null)
   is separate;

   function Read
     (Index : in out XZ_Seek_Index; Image : Byte_Array; Offset : U64; Length : Natural; Full : Boolean;
      Workers : Compression_Workers; Max_Block_Bytes : Natural; Status : out Status_Code;
      Cancel : access function return Boolean;
         Progress : access function (Input_Bytes, Output_Bytes : U64) return Boolean) return Byte_Array
   is
      Output : Heap_Bytes.Holder;
      Processed, Produced, Stop, Reserved, Retained : U64 := 0;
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
         Item : constant XZ_Block_Info := Get_Block (Index, Next + Slot - 1);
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
      if not Index.Ready or else Index.Reading then
         raise Invalid;
      end if;
      if (Cancel /= null and then Cancel.all)
        or else (Progress /= null and then not Progress (Processed, Produced))
      then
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
      First := (if Full then 1 else Locate (Index, Offset));
      After := First;
      while After <= Index.Count and then (Full or else Get_Block (Index, After).Position < Stop) loop
         declare
            Slot : constant Positive := 1 + (After - First) mod Workers;
            Plain : constant U64 := Get_Block (Index, After).Plain;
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
      if Retained + Index.Cached > Index.Budget - Reserved then
         Clear_Cache (Index);
      end if;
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
            Index.Stats.Decoded_Blocks := Index.Stats.Decoded_Blocks + U64 (N);
            if N > 1 then
               Index.Stats.Parallel_Batches := Index.Stats.Parallel_Batches + 1;
            end if;
            for J in Next .. Next + N - 1 loop
               Processed := Processed + (Get_Block (Index, J).Packed + 3) / 4 * 4;
               Produced := U64'Min (Stop, Get_Block (Index, J).Position + Get_Block (Index, J).Plain) - Offset;
            end loop;
            if Progress /= null and then not Progress (Processed, Produced) then
               raise Interrupted;
            end if;
            Next := Next + N;
         end;
      end loop;
      if Cancel /= null and then Cancel.all then
         raise Interrupted;
      end if;
      Status := Ok;
      Index.Stats.Input_Bytes := Index.Stats.Input_Bytes + Processed;
      Index.Stats.Output_Bytes := Index.Stats.Output_Bytes + Produced;
      return Output.Data.all;
   exception
      when Corrupt => Status := Invalid_Checksum; return [];
      when File_Error => Status := Input_File_Error; return [];
      when Invalid | Constraint_Error => Status := Invalid_Header; return [];
      when Over_Budget | Storage_Error => Status := Insufficient_Memory; return [];
      when Interrupted => Status := Cancelled; return [];
   end Read;

   function From_Image
     (Input : Byte_Array; Offset : U64; Length : Natural; Full : Boolean; Workers : Compression_Workers;
      Max_Block_Bytes : Natural; Budget : U64; Cancel : access function return Boolean;
         Progress : access function (Input_Bytes, Output_Bytes : U64) return Boolean;
      Status : out Status_Code) return Byte_Array
   is
      Data : constant Byte_Array (1 .. Input'Length) with Import, Address => Input'Address;
      Index : XZ_Seek_Index;
   begin
      Scan (Index, Data, U64 (Data'Length), Budget, Cancel, null);
      return Read (Index, Data, Offset, Length, Full, Workers, Max_Block_Bytes, Status, Cancel, Progress);
   exception
      when Invalid | Constraint_Error => Status := Invalid_Header; return [];
      when Corrupt => Status := Invalid_Checksum; return [];
      when Unsupported => Status := Unsupported_Method; return [];
      when Interrupted => Status := Cancelled; return [];
      when Storage_Error | Over_Budget => Status := Insufficient_Memory; return [];
   end From_Image;
end XZ_Indexes;
