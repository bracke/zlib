with GNAT.OS_Lib;
with Interfaces;
with Ada.Command_Line;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with Zlib;
with Zlib_Tool_Support;

procedure Zstd_File is
   package CLI renames Ada.Command_Line;
   use type Zlib.Status_Code;
   package IO renames Ada.Streams.Stream_IO;

   function Load (N : Positive) return Zlib.Byte_Array is
      File : IO.File_Type;
   begin
      if N > CLI.Argument_Count then
         return [1 .. 0 => 0];
      end if;
      IO.Open (File, IO.In_File, CLI.Argument (N));
      return Result : Zlib.Byte_Array (1 .. Natural (IO.Size (File))) do
         Zlib.Byte_Array'Read (IO.Stream (File), Result);
      end return;
   end Load;

   procedure Workspace_Encode (Input : Zlib.Byte_Array; Status : out Zlib.Status_Code) is
      Space : Zlib.Zstd_Workspace;
      type Buffer is access Zlib.Byte_Array;
      Output : constant Buffer := new Zlib.Byte_Array (1 .. Natural (Zlib.Zstd_Compress_Bound (Input'Length)));
      Count : Natural;
   begin
      if CLI.Argument (1) = "arena" then
         declare
            Arena : Zlib.Byte_Array (1 .. 131_072);
         begin
            Zlib.Zstd_Compress_Arena (Input, Output.all, Arena, Count, Status);
         end;
      else
         Zlib.Zstd_Prepare (Space, 131_072);
         Zlib.Zstd_Compress_Into (Space, Input, Output.all, Count, Status);
      end if;
      if Status = Zlib.Ok then
         Zlib_Tool_Support.Write_File (CLI.Argument (3), Output (1 .. Count), Status);
      end if;
   end Workspace_Encode;

   procedure Decode
     (Dictionary : Zlib.Byte_Array; Status : out Zlib.Status_Code; Workers : Zlib.Zstd_Workers := 1) is
      File : IO.File_Type;
      Size : Interfaces.Unsigned_64;

      procedure Write (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
         pragma Unreferenced (Continue);
         --  Borrow the callback buffer for one synchronous block write.
         pragma Compile_Time_Error
           (Zlib.Byte_Array'Component_Size /= Ada.Streams.Stream_Element_Array'Component_Size
            or else Zlib.Byte_Array'Alignment < Ada.Streams.Stream_Element_Array'Alignment,
            "incompatible byte and stream element arrays");
         Data : constant Ada.Streams.Stream_Element_Array (1 .. Bytes'Length)
           with Import, Address => Bytes'Address;
      begin
         IO.Write (File, Data);
      end Write;
   begin
      IO.Create (File, IO.Out_File, CLI.Argument (3));
      Zlib.Zstd_File_To_Consumer_64
        (CLI.Argument (2), Interfaces.Unsigned_64'Last, Write'Access, Size, Status,
         Max_Output_Bytes => 268_435_456, Dictionary => Dictionary,
         Options => (Stream_Workers => Workers, others => <>));
      if Status = Zlib.Ok then
         IO.Close (File);
      else
         IO.Delete (File);
      end if;
   end Decode;
begin
   CLI.Set_Exit_Status (CLI.Failure);
   if CLI.Argument_Count not in 3 .. 5
     or else CLI.Argument (1) not in "train" | "encode" | "decode" | "seekable" | "single" | "workspace"
       | "level" | "workers" | "range" | "parallel" | "arena"
     or else (CLI.Argument (1) = "range" and then CLI.Argument_Count /= 5)
     or else (CLI.Argument_Count = 5 and then CLI.Argument (1) not in "range" | "level")
     or else (CLI.Argument (1) in "train" | "workspace" | "arena" and then CLI.Argument_Count /= 3)
     or else (CLI.Argument (1) = "level" and then CLI.Argument_Count < 4)
     or else (CLI.Argument (1) = "workers" and then CLI.Argument_Count /= 4)
   then
      Ada.Text_IO.Put_Line ("usage: zstd_file encode|decode|seekable|single|parallel INPUT NEW_OUTPUT [DICTIONARY]");
      Ada.Text_IO.Put_Line ("       zstd_file range INPUT NEW_OUTPUT OFFSET LENGTH");
      Ada.Text_IO.Put_Line ("       zstd_file train|workspace|arena INPUT NEW_OUTPUT");
      Ada.Text_IO.Put_Line ("       zstd_file workers INPUT NEW_OUTPUT COUNT");
      Ada.Text_IO.Put_Line ("       zstd_file level INPUT NEW_OUTPUT LEVEL [WINDOW_LOG]");
      return;
   end if;
   if Ada.Directories.Exists (CLI.Argument (3)) then
      Ada.Text_IO.Put_Line ("Choose a new output file");
      return;
   end if;
   declare
      Status : Zlib.Status_Code;
   begin
      if CLI.Argument (1) in "encode" | "seekable" | "single" then
         Zlib.Zstd_File_64
           (CLI.Argument (2), CLI.Argument (3), Interfaces.Unsigned_64'Last, Status,
            Dictionary => Load (4), Seekable => CLI.Argument (1) = "seekable", Workers => 2,
            Options => (Single_Frame => CLI.Argument (1) = "single", others => <>));
      elsif CLI.Argument (1) in "workspace" | "arena" then
         Workspace_Encode (Load (2), Status);
      elsif CLI.Argument (1) = "level" then
         Zlib.Zstd_File_64
           (CLI.Argument (2), CLI.Argument (3), Interfaces.Unsigned_64'Last, Status,
            Level => Zlib.Zstd_Level'Value (CLI.Argument (4)),
            Options => (Window_Log => (if CLI.Argument_Count = 5 then Positive'Value (CLI.Argument (5)) else 20),
                        others => <>));
      elsif CLI.Argument (1) = "range" then
         declare
            Data : constant Zlib.Byte_Array := Zlib.Zstd_Read_File_Range
              (CLI.Argument (2), Interfaces.Unsigned_64'Value (CLI.Argument (4)), Natural'Value (CLI.Argument (5)),
               Status);
         begin
            if Status = Zlib.Ok then
               Zlib_Tool_Support.Write_File (CLI.Argument (3), Data, Status);
            end if;
         end;
      elsif CLI.Argument (1) in "decode" | "parallel" then
         Decode (Load (4), Status, (if CLI.Argument (1) = "parallel" then 3 else 1));
      elsif CLI.Argument (1) = "workers" then
         Decode ([], Status, Zlib.Zstd_Workers'Value (CLI.Argument (4)));
      else
         declare
            Result : constant Zlib.Byte_Array := Zlib.Zstd_Train_Dictionary (Load (2), 16_384, Status);
         begin
            if Status = Zlib.Ok then
               Zlib_Tool_Support.Write_File (CLI.Argument (3), Result, Status);
            end if;
         end;
      end if;
      if Status /= Zlib.Ok then
         Ada.Text_IO.Put_Line (Status'Image);
         return;
      end if;
   end;
   --  All operations are synchronous. Files have been closed and staged
   --  output committed, and the worker scopes have completed. Exit here
   --  to avoid the tasking runtime's fixed shutdown sleep in this CLI.
   GNAT.OS_Lib.OS_Exit (0);
end Zstd_File;
