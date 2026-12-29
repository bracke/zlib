with GNAT.Task_Stack_Usage;
with System.Secondary_Stack;

package body Worker_Stacks is
   protected body Samples is
      procedure Finish
        (Cause : Ada.Task_Termination.Cause_Of_Termination;
         T : Ada.Task_Identification.Task_Id; X : Ada.Exceptions.Exception_Occurrence)
      is
         pragma Unreferenced (Cause, T, X);
      begin
         Tasks := Tasks + 1;
         Stack := Natural'Max (Stack, GNAT.Task_Stack_Usage.Get_Current_Task_Usage.Value);
         Extra := Long_Long_Integer'Max (Extra, System.Secondary_Stack.SS_Get_Max);
      end Finish;
      function Count return Natural is (Tasks);
      function Primary return Natural is (Stack);
      function Secondary return Long_Long_Integer is (Extra);
   end Samples;
end Worker_Stacks;
