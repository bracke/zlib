package body Zlib.Zstd_Bounds with SPARK_Mode => On is
   procedure Expand (Data : in out Byte_Array; Used, Distance, Length : Positive) is
      Start : constant Natural := Used - Distance;
      Done : Natural := 0;
   begin
      --  Every full copy doubles the available repetitions. The source
      --  ends before the destination even for distance one.
      while Done < Length loop
         pragma Loop_Invariant (Done < Length);
         pragma Loop_Variant (Increases => Done);
         declare
            Count : constant Positive := Positive'Min (Distance + Done, Length - Done);
         begin
            Data (Used + Done + 1 .. Used + Done + Count) := Data (Start + 1 .. Start + Count);
            Done := Done + Count;
         end;
      end loop;
   end Expand;

   function Growth (Capacity, Required, Limit : Natural) return Natural is
     (Natural'Max (Required, Capacity + Natural'Min (Capacity, Limit - Capacity)));

   function Filled_After (Filled, Count : Natural; Capacity : Positive) return Natural is
     (Filled + Natural'Min (Capacity - Filled, Count));

   function Advance (Position, Count : Natural; Capacity : Positive) return Natural is
     (if Count >= Capacity - Position then Count - (Capacity - Position) else Position + Count);
end Zlib.Zstd_Bounds;
