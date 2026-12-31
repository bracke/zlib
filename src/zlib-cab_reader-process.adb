separate (Zlib.Cab_Reader)
procedure Process
  (Paths : Text_Array; Image : Byte_Array; Limits : Archive_Limits; Listing : Boolean;
   Name : String; Consumer : access procedure (Bytes : Byte_Array; Continue : in out Boolean);
   Entries : out File_Lists.Vector; Folders : out Folder_Lists.Vector;
   Result : in out Heap_Bytes.Holder; Status : out Status_Code)
is
   use type US.Unbounded_String;
   File : IO.File_Type;
   Current : Natural := 0;
   Spans : Extents.Vector;
   Pending : File_Lists.Vector;
   Input : U64 := Limits.Max_Input_Bytes;
   Space : U64 := Limits.Max_Memory_Bytes;
   Names : U64 := Limits.Max_Metadata_Bytes;
   Set_Id, Partial : Natural := 0;
   Invalid, Corrupt, Unsupported, Stopped : exception;

   procedure Reserve (Amount : U64) is
   begin
      if Amount > Space then
         raise Storage_Error;
      end if;
      Space := Space - Amount;
   end Reserve;

   procedure Close is
   begin
      if IO.Is_Open (File) then
         IO.Close (File);
      end if;
   end Close;

   procedure Load (V : Positive; At_Byte : U64; Data : out Byte_Array) is
      Good : Boolean;
   begin
      if Paths'Length = 0 then
         if At_Byte > Image'Length or else Data'Length > U64 (Image'Length) - At_Byte then
            raise Invalid;
         end if;
         Data := Image (Image'First + Natural (At_Byte) .. Image'First + Natural (At_Byte) + Data'Length - 1);
      else
         if Current /= V then
            Close;
            Native_Files.Open (File, IO.In_File, US.To_String (Paths (V)), Form => "shared=no");
            Current := V;
         end if;
         ZIP_End_Records.Read_At (File, At_Byte, Data, Good);
         if not Good then
            raise Invalid;
         end if;
      end if;
   end Load;

   procedure Index_Part (V, First, Last : Positive) is
      Size : constant U64 :=
        (if Paths'Length = 0 then Image'Length else U64 (Native_Files.Size (US.To_String (Paths (V)))));
      Header : Byte_Array (0 .. 39);
      Bound, Pos, Files_At, Data_At, Previous : U64;
      Flags, Count, File_Count, Extra, Stride : Natural;
      Merge : constant Boolean := not Pending.Is_Empty;
      Base : constant Natural := Natural (Folders.Length) - Boolean'Pos (Merge);
      Next : File_Lists.Vector;
      Seen : Natural := 0;
      function Text (Limit : U64) return US.Unbounded_String is
         S : US.Unbounded_String;
         B : Byte_Array (1 .. 128);
      begin
         while Pos < Limit loop
            declare
               N : constant Natural := Natural (U64'Min (Limit - Pos, B'Length));
            begin
               Load (V, Pos, B (1 .. N));
               for I in 1 .. N loop
                  Pos := Pos + 1;
                  if B (I) = 0 then
                     return S;
                  elsif US.Length (S) >= Max_Name_Length then
                     raise Invalid;
                  end if;
                  US.Append (S, Character'Val (B (I)));
               end loop;
            end;
         end loop;
         raise Invalid;
      end Text;
   begin
      if Size > Input then
         raise Storage_Error;
      elsif Size < U64 (Header_Size + Folder_Size) then
         raise IO.End_Error;
      end if;
      Input := Input - Size;
      Load (V, 0, Header (0 .. 35));
      if U32 (Header, 0) /= 16#4643_534D# then
         raise Invalid;
      end if;
      Bound := U64 (U32 (Header, 8));
      Files_At := U64 (U32 (Header, 16));
      Count := U16 (Header, 26);
      File_Count := U16 (Header, 28);
      Flags := U16 (Header, 30);
      if V = First then
         Set_Id := U16 (Header, 32);
      end if;
      if Bound > Size or else Files_At > Bound or else Count = 0 or else Flags > 7 then
         raise Invalid;
      elsif Paths'Length = 0 and then Flags mod 4 /= 0 then
         raise Unsupported;
      elsif U16 (Header, 32) /= Set_Id or else U16 (Header, 34) /= V - First
        or else Flags mod 4 /= Boolean'Pos (V > First) + 2 * Boolean'Pos (V < Last)
      then
         raise Invalid;
      end if;
      Pos := U64 (Header_Size);
      Stride := Folder_Size;
      Extra := 0;
      if Flags >= 4 then
         Load (V, Pos, Header (36 .. 39));
         Pos := 40 + U64 (U16 (Header, 36));
         Stride := Stride + Natural (Header (38));
         Extra := Natural (Header (39));
      end if;
      for Bit in 0 .. 1 loop
         if Flags / 2 ** Bit mod 2 = 1 then
            for J in 1 .. 2 loop
               declare
                  Ignored : constant US.Unbounded_String := Text (Files_At);
                  pragma Unreferenced (Ignored);
               begin
                  null;
               end;
            end loop;
         end if;
      end loop;
      if Pos + U64 (Count * Stride) > Files_At then
         raise Invalid;
      end if;
      Previous := Files_At;
      Data_At := Bound;
      for I in 0 .. Count - 1 loop
         Load (V, Pos, Header (0 .. 7));
         Pos := Pos + U64 (Stride);
         declare
            Cursor : U64 := U64 (U32 (Header, 0));
            Blocks : constant Natural := U16 (Header, 4);
            Method : constant Natural := U16 (Header, 6);
            Codec : constant Natural := Method mod 16;
            Bits : constant Natural := Method / 256;
         begin
            if Cursor < Previous or else Cursor > Bound then
               raise Invalid;
            elsif Codec > 3 or else (Codec < 2 and then Method > 1)
              or else (Codec = 2 and then Bits not in 10 .. 21)
              or else (Codec = 3 and then Bits not in 15 .. 21)
            then
               raise Unsupported;
            end if;
            Data_At := U64'Min (Data_At, Cursor);
            Reserve (256);
            Spans.Append (Extent'(V, Cursor, Blocks, Extra));
            if I /= 0 or else not Merge then
               Folders.Append (Folder'(First => Spans.Last_Index, Compression => Codec, Bits => Bits, others => <>));
            end if;
            declare
               F : Folder renames Folders (Folders.Last_Index);
            begin
               if F.Compression /= Codec or else F.Bits /= Bits then
                  raise Invalid;
               end if;
               F.Last := Spans.Last_Index;
               for J in 1 .. Blocks loop
                  if Bound - Cursor < U64 (Data_Block_Header_Size + Extra) then
                     raise Invalid;
                  end if;
                  Load (V, Cursor, Header (0 .. 7));
                  declare
                     N : constant Natural := U16 (Header, 4);
                     Plain : constant Natural := U16 (Header, 6);
                  begin
                     Cursor := Cursor + U64 (8 + Extra + N);
                     Partial := Partial + N;
                     if Cursor > Bound or else Partial > 65_535 or else Plain > 32_768
                       or else (Plain = 0 and then (J /= Blocks or else I /= Count - 1 or else V = Last))
                     then
                        raise Invalid;
                     elsif Plain > 0 then
                        if (Codec = 0 and then Partial /= Plain) or else (Codec = 1 and then Partial <= 2) then
                           raise Invalid;
                        end if;
                        F.Blocks := F.Blocks + 1;
                        F.Packed := F.Packed + U64 (Partial);
                        F.Plain := F.Plain + U64 (Plain);
                        Partial := 0;
                     end if;
                  end;
               end loop;
            end;
            Previous := Cursor;
         end;
      end loop;

      Pos := Files_At;
      for I in 1 .. File_Count loop
         if Data_At - Pos < U64 (File_Record_Fixed_Size) then
            raise Invalid;
         end if;
         Load (V, Pos, Header (0 .. 15));
         Pos := Pos + U64 (File_Record_Fixed_Size);
         declare
            Id : constant Natural := U16 (Header, 8);
            Rec : File_Record := (Text (Data_At), U64 (U32 (Header, 0)), U64 (U32 (Header, 4)), 0,
                                  U16 (Header, 14) / 16 mod 2 = 1);
            Length : constant U64 := U64 (US.Length (Rec.Name));
         begin
            if Length = 0 then
               raise Invalid;
            elsif Id in 16#FFFD# | 16#FFFF# then
               Seen := Seen + 1;
               if Seen > Pending.Last_Index or else Pending (Seen).Name /= Rec.Name
                 or else Pending (Seen).Size /= Rec.Size or else Pending (Seen).Offset /= Rec.Offset
                 or else (Id = 16#FFFF# and then Count /= 1)
               then
                  raise Invalid;
               end if;
               Rec.Folder_Index := Base;
            else
               if Id /= 16#FFFE# and then Id >= Count then
                  raise Invalid;
               elsif Entries.Last_Index >= Limits.Max_Entries or else Length > Names
                 or else Rec.Size > Limits.Max_Entry_Bytes
               then
                  raise Storage_Error;
               end if;
               Reserve (512 + 4 * Length);
               Names := Names - Length;
               Rec.Folder_Index := (if Id = 16#FFFE# then Folders.Last_Index else Base + Id);
               Entries.Append (Rec);
            end if;
            if Id in 16#FFFE# | 16#FFFF# then
               Next.Append (Rec);
            end if;
         end;
      end loop;
      if Seen /= Pending.Last_Index or else (Partial > 0 and then Next.Is_Empty) then
         raise Invalid;
      end if;
      Pending.Move (Next);
   end Index_Part;

   procedure Decode (Rec : File_Record) is
      F : Folder renames Folders (Rec.Folder_Index);
      Index : Positive := F.First;
      Left : Natural := 0;
      Cursor, Offset : U64 := 0;
      Part : Extent;
      Scratch : Heap_Bytes.Holder;
      procedure Next_Block (Data : out Byte_Array; Packed, Plain : out Natural) is
      begin
         Packed := 0;
         loop
            while Left = 0 loop
               if Index > F.Last then
                  raise Invalid;
               end if;
               Part := Spans (Index);
               Index := Index + 1;
               Left := Part.Blocks;
               Cursor := Part.Location;
            end loop;
            Load (Part.Volume, Cursor, Scratch.Data (1 .. 8));
            declare
               N : constant Natural := U16 (Scratch.Data.all, 4);
               Sum : constant Interfaces.Unsigned_32 := U32 (Scratch.Data.all, 0);
               Len : constant Natural := 8 + Part.Reserve + N;
            begin
               Plain := U16 (Scratch.Data.all, 6);
               if N > Data'Length - Packed or else Plain > 32_768 then
                  raise Invalid;
               end if;
               Load (Part.Volume, Cursor + 8, Scratch.Data (9 .. Len));
               if Sum /= 0 and then Sum /= Checksum (Scratch.Data.all, 4, Len - 4) then
                  raise Corrupt;
               end if;
               Data (Data'First + Packed .. Data'First + Packed + N - 1) := Scratch.Data (Len - N + 1 .. Len);
               Cursor := Cursor + U64 (Len);
               Packed := Packed + N;
               Left := Left - 1;
               exit when Plain > 0;
            end;
         end loop;
         if Packed = 0 or else (F.Compression = 0 and then Packed /= Plain)
           or else (F.Compression = 1 and then Packed <= 2)
         then
            raise Invalid;
         end if;
      end Next_Block;
      procedure Emit (Data : Byte_Array) is
         First : constant U64 := U64'Max (Offset, Rec.Offset);
         Last : constant U64 := U64'Min (Offset + Data'Length, Rec.Offset + Rec.Size);
         Continue : Boolean := True;
      begin
         if Last > First then
            declare
               Chunk : Byte_Array renames Data
                 (Data'First + Natural (First - Offset) .. Data'First + Natural (Last - Offset) - 1);
            begin
               if Consumer = null then
                  Result.Data (Natural (First - Rec.Offset) + 1 .. Natural (Last - Rec.Offset)) := Chunk;
               else
                  Consumer (Chunk, Continue);
                  if not Continue then
                     raise Stopped;
                  end if;
               end if;
            end;
         end if;
         Offset := Offset + Data'Length;
      end Emit;
   begin
      if Rec.Size > Limits.Max_Output_Bytes then
         raise Storage_Error;
      end if;
      if Consumer = null then
         if Rec.Size > U64 (Natural'Last) then
            raise Storage_Error;
         end if;
         Reserve (Rec.Size);
         Heap_Bytes.Allocate (Result, Natural (Rec.Size));
      end if;
      if Rec.Size = 0 then
         Status := Ok;
         return;
      end if;
      Reserve (524_288 + 2 ** F.Bits);
      Heap_Bytes.Allocate (Scratch, 8 + 255 + 65_535);
      Expand (F, Rec.Offset + Rec.Size, Next_Block'Access, Emit'Access, Status);
      if Status = Ok and then Offset < Rec.Offset + Rec.Size then
         raise Invalid;
      end if;
   end Decode;
begin
   Entries.Clear;
   Folders.Clear;
   Reserve (16_384);
   if Paths'Length = 0 then
      Index_Part (1, 1, 1);
   else
      for V in Paths'Range loop
         Index_Part (V, Paths'First, Paths'Last);
      end loop;
   end if;
   Close;
   if not Pending.Is_Empty or else Partial /= 0 then
      raise Invalid;
   end if;
   Current := 0;
   for Rec of Entries loop
      declare
         F : Folder renames Folders (Rec.Folder_Index);
      begin
         if Rec.Offset > F.Plain or else Rec.Size > F.Plain - Rec.Offset
           or else (Rec.Is_Directory and then Rec.Size /= 0)
         then
            raise Invalid;
         end if;
      end;
   end loop;
   if Listing then
      Status := Ok;
   else
      Status := Invalid_Header;
      for Rec of Entries loop
         if US.To_String (Rec.Name) = Name then
            Decode (Rec);
            exit;
         end if;
      end loop;
   end if;
   Close;
exception
   when Invalid | Constraint_Error => Close; Status := Invalid_Header;
   when Corrupt => Close; Status := Invalid_Checksum;
   when Unsupported => Close; Status := Unsupported_Method;
   when Storage_Error => Close; Status := Insufficient_Memory;
   when IO.End_Error => Close; Status := Unexpected_End_Of_Input;
   when Stopped => Close; Status := Ok;
   when others => Close; Status := Input_File_Error;
end Process;
