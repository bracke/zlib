with Ada.Streams.Stream_IO;
with Ada.Command_Line;
with Ada.Containers.Generic_Array_Sort;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Text_IO; use Ada.Text_IO;
with Driver_Support; use Driver_Support;

procedure Benchmark_Driver is
   package Env renames Ada.Environment_Variables;
   package Keys is new Ada.Containers.Indefinite_Ordered_Sets (String);
   package Clock renames Ada.Real_Time;
   Work : constant String := Temp;
   Plain : constant String := Work & "/plain";
   Packed : constant String := Work & "/frame";
   Back : constant String := Work & "/back";
   Expected : constant String := Work & "/expected";
   Tool : constant String := "tools/bin/zstd_file";
   Codec : constant String := "tools/bin/codec_interop_check";
   Count : constant Natural := Ada.Command_Line.Argument_Count;
   MiB : constant := 1_048_576;
   type Rates is array (Positive range <>) of Long_Float;
   procedure Sort is new Ada.Containers.Generic_Array_Sort (Positive, Long_Float, Rates);

   function Median (Items : Rates) return Long_Float is
      Sorted : Rates := Items;
   begin
      Sort (Sorted);
      return Sorted (Sorted'First + Sorted'Length / 2);
   end Median;

   function Number (S : String) return Integer is
      Result : constant Integer := Integer'Value (S);
   begin
      Require (Img (Result) = S, "invalid integer " & S);
      return Result;
   end Number;

   function Size (Name : String) return Positive is (Positive (D.Size (Name)));

   function Repeats (Variable : String; Default : String := "3") return Positive is
      N : constant Positive := Number (Env.Value (Variable, Default));
   begin
      Require (N mod 2 = 1, "expected odd " & Variable);
      return N;
   end Repeats;

   function Flag (Variable : String) return Boolean is
      S : constant String := Env.Value (Variable, "0");
   begin
      Require (S in "0" | "1", "invalid " & Variable);
      return S = "1";
   end Flag;

   function Threshold (Name, Default : String) return Long_Float is
      S : constant String := Env.Value (Name, Default);
   begin
      Require (S /= "" and then S (S'First) /= '.' and then S (S'Last) /= '.'
               and then (for all C of S => C in '0' .. '9' | '.'), "invalid " & Name);
      return Long_Float'Value (S);
   end Threshold;

   function Time (Program : String; Params : Args; Output : String := "") return Long_Float is
      use type Clock.Time;
      Start : constant Clock.Time := Clock.Clock;
   begin
      Run (Program, Params, Output);
      return Long_Float (Clock.To_Duration (Clock.Clock - Start));
   end Time;

   procedure Equal (A, B : String) is
   begin
      Run ("cmp", [U (A), U (B)]);
   end Equal;

   function Files return Strings.Vector is
      Paths : Strings.Vector;
   begin
      for I in 2 .. Count loop
         Paths.Append (Arg (I));
      end loop;
      return Paths;
   end Files;

   procedure Concatenate (Paths : Strings.Vector; Dest : String) is
      Items : Args (1 .. Paths.Last_Index);
   begin
      Require (Paths.Last_Index > 0, "missing input");
      for I in Items'Range loop
         Items (I) := U (D.Full_Name (Paths (I)));
      end loop;
      Run ("cat", Items, Dest);
   end Concatenate;

   procedure Repeat_File (Source, Target : String; Copies : Positive) is
      use Ada.Streams;
      package IO renames Ada.Streams.Stream_IO;
      Input, Output : IO.File_Type;
      Data : Stream_Element_Array (1 .. 16_384);
      Last : Stream_Element_Offset;
   begin
      IO.Open (Input, IO.In_File, Source);
      IO.Create (Output, IO.Out_File, Target);
      for I in 1 .. Copies loop
         IO.Set_Index (Input, 1);
         while not IO.End_Of_File (Input) loop
            IO.Read (Input, Data, Last);
            IO.Write (Output, Data (1 .. Last));
         end loop;
      end loop;
      IO.Close (Input);
      IO.Close (Output);
   end Repeat_File;

   function Quoted (Name : String) return String is
      Result : Text := U ("""");
   begin
      for C of D.Simple_Name (Name) loop
         US.Append (Result, C);
         if C = '"' then
            US.Append (Result, C);
         end if;
      end loop;
      return Str (Result) & """";
   end Quoted;

   function Stock_Level (Level : Integer) return Args is
      Switch : constant String := (if Level = 0 then "-3" elsif Level < 0 then "--fast=" & Img (-Level)
                                   else "-" & Img (Level));
   begin
      return (if Level >= 20 then [U ("--ultra"), U (Switch)] else [1 => U (Switch)]);
   end Stock_Level;

   procedure Panel (Decode : Boolean) is
      Seen : Keys.Set;
      Totals : array (1 .. 3) of Long_Long_Integer := [others => 0];
      Wins : array (1 .. 2) of Natural := [others => 0];
      Frame_Level : constant Integer := (if Decode then Number (Env.Value ("ZSTD_FRAME_LEVEL", "10")) else 10);

      procedure Measure (Path : String; Level : Positive) is
         Samples : array (1 .. 3) of Rates (1 .. 5);
         Sizes : array (1 .. 3) of Natural;
         Copies : Positive := 1;
         Bytes : Positive := Size (Path);
         Output : constant String := (if Decode then Back else Packed);
      begin
         if Decode then
            Run ("head", [U ("-c"), U (Img (12 * MiB)), U (Path)], Plain);
            Copies := Positive'Min (1_024, 48 * MiB / Size (Plain));
            Run ("zstd", Args'[U ("-qfc"), U ("--single-thread"), U ("--zstd=wlog=22")]
                 & Stock_Level (Level) & U (Plain), Work & "/single");
            Repeat_File (Work & "/single", Packed, Copies);
            Repeat_File (Plain, Expected, Copies);
            Bytes := Size (Expected);
         end if;
         for Trial in 1 .. 5 loop
            for Offset in 0 .. 2 loop
               declare
                  Slot : constant Positive := (Trial - 1 + Offset) mod 3 + 1;
                  Elapsed : Long_Float;
               begin
                  if Decode and then Slot < 3 then
                     Elapsed := Time (Arg (Slot + 1), [U ("decode"), U (Packed), U (Back)]);
                  elsif Decode then
                     Elapsed := Time ("zstd", [U ("-qd"), U ("--single-thread"), U (Packed), U ("-o"), U (Back)]);
                  elsif Slot < 3 then
                     Elapsed := Time (Arg (Slot + 1), [U ("level"), U (Path), U (Packed), U (Img (Level)), U ("22")]);
                  else
                     Elapsed := Time ("zstd", [U ("-q"), U ("--single-thread"), U ("--zstd=wlog=22"),
                                              U ("-" & Img (Level)), U (Path), U ("-o"), U (Packed)]);
                  end if;
                  Samples (Slot) (Trial) := Long_Float (Bytes) / Long_Float (MiB) / Elapsed;
                  if Trial = 1 then
                     Sizes (Slot) := Size (Output);
                     if Decode then
                        Equal (Back, Expected);
                     else
                        Run ("zstd", [U ("-qd"), U (Packed), U ("-o"), U (Back)]);
                        Equal (Back, Path);
                        D.Delete_File (Back);
                     end if;
                  end if;
                  Require (Sizes (Slot) = Size (Output), "output size changed");
                  D.Delete_File (Output);
               end;
            end loop;
         end loop;
         Put (Quoted (Path) & "," & (if Decode then Img (Copies) & "," & Img (Bytes) else Img (Level)));
         for Row of Samples loop
            Put ("," & Decimal (Median (Row), 4));
         end loop;
         if not Decode then
            for Slot in Sizes'Range loop
               Put ("," & Img (Sizes (Slot)));
               Totals (Slot) := Totals (Slot) + Long_Long_Integer (Sizes (Slot));
               if Slot < 3 and then Median (Samples (Slot)) > Median (Samples (3)) then
                  Wins (Slot) := Wins (Slot) + 1;
               end if;
            end loop;
         end if;
         New_Line;
         Flush;
      end Measure;
   begin
      Require ((if Decode then Count >= 4 else Count = 9), "expected OLD NEW and input files");
      Require (Frame_Level in 1 .. 22, "invalid stock frame level");
      if Decode then
         Put_Line ("input,frames,decoded_bytes,old_MiB_s,new_MiB_s,stock_MiB_s");
      else
         Put_Line ("input,level,old_MiB_s,new_MiB_s,stock_MiB_s,old_bytes,new_bytes,stock_bytes");
      end if;
      for I in 4 .. Count loop
         if Decode then
            Measure (D.Full_Name (Arg (I)), Frame_Level);
         else
            Seen.Insert (D.Full_Name (Arg (I)));
            for Level in 10 .. 12 loop
               Measure (D.Full_Name (Arg (I)), Level);
            end loop;
         end if;
      end loop;
      if not Decode then
         Put_Line (Standard_Error, "Faster than stock: old" & Wins (1)'Image & "/18, new" & Wins (2)'Image & "/18");
         Put_Line (Standard_Error, "Compressed bytes: old" & Totals (1)'Image & ", new" & Totals (2)'Image
                   & ", stock" & Totals (3)'Image);
      end if;
   end Panel;

   procedure Streams is
      Decode : constant Boolean := Arg (2) = "--decode";
      Start : constant Positive := (if Decode then 3 else 2);
      Input : constant String := Arg (Start + 2);
      Source : constant String := Arg (Start + 3);
      Chunk : constant Positive := Number (Arg (Start + 4));
      Iterations : constant Positive := Number (Arg (Start + 5, "1"));
      Pairs : constant Positive := Repeats ("ZSTD_BENCH_RUNS", "5");
      Window : constant Positive := Number (Env.Value ("ZSTD_WINDOW_LOG", (if Decode then "23" else "17")));
      Header : constant String :=
        (if Decode then "model,input_bytes,compressed_bytes,chunk_bytes,runs,decode_MiB_s,window_log"
         else "pattern,level,input_bytes,compressed_bytes,ratio_percent,encode_MiB_s,decode_MiB_s,"
           & "model,chunk_bytes,window_log");
      type Model is (Callbacks, Workspace, Filter);
      type Direction is (Compress, Decompress);
      type Samples is array (1 .. 2, Model, Direction) of Rates (1 .. Pairs);
      type Holder is access Samples;
      Data : constant Holder := new Samples;
      Lengths : array (1 .. 2, Model) of Natural := [others => [others => 0]];
      First : constant Direction := (if Decode then Decompress else Compress);

      procedure Collect (Slot, Trial : Positive) is
         Rows : constant Strings.Vector := Split
           (Capture (Arg (Start + Slot - 1), [U (if Decode then "decode" else Img (Size (Input))),
             U (Img (Iterations)), U (Img (Chunk)), U (Input), U (Source)]), ASCII.LF);
         Seen : array (Model) of Boolean := [others => False];
      begin
         Require (Rows.Last_Index = 4 and then Rows (1) = Header, "unexpected benchmark layout");
         for I in 2 .. 4 loop
            declare
               F : constant Strings.Vector := Fields (Rows (I));
               Kind : constant Model := Model'Value (F (if Decode then 1 else 8));
               Bytes : constant Positive := Number (F (if Decode then 3 else 4));
            begin
               Require (not Seen (Kind) and then F.Last_Index = (if Decode then 7 else 10), "invalid streaming model");
               Seen (Kind) := True;
               if Decode then
                  Require (Bytes = Size (Source) and Number (F (5)) = Iterations, "wrong frame size or runs");
               else
                  Require (F (1) = "FILE" and Number (F (2)) = Number (Source), "wrong pattern or level");
               end if;
               Require (Number (F (if Decode then 2 else 3)) = Size (Input)
                        and Number (F (if Decode then 4 else 9)) = Chunk
                        and Number (F.Last_Element) = Window, "mismatched stream settings");
               if Trial = 1 then
                  Lengths (Slot, Kind) := Bytes;
               end if;
               Require (Lengths (Slot, Kind) = Bytes, "unstable frame length");
               for Op in First .. Decompress loop
                  Data (Slot, Kind, Op) (Trial) := Long_Float'Value (F (if Decode or Op = Compress then 6 else 7));
                  Require (Data (Slot, Kind, Op) (Trial) > 0.0, "invalid streaming rate");
               end loop;
            end;
         end loop;
      end Collect;
   begin
      Require (Count in Start + 4 .. Start + 5 and Window in 17 .. 23 and Input /= "-", "invalid stream arguments");
      if not Decode then
         Require (Number (Source) in -131_072 .. 22, "invalid Zstandard level");
      end if;
      Env.Set ("ZSTD_WINDOW_LOG", Img (Window));
      for I in 1 .. Pairs loop
         Collect (2 - I mod 2, I);
         Collect (1 + I mod 2, I);
      end loop;
      Put_Line ("model," & (if Decode then "" else "level,") & "window_log,chunk_bytes,pairs,iterations,"
                & (if Decode then "compressed_bytes," else "old_bytes,new_bytes,old_encode_MiB_s,new_encode_MiB_s,"
                   & "encode_ratio,") & "old_decode_MiB_s,new_decode_MiB_s,decode_ratio");
      for Kind in Model loop
         Put (Kind'Image & "," & (if Decode then "" else Source & ",") & Img (Window) & "," & Img (Chunk) & ","
              & Img (Pairs) & "," & Img (Iterations) & "," & Img (Lengths (1, Kind)));
         if not Decode then
            Put ("," & Img (Lengths (2, Kind)));
         end if;
         for Op in First .. Decompress loop
            declare
               Ratios : Rates (1 .. Pairs);
            begin
               for I in Ratios'Range loop
                  Ratios (I) := Data (2, Kind, Op) (I) / Data (1, Kind, Op) (I);
               end loop;
               Put ("," & Decimal (Median (Data (1, Kind, Op)), 2) & "," & Decimal (Median (Data (2, Kind, Op)), 2)
                    & "," & Decimal (Median (Ratios), 4));
            end;
         end loop;
         New_Line;
      end loop;
   end Streams;

   procedure XZ is
      Runs : constant Positive := Repeats ("XZ_BENCH_RUNS");
      Level : constant String := Env.Value ("XZ_BENCH_LEVEL", "3");
      Base : constant String := Env.Value ("XZ_BASELINE", "");
      Ref : constant String := Work & "/reference.xz";
      Paired : constant Boolean := Env.Exists ("XZ_BASELINE");
      Specific : constant Boolean := Env.Exists ("XZ_BENCH_LEVEL");
      Last : constant Positive := (if Paired or Specific then 2 else 4);
      Suffix : constant String := (if Last = 2 then "_" & Level else "");
      Labels : constant Args :=
        [U (if Paired then "baseline_xz" & Suffix else "ada_xz" & Suffix),
         U (if Paired then "ada_xz" & Suffix else "xz" & Suffix), U ("ada_zstd"), U ("zstd")];

      procedure Corpus (Name : String; Paths : Strings.Vector) is
         Encode, Decode : array (1 .. Last) of Rates (1 .. Runs);
         Lengths : array (1 .. Last) of Positive;
         function Measure (Slot : Positive; Encoding : Boolean) return Long_Float is
            Implementation : constant String := (if Paired and Slot = 1 then Base else Codec);
         begin
            if Paired or Slot = 1 then
               if Encoding then
                  return Time (Implementation, [U ("--xz-encode"), U (Plain), U (Packed), U (Level)]);
               end if;
               return Time (Implementation, [U ("--xz-decode"), U (if Paired then Ref else Packed), U (Back),
                                             U (Img (Size (Plain)))]);
            elsif Slot = 2 then
               return (if Encoding then Time ("xz", [U ("-T1"), U ("-" & Level), U ("-c"), U (Plain)], Packed)
                       else Time ("xz", [U ("-T1"), U ("-dc"), U (Packed)], Back));
            elsif Slot = 3 then
               return (if Encoding then Time (Tool, [U ("level"), U (Plain), U (Packed), U ("3")])
                       else Time (Tool, [U ("decode"), U (Packed), U (Back)]));
            else
               return (if Encoding then Time ("zstd", [U ("--single-thread"), U ("-q"), U ("-3"), U ("-c"),
                                                       U (Plain)], Packed)
                       else Time ("zstd", [U ("-qdc"), U (Packed)], Back));
            end if;
         end Measure;
      begin
         Concatenate (Paths, Plain);
         Require (Size (Plain) <= 256 * MiB, "input exceeds 256 MiB");
         if Paired then
            Run (Base, [U ("--xz-encode"), U (Plain), U (Ref), U (Level)]);
            Run ("xz", [U ("-T1"), U ("-dc"), U (Ref)], Back);
            Equal (Plain, Back);
            D.Delete_File (Back);
         end if;
         for Trial in 1 .. Runs loop
            for I in 1 .. Last loop
               declare
                  Slot : constant Positive := (if Trial mod 2 = 1 then I else Last + 1 - I);
                  Amount : constant Long_Float := Long_Float (Size (Plain)) / Long_Float (MiB);
               begin
                  Encode (Slot) (Trial) := Amount / Measure (Slot, True);
                  Lengths (Slot) := Size (Packed);
                  if Paired then
                     Equal (Packed, Ref);
                  end if;
                  Decode (Slot) (Trial) := Amount / Measure (Slot, False);
                  Equal (Plain, Back);
                  D.Delete_File (Back);
                  if Trial = 1 and not Paired then
                     declare
                        Ignored : constant Long_Float :=
                          Measure ((if Slot mod 2 = 1 then Slot + 1 else Slot - 1), False);
                        pragma Unreferenced (Ignored);
                     begin
                        Equal (Plain, Back);
                        D.Delete_File (Back);
                     end;
                  end if;
                  D.Delete_File (Packed);
               end;
            end loop;
         end loop;
         if Paired then
            D.Delete_File (Ref);
         end if;
         for I in 1 .. Last loop
            Put_Line (Name & "," & Str (Labels (I)) & "," & Img (Size (Plain)) & "," & Img (Lengths (I))
                      & "," & Img (Runs) & "," & Decimal (Median (Encode (I))) & "," & Decimal (Median (Decode (I))));
         end loop;
      end Corpus;
   begin
      Require (Number (Level) in 1 .. 9, "invalid XZ level");
      Put_Line ("corpus,codec,input_bytes,encoded_bytes,runs,encode_mib_s,decode_mib_s");
      if Count > 1 then
         Corpus ("custom", Files);
      else
         Corpus ("ada", Names ("src", "*.adb"));
         Corpus ("docs", Names ("docs", "*.md"));
         Corpus ("binary", [ (if Paired then Base else Codec) ]);
      end if;
   end XZ;

   procedure Zstd is
      Runs : constant Positive := Repeats ("ZSTD_BENCH_RUNS");
      Fast : constant Boolean := Flag ("ZSTD_FAST_LEVELS");
      Levels : constant Strings.Vector :=
        Split (Env.Value ("ZSTD_LEVELS", (if Fast then "-1,1,2,3,4,5" else "1,3,10")), ',');
      Window : constant String := Env.Value ("ZSTD_WINDOW_LOG", "");
      Frames : constant Positive := Number (Env.Value ("ZSTD_DECODE_FRAMES", "1"));
      Parallel : constant Boolean := Flag ("ZSTD_PARALLEL_DECODE");
      Workers : constant String := Env.Value ("ZSTD_DECODE_WORKERS", (if Parallel then "3" else "1"));
      RSS : constant Boolean := Flag ("ZSTD_BENCH_RSS");
      Cross : constant Boolean := Flag ("ZSTD_CROSS_DECODE");
      Limit : constant Long_Float := Threshold ("ZSTD_MAX_SIZE_RATIO", "1.8");
      Min_E : constant Long_Float := Threshold ("ZSTD_MIN_ENCODE_MIB", "0.5");
      Min_D : constant Long_Float := Threshold ("ZSTD_MIN_DECODE_MIB", "1.0");
      Ratio_E : constant Long_Float := Threshold ("ZSTD_MIN_ENCODE_RATIO", "0");
      Ratio_D : constant Long_Float := Threshold ("ZSTD_MIN_DECODE_RATIO", "0");
      Seen : Keys.Set;
      type Impl is (Reference, Native);
      function Label (Who : Impl) return String is (if Who = Native then "ada" else "reference");
      function Frame (Who : Impl) return String is (Work & "/" & Label (Who));
      function Restored (Who : Impl) return String is (Frame (Who) & "-restored");

      procedure Compare (Level : String) is
         type Pair is array (Impl) of Rates (1 .. Runs);
         Enc : Pair;
         Dec : array (Impl) of Pair;
         Enc_RAM, Dec_RAM : array (Impl) of Text;
         Amount : constant Long_Float := Long_Float (Size (Plain)) / Long_Float (MiB);

         function Parameters (Who, Source : Impl; Encoding : Boolean; Out_Name : String) return Args is
            Input : constant String := (if Frames = 1 then Frame (Source) else Packed);
         begin
            if not Encoding then
               return (if Who = Native then [U ("workers"), U (Input), U (Out_Name), U (Workers)]
                       else [U ("-qd"), U (Input), U ("-o"), U (Out_Name)]);
            elsif Who = Native then
               return Args'[U ("level"), U (Plain), U (Out_Name), U (Level)]
                 & (if Window = "" then Args'[] else Args'[1 => U (Window)]);
            end if;
            return Args'[U ("-q"), U ("--single-thread")] & Stock_Level (Number (Level))
              & (if Window = "" then Args'[] else Args'[1 => U ("--zstd=wlog=" & Window)])
              & Args'[U (Plain), U ("-o"), U (Out_Name)];
         end Parameters;

         procedure Measure (Who, Source : Impl; Trial : Positive; Encoding : Boolean) is
            Program : constant String := (if Who = Native then Tool else "zstd");
            Dest : constant String := (if Encoding then Frame (Who) else Restored (Who));
            Elapsed : constant Long_Float := Time (Program, Parameters (Who, Source, Encoding, Dest));
         begin
            if Encoding then
               Enc (Who) (Trial) := Amount / Elapsed;
            else
               Dec (Source) (Who) (Trial) := Amount * Long_Float (Frames) / Elapsed;
            end if;
            if Trial < Runs then
               D.Delete_File (Dest);
            elsif not Encoding then
               Equal (Expected, Dest);
               D.Delete_File (Dest);
            end if;
         end Measure;

         procedure Memory (Who : Impl; Encoding : Boolean) is
            Dest : constant String := Work & "/rss-output";
            Report : constant String := Work & "/rss";
            Program : constant String := (if Who = Native then Tool else "zstd");
            Params : constant Args := U (Program) & Parameters (Who, Who, Encoding, Dest);
         begin
            Run ("/usr/bin/time", Args'[U ("-f"), U ("%M"), U ("-o"), U (Report)] & Params);
            if Encoding then
               Enc_RAM (Who) := U (Capture ("cat", [1 => U (Report)]));
            else
               Dec_RAM (Who) := U (Capture ("cat", [1 => U (Report)]));
            end if;
            D.Delete_File (Dest);
         end Memory;
      begin
         for Trial in 1 .. Runs loop
            Measure ((if Trial mod 2 = 1 then Reference else Native), Reference, Trial, True);
            Measure ((if Trial mod 2 = 1 then Native else Reference), Reference, Trial, True);
         end loop;
         for Who in Impl loop
            if RSS then
               Memory (Who, True);
            end if;
            if Frames > 1 then
               Repeat_File (Frame (Who), Packed, Frames);
            end if;
            for Trial in 1 .. Runs loop
               if not Cross or else Trial mod 2 = 1 then
                  Measure (Who, Who, Trial, False);
               end if;
               if Cross then
                  Measure ((if Who = Reference then Native else Reference), Who, Trial, False);
                  if Trial mod 2 = 0 then
                     Measure (Who, Who, Trial, False);
                  end if;
               end if;
            end loop;
            if RSS then
               Memory (Who, False);
            end if;
         end loop;
         for Who in Impl loop
            Put (Level & "," & Label (Who) & "," & Img (Size (Frame (Who))) & "," & Decimal (Median (Enc (Who)), 2)
                 & "," & Decimal (Median (Dec (Who) (Who)), 2));
            if Cross then
               Put ("," & Decimal (Median (Dec (if Who = Native then Reference else Native) (Who)), 2));
            end if;
            if RSS then
               Put ("," & Str (Enc_RAM (Who)) & "," & Str (Dec_RAM (Who)));
            end if;
            New_Line;
         end loop;
         Require (Long_Float (Size (Frame (Native))) <= Limit * Long_Float (Size (Frame (Reference))),
                  "size regression at level " & Level);
         Require (Median (Enc (Native)) >= Min_E and Median (Dec (Native) (Native)) >= Min_D,
                  "throughput regression at level " & Level);
         Require (Median (Enc (Native)) >= Ratio_E * Median (Enc (Reference)), "relative encode regression");
         Require (not Cross or else Median (Dec (Reference) (Native)) >= Ratio_D * Median (Dec (Reference) (Reference)),
                  "relative decode regression");
         for Who in Impl loop
            D.Delete_File (Frame (Who));
         end loop;
      end Compare;
   begin
      Require (Number (Workers) in 1 .. 16, "invalid worker count");
      Require (not Env.Exists ("ZSTD_WINDOW_LOG") or else Number (Window) in 17 .. 23, "invalid window log");
      Require (Ratio_D = 0.0 or Cross, "ZSTD_MIN_DECODE_RATIO requires cross decode");
      Concatenate ((if Count = 1 then Names ("src", "*.adb") else Files), Plain);
      Require (Frames <= 256 * MiB / Size (Plain), "exceeded decode limit");
      Repeat_File (Plain, Expected, Frames);
      Put_Line ("level,implementation,bytes,encode_MiB_s,decode_MiB_s"
                & (if Cross then ",cross_decode_MiB_s" else "") & (if RSS then ",encode_KiB,decode_KiB" else ""));
      for Level of Levels loop
         Require (Number (Level) in -131_072 .. 22, "invalid Zstandard level");
         Seen.Insert (Level);
      end loop;
      for Level of Levels loop
         Compare (Level);
      end loop;
   end Zstd;
begin
   if Arg (1) = "zstd" then
      Zstd;
   elsif Arg (1) = "xz" then
      XZ;
   elsif Arg (1) = "streams" then
      Streams;
   elsif Arg (1) in "panel" | "decode" then
      Panel (Arg (1) = "decode");
   else
      raise Constraint_Error with "expected zstd, xz, streams, panel or decode";
   end if;
   D.Delete_Tree (Work);
exception
   when E : others =>
      if D.Exists (Work) then
         D.Delete_Tree (Work);
      end if;
      Put_Line (Standard_Error, Ada.Exceptions.Exception_Message (E));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Benchmark_Driver;
