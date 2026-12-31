with Ada.Text_IO;
with Binary_Files; use Binary_Files;
with Driver_Support; use Driver_Support;
with Interfaces.C; use Interfaces.C;
with System;

--  Built explicitly on Windows. The link's own FILETIME and reparse data
--  must survive extraction even though the destination target is absent.
procedure Windows_Attributes is
   subtype DWORD is unsigned;
   type Attributes is array (0 .. 8) of DWORD with Convention => C;
   function Query (Name : char_array; Level : int; Info : out Attributes) return int
     with Import, Convention => Stdcall, External_Name => "GetFileAttributesExA";
   function Open (Name : char_array; Mode, Share : DWORD; Security : System.Address;
                  Creation, Flags : DWORD; Template : System.Address) return System.Address
     with Import, Convention => Stdcall, External_Name => "CreateFileA";
   function Control (Handle : System.Address; Code : DWORD; Input : System.Address; Size : DWORD;
                     Output : System.Address; Capacity : DWORD; Used : out DWORD; Overlap : System.Address) return int
     with Import, Convention => Stdcall, External_Name => "DeviceIoControl";
   function Close (Handle : System.Address) return int
     with Import, Convention => Stdcall, External_Name => "CloseHandle";
   Root : constant String := D.Current_Directory;
   Tool : constant String := D.Full_Name ("tools/bin/codec_interop_check.exe");
   Work : constant String := Temp;
   Original : Attributes;

   procedure Verify (Name : String) is
      Info : Attributes;
      Buffer : aliased String (1 .. 16_384);
      Used : DWORD;
      Null_Ptr : constant System.Address := System.Null_Address;
      Handle : constant System.Address := Open (To_C (Name), 0, 7, Null_Ptr, 3, 16#0020_0000#, Null_Ptr);
      Code : constant int := Control (Handle, 16#900A8#, Null_Ptr, 0, Buffer'Address, Buffer'Length, Used, Null_Ptr);
      Data : Text;
   begin
      Require (Close (Handle) /= 0 and then Code /= 0 and then Used >= 20, "cannot read link");
      Data := U (Buffer (1 .. Natural (Used)));
      Require (Get (Data, 0) = 16#A000_000C# and then Get (Data, 10, 2) = 8
               and then Slice (Data, 20 + Natural (Get (Data, 8, 2)), 8) = Unhex ("660069006c006500"),
               "link target mismatch");
      Require (Query (To_C (Name), 0, Info) /= 0 and then Info (5 .. 6) = Original (5 .. 6), "link time mismatch");
   end Verify;
begin
   D.Set_Directory (Work);
   Save ("file", "data" & ASCII.CR & ASCII.LF);
   Run ("cmd.exe", Words ("/d /c mklink pointer file"));
   Require (Query (To_C ("pointer"), 0, Original) /= 0, "cannot read original timestamp");
   for Fmt of Split ("zip 7z") loop
      Run (Tool, Words ("--write-" & Fmt & " pointer links." & Fmt & " pointer"));
      for Reader of Split ("image directory") loop
         Run (Tool, Words ("--" & Reader & " links." & Fmt & " " & Fmt & "-" & Reader));
         Verify (Fmt & "-" & Reader & "\pointer");
      end loop;
      Run (Tool, Words ("--write-" & Fmt & " file file." & Fmt & " sub/file"));
      D.Create_Directory ("outside-" & Fmt);
      Run ("cmd.exe", Words ("/d /c mklink /J " & Fmt & "-image\sub outside-" & Fmt));
      Require (Status (Tool, Words ("--directory file." & Fmt & " " & Fmt & "-image")) > 0
               and then not D.Exists ("outside-" & Fmt & "/file"), "followed junction");
      Run ("cmd.exe", Words ("/d /c rmdir " & Fmt & "-image\sub"));
   end loop;
   D.Set_Directory (Root);
   D.Delete_Tree (Work);
   Ada.Text_IO.Put_Line ("Archive attribute checks passed");
exception
   when others =>
      D.Set_Directory (Root);
      Ada.Text_IO.Put_Line ("Inspect " & Work);
      raise;
end Windows_Attributes;
