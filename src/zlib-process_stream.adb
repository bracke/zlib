separate (Zlib)
procedure Process_Stream
     (Format : Stream_Format; Encoding : Boolean;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Limits : Codec_Limits; Usage : out Codec_Usage; Status : out Status_Code;
      Workers : Compression_Workers := 1; Options : LZ4_Options := (others => <>);
      Brotli_Window : Brotli_Window_Log := 16; Cancel : access function return Boolean := null;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>))
is
   subtype U64 is Interfaces.Unsigned_64;
   MiB : constant := 1_048_576;
   Output_Limit : constant U64 := Limits.Max_Output_Bytes;
   Block_Limit : constant U64 := U64'Min (U64 (Limits.Max_Block_Bytes), Output_Limit);
   Index_Limit : constant Natural := Natural (U64'Min (Limits.Max_Input_Bytes, U64 (Limits.Max_Index_Bytes)));
   Jobs : constant U64 :=
     (if not Encoding or else Format = Brotli_Stream or else (Format = LZ4_Frame and then Options.Linked_Blocks)
      then 1 else U64 (Workers));
   --  Conservative upper bounds include transient vector growth and staging.
   Reservation : constant U64 :=
     (if Encoding then MiB + Jobs *
        (case Format is
            when LZ4_Frame => 2 * MiB,
            when Brotli_Stream => 2 * MiB + 2 ** Brotli_Window,
            when BZip2_Stream => 6 * MiB,
            when XZ_Stream => XZ_Job_Memory
              (XZ_Block_Bytes, XZ_Planned_Finder (Profile, Tuning.Finder)))
      else
        (case Format is
            when LZ4_Frame => 16 * MiB,
            when Brotli_Stream => 4 * MiB + 2 * U64'Min (16 * MiB, Limits.Max_Output_Bytes),
            when BZip2_Stream => 5 * MiB,
            when XZ_Stream => XZ_Reservation (Block_Limit, Index_Limit, Workers)));
   Stopped : exception;
   Reason : Status_Code := Ok;
   Interrupted : Boolean := False;
   Delivered : U64;
   procedure Stop (Why : Status_Code) is
   begin
      Interrupted := True;
      Reason := Why;
      raise Stopped;
   end Stop;
   procedure Poll is
   begin
      if (Cancel /= null and then Cancel.all)
        or else (Progress /= null and then not Progress (Usage.Input_Bytes, Usage.Output_Bytes))
      then
         Stop (Cancelled);
      end if;
   end Poll;
   procedure Supply (B : out Byte_Array; Count : out Natural) is
      Left : constant U64 := Limits.Max_Input_Bytes - Usage.Input_Bytes;
      Room : constant Natural := (if Left >= U64 (B'Length) then B'Length else Natural (Left) + 1);
   begin
      Poll;
      Read (B (B'First .. B'First + Room - 1), Count);
      if Count > Room then
         Stop (Input_File_Error);
      elsif U64 (Count) > Left then
         Stop (Insufficient_Memory);
      end if;
      Usage.Input_Bytes := Usage.Input_Bytes + U64 (Count);
   end Supply;
   procedure Send (B : Byte_Array) is
      Continue : Boolean := True;
   begin
      Poll;
      if U64 (B'Length) > Limits.Max_Output_Bytes - Usage.Output_Bytes then
         Stop (Insufficient_Memory);
      elsif B'Length > 0 then
         Consumer (B, Continue);
         Usage.Output_Bytes := Usage.Output_Bytes + U64 (B'Length);
         if not Continue then
            Stop (Ok);
         end if;
      end if;
   end Send;
   procedure Receive (B : Byte_Array; Continue : in out Boolean) is
   begin
      Send (B);
      Continue := True;
   end Receive;
begin
   Usage := (others => <>);
   if Format /= LZ4_Frame and then (Preset'Length /= 0 or else Dictionary_ID /= 0) then
      Status := Unsupported_Preset_Dictionary;
      return;
   end if;
   if Reservation > Limits.Max_Memory_Bytes then
      Status := Insufficient_Memory;
      return;
   end if;
   Usage.Reserved_Bytes := Reservation;
   Usage.Peak_Reserved_Bytes := Reservation;
   begin
      if Encoding then
         Compress_Stream
           (Format, Supply'Access, Send'Access, Status, Workers, Options, Brotli_Window, Preset, Dictionary_ID,
            XZ_Settings, XZ_Block_Bytes, Tuning, Filters, Check, Store_Sizes, Profile => Profile);
      else
         case Format is
            when LZ4_Frame =>
               LZ4_Decoder.Decode_Wide_Stream
                 (Supply'Access, Receive'Access, Output_Limit, Delivered, Status, Preset, Dictionary_ID);
            when Brotli_Stream =>
               Brotli_Decoder.Decode_Wide_Stream (Supply'Access, Receive'Access, Output_Limit, Delivered, Status);
            when BZip2_Stream =>
               BZip2_Decoder.Decode_Wide_Stream (Supply'Access, Receive'Access, Output_Limit, Delivered, Status);
            when XZ_Stream =>
               XZ_Wide_Stream
                 (Supply'Access, Receive'Access, Output_Limit, Delivered, Status, Block_Limit, Index_Limit,
                  Workers => Workers);
         end case;
      end if;
      Poll;
   exception
      when Stopped => Status := Reason;
      when Storage_Error => Status := Insufficient_Memory;
   end;
   if Interrupted then
      Status := Reason;
   end if;
   Usage.Reserved_Bytes := 0;
end Process_Stream;
