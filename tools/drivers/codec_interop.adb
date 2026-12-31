with Ada.Environment_Variables;
with Ada.Strings.Fixed;
with Ada.Text_IO; use Ada.Text_IO;
with Binary_Files; use Binary_Files;
with Driver_Support; use Driver_Support;
with GNAT.OS_Lib;

procedure Codec_Interop is
   use type US.Unbounded_String;
   use type D.File_Size;
   function Env (Key : String) return String is (Ada.Environment_Variables.Value (Key, ""));
   Root : constant String := D.Current_Directory;
   Mandatory : constant Boolean := Arg (1) = "--required";
   Source : constant String := D.Full_Name (Arg ((if Mandatory then 2 else 1), "README.md"));
   Tool : constant String := Root & "/tools/bin/codec_interop_check";
   Work : constant String := Temp;
   Formats : constant Strings.Vector := Split ("7z zip");
   Readers : constant Strings.Vector := Split ("directory image");
   Linux : constant Boolean := Capture ("uname", [U ("-s")]) = "Linux";
   function Directory (Key : String) return String is
     (if Env (Key) = "" then "" else D.Full_Name (Env (Key)));
   Legacy : constant String := Directory ("LEGACY_ZIP_FIXTURES_DIR");
   Rars : constant String := Directory ("RAR_FIXTURES_DIR");
   Volumes : constant String := Directory ("VOLUME_FIXTURES_DIR");

   --  Split only fixed test arguments. Caller paths and archive member names
   --  go directly into argument vectors.
   procedure Check (Params : String) is
   begin
      Run (Tool, Words (Params));
   end Check;

   procedure Seven (Params : String) is
   begin
      Run ("7z", Words (Params), "listing");
   end Seven;

   procedure Same (A, B : String) is
   begin
      Run ("cmp", [U (A), U (B)]);
   end Same;

   procedure Decode (Program, Params : String; Expected : String := "tail") is
   begin
      Run (Program, Words (Params), "back");
      Same (Expected, "back");
   end Decode;

   function Files (Path, Pattern : String) return Args is
      Matches : constant Strings.Vector := Names (D.Full_Name (Path), Pattern);
   begin
      Require (not Matches.Is_Empty, "no files matching " & Pattern);
      return Result : Args (1 .. Matches.Last_Index) do
         for I in Result'Range loop
            Result (I) := U (Matches (I));
         end loop;
      end return;
   end Files;

   procedure Parts (Name, Expected, Base : String) is
   begin
      Run (Tool, [U ("--zip-parts"), U (Name), U (Expected)] & Files (".", Base & ".z[0-9]*") &
                 U (D.Full_Name (Base & ".zip")));
   end Parts;

   procedure Prefix (Name, Target : String; Padding : Natural := 0) is
      Data : Text := U ("MZ");
   begin
      for I in 1 .. Padding loop
         US.Append (Data, ASCII.NUL);
      end loop;
      Save (Target, Data & Load (Name));
   end Prefix;

   procedure Split_Zip is
      procedure Inspect (Path : String) is
         procedure Member (Name : String) is
         begin
            Run ("unzip", [U ("-p"), U (Path), U (Name)], "ref");
            Run (Tool, [U ("--zip-parts"), U (Name), U ("ref"), U (Path)]);
         end Member;
      begin
         Run ("unzip", [U ("-Z1"), U (Path)], "names");
         Lines ("names", Member'Access);
      end Inspect;
   begin
      if Legacy /= "" then
         Inspect (Legacy & "/SHRUNK.ZIP");
         for Path of Files (Legacy, "imploding-*.zip") loop
            Inspect (Str (Path));
         end loop;
         Inspect (Legacy & "/lorem-ipsum-implode.zip");
      end if;
      Save ("crossing", String'(1 .. 149 * 1024 => ASCII.NUL));
      if Locate ("zip") /= "" then
         Run ("zip", Words ("-q -0 -s 64k set.zip crossing tail"));
         Run ("zip", Words ("-q -0 flat.zip crossing tail"));
         Check ("--split flat.zip made.zip");
         Seven ("t made.zip");
         Prefix ("flat.zip", "prefixed.zip", 88);
         Check ("--directory prefixed.zip zip-prefix");
         Same ("tail", "zip-prefix/tail");
         Check ("--split prefixed.zip shifted.zip");
         Seven ("t shifted.zip");
         Decode ("7z", "x -so shifted.zip tail");
         for Name of Split ("crossing tail") loop
            Parts (Name, Name, "made");
            Parts (Name, Name, "set");
         end loop;
      end if;
      Seven ("a -tzip -mx0 -v64k segment.zip crossing tail");
      Run (Tool, Words ("--zip-parts crossing crossing") & Files (".", "segment.zip.[0-9]*"));
   end Split_Zip;

   function Metadata (Path : String) return String is
     (Capture ("stat", (if Linux then [U ("-c"), U ("%a %Y")] else [U ("-f"), U ("%Lp %m")]) & U (Path)));

   procedure Links (Fmt : String) is
      procedure Entry_Test (Name : String) is
      begin
         Check ("--write-" & Fmt & " " & Name & " chain/" & Name & "." & Fmt & " " & Name);
         Check ("--entry chain/" & Name & "." & Fmt & " " & Name & " " & Name & "-" & Fmt);
      end Entry_Test;
      procedure Reject (Params : String) is
      begin
         Require (Status (Tool, Words (Params), "failure", True) > 0, "accepted unsafe path " & Params);
      end Reject;
   begin
      Check ("--write-" & Fmt & " tree/sub/run chain/run." & Fmt & " run");
      Check ("--entry chain/run." & Fmt & " run run-" & Fmt);
      Require (Metadata ("run-" & Fmt) = Metadata ("tree/sub/run"), "entry metadata");
      if Linux then
         Run ("touch", Words ("-d @1600000000.1234567 precise"));
         Entry_Test ("precise");
         Require (Capture ("stat", Words ("-c %y precise-" & Fmt)) =
                  Capture ("stat", Words ("-c %y precise")), "timestamp precision");
      end if;
      Entry_Test ("dangling");
      Require (Capture ("readlink", [U ("dangling-" & Fmt)]) = "missing", "dangling link");
      if Fmt = "zip" and then Locate ("zip") /= "" then
         Run ("zip", Words ("-qy chain/links.zip tail links/up"));
      else
         Seven ("a -snl chain/links." & Fmt & " tail links/up");
      end if;
      for Reader of Readers loop
         declare
            Dest : constant String := "links-" & Fmt & "-" & Reader;
            Read : constant String := "--" & Reader & " chain/";
         begin
            Check (Read & "links." & Fmt & " " & Dest);
            Require (Capture ("readlink", [U (Dest & "/links/up")]) = "../tail", "relative link");
            Same ("tail", Dest & "/links/up");
            for Link of Split ("links/escape absolute") loop
               Check ("--write-" & Fmt & " " & Link & " chain/unsafe." & Fmt & " " & Link);
               Reject (Read & "unsafe." & Fmt & " " & Dest);
               Run ("test", Words ("! -L " & Dest & "/" & Link));
            end loop;
            D.Create_Directory (Dest & "/other");
            Run ("ln", Words ("-s other " & Dest & "/tree"));
            Reject (Read & "tree." & Fmt & " " & Dest);
            Require (not D.Exists (Dest & "/other/sub"), "followed existing link");
         end;
      end loop;
   end Links;

   procedure Trees is
   begin
      D.Create_Directory ("chain");
      Save ("odd", "1234567");
      for W of Split ("2 4") loop
         Seven ("a -t7z -m0=Swap" & W & " chain/raw-" & W & ".7z odd");
         Check ("--directory chain/raw-" & W & ".7z raw-" & W);
         Same ("odd", "raw-" & W & "/odd");
         Check ("--swap" & W & " odd chain/native-" & W & ".7z odd");
         Decode ("7z", "x -so chain/native-" & W & ".7z odd", "odd");
      end loop;
      D.Create_Path ("tree/sub");
      D.Copy_File ("tail", "tree/sub/run");
      Run ("chmod", Words ("751 tree/sub/run"));
      Run ("chmod", Words ("750 tree/sub"));
      Run ("touch", Words ("-t 202002020202.02 tree/sub/run"));
      Run ("touch", Words ("-t 202104040404.04 tree/sub"));
      Run ("touch", Words ("-t 202206060606.06 tree"));
      for Fmt of Formats loop
         Seven ("a -t" & Fmt & " chain/tree." & Fmt & " tree");
         for Reader of Readers loop
            declare
               Dest : constant String := "tree-" & Reader & "-" & Fmt;
            begin
               Check ("--" & Reader & " chain/tree." & Fmt & " " & Dest);
               Same ("tree/sub/run", Dest & "/tree/sub/run");
               for Path of Split ("tree tree/sub tree/sub/run") loop
                  Require (Metadata (Path) = Metadata (Dest & "/" & Path), "metadata: " & Path);
               end loop;
            end;
         end loop;
         Seven ("a -t" & Fmt & " chain/empty." & Fmt & " *.absent");
         Check ("--directory chain/empty." & Fmt & " empty-" & Fmt);
      end loop;
      D.Create_Path ("link-tests/chain");
      Run ("cp", Words ("-pR tree tail link-tests/"));
      Run ("cp", Words ("chain/tree.zip chain/tree.7z link-tests/chain/"));
      D.Set_Directory ("link-tests");
      D.Create_Directory ("links");
      Run ("ln", Words ("-s ../tail links/up"));
      Run ("ln", Words ("-s missing dangling"));
      Run ("ln", Words ("-s ../../outside links/escape"));
      Run ("ln", [U ("-s"), U (D.Full_Name ("tail")), U ("absolute")]);
      Check ("--group-7z dangling chain/group.7z member");
      Check ("--directory chain/group.7z group");
      Require (Capture ("readlink", [U ("group/member")]) = "missing", "group link");
      for Fmt of Formats loop
         Links (Fmt);
      end loop;
      D.Set_Directory (Work);
   end Trees;

   procedure Archives is
      Password : constant String := Unhex ("c3a6e69db1e4baacf09f9880");
      Member : constant String := Password (3 .. Password'Last) & ".txt";
   begin
      Seven ("a -t7z -mhe=on -p" & Password & " chain/locked.7z tail");
      Check ("--encrypted chain/locked.7z unlocked " & Password);
      Same ("tail", "unlocked/tail");
      Check ("--write-encrypted tail chain/native-locked.7z " & Password);
      Decode ("7z", "x -so -p" & Password & " chain/native-locked.7z tail");
      D.Copy_File ("tail", Member);
      Seven ("a -t7z chain/unicode.7z " & Member);
      Prefix ("chain/unicode.7z", "chain/sfx.7z", 1_048_576);
      Check ("--directory chain/sfx.7z unicode");
      Same ("tail", "unicode/" & Member);
      Seven ("a -tzip chain/inner.zip tail");
      Seven ("a -t7z -mx0 chain/outer.7z chain/inner.zip");
      Prefix ("chain/outer.7z", "chain/nested.7z");
      Check ("--directory chain/nested.7z nested");
      Same ("chain/inner.zip", "nested/chain/inner.zip");
      Check ("--write-7z tail chain/native.7z " & Member);
      Decode ("7z", "x -so chain/native.7z " & Member);
      Seven ("a -t7z -mhc=off -m0=Delta:1 -m1=Delta:2 -m2=Delta:3 -m3=Delta:4 " &
             "-m4=Delta:5 -m5=Delta:6 -m6=Delta:7 -m7=Delta:8 -m8=LZMA2 chain/nine.7z tail");
      Check ("--directory chain/nine.7z nine");
      Same ("tail", "nine/tail");
      if Locate ("rar") /= "" then
         Run ("head", Words ("-c 205824 /dev/urandom"), "secret");
         Run ("cat", Words ("secret secret secret secret"), "repeated");
         Run ("rar", Words ("a -idq -m3 -hpvalidation -v64k protected.rar repeated"));
         Run (Tool, Words ("--rar-secure repeated repeated validation") & Files (".", "protected.part*.rar"));
      end if;
      if Env ("LARGE_ARCHIVES") = "1" then
         D.Create_Directory ("large");
         Run ("truncate", Words ("-s 2147483741 large/a"));
         D.Copy_File ("tail", "large/z");
         D.Set_Directory ("large");
         Seven ("a -t7z -ms=off -mhc=off -mx0 large.7z a z");
         Check ("--large-7z large.7z result");
         Same ("z", "result");
         D.Set_Directory (Work);
      end if;
      if Env ("LARGE_RAR") = "1" then
         Check ("--rar7 wide.rar");
         Run ("unrar", Words ("t -idq -mdx6g wide.rar"));
      end if;
   end Archives;

   procedure Feed_Notes is
      package OS renames GNAT.OS_Lib;
      function Dup (FD : Integer) return Integer with Import, Convention => C, External_Name => "dup";
      function Dup2 (FD, Target : Integer) return Integer with Import, Convention => C, External_Name => "dup2";
      Input : constant OS.File_Descriptor := OS.Open_Read ("notes", OS.Binary);
      Old : constant Integer := Dup (0);
      Code : Integer;
   begin
      Require (Old >= 0 and then Dup2 (Integer (Input), 0) = 0, "redirect notes");
      OS.Close (Input);
      Code := Status ("zipnote", Words ("-w window.zip"));
      Require (Dup2 (Old, 0) = 0, "restore stdin");
      OS.Close (OS.File_Descriptor (Old));
      Require (Code = 0, "adding zip comments");
   end Feed_Notes;

   procedure Many is
      Notes : File_Type;
      procedure Comment (Line : String) is
      begin
         Put_Line (Notes, Line);
         if Line'Length >= 3 and then Line (Line'First .. Line'First + 2) = "@ f" then
            for I in 0 .. 199 loop
               Put_Line (Notes, Hex (I, 200, 10));
            end loop;
         end if;
      end Comment;
   begin
      D.Create_Directory ("many");
      D.Set_Directory ("many");
      for I in 1 .. 4_100 loop
         Save ("f" & Img (I), "entry " & Img (I) & ASCII.LF);
      end loop;
      Seven ("a -t7z -mx0 -mhc=off -ms=off -v64k ../many.7z f*");
      D.Set_Directory (Work);
      Check ("--many-7z many.7z.001 selected");
      Same ("selected", "many/f4100");
      if Locate ("zip") /= "" and then Locate ("zipnote") /= "" then
         D.Set_Directory ("many");
         Run ("zip", Words ("-q -0 ../window.zip") & Args'[for I in 100 .. 199 => U ("f" & Img (I))]);
         D.Set_Directory (Work);
         Run ("zipnote", [U ("window.zip")], "template");
         Create (Notes, Out_File, "notes");
         Lines ("template", Comment'Access);
         Close (Notes);
         Feed_Notes;
         Require (D.Size ("window.zip") > 4_000_000, "small directory");
         Check ("--window window.zip window");
         Same ("window/f199", "many/f199");
         Check ("--split window.zip catalogue.zip");
         Parts ("f199", "many/f199", "catalogue");
         Run ("zip", Words ("-q -s 0 catalogue.zip --out joined.zip"));
         Same ("window.zip", "joined.zip");
      end if;
   end Many;

   procedure Dictionary is
      Plain : constant Text := Load ("tail");
      Dict : constant Text := Byte (1) & Plain;
      Frame : constant Text := Load ("dictionary.z");
      Size : constant Natural := US.Length (Frame);
      N : constant Long_Long_Integer := Long_Long_Integer (Natural'Min (32_768, US.Length (Dict)));
      History : constant Text := U (Slice (Dict, US.Length (Dict) - Natural (N), Natural (N)));
      Wrapper : Text;
      function Adler (Data : Text) return Long_Long_Integer is
         A : Long_Long_Integer := 1;
         B : Long_Long_Integer := 0;
      begin
         for I in 1 .. US.Length (Data) loop
            A := (A + Get (Data, I - 1, 1)) mod 65_521;
            B := (B + A) mod 65_521;
         end loop;
         return B * 65_536 + A;
      end Adler;
      function Big (Offset : Natural; Width : Positive := 4) return Long_Long_Integer is
         Value : Long_Long_Integer := 0;
      begin
         for I in Offset .. Offset + Width - 1 loop
            Value := Value * 256 + Get (Frame, I, 1);
         end loop;
         return Value;
      end Big;
   begin
      Require (Size >= 10 and then Big (0, 1) = 120 and then Big (1, 1) / 32 mod 2 = 1
               and then Big (0, 2) mod 31 = 0 and then Big (2) = Adler (Dict) and then Big (Size - 4) = Adler (Plain),
               "invalid dictionary wrapper");
      Save ("expected", History & Plain);
      Run ("gzip", Words ("-nc expected"), "wrapper");
      Wrapper := Load ("wrapper");
      Save ("dictionary.gz", Slice (Wrapper, 0, 10) & Byte (0) & Little (N, 2) & Little (65535 - N, 2)
            & History & US.Unbounded_Slice (Frame, 7, Size - 4) & Slice (Wrapper, US.Length (Wrapper) - 8, 8));
      Decode ("gzip", "-dc dictionary.gz", "expected");
   end Dictionary;

   Architectures : constant String := "x86 arm armthumb ia64 sparc powerpc arm64";
   procedure Matrix is
      Count : Natural := 0;
      procedure Chain (Options, Native : String; Depth : Natural) is
         Reference : Text;
      begin
         for Kind of Split ("none crc32 crc64 sha256") loop
            Run ("xz", Words ("--check=" & Kind & Options & " --lzma2=dict=64KiB -c branches"), "part");
            US.Append (Reference, Load ("part"));
         end loop;
         Save ("reference.xz", Reference);
         Check ("--xz-chain branches reference.xz native.xz" & Native);
         Decode ("xz", "-dc native.xz", "four");
         D.Delete_File ("native.xz");
         Count := Count + 1;
         if Depth < 3 then
            for Pair of Split ("delta:Delta x86:X86 powerpc:PPC ia64:IA64 arm:ARM armthumb:Thumb " &
                               "sparc:SPARC arm64:ARM64") loop
               declare
                  Parts : constant Strings.Vector := Split (Pair, ':');
               begin
                  Chain (Options & " --" & Parts (1), Native & " XZ_" & Parts (2), Depth + 1);
               end;
            end loop;
         end if;
      end Chain;
   begin
      Run ("cat", Words ("branches branches branches branches"), "four");
      Chain ("", "", 0);
      Put_Line (Img (Count) & " XZ chains passed with all four checks in both directions");
   end Matrix;

   procedure XZ is
      procedure Native (Pattern, Expected : String) is
      begin
         for Name of Files (".", Pattern) loop
            if not Ends (Str (Name), "XZ_RISCV.xz") then
               Run ("xz", [U ("-dc"), Name], "back");
               Same (Expected, "back");
            end if;
         end loop;
      end Native;
      procedure Encode (Input, Levels : String) is
      begin
         for Level of Split (Levels) loop
            Check ("--xz-encode " & Input & " encoded.xz " & Level);
            Decode ("xz", "-dc encoded.xz", Input);
            D.Delete_File ("encoded.xz");
         end loop;
      end Encode;
   begin
      for Option of Split ("--check=none --check=crc32 --check=crc64 --check=sha256 --delta=dist=4") loop
         Run ("xz", Words ("--block-size=4096 " & Option & " --lzma2 -c tail"), "ref.xz");
         Check ("tail ./ ref.xz");
      end loop;
      for Arch of Split (Architectures) loop
         Run ("xz", Words ("--block-size=4096 --" & Arch & " --lzma2 -c tail"), "ref.xz");
         Check ("tail ./ ref.xz");
      end loop;
      Encode ("tail", "1 3 7 8 9");
      for Mode of Split ("extreme tuned") loop
         Check ("--xz-" & Mode & " tail special.xz 9");
         Decode ("xz", "-dc special.xz");
         D.Delete_File ("special.xz");
      end loop;
      Check ("--raw-lzma2 tail raw.lzma2 8");
      Decode ("xz", "--format=raw --lzma2=dict=64KiB -dc raw.lzma2");
      Run ("xz", Words ("--format=raw --lzma2=dict=64KiB,lc=1,lp=3,pb=4 -c tail"), "ref.lzma2");
      Check ("--decode-lzma2 ref.lzma2 raw.back " & Img (Integer (D.Size ("tail"))));
      Same ("raw.back", "tail");
      Save ("empty", "");
      Run ("xz", Words ("-c empty"), "empty.xz");
      Run ("xz", Words ("--threads=+1 --block-size=4096 -c tail"), "body.xz");
      Save ("sized.xz", Load ("empty.xz") & Little (0) & Load ("body.xz") & Load ("empty.xz"));
      Check ("tail ./ sized.xz");
      Save ("branches", Unhex ("e801000000000000000000eb01000094480000014000000100f000f800000090" &
                               "ef00000097000000e78000001731000801020304"));
      if Env ("XZ_MATRIX") = "1" then
         Matrix;
      end if;
      for Arch of Split (Architectures) loop
         Run ("xz", Words ("--" & Arch & "=start=4294967280 --lzma2 -c branches"), "branch.xz");
         Check ("branches ./ branch.xz");
      end loop;
      Check ("branches branch-");
      Native ("branch-XZ_*.xz", "branches");
      Run ("cat", Files (Root & "/src", "*.adb"), "source");
      Run ("xz", Words ("-1c source"), "packed");
      Run ("head", Words ("-c 65536 packed"), "part");
      Run ("cat", Words ("part part"), "mixed");
      Run ("xz", Words ("-c mixed"), "mixed.xz");
      Check ("mixed ./ mixed.xz");
      for Arch of Split (Architectures) loop
         Run ("xz", Words ("--check=sha256 --" & Arch & " --delta=dist=256 --lzma2=dict=4KiB -c mixed"), "filtered.xz");
         Check ("mixed ./ filtered.xz");
      end loop;
      Check ("--bz-blocks mixed parallel.bz2");
      Decode ("bzip2", "-dc parallel.bz2", "mixed");
      Encode ("mixed", "3 7 9");
      Check ("--xz-blocks mixed parallel.xz");
      Require (Ada.Strings.Fixed.Index (Capture ("xz", Words ("--robot --list parallel.xz")),
               "totals" & ASCII.HT & "1" & ASCII.HT & "2" & ASCII.HT) > 0, "XZ index");
      Check ("mixed ./ parallel.xz");
      Run ("xz", Words ("--block-size=32KiB --check=sha256 -c mixed"), "indexed.xz");
      Check ("mixed ./ indexed.xz");
      Decode ("xz", "-dc parallel.xz", "mixed");
      Decode ("xz", "--format=lzma -dc native.lzma");
      Decode ("xz", "--format=lzma -dc stream.lzma");
      Decode ("xz", "--format=lzma -dc branch-stream.lzma", "branches");
      Run ("xz", Words ("--format=lzma --lzma1=dict=4KiB -c tail"), "ref.lzma");
      Check ("tail ./ ref.lzma");
      Native ("XZ_*", "tail");
      Decode ("bzip2", "-dc BZIP2_STREAM");
   end XZ;

   procedure Zip is
   begin
      D.Copy_File ("tail", "data");
      for Codec of Split ("Copy Deflate Deflate64 BZip2 LZMA PPMd") loop
         declare
            Name : constant String := "reference-" & Codec & ".zip";
            Options : constant String := "a -tzip -mm=" & Codec & " ";
         begin
            Seven (Options & Name & " data");
            if Ada.Strings.Fixed.Index (Capture ("7z", Words ("l -slt " & Name)),
                "Method = " & (if Codec = "Copy" then "Store" else Codec)) = 0
            then
               Put_Line ("Stock encoder chose another method for " & Codec);
            end if;
            Check ("tail ./ " & Name);
            Check ("--directory " & Name & " ref-" & Codec);
            Same ("tail", "ref-" & Codec & "/data");
            for Mode of Split ("AES256 ZipCrypto") loop
               declare
                  Base : constant String := "protected-" & Codec & "-" & Mode;
               begin
                  Seven (Options & "-mem=" & Mode & " -pvalidation " & Base & ".zip data");
                  Check ("--encrypted " & Base & ".zip " & Base);
                  Same ("tail", Base & "/data");
               end;
            end loop;
         end;
      end loop;
      Check ("--encrypted aes-mixed.zip aes-mixed");
      for Name of Split ("one two") loop
         Same ("tail", "aes-mixed/" & Name);
         Decode ("7z", "x -pvalidation -so aes-mixed.zip " & Name);
      end loop;
      if Locate ("hwzip") /= "" then
         D.Create_Directory ("legacy");
         D.Set_Directory ("legacy");
         for Method of Split ("SHRINK REDUCE_1 REDUCE_2 REDUCE_3 REDUCE_4 IMPLODE") loop
            Run ("hwzip", Words ("extract ../ZIP_" & Method & ".zip"), "listing");
            Same ("../tail", "data");
            D.Delete_File ("data");
         end loop;
         Run ("cat", Words ("../tail ../tail ../tail ../tail"), "data");
         for Method of Split ("shrink reduce implode") loop
            declare
               Path : constant String := Method & ".zip";
               Id : constant Long_Long_Integer := (if Method = "shrink" then 1 elsif Method = "reduce" then 5 else 6);
            begin
               Run ("hwzip", Words ("create -m " & Method & " " & Path & " data"), "listing");
               Require (Get (Load (Path), 8, 1) = Id, "unexpected HWZip method");
               Run (Tool, Words ("--zip-parts data data") & U (D.Full_Name (Path)));
               Put_Line ("Verified HWZip " & Method);
            end;
         end loop;
         D.Set_Directory (Work);
      else
         Put_Line ("Skipped HWZip checks");
      end if;
      for Method of Split ("STORE DEFLATE BZIP2 LZMA PPMD SHRINK IMPLODE DEFLATE64 XZ") loop
         Decode ("7z", "x -pvalidation -so aes-ZIP_" & Method & ".zip data");
         Decode ("7z", "x -so ZIP_" & Method & ".zip data");
      end loop;
      if Locate ("bsdtar") /= "" then
         Decode ("bsdtar", "-xOf ZIP_ZSTANDARD.zip data");
      end if;
      if Locate ("brotli") /= "" then
         Decode ("brotli", "-dc word.br", "word");
         for Path of Files (".", "context.br*") loop
            Run ("brotli", [U ("-dc"), Path], "back");
            Same ("back", "context");
         end loop;
         Decode ("brotli", "-dc BROTLI_STREAM");
      end if;
      if Locate ("lz4") /= "" then
         Decode ("lz4", "-dc LZ4_FRAME");
         Decode ("lz4", "-dc LZ4_LINKED");
      end if;
   end Zip;

   procedure Seven_Zip is
      Options : constant String := "a -t7z -m0=BCJ2 -m1=LZMA2 -m2=LZMA -m3=LZMA -mb0:1 -mb0s1:2 -mb0s2:3 ";
   begin
      for Path of Files (".", "*.7z") loop
         declare
            Name : constant String := D.Simple_Name (Str (Path));
            Expected : constant String :=
              (if Ada.Strings.Fixed.Index (Name, "branch-") = 1 then "branches" else "tail");
         begin
            if Name in "graph.7z" | "branch-graph.7z" then
               Decode ("7z", "x -so " & Name & " data", Expected);
            else
               for Item of Split ("one two") loop
                  Decode ("7z", "x -so " & Name & " " & Item, Expected);
               end loop;
            end if;
         end;
      end loop;
      D.Copy_File (Root & "/src/zlib.ads", "one");
      D.Copy_File (Root & "/src/zlib.adb", "two");
      for Method of Split ("Copy LZMA LZMA2 PPMd BZip2 Deflate Deflate64") loop
         for Locked in Boolean loop
            declare
               Name : constant String := (if Locked then "aes-" else "") & Method;
            begin
               Seven ("a -t7z -ms=on -m0=" & Method & (if Locked then " -pvalidation " else " ") &
                      Name & ".7z one two");
               Check ((if Locked then "--encrypted " else "--directory ") & Name & ".7z " & Name);
               Same ("one", Name & "/one");
               Same ("two", Name & "/two");
            end;
         end loop;
      end loop;
      Run ("head", Words ("-c 262144") & U (Tool), "program");
      for Mode of Split ("raw plain encrypted") loop
         declare
            Name : constant String := "branch-" & Mode;
         begin
            Seven ((if Mode = "raw" then "a -t7z -m0=BCJ2 " else Options) &
                   (if Mode = "encrypted" then "-pvalidation " else "") & Name & ".7z program");
            Check ("--graph " & Name & ".7z program");
            Check ((if Mode = "encrypted" then "--encrypted " else "--directory ") & Name & ".7z " & Name);
            Same ("program", Name & "/program");
         end;
      end loop;
      for Filter of Split ("BCJ Delta:4 Swap2 Swap4") loop
         declare
            Key : constant String := Split (Filter, ':').First_Element;
         begin
            Seven ("a -t7z -ms=on -m0=" & Filter & " -m1=LZMA2 -mx=1 " & Key & ".7z program one");
            Check ("--directory " & Key & ".7z " & Key);
            Same ("program", Key & "/program");
            Same ("one", Key & "/one");
         end;
      end loop;
   end Seven_Zip;

   procedure Zstandard is
      Frame, Wrapped : Text;
   begin
      Run ("zstd", Words ("-q -c tail"), "frame");
      Run ("gzip", Words ("-nc tail"), "crc");
      Frame := Load ("frame");
      Wrapped := Load ("crc");
      for Method of Split ("93 20") loop
         declare
            Packed : constant Long_Long_Integer := Long_Long_Integer (US.Length (Frame));
            Header : constant String := Little (63, 2) & Little (0, 2) & Little (Long_Long_Integer'Value (Method), 2)
              & Little (0) & Slice (Wrapped, US.Length (Wrapped) - 8, 4)
              & Little (Packed) & Little (Long_Long_Integer (D.Size ("tail"))) & Little (4, 2) & Little (0, 2);
            Name : constant String := "zstd-" & Method & ".zip";
         begin
            Save (Name, Unhex ("504b0304") & Header & "data" & Frame &
                  Unhex ("504b0102") & Little (63, 2) & Header & String'(1 .. 14 => ASCII.NUL) & "data" &
                  Unhex ("504b05060000000001000100") & Little (50) & Little (34 + Packed) & Little (0, 2));
            Check ("tail ./ " & Name);
            Check ("--directory " & Name & " out-" & Method);
            Same ("tail", "out-" & Method & "/data");
         end;
      end loop;
   end Zstandard;

   procedure Optional_Fixtures is
      Prefix : constant String := Rars & "/test_read_format_rar";
      function Part (N : Positive) return String is
        ("This is the data from cabinet part " & Img (N) & "." & ASCII.LF);
      procedure Verify (Base : String) is
         Paths : constant Args := Files (Volumes, Base & ".part*.rar");
         procedure Member (Name : String) is
         begin
            Run ("unrar", Words ("p -inul") & Paths (1) & U (Name), "back");
            Run (Tool, [U ("--rar-parts"), U (Name), U ("back")] & Paths);
         end Member;
      begin
         Run ("unrar", Words ("lb -v") & Paths (1), "list");
         Run ("sort", Words ("-u list"), "names");
         Require (D.Size ("names") > 0, "missing volume names");
         Lines ("names", Member'Access);
      end Verify;
   begin
      if Rars /= "" then
         Run ("unrar", Words ("p -inul") & U (Prefix & "_filter.rar") & U ("bsdcat.exe"), "back");
         Run (Tool, [U ("--rar"), U (Prefix & "_filter.rar"), U ("bsdcat.exe"), U ("back")]);
         for Version of Split ("4 5") loop
            for Kind of Split ("encrypted encrypted_filenames solid_encrypted solid_encrypted_filenames") loop
               for Item of Split ("a b c d") loop
                  declare
                     Secret : constant String :=
                       (if Kind /= "encrypted" or else Item = "b" then "password"
                        elsif Item = "d" then "password2" else "");
                     Path : constant Text := U (Prefix & Version & "_" & Kind & ".rar");
                     Name : constant Text := U (Item & ".txt");
                  begin
                     Run ("unrar", Words ("p -inul") & U (if Secret = "" then "-p-" else "-p" & Secret)
                          & Path & Name, "back");
                     Run (Tool, [U ("--rar"), Path, Name, U ("back"), U (Secret)]);
                  end;
               end loop;
            end loop;
         end loop;
      end if;
      if Volumes /= "" then
         for Base of Split ("test_rar_multivolume_single_file test_rar_multivolume_multiple_files " &
                            "test_read_format_rar5_multiarchive test_read_format_rar5_multiarchive_solid") loop
            Verify (Base);
         end loop;
         declare
            Hard : constant Text := U (Volumes & "/test_read_format_rar5_hardlink.rar");
            Soft : constant Text := U (Volumes & "/test_read_format_rar5_symlink.rar");
            Cabs : constant Args := Files (Volumes, "multi_basic_pt[1-5].cab");
         begin
            Run ("unrar", Words ("p -inul") & Hard & U ("file.txt"), "back");
            Run (Tool, Words ("--rar-parts hardlink.txt back") & Hard);
            Save ("back", "file.txt");
            Run (Tool, Words ("--rar-parts symlink.txt back") & Soft);
            for I in 1 .. 3 loop
               Save ("back", (case I is
                                 when 1 => Part (1) & Part (2),
                                 when 2 => Part (3),
                                 when others => Part (4) & Part (5)));
               Run (Tool, Words ("--cab-parts test" & Img (I) & ".txt back") & Cabs);
            end loop;
         end;
      end if;
   end Optional_Fixtures;
begin
   Put_Line ("Codec fixtures in " & Work);
   D.Set_Directory (Work);
   if Mandatory then
      for Name of Split ("7z zip zipnote unzip gzip bzip2 xz zstd brotli lz4 bsdtar") loop
         Require (Locate (Name) /= "", "missing " & Name);
         if Name in "7z" | "zip" | "unzip" then
            Run (Name, Words (if Name = "7z" then "" else "-v"));
         elsif Name /= "zipnote" then
            Run (Name, [U ("--version")]);
         end if;
      end loop;
   end if;
   D.Copy_File (Source, "tail");
   Run (Tool, []);
   Check ("tail ./");
   Split_Zip;
   Trees;
   Archives;
   Many;
   Dictionary;
   XZ;
   Zip;
   Seven_Zip;
   if Locate ("zstd") /= "" then
      Zstandard;
   end if;
   Check ("--zip-count count.zip");
   Require (Ada.Strings.Fixed.Index (Capture ("7z", Words ("t count.zip")), "Folders: 65536") > 0, "ZIP64 count");
   Optional_Fixtures;
   D.Set_Directory (Root);
   Run ("rm", [U ("-rf"), U ("--"), U (Work)]);
   if Mandatory then
      Run (Root & "/tools/bin/seven_zip_interop_check", []);
   end if;
   Put_Line ("Codec checks passed");
end Codec_Interop;
