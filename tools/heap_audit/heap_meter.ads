with Interfaces.C;

--  Single worker only. Start inside the task and inspect Live after the
--  task master has released its secondary stack.
package Heap_Meter is
   subtype Bytes is Interfaces.C.size_t;
   procedure Start (Refuse : Natural);
   procedure Stop;
   function Peak return Bytes;
   function Live return Bytes;
   function Calls return Natural;
   function Refused return Boolean;
end Heap_Meter;
