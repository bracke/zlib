--  Support level: private internal implementation.
private package Zlib.Canonical_Codes is
   Bad_Code : exception;
   type Lengths is array (Natural range <>) of Natural range 0 .. 16;
   type Counts is array (1 .. 16) of Natural;
   type Symbol_List is array (0 .. 655) of Natural;
   type Tree is record
      Frequencies, Starts : Counts;
      Symbols : Symbol_List;
   end record;
   procedure Build (T : out Tree; Lens : Lengths; Complete : Boolean := False);
   generic
      with function Take (Width : Natural) return Natural;
   function Read_Symbol (T : Tree) return Natural;
end Zlib.Canonical_Codes;
