with Ada.Command_Line;
with Project_Tools.Processes;

procedure Soak_Zstd is
   use Project_Tools.Processes;
   Runs : constant String :=
     (if Ada.Command_Line.Argument_Count = 0 then "12500" else Ada.Command_Line.Argument (1));

   procedure Pair (Seed : String) is
      Args : constant Argument_Vectors.Vector := Arguments ([Argument (Runs), Argument (Seed)]);
   begin
      Run ("roundtrip seed " & Seed, ".", "./tools/bin/fuzz_zstd_roundtrip", Args);
      Run ("mutation seed " & Seed, ".", "./tools/bin/fuzz_zstd_mutation", Args);
   end Pair;
begin
   Pair ("74");
   Pair ("917");
   Pair ("31415");
   Pair ("98765");
end Soak_Zstd;
