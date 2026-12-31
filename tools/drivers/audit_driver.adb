with Ada.Command_Line;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Containers.Generic_Array_Sort;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Text_IO; use Ada.Text_IO;
with Driver_Support; use Driver_Support;

procedure Audit_Driver is
   package Keys is new Ada.Containers.Indefinite_Ordered_Sets (String);
   package Lookup is new Ada.Containers.Indefinite_Ordered_Maps (String, String);
   package Env renames Ada.Environment_Variables;
   type Rates is array (Positive range <>) of Long_Float;
   procedure Sort is new Ada.Containers.Generic_Array_Sort (Positive, Long_Float, Rates);
   type Direction is (Encode, Decode);
   function Label (Op : Direction) return String is (case Op is when Encode => "encode", when Decode => "decode");
   function Number (S : String) return Natural is (Natural'Value (S));
   function Real (S : String) return Long_Float is (Long_Float'Value (S));
   Header : constant String := "method,corpus,workers,bytes,action,status,encoded,encode_s,decode_s,caller,"
     & "caller_secondary,tasks,worker,worker_secondary,peak,live";

   procedure Check (Mode, File : String) is
      Seen : Keys.Set;
      Expected : Lookup.Map;
      Ratios : array (Direction) of Rates (1 .. 52);
      Counts : array (Direction) of Natural := [others => 0];

      procedure Reference (Line : String) is
         F : constant Strings.Vector := Fields (Line);
      begin
         Expected.Insert (Join (F, 5), F (6));
      end Reference;

      procedure Inspect (Line : String) is
         F : constant Strings.Vector := Fields (Line);
         Key : constant String := Join (F, (if Mode = "check-workers" then 5 else 4));
         Name : constant String := F (1);
      begin
         Require (not Seen.Contains (Key), "duplicate observation " & Key);
         Seen.Insert (Key);
         if Mode = "check-stack" then
            Require (F.Last_Index = 6 and then Number (F (5)) in 1 .. 131_071, "stack regression " & Line);
            declare
               Secondary : constant Natural := Number (F (6));
            begin
               for Tail of Split ("_FILTER _CHUNKED _ARENA _ARENA_EXACT") loop
                  Require (not Ends (Name, Tail) or else Secondary = 0, "secondary stack use " & Line);
               end loop;
               for Tail of Split ("_INTO _CALLBACK _RESUMABLE") loop
                  Require (not Ends (Name, Tail) or else Secondary <= 1_024, "secondary stack regression " & Line);
               end loop;
               Require (Name /= "INFLATE_ONE" or else Secondary <= Number (F (3)) + 32_768, "inflate limit " & Line);
            end;
         elsif Mode = "check-workers" then
            Require (F.Last_Index = 16 and then Expected.Contains (Key) and then Expected.Element (Key) = F (6)
                     and then Number (F (16)) = 0 and then Number (F (10)) in 1 .. 131_072
                     and then Number (F (11)) <= 1_048_576 and then Number (F (13)) <= 65_536
                     and then Number (F (14)) <= (if Name = "XZ_STREAM" then 196_608 else 262_144)
                     and then Number (F (15)) <= 67_108_864, "worker regression " & Line);
            if F (5) = "audit" and then Number (F (3)) > 1 then
               Require (Number (F (12)) > 0 and Number (F (13)) > 0 and Number (F (15)) > 0, "missing worker " & Line);
            end if;
         else
            Require (F.Last_Index = 15, "invalid observation " & Line);
            for Op in Direction loop
               declare
                  I : constant Positive := (if Op = Encode then 8 else 12);
                  Min : constant Long_Float := Real (F (I));
                  Median : constant Long_Float := Real (F (I + 1));
                  Max : constant Long_Float := Real (F (I + 2));
               begin
                  Require (Min > 0.0 and Min <= Median and Median <= Max, "invalid timing " & Key);
                  if Name /= "ALONE" or else F (I + 3) /= "new" then
                     Require (Real (F (I + 3)) > 0.0, "invalid baseline " & Key);
                     Counts (Op) := Counts (Op) + 1;
                     Ratios (Op) (Counts (Op)) := Median / Real (F (I + 3));
                     if Ratios (Op) (Counts (Op)) < 0.70 and then Max / Min <= 1.10 then
                        Put_Line (Standard_Error, Label (Op) & " slowdown " & Key);
                        Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                     end if;
                  end if;
               end;
            end loop;
         end if;
      end Inspect;
   begin
      if Mode = "check-workers" then
         Lines ("docs/worker_usage.csv", Reference'Access, Header => True);
         Require (Natural (Expected.Length) = 52, "invalid worker baseline");
      end if;
      Lines (File, Inspect'Access, Header => True);
      Require (Natural (Seen.Length) = (if Mode = "check-stack" then 82 elsif Mode = "check-workers" then 52 else 56),
               "incomplete measurements in " & File);
      if Mode = "check-performance" then
         for Op in Direction loop
            Require (Counts (Op) = 52, "incomplete comparisons");
            Sort (Ratios (Op));
            declare
               Median : constant Long_Float := (Ratios (Op) (26) + Ratios (Op) (27)) / 2.0;
            begin
               Put_Line (Label (Op) & " median throughput ratio " & Decimal (Median));
               Require (Median >= 0.85, "median regression");
            end;
         end loop;
      end if;
   end Check;

   procedure Stack is
      Probe : constant String := "obj/audit/stack_audit/measure_stack";
      Basic : constant String :=
        "deflate_one inflate_one deflate_filter inflate_filter deflate_chunked inflate_chunked "
        & "zstd_one unzstd_one zstd_callback unzstd_callback zstd_resumable unzstd_resumable zstd_into unzstd_into";
   begin
      Put_Line ("operation,pattern,plain_bytes,zstd_level,task_stack_bytes,secondary_stack_bytes");
      for Size of Split ("65536 1048576") loop
         for Op of Split ("idle alone_encode alone_decode deflate_one deflate_store inflate_one gzip_one gunzip_one "
                         & "raw_one deflate_filter inflate_filter deflate_chunked inflate_chunked zstd_one unzstd_one "
                         & "zstd_callback unzstd_callback zstd_resumable unzstd_resumable zstd_into unzstd_into "
                         & "zstd_arena unzstd_arena")
         loop
            Run (Probe, [U (Op), U (Size)]);
         end loop;
      end loop;
      for Level of Split ("1 10 19 22") loop
         for Op of Split ("zstd_one zstd_into zstd_resumable unzstd_resumable") loop
            Run (Probe, [U (Op), U ("1048576"), U (Level)]);
         end loop;
      end loop;
      for Op of Split ("deflate_filter deflate_chunked inflate_chunked") loop
         Run (Probe, [U (Op), U ("65536"), U ("3"), U ("six_bit")]);
      end loop;
      for Op of Split (Basic) loop
         Run (Probe, [U (Op), U ("1048576"), U ("3"), U ("six_bit")]);
      end loop;
      for Size of Split ("65536 131071 131072") loop
         Run (Probe, [U ("unzstd_arena_exact"), U (Size), U ("3"), U ("six_bit")]);
      end loop;
   end Stack;

   procedure Heap is
      Probe : constant String := "obj/heap_audit/stack_audit/measure_heap";
      Mode : constant String := Arg (3);
   begin
      Put_Line ("codec,direction,plain_bytes,refuse_at,calls,peak_bytes,prepared_bytes,live_bytes,outcome,status");
      for Codec of Split ("zlib_stream stored gzip_stream deflate_stream zstd zstd_filtered zstd_prepared zstd_arena "
                         & "zip_file bzip2 lzma lzma2 alone ppmd")
      loop
         for Op in Direction loop
            declare
               Params : Args := [U (Codec), U (Label (Op)), U (Arg (2, "4096")), U ("0")];
               Row : constant String := Capture (Probe, Params);
               Calls : constant Natural := Number (Fields (Row).Element (5));
            begin
               Put_Line (Row);
               if Mode in "sample" | "sweep" then
                  for I in 1 .. Calls loop
                     if Mode = "sweep" or else Calls <= 100 or else I in 1 | (Calls + 1) / 2 | Calls then
                        Params (4) := U (Img (I));
                        if Status (Probe, Params) /= 0 then
                           Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                        end if;
                     end if;
                  end loop;
               end if;
            end;
         end loop;
      end loop;
   end Heap;

   procedure Matrix is
      Start : constant String := D.Current_Directory;
      Probe : constant String := D.Full_Name (Arg (3, "obj/heap_audit/stack_audit/measure_workers"));
      Base : constant String := Env.Value ("BASE_PROBE", "");
      Before : File_Type;
      Turn : Boolean := False;
      Work : constant String := Temp;

      procedure Measure (Codec, Corpus, Width, Size, Action : String) is
         Params : constant Args := [U (Codec), U (Corpus), U (Width), U (Size), U (Action)];
         Pair : constant Boolean := Is_Open (Before) and then Codec /= "alone";
      begin
         if Pair and not Turn then
            Put_Line (Before, Capture (Base, Params));
         end if;
         Run (Probe, Params);
         if Pair and Turn then
            Put_Line (Before, Capture (Base, Params));
         end if;
         if Pair then
            Turn := not Turn;
         end if;
      end Measure;

      function Inventory return Keys.Set is
         Result : Keys.Set;
         procedure Walk (Item : D.Directory_Entry_Type) is
            use type D.File_Kind;
         begin
            if D.Simple_Name (Item) not in "." | ".." then
               Result.Insert (D.Full_Name (Item));
               if D.Kind (Item) = D.Directory then
                  D.Search (D.Full_Name (Item), "", [others => True], Walk'Access);
               end if;
            end if;
         end Walk;
      begin
         D.Search (".", "", [others => True], Walk'Access);
         return Result;
      end Inventory;

      procedure Cleanup is
      begin
         if Is_Open (Before) then
            Close (Before);
         end if;
         D.Set_Directory (Start);
         D.Delete_Tree (Work);
      end Cleanup;
   begin
      Put_Line (Header);
      if Arg (2) = "bench" and then Base /= "" then
         Create (Before, Out_File, Env.Value ("BASE_CSV"));
         Put_Line (Before, Header);
      end if;
      D.Set_Directory (Work);
      if Arg (2) = "workers" then
         for Codec of Split ("raw lz4_frame bzip2_stream xz_stream zstd pk seven") loop
            declare
               use type Keys.Set;
               Archive : constant Boolean := Codec in "pk" | "seven";
               Target : constant String := (if Codec = "pk" then "output.zip" else "output.7z");
               Snapshot : Keys.Set;
            begin
               for Width of Split ("1 2 16") loop
                  Measure (Codec, "binary_v1", Width,
                           (if Archive then "4096" else Img (65_536 * Number (Width) + 13)), "audit");
               end loop;
               if Archive then
                  D.Copy_File (Target, "previous", "mode=overwrite");
                  Snapshot := Inventory;
               end if;
               Measure (Codec, "text", "2", "131085", "setup");
               Measure (Codec, "text", "2", "131085", "worker");
               if Archive then
                  Run ("cmp", [U ("previous"), U (Target)]);
                  Require (Inventory = Snapshot, "archive failure left temporary files");
               elsif Codec /= "zstd" then
                  for Action of Split ("slow cancel delivery") loop
                     Measure (Codec, "text", "2", "131085", Action);
                  end loop;
               end if;
            end;
         end loop;
         for Codec of Split ("raw lz4_frame bzip2_stream xz_stream zstd") loop
            Measure (Codec, "random", "2", (if Codec = "raw" then "32781" else "65549"), "audit");
         end loop;
      elsif Arg (2) = "bench" then
         for Codec of Split ("wrapped gz raw lz4_frame brotli_stream bzip2_stream xz_stream zstd alone") loop
            for Width of Split (if Codec in "raw" | "lz4_frame" | "bzip2_stream" | "xz_stream" | "zstd"
                                then "1 2" else "1")
            loop
               for Corpus of Split ("text repeated random binary_v1") loop
                  for Action of Split ("audit time time time") loop
                     Measure (Codec, Corpus, Width, "131085", Action);
                  end loop;
               end loop;
            end loop;
         end loop;
      else
         raise Constraint_Error with "matrix needs workers or bench";
      end if;
      Cleanup;
   exception
      when others =>
         Cleanup;
         raise;
   end Matrix;

   procedure Summarize is
      type Measurements is array (Direction) of Rates (1 .. 3);
      type Entry_Data is record
         Encoded, Bytes, Peak, Count : Natural := 0;
         Throughput : Measurements := [others => [others => 0.0]];
      end record;
      package Cases is new Ada.Containers.Indefinite_Ordered_Maps (String, Entry_Data);
      After, Before : Cases.Map;
      Common : Natural := 0;
      Wins : array (Direction) of Natural := [others => 0];

      procedure Load (Name : String; Data : in out Cases.Map) is
         procedure Read (Line : String) is
            F : constant Strings.Vector := Fields (Line);
            Key : constant String := Join (F, 4);
            Item : Entry_Data;
         begin
            Require (F.Last_Index = 16 and then F (6) = "OK" and then Number (F (16)) = 0, "invalid row " & Key);
            if Data.Contains (Key) then
               Item := Data.Element (Key);
            else
               Item.Encoded := Positive (Number (F (7)));
               Item.Bytes := Positive (Number (F (4)));
            end if;
            Require (Number (F (7)) = Item.Encoded, "encoded size changed " & Key);
            if F (5) = "audit" then
               Require (Item.Peak = 0, "duplicate audit " & Key);
               Item.Peak := Positive (Number (F (15)));
            else
               Require (F (5) = "time" and then Item.Count < 3, "invalid timing row " & Key);
               Item.Count := Item.Count + 1;
               for Op in Direction loop
                  declare
                     Seconds : constant Long_Float := Real (F (8 + Direction'Pos (Op)));
                  begin
                     Require (Seconds > 0.0, "invalid duration " & Key);
                     Item.Throughput (Op) (Item.Count) := Long_Float (Item.Bytes) / (1_048_576.0 * Seconds);
                  end;
               end loop;
            end if;
            Data.Include (Key, Item);
         end Read;
      begin
         Lines (Name, Read'Access, Header => True);
         for Item of Data loop
            Require (Item.Peak > 0 and Item.Count = 3, "missing audit or timing");
            for Op in Direction loop
               Sort (Item.Throughput (Op));
            end loop;
         end loop;
      end Load;
   begin
      Load (Arg (2), After);
      if Arg (3) /= "" then
         Load (Arg (3), Before);
      end if;
      Put_Line ("codec,corpus,workers,bytes,encoded,ratio,peak_encode_heap,"
                & "encode_min,encode_median,encode_max,encode_baseline_median,"
                & "decode_min,decode_median,decode_max,decode_baseline_median");
      for Position in After.Iterate loop
         declare
            Key : constant String := Cases.Key (Position);
            Item : constant Entry_Data := Cases.Element (Position);
         begin
            Put (Key & "," & Img (Item.Encoded) & ","
                 & Decimal (Long_Float (Item.Encoded) / Long_Float (Item.Bytes), 6) & "," & Img (Item.Peak));
            if Before.Contains (Key) then
               Common := Common + 1;
            end if;
            for Op in Direction loop
               for Speed of Item.Throughput (Op) loop
                  Put ("," & Decimal (Speed));
               end loop;
               if Before.Contains (Key) then
                  declare
                     Baseline : constant Long_Float := Before.Element (Key).Throughput (Op) (2);
                  begin
                     Put ("," & Decimal (Baseline));
                     if Item.Throughput (Op) (2) > Baseline then
                        Wins (Op) := Wins (Op) + 1;
                     end if;
                  end;
               else
                  Put (",new");
               end if;
            end loop;
            New_Line;
         end;
      end loop;
      for Op in Direction loop
         Put_Line (Standard_Error, Label (Op) & " faster " & Img (Wins (Op)) & "/" & Img (Common));
      end loop;
   end Summarize;

   procedure Frames is
      function Less (A, B : String) return Boolean is
         Left : constant Natural := Number (Split (A, ASCII.HT).First_Element);
         Right : constant Natural := Number (Split (B, ASCII.HT).First_Element);
      begin
         return (if Left = Right then A < B else Left > Right);
      end Less;
      package Ordering is new Strings.Generic_Sorting (Less);
      Rows : Strings.Vector;
      procedure Add (Line : String) is
         F : constant Strings.Vector := Split (Line, ASCII.HT);
      begin
         Rows.Append (F (2) & ASCII.HT & F (3) & ASCII.HT & D.Simple_Name (F (1)));
      end Add;
   begin
      for Name of Names ("obj/release/stack_audit", "*.su") loop
         Lines (Name, Add'Access);
      end loop;
      Require (not Rows.Is_Empty, "build the stack audit first");
      Ordering.Sort (Rows);
      for Row of Rows loop
         Put_Line (Row);
      end loop;
   end Frames;

   procedure Sites is
      use Ada.Strings.Fixed;
      Dir : constant String := Arg (2, "obj/release/stack_sites");
      Titles : Lookup.Map;
      Found : Keys.Set;
      Symbol : Text;
      procedure Graph (Line : String) is
      begin
         if Index (Line, "bytes (dynamic)") > 0 and then Index (Line, "0 dynamic objects") > 0 then
            declare
               F : constant Strings.Vector := Split (Line, '"');
               Name : constant String := F (2);
               Start : constant Positive := Index (Name, ":", Ada.Strings.Backward) + 1;
            begin
               Titles.Include (Name (Start .. Name'Last), Split (F (4), '\').First_Element);
            end;
         end if;
      end Graph;
      procedure Optimization (Line : String) is
      begin
         if Index (Line, ";; Function ") = 1 then
            Symbol := U ("");
            for C of Split (Line).Element (4) loop
               if C not in '(' | ')' | ',' then
                  US.Append (Symbol, C);
               end if;
            end loop;
         elsif Index (Line, "builtin_alloca") > 0 and then Titles.Contains (Str (Symbol)) then
            declare
               Part : constant String := D.Simple_Name (Split (Line).First_Element);
               Loc : constant String := (if Ends (Part, "]") then Part (1 .. Part'Last - 1) else Part);
               Pos : constant Natural := Index (Line, "] ", Ada.Strings.Backward);
               Rest : constant String := (if Pos = 0 then Line else Line (Pos + 2 .. Line'Last));
               Name : constant String := Split (Split (Rest).First_Element, '.').First_Element;
               Generated : constant Boolean := Name'Length > 1 and then Name (1) = '_'
                 and then (for all C of Name (2 .. Name'Last) => C in '0' .. '9');
            begin
               Put_Line (Titles.Element (Str (Symbol)) & ASCII.HT & Loc & ASCII.HT
                         & (if Generated then "(generated)" else Name));
               Found.Include (Str (Symbol));
            end;
         end if;
      end Optimization;
   begin
      for File of Names (Dir, "*.ci") loop
         Lines (File, Graph'Access);
      end loop;
      Require (not Titles.Is_Empty, "no dynamic allocation sites");
      for File of Names (Dir, "*.optimized") loop
         Lines (File, Optimization'Access);
      end loop;
      for Position in Titles.Iterate loop
         Require (Found.Contains (Lookup.Key (Position)), "missing optimized allocation for " & Lookup.Key (Position));
      end loop;
   end Sites;

   procedure Resources is
      Root : constant String := D.Current_Directory;
      Driver : constant String := D.Full_Name (Ada.Command_Line.Command_Name);
      Work : constant String := Temp;
      Options : constant Args :=
        [U ("--subdirs=stack_audit"), U ("-cargs:Ada"), U ("-fstack-usage"), U ("-fcallgraph-info=su,da")];
      procedure Cleanup is
      begin
         D.Set_Directory (Root);
         D.Delete_Tree (Work);
      end Cleanup;
   begin
      Run ("alr", Args'[U ("--non-interactive"), U ("build"), U ("--release"), U ("--")] & Options);
      for Project of Split ("tools/heap_audit/heap.gpr tools/stack_audit/audit.gpr") loop
         Run ("alr", Args'[U ("exec"), U ("--"), U ("gprbuild"), U ("-P"), U (Project), U ("-p")] & Options);
      end loop;
      D.Set_Directory (Work);
      Run ("timeout", [U ("30"), U (Root & "/obj/heap_audit/stack_audit/check_failures")]);
      D.Set_Directory (Root);
      Run (Driver, [1 => U ("stack")], Work & "/stack.csv");
      Check ("check-stack", Work & "/stack.csv");
      Run (Driver, [U ("matrix"), U ("workers")], Work & "/workers.csv");
      Check ("check-workers", Work & "/workers.csv");
      Run (Driver, [U ("heap"), U ("4096"), U ("sweep")], Work & "/heap.csv");
      Cleanup;
      Put_Line ("Stack, worker and heap checks passed");
   exception
      when others =>
         Cleanup;
         raise;
   end Resources;
begin
   if Arg (1) = "resources" then
      Resources;
   elsif Arg (1) in "check-stack" | "check-workers" | "check-performance" then
      Check (Arg (1), Arg (2));
   elsif Arg (1) = "heap" then
      Heap;
   elsif Arg (1) = "stack" then
      Stack;
   elsif Arg (1) = "matrix" then
      Matrix;
   elsif Arg (1) = "summarize" then
      Summarize;
   elsif Arg (1) = "frames" then
      Frames;
   elsif Arg (1) = "sites" then
      Sites;
   else
      raise Constraint_Error with "expected heap, stack, frames, sites, matrix, summarize or check-*";
   end if;
exception
   when E : others =>
      Put_Line (Standard_Error, Ada.Exceptions.Exception_Message (E));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Audit_Driver;
