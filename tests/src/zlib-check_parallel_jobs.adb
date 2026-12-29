with Zlib.Parallel_Jobs;
with AUnit.Assertions;

procedure Zlib.Check_Parallel_Jobs is
   protected Gate is
      entry Wait_For_Second;
      procedure Signal;
   private
      Ready : Boolean := False;
   end Gate;

   protected body Gate is
      entry Wait_For_Second when Ready is
      begin
         null;
      end Wait_For_Second;
      procedure Signal is
      begin
         Ready := True;
      end Signal;
   end Gate;

   Done : array (1 .. 3) of Boolean := [others => False] with Independent_Components;
   Status : Status_Code;
   procedure Work (Index : Positive; Result : out Status_Code) is
   begin
      case Index is
         when 1 =>
            select
               Gate.Wait_For_Second;
            or
               delay 10.0;
               Result := Cancelled;
               return;
            end select;
            Done (1) := True;
            Result := Input_File_Error;
         when 2 =>
            Done (2) := True;
            Gate.Signal;
            Result := Output_File_Error;
         when others =>
            Done (3) := True;
            raise Storage_Error;
      end case;
   end Work;
begin
   Parallel_Jobs.Run (3, Work'Access, Status);
   AUnit.Assertions.Assert (Status = Input_File_Error and then (for all Flag of Done => Flag),
                            "join every worker and report the first failure in input order");
end Zlib.Check_Parallel_Jobs;
