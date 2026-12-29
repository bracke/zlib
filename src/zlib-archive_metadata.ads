--  Support level: private internal implementation.
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Strings.Unbounded;
with Zlib.Staged_Output;

private package Zlib.Archive_Metadata is
   package US renames Ada.Strings.Unbounded;

   function ZIP (Central : Byte_Array; Pos : Natural) return US.Unbounded_String;
   function Seven (Item : Seven_Zip_Entry_Metadata) return US.Unbounded_String;
   function Is_Link (Fields : US.Unbounded_String) return Boolean;
   function Safe_Path (Root, Relative : String) return Boolean;
   procedure Write_Link (Path, Relative : String; Data : Byte_Array; Status : out Status_Code);
   procedure Publish
     (Output : in out Staged_Output.Staged_File; Path, Relative : String;
      Link : Boolean; Size : Interfaces.Unsigned_64; Status : out Status_Code);
   procedure Apply (Path : String; Fields : US.Unbounded_String);

   --  A path sorts before any descendant. Reverse traversal restores a
   --  directory after its children even for an unordered archive.
   package Directories is new Ada.Containers.Indefinite_Ordered_Maps
     (String, US.Unbounded_String, "=" => US."=");
   procedure Finish (Root : String; Pending : Directories.Map);
end Zlib.Archive_Metadata;
