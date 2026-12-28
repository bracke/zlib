with Ada.Unchecked_Deallocation;

package body Zlib.Heap_Objects is
   overriding procedure Initialize (Item : in out Holder) is
   begin
      Item.Data := new Element;
   end Initialize;

   overriding procedure Finalize (Item : in out Holder) is
      procedure Free is new Ada.Unchecked_Deallocation (Element, Reference);
   begin
      Free (Item.Data);
   end Finalize;
end Zlib.Heap_Objects;
