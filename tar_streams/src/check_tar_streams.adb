with Tarlib.Inputs;
with Tarlib.Outputs;
with Zlib;
with Ada.Command_Line;
with Ada.Streams;
with Tarlib.Errors;
with Tarlib.Files;
with Tarlib.Readers;
with Tarlib.Writers;
with Tar_Streams;

procedure Check_Tar_Streams is
   use Tarlib.Errors;
   use type Tarlib.Byte_Count;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   Result : Status;
   Repeats : constant := 257;
   Payload : constant Ada.Streams.Stream_Element_Array (1 .. 512) := [others => 65];

   procedure Check is
   begin
      if not Is_Success (Result) then
         raise Program_Error with Result.Code'Image;
      end if;
   end Check;
   type Memory is new Tarlib.Inputs.Input_Source and Tarlib.Outputs.Output_Sink with record
      Image : Ada.Streams.Stream_Element_Array (1 .. 8_192);
      Used, Position : Ada.Streams.Stream_Element_Offset := 0;
      Reject : Boolean := False;
   end record;

   overriding procedure Write
     (Sink : in out Memory; Data : Ada.Streams.Stream_Element_Array; Result : out Status);
   overriding procedure Read
     (Source : in out Memory; Data : out Ada.Streams.Stream_Element_Array;
      Last : out Ada.Streams.Stream_Element_Offset; Result : out Status);

   overriding procedure Write
     (Sink : in out Memory; Data : Ada.Streams.Stream_Element_Array; Result : out Status) is
   begin
      if Sink.Reject then
         Result := (Code => Output_Failure);
         return;
      end if;
      Sink.Image (Sink.Used + 1 .. Sink.Used + Data'Length) := Data;
      Sink.Used := Sink.Used + Data'Length;
      Result := OK;
   end Write;

   overriding procedure Read
     (Source : in out Memory; Data : out Ada.Streams.Stream_Element_Array;
      Last : out Ada.Streams.Stream_Element_Offset; Result : out Status)
   is
      Count : constant Ada.Streams.Stream_Element_Offset :=
        Ada.Streams.Stream_Element_Offset'Min (Source.Used - Source.Position,
          Ada.Streams.Stream_Element_Offset'Min (Data'Length, 3));
   begin
      Last := Data'First + Count - 1;
      Data (Data'First .. Last) := Source.Image (Source.Position + 1 .. Source.Position + Count);
      Source.Position := Source.Position + Count;
      Result := OK;
   end Read;

   procedure Check_Boundaries (Codec : Tar_Streams.Format; Empty : Boolean) is
      use type Zlib.Status_Code;
      Store : aliased Memory;
      Sink : aliased Tar_Streams.Sink (Store'Access, Codec);
      Writer : Tarlib.Writers.Writer;
      Name : constant String := "dir/" & String'(1 .. 99 => 'a');
   begin
      Tarlib.Writers.Initialize (Writer, Sink, Result);
      Check;
      if not Empty then
         Tarlib.Writers.Add_Directory (Writer, "dir", Result);
         Check;
         Tarlib.Writers.Begin_File (Writer, Name, 0, Result);
         Check;
         Tarlib.Writers.End_Entry (Writer, Result);
         Check;
      end if;
      Tarlib.Writers.Finish (Writer, Result);
      Check;
      Sink.Finish (Result);
      Check;
      declare
         Source : aliased Tar_Streams.Source (Store'Access, Codec);
         Reader : Tarlib.Readers.Reader;
         Info : Tarlib.Readers.Entry_Info;
         Found : Boolean;
      begin
         Tarlib.Readers.Initialize (Reader, Source, Result);
         Check;
         if not Empty then
            for I in 1 .. 2 loop
               Tarlib.Readers.Next_Entry (Reader, Info, Found, Result);
               Check;
               if not Found or else (I = 2 and then Tarlib.Readers.Path (Info) /= Name) then
                  raise Program_Error with "entry missing " & Codec'Image;
               end if;
               Tarlib.Readers.Skip_Entry (Reader, Result);
               Check;
            end loop;
         end if;
         Tarlib.Readers.Next_Entry (Reader, Info, Found, Result);
         Check;
         if Found then
            raise Program_Error;
         end if;
         Source.Finish (Result);
         Check;
      end;
      Store.Position := 0;
      Store.Used := Store.Used - 1;
      declare
         Source : Tar_Streams.Source (Store'Access, Codec);
      begin
         Source.Finish (Result);
         if Is_Success (Result) or else Source.Codec_Status = Zlib.Ok then
            raise Program_Error with "accepted truncated " & Codec'Image;
         end if;
      end;
      Store.Reject := True;
      declare
         Broken : Tar_Streams.Sink (Store'Access, Codec);
      begin
         Broken.Write (Payload, Result);
         if Is_Success (Result) then
            Broken.Finish (Result);
         end if;
         if Is_Success (Result) then
            raise Program_Error with "ignored write failure " & Codec'Image;
         end if;
      end;
   end Check_Boundaries;
begin
   for Codec in Tar_Streams.Format loop
      Check_Boundaries (Codec, True);
      Check_Boundaries (Codec, False);
      declare
         Path : constant String := Ada.Command_Line.Argument (1) & Codec'Image;
         Output : aliased Tarlib.Files.File_Output_Sink;
         Input : aliased Tarlib.Files.File_Input_Source;
         Sink : aliased Tar_Streams.Sink (Output'Access, Codec);
         Source : aliased Tar_Streams.Source (Input'Access, Codec);
         Writer : Tarlib.Writers.Writer;
         Reader : Tarlib.Readers.Reader;
         Info : Tarlib.Readers.Entry_Info;
         Found : Boolean;
         Back : Ada.Streams.Stream_Element_Array (Payload'Range);
         Last : Ada.Streams.Stream_Element_Offset;
      begin
         Tarlib.Files.Create_Write (Output, Path, Result);
         Check;
         Tarlib.Writers.Initialize (Writer, Sink, Result);
         Check;
         Tarlib.Writers.Begin_File (Writer, "test", Repeats * Payload'Length, Result);
         Check;
         for I in 1 .. Repeats loop
            Tarlib.Writers.Write (Writer, Payload, Result);
            Check;
         end loop;
         Tarlib.Writers.End_Entry (Writer, Result);
         Check;
         Tarlib.Writers.Finish (Writer, Result);
         Check;
         Sink.Finish (Result);
         Check;
         Tarlib.Files.Close (Output, Result);
         Check;
         Tarlib.Files.Open_Read (Input, Path, Result);
         Check;
         Tarlib.Readers.Initialize (Reader, Source, Result);
         Check;
         Tarlib.Readers.Next_Entry (Reader, Info, Found, Result);
         Check;
         if not Found or else Tarlib.Readers.Path (Info) /= "test" then
            raise Program_Error;
         end if;
         for I in 1 .. Repeats loop
            Tarlib.Readers.Read (Reader, Back, Last, Result);
            Check;
            if Last /= Back'Last or else Back /= Payload then
               raise Program_Error with "TAR payload mismatch";
            end if;
         end loop;
         Tarlib.Readers.Skip_Entry (Reader, Result);
         Check;
         Tarlib.Readers.Next_Entry (Reader, Info, Found, Result);
         Check;
         if Found then
            raise Program_Error;
         end if;
         Source.Finish (Result);
         Check;
         Tarlib.Files.Close (Input, Result);
         Check;
      end;
   end loop;
end Check_Tar_Streams;
