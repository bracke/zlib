private with Ada.Containers.Indefinite_Ordered_Maps;

--  Support level: private internal implementation.
private package Zlib.Archive_Paths is
   type Registry is limited private;

   function Matches_Kind (Name : String; Directory : Boolean) return Boolean;
   --  A directory marker cannot describe a regular file, even an empty one.

   function Register (Seen : in out Registry; Name : String; Directory : Boolean) return Boolean;
   --  Compare the paths actually used for extraction. Refuse aliases and
   --  file/parent conflicts regardless of the order of the catalogue.
private
   package Paths is new Ada.Containers.Indefinite_Ordered_Maps (String, Boolean);
   type Registry is limited record
      Items : Paths.Map;
   end record;
end Zlib.Archive_Paths;
