with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with Interfaces;
with Zlib;

procedure Zstd_Stream is
   package CLI renames Ada.Command_Line;
   package IO renames Ada.Streams.Stream_IO;
   use type Ada.Streams.Stream_Element_Offset;
   use type Zlib.Byte;
   use type Zlib.Status_Code;

   Plain : IO.File_Type;
   Size : Interfaces.Unsigned_64;
   Status : Zlib.Status_Code;

   procedure Compare (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
      pragma Unreferenced (Continue);
      Data : Ada.Streams.Stream_Element_Array (1 .. Bytes'Length);
      Last : Ada.Streams.Stream_Element_Offset;
   begin
      IO.Read (Plain, Data, Last);
      if Last /= Data'Last then
         raise Zlib.Zlib_Error with "decoded size exceeds source size";
      end if;
      for I in Data'Range loop
         if Bytes (Bytes'First + Natural (I) - 1) /= Zlib.Byte (Data (I)) then
            raise Zlib.Zlib_Error with "decoded data differs";
         end if;
      end loop;
   end Compare;
begin
   CLI.Set_Exit_Status (CLI.Failure);
   if CLI.Argument_Count /= 3 or else CLI.Argument (1) not in "compress" | "verify" then
      Ada.Text_IO.Put_Line ("usage: zstd_stream compress|verify plain-file compressed.zst");
      return;
   end if;

   if CLI.Argument (1) = "compress" then
      if Ada.Directories.Exists (CLI.Argument (3)) then
         Ada.Text_IO.Put_Line ("Choose a new output file");
         return;
      end if;
      Zlib.Zstd_File_64 (CLI.Argument (2), CLI.Argument (3), Interfaces.Unsigned_64'Last, Status, Workers => 2);
      if Status /= Zlib.Ok then
         Ada.Text_IO.Put_Line ("Compression failed with " & Status'Image);
         return;
      end if;
   end if;

   IO.Open (Plain, IO.In_File, CLI.Argument (2));
   Zlib.Zstd_File_To_Consumer_64
     (CLI.Argument (3), Interfaces.Unsigned_64'Last, Compare'Access, Size, Status,
      Options => (Stream_Workers => 2, others => <>));
   if Status /= Zlib.Ok or else not IO.End_Of_File (Plain) then
      Ada.Text_IO.Put_Line ("Verification failed after" & Size'Image & " bytes with status " & Status'Image);
      return;
   end if;
   IO.Close (Plain);
   Ada.Text_IO.Put_Line ("Verified" & Size'Image & " bytes");
   CLI.Set_Exit_Status (CLI.Success);
exception
   when others =>
      Ada.Text_IO.Put_Line ("Zstandard file operation failed");
      CLI.Set_Exit_Status (CLI.Failure);
end Zstd_Stream;
