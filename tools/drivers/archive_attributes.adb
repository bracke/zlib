with Ada.Text_IO;
with Binary_Files; use Binary_Files;
with Driver_Support; use Driver_Support;

procedure Archive_Attributes is
   Root : constant String := D.Current_Directory;
   Tool : constant String := D.Full_Name (Arg (1, "tools/bin/codec_interop_check"));
   Work : constant String := Temp;
   Platform : constant String := Capture ("uname", [U ("-s")]);
   Readers : constant Strings.Vector := Split ("directory image");

   procedure Link (Name, Target : String) is
   begin
      Require (Capture ("readlink", [U (Name)]) = Target, "wrong target for " & Name);
   end Link;

   procedure Stamp (Name : String) is
      Options : constant Args := Words (if Platform in "Darwin" | "FreeBSD" then "-f %m" else "-c %Y");
   begin
      Require (Capture ("stat", Options & U ("first")) = Capture ("stat", Options & U (Name)),
               "wrong timestamp on " & Name);
   end Stamp;

   procedure Attributes (Fmt : String) is
      Src : constant String := "src-" & Fmt;
      Dest : constant String := "attrs-" & Fmt;
      Plain : constant String := "normal-" & Fmt;
      Archive : constant String := "attrs." & Fmt;
      procedure Compare (Name : String; Options : Args) is
      begin
         Run (Name, Options & U (Src & "/file"), "expected");
         Run (Name, Options & U (Dest & "/file"), "actual");
         Run ("cmp", Words ("expected actual"));
      end Compare;
   begin
      D.Create_Directory (Src);
      D.Copy_File ("file", Src & "/file");
      Run ("ln", Words (Src & "/file " & Src & "/other"));
      Run ("setfattr", Words ("-n user.binary -v 0x00ff3b0a " & Src & "/file"));
      Run ("setfacl", Words ("-m u:65534:r-- " & Src & "/file"));
      Run ("chmod", Words ("u-w " & Src & "/file"));
      Run (Tool, Words ("--posix-" & Fmt & " " & Src & " " & Archive & " " & Dest));
      Run ("7z", Words ("t " & Archive), "listing");
      Run ("test", Words (Dest & "/file -ef " & Dest & "/other"));
      Compare ("getfacl", [U ("-cn")]);
      Compare ("getfattr", Words ("--only-values -n user.binary"));
      Compare ("stat", [U ("-c"), U ("%u %g")]);
      Run (Tool, Words ("--directory " & Archive & " " & Plain));
      Run ("test", Words ("! " & Plain & "/file -ef " & Plain & "/other"));
      Require (Status ("getfattr", Words ("-n user.binary " & Plain & "/file"), "log", True) = 1,
               "unexpected extended attributes");
   end Attributes;

   procedure Chain (Base, Suffix : String) is
   begin
      for Reader of Readers loop
         declare
            Dest : constant String := Base & "-" & Reader;
         begin
            Run (Tool, Words ("--" & Reader & " " & Base & Suffix & " " & Dest));
            Link (Dest & "/second", "first");
            if Suffix = ".7z" then
               Link (Dest & "/earlier", "second");
               Link (Dest & "/first", "file");
               Run ("cmp", Words ("file " & Dest & "/earlier"));
            else
               Run ("cmp", Words ("file " & Dest & "/second"));
            end if;
         end;
      end loop;
   end Chain;
begin
   D.Set_Directory (Work);
   Save ("file", "data" & ASCII.LF);
   Run ("ln", Words ("-s file first"));
   Run ("ln", Words ("-s first second"));
   Run ("touch", Words ("-h -t 202002020202.02 first"));
   for Fmt of Split ("zip 7z") loop
      Run (Tool, Words ("--write-" & Fmt & " first link." & Fmt & " first"));
      for Reader of Readers loop
         Run (Tool, Words ("--" & Reader & " link." & Fmt & " " & Fmt & "-" & Reader));
         Link (Fmt & "-" & Reader & "/first", "file");
         Stamp (Fmt & "-" & Reader & "/first");
      end loop;
      Run (Tool, Words ("--entry link." & Fmt & " first named-" & Fmt));
      Stamp ("named-" & Fmt);
      if Platform = "Linux" then
         Attributes (Fmt);
      end if;
   end loop;
   Run ("zip", Words ("-qy first.zip file first second"));
   Run ("zip", Words ("-qy second.zip file second first"));
   Chain ("first", ".zip");
   Chain ("second", ".zip");
   Run ("ln", Words ("-s second earlier"));
   Run (Tool, Words ("--link-chain native.7z"));
   Chain ("native", ".7z");
   if Locate ("7zz") /= "" or else (Platform /= "Darwin" and then Locate ("7z") /= "") then
      Run ((if Locate ("7zz") /= "" then "7zz" else "7z"), Words ("a -snl links.7z earlier file first second"), "log");
      Chain ("links", ".7z");
   end if;
   D.Create_Directory ("out");
   D.Create_Directory ("elsewhere");
   Run ("ln", Words ("-s ../elsewhere out/replacement"));
   Run (Tool, Words ("--write-zip file race.zip sub/file"));
   Run (Tool, Words ("--rename-parent race.zip"));
   Require (not D.Exists ("elsewhere/file"), "followed replacement");
   Run ("cmp", Words ("file out/original/file"));
   D.Set_Directory (Root);
   Run ("rm", [U ("-rf"), U ("--"), U (Work)]);
   Ada.Text_IO.Put_Line ("Archive attribute checks passed");
exception
   when others =>
      D.Set_Directory (Root);
      Ada.Text_IO.Put_Line ("Inspect " & Work);
      raise;
end Archive_Attributes;
