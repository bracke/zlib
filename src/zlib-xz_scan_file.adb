separate (Zlib)
procedure XZ_Scan_File
     (Path : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Consumer : not null access procedure
        (File_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Policy : XZ_Recovery_Policy := Checked_Only;
      Report : access procedure (Event : XZ_Recovery_Event) := null; Byte_Scan : Boolean := False;
      Strict : Boolean := False;
      Copy : access procedure (Packed : Byte_Array; Code : Byte; Unpadded, Plain : Natural) := null;
      Boundary : access procedure (Code : Byte; Padding : Interfaces.Unsigned_64) := null)
is
   subtype U64 is Interfaces.Unsigned_64;
   Input : Codec_Input;
   File : SIO.File_Type renames Input.File;
   Store : Heap_Bytes.Holder;
   First : Positive := 1;
   Last : Natural := 0;
   Offset, Delivered : U64 := 0;
   Id : Byte := 255;
   Checks : constant Byte_Array := [1, 4, 10, 0];
   Continue : Boolean := True;
   EOF, Limited_Block : Boolean := False;
   Cap : constant Positive := 2 * Max_Block_Bytes + 65_536;
   Stopped : exception;
   Accepted, Padding : U64 := 0;
   Footer_End : U64 := 0;

   procedure Notice (Kind : XZ_Recovery_Kind; Start, Bytes, Plain : U64; Reason : Status_Code) is
   begin
      if Report /= null then
         Report ((Kind, Start, Bytes, Delivered, Plain, Reason));
      end if;
   end Notice;
   procedure Gap is
   begin
      if Accepted < Offset then
         Notice (Damaged_Region, Accepted, Offset - Accepted, 0, Invalid_Header);
      end if;
      Accepted := Offset;
   end Gap;
   procedure Deliver (Packed, Plain : Byte_Array; Code : Byte; Unpadded : Natural) is
   begin
      if Code = 0 and then Policy /= Include_Unchecked then
         Notice (Skipped_Block, Offset, Packed'Length, Plain'Length, Unsupported_Method);
         return;
      end if;
      if Copy /= null then
         Copy (Packed, Code, Unpadded, Plain'Length);
      end if;
      Consumer (Offset, Plain, Continue);
      Notice ((if Code = 0 then Unchecked_Block else Verified_Block), Offset, Packed'Length, Plain'Length, Ok);
      Delivered := Delivered + U64 (Plain'Length);
      Recovered := Recovered + 1;
   end Deliver;

   procedure Poll is
   begin
      if Progress /= null and then not Progress (Offset, Delivered) then
         raise Stopped;
      end if;
   end Poll;

   --  Retain unread bytes when a candidate crosses a page. On a bad
   --  checksum resume scanning four bytes from its original start.
   function Have (N : Positive) return Boolean is
      Keep : constant Natural := Last - First + 1;
   begin
      if N <= Keep then
         return True;
      elsif EOF then
         return False;
      elsif N > Cap then
         Limited_Block := True;
         return False;
      end if;
      if N > Store.Data'Length then
         declare
            Old : Heap_Bytes.Holder;
         begin
            Old.Data := Store.Data;
            Store.Data := null;
            Heap_Bytes.Allocate (Store, Natural'Min (Cap, Natural'Max (N, 2 * Old.Data'Length)));
            Store.Data (1 .. Keep) := Old.Data (First .. Last);
         end;
      else
         Store.Data (1 .. Keep) := Store.Data (First .. Last);
      end if;
      First := 1;
      Last := Keep;
      while Last < N loop
         Poll;
         declare
            Data : Byte_Array renames Store.Data (Last + 1 .. Store.Data'Last);
            View : Stream_Element_Array (1 .. Data'Length) with Import, Address => Data'Address;
            Read : Stream_Element_Offset;
         begin
            SIO.Read (File, View, Read);
            if Read = 0 then
               EOF := True;
               return False;
            end if;
            Last := Last + Natural (Read);
         end;
      end loop;
      return True;
   end Have;
begin
   Recovered := 0;
   Poll;
   --  An intact directory gives exact damaged extents and avoids guessing
   --  block boundaries inside compressed data. Salvage also works without it.
   if Strict or else Report /= null or else Policy /= Checked_Only or else Boundary /= null then
      declare
         Index : XZ_Seek_Index;
         Current : Natural := 0;
         procedure Through (Stream : Natural) is
         begin
            if Boundary /= null then
               while Current < Stream loop
                  declare
                     D : XZ_Stream_Metadata renames Index.Directory (Index.Streams - Current);
                     Code : constant Byte := (case D.Check is when XZ_None => 0, when XZ_CRC32 => 1,
                                              when XZ_CRC64 => 4, when XZ_SHA256 => 10);
                  begin
                     Boundary (Code, Padding);
                     Padding := D.Padding_Bytes;
                     Current := Current + 1;
                  end;
               end loop;
            end if;
         end Through;
      begin
         XZ_Open_Index (Index, Path, Status);
         if not Strict and then Status in Invalid_Header | Invalid_Checksum then
            XZ_Open_Recovery (Index, Path, Status);
         end if;
         if Status = Ok then
            for I in 1 .. Index.Count loop
               declare
                  B : XZ_Block_Info renames Index.Blocks (I);
                  Bytes : constant U64 := (B.Packed + 3) / 4 * 4;
                  Plain : Heap_Bytes.Holder;
                  Last_Read : Stream_Element_Offset;
               begin
                  Through (Index.Streams - B.Stream + 1);
                  Offset := B.Start - 1;
                  Poll;
                  if B.Check = 0 and then Policy /= Include_Unchecked then
                     Notice (Skipped_Block, Offset, Bytes, B.Plain, Unsupported_Method);
                     if Strict or else Policy = Reject_Unchecked then
                        Status := Unsupported_Method;
                        return;
                     end if;
                  elsif B.Plain > Max_Output_Bytes - Delivered or else B.Plain > U64 (Max_Block_Bytes)
                    or else Bytes > U64 (Cap)
                  then
                     Notice (Skipped_Block, Offset, Bytes, B.Plain, Insufficient_Memory);
                     Status := Insufficient_Memory;
                     return;
                  else
                     Heap_Bytes.Finalize (Store);
                     Heap_Bytes.Allocate (Store, Natural (Bytes));
                     declare
                        View : Stream_Element_Array (1 .. Stream_Element_Offset (Bytes))
                          with Import, Address => Store.Data.all'Address;
                     begin
                        SIO.Set_Index (Index.File, SIO.Positive_Count (B.Start));
                        SIO.Read (Index.File, View, Last_Read);
                        if Last_Read /= View'Last then
                           raise SIO.End_Error;
                        end if;
                     end;
                     XZ_Verify (Store.Data.all, B.Check, (0, Natural (B.Plain), Natural (B.Packed)), Plain, Status);
                     if Status = Ok then
                        Deliver (Store.Data.all, Plain.Data.all, B.Check, Natural (B.Packed));
                     else
                        Notice (Skipped_Block, Offset, Bytes, B.Plain, Status);
                        if Strict or else Status = Insufficient_Memory then
                           return;
                        end if;
                     end if;
                  end if;
                  Offset := Offset + Bytes;
                  exit when not Continue;
               end;
            end loop;
            if Boundary /= null then
               Through (Index.Streams);
               Boundary (255, Padding);
            end if;
            Poll;
            Status := (if Recovered > 0 or else (Boundary /= null and then Index.Count = 0)
                       then Ok else Invalid_Header);
            return;
         elsif Strict or else Status in Input_File_Error | Insufficient_Memory then
            return;
         end if;
      end;
   end if;
   Native_Files.Open (File, SIO.In_File, Path, Form => "shared=no");
   Heap_Bytes.Allocate (Store, 65_536);
   while Have (4) loop
      declare
         Skip : Positive := (if Byte_Scan then 1 else 4);
      begin
         if Have (12) and then Store.Data (First .. First + 5) = XZ_Magic
           and then Store.Data (First + 6) = 0
           and then Compute_XZ_CRC32 (Store.Data (First + 6 .. First + 7)) = U32_LE_At (Store.Data.all, First + 8)
         then
            Gap;
            Accepted := Offset + 12;
            Id := Store.Data (First + 7);
            if Boundary /= null and then Id in 0 | 1 | 4 | 10 then
               Boundary (Id, Padding);
            end if;
            Padding := 0;
            Footer_End := 0;
            if Id = 0 and then Policy = Reject_Unchecked then
               Status := Unsupported_Method;
               return;
            end if;
            Skip := 12;
         elsif Boundary /= null and then Store.Data (First + 2 .. First + 3) = [89, 90]
           and then Store.Data (First) = 0 and then Store.Data (First + 1) = Id
         then
            Footer_End := Offset + 4;
            Padding := 0;
         elsif Boundary /= null and then Footer_End /= 0 and then Footer_End + Padding = Offset
           and then Store.Data (First .. First + 3) = [0, 0, 0, 0]
         then
            Padding := Padding + 4;
         elsif Store.Data (First) /= 0 and then
           (not Byte_Scan or else (Have (4 * (Natural (Store.Data (First)) + 1)) and then
             Compute_XZ_CRC32 (Store.Data (First .. First + 4 * Natural (Store.Data (First)) - 1)) =
               U32_LE_At (Store.Data.all, First + 4 * Natural (Store.Data (First)))))
         then
            for Code of Checks loop
               if (if Code = 0 then Id = 0 and then (Policy = Include_Unchecked or else Report /= null)
                   else Byte_Scan or else Id = 255 or else Code = Id)
               then
                  declare
                     Scan : XZ_Scan_State;
                     Need, N : Natural;
                     Plain : Heap_Bytes.Holder;
                     Local : Status_Code;
                  begin
                     loop
                        XZ_Measure (Store.Data (First .. Last), Code,
                                    Natural (U64'Min (Max_Output_Bytes - Delivered, U64 (Max_Block_Bytes))),
                                    Scan, Need, Local);
                        exit when Need = 0 or else not Have (Need);
                     end loop;
                     if Local = Insufficient_Memory then
                        Limited_Block := True;
                     elsif Local = Ok then
                        N := (Scan.Unpadded + 3) / 4 * 4;
                        XZ_Verify (Store.Data (First .. First + N - 1), Code, Scan, Plain, Local);
                        if Local = Insufficient_Memory then
                           raise Storage_Error;
                        elsif Local = Ok then
                           Poll;
                           Gap;
                           Deliver (Store.Data (First .. First + N - 1), Plain.Data.all, Code, Scan.Unpadded);
                           Accepted := Offset + U64 (N);
                           Skip := N;
                           exit;
                        end if;
                     end if;
                  end;
               end if;
            end loop;
         end if;
         First := First + Skip;
         Offset := Offset + U64 (Skip);
         exit when not Continue;
      end;
   end loop;
   Poll;
   if Continue then
      Offset := U64 (SIO.Size (File));
      Gap;
   end if;
   if Boundary /= null then
      Boundary (255, Padding);
   end if;
   SIO.Close (File);
   Status := (if Limited_Block then Insufficient_Memory elsif Recovered > 0 then Ok else Invalid_Header);
exception
   when Stopped => Status := Cancelled;
   when Storage_Error => Status := Insufficient_Memory;
   when SIO.Use_Error | SIO.Device_Error | SIO.Name_Error | SIO.End_Error => Status := Input_File_Error;
end XZ_Scan_File;
