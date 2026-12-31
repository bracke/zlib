with Ada.Command_Line;
with Ada.Text_IO;
with Interfaces;
with Zlib;

procedure Codec_Writers is
   use type Zlib.Status_Code;
   use type Zlib.Stream_Format;
   use type Zlib.XZ_Step_State;
   use type Zlib.Byte_Array;
   Demo_Password : constant String := "example only";
   Plain : constant Zlib.Byte_Array (1 .. 512) := [others => 65];

   procedure Verify (Image : Zlib.Byte_Array; Format : Zlib.Stream_Format) is
      Status : Zlib.Status_Code;
      function Make_Back return Zlib.Byte_Array is
      begin
         case Format is
            when Zlib.LZ4_Frame => return Zlib.LZ4 (Image, Status, Plain'Length, Preset => [65], Dictionary_ID => 42);
            when Zlib.Brotli_Stream => return Zlib.Brotli (Image, Status, Plain'Length);
            when Zlib.XZ_Stream => return Zlib.XZ (Image, Plain'Length, Status);
            when Zlib.BZip2_Stream =>
               return Zlib.Extract_ZIP_External_Entry (Image, "example", Demo_Password, Status);
         end case;
      end Make_Back;
      Back : constant Zlib.Byte_Array := Make_Back;
   begin
      if Status /= Zlib.Ok or else Back /= Plain then
         raise Program_Error with Format'Image & " decode failed";
      end if;
   end Verify;

   XZ_State : Zlib.XZ_Workspace;

   procedure Roundtrip (Format : Zlib.Stream_Format) is
      Status : Zlib.Status_Code;
      function Make_Image return Zlib.Byte_Array is
      begin
         case Format is
            when Zlib.LZ4_Frame => return Zlib.LZ4_Compress (Plain, Status, Preset => [65], Dictionary_ID => 42);
            when Zlib.Brotli_Stream => return Zlib.Brotli_Compress (Plain, Status);
            when Zlib.XZ_Stream =>
               return Zlib.XZ_LZMA2 (Plain, XZ_State, Status, (Level => 7, Dictionary_Log => 18),
                                     Check => Zlib.XZ_SHA256,
                                     Tuning => (Finder => Zlib.Binary_Tree, others => <>),
                                     Profile => (Dictionary_Bytes => 98_304, Adaptive_Properties => True,
                                                 others => <>));
            when Zlib.BZip2_Stream =>
               return Zlib.ZIP (Plain, "example", Zlib.ZIP_BZip2, Status, Password => Demo_Password);
         end case;
      end Make_Image;
      Image : constant Zlib.Byte_Array := Make_Image;
   begin
      if Status /= Zlib.Ok then
         raise Program_Error with Format'Image & " encode failed";
      end if;
      Verify (Image, Format);
      if Format = Zlib.XZ_Stream then
         declare
            Pair : constant Zlib.Byte_Array := Image & Image;
            Index : aliased Zlib.XZ_Seek_Index;
            Output : Zlib.Byte_Array (1 .. 4);
            Written : Natural;
            Part : constant Zlib.Byte_Array :=
              Zlib.XZ_Read_Range (Pair, 510, 4, Status, Workers => 2,
                                  Max_Block_Bytes => Plain'Length, Max_Memory_Bytes => 4_194_304);
         begin
            if Status /= Zlib.Ok or else Part /= Plain (511 .. 512) & Plain (1 .. 2) then
               raise Program_Error with "XZ range failed";
            end if;
            declare
               Options : Zlib.XZ_Options;
               Tuning : Zlib.XZ_Tuning;
               Chain : Zlib.XZ_Block_Metadata;
               Rate : Interfaces.Unsigned_64;
            begin
               Zlib.XZ_Optimize (Plain, 1_000_000, 4_194_304, Options, Tuning, Chain, Rate, Status);
               if Status /= Zlib.Ok then
                  raise Program_Error with "XZ trial failed";
               end if;
               declare
                  Tuned : constant Zlib.Byte_Array := Zlib.XZ_LZMA2
                    (Plain, XZ_State, Status, Options, Chain.Filters (1 .. Chain.Filter_Count), Tuning => Tuning);
               begin
                  if Status /= Zlib.Ok then
                     raise Program_Error with "XZ tuned compression failed";
                  end if;
                  Verify (Tuned, Format);
               end;
            end;
            Zlib.XZ_Open_Index (Index, Pair, Status, Max_Memory_Bytes => 4_194_304);
            if Status /= Zlib.Ok then
               raise Program_Error with "XZ index failed";
            end if;
            Zlib.XZ_Set_Cache (Index, 1_024, Zlib.Least_Recently_Used);
            declare
               Request : Zlib.XZ_Prefetch_Request (Index'Access);
               Prefetched : Zlib.Status_Code;
            begin
               Request.Start (1, 2, Workers => 2);
               Zlib.XZ_Read_Shared (Index, 510, Output, Written, Status, Read_Ahead => Zlib.XZ_Auto_Read_Ahead);
               Request.Wait (Prefetched);
               if Prefetched /= Zlib.Ok then
                  raise Program_Error with "XZ prefetch " & Prefetched'Image;
               end if;
            end;
            if Status /= Zlib.Ok or else Written /= Output'Length or else Output /= Part then
               raise Program_Error with "XZ buffered read failed";
            end if;
            Zlib.XZ_Verify_Block (Index, 2, Status);
            if Status /= Zlib.Ok then
               raise Program_Error with "XZ block verification failed";
            end if;
            declare
               Filter : Zlib.XZ_Filter_State;
               Workspace : Zlib.XZ_Decoder_Workspace;
               Result : Zlib.XZ_Step_State;
               Used, Cursor, Received : Natural := 0;
               Fragment : Zlib.Byte_Array (1 .. 13);
            begin
               Zlib.XZ_Filter_Start (Filter, False, Plain'Length, Max_Output_Bytes => Plain'Length);
               loop
                  Zlib.XZ_Decode_Step (Filter, Image (Image'First + Cursor .. Image'Last), Fragment, Workspace,
                                       Used, Written, Result, Status, Finish => True);
                  if Status /= Zlib.Ok
                    or else Fragment (1 .. Written) /= Plain (1 + Received .. Received + Written)
                  then
                     raise Program_Error with "XZ step failed";
                  end if;
                  Cursor := Cursor + Used;
                  Received := Received + Written;
                  exit when Result = Zlib.Stream_Done;
               end loop;
               if Received /= Plain'Length or else Cursor /= Image'Length then
                  raise Program_Error with "incomplete XZ decode";
               end if;
            end;
         end;
      end if;
   end Roundtrip;

   procedure Check_XZ_Session is
      Encoder, Decoder : Zlib.XZ_Session;
      Received : Natural := 0;
      procedure Compare (Data : Zlib.Byte_Array) is
      begin
         if Data /= Plain (1 + Received .. Received + Data'Length) then
            raise Program_Error with "XZ session mismatch";
         end if;
         Received := Received + Data'Length;
      end Compare;
      procedure Deliver (Image : Zlib.Byte_Array) is
      begin
         Zlib.XZ_Update (Decoder, Image, Compare'Access);
      end Deliver;
   begin
      Zlib.XZ_Start (Encoder, True, Check => Zlib.XZ_CRC64, Single_Stream => True,
                     Store_Sizes => True, Spill_Threshold => 4, Padding_Bytes => 8,
                     Workers => 2, Adaptive_Workers => True,
                     Target_Rate => 1_000_000, Trial_Budget => 4_194_304);
      Zlib.XZ_Start (Decoder, False, Max_Output_Bytes => Plain'Length);
      Zlib.XZ_Update (Encoder, Plain (1 .. 100), Deliver'Access);
      Zlib.XZ_Flush (Encoder, Deliver'Access);
      Zlib.XZ_Set_Tuning (Encoder, (Level => 5, Dictionary_Log => 16), (others => <>));
      Zlib.XZ_Set_Filters (Encoder, [(Zlib.XZ_Delta, 1, 0)]);
      Zlib.XZ_Update (Encoder, Plain (101 .. Plain'Last), Deliver'Access);
      Zlib.XZ_End_Stream (Encoder, Deliver'Access);
      Zlib.XZ_Finish (Encoder, Deliver'Access);
      Zlib.XZ_Finish (Decoder, Compare'Access);
      if Received /= Plain'Length then
         raise Program_Error with "incomplete XZ session";
      end if;
   end Check_XZ_Session;

   procedure Check_Budget is
      Cursor, Received : Natural := 0;
      Usage : Zlib.Codec_Usage;
      Status : Zlib.Status_Code;
      procedure Read (B : out Zlib.Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (B'Length, Plain'Length - Cursor);
         B (B'First .. B'First + Count - 1) := Plain (Cursor + 1 .. Cursor + Count);
         Cursor := Cursor + Count;
      end Read;
      procedure Consume (B : Zlib.Byte_Array; Continue : in out Boolean) is
      begin
         Received := Received + B'Length;
         Continue := True;
      end Consume;
   begin
      Zlib.Process_Stream
        (Zlib.Brotli_Stream, True, Read'Access, Consume'Access,
         (Max_Input_Bytes => Plain'Length, Max_Output_Bytes => 1_024, Max_Memory_Bytes => 8_388_608,
          others => <>), Usage, Status, Brotli_Window => 12);
      if Status /= Zlib.Ok or else Natural (Usage.Input_Bytes) /= Plain'Length
        or else Natural (Usage.Output_Bytes) /= Received or else Received = 0
      then
         raise Program_Error with "bounded compression failed";
      end if;
   end Check_Budget;
begin
   Check_Budget;
   Check_XZ_Session;
   for Format in Zlib.Stream_Format loop
      Roundtrip (Format);
   end loop;
   Ada.Text_IO.Put_Line ("All four round trips passed.");
exception
   when others =>
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "Codec round trip failed.");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Codec_Writers;
