with Zlib.Zstd_Bits;

package body Zlib.Zstd_XXH64 is

   use type Interfaces.Unsigned_64;

   Prime_1 : constant Interfaces.Unsigned_64 := 11_400_714_785_074_694_791;
   Prime_2 : constant Interfaces.Unsigned_64 := 14_029_467_366_897_019_727;
   Prime_3 : constant Interfaces.Unsigned_64 := 1_609_587_929_392_839_161;
   Prime_4 : constant Interfaces.Unsigned_64 := 9_650_029_242_287_828_579;
   Prime_5 : constant Interfaces.Unsigned_64 := 2_870_177_450_012_600_261;

   function Read_32
     (Data : Byte_Array; At_Index : Natural) return Interfaces.Unsigned_64;
   function Round
     (Accumulator : Interfaces.Unsigned_64;
      Input       : Interfaces.Unsigned_64) return Interfaces.Unsigned_64;
   function Merge_Round
     (Accumulator : Interfaces.Unsigned_64;
      Value       : Interfaces.Unsigned_64) return Interfaces.Unsigned_64;

   function Read_32
     (Data : Byte_Array; At_Index : Natural) return Interfaces.Unsigned_64
   is
      Result : Interfaces.Unsigned_64 := 0;
   begin
      for Offset in reverse 0 .. 3 loop
         Result :=
           Interfaces.Shift_Left (Result, 8)
           or Interfaces.Unsigned_64 (Data (At_Index + Offset));
      end loop;
      return Result;
   end Read_32;

   function Round
     (Accumulator : Interfaces.Unsigned_64;
      Input       : Interfaces.Unsigned_64) return Interfaces.Unsigned_64
   is
      Value : Interfaces.Unsigned_64 := Accumulator;
   begin
      Value := Value + Input * Prime_2;
      Value := Interfaces.Rotate_Left (Value, 31);
      return Value * Prime_1;
   end Round;

   function Merge_Round
     (Accumulator : Interfaces.Unsigned_64;
      Value       : Interfaces.Unsigned_64) return Interfaces.Unsigned_64
   is
      Folded : constant Interfaces.Unsigned_64 := Round (0, Value);
   begin
      return (Accumulator xor Folded) * Prime_1 + Prime_4;
   end Merge_Round;

   procedure Stripe
     (S        : in out State;
      Data     : Byte_Array;
      At_Index : Natural);
   --  Fold one 32-byte stripe, starting at At_Index, into the four lanes.

   procedure Stripe
     (S        : in out State;
      Data     : Byte_Array;
      At_Index : Natural) is
   begin
      S.V1 := Round (S.V1, Zstd_Bits.Load_LE64 (Data, At_Index));
      S.V2 := Round (S.V2, Zstd_Bits.Load_LE64 (Data, At_Index + 8));
      S.V3 := Round (S.V3, Zstd_Bits.Load_LE64 (Data, At_Index + 16));
      S.V4 := Round (S.V4, Zstd_Bits.Load_LE64 (Data, At_Index + 24));
   end Stripe;

   procedure Reset (S : out State; Seed : Interfaces.Unsigned_64 := 0) is
   begin
      S :=
        (Seed     => Seed,
         V1       => Seed + Prime_1 + Prime_2,
         V2       => Seed + Prime_2,
         V3       => Seed,
         V4       => Seed - Prime_1,
         Total    => 0,
         Pending  => [others => 0],
         Buffered => 0);
   end Reset;

   procedure Stripes
     (S : in out State; Data : Byte_Array; Position, Remaining : in out Natural; Dest : out Byte_Array);
#if ZSTD_X86'Defined then
   pragma Machine_Attribute (Stripes, "target_clones", "arch=x86-64-v4,default");
#end if;
   procedure Stripes
     (S : in out State; Data : Byte_Array; Position, Remaining : in out Natural; Dest : out Byte_Array) is
   begin
      declare
         --  Keep the accumulators independent across all full stripes.
         A : Interfaces.Unsigned_64 := S.V1;
         B : Interfaces.Unsigned_64 := S.V2;
         C : Interfaces.Unsigned_64 := S.V3;
         D : Interfaces.Unsigned_64 := S.V4;

         subtype Stripe_Bytes is Byte_Array (1 .. 32);
         procedure Mix (Bytes : Stripe_Bytes) with Inline_Always;
         procedure Mix (Bytes : Stripe_Bytes) is
