with Zlib.Zstd_Bounds;

package body Zlib.Zstd_Output is
   function Length (B : Buffer) return Natural is (B.Used);

   procedure Reserve (B : in out Buffer; Required : Natural) is
   begin
      if Required > B.Limit then
         raise Storage_Error with "Zstandard output limit exceeded";
      elsif Required > B.Capacity then
         declare
            Fresh : Heap_Bytes.Holder;
            Size : constant Positive := Zstd_Bounds.Growth (B.Capacity, Required, B.Limit);
            Old : constant Heap_Bytes.Byte_Array_Access := B.Storage.Data;
         begin
            Heap_Bytes.Allocate (Fresh, Size);
            if B.Used > 0 then
               Fresh.Data (1 .. B.Used) := Old (1 .. B.Used);
            end if;
            B.Storage.Data := Fresh.Data;
            Fresh.Data := Old;
            B.Capacity := Size;
         end;
      end if;
   end Reserve;

   procedure Extend (B : in out Buffer; Count : Positive) is
   begin
      if Count > B.Limit - B.Used then
         raise Storage_Error with "Zstandard output limit exceeded";
      end if;
      B.Reserve (B.Used + Count);
   end Extend;

   procedure Append (B : in out Buffer; Bytes : Byte_Array) is
   begin
      if Bytes'Length > 0 then
         Extend (B, Bytes'Length);
         B.Storage.Data (B.Used + 1 .. B.Used + Bytes'Length) := Bytes;
         B.Used := B.Used + Bytes'Length;
      end if;
   end Append;

   procedure Append (B : in out Buffer; Value : Byte) is
   begin
      Extend (B, 1);
      B.Used := B.Used + 1;
      B.Storage.Data (B.Used) := Value;
   end Append;

   procedure Append (B : in out Buffer; Writer : Zstd_Bits.Backward_Writer; Size : Positive) is
   begin
      Extend (B, Size);
      Zstd_Bits.Copy_To (Writer, B.Storage.Data (B.Used + 1 .. B.Used + Size));
      B.Used := B.Used + Size;
   end Append;

   procedure Replace (B : in out Buffer; Index : Positive; Value : Byte) is
   begin
      if Index > B.Used then
         raise Constraint_Error;
      end if;
      B.Storage.Data (Index) := Value;
   end Replace;

   procedure Copy_To (B : Buffer; Output : out Byte_Array) is
   begin
      if B.Used = 0 then
         Output := [1 .. 0 => 0];
      else
         Output := B.Storage.Data (1 .. B.Used);
      end if;
   end Copy_To;

   procedure Clear (B : in out Buffer) is
   begin
      B.Used := 0;
   end Clear;

   function Result (B : Buffer) return Byte_Array is
   begin
      if B.Used = 0 then
         return [1 .. 0 => 0];
      end if;
      return B.Storage.Data (1 .. B.Used);
   end Result;
end Zlib.Zstd_Output;
