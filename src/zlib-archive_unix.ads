--  Support level: private internal implementation.
with Ada.Strings.Unbounded;
private package Zlib.Archive_Unix is
   package US renames Ada.Strings.Unbounded;
   Magic : constant String := "AZP1";
   ZIP_Tag : constant := 16#5A41#;
   Seven_Tag : constant := 16#7E#;
   function Supported return Boolean;
   function Capture (Path : String) return String;
   procedure Append (Fields : in out US.Unbounded_String; Data : Byte_Array);
   procedure Restore (Root : String; Entries : Archive_Entry_Array; Status : out Status_Code);
end Zlib.Archive_Unix;
