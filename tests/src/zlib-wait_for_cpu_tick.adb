with Ada.Real_Time;
with Zlib.Thread_Clock;

function Zlib.Wait_For_CPU_Tick return Boolean is
   use Ada.Real_Time;
   Deadline : constant Time := Clock + Seconds (2);
   Start : constant Duration := Thread_Clock.CPU_Time;
begin
   --  A short decode can finish between two ticks of the Windows CPU clock.
   while Thread_Clock.CPU_Time <= Start loop
      if Clock >= Deadline then
         raise Program_Error with "thread CPU clock did not advance";
      end if;
   end loop;
   return False;
end Zlib.Wait_For_CPU_Tick;
