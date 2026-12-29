with Interfaces.C;

--  Start and stop on the coordinator outside concurrent work. Start inside the task and inspect Live after the
--  task master has released its secondary stack.
package Heap_Meter is
   Capacity : constant := 16_384;
   subtype Bytes is Interfaces.C.size_t;
   procedure Start (Refuse : Natural; Worker : Boolean := False);
   procedure Stop;
   function Overflowed return Boolean;
   function Peak return Bytes;
   function Live return Bytes;
   function Calls return Natural;
   function Refused return Boolean;
end Heap_Meter;
