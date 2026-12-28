--  Support level: private internal implementation.
private package Zlib.Zstd_Bounds with SPARK_Mode => On is
   procedure Expand (Data : in out Byte_Array; Used, Distance, Length : Positive)
     with Pre => Data'First = 1 and then Used <= Data'Last and then Distance <= Used
       and then Length <= Data'Last - Used;
   --  Repeat the last Distance bytes into the next Length output bytes.

   function Growth (Capacity, Required, Limit : Natural) return Natural
     with Pre => Capacity < Required and then Required <= Limit,
          Post => Growth'Result in Required .. Limit
            and then (if Capacity > Limit - Capacity then Growth'Result = Limit
                      else Growth'Result = Natural'Max (Required, 2 * Capacity));

   function Filled_After (Filled, Count : Natural; Capacity : Positive) return Natural
     with Pre => Filled <= Capacity and then Count <= Capacity,
          Post => Filled_After'Result in Filled .. Capacity
            and then (if Count <= Capacity - Filled then Filled_After'Result = Filled + Count
                      else Filled_After'Result = Capacity);

   function Advance (Position, Count : Natural; Capacity : Positive) return Natural
     with Pre => Position < Capacity and then Count <= Capacity,
          Post => Advance'Result < Capacity
            and then (if Count < Capacity - Position then Advance'Result = Position + Count
                      else Advance'Result = Count - (Capacity - Position));
end Zlib.Zstd_Bounds;
