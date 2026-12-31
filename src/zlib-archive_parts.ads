with Ada.Containers.Vectors;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Interfaces;

--  Support level: private internal implementation.
private package Zlib.Archive_Parts is
   package SIO renames Ada.Streams.Stream_IO;
   package US renames Ada.Strings.Unbounded;
   subtype Size_64 is Interfaces.Unsigned_64;
   subtype Disk_Id is Interfaces.Unsigned_32;
   type Disk is record
      Path : US.Unbounded_String;
      Base, Size : Size_64;
   end record;
   package Disks is new Ada.Containers.Vectors (Natural, Disk);
   type Layout is record
      Items : Disks.Vector;
      Active : Natural := 0;
      Total : Size_64 := 0;
      Prefix : Size_64 := 0;
      Flat : Boolean := False;
   end record;

   procedure Open
     (Parts : in out Layout; File : in out SIO.File_Type; Path : String; Paths : Text_Array);
   function Absolute (Parts : Layout; Id : Disk_Id; Offset : Size_64) return Size_64;
   procedure Read_At
     (Parts : access Layout; File : in out SIO.File_Type; Offset : Size_64; Into : out Byte_Array; Ok : out Boolean);
end Zlib.Archive_Parts;
