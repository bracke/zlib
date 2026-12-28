with Ada.Execution_Time;
with Ada.Real_Time;

package body Zlib.Thread_Clock is

   function CPU_Time return Duration is
      Seconds  : Ada.Real_Time.Seconds_Count;
      Fraction : Ada.Real_Time.Time_Span;
   begin
      Ada.Execution_Time.Split (Ada.Execution_Time.Clock, Seconds, Fraction);
      return Duration (Seconds) + Ada.Real_Time.To_Duration (Fraction);
   end CPU_Time;

end Zlib.Thread_Clock;
