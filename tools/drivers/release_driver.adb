with Ada.Command_Line;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Ada.Text_IO; use Ada.Text_IO;
with Driver_Support; use Driver_Support;

procedure Release_Driver is
   package Env renames Ada.Environment_Variables;
   Root : constant String := D.Current_Directory;
   Work : constant String := Temp;

   function Version return String is
      Result : Text;
      procedure Read (Line : String) is
         S : constant String := Ada.Strings.Fixed.Trim (Line, Ada.Strings.Both);
         Parts : constant Strings.Vector := Split (S, '"');
      begin
         Require (Ada.Strings.Fixed.Index (S, "[pins") /= 1 and then Ada.Strings.Fixed.Index (S, "[[pins") /= 1
                  and then Ada.Strings.Fixed.Index (S, "[origin]") /= 1, "local release metadata");
         if Ada.Strings.Fixed.Index (S, "version = ") = 1 then
            Require (US.Length (Result) = 0 and then Parts.Last_Index = 3 and then Parts (3) = "", "invalid version");
            Result := U (Parts (2));
         end if;
      end Read;
   begin
      Lines ("alire.release.toml", Read'Access);
      declare
         Components : constant Strings.Vector := Split (Str (Result), '.');
         Tag : constant String := Env.Value ("RELEASE_TAG", "");
      begin
         Require (Components.Last_Index = 3, "expected a stable release version");
         for Item of Components loop
            Require (Item /= "" and then (for all C of Item => C in '0' .. '9'), "invalid version");
         end loop;
         Require (Tag = "" or else Tag = "v" & Str (Result), "tag does not match release");
      end;
      return Str (Result);
   end Version;

   procedure Append (Path, Value : String) is
      File : File_Type;
   begin
      Open (File, Append_File, Path);
      Put_Line (File, Value);
      Close (File);
   end Append;

   procedure Copy_Crypto (Destination : String) is
   begin
      D.Create_Directory (Destination);
      for File of Split ("alire.toml cryptolib.gpr src src-linux src-macos src-windows "
                         & "src-arch-generic src-arch-x86_64")
      loop
         Run ("cp", [U ("-R"), U (Root & "/../cryptolib/" & File), U (Destination)]);
      end loop;
   end Copy_Crypto;

   procedure Build is
   begin
      Run ("alr", [U ("--non-interactive"), U ("update")]);
      Run ("alr", [U ("--non-interactive"), U ("build")]);
   end Build;

   procedure Consumer (Source, Mode : String) is
      Dir : constant String := Work & "/consumer";
      Crate : constant String := Work & "/zlib";
   begin
      Require (Mode in "candidate" | "dependency" | "index", "expected candidate, dependency or index");
      D.Create_Path (Dir & "/src");
      D.Copy_File (Source & "/examples/lzma_alone_roundtrip.adb", Dir & "/src/lzma_alone_roundtrip.adb");
      D.Copy_File (Source & "/tools/drivers/consumer.gpr.in", Dir & "/consumer.gpr");
      D.Copy_File (Source & "/tools/drivers/consumer.toml.in", Dir & "/alire.toml");
      if Mode /= "index" then
         D.Create_Directory (Crate);
         Run ("cp", [U ("-R"), U (Source & "/src"), U (Source & "/zlib.gpr"), U (Source & "/LICENSE"), U (Crate)]);
         D.Copy_File (Source & "/alire.release.toml", Crate & "/alire.toml");
         Append (Dir & "/alire.toml", "[[pins]]" & ASCII.LF & "zlib = { path = ""../zlib"" }");
         if Mode = "candidate" then
            if not D.Exists (Work & "/cryptolib") then
               Copy_Crypto (Work & "/cryptolib");
            end if;
            Append (Dir & "/alire.toml", "cryptolib = { path = ""../cryptolib"" }");
         end if;
      end if;
      D.Set_Directory (Dir);
      Build;
      Run ("./bin/lzma_alone_roundtrip", []);
      D.Set_Directory (Root);
   end Consumer;

   procedure Package_Source (Output : String) is
      Name : constant String := "zlib-" & Version;
      Stage : constant String := Work & "/stage";
      Tree : constant String := Stage & "/" & Name;
      procedure Include (Path : String) is
         Target : constant String := Tree & "/" & Path;
      begin
         D.Create_Path (D.Containing_Directory (Target));
         D.Copy_File (Path, Target);
      end Include;
      procedure Group (Dir, Pattern : String) is
      begin
         for File of Names (Dir, Pattern) loop
            Include (Dir & "/" & D.Simple_Name (File));
         end loop;
      end Group;
      procedure Platform (Item : D.Directory_Entry_Type) is
      begin
         if D.Simple_Name (Item) not in "." | ".." then
            Group ("src/platform/" & D.Simple_Name (Item), "*.ad[bs]");
         end if;
      end Platform;
   begin
      D.Create_Path (Tree);
      D.Create_Path (Output);
      for File of Split ("LICENSE README.md llms.txt zlib.gpr alire.release.toml check_zlib/alire.toml "
                         & "examples/alire.toml examples/README.md tar_streams/alire.toml tar_streams/README.md "
                         & "tests/alire.release.toml tests/tests.gpr tests/fuzz_corpus/README.md "
                         & "tools/alire.toml tools/README.md")
      loop
         Include (File);
      end loop;
      D.Copy_File ("alire.release.toml", Tree & "/alire.toml");
      D.Copy_File ("tests/alire.release.toml", Tree & "/tests/alire.toml");
      Group ("docs", "*.md");
      Group ("docs", "*.csv");
      Group ("tests/fuzz_corpus", "*.hex");
      for Dir of Split ("docs check_zlib examples tar_streams tools tools/heap_audit tools/stack_audit tools/drivers")
      loop
         Group (Dir, "*.gpr");
      end loop;
      Group ("tools/drivers", "*.in");
      for Dir of Split ("src check_zlib/src examples tar_streams/src tests/src tools tools/fuzz "
                        & "tools/heap_audit tools/stack_audit tools/drivers")
      loop
         Group (Dir, "*.ad[bs]");
      end loop;
      D.Search ("src/platform", "", [D.Directory => True, others => False], Platform'Access);
      D.Set_Directory (Stage);
      Run ("tar", [U ("--format=gnu"), U ("--sort=name"), U ("--mtime=@0"), U ("--owner=0"), U ("--group=0"),
                   U ("--numeric-owner"), U ("--mode=a-x,a=rX,u+w"), U ("-cf"), U (Name & ".tar"), U (Name)]);
      Run ("gzip", [U ("-n"), U ("-9"), U (Name & ".tar")]);
      Run ("sha256sum", [1 => U (Name & ".tar.gz")], "SHA256SUMS");
      Run ("mv", [U ("-f"), U (Name & ".tar.gz"), U ("SHA256SUMS"), U (Output)]);
      D.Set_Directory (Output);
      Run ("sha256sum", [U ("-c"), U ("SHA256SUMS")]);
      D.Set_Directory (Root);
   end Package_Source;

   procedure Verify (Output : String) is
      Name : constant String := "zlib-" & Version;
      Tree : constant String := Work & "/" & Name;
      Rebuilt : constant String := Work & "/repeat";
   begin
      Package_Source (Rebuilt);
      for File of Split ("SHA256SUMS " & Name & ".tar.gz") loop
         Run ("cmp", [U (Output & "/" & File), U (Rebuilt & "/" & File)]);
      end loop;
      Run ("tar", [U ("-xzf"), U (Rebuilt & "/" & Name & ".tar.gz"), U ("-C"), U (Work)]);
      Run ("cmp", [U ("alire.release.toml"), U (Tree & "/alire.toml")]);
      for Pattern of Split ("alire config bin obj *.ali *.o .claude Multi_Member s.7z") loop
         Require (Capture ("find", [U (Tree), U ("-name"), U (Pattern), U ("-print"), U ("-quit")]) = "",
                  "unexpected packaged file " & Pattern);
      end loop;
      Copy_Crypto (Work & "/cryptolib");
      D.Create_Directory (Work & "/tmp");
      Env.Set ("TMPDIR", Work & "/tmp");
      D.Set_Directory (Tree & "/tests");
      Run ("cmp", [U ("alire.release.toml"), U ("alire.toml")]);
      Append ("alire.toml", "[[pins]]" & ASCII.LF & "cryptolib = { path = ""../../cryptolib"" }");
      Build;
      Run ("./bin/tests", []);
      D.Set_Directory (Root);
      Consumer (Tree, "candidate");
   end Verify;

   procedure HWZip (Destination : String) is
      Digest : constant String := "5a3fecfaf362972673d40ca0611622cfa94170c70029fbd8c9aa64a9e7d387ac";
   begin
      Require (Destination /= "" and then D.Exists (Destination), "supply an existing destination directory");
      D.Set_Directory (Work);
      Run ("curl", [U ("--fail"), U ("--location"), U ("--retry"), U ("3"), U ("-o"), U ("hwzip.zip"),
                    U ("https://www.hanshq.net/files/hwzip/hwzip-2.4.zip")]);
      Require (Capture ("sha256sum", [1 => U ("hwzip.zip")]) = Digest & "  hwzip.zip", "HWZip digest mismatch");
      Run ("unzip", [U ("-q"), U ("hwzip.zip")]);
      Run ("cc", [U ("generate_tables.c"), U ("-o"), U ("generate")]);
      Run ("./generate", [], "tables.c");
      Run ("cc", [U ("-O2"), U ("-DNDEBUG"), U ("-o"), U (Destination & "/hwzip"), U ("crc32.c"), U ("deflate.c"),
                  U ("huffman.c"), U ("hwzip.c"), U ("implode.c"), U ("lz77.c"), U ("reduce.c"), U ("shrink.c"),
                  U ("tables.c"), U ("zip.c")]);
      D.Set_Directory (Root);
   end HWZip;
begin
   Env.Set ("LC_ALL", "C");
   Env.Clear ("TAR_OPTIONS");
   Env.Clear ("GZIP");
   Require (Ada.Command_Line.Argument_Count <= 2, "too many arguments");
   if Arg (1) = "consumer" then
      Consumer (Root, Arg (2, "candidate"));
   elsif Arg (1) = "package" then
      Package_Source (D.Full_Name (Arg (2, "obj/packages")));
   elsif Arg (1) = "verify" then
      Verify (D.Full_Name (Arg (2, "obj/packages")));
   elsif Arg (1) = "hwzip" and then Arg (2) /= "" then
      HWZip (D.Full_Name (Arg (2)));
   else
      raise Constraint_Error with "expected package, verify, consumer or hwzip";
   end if;
   D.Delete_Tree (Work);
exception
   when E : others =>
      D.Set_Directory (Root);
      if D.Exists (Work) then
         D.Delete_Tree (Work);
      end if;
      Put_Line (Standard_Error, Ada.Exceptions.Exception_Message (E));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
end Release_Driver;
