--  Support level: private internal implementation.
--
--  The CPU time of the calling thread, which a Max_CPU_Time budget is taken
--  from. Ada.Execution_Time tells it wherever GNAT provides it; the Apple
--  silicon runtime does not, so the macOS body asks the system itself.
private package Zlib.Thread_Clock is

   function CPU_Time return Duration;
   --  The CPU time the calling thread has used. Only the difference of two
   --  answers in one thread means anything; its steps are the host's (some
   --  16 ms on Windows).

end Zlib.Thread_Clock;
