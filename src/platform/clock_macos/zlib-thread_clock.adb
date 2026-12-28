with Interfaces.C;

package body Zlib.Thread_Clock is

   --  CLOCK_THREAD_CPUTIME_ID, from <time.h>.
   Thread_CPU_Time : constant Interfaces.C.unsigned := 16;

   --  Nanoseconds; 0 when the clock cannot be read (macOS 10.12 and later).
   function Clock_Nanoseconds (Clock_Id : Interfaces.C.unsigned) return Interfaces.Unsigned_64
     with Import, Convention => C, External_Name => "clock_gettime_nsec_np";

   function CPU_Time return Duration is
      use type Interfaces.Unsigned_64;
      Now : constant Interfaces.Unsigned_64 := Clock_Nanoseconds (Thread_CPU_Time);
   begin
      return Duration (Now / 1_000_000_000) + Duration (Now mod 1_000_000_000) / 1_000_000_000;
   end CPU_Time;

end Zlib.Thread_Clock;
