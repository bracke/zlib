with Ada.Command_Line;
with Ada.Text_IO;
with Zlib;

procedure Codec_Writers is
   use type Zlib.Status_Code;
   use type Zlib.Stream_Format;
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
                                     Check => Zlib.XZ_SHA256);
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
            Part : constant Zlib.Byte_Array :=
              Zlib.XZ_Read_Range (Pair, 510, 4, Status, Workers => 2,
                                  Max_Block_Bytes => Plain'Length, Max_Memory_Bytes => 4_194_304);
         begin
            if Status /= Zlib.Ok or else Part /= Plain (511 .. 512) & Plain (1 .. 2) then
               raise Program_Error with "XZ range failed";
            end if;
         end;
      end if;
   end Roundtrip;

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
      if Status /= Zlib.Ok or else Natural (Usage.Output_Bytes) /= Received or else Received = 0 then
         raise Program_Error with "bounded compression failed";
      end if;
   end Check_Budget;
begin
   Check_Budget;
   for Format in Zlib.Stream_Format loop
      Roundtrip (Format);
   end loop;
   Ada.Text_IO.Put_Line ("All four round trips passed.");
exception
   when others =>
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "Codec round trip failed.");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Codec_Writers;