#if ZSTD_X86'Defined then
            --  x86-64 is little endian. View the validated 32-byte
            --  stripe as four unaligned lanes so GNAT can combine
            --  the loads and use vector multiplies on supporting CPUs.
            type Lanes_4 is array (1 .. 4) of Interfaces.Unsigned_64;
            V : constant Lanes_4 with Import, Address => Bytes'Address, Alignment => 1;
         begin
            A := Round (A, V (1));
            B := Round (B, V (2));
            C := Round (C, V (3));
            D := Round (D, V (4));
#else
         begin
            A := Round (A, Zstd_Bits.Load_LE64 (Bytes, 1));
            B := Round (B, Zstd_Bits.Load_LE64 (Bytes, 9));
            C := Round (C, Zstd_Bits.Load_LE64 (Bytes, 17));
            D := Round (D, Zstd_Bits.Load_LE64 (Bytes, 25));
#end if;
         end Mix;

         --  Check one slice for eight stripes. Fixed offsets let the compiler
         --  load each lane without repeating the slice checks in Mix.
         subtype Group_Bytes is Byte_Array (1 .. 256);
         procedure Mix_Group (Bytes : Group_Bytes) with Inline_Always;
         procedure Mix_Group (Bytes : Group_Bytes) is
         begin
            Mix (Bytes (1 .. 32));
            Mix (Bytes (33 .. 64));
            Mix (Bytes (65 .. 96));
            Mix (Bytes (97 .. 128));
            Mix (Bytes (129 .. 160));
            Mix (Bytes (161 .. 192));
            Mix (Bytes (193 .. 224));
            Mix (Bytes (225 .. 256));
         end Mix_Group;

         procedure Mix_Copy (Bytes : Group_Bytes; Target : out Group_Bytes) with Inline_Always;
         procedure Mix_Copy (Bytes : Group_Bytes; Target : out Group_Bytes) is
         begin
            --  Copy each stripe beside its hash load so the compiler
            --  can use the same registers for the store and multiply.
            for J in 0 .. 7 loop
               pragma Loop_Optimize (Unroll);
               Mix (Bytes (J * 32 + 1 .. J * 32 + 32));
               Target (J * 32 + 1 .. J * 32 + 32) := Bytes (J * 32 + 1 .. J * 32 + 32);
            end loop;
         end Mix_Copy;
      begin
         --  A null destination selects the hash-only loop. Keep the
         --  choice outside the loop and the copy beside the stripe loads.
         if Dest'Length /= 0 then
            while Remaining >= Group_Bytes'Length loop
               declare
                  I : constant Natural := Data'First + Position;
                  J : constant Natural := Dest'First + Position;
                  Bytes : Byte_Array renames Data (I .. I + (Group_Bytes'Length - 1));
               begin
                  Mix_Copy (Bytes, Dest (J .. J + (Group_Bytes'Length - 1)));
               end;
               Position := Position + Group_Bytes'Length;
               Remaining := Remaining - Group_Bytes'Length;
            end loop;
         else
            while Remaining >= Group_Bytes'Length loop
               declare
                  I : constant Natural := Data'First + Position;
               begin
                  Mix_Group (Data (I .. I + (Group_Bytes'Length - 1)));
               end;
               Position := Position + Group_Bytes'Length;
               Remaining := Remaining - Group_Bytes'Length;
            end loop;
            while Remaining >= 32 loop
               declare
                  I : constant Natural := Data'First + Position;
               begin
                  Mix (Data (I .. I + 31));
               end;
               Position := Position + 32;
               Remaining := Remaining - 32;
            end loop;
         end if;
         S.V1 := A;
         S.V2 := B;
         S.V3 := C;
         S.V4 := D;
      end;

   end Stripes;

   procedure Update (S : in out State; Data : Byte_Array) is
      --  Track a relative offset so a final stripe ending at Natural'Last
      --  never needs an unrepresentable one-past-the-end index.
      Position  : Natural := 0;
      Remaining : Natural := Data'Length;
   begin
      S.Total := S.Total + Interfaces.Unsigned_64 (Data'Length);

      --  Top up a stripe left incomplete by the previous call first.
      if S.Buffered > 0 and then Remaining > 0 then
         declare
            Take : constant Natural :=
              Natural'Min (Remaining, S.Pending'Length - S.Buffered);
         begin
            for Offset in 0 .. Take - 1 loop
               S.Pending (S.Buffered + Offset) := Data (Data'First + Position + Offset);
            end loop;
            Position := Position + Take;
            Remaining := Remaining - Take;

            if S.Buffered + Take = S.Pending'Length then
               declare
                  Full : constant Byte_Array (0 .. 31) := S.Pending;
               begin
                  Stripe (S, Full, Full'First);
               end;
               S.Buffered := 0;
            else
               S.Buffered := S.Buffered + Take;
            end if;
         end;
      end if;

      if Remaining >= 32 then
         declare
            Empty : Byte_Array (1 .. 0);
         begin
            Stripes (S, Data, Position, Remaining, Empty);
         end;
      end if;

      for Offset in 0 .. Remaining - 1 loop
         S.Pending (S.Buffered + Offset) := Data (Data'First + Position + Offset);
      end loop;
      S.Buffered := S.Buffered + Remaining;
   end Update;

   procedure Update_Copy (S : in out State; Data : Byte_Array; Dest : out Byte_Array) is
      Position : Natural := 0;
      Remaining : Natural := Data'Length;
   begin
      --  Update handles a stripe spanning two blocks and the final
      --  partial group. Only whole groups are counted here.
      if S.Buffered = 0 and then Remaining >= 256 then
         Stripes (S, Data, Position, Remaining, Dest);
         S.Total := S.Total + Interfaces.Unsigned_64 (Position);
      end if;
      if Remaining > 0 then
         Update (S, Data (Data'First + Position .. Data'Last));
         Dest (Dest'First + Position .. Dest'Last) := Data (Data'First + Position .. Data'Last);
      end if;
   end Update_Copy;

   function Digest (S : State) return Interfaces.Unsigned_64 is
      Position  : Natural := S.Pending'First;
      Remaining : Natural := S.Buffered;
      Hash      : Interfaces.Unsigned_64;
   begin
      if S.Total >= 32 then
         Hash :=
           Interfaces.Rotate_Left (S.V1, 1)
           + Interfaces.Rotate_Left (S.V2, 7)
           + Interfaces.Rotate_Left (S.V3, 12)
           + Interfaces.Rotate_Left (S.V4, 18);

         Hash := Merge_Round (Hash, S.V1);
         Hash := Merge_Round (Hash, S.V2);
         Hash := Merge_Round (Hash, S.V3);
         Hash := Merge_Round (Hash, S.V4);
      else
         Hash := S.Seed + Prime_5;
      end if;

      Hash := Hash + S.Total;

      while Remaining >= 8 loop
         Hash := Hash xor Round (0, Zstd_Bits.Load_LE64 (S.Pending, Position));
         Hash := Interfaces.Rotate_Left (Hash, 27) * Prime_1 + Prime_4;
         Position := Position + 8;
         Remaining := Remaining - 8;
      end loop;

      if Remaining >= 4 then
         Hash := Hash xor (Read_32 (S.Pending, Position) * Prime_1);
         Hash := Interfaces.Rotate_Left (Hash, 23) * Prime_2 + Prime_3;
         Position := Position + 4;
         Remaining := Remaining - 4;
      end if;

      while Remaining > 0 loop
         Hash :=
           Hash xor (Interfaces.Unsigned_64 (S.Pending (Position)) * Prime_5);
         Hash := Interfaces.Rotate_Left (Hash, 11) * Prime_1;
         Position := Position + 1;
         Remaining := Remaining - 1;
      end loop;

      Hash := Hash xor Interfaces.Shift_Right (Hash, 33);
      Hash := Hash * Prime_2;
      Hash := Hash xor Interfaces.Shift_Right (Hash, 29);
      Hash := Hash * Prime_3;
      Hash := Hash xor Interfaces.Shift_Right (Hash, 32);

      return Hash;
   end Digest;

   function Compute
     (Data : Byte_Array;
      Seed : Interfaces.Unsigned_64 := 0) return Interfaces.Unsigned_64
   is
      S : State;
   begin
      Reset (S, Seed);
      Update (S, Data);
      return Digest (S);
   end Compute;

end Zlib.Zstd_XXH64;
