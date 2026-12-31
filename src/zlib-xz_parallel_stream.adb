with Zlib.LZMA2_Framing;
separate (Zlib)
procedure XZ_Parallel_Stream
     (Pool : in out XZ_Worker_Pool; Encoding : Boolean;
      Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array); Arena : in out Byte_Array;
      Block_Bytes : XZ_Block_Size; Status : out Status_Code; Max_Index_Bytes : Positive := 65_536;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>);
      Check : XZ_Check := XZ_CRC32; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null; Filters : XZ_Filter_Array := [];
      Blocks_Per_Stream : Natural := 0;
      Checkpoint : access procedure (Point : XZ_Parallel_Checkpoint; Continue : in out Boolean) := null;
      Resume : XZ_Parallel_Checkpoint := (others => <>);
      Pause_At : Interfaces.Unsigned_64 := 0; Checkpoint_Data : access Byte_Array := null;
      Raw : Boolean := False)
is
   subtype U64 is Interfaces.Unsigned_64;
   A : Byte_Array (1 .. Arena'Length) with Import, Address => Arena'Address;
   Width : constant Compression_Workers := (if Pool.Data = null then 1 else Pool.Data.Width);
   Id : Byte := (case Check is when XZ_None => 0, when XZ_CRC32 => 1, when XZ_CRC64 => 4, when XZ_SHA256 => 10);
   Method : XZ_Check := Check;
   Failed : exception;
   Left : U64 := Max_Output_Bytes;
   Read_Total : U64 := Resume.Input_Bytes;
   Completed : U64 := Resume.Streams;
   procedure Fail (Reason : Status_Code) with No_Return;
   procedure Mark (Pending : Natural) is
      Continue : Boolean := True;
   begin
      Completed := Completed + 1;
      if Checkpoint /= null then
         Checkpoint ((False, Encoding, Read_Total - U64 (Pending), Max_Output_Bytes - Left, Completed), Continue);
         if not Continue then
            Fail (Cancelled);
         end if;
      end if;
   end Mark;
   procedure Fail (Reason : Status_Code) is
   begin
      Status := Reason;
      raise Failed;
   end Fail;
   procedure Poll is
   begin
      if Cancel /= null and then Cancel.all then
         Fail (Cancelled);
      end if;
   end Poll;
   procedure Send (B : Byte_Array) is
   begin
      Poll;
      if U64 (B'Length) > Left then
         Fail (Insufficient_Memory);
      end if;
      Left := Left - U64 (B'Length);
      if B'Length > 0 then
         Write (B);
      end if;
   end Send;
   EOF : Boolean := False;
   First_Byte : Byte_Array (1 .. 1);
   Buffered : Boolean := False;
   Replay, Pending : Natural := 0;
   procedure Fill (B : out Byte_Array; N : out Natural) is
      Got : Natural;
   begin
      N := 0;
      if Pending > 0 then
         N := Natural'Min (Pending, B'Length);
         B (B'First .. B'First + N - 1) := Checkpoint_Data (Replay .. Replay + N - 1);
         Replay := Replay + N;
         Pending := Pending - N;
         Read_Total := Read_Total + U64 (N);
      end if;
      if Buffered and then B'Length > 0 then
         B (B'First) := First_Byte (1);
         N := 1;
         Buffered := False;
      end if;
      while N < B'Length and then not EOF loop
         Poll;
         Read (B (B'First + N .. B'Last), Got);
         if Got > B'Length - N then
            Fail (Input_File_Error);
         end if;
         Read_Total := Read_Total + U64 (Got);
         EOF := Got = 0;
         N := N + Got;
      end loop;
   end Fill;
   procedure Exact (B : out Byte_Array) is
      N : Natural;
   begin
      Fill (B, N);
      if N /= B'Length then
         Fail (Unexpected_End_Of_Input);
      end if;
   end Exact;
   procedure Process is
      Packed : constant Positive := Natural (XZ_Compress_Bound (Block_Bytes)) + 65_536;
      Scratch : constant Positive :=
        Natural (XZ_Arena_Size (Encoding, Block_Bytes, Options, Tuning.Finder,
                               Tuning.Auto_Filter or else Filters'Length > 0));
      Span : constant Positive := Packed + Block_Bytes + Scratch;
      First : constant Positive := Max_Index_Bytes + 33;
      function Base (I : Positive) return Positive is (First + (I - 1) * Span);
      function Target (I : Positive) return Positive is (Base (I) + (if Encoding then Block_Bytes else Packed));
      type Job is record
         Scan : XZ_Scan_State;
         N, M : Natural := 0;
      end record;
      Jobs : array (Compression_Workers) of Job with Independent_Components;
      Filled, Blocks : Natural := 0;
      Index : Byte_Array renames A (1 .. First - 1);
      Cursor : Natural := 6;
      Done : Boolean := False;
      procedure Put (B : Byte) is
      begin
         if Cursor = Index'Last then
            Fail (Insufficient_Memory);
         end if;
         Cursor := Cursor + 1;
         Index (Cursor) := B;
      end Put;
      procedure Word (V : Interfaces.Unsigned_32) is
      begin
         for J in 0 .. 3 loop
            Put (Byte (Interfaces.Shift_Right (V, 8 * J) and 255));
         end loop;
      end Word;
      procedure Field (Value : Natural) is
         V : Natural := Value;
      begin
         loop
            Put (Byte (V mod 128 + (if V >= 128 then 128 else 0)));
            V := V / 128;
            exit when V = 0;
         end loop;
      end Field;
      procedure Run (I : Positive; Result : out Status_Code) is
         J : Job renames Jobs (I);
         Start : constant Positive := Base (I);
         Last : constant Positive := Start + Span - 1;
         More : Natural;
      begin
         XZ_Buffer_Code (Encoding, A (Start .. Start + J.N - 1), A (Target (I) .. Last - Scratch),
                         A (Last - Scratch + 1 .. Last), J.M, Result, Options, Tuning, Method,
                         Filters => Filters, Raw => Raw, Block_Only => not Encoding and then not Raw);
         if Result = Ok and then Encoding and then not Raw then
            XZ_Measure (A (Target (I) + 12 .. Target (I) + J.M - 1), Id, Block_Bytes, J.Scan, More, Result);
            if More /= 0 then
               Result := Invalid_Header;
            end if;
         end if;
      end Run;
      procedure Drain is
         Local : Status_Code;
      begin
         if Filled = 0 then
            return;
         end if;
         Poll;
         XZ_Execute (Pool, Filled, Run'Unrestricted_Access, Local);
         if Local /= Ok then
            Fail (Local);
         end if;
         for I in 1 .. Filled loop
            declare
               J : Job renames Jobs (I);
               P : constant Positive := Target (I) + (if Encoding and then not Raw then 12 else 0);
               N : constant Natural :=
                 (if not Encoding then J.M elsif Raw then J.M - 1 else (J.Scan.Unpadded + 3) / 4 * 4);
            begin
               if not Raw then
                  Field (J.Scan.Unpadded);
                  Field (J.Scan.Plain);
               end if;
               Send (A (P .. P + N - 1));
               Blocks := Blocks + 1;
               J := (others => <>);
            end;
         end loop;
         Filled := 0;
      end Drain;
      Prefix : Byte_Array (1 .. 4);
      Again : Boolean := False;
      procedure Finish is
         N : constant Natural := Cursor - 6;
         Back, Stop : Natural;
         Page : Byte_Array (1 .. 4_096);
      begin
         Cursor := 0;
         Put (0);
         Field (Blocks);
         Index (Cursor + 1 .. Cursor + N) := Index (7 .. N + 6);
         Cursor := Cursor + N;
         while Cursor mod 4 /= 0 loop
            Put (0);
         end loop;
         if Cursor + 4 > Max_Index_Bytes then
            Fail (Insufficient_Memory);
         end if;
         Back := Cursor / 4;
         Word (Compute_XZ_CRC32 (Index (1 .. Cursor)));
         Cursor := Cursor + 4;
         Word (Interfaces.Unsigned_32 (Back));
         Put (0);
         Put (Id);
         Stop := Cursor;
         Cursor := Cursor - 10;
         Word (Compute_XZ_CRC32 (Index (Stop - 5 .. Stop)));
         Cursor := Stop;
         Put (89);
         Put (90);
         if Encoding then
            Send (Index (1 .. Cursor));
         else
            --  The block scanner already consumed the zero index marker.
            Back := 1;
            while Back < Cursor loop
               Stop := Natural'Min (Page'Length, Cursor - Back);
               Exact (Page (1 .. Stop));
               if Page (1 .. Stop) /= Index (Back + 1 .. Back + Stop) then
                  Fail (Invalid_Checksum);
               end if;
               Back := Back + Stop;
            end loop;
            loop
               Fill (Page (1 .. 4), Stop);
               exit when Stop = 0;
               if Stop /= 4 then
                  Fail (Invalid_Header);
               elsif Page (1 .. 4) /= [0, 0, 0, 0] then
                  Prefix := Page (1 .. 4);
                  Again := True;
                  exit;
               end if;
            end loop;
         end if;
      end Finish;
      H : Byte_Array (1 .. 12);
      Restoring : Boolean := Resume.Partial;
      --  Save only the open stream's index and the unsubmitted block.
      procedure Transfer (Loading : Boolean; Start, Count : Natural) is
         B : Byte_Array (1 .. Checkpoint_Data'Length) with Import, Address => Checkpoint_Data.all'Address;
         Pos : Natural := 1;
         N : Natural := Count;
         Point : constant XZ_Parallel_Checkpoint := (True, Encoding, Read_Total, Max_Output_Bytes - Left, Completed);
         More : Boolean := False;
         procedure Value_At (V : U64) is
         begin
            if Loading then
               if U64_LE_At (B, Pos) /= V then
                  Fail (Invalid_Checksum);
               end if;
            else
               for I in 0 .. 7 loop
                  B (Pos + I) := Byte (Interfaces.Shift_Right (V, 8 * I) and 255);
               end loop;
            end if;
            Pos := Pos + 8;
         end Value_At;
         procedure Scalar (V : in out Natural) is
         begin
            if Loading then
               V := Natural (U64_LE_At (B, Pos));
            end if;
            Value_At (U64 (V));
         end Scalar;
      begin
         Value_At (16#585A_5041_5553_4501#);
         Value_At (Boolean'Pos (Encoding));
         Value_At (Point.Input_Bytes);
         Value_At (Point.Output_Bytes);
         Value_At (Completed);
         Value_At (U64 (Block_Bytes));
         Value_At (U64 (Blocks_Per_Stream));
         Scalar (Blocks);
         Scalar (Cursor);
         Scalar (N);
         if Cursor not in 6 .. Index'Length or else N > (if Encoding then Block_Bytes else Packed)
           or else (Loading and then U64 (N) > Read_Total)
         then
            Fail (Invalid_Header);
         end if;
         if Loading then
            H := B (Pos .. Pos + 11);
            Index (1 .. Cursor) := B (Pos + 12 .. Pos + 11 + Cursor);
            Replay := Checkpoint_Data'First + Pos + 11 + Cursor;
            Pending := N;
            Read_Total := Read_Total - U64 (N);
         else
            B (Pos .. Pos + 11) := H;
            B (Pos + 12 .. Pos + 11 + Cursor) := Index (1 .. Cursor);
            B (Pos + 12 + Cursor .. Pos + 11 + Cursor + N) := A (Start .. Start + N - 1);
         end if;
         Pos := Pos + 12 + Cursor + N;
         Value_At (U64 (Compute_XZ_CRC32 (B (1 .. Pos - 1))));
         if not Loading then
            Checkpoint (Point, More);
            if not More then
               Fail (Cancelled);
            end if;
         end if;
      end Transfer;

      procedure Raw_Stream is
         use LZMA2_Framing;
         Control : Byte_Array (1 .. 1);
         Info : Control_Info;
         Header, Size, N : Natural;
      begin
         if not Encoding then
            Exact (Control);
         end if;
         loop
            declare
               Start : constant Positive := Base (Filled + 1);
               J : Job renames Jobs (Filled + 1);
               B : Byte_Array renames A (Start .. Start + Packed - 1);
            begin
               if Encoding then
                  Fill (A (Start .. Start + Block_Bytes - 1), J.N);
                  exit when J.N = 0;
               else
                  exit when Control (1) = 0;
                  loop
                     Info := Decode_Control (Control (1), J.N = 0);
                     if Info.Kind = Invalid or else (J.N = 0 and then not Info.Reset_Dict) then
                        Fail (Invalid_Header);
                     end if;
                     Header := (if Info.Kind = Compressed then 5 else 3);
                     if J.N + Header >= Packed then
                        Fail (Insufficient_Memory);
                     end if;
                     N := Start + J.N;
                     B (N) := Control (1);
                     Exact (B (N + 1 .. N + Header - 1));
                     Size := (if Header = 3 then Uncompressed_Size (B (N + 1), B (N + 2))
                              else Packed_Size (B (N + 3), B (N + 4)) + Boolean'Pos (Info.Need_Props));
                     J.N := J.N + Header + Size;
                     if J.N >= Packed then
                        Fail (Insufficient_Memory);
                     end if;
                     Exact (B (N + Header .. Start + J.N - 1));
                     Exact (Control);
                     exit when Control (1) in 0 .. 1 or else Control (1) >= 224;
                  end loop;
                  B (Start + J.N) := 0;
                  J.N := J.N + 1;
               end if;
               Filled := Filled + 1;
               if Filled = Width then
                  Drain;
               end if;
            end;
         end loop;
         Drain;
         if Encoding then
            Send ([0]);
         else
            Fill (Control, N);
            if N /= 0 then
               Fail (Invalid_Header);
            end if;
         end if;
      end Raw_Stream;
   begin
      if Raw then
         Raw_Stream;
         return;
      end if;
      loop
         Blocks := 0;
         Done := False;
         Cursor := 6;
         if Restoring then
            Transfer (True, 1, 0);
            Restoring := False;
            if Encoding and then H (8) /= Id then
               Fail (Invalid_Header);
            end if;
            Id := H (8);
            Method := (case Id is when 0 => XZ_None, when 1 => XZ_CRC32, when 4 => XZ_CRC64,
                       when 10 => XZ_SHA256, when others => raise Constraint_Error);
         elsif Encoding then
            Cursor := 0;
            for B of XZ_Magic loop
               Put (B);
            end loop;
            Put (0);
            Put (Id);
            Word (Compute_XZ_CRC32 ([0, Id]));
            H := Index (1 .. 12);
            Send (H);
            Cursor := 6;
         else
            if Again then
               H (1 .. 4) := Prefix;
               Exact (H (5 .. 12));
            else
               Exact (H);
            end if;
            Again := False;
            if H (1 .. 6) /= XZ_Magic or else H (7) /= 0 then
               Fail (Invalid_Header);
            elsif Compute_XZ_CRC32 (H (7 .. 8)) /= U32_LE_At (H, 9) then
               Fail (Invalid_Checksum);
            end if;
            Id := H (8);
            case Id is
               when 0 => Method := XZ_None;
               when 1 => Method := XZ_CRC32;
               when 4 => Method := XZ_CRC64;
               when 10 => Method := XZ_SHA256;
               when others => Fail (Unsupported_Method);
            end case;
         end if;
         while not Done loop
            declare
               Start : constant Positive := Base (Filled + 1);
               J : Job renames Jobs (Filled + 1);
               Need : Natural := 1;
               Local : Status_Code;
               procedure Gather (Goal : Positive) is
                  Got : Natural;
               begin
                  if Pause_At > Read_Total and then Pause_At - Read_Total <= U64 (Goal - J.N) then
                     Fill (A (Start + J.N .. Start + J.N + Natural (Pause_At - Read_Total) - 1), Got);
                     J.N := J.N + Got;
                     if not EOF then
                        Drain;
                        Transfer (False, Start, J.N);
                     end if;
                  end if;
                  Fill (A (Start + J.N .. Start + Goal - 1), Got);
                  J.N := J.N + Got;
                  if not Encoding and then J.N /= Goal then
                     Fail (Unexpected_End_Of_Input);
                  end if;
               end Gather;
            begin
               if Encoding then
                  Gather (Block_Bytes);
                  Done := EOF;
                  if Blocks_Per_Stream > 0 and then J.N > 0 and then Blocks = Blocks_Per_Stream then
                     Finish;
                     Mark (J.N);
                     Send (H);
                     Cursor := 6;
                     Blocks := 0;
                  end if;
                  exit when J.N = 0 and then (Blocks > 0 or else Filled > 0);
               else
                  loop
                     if Need > Packed then
                        Fail (Insufficient_Memory);
                     end if;
                     Gather (Need);
                     Done := A (Start) = 0;
                     exit when Done;
                     XZ_Measure (A (Start .. Start + J.N - 1), Id, Block_Bytes, J.Scan, Need, Local);
                     exit when Need = 0;
                  end loop;
                  if Done then
                     J := (others => <>);
                     exit;
                  end if;
                  if Local /= Ok then
                     Fail (Local);
                  end if;
               end if;
               if Start /= Base (Filled + 1) then
                  Jobs (Filled + 1) := J;
                  A (Base (Filled + 1) .. Base (Filled + 1) + J.N - 1) := A (Start .. Start + J.N - 1);
                  J := (others => <>);
               end if;
               Filled := Filled + 1;
               if Filled = Width or else (Encoding and then Blocks + Filled = Blocks_Per_Stream) then
                  Drain;
               end if;
            end;
         end loop;
         Drain;
         Finish;
         Mark (if Again then 4 else 0);
         exit when not Again;
      end loop;
   end Process;
begin
   if Resume /= XZ_Parallel_Checkpoint'(others => <>) and then
     (Resume.Encoding /= Encoding or else (Resume.Streams = 0 and then not Resume.Partial))
   then
      Fail (Invalid_Header);
   elsif Resume.Output_Bytes > Left then
      Fail (Insufficient_Memory);
   end if;
   Left := Left - Resume.Output_Bytes;
   if Pool.Data = null then
      raise Status_Error;
   end if;
   if XZ_Parallel_Size (Encoding, Width, Block_Bytes, Max_Index_Bytes, Options, Tuning, Filters'Length > 0)
     > U64 (Arena'Length)
   then
      Fail (Insufficient_Memory);
   end if;
   if (not Encoding and then (Filters'Length > 0 or else Blocks_Per_Stream > 0))
     or else Filters'Length > 3 or else (for some F of Filters => not Valid_XZ_Offset (F))
   then
      Fail (Unsupported_Method);
   end if;
   if Raw and then (Filters'Length > 0 or else Tuning.Auto_Filter or else Blocks_Per_Stream > 0
                    or else Checkpoint /= null or else Resume.Streams > 0 or else Resume.Partial or else Pause_At > 0)
   then
      Fail (Unsupported_Method);
   elsif Pause_At > 0 and then (Checkpoint = null or else Pause_At <= Resume.Input_Bytes) then
      Fail (Invalid_Header);
   elsif (Pause_At > 0 or else Resume.Partial) and then
     (Checkpoint_Data = null or else U64 (Checkpoint_Data'Length) < XZ_Parallel_Checkpoint_Size
        (Block_Bytes, Max_Index_Bytes))
   then
      Fail (Insufficient_Memory);
   end if;
   if Resume.Streams > 0 and then not Resume.Partial then
      declare
         Got : Natural;
      begin
         Fill (First_Byte, Got);
         if Got = 0 then
            Status := Ok;
            return;
         end if;
         Buffered := True;
      end;
   end if;
   Process;
   Status := Ok;
exception
   when Failed => null;
   when Storage_Error => Status := Insufficient_Memory;
   when Constraint_Error => Status := Invalid_Header;
end XZ_Parallel_Stream;
