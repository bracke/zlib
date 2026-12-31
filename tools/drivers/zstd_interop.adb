with Ada.Command_Line;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Text_IO; use Ada.Text_IO;
with Binary_Files; use Binary_Files;
with Driver_Support; use Driver_Support;
with GNAT.OS_Lib;
with Interfaces;

procedure Zstd_Interop is
   use type D.File_Size;
   use type US.Unbounded_String;
   Root : constant String := D.Current_Directory;
   Tool : constant String := Root & "/tools/bin/zstd_file";
   Bench : constant String := Root & "/tools/bin/zlib_bench_zstd";
   Work : constant String := Temp;

   procedure Equal (A, B : String) is
   begin
      Run ("cmp", [U (A), U (B)]);
   end Equal;

   procedure Stock (File, Source : String) is
   begin
      Run ("zstd", [U ("-qdf"), U (File), U ("-o"), U ("stock.out")]);
      Equal (Source, "stock.out");
   end Stock;

   procedure Local (Source, Level : String; Window : String := ""; Limit : Natural := 0) is
      Params : constant Args := [U ("level"), U (Source), U ("local.zst"), U (Level)];
   begin
      if D.Exists ("local.zst") then
         D.Delete_File ("local.zst");
      end if;
      if Window = "" then
         Run (Tool, Params);
      else
         Run (Tool, Params & U (Window));
      end if;
      Require (Limit = 0 or else D.Size ("local.zst") < D.File_Size (Limit), "size regression: " & Source);
      Stock ("local.zst", Source);
   end Local;

   procedure Seekable is
      Plain : constant Text := Load ("plain");
      Wire, Entries : Text;
      Count, Offset, Seen : Natural := 0;
      Magic : constant String := Little (16#184D2A5E#);
      Footer : constant String := Little (16#8F92EAB1#);
      function Word (N : Natural) return String is (Little (Long_Long_Integer (N)));
   begin
      while Offset < US.Length (Plain) loop
         declare
            Length : constant Positive := Integer'Min (65_537, US.Length (Plain) - Offset);
         begin
            Save ("piece", Slice (Plain, Offset, Length));
            Run ("zstd", [U ("-qf"), U ("piece"), U ("-o"), U ("piece.zst")]);
            US.Append (Wire, Load ("piece.zst"));
            US.Append (Entries, Word (Natural (D.Size ("piece.zst"))) & Word (Length));
            Count := Count + 1;
            Offset := Offset + Length;
         end;
      end loop;
      Require (Count > 1, "need multiple frames");
      US.Append (Entries, Word (Count) & ASCII.NUL & Footer);
      Save ("independent.zst", Wire & Magic & Word (US.Length (Entries)) & Entries);
      Run (Tool, [U ("range"), U ("independent.zst"), U ("slice"), U ("65535"), U ("65541")]);
      Require (Load ("slice") = U (Slice (Plain, 65_535, 65_541)), "range mismatch");
      Run (Tool, [U ("parallel"), U ("independent.zst"), U ("parallel.out")]);
      Equal ("plain", "parallel.out");
      Save ("merged.zst", Wire & Magic & Word (17) & Word (US.Length (Wire)) & Word (US.Length (Plain))
            & Word (1) & ASCII.NUL & Footer);
      Require (Status (Tool, [U ("range"), U ("merged.zst"), U ("bad-slice"), U ("0"), U ("1")]) = 1,
               "merged entry accepted or tool failed");
      Run (Tool, [U ("seekable"), U ("plain"), U ("indexed.zst")]);
      Wire := Load ("indexed.zst");
      declare
         Last : constant Natural := US.Length (Wire);
         N : constant Natural := Natural (Get (Wire, Last - 9));
         Start : constant Natural := Last - 17 - 12 * N;
      begin
         Require (N >= 2 and Slice (Wire, Last - 5, 5) = Byte (128) & Footer, "bad footer");
         Require (Slice (Wire, Start, 8) = Magic & Word (9 + 12 * N), "bad table");
         Offset := 0;
         for I in 0 .. N - 1 loop
            declare
               Pos : constant Positive := Start + 8 + 12 * I;
               Packed : constant Natural := Natural (Get (Wire, Pos));
               Decoded : constant Natural := Natural (Get (Wire, Pos + 4));
            begin
               Require (Get (Wire, Offset + Packed - 4) = Get (Wire, Pos + 8), "bad entry");
               Save ("one.zst", Slice (Wire, Offset, Packed));
               Run ("zstd", [U ("-qdf"), U ("one.zst"), U ("-o"), U ("one.out")]);
               Require (Load ("one.out") = U (Slice (Plain, Seen, Decoded)), "bad frame");
               Offset := Offset + Packed;
               Seen := Seen + Decoded;
            end;
         end loop;
         Require (Offset = Start and Seen = US.Length (Plain), "bad totals");
      end;
   end Seekable;

   procedure Generate is
      use type Interfaces.Unsigned_32;
      Prefix, Data, Row : Text;
      State : Interfaces.Unsigned_32 := 97;
      Lengths : constant array (0 .. 8) of Positive := [15, 16, 17, 31, 32, 33, 63, 64, 65];
      Shared : constant array (0 .. 8) of Positive := [8, 9, 10, 11, 12, 13, 31, 32, 33];
   begin
      Seed (35);
      Save ("narrow", Random_Bytes (131_072, 16, 65));
      Seed (42);
      Save ("noise", Random_Bytes (65_536));
      for I in 0 .. 255 loop
         US.Append (Row, Byte (I));
      end loop;
      Save ("binary", 1_024 * Row & Unhex ("ff0080"));
      Seed (32);
      for I in 1 .. 360_000 loop
         declare
            Field : constant Natural := Random (30_000);
            Value : constant Natural := Random (100_000);
         begin
            US.Append (Data, Hex (I, 8) & " field_" & Hex (Field, 5, 10) & " value_" & Hex (Value, 6, 10) & ASCII.LF);
         end;
      end loop;
      Save ("log", Data);
      Seed (19);
      Prefix := Random_Bytes (3_145_728);
      Data := Prefix;
      for I in 1 .. 180_000 loop
         US.Append (Data, Slice (Prefix, Random (US.Length (Prefix) - 80), Lengths (I mod 9))
                    & Little (Long_Long_Integer (I)));
      end loop;
      Save ("records", Data);
      Data := U ("");
      for I in 1 .. 15 * 131_072 loop
         State := State * 1_664_525 + 1_013_904_223;
         US.Append (Data, Byte (Natural (State / 2 ** 26)));
      end loop;
      Save ("prefix", Data);
      Prefix := Data;
      for I in 0 .. 1_023 loop
         US.Append (Data, Slice (Prefix, 128 * ((I * 307) mod 1_024), 128));
      end loop;
      Save ("rebuild", Data);
      Seed (91);
      Prefix := Random_Bytes (131_072, 64, 64);
      Data := Prefix;
      for I in 0 .. 1_023 loop
         declare
            N : constant Positive := Shared (I mod 9);
         begin
            US.Append (Data, Slice (Prefix, I * 128, N) & "!");
            US.Append (Data, Random_Bytes (127 - N, 64, 64));
         end;
      end loop;
      for I in 0 .. 1_023 loop
         US.Append (Data, Slice (Prefix, 128 * ((I * 307) mod 1_024), 128));
      end loop;
      Save ("shared", Data);
      Seed (97);
      Prefix := U ("");
      for I in 1 .. 960 loop
         US.Append (Prefix, "prefix-field" & Random_Bytes (52, 64, 64));
      end loop;
      Data := Prefix;
      for I in 0 .. 959 loop
         US.Append (Data, String'(1 .. 1 + I mod 5 => Byte (1 + I mod 59)));
         US.Append (Data, Slice (Prefix, 64 * ((I * 307) mod 960), 64));
      end loop;
      Save ("local", Data & "prefix-fieldxyz");
   end Generate;

   procedure Dictionaries is
      Sources : constant Strings.Vector := Names (Root & "/src", "*.adb");
      Specs : constant Strings.Vector := Names (Root & "/src", "zlib-*.ads");
      Plain : Args (1 .. Sources.Last_Index);
      Train : Args (1 .. Specs.Last_Index);
   begin
      for I in Plain'Range loop
         Plain (I) := U (Sources (I));
      end loop;
      for I in Train'Range loop
         Train (I) := U (Specs (I));
      end loop;
      Run ("cat", Plain, "plain");
      Run ("head", [U ("-c"), U ("8192"), U (Root & "/src/zlib.ads")], "raw");
      Run (Tool, [U ("train"), U ("plain"), U ("trained")]);
      Run ("zstd", Args'[U ("--train"), U ("-q"), U ("--maxdict=16384")] & Train & Args'[U ("-o"), U ("reference")]);
      for Name of Split ("raw trained reference") loop
         for Mode of Split ("seekable single") loop
            Run (Tool, [U (Mode), U ("plain"), U ("dict.zst"), U (Name)]);
            Run ("zstd", [U ("-qdf"), U ("-D"), U (Name), U ("dict.zst"), U ("-o"), U ("restored")]);
            Equal ("plain", "restored");
            D.Delete_File ("dict.zst");
         end loop;
         Run ("zstd", [U ("-qf"), U ("-D"), U (Name), U ("plain"), U ("-o"), U ("dict.zst")]);
         Run (Tool, [U ("decode"), U ("dict.zst"), U ("copy"), U (Name)]);
         Equal ("plain", "copy");
         D.Delete_File ("copy");
         D.Delete_File ("dict.zst");
      end loop;
   end Dictionaries;

   procedure Streaming is
   begin
      if not GNAT.OS_Lib.Is_Executable_File (Bench) then
         return;
      end if;
      Run ("zstd", [U ("-qc"), U ("--single-thread"), U ("boundary")], "boundary.zst");
      Run ("cat", [U ("boundary.zst"), U ("boundary.zst")], "pair.zst");
      Run ("cat", [U ("boundary"), U ("boundary")], "pair");
      Ada.Environment_Variables.Set ("ZSTD_WINDOW_LOG", "22");
      for Chunk of Split ("1 7 4096 131072") loop
         declare
            Rows : constant Strings.Vector := Split
              (Capture (Bench, [U ("decode"), U ("2"), U (Chunk), U ("pair"), U ("pair.zst")]), ASCII.LF);
            Seen : Strings.Vector;
         begin
            Require (Rows.Last_Index = 4, "incomplete streaming results");
            for I in 2 .. 4 loop
               declare
                  F : constant Strings.Vector := Fields (Rows (I));
               begin
                  Require (F.Last_Index = 7 and then F (2) = "262144" and then F (4) = Chunk and then F (5) = "2"
                           and then Long_Float'Value (F (6)) > 0.0 and then F (7) = "22", "invalid stream results");
                  Seen.Append (F (1));
               end;
            end loop;
            for Model of Split ("CALLBACKS WORKSPACE FILTER") loop
               Require (Seen.Contains (Model), "missing " & Model);
            end loop;
         end;
      end loop;
      Require (Status (Bench, [U ("decode"), U ("1"), U ("4096"), U ("zeros"), U ("boundary.zst")],
                       "error", True) /= 0, "accepted mismatched output");
   end Streaming;

   procedure Damage is
      use type Interfaces.Unsigned_8;
      procedure Invalid (Name, Payload : String) is
      begin
         Save (Name, Unhex ("28b52ffd" & Payload));
         Require (Status ("zstd", [U ("-qt"), U (Name)], "error", True) /= 0, "stock accepted " & Name);
         Require (Status (Tool, [U ("decode"), U (Name), U (Name & ".out")], "error", True) /= 0
                  and then not D.Exists (Name & ".out"), "accepted corrupt " & Name);
      end Invalid;
   begin
      for Distance of Split ("16 8207 16398 24589") loop
         declare
            Data : Text := Load ("log.zst");
            Pos : constant Positive := US.Length (Data) - Integer'Value (Distance) + 1;
            Target : constant String := "recovered-" & Distance;
            Original : constant Interfaces.Unsigned_8 := Character'Pos (US.Element (Data, Pos));
         begin
            US.Replace_Element (Data, Pos, Byte (Natural (Original xor 8)));
            Save ("damaged", Data);
            if Status ("zstd", [U ("-qt"), U ("damaged")], "error", True) = 0 then
               Run (Tool, [U ("decode"), U ("damaged"), U (Target)]);
               Equal ("log", Target);
            else
               Require (Status (Tool, [U ("decode"), U ("damaged"), U (Target)], "error", True) /= 0
                        and then not D.Exists (Target), "accepted damaged log");
            end if;
         end;
      end loop;
      Invalid ("over-window", "00000b200041");
      Invalid ("reserved", "0000070000");
      Invalid ("short", "0000090000");
      Invalid ("checksum", "04000900004100000000");
      Invalid ("extra", "00006d000028565758595a01540503000008");
   end Damage;

   procedure Batches (Mixed : Boolean) is
      Frames, Raw : Text;
      procedure Add (Name : String) is
      begin
         Run ("zstd", [U ("-qc"), U (Name)], "part.zst");
         US.Append (Frames, Load ("part.zst"));
         US.Append (Raw, Load (Name));
      end Add;
   begin
      if Mixed then
         for Name of Split ("narrow boundary noise plain mixed-noise letters") loop
            Add (Name);
         end loop;
      else
         for I in 1 .. 5 loop
            Save ("part", 6_291_456 * U (String'(1 => Byte (I))));
            Add ("part");
         end loop;
      end if;
      Save ("batch.raw", Raw);
      Save ("batch.zst", Frames);
      Run (Tool, [U ("workers"), U ("batch.zst"), U ("batch.out"), U (if Mixed then "8" else "4")]);
      Equal ("batch.raw", "batch.out");
      D.Delete_File ("batch.out");
   end Batches;

   procedure Exercise is
      procedure Decode (Frame, Source : String; Mode : String := "decode") is
      begin
         Run (Tool, [U (Mode), U (Frame), U ("decoded")]);
         Equal (Source, "decoded");
         D.Delete_File ("decoded");
      end Decode;
      procedure Head (Name, Length, Output : String) is
      begin
         Run ("head", [U ("-c"), U (Length), U (Name)], Output);
      end Head;
   begin
      Dictionaries;
      for Level of Split ("-131072 -256 -3 0 1 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22") loop
         Local ("plain", Level);
      end loop;
      for Flag of Split ("--fast=3 -1 -6 -12 -19 --no-check") loop
         Run ("zstd", [U ("-q"), U (Flag), U ("plain"), U ("-o"), U ("ref" & Flag)]);
         Decode ("ref" & Flag, "plain");
      end loop;
      Save ("empty", "");
      Head ("/dev/zero", "131072", "zeros");
      Head ("plain", "131072", "boundary");
      Streaming;
      Generate;
      Head ("narrow", "65535", "letters");
      for First of Split ("noise letters") loop
         Run ("cat", [U (First), U (if First = "noise" then "letters" else "noise")], "mixed-" & First);
         Local ("mixed-" & First, "-131072", Limit => 100_000);
      end loop;
      Local ("narrow", "-131072", Limit => 98_304);
      Run ("tail", [U ("-c"), U ("131072"), U ("plain")], "tail");
      Save ("tables", Load ("boundary") & (32_768 * U ("abcd")) & Load ("tail"));
      Local ("tables", "12");
      for Name of Split ("empty zeros boundary plain") loop
         for Mode of Split ("arena workspace") loop
            Run (Tool, [U (Mode), U (Name), U (Mode & Name)]);
            Stock (Mode & Name, Name);
         end loop;
      end loop;
      Run ("cat", [U ("ref-1"), U ("workspaceboundary")], "mixed.zst");
      Run ("cat", [U ("plain"), U ("boundary")], "expected");
      Decode ("mixed.zst", "expected");
      for N in 32_767 .. 32_769 loop
         Head ("binary", Img (N), "chunk");
         Local ("chunk", "3");
      end loop;
      Run ("zstd", [U ("-q"), U ("binary"), U ("-o"), U ("binary.zst")]);
      Decode ("binary.zst", "binary");
      Decode ("binary.zst", "binary", "parallel");
      Head ("plain", "1000003", "period");
      Save ("wrap", 10 * Load ("period"));
      for Log of Split ("17 20 21 22 23") loop
         Run ("zstd", [U ("-qf"), U ("--single-thread"), U ("-6"), U ("--zstd=wlog=" & Log),
                       U ("wrap"), U ("-o"), U ("wrap.zst")]);
         Decode ("wrap.zst", "wrap");
         Local ("wrap", "10", Log);
         if Log = "22" then
            Local ("wrap", "12", Log);
         end if;
      end loop;
      Batches (False);
      for Name of Split ("log records") loop
         Run ("zstd", [U ("-q"), U ("--single-thread"), U (if Name = "log" then "-19" else "-6"),
                       U ("--zstd=wlog=23"), U (Name), U ("-o"), U (Name & ".zst")]);
         Decode (Name & ".zst", Name);
      end loop;
      Decode ("records.zst", "records", "parallel");
      Local ("log", "10", "22");
      Local ("log", "12", "22");
      Damage;
      for Level of Split ("10 11 12") loop
         Local ("records", Level, "22", 6_500_000);
         Local ("prefix", Level, "22");
         Local ("rebuild", Level, "22", Natural (D.Size ("local.zst")) + 5_000);
         Local ("shared", Level, "22");
         Local ("local", Level, "22");
      end loop;
      Batches (True);
      Seekable;
   end Exercise;
begin
   Put_Line ("Zstandard test files in " & Work);
   D.Set_Directory (Work);
   Exercise;
   D.Set_Directory (Root);
   D.Delete_Tree (Work);
   Put_Line ("Zstandard interoperability checks passed");
exception
   when E : others =>
      D.Set_Directory (Root);
      Put_Line (Standard_Error, Ada.Exceptions.Exception_Message (E));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Zstd_Interop;
