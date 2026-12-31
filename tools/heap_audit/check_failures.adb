with Zlib.Heap_Bytes;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Heap_Meter; use Heap_Meter;
with System;
with Zlib; use Zlib;

procedure Check_Failures is
   use type Bytes;
   function Allocate (Size : Bytes) return System.Address
     with Import, Convention => C, External_Name => "__gnat_malloc";
   function Resize (P : System.Address; Size : Bytes) return System.Address
     with Import, Convention => C, External_Name => "__gnat_realloc";
   procedure Release (P : System.Address)
     with Import, Convention => C, External_Name => "__gnat_free";
   Blocks : array (1 .. Capacity) of System.Address;
   Names : constant Text_Array := [To_Unbounded_String ("in")];
   Status : Status_Code;

   procedure Check_XZ_Arena is
      Plain : constant Byte_Array (1 .. 512) := [others => 7];
      Space : constant Heap_Bytes.Holder :=
        Heap_Bytes.Create
          (1, Natural (XZ_Arena_Size (True, Plain'Length, Finder => Binary_Tree, Filtered => True)) + 1);
      Pool : XZ_Worker_Pool;
      Jobs : XZ_Batch (1 .. 2) := [others => (256, 1_024, 0, Ok)];
      Filter : XZ_Filter_State;
      Result : XZ_Step_State;
      Scratch : constant Heap_Bytes.Holder :=
        Heap_Bytes.Create (1, Natural (XZ_Filter_Size (True, 128, 256, Tuning => (Finder => Full_Optimal,
                                                                                others => <>))));
      Used : Natural;
      Image : Byte_Array (1 .. 2_048);
      Back : Byte_Array (1 .. 1_024);
      N, M : Natural;
      Tuning : constant XZ_Tuning := (2, 2, 4, Binary_Tree, 64, 32, False);
   begin
      for Check in XZ_Check loop
         Start (0);
         XZ_Code_Into (True, Plain, Image, Space.Data (2 .. Space.Data'Last), N, Status,
                       Options => (9, 28), Tuning => Tuning, Check => Check, Block_Bytes => 128,
                       Filters => [(XZ_Delta, 2, 0), (XZ_X86, 1, 0)]);
         Stop;
         pragma Assert (Status = Ok and then Calls = 0 and then Live = 0, "XZ arena encode" & Calls'Image);
         Image (N + 1 .. N * 2) := Image (1 .. N);
         Start (0);
         XZ_Code_Into (False, Image (1 .. 2 * N), Back, Space.Data (2 .. Space.Data'Last), M, Status);
         Stop;
         pragma Assert (Status = Ok and then Calls = 0 and then Live = 0 and then M = 2 * Plain'Length
                        and then Back = Plain & Plain, "XZ arena decode" & Calls'Image);
      end loop;
      Start (0);
      XZ_Filter_Start (Filter, True, 128, 256, Tuning => (Finder => Full_Optimal, others => <>));
      XZ_Step (Filter, Plain, Image, Scratch.Data.all, Used, N, Result, Status, Finish => True);
      Stop;
      pragma Assert (Status = Ok and then Result = Stream_Done and then Used = Plain'Length
                     and then Calls = 0 and then Live = 0, "XZ step encode" & Calls'Image);
      Start (0);
      XZ_Filter_Start (Filter, False, 128, 256);
      XZ_Step (Filter, Image (1 .. N), Back, Scratch.Data.all, Used, M, Result, Status, Finish => True);
      Stop;
      pragma Assert (Status = Ok and then Result = Stream_Done and then Used = N and then M = Plain'Length
                     and then Back (1 .. M) = Plain and then Calls = 0 and then Live = 0,
                     "XZ step decode" & Calls'Image);
      XZ_Prepare (Pool, 2, Status);
      pragma Assert (Status = Ok);
      Start (0);
      XZ_Run_Batch (Pool, True, Jobs, Plain, Image, Scratch.Data.all, Status);
      Stop;
      pragma Assert (Status = Ok and then Calls = 0 and then Live = 0, "XZ pool encode" & Calls'Image);
      N := Jobs (1).Written;
      M := Jobs (2).Written;
      Image (N + 1 .. N + M) := Image (1_025 .. 1_024 + M);
      Jobs := [(N, 256, 0, Ok), (M, 256, 0, Ok)];
      Start (0);
      XZ_Run_Batch (Pool, False, Jobs, Image (1 .. N + M), Back, Scratch.Data.all, Status);
      Stop;
      pragma Assert (Status = Ok and then Calls = 0 and then Live = 0 and then Back (1 .. 512) = Plain,
                     "XZ pool decode" & Calls'Image);
      for Mode in 0 .. 2 loop
         for Encoding in reverse Boolean loop
            declare
               Split : constant Boolean := Mode = 1;
               Storage : constant Heap_Bytes.Holder :=
                 Heap_Bytes.Create
                   (1, Natural (XZ_Parallel_Size (Encoding, 2, 128, 256, Filtered => Split and Encoding)));
               Pos, Last : Natural := 0;
               procedure Feed (Data : out Byte_Array; Count : out Natural) is
               begin
                  Count := Natural'Min (Data'Length, (if Encoding then Plain'Length else N) - Pos);
                  Data (Data'First .. Data'First + Count - 1) :=
                    (if Encoding then Plain (Pos + 1 .. Pos + Count) else Image (Pos + 1 .. Pos + Count));
                  Pos := Pos + Count;
               end Feed;
               procedure Keep (Data : Byte_Array) is
               begin
                  if Encoding then
                     Image (Last + 1 .. Last + Data'Length) := Data;
                  else
                     Back (Last + 1 .. Last + Data'Length) := Data;
                  end if;
                  Last := Last + Data'Length;
               end Keep;
            begin
               Start (0);
               XZ_Parallel_Stream (Pool, Encoding, Feed'Access, Keep'Access, Storage.Data.all, 128, Status, 256,
                                   Filters => (if Encoding and Split then [(XZ_Delta, 2, 0)] else []),
                                   Blocks_Per_Stream => (if Encoding and Split then 3 else 0), Raw => Mode = 2);
               Stop;
               pragma Assert (Status = Ok and then Calls = 0 and then Live = 0,
                              "XZ parallel stream " & Encoding'Image & Status'Image & Calls'Image);
               if Encoding then
                  N := Last;
               elsif Mode = 2 then
                  pragma Assert (Last = Plain'Length and then Back (1 .. Last) = Plain);
               else
                  pragma Assert (Last = Plain'Length and then Back (1 .. Last) = Plain);
                  declare
                     Temporary : Byte_Array (1 .. Plain'Length);
                     Verified : constant Heap_Bytes.Holder :=
                       Heap_Bytes.Create (1, Natural (XZ_Filter_Size (False, 128, 256, Early_Output => True)));
                  begin
                     Last := 0;
                     Pos := 0;
                     Start (0);
                     XZ_Verified_Into (Feed'Access, Keep'Access, Temporary, Verified.Data.all, 128, Status, 256);
                     Stop;
                     pragma Assert (Status = Ok and then Calls = 0 and then Live = 0 and then Last = Plain'Length
                                    and then Back (1 .. Last) = Plain, "XZ verified buffers " & Status'Image);
                  end;
               end if;
            end;
         end loop;
      end loop;
      XZ_Release (Pool);
   end Check_XZ_Arena;

   procedure Sweep_XZ is
      Plain : constant Byte_Array (1 .. 512) := [others => 7];
      Image : constant Byte_Array := XZ_LZMA2 (Plain, Status);

      procedure Trial (Decode : Boolean; Failure : Natural) is
      begin
         Start (Failure);
         declare
            Space : XZ_Workspace;
            Data : constant Byte_Array :=
              (if Decode then XZ_Read_Range (Image, 0, Plain'Length, Status)
               else XZ_LZMA2 (Plain, Space, Status));
         begin
            pragma Assert (if Failure = 0 then Data = (if Decode then Plain else Image) else Data'Length = 0);
         end;
         Stop;
         pragma Assert
           (not Overflowed and then Live = 0 and then Refused = (Failure /= 0)
            and then Status = (if Failure = 0 then Ok else Insufficient_Memory),
            "XZ decode=" & Decode'Image & Failure'Image & " " & Status'Image & " live" & Live'Image);
      end Trial;
   begin
      pragma Assert (Status = Ok);
      for Decode in Boolean loop
         Trial (Decode, 0);
         for I in 1 .. Calls loop
            Trial (Decode, I);
         end loop;
      end loop;
   end Sweep_XZ;

   procedure Sweep_Writers is
      package D renames Ada.Directories;
      package IO renames Ada.Streams.Stream_IO;
      use type Ada.Streams.Stream_Element_Array, Ada.Streams.Stream_Element_Offset;
      Expected : constant Ada.Streams.Stream_Element_Array := [1, 2, 3, 4, 5];
      Actual : Ada.Streams.Stream_Element_Array (Expected'Range);
      Last : Ada.Streams.Stream_Element_Offset;
      Root : constant String := "archive-failure-test";
      Source : constant String := Root & "/source";
      Target : constant String := Root & "/output";
      Inputs : constant Text_Array := [To_Unbounded_String (Source)];
      File : IO.File_Type;
      Search : D.Search_Type;
      type Writer is (Stored, Deflated, Zip_Stored);

      procedure Run (Kind : Writer; Failure : Natural) is
      begin
         Start (Failure);
         case Kind is
            when Stored => Seven_Zip_Stored_Files (Inputs, Target, Names, Status);
            when Deflated => Seven_Zip_Deflate_Files (Inputs, Target, Names, Auto, Status);
            when Zip_Stored => ZIP_Files (Inputs, Target, Names, Status, [ZIP_Store]);
         end case;
         Stop;
         pragma Assert
           (not Overflowed and then Live = 0 and then Refused = (Failure /= 0)
            and then Status = (if Failure = 0 then Ok else Insufficient_Memory),
            Kind'Image & Failure'Image & " " & Status'Image & " live" & Live'Image);
         D.Start_Search (Search, Root, "*.zlib-partial-*");
         pragma Assert (not D.More_Entries (Search), Kind'Image & Failure'Image);
         D.End_Search (Search);
      end Run;
   begin
      D.Create_Directory (Root);
      IO.Create (File, IO.Out_File, Source);
      IO.Write (File, Expected);
      IO.Close (File);
      D.Copy_File (Source, Target);
      for Kind in Writer loop
         Run (Kind, 0);
         D.Delete_File (Target);
         D.Copy_File (Source, Target);
         for I in 1 .. Calls loop
            Run (Kind, I);
            IO.Open (File, IO.In_File, Target);
            IO.Read (File, Actual, Last);
            pragma Assert (Last = Expected'Last and then Actual = Expected and then IO.End_Of_File (File));
            IO.Close (File);
         end loop;
      end loop;
      D.Delete_File (Source);
      D.Delete_File (Target);
      D.Delete_Directory (Root);
   end Sweep_Writers;
begin
   --  Filling the table must leave the hook usable after it refuses a slot.
   Start (0);
   for P of Blocks loop
      P := Allocate (1);
   end loop;
   begin
      declare
         Extra : constant System.Address := Allocate (1);
      begin
         Release (Extra);
         raise Program_Error with "meter accepted an untracked allocation";
      end;
   exception
      when Storage_Error => null;
   end;
   pragma Assert (Overflowed and then Live = Capacity and then not Refused);
   for I in reverse Blocks'Range loop
      Release (Blocks (I));
   end loop;
   Stop;
   pragma Assert (Live = 0);

   Start (0);
   Blocks (1) := Allocate (2);
   pragma Assert (Live = 2 and then not Overflowed);
   Blocks (1) := Resize (Blocks (1), 8);
   pragma Assert (Live = 8);
   Release (Blocks (1));
   Stop;

   Start (2);
   Blocks (1) := Allocate (4);
   begin
      Blocks (1) := Resize (Blocks (1), 8);
      raise Program_Error with "injected resize succeeded";
   exception
      when Storage_Error => null;
   end;
   pragma Assert (Live = 4 and then Refused);
   Release (Blocks (1));
   Stop;
   pragma Assert (Live = 0);

   for I in 1 .. 4 loop
      Start (if I = 2 then 2 else 1);
      case I is
         when 1 | 2 => Split_ZIP_File ("source.zip", "dest.zip", 4096, Status);
         when 3 => Seven_Zip_Stored_Files (Names, "stored.7z", Names, Status);
         when others => Seven_Zip_Deflate_Files (Names, "compressed.7z", Names, Auto, Status);
      end case;
      Stop;
      pragma Assert (Refused and then Status = Insufficient_Memory and then Live = 0);
   end loop;
   Sweep_Writers;
   Check_XZ_Arena;
   Sweep_XZ;
end Check_Failures;
