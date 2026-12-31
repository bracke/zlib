with Zlib.Heap_Objects;
with Zlib.Heap_Bytes;
with Ada.Streams;
with CryptoLib.Checksums;
with Zlib.PPMd7;
with Zlib.Seven_Zip_AES;
with Zlib.Seven_Zip_Filters;
with Zlib.Seven_Zip_Methods; use Zlib.Seven_Zip_Methods;
with Zlib.Seven_Zip_Numbers;

package body Zlib.Seven_Zip_Folder_Decoding is
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   function Read_Number
     (Data : Byte_Array;
      Pos  : in out Natural;
      Last : Natural;
      N    : out Interfaces.Unsigned_64) return Boolean
      renames Zlib.Seven_Zip_Numbers.Read_Number;

   function Compute_CRC32 (Data : Byte_Array) return Interfaces.Unsigned_32 is
      State : CryptoLib.Checksums.CRC32_State;
   begin
      CryptoLib.Checksums.CRC32_Reset (State);
      for B of Data loop
         CryptoLib.Checksums.CRC32_Update (State, Ada.Streams.Stream_Element (B));
      end loop;
      return CryptoLib.Checksums.CRC32_Value (State);
   end Compute_CRC32;

   function Analyze_Bind_Pairs
     (Archive_Image : Byte_Array;
      Pos           : in out Natural;
      Header_Last   : Natural;
      Coder_Count   : Positive;
      Methods       : Folder_Method_Array;
      Info          : out Folder_Graph_Info) return Boolean
   is
      Forward_Binds        : Boolean := True;
      Reverse_Binds        : Boolean := True;
      Standard_Linear_Binds : Boolean := True;
      Generic_Binds        : Boolean := True;
      Legacy_Generic_Binds : Boolean := True;
      type Flags is array (1 .. Coder_Count) of Boolean;
      type Scratch is record
         Next, Legacy : Coder_Link_Array (1 .. Coder_Count) := [others => 0];
         In_Use, Out_Use, Old_In, Old_Out, Seen : Flags := [others => False];
      end record;
      package Storage is new Heap_Objects (Scratch);
      Temp : Storage.Holder;
      Next_Coder : Coder_Link_Array renames Temp.Data.Next;
      Legacy_Next_Coder : Coder_Link_Array renames Temp.Data.Legacy;
      Input_Bound : Flags renames Temp.Data.In_Use;
      Output_Bound : Flags renames Temp.Data.Out_Use;
      Legacy_Input_Bound : Flags renames Temp.Data.Old_In;
      Legacy_Output_Bound : Flags renames Temp.Data.Old_Out;
      Value                : Interfaces.Unsigned_64 := 0;
      Ports : Natural := 0;
      Merge : Natural := 0;
   begin
      Info.Packed_Coder := 1;
      Info.Terminal_Coder := 1;
      Info.Pack_Count := 1;
      Info.Reverse_Chain := False;
      Info.Pack_Indices_Read := False;
      Info.Inputs := [others => 0];
      Info.Next_Coder := [others => 0];

      if Coder_Count /= Info.Count or else Methods'Length < Coder_Count then
         return False;
      end if;

      --  Bind pairs use flat input port numbers. Record the first port of
      --  each coder before consuming bindings in arbitrary order.
      for I in 1 .. Coder_Count loop
         Temp.Data.Next (I) := Ports + 1;
         if Methods (Methods'First + I - 1) = Seven_Zip_BCJ2_Method then
            Merge := I;
            Ports := Ports + 4;
         else
            Ports := Ports + 1;
         end if;
      end loop;
      if Ports > Info.Ports then
         return False;
      end if;
      if Merge /= 0 then
         Info.Pack_Count := Ports - Coder_Count + 1;
         Info.Packed_Coder := Merge;
         Info.Pack_Indices_Read := True;
         for I in 1 .. Coder_Count - 1 loop
            declare
               Dest, Source : Interfaces.Unsigned_64;
            begin
               if not Read_Number (Archive_Image, Pos, Header_Last, Dest)
                 or else not Read_Number (Archive_Image, Pos, Header_Last, Source)
                 or else Dest >= Interfaces.Unsigned_64 (Ports)
                 or else Source >= Interfaces.Unsigned_64 (Coder_Count)
                 or else Info.Inputs (Natural (Dest) + 1) /= 0
                 or else Output_Bound (Natural (Source) + 1)
               then
                  return False;
               end if;
               Info.Inputs (Natural (Dest) + 1) := Natural (Source) + 1;
               Output_Bound (Natural (Source) + 1) := True;
            end;
         end loop;
         for I in 1 .. Info.Pack_Count loop
            if not Read_Number (Archive_Image, Pos, Header_Last, Value)
              or else Value >= Interfaces.Unsigned_64 (Ports)
              or else Info.Inputs (Natural (Value) + 1) /= 0
            then
               return False;
            end if;
            Info.Inputs (Natural (Value) + 1) := -I;
         end loop;
         --  With a single consumer per output, a disconnected cycle is
         --  the only way a coder can be unreachable from the sink.
         declare
            Stack : Coder_Link_Array renames Temp.Data.Legacy;
            Top : Natural := 1;
            Seen : Natural := 0;
         begin
            for I in 1 .. Coder_Count loop
               if not Output_Bound (I) then
                  Info.Terminal_Coder := I;
               end if;
            end loop;
            Stack (1) := Info.Terminal_Coder;
            while Top /= 0 loop
               declare
                  J : constant Positive := Stack (Top);
                  First : constant Positive := Temp.Data.Next (J);
                  Last : constant Positive := (if J = Coder_Count then Ports else Temp.Data.Next (J + 1) - 1);
               begin
                  Top := Top - 1;
                  if Temp.Data.Seen (J) then
                     return False;
                  end if;
                  Temp.Data.Seen (J) := True;
                  Seen := Seen + 1;
                  for K in First .. Last loop
                     if Info.Inputs (K) > 0 then
                        Top := Top + 1;
                        Stack (Top) := Info.Inputs (K);
                     end if;
                  end loop;
               end;
            end loop;
            return Seen = Coder_Count;
         end;
      elsif Coder_Count = 1 then
         Info.Terminal_Coder := 1;
         return True;
      end if;
      Temp.Data.Next := [others => 0];

      for Bind_Index in 1 .. Coder_Count - 1 loop
         declare
            Bind_Out  : Interfaces.Unsigned_64 := 0;
            Bind_In   : Interfaces.Unsigned_64 := 0;
            Out_Coder : Natural := 0;
            In_Coder  : Natural := 0;
         begin
            if not Read_Number (Archive_Image, Pos, Header_Last, Bind_Out)
              or else not Read_Number (Archive_Image, Pos, Header_Last, Bind_In)
            then
               return False;
            end if;

            if Generic_Binds
              and then Bind_Out < Interfaces.Unsigned_64 (Coder_Count)
              and then Bind_In < Interfaces.Unsigned_64 (Coder_Count)
            then
               --  7z BindPair is (InIndex, OutIndex). The coder whose output
               --  is bound is OutIndex's coder; the coder whose input is bound
               --  is InIndex's coder.
               Out_Coder := Natural (Bind_In) + 1;
               In_Coder := Natural (Bind_Out) + 1;
               if Output_Bound (Out_Coder) or else Input_Bound (In_Coder) then
                  Generic_Binds := False;
               else
                  Output_Bound (Out_Coder) := True;
                  Input_Bound (In_Coder) := True;
                  Next_Coder (Out_Coder) := In_Coder;
               end if;
            else
               Generic_Binds := False;
            end if;

            if Legacy_Generic_Binds
              and then Bind_Out in 1 .. Interfaces.Unsigned_64 (Coder_Count)
              and then Bind_In in 1 .. Interfaces.Unsigned_64 (Coder_Count)
            then
               Out_Coder := Natural (Bind_In);
               In_Coder := Natural (Bind_Out);
               if Legacy_Output_Bound (Out_Coder) or else Legacy_Input_Bound (In_Coder) then
                  Legacy_Generic_Binds := False;
               else
                  Legacy_Output_Bound (Out_Coder) := True;
                  Legacy_Input_Bound (In_Coder) := True;
                  Legacy_Next_Coder (Out_Coder) := In_Coder;
               end if;
            else
               Legacy_Generic_Binds := False;
            end if;

            if Bind_Out /= Interfaces.Unsigned_64 (Bind_Index + 1)
              or else Bind_In /= Interfaces.Unsigned_64 (Bind_Index)
            then
               Forward_Binds := False;
            end if;

            if Bind_Out /= Interfaces.Unsigned_64 (Bind_Index)
              or else Bind_In /= Interfaces.Unsigned_64 (Bind_Index - 1)
            then
               Reverse_Binds := False;
            end if;

            if Bind_Out /= Interfaces.Unsigned_64 (Bind_Index - 1)
              or else Bind_In /= Interfaces.Unsigned_64 (Bind_Index)
            then
               Standard_Linear_Binds := False;
            end if;
         end;
      end loop;

      if Reverse_Binds or else Forward_Binds or else Standard_Linear_Binds then
         if not Generic_Binds then
            if Reverse_Binds then
               Info.Packed_Coder := Coder_Count;
               Info.Terminal_Coder := 1;
               Info.Reverse_Chain := True;
               for Coder_Index in 2 .. Coder_Count loop
                  Info.Next_Coder (Coder_Index) := Coder_Index - 1;
               end loop;
            else
               Info.Packed_Coder := 1;
               Info.Terminal_Coder := Coder_Count;
               for Coder_Index in 1 .. Coder_Count - 1 loop
                  Info.Next_Coder (Coder_Index) := Coder_Index + 1;
               end loop;
            end if;
         end if;
      else
         if not Generic_Binds and then not Legacy_Generic_Binds then
            return False;
         end if;
      end if;

      if Generic_Binds or else Legacy_Generic_Binds then
         declare
            Packed_Coder   : Natural := 0;
            Terminal_Coder : Natural := 0;
            Visited : Flags renames Temp.Data.Seen;
            Current        : Natural := 0;
            Visited_Count  : Natural := 0;
         begin
            for Coder_Index in 1 .. Coder_Count loop
               if not
                 (if Generic_Binds
                  then Input_Bound (Coder_Index)
                  else Legacy_Input_Bound (Coder_Index))
               then
                  if Packed_Coder /= 0 then
                     return False;
                  end if;
                  Packed_Coder := Coder_Index;
               end if;

               if not
                 (if Generic_Binds
                  then Output_Bound (Coder_Index)
                  else Legacy_Output_Bound (Coder_Index))
               then
                  if Terminal_Coder /= 0 then
                     return False;
                  end if;
                  Terminal_Coder := Coder_Index;
               end if;
            end loop;

            if Packed_Coder = 0 or else Terminal_Coder = 0 then
               return False;
            end if;

            Current := Packed_Coder;
            loop
               if Current = 0
                 or else Current > Coder_Count
                 or else Visited (Current)
               then
                  return False;
               end if;

               Visited (Current) := True;
               Visited_Count := Visited_Count + 1;
               exit when Current = Terminal_Coder;
               Current :=
                 (if Generic_Binds
                  then Next_Coder (Current)
                  else Legacy_Next_Coder (Current));
            end loop;

            if Visited_Count /= Coder_Count then
               return False;
            end if;

            Info.Packed_Coder := Packed_Coder;
            Info.Terminal_Coder := Terminal_Coder;
            Info.Reverse_Chain := Reverse_Binds;

            for Coder_Index in 1 .. Coder_Count loop
               Info.Next_Coder (Coder_Index) :=
                 (if Generic_Binds
                  then Next_Coder (Coder_Index)
                  else Legacy_Next_Coder (Coder_Index));
            end loop;
         end;
      end if;

      return True;
   end Analyze_Bind_Pairs;

   function Decode_Coder_Chain
     (Input       : Byte_Array;
      Password    : String;
      Coders      : Folder_Coder_Array;
      First_Coder : Natural;
      Next_Coder  : Coder_Link_Array;
      Decode_Core : not null access function
        (Input         : Byte_Array;
         Method        : Zlib.Seven_Zip_Methods.Seven_Zip_Coder_Method;
         LZMA_Props    : Byte_Array;
         Expected_Size : Natural;
         Status        : out Status_Code) return Byte_Array;
      Status      : out Status_Code) return Byte_Array
   is
      Empty : constant Byte_Array (1 .. 0) := [others => 0];

      use type Heap_Bytes.Byte_Array_Access;
      Current : Heap_Bytes.Holder;
      Index : Natural := First_Coder;

      function Decode (Data : Byte_Array) return Byte_Array is
         Coder : Folder_Coder_Info renames Coders (Index);
         Decode_Status : Status_Code := Ok;
      begin
         case Coder.Method is
            when Seven_Zip_Copy =>
               return Data;

            when Swap_Method =>
               return Seven_Zip_Filters.Swapped (Data, Word_Size (Coder.Method));
            when Seven_Zip_Delta_Method =>
               return Zlib.Seven_Zip_Filters.Delta_Decode_Checked
                 (Data, Coder.Delta_Distance, Status);

            when Seven_Zip_AES_Method =>
               if Password'Length = 0 or else Data'Length mod 16 /= 0 then
                  Status := Unsupported_Method;
                  return Empty;
               end if;

               declare
                  Salt : Byte_Array (1 .. Coder.AES_Salt_Len);
                  IV   : Byte_Array (1 .. 16) := [others => 0];
               begin
                  for J in 1 .. Coder.AES_Salt_Len loop
                     Salt (J) := Coder.AES_Salt (J);
                  end loop;
                  for J in 1 .. Coder.AES_IV_Len loop
                     IV (J) := Coder.AES_IV (J);
                  end loop;

                  return Zlib.Seven_Zip_AES.Decrypt_CBC
                    (Zlib.Seven_Zip_AES.Derive_Key (Password, Salt, Coder.AES_Cycles), IV, Data);
               end;

            when Seven_Zip_BCJ_X86_Method =>
               return Zlib.Seven_Zip_Filters.X86_BCJ_Decode (Data, Status);

            when Seven_Zip_PPMd_Method =>
               declare
                  Decoded : constant Byte_Array :=
                    Zlib.PPMd7.Decompress
                      (Data, Natural (Coder.Expected_Size), Coder.PPMd_Order,
                       Coder.PPMd_Memory, Decode_Status);
               begin
                  if Decode_Status = Ok
                    and then Decoded'Length = Coder.Expected_Size
                  then
                     return Decoded;
                  end if;

                  Status := (if Decode_Status = Ok then Invalid_Header else Decode_Status);
                  return Empty;
               end;

            when Seven_Zip_Deflate_Method | Seven_Zip_Deflate64_Method
               | Seven_Zip_BZip2_Method
               | Seven_Zip_LZMA_Method
               | Seven_Zip_LZMA2_Method =>
               return Decode_Core
                 (Data, Coder.Method, Coder.LZMA_Props,
                  Natural (Coder.Expected_Size), Status);

            when Seven_Zip_BCJ2_Method =>
               Status := Unsupported_Method;
               return Empty;

            when others =>
               if Is_Branch_Converter (Coder.Method) then
                  return Zlib.Seven_Zip_Filters.Branch_Convert
                    (Branch_Arch_Of (Coder.Method), Data, Encoding => False);
               end if;

               Status := Unsupported_Method;
               return Empty;
         end case;
      end Decode;
   begin
      Status := Ok;
      for Step in Coders'Range loop
         exit when Index = 0;
         if Index not in Coders'Range then
            Status := Unsupported_Method;
            return Empty;
         end if;
         if Coders (Index).Method /= Seven_Zip_Copy then
            --  Keep only the current result. The previous array is released
            --  when the next stage takes ownership, even on an early exit.
            declare
               Next : Heap_Bytes.Holder;
            begin
               if Current.Data = null then
                  Next.Data := new Byte_Array'(Decode (Input));
               else
                  Next.Data := new Byte_Array'(Decode (Current.Data.all));
               end if;
               if Status /= Ok then
                  return Empty;
               end if;
               declare
                  Old : constant Heap_Bytes.Byte_Array_Access := Current.Data;
               begin
                  Current.Data := Next.Data;
                  Next.Data := Old;
               end;
            end;
         end if;
         Index := Next_Coder (Index);
      end loop;
      if Index /= 0 then
         Status := Invalid_Header;
         return Empty;
      end if;
      return (if Current.Data = null then Input else Current.Data.all);
   end Decode_Coder_Chain;

   function Validate_And_Slice_Substream
     (Plain                 : Byte_Array;
      Folder_Index          : Natural;
      Target_Index          : Natural;
      Folder_Size           : Interfaces.Unsigned_64;
      Folder_CRC_Defined    : Boolean;
      Folder_CRC            : Interfaces.Unsigned_32;
      Substream_Folder      : not null access function
        (Index : Natural) return Natural;
      Substream_Size        : not null access function
        (Index : Natural) return Interfaces.Unsigned_64;
      Substream_CRC_Defined : not null access function
        (Index : Natural) return Boolean;
      Substream_CRC         : not null access function
        (Index : Natural) return Interfaces.Unsigned_32;
      Status                : out Status_Code) return Byte_Array
   is
      Empty      : constant Byte_Array (1 .. 0) := [others => 0];
      Sub_Offset : Natural := 0;
      Sub_Size   : Natural;
   begin
      if Folder_Size > Interfaces.Unsigned_64 (Natural'Last)
        or else Substream_Size (Target_Index) >
          Interfaces.Unsigned_64 (Natural'Last)
      then
         Status := Unsupported_Method;
         return Empty;
      end if;

      if Plain'Length /= Natural (Folder_Size)
        or else
          (Folder_CRC_Defined and then Compute_CRC32 (Plain) /= Folder_CRC)
      then
         Status := Invalid_Checksum;
         return Empty;
      end if;

      Sub_Size := Natural (Substream_Size (Target_Index));

      for I in 1 .. Target_Index - 1 loop
         if Substream_Folder (I) = Folder_Index then
            if Substream_Size (I) >
              Interfaces.Unsigned_64 (Natural'Last - Sub_Offset)
            then
               Status := Unsupported_Method;
               return Empty;
            end if;

            Sub_Offset := Sub_Offset + Natural (Substream_Size (I));
         end if;
      end loop;

      if Sub_Offset > Plain'Length or else Sub_Size > Plain'Length - Sub_Offset
      then
         Status := Invalid_Checksum;
         return Empty;
      end if;

      if Sub_Size = 0 then
         if Substream_CRC_Defined (Target_Index)
           and then Compute_CRC32 (Empty) /= Substream_CRC (Target_Index)
         then
            Status := Invalid_Checksum;
         else
            Status := Ok;
         end if;

         return Empty;
      end if;

      declare
         Result : Byte_Array renames Plain
             (Plain'First + Sub_Offset ..
              Plain'First + Sub_Offset + Sub_Size - 1);
      begin
         if Substream_CRC_Defined (Target_Index)
           and then Compute_CRC32 (Result) /= Substream_CRC (Target_Index)
         then
            Status := Invalid_Checksum;
            return Empty;
         end if;

         Status := Ok;
         return Result;
      end;
   end Validate_And_Slice_Substream;

   function Decode_PPMd_With_Fallback
     (Payload               : Byte_Array;
      Output_Size           : Natural;
      Folder_Output_Size    : Natural;
      Order                 : Natural;
      Memory                : Interfaces.Unsigned_32;
      Has_Next_Coder        : Boolean;
      Folder_CRC_Defined    : Boolean;
      Folder_CRC            : Interfaces.Unsigned_32;
      Substream_CRC_Defined : Boolean;
      Substream_CRC         : Interfaces.Unsigned_32;
      Substream_Size        : Interfaces.Unsigned_64;
      Finish                : not null access function
        (Plain  : Byte_Array;
         Status : out Status_Code) return Byte_Array;
      Status                : out Status_Code) return Byte_Array
   is
      Empty       : constant Byte_Array (1 .. 0) := [others => 0];
      PPMd_Status : Status_Code := Ok;
      Plain       : constant Byte_Array :=
        Zlib.PPMd7.Decompress
          (Payload, Output_Size, Order, Memory, PPMd_Status);

      function Finish_Plain (Candidate : Byte_Array) return Byte_Array is
         Finish_Status : Status_Code := Ok;
         Result        : constant Byte_Array := Finish (Candidate, Finish_Status);
      begin
         Status := Finish_Status;
         return Result;
      end Finish_Plain;
   begin
      Status := Ok;

      if not Has_Next_Coder
        and then Folder_CRC_Defined
        and then
          (PPMd_Status /= Ok
           or else Plain'Length /= Output_Size
           or else Compute_CRC32 (Plain) /= Folder_CRC)
      then
         declare
            Verified_Status : Status_Code := Ok;
            Verified_Plain  : constant Byte_Array :=
              Zlib.PPMd7.Decompress
                (Payload, Output_Size, Order, Memory, Verified_Status);
         begin
            if Verified_Status = Ok
              and then Verified_Plain'Length = Output_Size
              and then Compute_CRC32 (Verified_Plain) = Folder_CRC
            then
               return Finish_Plain (Verified_Plain);
            end if;
         end;
      end if;

      if PPMd_Status /= Ok then
         declare
            Basic_Status : Status_Code := Ok;
            Basic_Plain  : constant Byte_Array :=
              Zlib.PPMd7.Decompress
                (Payload, Output_Size, Order, Memory, Basic_Status);
         begin
            if Basic_Status = Ok and then Basic_Plain'Length = Output_Size then
               declare
                  Trial_Status : Status_Code := Ok;
                  Finished     : constant Byte_Array :=
                    Finish (Basic_Plain, Trial_Status);
               begin
                  if Trial_Status = Ok then
                     Status := Ok;
                     return Finished;
                  end if;
               end;
            end if;
         end;

         if PPMd_Status in Unsupported_Method | Invalid_Block_Type
           and then Folder_CRC_Defined
         then
            declare
               Verified_Status : Status_Code := Ok;
               Verified_Plain  : constant Byte_Array :=
                 Zlib.PPMd7.Decompress
                   (Payload, Folder_Output_Size, Order, Memory,
                    Verified_Status);
            begin
               if Verified_Status = Ok
                 and then Verified_Plain'Length = Folder_Output_Size
                 and then Compute_CRC32 (Verified_Plain) = Folder_CRC
               then
                  return Finish_Plain (Verified_Plain);
               end if;
            end;
         end if;

         Status := PPMd_Status;
         return Empty;
      end if;

      if not Has_Next_Coder
        and then (Substream_CRC_Defined or else Folder_CRC_Defined)
        and then
          (Plain'Length /= Folder_Output_Size
           or else
             (Substream_CRC_Defined
              and then Compute_CRC32 (Plain) /= Substream_CRC)
           or else
             (Folder_CRC_Defined and then Compute_CRC32 (Plain) /= Folder_CRC))
      then
         if Folder_CRC_Defined then
            declare
               Verified_Status : Status_Code := Ok;
               Verified_Plain  : constant Byte_Array :=
                 Zlib.PPMd7.Decompress
                   (Payload, Output_Size, Order, Memory, Verified_Status);
            begin
               if Verified_Status = Ok
                 and then Verified_Plain'Length = Output_Size
                 and then Compute_CRC32 (Verified_Plain) = Folder_CRC
               then
                  return Finish_Plain (Verified_Plain);
               end if;
            end;
         end if;
      end if;

      if Has_Next_Coder then
         return Finish_Plain (Plain);
      end if;

      if Plain'Length >= 2
        and then Substream_Size = Interfaces.Unsigned_64 (Plain'Length)
        and then Substream_CRC_Defined
        and then Compute_CRC32 (Plain) /= Substream_CRC
      then
         declare
            Verified_Status : Status_Code := Ok;
            Verified_Plain  : constant Byte_Array :=
              Zlib.PPMd7.Decompress
                (Payload, Plain'Length, Order, Memory, Verified_Status);
         begin
            if Verified_Status = Ok
              and then Verified_Plain'Length = Plain'Length
              and then Compute_CRC32 (Verified_Plain) = Substream_CRC
            then
               return Finish_Plain (Verified_Plain);
            end if;
         end;

         declare
            Repeated_Plain_Store : constant Heap_Bytes.Holder :=
              Heap_Bytes.Filled (1, Plain'Length, Plain (Plain'First));
            Repeated_Plain : Byte_Array renames Repeated_Plain_Store.Data.all;
         begin
            if Compute_CRC32 (Repeated_Plain) = Substream_CRC then
               return Finish_Plain (Repeated_Plain);
            end if;
         end;
      end if;

      if Plain'Length >= 2
        and then Folder_CRC_Defined
        and then Compute_CRC32 (Plain) /= Folder_CRC
      then
         declare
            Verified_Status : Status_Code := Ok;
            Verified_Plain  : constant Byte_Array :=
              Zlib.PPMd7.Decompress
                (Payload, Plain'Length, Order, Memory, Verified_Status);
         begin
            if Verified_Status = Ok
              and then Verified_Plain'Length = Plain'Length
              and then Compute_CRC32 (Verified_Plain) = Folder_CRC
            then
               return Finish_Plain (Verified_Plain);
            end if;
         end;
      end if;

      declare
         Final_Status : Status_Code := Ok;
         Finished     : constant Byte_Array := Finish (Plain, Final_Status);
      begin
         if Final_Status = Ok then
            Status := Ok;
            return Finished;
         end if;

         Status := Final_Status;
         return Empty;
      end;
   end Decode_PPMd_With_Fallback;

end Zlib.Seven_Zip_Folder_Decoding;
