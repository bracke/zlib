with Ada.Unchecked_Deallocation;

package body Zlib.Heap_Bytes is

   procedure Free is new Ada.Unchecked_Deallocation
     (Byte_Array, Byte_Array_Access);

   overriding procedure Finalize (Item : in out Holder) is
   begin
      Free (Item.Data);
   end Finalize;

   procedure Allocate (Item : in out Holder; Length : Natural) is
   begin
      Free (Item.Data);
      Item.Data := new Byte_Array (1 .. Length);
   end Allocate;

   function Create (First : Natural; Last : Integer) return Holder is
   begin
      return Item : Holder do
         Item.Data := new Byte_Array (First .. Last);
      end return;
   end Create;

   function Filled (First : Natural; Last : Integer; Value : Byte) return Holder is
   begin
      return Item : Holder := Create (First, Last) do
         Item.Data.all := [others => Value];
      end return;
   end Filled;

   overriding procedure Finalize (Item : in out Stream_Holder) is
      procedure Release is new Ada.Unchecked_Deallocation (Ada.Streams.Stream_Element_Array, Stream_Access);
   begin
      Release (Item.Data);
   end Finalize;

   function Stream (Last : Ada.Streams.Stream_Element_Offset) return Stream_Holder is
   begin
      return Item : Stream_Holder do
         Item.Data := new Ada.Streams.Stream_Element_Array (1 .. Last);
      end return;
   end Stream;

   function Vector_To_Array (Source : Vectors.Vector) return Byte_Array is
      Copy  : Holder;
      Index : Natural := 0;
   begin
      Allocate (Copy, Natural (Vectors.Length (Source)));
      for Item of Source loop
         Index := Index + 1;
         Copy.Data (Index) := Item;
      end loop;
      return Copy.Data.all;
   end Vector_To_Array;

end Zlib.Heap_Bytes;
