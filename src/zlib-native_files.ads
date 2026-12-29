--  Support level: private internal implementation.
--
--  Every by-path file and directory operation of the crate goes through here:
--  opening and creating Stream_IO files, asking whether a path exists and what
--  it is, its size and times, creating, deleting, renaming and listing.
--
--  GNAT's Windows runtime refuses a path longer than 260 characters in
--  System.File_IO (Stream_IO Open and Create raise Name_Error "file name too
--  long"), Ada.Directories and GNAT.OS_Lib, before Windows is ever asked, so
--  an archive deep in a tree could be neither read nor extracted there. The
--  Windows body therefore talks to the wide Win32 and CRT entry points itself,
--  with the path converted to UTF-16 and, when long, given the \\?\ form of
--  Zlib.Windows_Paths. The POSIX body hands every call to the Ada and GNAT
--  libraries unchanged, which have no such limit there.
--
--  Paths are UTF-8 text, the same as everywhere else in the crate. Failures
--  raise the Ada.IO_Exceptions exceptions the matching Ada.Directories or
--  Stream_IO call raises, so callers handle them as before.
with Interfaces.C_Streams;
with Ada.Finalization;
with Ada.Containers.Vectors;
with System;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Calendar;
with Ada.Strings.Unbounded;

package Zlib.Native_Files is

   subtype File_Size is Ada.Directories.File_Size;
   --  A file's length in bytes.

   type File_Kind is (Missing, Directory, Ordinary_File, Special_File);
   --  What a path names; Missing when nothing can be found there.

   function Kind (Path : String) return File_Kind;
   --  What Path names; Missing when nothing can be found there, including
   --  when a parent cannot be read. Like Ada.Directories.Exists, raises
   --  Name_Error when Path is not a valid path name (empty, or holding NUL).

   function Exists (Path : String) return Boolean is (Kind (Path) /= Missing);
   --  Whether anything is found at Path; Name_Error as for Kind.

   function Size (Path : String) return File_Size;
   --  The length of the ordinary file at Path. Raises Name_Error when Path is
   --  not an ordinary file.

   function Modification_Time (Path : String) return Ada.Calendar.Time;
   --  When the file or directory at Path was last modified. Raises Name_Error
   --  when nothing is there, Use_Error when the time cannot be read.

   type Directory_Guard is limited private;
   procedure Pin (Guard : in out Directory_Guard; Directory_Path : String; Create : Boolean := False);
   function Child (Guard : Directory_Guard; Name : String) return String;
   procedure Create_Extraction_Path (Directory_Path : String);

   function Same_File (Source : Ada.Streams.Stream_IO.File_Type; Path : String) return Boolean;
   --  Compare the open source with an existing destination, following aliases.

   function Is_Link (Path : String) return Boolean;
   function Link_Data (Path : String) return Byte_Array;
   function Create_Link (Guard : Directory_Guard; Path, Target : String) return Boolean;
   --  Create exclusively. Never replace an existing path or follow its leaf.

   procedure Source_Attributes (Path : String; Item : in out Seven_Zip_Entry_Metadata);
   --  Add source mode and precision available from the host, without
   --  following a symbolic link to its referent.

   function Is_Owner_Writable (Path : String) return Boolean;
   --  Whether the file or directory at Path may be written by its owner (on
   --  Windows: whether it lacks the read-only attribute). False when missing.

   procedure Set_Permissions (Guard : Directory_Guard; Path : String; Mode : Natural);
   --  Apply only the low nine Unix access bits. Windows maps a missing
   --  owner write bit to the read-only attribute.

   procedure Set_Modification_Time
     (Guard : Directory_Guard; Path : String; Unix_Seconds : Long_Long_Integer; Fraction : Natural := 0);
   --  Fraction is the number of 100 ns ticks after Unix_Seconds.
   --  Give the file or directory at Path the modification time
   --  Unix_Seconds, whole seconds since 1970-01-01 UTC. Like
   --  GNAT.OS_Lib.Set_File_Last_Modify_Time_Stamp, a failure is silent. Taken
   --  as seconds, not an OS_Time: GNAT.OS_Lib.GM_Time_Of reads local time,
   --  and newer runtimes no longer declare the time_t To_Ada takes.

   procedure Set_Read_Only (Path : String);
   --  Make the file or directory at Path read-only. Like GNAT.OS_Lib's
   --  Set_Read_Only, a failure is silent.

   procedure Open
     (File : in out Ada.Streams.Stream_IO.File_Type;
      Mode : Ada.Streams.Stream_IO.File_Mode;
      Name : String;
      Form : String := "shared=no");
   --  Ada.Streams.Stream_IO.Open for the existing file Name, at any length.
   --  Raises Name_Error when there is no such file, Use_Error when it cannot
   --  be opened.

   procedure Create
     (File : in out Ada.Streams.Stream_IO.File_Type;
      Mode : Ada.Streams.Stream_IO.File_Mode := Ada.Streams.Stream_IO.Out_File;
      Name : String;
      Form : String := "shared=no");
   --  Ada.Streams.Stream_IO.Create for the file Name, at any length: a new
   --  empty file, replacing any that was there. Raises Name_Error or
   --  Use_Error when it cannot be created.

   --  Named spools and sequential archive inputs keep the native handle.
   --  Wrapping it in Stream_IO allocates a second file control block whose
   --  partial initialization cannot be unwound by the caller.
   function Open_Reader (Name : String) return Interfaces.C_Streams.FILEs;
   function Create_New (Guard : Directory_Guard; Name : String) return Interfaces.C_Streams.FILEs;
   --  Create exclusively for writing and replay. On failure remove only a
   --  file created by this call. The caller owns the returned stream.

   procedure Create_Directory (Path : String);
   --  Create the directory Path, whose parent must exist. Raises Use_Error
   --  when it cannot be created (including when something is already there).

   procedure Create_Path (Path : String);
   --  Create the directory Path together with every missing ancestor. Nothing
   --  happens when Path already is a directory; Use_Error is raised when it,
   --  or an ancestor, is something else or cannot be created.

   procedure Remove_Temp (Guard : Directory_Guard; Path : String);
   procedure Publish_Temp (Guard : Directory_Guard; Old_Path, New_Path : String);

   procedure Delete_File (Path : String);
   --  Delete the ordinary file Path. Raises Name_Error when it is not an
   --  ordinary file, Use_Error when it cannot be deleted.

   procedure Delete_Directory (Path : String);
   --  Delete the empty directory Path. Raises Name_Error when it is not a
   --  directory, Use_Error when it cannot be deleted.

   procedure Delete_Tree (Path : String);
   --  Delete the directory Path with everything in it. Raises Name_Error when
   --  it is not a directory, Use_Error when something in it cannot be deleted.

   procedure Rename (Old_Path : String; New_Path : String);
   --  Give the file or directory Old_Path the name New_Path, which must not
   --  exist yet. Raises Name_Error when Old_Path is missing, Use_Error when
   --  the rename fails.

   procedure Replace (Old_Path : String; New_Path : String);
   --  Give the file Old_Path the name New_Path in one step, replacing the
   --  file (or symbolic link, which is not followed) already at New_Path:
   --  POSIX rename(2), Windows MoveFileExW with MOVEFILE_REPLACE_EXISTING.
   --  Both paths should be in the same directory, so the step is atomic.
   --  Raises Name_Error when Old_Path is missing, Use_Error when the rename
   --  fails (New_Path a directory, not writable, ...); New_Path is then left
   --  as it was.

   function Containing_Directory (Path : String) return String;
   --  The directory part of Path, as Ada.Directories.Containing_Directory
   --  computes it. Pure text: the file system is not consulted.

   function Simple_Name (Path : String) return String;

   function Colon_Is_Path_Syntax return Boolean;
   --  Whether a ':' in a path is path syntax on this host -- a drive, or an
   --  NTFS alternate data stream, on Windows -- rather than a character a
   --  name may hold.
   --  The last component of Path, as Ada.Directories.Simple_Name computes it.
   --  Pure text: the file system is not consulted.

   type Directory_Entry is record
      Name : Ada.Strings.Unbounded.Unbounded_String;
      --  The entry's simple name, UTF-8.
      Kind : File_Kind := Missing;
      --  What the entry is.
   end record;
   --  One entry of a directory listing.

   type Directory_Entries is array (Positive range <>) of Directory_Entry;
   --  A directory listing, in the order the system gives it.

   function List_Directory (Path : String) return Directory_Entries;
   --  The entries of the directory Path, without "." and "..". Raises
   --  Name_Error when Path is not a directory, Use_Error when it cannot be
   --  read.

private
   package Handle_Lists is new Ada.Containers.Vectors (Positive, System.Address, System."=");
   type Directory_Guard is new Ada.Finalization.Limited_Controlled with record
      Path : Ada.Strings.Unbounded.Unbounded_String;
      Handles : Handle_Lists.Vector;
      FD : Integer := -1;
   end record;
   overriding procedure Finalize (Guard : in out Directory_Guard);
end Zlib.Native_Files;
