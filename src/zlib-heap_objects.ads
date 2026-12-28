with Ada.Finalization;

private generic
   type Element is limited private;
package Zlib.Heap_Objects is
   --  Support level: private internal implementation.
   --  Instantiate with a constrained subtype to own large tables for the
   --  duration of a scope, including early exits and exception unwinding.
   type Reference is access Element;
   type Holder is new Ada.Finalization.Limited_Controlled with record
      Data : Reference;
   end record;
   overriding procedure Initialize (Item : in out Holder);
   overriding procedure Finalize (Item : in out Holder);
end Zlib.Heap_Objects;
