with System.Storage_Elements;
with Zlib.LZMA2_Framing;

separate (Zlib)
procedure XZ_Buffer_Code
  (Encoding : Boolean; Input : Byte_Array; Output, Arena : in out Byte_Array;
   Written : out Natural; Status : out Status_Code; Options : XZ_Options := (others => <>);
   Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32; Raw : Boolean := False;
      Filters : XZ_Filter_Array := []; Block_Bytes : XZ_Block_Size := XZ_Block_Size'Last;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Dictionary : Natural := 0; Block_Only : Boolean := False;
      Prefix : Natural := 0)
is
   use System.Storage_Elements;
   use Zlib.LZMA2_Framing;
   subtype U64 is Interfaces.Unsigned_64;
   Src : constant Byte_Array (1 .. Input'Length) with Import, Address => Input'Address;
   Dest : Byte_Array (1 .. Output'Length) with Import, Address => Output'Address;
   Base : constant System.Address := Arena'Address + Storage_Offset ((-To_Integer (Arena'Address)) mod 16);
   Work : XZ_Workspace;
   Limit, Bad, Corrupt, Unsupported, Truncated : exception;
   Pos, Used : Natural := 0;
   Window : Natural := 2 ** Options.Dictionary_Log;
   Id : Byte := (case Check is when XZ_None => 0, when XZ_CRC32 => 1, when XZ_CRC64 => 4, when XZ_SHA256 => 10);
   Prop : constant Byte := XZ_Property (Dictionary, Options.Dictionary_Log);

   function Tick (Plain, Packed : U64) return Boolean is
      pragma Unreferenced (Packed);
   begin
      return Progress = null or else Progress (U64 (Used) + Plain, U64 (Pos));
   end Tick;

   procedure Poll is
   begin
      if Progress /= null and then not
        (if Encoding then Progress (U64 (Used), U64 (Pos)) else Progress (U64 (Pos), U64 (Used)))
      then
         raise XZ_Interrupted;
      end if;
   end Poll;

   --  Generate canonical fields once, writing or verifying them in place.
   procedure Transfer (Data : Byte_Array) is
   begin
      if Encoding then
         if Data'Length > Dest'Length - Pos then
            raise Limit;
         end if;
         Dest (Pos + 1 .. Pos + Data'Length) := Data;
      elsif Data'Length > Src'Length - Pos then
         raise Truncated;
      elsif Src (Pos + 1 .. Pos + Data'Length) /= Data then
         raise Bad;
      end if;
      Pos := Pos + Data'Length;
   end Transfer;

   procedure Word (Value : U64; Bytes : Positive := 4) is
   begin
      for I in 0 .. Bytes - 1 loop
         Transfer ([Byte (Interfaces.Shift_Right (Value, 8 * I) and 255)]);
      end loop;
   end Word;

   procedure CRC (From : Positive) is
   begin
      Word (U64 (if Encoding then Compute_XZ_CRC32 (Dest (From .. Pos))
                 else Compute_XZ_CRC32 (Src (From .. Pos))));
   exception
      when Bad => raise Corrupt;
   end CRC;

   procedure Field (Value : Natural) is
      V : Natural := Value;
   begin
      loop
         Transfer ([Byte (V mod 128 + (if V >= 128 then 128 else 0))]);
         V := V / 128;
         exit when V = 0;
      end loop;
   end Field;

   procedure Pad is
   begin
      while Pos mod 4 /= 0 loop
         Transfer ([0]);
      end loop;
   end Pad;

   procedure Block_Check (Data : Byte_Array) is
   begin
      case Id is
         when 0 => null;
         when 1 => Word (U64 (Compute_XZ_CRC32 (Data)));
         when 4 => Word (Compute_XZ_CRC64 (Data), 8);
         when 10 => Transfer (XZ_Digest (Data));
         when others => raise Unsupported;
      end case;
   exception
      when Bad => raise Corrupt;
   end Block_Check;

   procedure Decode is
      Ctx : LZMA2_Decoder.Context with Import, Address => Base;
      First : Boolean := True;
      Control, Hi, Lo : Byte;
      Info : Control_Info;
      N, Length : Natural;
      function Take return Byte is
      begin
         if Pos = Src'Length then
            raise Truncated;
         end if;
         Pos := Pos + 1;
         return Src (Pos);
      end Take;
   begin
      LZMA2_Decoder.Initialize (Ctx);
      loop
         Poll;
         Control := Take;
         Info := Decode_Control (Control, First);
         exit when Info.Kind = End_Marker;
         if Info.Kind = Invalid or else (First and then not Info.Reset_Dict) then
            raise Bad;
         end if;
         Hi := Take;
         Lo := Take;
         if Info.Kind = Uncompressed then
            Length := Uncompressed_Size (Hi, Lo);
            N := Length;
         else
            Length := Compressed_Unpacked_Size (Control, Hi, Lo);
            Hi := Take;
            Lo := Take;
            N := Packed_Size (Hi, Lo) + Boolean'Pos (Info.Need_Props);
         end if;
         if Length > Dest'Length - Used then
            raise Limit;
         elsif N > Src'Length - Pos then
            raise Truncated;
         end if;
         LZMA2_Decoder.Decode_Chunk (Ctx, Info, Src (Pos + 1 .. Pos + N), Dest, Used, Length, Window, Status);
         exit when Status /= Ok;
         Pos := Pos + N;
         First := False;
      end loop;
   end Decode;

   procedure Compress (Data : Byte_Array; Chain : XZ_Filter_Array) is
      Start : constant Natural := Pos;
      procedure Header is
      begin
         Transfer ([0, Byte (Chain'Length)]);
         for F of Chain loop
            Transfer ([3 + XZ_Filter_Kind'Pos (F.Kind)]);
            if F.Kind = XZ_Delta then
               Transfer ([1, Byte (F.Distance - 1)]);
            elsif F.Start_Offset /= 0 then
               Transfer ([4]);
               Word (U64 (F.Start_Offset));
            else
               Transfer ([0]);
            end if;
         end loop;
         Transfer ([33, 1, Prop]);
         Pad;
         Dest (Start + 1) := Byte ((Pos - Start) / 4);
         CRC (Start + 1);
      end Header;
   begin
      if not Raw then
         Header;
      end if;
      if Chain'Length = 0 then
         XZ_Pack (Data, Work, Options, Tuning, Transfer'Access, Base, Tick'Access, Dictionary, Prefix);
      else
         --  The final Data'Length bytes follow the aligned model and link
         --  area. Each block reuses them after its output has been written.
         declare
            Copy : Byte_Array renames Arena (Arena'Last - Data'Length + 1 .. Arena'Last);
         begin
            Copy := Data;
            XZ_Convert (Copy, Chain, True);
            XZ_Pack (Copy, Work, Options, Tuning, Transfer'Access, Base, Tick'Access, Dictionary);
         end;
      end if;
      if not Raw then
         Pad;
         Block_Check (Data);
      end if;
      Used := Used + Data'Length;
   end Compress;

   procedure Expand is
      Info : XZ_Block_Metadata;
      Packed, Plain : U64;
      Header : Natural;
      Before : constant Natural := Used;
      Start : Natural := Pos;
   begin
      if not Raw then
         Header := 4 * Natural (Src (Pos + 1));
         if Header + 4 > Src'Length - Pos then
            raise Truncated;
         end if;
         Pos := Pos + Header;
         CRC (Start + 1);
         declare
            B : constant Byte_Array (1 .. Header) with Import, Address => Src (Start + 1)'Address;
         begin
            Parse_XZ_Header (B, Info, Packed, Plain, Status);
         end;
         if Status /= Ok then
            return;
         end if;
         if Plain /= U64'Last and then Plain > U64 (Dest'Length - Used) then
            raise Limit;
         end if;
         Window := Natural (U64'Min (Info.Dictionary_Bytes, U64 (Natural'Last)));
         Start := Pos;
      end if;
      Decode;
      if Status /= Ok or else Raw then
         return;
      end if;
      if (Packed /= U64'Last and then Packed /= U64 (Pos - Start))
        or else (Plain /= U64'Last and then Plain /= U64 (Used - Before))
      then
         raise Bad;
      end if;
      Pad;
      XZ_Convert (Dest (Before + 1 .. Used), Info.Filters (1 .. Info.Filter_Count), False);
      Block_Check (Dest (Before + 1 .. Used));
   end Expand;

   --  Rewalk chunk headers to generate or validate index fields in constant
   --  space. Payloads and checks are skipped, never decoded a second time.
   procedure Finish_Index (Data : Byte_Array; Blocks : Natural) is
      Start : constant Natural := Pos;
      Cursor : Natural := Data'First;
      Size : Natural;
      Local : Status_Code;
   begin
      Transfer ([0]);
      Field (Blocks);
      for J in 1 .. Blocks loop
         declare
            Scan : XZ_Scan_State;
            Need : Natural;
         begin
            Poll;
            XZ_Measure (Data (Cursor .. Data'Last), Id, Natural'Last, Scan, Need, Local);
            if Need /= 0 or else Local /= Ok then
               raise Bad;
            end if;
            Field (Scan.Unpadded);
            Field (Scan.Plain);
            Cursor := Cursor + (Scan.Unpadded + 3) / 4 * 4;
         end;
      end loop;
      if Cursor /= Data'Last + 1 then
         raise Bad;
      end if;
      Pad;
      Size := (Pos - Start) / 4;
      CRC (Start + 1);
      declare
         Footer : Byte_Array (1 .. 6) := [0, 0, 0, 0, 0, Id];
      begin
         for J in 1 .. 4 loop
            Footer (J) := Byte (Size mod 256);
            Size := Size / 256;
         end loop;
         Word (U64 (Compute_XZ_CRC32 (Footer)));
         Transfer (Footer);
         Transfer ([89, 90]);
      end;
   end Finish_Index;

   Blocks, Start : Natural;
   Scratch_Input : constant Natural :=
     (if Raw then Input'Length else Natural'Min (Input'Length, Block_Bytes));
begin
   Written := 0;
   Status := Ok;
   Poll;
   if U64 (Arena'Length) < XZ_Arena_Size
     (Encoding, Scratch_Input, Options, Tuning.Finder, Filters'Length /= 0 or else Tuning.Auto_Filter)
     or else LZMA2_Decoder.Context'Alignment > 16
   then
      raise Limit;
   elsif (Raw and then (Filters'Length /= 0 or else Tuning.Auto_Filter))
     or else (Encoding and then (Tuning.LC + Tuning.LP > 4 or else Filters'Length > 3 or else
        (for some F of Filters => not Valid_XZ_Offset (F))))
   then
      raise Unsupported;
   end if;
   if Raw or else Block_Only then
      if Encoding then
         Compress (Src, []);
      else
         Expand;
      end if;
   else
      loop
         Transfer (XZ_Magic);
         if not Encoding then
            if Src'Length - Pos < 6 then
               raise Truncated;
            end if;
            Id := Src (Pos + 2);
            if Id not in 0 | 1 | 4 | 10 then
               raise Unsupported;
            end if;
         end if;
         Transfer ([0, Id]);
         CRC (Pos - 1);
         Start := Pos;
         Blocks := 0;
         if Encoding then
            loop
               declare
                  N : constant Natural := Natural'Min (Block_Bytes, Src'Length - Used);
                  B : Byte_Array renames Src (Used + 1 .. Used + N);
               begin
                  if Tuning.Auto_Filter and then Filters'Length = 0 then
                     Compress (B, Suggested_Filter (B));
                  else
                     Compress (B, Filters);
                  end if;
               end;
               Blocks := Blocks + 1;
               exit when Used = Src'Length;
            end loop;
            Finish_Index (Dest (Start + 1 .. Pos), Blocks);
            exit;
         end if;
         while Pos < Src'Length and then Src (Pos + 1) /= 0 loop
            Expand;
            if Status /= Ok then
               return;
            end if;
            Blocks := Blocks + 1;
         end loop;
         Finish_Index (Src (Start + 1 .. Pos), Blocks);
         while Pos < Src'Length and then Src (Pos + 1) = 0 loop
            Transfer ([0, 0, 0, 0]);
         end loop;
         exit when Pos = Src'Length;
      end loop;
   end if;
   if Status /= Ok then
      return;
   elsif not Encoding and then Pos /= Src'Length then
      raise Bad;
   end if;
   Poll;
   Written := (if Encoding then Pos else Used);
exception
   when XZ_Interrupted => Status := Cancelled;
   when Bad | Constraint_Error => Status := Invalid_Header;
   when Unsupported => Status := Unsupported_Method;
   when Corrupt => Status := Invalid_Checksum;
   when Limit | Storage_Error => Status := Insufficient_Memory;
   when Truncated => Status := Unexpected_End_Of_Input;
end XZ_Buffer_Code;
