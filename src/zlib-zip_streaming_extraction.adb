with Zlib.Archive_Paths;
with Zlib.Archive_Metadata;
with Zlib.ZIP_Legacy;
with Zlib.LZMA_Decoder;
with Zlib.BZip2_Decoder;
with Zlib.Archive_Parts;
with Zlib.Zip_AES;
with Zlib.Deflate64;
with Zlib.PPMd8;
with Zlib.Archive_Directory_Extraction;
with Zlib.Heap_Objects;
with Zlib.Heap_Bytes;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with CryptoLib.Checksums;
with Interfaces;
with Zlib.Native_Files;
with Zlib.Staged_Output;
with Zlib.ZIP_End_Records;

package body Zlib.ZIP_Streaming_Extraction is

   package SIO renames Ada.Streams.Stream_IO;
   package US renames Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   Chunk_Size  : constant := 64 * 1024;

   Central_Signature : constant Interfaces.Unsigned_32 := 16#0201_4B50#;
   Local_Signature   : constant Interfaces.Unsigned_32 := 16#0403_4B50#;

   Method_Stored  : constant Interfaces.Unsigned_16 := 0;
   Method_Deflate : constant Interfaces.Unsigned_16 := 8;

   ---------------------------------------------------------------------------
   --  Little-endian field readers over an in-memory window, shared with
   --  Zlib.ZIP_End_Records.
   ---------------------------------------------------------------------------

   function U16_At
     (Data : Byte_Array; Pos : Natural) return Interfaces.Unsigned_16
      renames Zlib.ZIP_End_Records.U16_At;

   function U32_At
     (Data : Byte_Array; Pos : Natural) return Interfaces.Unsigned_32
      renames Zlib.ZIP_End_Records.U32_At;

   function U64_At
     (Data : Byte_Array; Pos : Natural) return Interfaces.Unsigned_64
      renames Zlib.ZIP_End_Records.U64_At;

   ---------------------------------------------------------------------------
   --  Positioned reads. Stream_IO indices are 1-based; ZIP offsets are 0-based.
   ---------------------------------------------------------------------------

   use Archive_Parts;

   --  One complete directory record always fits, including all three
   --  variable fields. Refill at a record boundary, even across disks.
   Max_Record : constant := 46 + 3 * 65_535;
   type Window is record
      Base, Next : Size_64 := 0;
      Valid : Natural := 0;
   end record;

   function Directory_Window (Size : Size_64) return Heap_Bytes.Holder is
   begin
      if Size = 0 then
         return Heap_Bytes.Create (1, 0);
      end if;
      return Heap_Bytes.Create (0, Natural (Size_64'Min (Size, Max_Record)) - 1);
   end Directory_Window;

   function Next_Record
     (Parts : access Layout; File : in out SIO.File_Type; Start, Length : Size_64;
      State : in out Window; Buffer : in out Byte_Array; Pos : out Natural) return Boolean
   is
      Good : Boolean;
      N : Natural;
   begin
      if State.Next > Length or else Length - State.Next < 46 then
         return False;
      end if;
      for Attempt in 1 .. 2 loop
         Pos := Natural (State.Next - State.Base);
         if Pos + 46 <= State.Valid then
            if U32_At (Buffer, Pos) /= Central_Signature then
               return False;
            end if;
            N := 46 + Natural (U16_At (Buffer, Pos + 28)) + Natural (U16_At (Buffer, Pos + 30))
              + Natural (U16_At (Buffer, Pos + 32));
            if Pos + N <= State.Valid then
               State.Next := State.Next + Size_64 (N);
               return True;
            end if;
         end if;
         exit when Attempt = 2;
         State.Base := State.Next;
         State.Valid := Natural (Size_64'Min (Buffer'Length, Length - State.Base));
         Read_At (Parts, File, Start + State.Base, Buffer (0 .. State.Valid - 1), Good);
         if not Good then
            return False;
         end if;
      end loop;
      return False;
   end Next_Record;

   function Complete_Directory
     (Parts : access Layout; File : in out SIO.File_Type; Start, Length, Consumed : Size_64) return Boolean
   is
      Header : Byte_Array (0 .. 5);
      Good : Boolean;
   begin
      if Consumed = Length then
         return True;
      elsif Consumed > Length or else Length - Consumed < Header'Length then
         return False;
      end if;
      Read_At (Parts, File, Start + Consumed, Header, Good);
      return Good and then ZIP_End_Records.Valid_Tail (Header, Length - Consumed);
   end Complete_Directory;

   procedure Locate_Set
     (Parts : access Layout; File : in out SIO.File_Type; Offset, Size : out Size_64;
      Count : out Natural; Found : out Boolean)
   is
      N : constant Natural := Natural (Size_64'Min (Parts.Total, 65_577));
      Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, N - 1);
      Tail : Byte_Array renames Store.Data.all;
      Good : Boolean;
      Last : constant Disk_Id := Disk_Id (Parts.Items.Last_Index);
      Boundary : Size_64;
      End_Disk, Start : Disk_Id;
      Members : Size_64;
   begin
      Found := False;
      Read_At (Parts, File, Parts.Total - Size_64 (N), Tail, Good);
      if not Good then
         return;
      end if;
      for P in reverse 0 .. N - 22 loop
         if U32_At (Tail, P) = 16#06054B50# and then P + 22 + Natural (U16_At (Tail, P + 20)) = N then
            Boundary := Parts.Total - Size_64 (N - P);
            End_Disk := Disk_Id (U16_At (Tail, P + 4));
            Start := Disk_Id (U16_At (Tail, P + 6));
            Members := Size_64 (U16_At (Tail, P + 10));
            Size := Size_64 (U32_At (Tail, P + 12));
            Offset := Size_64 (U32_At (Tail, P + 16));
            if P >= 20 and then U32_At (Tail, P - 20) = 16#07064B50# then
               declare
                  Header : Byte_Array (0 .. 55);
                  Total : constant Disk_Id := U32_At (Tail, P - 4);
                  At_64 : Size_64;
               begin
                  Parts.Flat := Total = 1;
                  if Parts.Flat then
                     return;
                  end if;
                  if Total /= Last + 1 then
                     return;
                  end if;
                  At_64 := Absolute (Parts.all, U32_At (Tail, P - 16), U64_At (Tail, P - 12));
                  if Boundary < 76 or else At_64 > Boundary - 76 then
                     return;
                  end if;
                  Read_At (Parts, File, At_64, Header, Good);
                  if not Good or else U32_At (Header, 0) /= 16#06064B50#
                    or else U64_At (Header, 4) /= Boundary - At_64 - 32
                    or else U32_At (Header, 16) /= U32_At (Tail, P - 16)
                  then
                     return;
                  end if;
                  Boundary := At_64;
                  Start := U32_At (Header, 20);
                  Members := U64_At (Header, 32);
                  Size := U64_At (Header, 40);
                  Offset := U64_At (Header, 48);
               end;
            else
               Parts.Flat := End_Disk = 0;
               if Parts.Flat then
                  return;
               end if;
               if End_Disk /= Last then
                  return;
               end if;
            end if;
            Offset := Absolute (Parts.all, Start, Offset);
            if Offset <= Boundary and then Size = Boundary - Offset and then Members <= Size / 46
              and then Members <= Size_64 (Natural'Last)
            then
               Count := Natural (Members);
               Found := True;
            end if;
            return;
         end if;
      end loop;
   end Locate_Set;

   procedure Find_Central_Directory
     (Parts : access Layout; File      : in out SIO.File_Type;
      File_Size : Interfaces.Unsigned_64;
      CD_Offset : out Interfaces.Unsigned_64;
      CD_Size   : out Interfaces.Unsigned_64;
      CD_Count  : out Natural;
      Found     : out Boolean)
   is
      Located : Zlib.ZIP_End_Records.End_Record;
      procedure Read (Offset : Size_64; Into : out Byte_Array; Ok : out Boolean) is
      begin
         Read_At (Parts, File, Offset, Into, Ok);
      end Read;
   begin
      Parts.Prefix := 0;
      if not Parts.Items.Is_Empty then
         Locate_Set (Parts, File, CD_Offset, CD_Size, CD_Count, Found);
         if not Parts.Flat then
            return;
         end if;
      end if;
      Zlib.ZIP_End_Records.Locate (Read'Access, File_Size, Located);
      CD_Offset := Located.CD_Offset;
      CD_Size := Located.CD_Size;
      CD_Count := Located.Count;
      Found := Located.Found and then not Located.Capped
        and then Located.Prefix <= File_Size
        and then CD_Offset <= File_Size - Located.Prefix
        and then CD_Size <= File_Size - Located.Prefix - CD_Offset
        and then Size_64 (CD_Count) <= CD_Size / 46;
      if Found then
         Parts.Prefix := Located.Prefix;
         CD_Offset := CD_Offset + Located.Prefix;
      end if;
   end Find_Central_Directory;

   ---------------------------------------------------------------------------
   --  ZIP64 extra-field resolution for one central-directory record.
   ---------------------------------------------------------------------------

   procedure Resolve_Sizes
     (Parts : Layout; Start : Natural; Central    : Byte_Array;
      Extra_First : Natural;
      Extra_Len  : Natural;
      Comp_32    : Interfaces.Unsigned_32;
      Unc_32     : Interfaces.Unsigned_32;
      Off_32     : Interfaces.Unsigned_32;
      Comp       : out Interfaces.Unsigned_64;
      Unc        : out Interfaces.Unsigned_64;
      Offset     : out Interfaces.Unsigned_64)
   is
      Pos : Natural := Extra_First;
      Id : Disk_Id := Disk_Id (U16_At (Central, Start + 34));
   begin
      Comp := Interfaces.Unsigned_64 (Comp_32);
      Unc := Interfaces.Unsigned_64 (Unc_32);
      Offset := Interfaces.Unsigned_64 (Off_32);

      while Pos + 3 <= Extra_First + Extra_Len - 1 loop
         declare
            Tag       : constant Interfaces.Unsigned_16 := U16_At (Central, Pos);
            Data_Size : constant Natural :=
              Natural (U16_At (Central, Pos + 2));
            Field     : Natural := Pos + 4;
         begin
            exit when Field + Data_Size > Extra_First + Extra_Len;

            if Tag = 16#0001# then
               if Unc_32 = 16#FFFF_FFFF# and then Field + 7 < Field + Data_Size then
                  Unc := U64_At (Central, Field);
                  Field := Field + 8;
               end if;
               if Comp_32 = 16#FFFF_FFFF#
                 and then Field + 8 <= Pos + 4 + Data_Size
               then
                  Comp := U64_At (Central, Field);
                  Field := Field + 8;
               end if;
               if Off_32 = 16#FFFF_FFFF#
                 and then Field + 8 <= Pos + 4 + Data_Size
               then
                  Offset := U64_At (Central, Field);
                  Field := Field + 8;
               end if;
               if Id = 65_535 and then Field + 4 <= Pos + 4 + Data_Size then
                  Id := U32_At (Central, Field);
               end if;
               exit;
            end if;

            Pos := Pos + 4 + Data_Size;
         end;
      end loop;
      Offset := Absolute (Parts, Id, Offset);
   end Resolve_Sizes;

   ---------------------------------------------------------------------------
   --  Stream one member from the archive file to its output file.
   ---------------------------------------------------------------------------

   --  The cancel callback of an extraction no caller can cancel.
   function Never_Cancel return Boolean is (False);

   --  The member's declared size bounds what is written: a chunk that would
   --  take the output past Unc_Size is refused (Invalid_Checksum, as the
   --  in-memory reader reports a size mismatch) before it is written, so a
   --  member that inflates far beyond what it declares cannot fill the
   --  destination volume. Cancel is polled before each chunk of compressed
   --  input is read and after each chunk of output is written; when it
   --  answers True the member stops with Cancelled.
   --
   --  The member is written to a temporary beside Target_Path and renamed
   --  over it only once its size and CRC-32 check out (Zlib.Staged_Output),
   --  so a member that fails or is cancelled leaves no file of its own and
   --  whatever was at Target_Path before is left as it was. A file system
   --  refusal -- the output cannot be created, written, closed or renamed --
   --  is Output_File_Error; a decoder failure is Unexpected_End_Of_Input.
   procedure Extract_Member
     (File        : in out SIO.File_Type;
      File_Size   : Interfaces.Unsigned_64;
      Local_Offset : Interfaces.Unsigned_64;
      Method      : Interfaces.Unsigned_16;
      Comp_Size   : Interfaces.Unsigned_64;
      Unc_Size    : Interfaces.Unsigned_64;
      Expected_CRC : Interfaces.Unsigned_32;
      Target_Path : String;
      Cancel      : not null access function return Boolean;
      Status      : out Status_Code; Payload_Only, Skip_CRC : Boolean := False;
      Parts : access Layout := null; Link : Boolean := False; Relative : String := "")
   is
      Header     : Byte_Array (0 .. 29);
      Header_Ok  : Boolean;
      Data_Start : Interfaces.Unsigned_64;
      Remaining  : Interfaces.Unsigned_64;
      Produced   : Interfaces.Unsigned_64 := 0;
      CRC        : CryptoLib.Checksums.CRC32_State;
      Output     : Zlib.Staged_Output.Staged_File;
      Filter     : Zlib.Filter_Type;
      Inflating  : Boolean := False;
      Input_Buffer : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, Chunk_Size - 1);
      Stream_Input : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (Chunk_Size);
      Stream_Output : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (Chunk_Size);

      --  Whether Count more bytes would take the output past the declared
      --  size. Written so that it cannot overflow.
      function Would_Exceed (Count : Interfaces.Unsigned_64) return Boolean is
        (Produced > Unc_Size or else Count > Unc_Size - Produced);
   begin
      Status := Ok;
      CryptoLib.Checksums.CRC32_Reset (CRC);

      if Payload_Only then
         Data_Start := 0;
      else
         if Local_Offset + 30 > File_Size then
            Status := Unexpected_End_Of_Input;
            return;
         end if;

         Read_At (Parts, File, Local_Offset, Header, Header_Ok);
         if not Header_Ok or else U32_At (Header, 0) /= Local_Signature then
            Status := Unexpected_End_Of_Input;
            return;
         end if;

         --  The local header repeats the name and extra fields with their own
         --  lengths; only the lengths matter here, because the central directory
         --  already supplied the authoritative name and sizes.
         Data_Start := Local_Offset + 30
           + Interfaces.Unsigned_64 (U16_At (Header, 26))
           + Interfaces.Unsigned_64 (U16_At (Header, 28));

      end if;
      if Data_Start + Comp_Size > File_Size then
         Status := Unexpected_End_Of_Input;
         return;
      end if;

      Zlib.Staged_Output.Create (Output, Target_Path, True);

      if Method = Method_Deflate then
         Zlib.Inflate_Init (Filter, Zlib.Raw_Deflate);
         Inflating := True;
      end if;

      Remaining := Comp_Size;

      while Remaining > 0 loop
         if Cancel.all then
            Status := Cancelled;
            exit;
         end if;

         declare
            Want : constant Natural :=
              Natural (Interfaces.Unsigned_64'Min (Remaining, Chunk_Size));
            In_Bytes : Byte_Array renames Input_Buffer.Data (0 .. Want - 1);
            Read_Ok  : Boolean;
         begin
            Read_At (Parts, File, Data_Start + (Comp_Size - Remaining), In_Bytes, Read_Ok);
            if not Read_Ok then
               Status := Unexpected_End_Of_Input;
               exit;
            end if;
            Remaining := Remaining - Interfaces.Unsigned_64 (Want);

            if Method = Method_Stored then
               declare
                  Out_Bytes : Ada.Streams.Stream_Element_Array renames
                    Stream_Input.Data (1 .. Ada.Streams.Stream_Element_Offset (Want));
                  Target    : Ada.Streams.Stream_Element_Offset := 1;
               begin
                  if Would_Exceed (Interfaces.Unsigned_64 (Want)) then
                     Status := Invalid_Checksum;
                     exit;
                  end if;

                  for B of In_Bytes loop
                     CryptoLib.Checksums.CRC32_Update
                       (CRC, Ada.Streams.Stream_Element (B));
                     Out_Bytes (Target) := Ada.Streams.Stream_Element (B);
                     Target := Target + 1;
                  end loop;
                  Zlib.Staged_Output.Write (Output, Out_Bytes);
                  Produced := Produced + Interfaces.Unsigned_64 (Want);
               end;
            else
               declare
                  In_Stream : Ada.Streams.Stream_Element_Array renames
                    Stream_Input.Data (1 .. Ada.Streams.Stream_Element_Offset (Want));
                  Target    : Ada.Streams.Stream_Element_Offset := 1;
                  Consumed  : Ada.Streams.Stream_Element_Offset;
                  In_First  : Ada.Streams.Stream_Element_Offset := 1;
               begin
                  for B of In_Bytes loop
                     In_Stream (Target) := Ada.Streams.Stream_Element (B);
                     Target := Target + 1;
                  end loop;

                  --  Translate consumes as much as is useful per call, so keep
                  --  feeding the same chunk until it is fully absorbed.
                  loop
                     declare
                        Out_Stream : Ada.Streams.Stream_Element_Array renames Stream_Output.Data.all;
                        Out_Last   : Ada.Streams.Stream_Element_Offset;
                     begin
                        Zlib.Translate
                          (Filter   => Filter,
                           In_Data  => In_Stream (In_First .. In_Stream'Last),
                           In_Last  => Consumed,
                           Out_Data => Out_Stream,
                           Out_Last => Out_Last,
                           Flush    => Zlib.No_Flush);

                        if Out_Last >= Out_Stream'First then
                           if Would_Exceed
                             (Interfaces.Unsigned_64 (Out_Last - Out_Stream'First + 1))
                           then
                              Status := Invalid_Checksum;
                              exit;
                           end if;
                           for I in Out_Stream'First .. Out_Last loop
                              CryptoLib.Checksums.CRC32_Update
                                (CRC, Out_Stream (I));
                           end loop;
                           Zlib.Staged_Output.Write
                             (Output, Out_Stream (Out_Stream'First .. Out_Last));
                           Produced := Produced
                             + Interfaces.Unsigned_64 (Out_Last - Out_Stream'First + 1);
                           if Cancel.all then
                              Status := Cancelled;
                              exit;
                           end if;
                        end if;

                        if Zlib.Stream_End (Filter) then
                           if Consumed < In_Stream'Last or else Remaining /= 0 then
                              Status := Invalid_Header;
                           end if;
                           exit;
                        end if;
                        exit when Consumed >= In_Stream'Last;
                        if Consumed < In_First and then Out_Last < Out_Stream'First then
                           Status := Unexpected_End_Of_Input;
                           exit;
                        end if;
                        In_First := Consumed + 1;
                     end;
                  end loop;
               end;
            end if;
         end;
         exit when Status /= Ok;
      end loop;

      --  A matching size and CRC do not establish that the final block ended.
      --  Finish rejects a missing end marker before the staged file is committed.
      if Status = Ok and then Inflating then
         while not Zlib.Stream_End (Filter) loop
            declare
               Out_Stream : Ada.Streams.Stream_Element_Array renames Stream_Output.Data.all;
               Out_Last   : Ada.Streams.Stream_Element_Offset;
            begin
               Zlib.Flush (Filter, Out_Stream, Out_Last, Zlib.Finish);
               if Out_Last < Out_Stream'First then
                  if not Zlib.Stream_End (Filter) then
                     Status := Unexpected_End_Of_Input;
                  end if;
                  exit;
               end if;
               if Would_Exceed
                 (Interfaces.Unsigned_64 (Out_Last - Out_Stream'First + 1))
               then
                  Status := Invalid_Checksum;
                  exit;
               end if;
               for I in Out_Stream'First .. Out_Last loop
                  CryptoLib.Checksums.CRC32_Update (CRC, Out_Stream (I));
               end loop;
               Zlib.Staged_Output.Write (Output, Out_Stream (Out_Stream'First .. Out_Last));
               Produced := Produced
                 + Interfaces.Unsigned_64 (Out_Last - Out_Stream'First + 1);
               if Cancel.all then
                  Status := Cancelled;
                  exit;
               end if;
            end;
         end loop;
      end if;

      if Inflating then
         Zlib.Close (Filter, Ignore_Error => True);
         Inflating := False;
      end if;

      if Status = Ok then
         if Produced /= Unc_Size then
            Status := Unexpected_End_Of_Input;
         elsif not Skip_CRC and then CryptoLib.Checksums.CRC32_Value (CRC) /= Expected_CRC then
            Status := Invalid_Checksum;
         end if;
      end if;

      --  What is on disk at Target_Path is either the whole member or what
      --  was there before: a member that failed or was cancelled only ever
      --  wrote its temporary, which goes.
      if Status = Ok then
         Archive_Metadata.Publish
           (Output, Target_Path, Relative, Link, Unc_Size, Status);
      else
         Zlib.Staged_Output.Discard (Output);
      end if;

   exception
      when Zlib.Staged_Output.Output_Failed =>
         if Inflating then
            Zlib.Close (Filter, Ignore_Error => True);
         end if;
         Zlib.Staged_Output.Discard (Output);
         Status := Output_File_Error;

      when Storage_Error =>
         if Inflating then
            Zlib.Close (Filter, Ignore_Error => True);
         end if;
         Zlib.Staged_Output.Discard (Output);
         Status := Insufficient_Memory;

      when others =>
         if Inflating then
            Zlib.Close (Filter, Ignore_Error => True);
         end if;
         Zlib.Staged_Output.Discard (Output);
         --  Streaming inflate signals invalid or truncated data by exception
         --  (every output failure is Output_Failed, above); this is a
         --  status-returning API, so map it rather than propagate.
         Status := Unexpected_End_Of_Input;
   end Extract_Member;

   procedure Extract_Foreign_Member
     (File         : in out SIO.File_Type;
      File_Size    : Interfaces.Unsigned_64;
      Local_Offset : Interfaces.Unsigned_64;
      Method       : Interfaces.Unsigned_16;
      Comp_Size    : Interfaces.Unsigned_64;
      Unc_Size     : Interfaces.Unsigned_64;
      Expected_CRC : Interfaces.Unsigned_32;
      Central_AES  : Zip_AES.AES_Params;
      Flags        : Interfaces.Unsigned_16;
      Password     : String;
      Target_Path  : String;
      Cancel : not null access function return Boolean;
      Status       : out Status_Code; Parts : access Layout;
      Link : Boolean; Relative : String := "")
   is
      Header     : Byte_Array (0 .. 29);
      Header_Ok  : Boolean;
      Data_Start : Interfaces.Unsigned_64;
      use type Zip_AES.AES_Params;
      subtype U64 is Interfaces.Unsigned_64;
      Temp : Staged_Output.Staged_File;
      Bad_Read, Stopped : exception;
      Position : U64;
      procedure Read_Wire (Data : out Byte_Array) is
         Good : Boolean;
      begin
         if Cancel.all then
            raise Stopped;
         end if;
         Read_At (Parts, File, Position, Data, Good);
         if not Good then
            raise Bad_Read;
         end if;
         Position := Position + U64 (Data'Length);
      end Read_Wire;

      procedure Save (Data : Byte_Array) is
      begin
         Staged_Output.Write (Temp, Data);
      end Save;

      procedure Decode (Source : in out SIO.File_Type; Start, Size_In : U64;
                        Actual : Interfaces.Unsigned_16; Skip_CRC : Boolean) is
      begin
         if Actual in 0 | 8 then
            Extract_Member (Source, Size_In, 0, Actual, Size_In, Unc_Size, Expected_CRC,
                            Target_Path, Cancel, Status, True, Skip_CRC, Link => Link, Relative => Relative);
            return;
         elsif Actual not in 1 .. 6 | 9 | 12 | 14 | 20 | 93 | 95 | 98 then
            Status := Unsupported_Method;
            return;
         end if;
         declare
            Output : Staged_Output.Staged_File;
            CRC : CryptoLib.Checksums.CRC32_State;
            Left : Interfaces.Unsigned_64 := Size_In;
            Produced : Interfaces.Unsigned_64 := 0;
            Delivered : Interfaces.Unsigned_64;
            Failure : Status_Code := Ok;
            Abort_Member : exception;
            Prefix : Byte_Array (1 .. 13);
            Pending : Boolean := False;
            procedure Read (Data : out Byte_Array; Count : out Natural) is
               Good : Boolean;
            begin
               if Cancel.all then
                  Failure := Cancelled;
                  raise Abort_Member;
               end if;
               if Pending then
                  Count := Prefix'Length;
                  Data (Data'First .. Data'First + Count - 1) := Prefix;
                  Pending := False;
                  return;
               end if;
               Count := Natural (Interfaces.Unsigned_64'Min (Left, Interfaces.Unsigned_64 (Data'Length)));
               if Count > 0 then
                  Read_At ((if (Flags and 1) = 0 then Parts else null), Source,
                           Start + (Size_In - Left), Data (Data'First .. Data'First + Count - 1), Good);
                  if not Good then
                     Failure := Unexpected_End_Of_Input;
                     raise Abort_Member;
                  end if;
                  Left := Left - Interfaces.Unsigned_64 (Count);
               end if;
            end Read;
            procedure Write (Data : Byte_Array) is
            begin
               if Cancel.all then
                  Failure := Cancelled;
                  raise Abort_Member;
               elsif Interfaces.Unsigned_64 (Data'Length) > Unc_Size - Produced then
                  Failure := Invalid_Checksum;
                  raise Abort_Member;
               end if;
               for B of Data loop
                  CryptoLib.Checksums.CRC32_Update (CRC, Ada.Streams.Stream_Element (B));
               end loop;
               Produced := Produced + Interfaces.Unsigned_64 (Data'Length);
               Staged_Output.Write (Output, Data);
            exception
               when Staged_Output.Output_Failed =>
                  Failure := Output_File_Error;
                  raise;
            end Write;
            procedure Consume (Data : Byte_Array; Continue : in out Boolean) is
            begin
               Write (Data);
               Continue := True;
            end Consume;
         begin
            CryptoLib.Checksums.CRC32_Reset (CRC);
            Staged_Output.Create (Output, Target_Path, True);
            if Actual in 1 .. 6 then
               ZIP_Legacy.Decode (Read'Access, Write'Access, Actual, Flags, Unc_Size, Status);
            elsif Actual = 95 then
               XZ_Wide_Stream (Read'Access, Consume'Access, Unc_Size, Delivered, Status, Unc_Size);
            elsif Actual = 9 then
               Deflate64.Decode (Read'Access, Write'Access, Unc_Size, Status);
            elsif Actual = 98 then
               PPMd8.Stream (Read'Access, Write'Access, False, Unc_Size, Status);
            elsif Actual in 20 | 93 then
               Zstd_Decompress_Stream (Read'Access, Consume'Access, Max_Output_Bytes => Unc_Size);
            elsif Actual = 12 then
               BZip2_Decoder.Decode_Wide_Stream (Read'Access, Consume'Access, Unc_Size, Delivered, Status);
            else
               declare
                  Props : Byte_Array (1 .. 9);
                  N : Natural;
                  Size : Interfaces.Unsigned_64 :=
                    (if (Flags and 2) /= 0 then Interfaces.Unsigned_64'Last else Unc_Size);
               begin
                  Read (Props, N);
                  if N /= 9 or else Props (3 .. 4) /= [5, 0] then
                     Status := Invalid_Header;
                     return;
                  end if;
                  Prefix (1 .. 5) := Props (5 .. 9);
                  for I in 6 .. 13 loop
                     Prefix (I) := Byte (Size and 255);
                     Size := Interfaces.Shift_Right (Size, 8);
                  end loop;
                  Pending := True;
                  LZMA_Decoder.Decode_Wide_Stream (Read'Access, Consume'Access, Unc_Size, Delivered, Status);
               end;
            end if;
            if Failure /= Ok then
               Status := Failure;
            elsif Status = Ok then
               if Left /= 0 or else Produced /= Unc_Size
                 or else (not Skip_CRC and then CryptoLib.Checksums.CRC32_Value (CRC) /= Expected_CRC)
               then
                  Status := Invalid_Checksum;
               else
                  Archive_Metadata.Publish
                    (Output, Target_Path, Relative, Link, Unc_Size, Status);
               end if;
            end if;
            return;
         exception
            when Abort_Member =>
               Status := Failure;
               return;
            when Zlib_Error =>
               Status := Invalid_Block_Type;
               return;
         end;
      end Decode;

      procedure Decode_Temp (Source : in out SIO.File_Type) is
      begin
         Decode (Source, 0, U64 (SIO.Size (Source)), (if Method = 99 then Central_AES.Actual_Method else Method),
                 Method = 99 and then Central_AES.Version = 2 and then Expected_CRC = 0);
      end Decode_Temp;
   begin
      Status := Ok;

      if Local_Offset > File_Size or else File_Size - Local_Offset < 30 then
         Status := Unexpected_End_Of_Input;
         return;
      end if;

      Read_At (Parts, File, Local_Offset, Header, Header_Ok);
      if not Header_Ok or else U32_At (Header, 0) /= Local_Signature then
         Status := Unexpected_End_Of_Input;
         return;
      end if;

      Data_Start := Local_Offset + 30
        + Interfaces.Unsigned_64 (U16_At (Header, 26))
        + Interfaces.Unsigned_64 (U16_At (Header, 28));

      if U16_At (Header, 8) /= Method or else U16_At (Header, 6) /= Flags then
         Status := Invalid_Header;
         return;
      end if;
      if Data_Start > File_Size or else Comp_Size > File_Size - Data_Start then
         Status := Unexpected_End_Of_Input;
         return;
      end if;

      if (Flags and 1) = 0 then
         Decode (File, Data_Start, Comp_Size, Method, False);
         return;
      elsif Password = "" then
         Status := Password_Required;
         return;
      elsif (Flags and 64) /= 0 then
         Status := Unsupported_Method;
         return;
      end if;

      Position := Data_Start;
      Staged_Output.Scratch (Temp);
      if Method = 99 then
         declare
            N : constant Natural := Natural (U16_At (Header, 28));
            Extra : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, N);
            Good : Boolean;
         begin
            Read_At (Parts, File, Data_Start - U64 (N), Extra.Data.all, Good);
            if not Good or else not Central_AES.Valid
              or else Zip_AES.Parse_Extra (Extra.Data.all, 1, N) /= Central_AES
            then
               Status := Invalid_Header;
               return;
            end if;
            Zip_AES.Decrypt_Stream (Password, Central_AES.Strength, Comp_Size, Read_Wire'Access, Save'Access, Status);
            if Status /= Ok then
               return;
            end if;
         end;
      else
         declare
            Crypto : Zip_AES.ZIP_Crypto_State := Zip_AES.ZIP_Initialized_Crypto (Password);
            Prefix : Byte_Array (1 .. 12);
            Buffer : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Chunk_Size);
            Left : U64;
         begin
            if Comp_Size < 12 then
               Status := Unexpected_End_Of_Input;
               return;
            end if;
            Read_Wire (Prefix);
            Zip_AES.ZIP_Decrypt_In_Place (Crypto, Prefix);
            if Prefix (12) /= Byte (Expected_CRC / 2 ** 24)
              and then ((Flags and 8) = 0 or else Prefix (12) /= Header (11))
            then
               Status := Invalid_Password;
               return;
            end if;
            Left := Comp_Size - 12;
            while Left > 0 loop
               declare
                  Data : Byte_Array renames Buffer.Data (1 .. Natural (U64'Min (Left, Chunk_Size)));
               begin
                  Read_Wire (Data);
                  Zip_AES.ZIP_Decrypt_In_Place (Crypto, Data);
                  Save (Data);
                  Left := Left - U64 (Data'Length);
               end;
            end loop;
         end;
      end if;
      Staged_Output.With_Input (Temp, Decode_Temp'Access);
   exception
      when Bad_Read => Status := Unexpected_End_Of_Input;
      when Stopped => Status := Cancelled;
      when Staged_Output.Output_Failed | SIO.Use_Error | SIO.Device_Error | SIO.Name_Error =>
         Status := Output_File_Error;
      when Storage_Error => Status := Insufficient_Memory;
      when others => Status := Unsupported_Method;
   end Extract_Foreign_Member;

   ---------------------------------------------------------------------------
   --  Whole-archive extraction.
   ---------------------------------------------------------------------------

   procedure Split
     (Archive_Path, Output_Path : String; Volume_Size : Positive; Status : out Status_Code) is separate;

   procedure Extract_To_Directory
     (Archive_Path    : String;
      Destination_Dir : String;
      Safe_Entry_Name : not null access function
        (Entry_Name : String) return Boolean;
      Password        : String;
      Cancel          : not null access function return Boolean;
      Limits          : Archive_Limits := (others => <>);
      Handled         : out Boolean;
      Status          : out Status_Code;
      Paths : Text_Array := [])
   is
      Map       : aliased Layout;
      Parts     : constant access Layout := Map'Access;
      File      : SIO.File_Type;
      Opened    : Boolean := False;
      File_Size : Interfaces.Unsigned_64;
      CD_Offset : Interfaces.Unsigned_64;
      CD_Size   : Interfaces.Unsigned_64;
      CD_Count  : Natural;
      Found     : Boolean;
   begin
      Handled := False;
      Status := Unsupported_Method;

      if not Zlib.Native_Files.Exists (Archive_Path) then
         Handled := True;
         Status := Input_File_Error;
         return;
      end if;

      Open (Map, File, Archive_Path, Paths);
      Opened := True;
      File_Size := Map.Total;

      if File_Size > Limits.Max_Input_Bytes or else Limits.Max_Memory_Bytes < 262_144 then
         SIO.Close (File);
         Handled := True;
         Status := Insufficient_Memory;
         return;
      end if;
      Find_Central_Directory
        (Parts, File, File_Size, CD_Offset, CD_Size, CD_Count, Found);
      if Found and then (CD_Count > Limits.Max_Entries
                         or else Size_64'Min (CD_Size, Max_Record) > (Limits.Max_Memory_Bytes - 262_144) / 2)
      then
         SIO.Close (File);
         Handled := True;
         Status := Insufficient_Memory;
         return;
      elsif not Found then
         SIO.Close (File);
         return;                      --  not a ZIP this reader recognizes
      end if;

      declare
         Central_Store : constant Heap_Bytes.Holder := Directory_Window (CD_Size);
         Central : Byte_Array renames Central_Store.Data.all;

         --  Validate every path before creating the first output. Reuse the
         --  central directory so no second copy of the catalogue is needed.
         procedure Scan (Extract : Boolean) is
            Remaining : Interfaces.Unsigned_64 := Limits.Max_Output_Bytes;
            Metadata : Interfaces.Unsigned_64 := Limits.Max_Metadata_Bytes;
            Pending : Archive_Metadata.Directories.Map;
            Reserved : Size_64 := 0;
            Seen : Archive_Paths.Registry;
            Path_Room : Size_64 := Limits.Max_Memory_Bytes - 262_144 - Size_64 (Central'Length);
            State : Window;
            Pos : Natural;
            --  Set when a record does not fit the directory the end record
            --  declares: the directory is damaged, and stopping there quietly
            --  would extract a prefix of the archive and call it complete.
            Broken  : Boolean := False;
         begin
            for I in 1 .. CD_Count loop
               if not Next_Record (Parts, File, CD_Offset, CD_Size, State, Central, Pos)
               then
                  Broken := True;
                  exit;
               end if;
               declare
                  Flags     : constant Interfaces.Unsigned_16 := U16_At (Central, Pos + 8);
                  Method    : constant Interfaces.Unsigned_16 := U16_At (Central, Pos + 10);
                  CRC       : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 16);
                  Comp_32   : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 20);
                  Unc_32    : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 24);
                  Name_Len  : constant Natural := Natural (U16_At (Central, Pos + 28));
                  Extra_Len : constant Natural := Natural (U16_At (Central, Pos + 30));
                  Cmt_Len   : constant Natural := Natural (U16_At (Central, Pos + 32));
                  Off_32    : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 42);
                  Name_First : constant Natural := Pos + 46;
                  Comp, Unc, Local_Offset : Interfaces.Unsigned_64;
                  Name       : US.Unbounded_String;
                  Fields     : US.Unbounded_String;
               begin
                  if Name_First + Name_Len + Extra_Len + Cmt_Len - 1 > Central'Last then
                     Broken := True;
                     exit;
                  end if;

                  if Extract and then Cancel.all then
                     Status := Cancelled;
                     exit;
                  end if;

                  Fields := Archive_Metadata.ZIP (Central, Pos);
                  if Size_64 (Name_Len + US.Length (Fields)) > Metadata then
                     Status := Insufficient_Memory;
                     return;
                  end if;
                  Metadata := Metadata - Size_64 (Name_Len + US.Length (Fields));
                  for I in Name_First .. Name_First + Name_Len - 1 loop
                     US.Append (Name, Character'Val (Natural (Central (I))));
                  end loop;

                  Resolve_Sizes
                    (Map, Name_First - 46, Central, Name_First + Name_Len, Extra_Len,
                     Comp_32, Unc_32, Off_32, Comp, Unc, Local_Offset);

                  --  The directory window stays live while a single decoder
                  --  and its staging buffers own the remaining reservation.
                  if Limits.Max_Memory_Bytes /= Interfaces.Unsigned_64'Last then
                     declare
                        subtype U64 is Interfaces.Unsigned_64;
                        Room : constant U64 := Limits.Max_Memory_Bytes - 262_144 - Size_64 (Central'Length);
                        MiB : constant := 1_048_576;
                        Scratch : U64;
                        Actual : constant Interfaces.Unsigned_16 :=
                          (if Method = 99 then Zip_AES.Parse_Extra
                             (Central, Name_First + Name_Len, Extra_Len).Actual_Method else Method);
                     begin
                        if Actual = 98 and then (Flags and 1) = 0 then
                           declare
                              Header : Byte_Array (0 .. 29);
                              Props : Byte_Array (0 .. 1);
                              Good : Boolean;
                           begin
                              if Local_Offset > File_Size or else File_Size - Local_Offset < 30 or else Comp < 2 then
                                 Status := Invalid_Header;
                                 return;
                              end if;
                              Read_At (Parts, File, Local_Offset, Header, Good);
                              if Good then
                                 Read_At (Parts, File, Local_Offset + 30 + U64 (U16_At (Header, 26))
                                          + U64 (U16_At (Header, 28)), Props, Good);
                              end if;
                              if not Good then
                                 Status := Unexpected_End_Of_Input;
                                 return;
                              end if;
                              Scratch := (U64 (U16_At (Props, 0) / 16 mod 256) + 2) * MiB;
                           end;
                        else
                           Scratch := (case Actual is
                                          when 98 => 258 * MiB,
                                          when 12 => 5 * MiB,
                                          when 14 | 95 => MiB + 2 * U64'Min (Unc, U64 (Natural'Last)),
                                          when 20 | 93 => 35 * MiB,
                                          when others => 2 * MiB);
                        end if;
                        if Reserved > Room or else Scratch > Room - Reserved then
                           Status := Insufficient_Memory;
                           return;
                        end if;
                     end;
                  end if;
                  if (Flags and 1) /= 0 and then Comp > Limits.Max_Temporary_Bytes then
                     Status := Insufficient_Memory;
                     return;
                  end if;
                  if Unc > Limits.Max_Entry_Bytes or else Unc > Remaining then
                     Status := Insufficient_Memory;
                     return;
                  end if;
                  Remaining := Remaining - Unc;
                  declare
                     Full : constant String := US.To_String (Name);
                     --  The path it goes to; the member is read by its name.
                     Path : constant String := Zlib.Entry_Path_Name (Full);
                     Rel : String renames Path
                       (Path'First .. Path'Last - Boolean'Pos (Path'Length > 0 and then Path (Path'Last) = '/'));
                     Is_Directory : constant Boolean :=
                       Path'Length > 0 and then Path (Path'Last) = '/';
                  begin
                     if Is_Directory and then US.Length (Fields) > 0 then
                        Reserved := Reserved + 512 + 2 * Size_64 (Name_Len + US.Length (Fields));
                        if Reserved > Limits.Max_Memory_Bytes - 262_144 - Size_64 (Central'Length) then
                           Status := Insufficient_Memory;
                           return;
                        end if;
                     end if;
                     if not Extract then
                        --  This index is released before the decoding pass.
                        if 512 + 2 * Size_64 (Name_Len) > Path_Room then
                           Status := Insufficient_Memory;
                           return;
                        end if;
                        Path_Room := Path_Room - 512 - 2 * Size_64 (Name_Len);
                     end if;
                     if Rel'Length = 0 or else not Safe_Entry_Name (Rel)
                       or else (Is_Directory and then Unc /= 0)
                       or else (not Extract and then not Archive_Paths.Register (Seen, Path, Is_Directory))
                       or else not Archive_Metadata.Safe_Path (Destination_Dir, Rel)
                       or else (Is_Directory and then Archive_Metadata.Is_Link (Fields))
                     then
                        Status := Unsupported_Method;
                        exit;
                     end if;

                     if Extract then
                        declare
                           Target    : constant String := Archive_Directory_Extraction.Joined (Destination_Dir, Rel);
                           Folder_Ok : Boolean := True;
                        begin
                           --  A folder that cannot be made is an output failure.
                           begin
                              Zlib.Native_Files.Create_Extraction_Path
                                (if Is_Directory then Target
                                 else Zlib.Native_Files.Containing_Directory (Target));
                           exception
                              when Storage_Error =>
                                 raise;
                              when others =>
                                 Folder_Ok := False;
                           end;

                           if not Folder_Ok then
                              Status := Output_File_Error;
                              exit;
                           elsif Is_Directory then
                              if US.Length (Fields) > 0 then
                                 Pending.Include (Rel, Fields);
                              end if;
                           else
                              if (Flags and 1) = 0
                                and then (Method = Method_Stored
                                          or else Method = Method_Deflate)
                              then
                                 Extract_Member
                                   (Parts => Parts, File => File,
                                    File_Size    => File_Size,
                                    Local_Offset => Local_Offset,
                                    Method       => Method,
                                    Comp_Size    => Comp,
                                    Unc_Size     => Unc,
                                    Expected_CRC => CRC,
                                    Target_Path  => Target,
                                    Link => Archive_Metadata.Is_Link (Fields), Relative => Rel,
                                    Cancel       => Cancel,
                                    Status       => Status);
                              else
                                 Extract_Foreign_Member
                                   (Parts => Parts, File => File,
                                    File_Size    => File_Size,
                                    Local_Offset => Local_Offset,
                                    Method       => Method,
                                    Comp_Size    => Comp,
                                    Unc_Size     => Unc,
                                    Expected_CRC => CRC,
                                    Central_AES  => Zip_AES.Parse_Extra
                                      (Central, Name_First + Name_Len, Extra_Len),
                                    Flags        => Flags,
                                    Password     => Password,
                                    Target_Path  => Target,
                                    Link => Archive_Metadata.Is_Link (Fields), Relative => Rel,
                                    Cancel => Cancel,
                                    Status       => Status);
                              end if;
                              exit when Status /= Ok;
                              Archive_Metadata.Apply (Target, Fields);
                           end if;
                        end;
                     end if;
                  end;

               end;
            end loop;

            if Broken or else (Status = Ok and then
              not Complete_Directory (Parts, File, CD_Offset, CD_Size, State.Next))
            then
               Status := Invalid_Header;
            elsif Extract and then Status = Ok then
               Archive_Metadata.Finish (Destination_Dir, Pending);
            end if;
         end Scan;
      begin
         Handled := True;
         Status := Ok;
         Scan (Extract => False);
         if Status = Ok then
            Scan (Extract => True);
         end if;
      end;

      SIO.Close (File);
      Opened := False;

   exception
      when Storage_Error =>
         if Opened and then SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := True;
         Status := Insufficient_Memory;

      when others =>
         if Opened and then SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := True;
         Status := Unsupported_Method;
   end Extract_To_Directory;

   procedure Extract_Entry_To_File
     (Archive_Path : String;
      Entry_Name   : String;
      Output_Path  : String;
      Password     : String;
      Handled      : out Boolean;
      Status       : out Status_Code;
      Paths : Text_Array := [])
   is
      Map       : aliased Layout;
      Parts     : constant access Layout := Map'Access;
      File      : SIO.File_Type;
      File_Size : Interfaces.Unsigned_64;
      CD_Offset : Interfaces.Unsigned_64;
      CD_Size   : Interfaces.Unsigned_64;
      CD_Count  : Natural;
      Found     : Boolean;
   begin
      Handled := False;
      Status := Unsupported_Method;

      if Entry_Name'Length = 0 then
         Handled := True;
         Status := Unsupported_Method;
         return;
      end if;

      if not Zlib.Native_Files.Exists (Archive_Path) then
         Handled := True;
         Status := Input_File_Error;
         return;
      end if;

      Open (Map, File, Archive_Path, Paths);
      File_Size := Map.Total;
      Find_Central_Directory
        (Parts, File, File_Size, CD_Offset, CD_Size, CD_Count, Found);
      if not Found then
         SIO.Close (File);
         return;
      end if;

      declare
         Central_Store : constant Heap_Bytes.Holder := Directory_Window (CD_Size);
         Central : Byte_Array renames Central_Store.Data.all;
         State : Window;
         Pos : Natural;
         Matched : Boolean := False;
         Broken  : Boolean := False;
      begin
         for I in 1 .. CD_Count loop
            if not Next_Record (Parts, File, CD_Offset, CD_Size, State, Central, Pos)
            then
               Broken := True;
               exit;
            end if;
            declare
               Flags     : constant Interfaces.Unsigned_16 := U16_At (Central, Pos + 8);
               Method    : constant Interfaces.Unsigned_16 := U16_At (Central, Pos + 10);
               CRC       : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 16);
               Comp_32   : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 20);
               Unc_32    : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 24);
               Name_Len  : constant Natural := Natural (U16_At (Central, Pos + 28));
               Extra_Len : constant Natural := Natural (U16_At (Central, Pos + 30));
               Cmt_Len   : constant Natural := Natural (U16_At (Central, Pos + 32));
               Off_32    : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 42);
               Name_First : constant Natural := Pos + 46;
               Comp, Unc, Local_Offset : Interfaces.Unsigned_64;
               Name       : US.Unbounded_String;
            begin
               if Name_First + Name_Len + Extra_Len + Cmt_Len - 1 > Central'Last then
                  Broken := True;
                  exit;
               end if;

               for K in Name_First .. Name_First + Name_Len - 1 loop
                  US.Append (Name, Character'Val (Natural (Central (K))));
               end loop;

               if US.To_String (Name) = Entry_Name then
                  Matched := True;

                  Resolve_Sizes
                    (Map, Name_First - 46, Central, Name_First + Name_Len, Extra_Len,
                     Comp_32, Unc_32, Off_32, Comp, Unc, Local_Offset);

                  Handled := True;
                  if (Flags and 1) = 0
                    and then (Method = Method_Stored
                              or else Method = Method_Deflate)
                  then
                     Extract_Member
                       (Parts => Parts, File => File,
                        File_Size    => File_Size,
                        Local_Offset => Local_Offset,
                        Method       => Method,
                        Comp_Size    => Comp,
                        Unc_Size     => Unc,
                        Expected_CRC => CRC,
                        Target_Path  => Output_Path,
                        Link => Archive_Metadata.Is_Link (Archive_Metadata.ZIP (Central, Pos)),
                        Cancel       => Never_Cancel'Access,
                        Status       => Status);
                  else
                     Extract_Foreign_Member
                       (Parts => Parts, File => File,
                        File_Size    => File_Size,
                        Local_Offset => Local_Offset,
                        Method       => Method,
                        Comp_Size    => Comp,
                        Unc_Size     => Unc,
                        Expected_CRC => CRC,
                        Central_AES  => Zip_AES.Parse_Extra
                          (Central, Name_First + Name_Len, Extra_Len),
                        Flags        => Flags,
                        Password     => Password,
                        Target_Path  => Output_Path,
                        Link => Archive_Metadata.Is_Link (Archive_Metadata.ZIP (Central, Pos)),
                        Cancel => Never_Cancel'Access,
                        Status       => Status);
                  end if;
                  if Status = Ok then
                     Archive_Metadata.Apply (Output_Path, Archive_Metadata.ZIP (Central, Pos));
                  end if;
                  exit;
               end if;

            end;
         end loop;

         SIO.Close (File);

         --  A directory that breaks off before the member is found is damaged,
         --  which is not the same answer as a member it does not hold.
         if Broken then
            Handled := True;
            Status := Invalid_Header;

         --  A ZIP this reader understood, whose directory simply has no such
         --  member, is a definite answer rather than a reason to re-read the
         --  archive whole.
         elsif not Matched then
            Handled := True;
            Status := Unsupported_Method;
         end if;
      end;

   exception
      when Storage_Error =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := True;
         Status := Insufficient_Memory;
      when others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := True;
         Status := Unsupported_Method;
   end Extract_Entry_To_File;

   function List_Entries
     (Archive_Path : String;
      Handled      : out Boolean;
      Status       : out Status_Code;
      Paths : Text_Array := []) return Archive_Entry_Array
   is
      None      : constant Archive_Entry_Array (1 .. 0) :=
        [others => (others => <>)];
      Map       : aliased Layout;
      Parts     : constant access Layout := Map'Access;
      File      : SIO.File_Type;
      File_Size : Interfaces.Unsigned_64;
      CD_Offset : Interfaces.Unsigned_64;
      CD_Size   : Interfaces.Unsigned_64;
      CD_Count  : Natural;
      Found     : Boolean;
   begin
      Handled := False;
      Status := Unsupported_Method;

      if not Zlib.Native_Files.Exists (Archive_Path) then
         Handled := True;
         Status := Input_File_Error;
         return None;
      end if;

      Open (Map, File, Archive_Path, Paths);
      File_Size := Map.Total;
      Find_Central_Directory
        (Parts, File, File_Size, CD_Offset, CD_Size, CD_Count, Found);
      if not Found then
         SIO.Close (File);
         return None;
      end if;

      declare
         Central_Store : constant Heap_Bytes.Holder := Directory_Window (CD_Size);
         Central : Byte_Array renames Central_Store.Data.all;
         State : Window;
         Pos : Natural;
         Found_N : Natural := 0;
         Broken  : Boolean := False;
         subtype Entries is Archive_Entry_Array (1 .. CD_Count);
         package Entry_Storage is new Heap_Objects (Entries);
         Store : Entry_Storage.Holder;
         Result : Entries renames Store.Data.all;
      begin
         for I in 1 .. CD_Count loop
            if not Next_Record (Parts, File, CD_Offset, CD_Size, State, Central, Pos)
            then
               Broken := True;
               exit;
            end if;
            declare
               Method    : constant Interfaces.Unsigned_16 := U16_At (Central, Pos + 10);
               CRC       : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 16);
               Comp_32   : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 20);
               Unc_32    : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 24);
               Name_Len  : constant Natural := Natural (U16_At (Central, Pos + 28));
               Extra_Len : constant Natural := Natural (U16_At (Central, Pos + 30));
               Cmt_Len   : constant Natural := Natural (U16_At (Central, Pos + 32));
               Off_32    : constant Interfaces.Unsigned_32 := U32_At (Central, Pos + 42);
               Name_First : constant Natural := Pos + 46;
               Comp, Unc, Local_Offset : Interfaces.Unsigned_64;
               Name       : US.Unbounded_String;
            begin
               if Name_First + Name_Len + Extra_Len + Cmt_Len - 1 > Central'Last then
                  Broken := True;
                  exit;
               end if;

               for K in Name_First .. Name_First + Name_Len - 1 loop
                  US.Append (Name, Character'Val (Natural (Central (K))));
               end loop;

               Resolve_Sizes
                 (Map, Name_First - 46, Central, Name_First + Name_Len, Extra_Len,
                  Comp_32, Unc_32, Off_32, Comp, Unc, Local_Offset);

               Found_N := Found_N + 1;
               Result (Found_N) :=
                 (Name              => Name,
                  Is_Directory      =>
                    Name_Len > 0
                    and then Central (Name_First + Name_Len - 1) =
                      Byte (Character'Pos ('/')),
                  Compression       => Method,
                  Uncompressed_Size => Unc,
                  Compressed_Size   => Comp,
                  CRC_32            => CRC,
                  Metadata          => Archive_Metadata.ZIP (Central, Pos));

            end;
         end loop;

         Broken := Broken or else not Complete_Directory (Parts, File, CD_Offset, CD_Size, State.Next);
         SIO.Close (File);
         Handled := True;
         if Broken then
            --  A damaged directory is reported, not listed in part.
            Status := Invalid_Header;
            return None;
         end if;
         Status := Ok;
         return Result (1 .. Found_N);
      end;

   exception
      when Storage_Error =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := True;
         Status := Insufficient_Memory;
         return None;
      when others =>
         if SIO.Is_Open (File) then
            SIO.Close (File);
         end if;
         Handled := True;
         Status := Unsupported_Method;
         return None;
   end List_Entries;

end Zlib.ZIP_Streaming_Extraction;
