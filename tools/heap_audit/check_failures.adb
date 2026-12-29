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
   Sweep_XZ;
end Check_Failures;
