separate (Zlib)
procedure Write_Folders
  (Input_Paths : Text_Array; Output_Path : String; Entry_Names : Text_Array;
   Method : Seven_Zip_Coder_Method; Mode : Compression_Mode; Solid : Boolean;
   Workers : Compression_Workers; Limits : Archive_Limits; Status : out Status_Code;
   Cancel : access function return Boolean := null; Preserve_POSIX : Boolean := False)
is
   package C renames Seven_Zip_Container;
   subtype U64 is Interfaces.Unsigned_64;
   N : constant Natural := Input_Paths'Length;
   type Index_Array is array (1 .. N) of Natural;
   type Catalogue is record
      Packed, Plain : C.U64_Array (1 .. N) := [others => 0];
      Packed_CRC, Plain_CRC : C.U32_Array (1 .. N) := [others => 0];
      Props : Byte_Array (1 .. N) := [others => 93];
      Metadata : Seven_Zip_Properties.Entry_Metadata_Array (1 .. N);
      Dirs : C.Boolean_Array (1 .. N);
      Sources : Index_Array;
   end record;
   package Storage is new Heap_Objects (Catalogue);
   Owner : Storage.Holder;
   T : Catalogue renames Owner.Data.all;
   Streams : Natural := 0;
   Spool, Archive : Staged_Output.Staged_File;
   Total : U64 := 0;
   protected Budget is
      procedure Charge (Amount : U64; Input : Boolean; Temporary : Boolean := False);
      procedure Check_Replay (Amount : U64);
   private
      In_Left : U64 := Limits.Max_Input_Bytes;
      Out_Left : U64 := Limits.Max_Output_Bytes;
      Space : U64 := Limits.Max_Temporary_Bytes;
   end Budget;
   protected body Budget is
      --  Replay duplicates the current worker file until its last byte
      --  reaches the aggregate spool. No worker runs during replay.
      procedure Check_Replay (Amount : U64) is
      begin
         if Amount > Space then
            raise Storage_Error;
         end if;
      end Check_Replay;
      procedure Charge (Amount : U64; Input : Boolean; Temporary : Boolean := False) is
      begin
         if Input then
            if Amount > In_Left then
               raise Storage_Error;
            end if;
            In_Left := In_Left - Amount;
         else
            if Amount > Out_Left then
               raise Storage_Error;
            end if;
            if Temporary then
               if Amount > Space then
                  raise Storage_Error;
               end if;
               Space := Space - Amount;
            end if;
            Out_Left := Out_Left - Amount;
         end if;
      end Charge;
   end Budget;
   function Path (I : Positive) return String is (US.To_String (Input_Paths (Input_Paths'First + I - 1)));

   procedure Pack (K : Positive; Target : in out Staged_Output.Staged_File; Result : out Status_Code) is
      First : Positive := K;
      Last : constant Positive := (if Solid then Streams else K);
      Source : Archive_Input;
      CRC, Packed_CRC : CryptoLib.Checksums.CRC32_State;
      procedure Read (B : out Byte_Array; Count : out Natural) is
      begin
         Count := 0;
         while First <= Last loop
            if not Source.Open then
               Open_Archive_Input (Source, Path (T.Sources (First)));
               CryptoLib.Checksums.CRC32_Reset (CRC);
            end if;
            Read_Archive_Input (Source, B, Count);
            if Count > 0 then
               Budget.Charge (U64 (Count), True);
               if U64 (Count) > Limits.Max_Entry_Bytes - T.Plain (First) then
                  raise Storage_Error;
               end if;
               T.Plain (First) := T.Plain (First) + U64 (Count);
               for I in B'First .. B'First + Count - 1 loop
                  CryptoLib.Checksums.CRC32_Update (CRC, Stream_Element (B (I)));
               end loop;
               return;
            end if;
            Close_Archive_Input (Source);
            T.Plain_CRC (First) := CryptoLib.Checksums.CRC32_Value (CRC);
            First := First + 1;
         end loop;
      end Read;
      procedure Write (B : Byte_Array) is
      begin
         Budget.Charge (U64 (B'Length), False, True);
         Staged_Output.Write (Target, B);
         T.Packed (K) := T.Packed (K) + U64 (B'Length);
         for Item of B loop
            CryptoLib.Checksums.CRC32_Update (Packed_CRC, Stream_Element (Item));
         end loop;
      end Write;
   begin
      Result := Ok;
      CryptoLib.Checksums.CRC32_Reset (Packed_CRC);
      Staged_Output.Create (Target, Output_Path);
      case Method is
         when Seven_Zip_Copy =>
            declare
               Buffer : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 65_536);
               Count : Natural;
            begin
               loop
                  Read (Buffer.Data.all, Count);
                  exit when Count = 0;
                  Write (Buffer.Data (1 .. Count));
               end loop;
            end;
         when Seven_Zip_LZMA_Method =>
            --  Tune on a bounded prefix. If the folder fits, the trial
            --  already contains its entire coding. Otherwise replay the
            --  prefix into one continuous range encoder with those properties.
            declare
               Prefix : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 16_384);
               Used, Cursor, Count : Natural := 0;
               procedure Replay (B : out Byte_Array; N : out Natural) is
               begin
                  if Cursor = Used then
                     Read (B, N);
                  else
                     N := Natural'Min (B'Length, Used - Cursor);
                     B (B'First .. B'First + N - 1) := Prefix.Data (Cursor + 1 .. Cursor + N);
                     Cursor := Cursor + N;
                  end if;
               end Replay;
            begin
               while Used < Prefix.Data'Length loop
                  Read (Prefix.Data (Used + 1 .. Prefix.Data'Last), Count);
                  exit when Count = 0;
                  Used := Used + Count;
               end loop;
               declare
                  Trial : constant Byte_Array := LZMA_Encode_Selected (Prefix.Data (1 .. Used), T.Props (K));
               begin
                  if Used < Prefix.Data'Length then
                     Write (Trial);
                  else
                     LZMA_Encoder.Encode_ZIP (Replay'Access, Write'Access, False, T.Props (K));
                  end if;
               end;
            end;
         when Seven_Zip_LZMA2_Method =>
            declare
               B : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, 65_536);
               Count : Natural;
            begin
               loop
                  Read (B.Data.all, Count);
                  exit when Count = 0;
                  declare
                     Chunk : constant Byte_Array := LZMA2_Encode (B.Data (1 .. Count));
                  begin
                     Write (Chunk (Chunk'First .. Chunk'Last - 1));
                  end;
               end loop;
               Write ([0]);
            end;
         when Seven_Zip_Deflate64_Method =>
            ZIP_Legacy.Encode (Read'Access, Write'Access, 9);
            Result := Ok;
         when Seven_Zip_Deflate_Method =>
            Deflate_Raw_Stream (Read'Access, Write'Access, Result, Mode => Mode);
         when Seven_Zip_BZip2_Method =>
            Compress_Stream (BZip2_Stream, Read'Access, Write'Access, Result);
         when Seven_Zip_PPMd_Method =>
            PPMd7.Stream (Read'Access, Write'Access, True, 0, Seven_Zip_Coders.PPMd_Default_Order,
                          Seven_Zip_Coders.PPMd_Default_Memory, Result);
         when others => Result := Unsupported_Method;
      end case;
      T.Packed_CRC (K) := CryptoLib.Checksums.CRC32_Value (Packed_CRC);
   exception
      when Storage_Error => Result := Insufficient_Memory;
      when Staged_Output.Output_Failed => Result := Output_File_Error;
      when others => Result := Input_File_Error;
   end Pack;
begin
   Status := Unsupported_Method;
   if Entry_Names'Length /= N or else not Seven_Zip_Paths.Entry_Names_Valid (Entry_Names) then
      return;
   elsif not Seven_Zip_Paths.Output_File_Writable (Output_Path) then
      Status := Output_File_Error;
      return;
   elsif not Seven_Zip_Paths.Input_Paths_Readable (Input_Paths) then
      Status := Input_File_Error;
      return;
   end if;
   declare
      Seen : Archive_Paths.Registry;
   begin
      for I in 1 .. N loop
         declare
            Name : constant String := US.To_String (Entry_Names (Entry_Names'First + I - 1));
         begin
            T.Metadata (I) := Seven_Zip_Properties.Source_Metadata (Path (I));
            T.Dirs (I) := T.Metadata (I).Is_Directory;
            if not Archive_Paths.Register (Seen, Name, T.Dirs (I)) then
               return;
            end if;
            if not T.Dirs (I) then
               Streams := Streams + 1;
               T.Sources (Streams) := I;
            end if;
         end;
      end loop;
   end;
   Staged_Output.Create (Spool, Output_Path);
   declare
      Folders : constant Natural := (if Solid then Natural'Min (1, Streams) else Streams);
      Base : Natural := 0;
   begin
      while Base < Folders loop
         if Cancel /= null and then Cancel.all then
            Status := Cancelled;
            return;
         end if;
         declare
            Batch : array (1 .. Natural'Min (Workers, Folders - Base)) of Staged_Output.Staged_File;
            procedure Work (Index : Positive; Result : out Status_Code) is
            begin
               Pack (Base + Index, Batch (Index), Result);
            end Work;
         begin
            Parallel_Jobs.Run (Batch'Length, Work'Access, Status);
            if Status /= Ok then
               return;
            end if;
            for Item of Batch loop
               if Cancel /= null and then Cancel.all then
                  Status := Cancelled;
                  return;
               end if;
               Base := Base + 1;
               Total := Total + T.Packed (Base);
               Budget.Check_Replay (T.Packed (Base));
               Staged_Output.Replay (Item, Spool);
            end loop;
         end;
      end loop;
   end;
   declare
      function With_Attributes (Base : Byte_Array) return Byte_Array is
         Property, Header : Byte_Vectors.Vector;
         Remaining : U64 := Limits.Max_Metadata_Bytes;
      begin
         if not Preserve_POSIX or else Base'Length < 2 then
            return Base;
         end if;
         Append_ASCII (Property, Archive_Unix.Magic);
         for I in 1 .. N loop
            declare
               Raw : constant String := Archive_Unix.Capture (Path (I));
               Cost : constant U64 := U64 (US.Length (Entry_Names (Entry_Names'First + I - 1)) + 2 * Raw'Length + 64);
            begin
               if Cost > Remaining or else 8 * (U64 (Property.Length) + Cost) > Limits.Max_Memory_Bytes then
                  raise Storage_Error;
               end if;
               Remaining := Remaining - Cost;
               Append_U16_LE (Property, Interfaces.Unsigned_16 (Raw'Length));
               Append_ASCII (Property, Raw);
            end;
         end loop;
         Append_Bytes (Header, Base (Base'First .. Base'Last - 2));
         Header.Append (Archive_Unix.Seven_Tag);
         Append_Bytes (Header, Seven_Zip_Numbers.Encode_Number (U64 (Property.Length)));
         Header.Append_Vector (Property);
         Header.Append (0);
         Header.Append (0);
         return To_Byte_Array (Header);
      end With_Attributes;
      Header : constant Byte_Array := With_Attributes
        ((if Method = Seven_Zip_Copy then
            C.Stored_File_List_Header (Total, T.Packed_CRC (1), Entry_Names, T.Plain, T.Plain_CRC,
                                       T.Metadata, T.Dirs, Streams, Status)
         else C.Compressed_File_List_Archive
        ([], Entry_Names, Method, T.Packed, T.Packed_CRC, T.Plain, T.Plain_CRC, T.Props,
         T.Metadata, T.Dirs, Streams, Solid, False, 0, [], Status, Header_Only => True)));
   begin
      if Status /= Ok then
         return;
      end if;
      Budget.Charge (32 + U64 (Header'Length), False);
      Staged_Output.Create (Archive, Output_Path);
      Staged_Output.Write (Archive, C.Signature (Header, Total));
      Staged_Output.Replay (Spool, Archive);
      Staged_Output.Write (Archive, Header);
      if Cancel /= null and then Cancel.all then
         Status := Cancelled;
         return;
      end if;
      Staged_Output.Commit (Archive);
   end;
exception
   when Storage_Error => Status := Insufficient_Memory;
   when Staged_Output.Output_Failed => Status := Output_File_Error;
   when others => Status := Input_File_Error;
end Write_Folders;
