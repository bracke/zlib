with Ada.Exceptions;
with Ada.Task_Identification;
with Ada.Task_Termination;

package Worker_Stacks is
   protected Samples is
      procedure Finish
        (Cause : Ada.Task_Termination.Cause_Of_Termination;
         T : Ada.Task_Identification.Task_Id; X : Ada.Exceptions.Exception_Occurrence);
      function Count return Natural;
      function Primary return Natural;
      function Secondary return Long_Long_Integer;
   private
      Tasks, Stack : Natural := 0;
      Extra : Long_Long_Integer := 0;
   end Samples;
end Worker_Stacks;
