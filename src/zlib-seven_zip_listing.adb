with Zlib.Archive_Paths;
with Zlib.Archive_Unix;
with Zlib.Archive_Metadata;
with Zlib.Seven_Zip_External;
with Zlib.Heap_Bytes;
with Zlib.Seven_Zip_Streams;
with Zlib.Seven_Zip_Digests; use Zlib.Seven_Zip_Digests;
with Ada.Containers.Vectors;
with Zlib.Heap_Objects;
with Ada.Strings.Unbounded;
with Zlib.Seven_Zip_Container;
with Zlib.Seven_Zip_Header_Reading;
with Zlib.Seven_Zip_Numbers;
with Zlib.Seven_Zip_Properties;

package body Zlib.Seven_Zip_Listing is
   package US renames Ada.Strings.Unbounded;

   use type Interfaces.Unsigned_64;

   function List_From_Parts
     (Signature                  : Byte_Array;
      Next_Header                : Byte_Array;
      Password                   : String;
      Decode_Header : not null access function
        (Input         : Byte_Array;
         Method        : Seven_Zip_Methods.Seven_Zip_Coder_Method;
         LZMA_Props    : Byte_Array;
         Expected_Size : Natural;
         Delta_Distance : Positive;
         PPMd_Order : Natural;
         PPMd_Memory : Interfaces.Unsigned_32;
         Status        : out Status_Code) return Byte_Array;
      Fetch_Packed               : access function
        (First, Last : Interfaces.Unsigned_64) return Byte_Array := null;
      Status                     : out Status_Code) return Archive_Entry_Array
   is
      No : constant Archive_Entry_Array (1 .. 0) :=
        [others => (others => <>)];
      No_Bytes : constant Byte_Array (1 .. 0) := [others => 0];

      --  Why the header could not be decoded, when the reason is one the
      --  caller can act on. Without this an encrypted header is indistinct
      --  from a header this reader does not understand, and both come back as
      --  Unsupported_Method -- which for the encrypted one is untrue and
      --  leaves a caller holding the password with nothing to do.
      Header_Failure : Status_Code := Ok;

      --  Decode the next-header bytes into a plain (kHeader 0x01) image.
      function Plain_Header return Byte_Array is
         Base : constant Natural := Signature'First + 32;
         NHO : constant Interfaces.Unsigned_64 := Zlib.Seven_Zip_Numbers.U64_At (Signature, Signature'First + 12);
         Size : constant Interfaces.Unsigned_64 := Seven_Zip_Numbers.U64_At (Signature, Signature'First + 20);
         Start : Natural := Next_Header'First;
         NHS : Natural;

         function Inline_Header (H : Byte_Array; Available : Interfaces.Unsigned_64) return Byte_Array is
            P : Natural := H'First + 1;
            Start_Offset, Length : Interfaces.Unsigned_64;
            function Fetch (First, Last : Interfaces.Unsigned_64) return Byte_Array is
            begin
               if Fetch_Packed /= null then
                  return Fetch_Packed (First, Last);
               end if;
               return Next_Header (Natural (First) .. Natural (Last));
            end Fetch;
         begin
            if P <= H'Last and then H (P) = 2 then
               P := P + 1;
               if not Seven_Zip_Container.Skip_Properties (H, P, H'Last) then
                  return No_Bytes;
               end if;
            end if;
            if P <= H'Last and then H (P) = 3 then
               return Seven_Zip_External.Expand
                 (H (P .. H'Last), Interfaces.Unsigned_64 (Base), Available, Password,
                  Fetch'Access, Start_Offset, Length, Header_Failure);
            end if;
            return H;
         end Inline_Header;

      begin
         if Fetch_Packed = null then
            if NHO > Interfaces.Unsigned_64 (Natural'Last - Base) then
               return No_Bytes;
            end if;
            Start := Base + Natural (NHO);
         end if;
         if Start not in Next_Header'Range
           or else Size > Interfaces.Unsigned_64 (Next_Header'Last - Start + 1)
         then
            Header_Failure := Unexpected_End_Of_Input;
            return No_Bytes;
         end if;
         NHS := Natural (Size);

         declare
            H : constant Byte_Array :=
              Next_Header (Start .. Start + NHS - 1);
         begin
            Header_Failure := Seven_Zip_Container.Validate_Next (Signature, H);
            if Header_Failure /= Ok then
               return No_Bytes;
            elsif H (H'First) = 16#01# then
               return Inline_Header (H, NHO);
            elsif H (H'First) /= 16#17# then
               return No_Bytes;
            end if;
         end;

         declare
            Info : constant Zlib.Seven_Zip_Container.Start_Header_Info :=
              (Payload_First => Base,
               Header_First  => Start,
               Header_Last   => Start + NHS - 1,
               Payload_Count => NHO,
               Header_Count  => NHS,
               Header_CRC    => 0);
            Header_Status : Status_Code := Ok;
            Pack_Pos      : Interfaces.Unsigned_64 := 0;
            Header        : constant Byte_Array :=
              Zlib.Seven_Zip_Header_Reading.Decode_Encoded_Header
                (Next_Header, Password, Info, Decode_Header,
                 Fetch_Packed => Fetch_Packed,
                 Pack_Pos => Pack_Pos, Status => Header_Status);
         begin
            if Header_Status /= Ok
              or else Header'Length = 0
              or else Header (Header'First) /= 16#01#
            then
               if Header_Status /= Ok then
                  Header_Failure := Header_Status;
               end if;
               return No_Bytes;
            end if;

            return Inline_Header (Header, Pack_Pos);
         end;
      end Plain_Header;

      Validation : constant Status_Code := Seven_Zip_Container.Validate_Start (Signature);
      Empty_Header : constant Boolean := Validation = Ok
        and then Seven_Zip_Numbers.U64_At (Signature, Signature'First + 20) = 0;
      Header : constant Byte_Array := (if Validation = Ok and then not Empty_Header then Plain_Header else No_Bytes);
   begin
      Status := Unsupported_Method;
      if Validation /= Ok then
         Status := Validation;
         return No;
      end if;
      if Empty_Header then
         Status := (if Seven_Zip_Numbers.U64_At (Signature, Signature'First + 12) = 0
                    then Seven_Zip_Container.Validate_Next (Signature, []) else Invalid_Header);
         return No;
      end if;
      if Header'Length = 0 or else Header (Header'First) /= 16#01# then
         Status :=
           (if Header_Failure /= Ok then Header_Failure else Unsupported_Method);
         return No;
      end if;

      declare
         P : Natural := Header'First + 1;

         package Sizes is new Ada.Containers.Vectors (Positive, Interfaces.Unsigned_64, Interfaces."=");
         package Counts is new Ada.Containers.Vectors (Positive, Natural);
         Sub_Size, Folder_Size : Sizes.Vector;
         Sub_CRC, Folder_CRC : Checks.Vector;
         Sub_Count : Natural := 0;
         Packs_Left : Natural := 0;
         Num_Folders : Natural := 0;

         function Size_Of (F : Positive) return Interfaces.Unsigned_64 is (Folder_Size.Element (F));
         function CRC_Of (F : Positive) return Digest is
           (if F <= Folder_CRC.Last_Index then Folder_CRC.Element (F) else (False, 0));
         procedure Save_Size (Index, Folder : Positive; Size : Interfaces.Unsigned_64) is
            pragma Unreferenced (Index, Folder);
         begin
            Sub_Size.Append (Size);
         end Save_Size;
         procedure Save_CRC (Index : Positive; Value : Digest) is
            pragma Unreferenced (Index);
         begin
            Sub_CRC.Append (Value);
         end Save_CRC;

         procedure Skip_Number is
            Dummy : Interfaces.Unsigned_64 := 0;
            Ok_N  : constant Boolean :=
              Zlib.Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, Dummy);
         begin
            if not Ok_N then
               raise Constraint_Error;
            end if;
         end Skip_Number;

         function Num return Interfaces.Unsigned_64 is
            R : Interfaces.Unsigned_64 := 0;
         begin
            if not Zlib.Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, R) then
               raise Constraint_Error;
            end if;
            return R;
         end Num;
      begin
         if P <= Header'Last and then Header (P) = 2 then
            P := P + 1;
            if not Seven_Zip_Container.Skip_Properties (Header, P, Header'Last) then
               raise Constraint_Error;
            end if;
         end if;
         if P <= Header'Last and then Header (P) = 16#04# then
            declare
               Layout : Seven_Zip_Streams.Layout;
               Pack_CRC : Checks.Vector;
            begin
               if not Seven_Zip_Streams.Read_Layout (Header, P, Layout, CRCs => Pack_CRC) then
                  raise Constraint_Error;
               end if;
               Packs_Left := Layout.Streams;
               Num_Folders := Layout.Folders;
            end;
            declare
               Out_Per, Terminal : Counts.Vector;
            begin
               for F in 1 .. Num_Folders loop
                  declare
                     NC : constant Natural := Natural (Num);
                     Tot_In, Tot_Out : Natural := 0;
                  begin
                     for C in 1 .. NC loop
                        declare
                           Item : Seven_Zip_Streams.Coder;
                        begin
                           if not Seven_Zip_Streams.Read_Coder (Header, P, Item) then
                              raise Constraint_Error;
                           end if;
                           Tot_In := Tot_In + Natural (Item.Inputs);
                           Tot_Out := Tot_Out + Natural (Item.Outputs);
                           if Item.Properties then
                              declare
                                 PS : constant Natural := Natural (Num);
                              begin
                                 P := P + PS;
                              end;
                           end if;
                        end;
                     end loop;
                     Out_Per.Append (Tot_Out);
                     --  The folder size belongs to the one unbound output,
                     --  which need not be the last descriptor.
                     if Tot_Out = 0 or else Tot_Out > Header'Length then
                        raise Constraint_Error;
                     end if;
                     declare
                        Bound : constant Heap_Bytes.Holder := Heap_Bytes.Filled (0, Tot_Out - 1, 0);
                     begin
                        for K in 1 .. Tot_Out - 1 loop
                           Skip_Number;
                           declare
                              J : constant Natural := Natural (Num);
                           begin
                              if Bound.Data (J) /= 0 then
                                 raise Constraint_Error;
                              end if;
                              Bound.Data (J) := 1;
                           end;
                        end loop;
                        for J in Bound.Data'Range loop
                           if Bound.Data (J) = 0 then
                              Terminal.Append (J + 1);
                              exit;
                           end if;
                        end loop;
                     end;
                     declare
                        NPacked : constant Natural :=
                          Tot_In - (Tot_Out - 1);
                     begin
                        if NPacked = 0 or else NPacked > Packs_Left then
                           raise Constraint_Error;
                        end if;
                        Packs_Left := Packs_Left - NPacked;
                        if NPacked > 1 then
                           for K in 1 .. NPacked loop
                              Skip_Number;
                           end loop;
                        end if;
                     end;
                  end;
               end loop;
               if not Zlib.Seven_Zip_Container.Expect_Byte
                 (Header, P, Header'Last, 16#0C#)
               then
                  Status := Unsupported_Method;
                  return No;
               end if;
               for F in 1 .. Num_Folders loop
                  declare
                     Last_Size : Interfaces.Unsigned_64 := 0;
                  begin
                     for K in 1 .. Out_Per (F) loop
                        if K = Terminal (F) then
                           Last_Size := Num;
                        else
                           Skip_Number;
                        end if;
                     end loop;
                     Folder_Size.Append (Last_Size);
                  end;
               end loop;
            end;
            if not Seven_Zip_Streams.End_Section (Header, P, Num_Folders, Folder_CRC) then
               raise Constraint_Error;
            end if;

            if Packs_Left /= 0 or else not Seven_Zip_Streams.Parse_Substreams
              (Header, P, Num_Folders, Size_Of'Access, CRC_Of'Access, Save_Size'Access, Save_CRC'Access, Sub_Count)
            then
               raise Constraint_Error;
            end if;
         end if;

         if Sub_Count = 0 and then
           (Header (P .. Header'Last) = [0] or else Header (P .. Header'Last) = [5, 0, 0, 0])
         then
            Status := Ok;
            return No;
         end if;
         if P > Header'Last or else Header (P) /= 16#05# then
            Status := Unsupported_Method;
            return No;
         end if;
         P := P + 1;
         declare
            function Checked_Count return Positive is
               Count : constant Natural := Natural (Num);
            begin
               if Count not in 1 .. Header'Length then
                  raise Constraint_Error;
               end if;
               return Count;
            end Checked_Count;
            File_Count : constant Positive := Checked_Count;
            type Has_Stream_Array is array (1 .. File_Count) of Boolean;
            type Is_Dir_Array is array (1 .. File_Count) of Boolean;
            type Names_Array is array (1 .. File_Count) of
              US.Unbounded_String;
            type Files_Record is record
               Has_Stream : Has_Stream_Array :=
                 [others => True];
               Is_Dir : Is_Dir_Array :=
                 [others => False];
               Extra : Names_Array;
               Info : Seven_Zip_Properties.Entry_Metadata_Array (1 .. File_Count);
               Names : Names_Array := [others => US.Null_Unbounded_String];
            end record;
            package Files_Storage is new Heap_Objects (Files_Record);
            Files : Files_Storage.Holder;
            Has_Stream : Has_Stream_Array renames Files.Data.Has_Stream;
            Is_Dir : Is_Dir_Array renames Files.Data.Is_Dir;
            Names : Names_Array renames Files.Data.Names;
            Empty_Seen, Empty_Count : Natural := 0;
            Seen_Empty, Seen_Files, Seen_Names : Boolean := False;
         begin
            loop
               exit when P > Header'Last or else Header (P) = 0;
               declare
                  Prop_Id   : constant Byte := Header (P);
                  Prop_Size : Interfaces.Unsigned_64 := 0;
               begin
                  P := P + 1;
                  if not Zlib.Seven_Zip_Numbers.Read_Number
                    (Header, P, Header'Last, Prop_Size)
                  then
                     Status := Unsupported_Method;
                     return No;
                  end if;
                  declare
                     Prop_First : constant Natural := P;
                     Prop_Last  : constant Natural :=
                       P + Natural (Prop_Size) - 1;
                  begin
                     if Prop_Last > Header'Last then
                        Status := Unsupported_Method;
                        return No;
                     end if;
                     case Prop_Id is
                        when 16#0E# =>
                           if Seen_Empty or else Prop_Size /= Interfaces.Unsigned_64 ((File_Count + 7) / 8) then
                              raise Constraint_Error;
                           end if;
                           Seen_Empty := True;
                           for I in 1 .. File_Count loop
                              if Zlib.Seven_Zip_Properties.Bit_Is_Set
                                (Header, Prop_First, I)
                              then
                                 Empty_Count := Empty_Count + 1;
                                 Has_Stream (I) := False;
                                 Is_Dir (I) := True;
                              end if;
                           end loop;
                        when 16#0F# =>
                           if not Seen_Empty or else Seen_Files
                             or else Prop_Size /= Interfaces.Unsigned_64 ((Empty_Count + 7) / 8)
                           then
                              raise Constraint_Error;
                           end if;
                           Seen_Files := True;
                           Empty_Seen := 0;
                           for I in 1 .. File_Count loop
                              if not Has_Stream (I) then
                                 Empty_Seen := Empty_Seen + 1;
                                 if Zlib.Seven_Zip_Properties.Bit_Is_Set
                                   (Header, Prop_First, Empty_Seen)
                                 then
                                    Is_Dir (I) := False;
                                 end if;
                              end if;
                           end loop;
                        when Archive_Unix.Seven_Tag =>
                           if Prop_Size >= 4 and then Header (Prop_First .. Prop_First + 3) = [65, 90, 80, 49] then
                              declare
                                 Q : Natural := Prop_First + 4;
                              begin
                                 for I in 1 .. File_Count loop
                                    if Q + 1 > Prop_Last then
                                       raise Constraint_Error;
                                    end if;
                                    declare
                                       Count : constant Natural :=
                                         Natural (Header (Q)) + 256 * Natural (Header (Q + 1));
                                    begin
                                       Q := Q + 2;
                                       if Q + Count - 1 > Prop_Last then
                                          raise Constraint_Error;
                                       end if;
                                       Archive_Unix.Append (Files.Data.Extra (I), Header (Q .. Q + Count - 1));
                                       Q := Q + Count;
                                    end;
                                 end loop;
                                 if Q /= Prop_Last + 1 then
                                    raise Constraint_Error;
                                 end if;
                              end;
                           end if;
                        when 16#14# | 16#15# =>
                           if not Seven_Zip_Properties.Read_Metadata
                             (Header, Prop_First, Natural (Prop_Size), File_Count, Prop_Id = 16#14#, Files.Data.Info)
                           then
                              raise Constraint_Error;
                           end if;
                        when 16#11# =>
                           if Seen_Names then
                              raise Constraint_Error;
                           end if;
                           Seen_Names := True;
                           declare
                              NP : Natural := Prop_First + 1;
                           begin
                              if Prop_Size = 0 or else Header (Prop_First) /= 0 then
                                 raise Constraint_Error;
                              end if;
                              for FI in Names'Range loop
                                 Names (FI) := US.To_Unbounded_String
                                   (Seven_Zip_Properties.Read_Name (Header, NP, Prop_Last));
                              end loop;
                              if NP /= Prop_Last + 1 then
                                 raise Constraint_Error;
                              end if;
                           end;
                        when others =>
                           null;
                     end case;
                     P := Prop_Last + 1;
                  end;
               end;
            end loop;

            if File_Count - Empty_Count /= Sub_Count or else not Seen_Names
              or else P /= Header'Last - 1 or else Header (P .. Header'Last) /= [0, 0]
            then
               Status := Invalid_Header;
               return No;
            end if;
            return Result : Archive_Entry_Array (1 .. File_Count) do
               declare
                  Sub_Idx : Natural := 0;
               begin
                  for I in 1 .. File_Count loop
                     declare
                        USz : Interfaces.Unsigned_64 := 0;
                        Crc : Interfaces.Unsigned_32 := 0;
                     begin
                        if Has_Stream (I) then
                           Sub_Idx := Sub_Idx + 1;
                           if Sub_Idx <= Sub_Count then
                              USz := Sub_Size (Sub_Idx);
                              if Sub_Idx <= Sub_CRC.Last_Index then
                                 Crc := Sub_CRC (Sub_Idx).Value;
                              end if;
                           end if;
                        end if;
                        if not Archive_Paths.Matches_Kind (US.To_String (Names (I)), Is_Dir (I)) then
                           raise Constraint_Error;
                        end if;
                        Result (I) :=
                          (Name              => Names (I),
                           Is_Directory      => Is_Dir (I),
                           Compression       => 0,
                           Uncompressed_Size => USz,
                           Compressed_Size   => 0,
                           CRC_32            => Crc,
                           Metadata          => Archive_Metadata.Seven (Files.Data.Info (I)));
                        if US.Length (Files.Data.Extra (I)) > 0 then
                           if US.Length (Result (I).Metadata) > 0 then
                              US.Append (Result (I).Metadata, ";");
                           end if;
                           US.Append (Result (I).Metadata, Files.Data.Extra (I));
                        end if;
                     end;
                  end loop;
                  Status := Ok;
               end;
            end return;
         end;
      end;
   exception
      --  A memory limit is not a data, method or file error.
      when Storage_Error =>
         Status := Insufficient_Memory;
         return No;
      when others =>
         Status := Unsupported_Method;
         return No;
   end List_From_Parts;

   function List
     (Archive_Image              : Byte_Array;
      Password                   : String;
      Decode_Header : not null access function
        (Input         : Byte_Array;
         Method        : Seven_Zip_Methods.Seven_Zip_Coder_Method;
         LZMA_Props    : Byte_Array;
         Expected_Size : Natural;
         Delta_Distance : Positive;
         PPMd_Order : Natural;
         PPMd_Memory : Interfaces.Unsigned_32;
         Status        : out Status_Code) return Byte_Array;
      Status                     : out Status_Code) return Archive_Entry_Array
   is
      First : Natural := Archive_Image'First;
      No : constant Archive_Entry_Array (1 .. 0) :=
        [others => (others => <>)];
   begin
      if Archive_Image'Length < 32
        or else (not Seven_Zip_Container.Has_Archive_Signature (Archive_Image)
                 and then not Seven_Zip_Container.Find_Signature (Archive_Image, First))
      then
         Status := Invalid_Header;
         return No;
      end if;

      --  Both regions are slices of the image at their own offsets, so the
      --  shared walk sees exactly the indices it would have seen before.
      return List_From_Parts
        (Signature                  =>
           Archive_Image (First .. First + 31),
         Next_Header                => Archive_Image,
         Password                   => Password,
         Decode_Header => Decode_Header,
         Fetch_Packed               => null,
         Status                     => Status);
   end List;

end Zlib.Seven_Zip_Listing;
