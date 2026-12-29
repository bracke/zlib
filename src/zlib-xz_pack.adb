with Zlib.LZMA_Repetitions;
with Zlib.Bit_Writer;
with Zlib.LZMA_Literals;
with Zlib.LZMA_Match_Finder;
with Zlib.LZMA_Range_Encoder;

separate (Zlib)
function XZ_Pack (Input : Byte_Array; Workspace : in out XZ_Workspace; Options : XZ_Options)
  return Byte_Array
is
   package Core renames LZMA_Core;
   package RC renames LZMA_Range_Encoder;
   package Finder renames LZMA_Match_Finder;
   Hash_Size : constant := 2 ** Finder.Hash_Bits;
   Window : constant Positive := 2 ** Options.Dictionary_Log;
   Depth : constant Positive := 2 ** (Options.Level - 1);
   Capacity : constant Natural := Hash_Size + Natural'Min (Input'Length, Window);
   Output : Byte_Vectors.Vector;
   Cursor : Natural := 0;

   --  The high-effort parser prices paths through a bounded lookahead.
   --  Keep its nodes with the probability models, off the worker stack.
   type Node is record
      Cost, State, Length, Distance : Natural;
      Reps : Core.Rep_Quad;
   end record;
   type Paths is array (0 .. 128) of Node;
   type Models is record
      Path : Paths;
      Literals : Core.Prob_Array (0 .. 2 ** Core.Default_LC * Core.Literal_Probs - 1);
      Matches, Long : Core.Prob_Array (0 .. Core.Num_States * Core.Num_Pos_States_Max - 1);
      Reps, Group, Group1, Group2 : Core.Prob_Array (0 .. Core.Num_States - 1);
      Slots : Core.Prob_Array (0 .. Core.Num_Len_To_Pos_States * 64 - 1);
      Special : Core.Prob_Array (0 .. Core.Num_Full_Distances - Core.End_Pos_Model_Index - 1);
      Align : Core.Prob_Array (0 .. Core.Align_Table_Size - 1);
      Lengths, Rep_Lengths : Core.Len_Encoder;
   end record;
   package Model_Storage is new Heap_Objects (Models);
   Storage : Model_Storage.Holder;
   T : Models renames Storage.Data.all;

   Plain : constant Byte_Array (1 .. Input'Length) with Import, Address => Input'Address;
   --  The hash chain is a sliding dictionary, shared across packed and
   --  stored chunks. A state reset retains the dictionary and position.
   procedure Chunk is
      Last : constant Natural := Cursor + Natural'Min (2 ** 21, Plain'Length - Cursor);
      Data : Byte_Array renames Plain (1 .. Last);
      Table : XZ_Positions renames Workspace.Positions.all;
      E : RC.Encoder;
      State : Natural := 0;
      Reps : Core.Rep_Quad := [others => 1];
      I : Positive := Cursor + 1;
      Prev : Byte := (if Cursor = 0 then 0 else Plain (Cursor));
      function Link (P : Positive) return Natural is (Hash_Size + (P - 1) mod Window);
      function Rep_Index (R : Core.Rep_Quad; Dist : Natural) return Natural is
      begin
         for J in R'Range loop
            if R (J) = Dist then
               return J;
            end if;
         end loop;
         return 4;
      end Rep_Index;

      procedure Insert (P : Positive) is
         H : Natural;
      begin
         if Plain'Last - P >= 2 then
            H := Finder.Hash3 (Plain, P);
            Table (Link (P)) := Table (H);
            Table (H) := P;
         end if;
      end Insert;

      procedure Find (P : Positive; R : Core.Rep_Quad; Best, Distance : out Natural) is
         Limit : constant Natural := Natural'Min (Finder.Max_Match, Last - P + 1);
         Candidate, Len : Natural;
      begin
         Best := 0;
         Distance := 0;
         for J in R'Range loop
            if R (J) < P and then (J = 0 or else R (J) /= R (0))
              and then Data (P + Best) = Data (P + Best - R (J))
            then
               Len := Finder.Match_Length (Data, P, R (J));
               if Len > Best and then (J = 0 or else Len >= 2) then
                  Best := Len;
                  Distance := R (J);
                  if Best = Limit then
                     return;
                  end if;
               end if;
            end if;
         end loop;
         if Limit < 3 then
            return;
         end if;
         Candidate := Table (Finder.Hash3 (Data, P));
         for Step in 1 .. Depth loop
            exit when Candidate = 0 or else P - Candidate > Window;
            if P - Candidate /= Distance and then Data (Candidate + Best) = Data (P + Best) then
               Len := Finder.Match_Length (Data, P, P - Candidate);
               if Len >= 3 and then Len > Best + Boolean'Pos (Best >= 2 and then Rep_Index (R, Distance) < 4) then
                  Best := Len;
                  Distance := P - Candidate;
                  exit when Best = Limit or else Best >= Finder.Nice_Len;
               end if;
            end if;
            Candidate := Table (Link (Candidate));
         end loop;
      end Find;

      Pending : Natural := 0;
      procedure Plan is
         Span : constant Positive := Natural'Min (Last - I + 1, 32 * (Options.Level - 5));
         Path : Paths renames T.Path;
         Back : Natural := Span;
         use Core;
      begin
         Path (0) := (0, State, 0, 0, Reps);
         for J in 1 .. Span loop
            Path (J).Cost := Natural'Last;
         end loop;
         for J in 0 .. Span - 1 loop
            declare
               P : constant Positive := I + J;
               S : constant Natural := Path (J).State;
               R : constant Rep_Quad := Path (J).Reps;
               PS : constant Natural := (P - 1) mod 2 ** Default_PB;
               Slot : constant Natural := S * Num_Pos_States_Max + PS;
               Base : constant Natural := Bit_Price (T.Matches (Slot), 1);
               L, D : Natural;
               procedure Relax (N, Dist, Price, New_State : Natural; New_Reps : Rep_Quad) is
                  Cost : constant Natural := Path (J).Cost + Price;
               begin
                  if Cost < Path (J + N).Cost then
                     Path (J + N) := (Cost, New_State, N, Dist, New_Reps);
                  end if;
               end Relax;
            begin
               Relax (1, 0, Bit_Price (T.Matches (Slot), 0) +
                        LZMA_Literals.Price (T.Literals, Data, P, S, R (0), P - 1, Default_LC, Default_LP),
                      Literal_State_After (S), R);
               for K in R'Range loop
                  if R (K) < P and then Data (P) = Data (P - R (K)) then
                     L := Natural'Min (Span - J, Finder.Match_Length (Data, P, R (K)));
                     if K = 0 then
                        Relax (1, R (0), Base + Bit_Price (T.Reps (S), 1) + Bit_Price (T.Group (S), 0)
                               + Bit_Price (T.Long (Slot), 0), Short_Rep_State_After (S), R);
                     end if;
                     if L >= 2 and then Rep_Index (R, R (K)) = K then
                        declare
                           Price : constant Natural := Base + Bit_Price (T.Reps (S), 1)
                             + LZMA_Repetitions.Choice_Price
                               (T.Group, T.Group1, T.Group2, T.Long, S, K, PS);
                        begin
                           for N in 2 .. L loop
                              Relax (N, R (K), Price + RC.Len_Price (T.Rep_Lengths, PS, N - 2),
                                     Rep_State_After (S), Reorder_Reps (R, K));
                           end loop;
                        end;
                     end if;
                  end if;
               end loop;
               Find (P, R, L, D);
               if L >= 3 and then Rep_Index (R, D) = 4 then
                  for N in 3 .. Natural'Min (L, Span - J) loop
                     Relax (N, D, Base + Bit_Price (T.Reps (S), 0)
                            + RC.Len_Price (T.Lengths, PS, N - 2)
                            + RC.Distance_Price (T.Slots, T.Special, T.Align, N, D),
                            Match_State_After (S), Shift_Reps (R, D));
                  end loop;
               end if;
               Insert (P);
            end;
         end loop;
         while Back > 0 loop
            declare
               N : constant Natural := Path (Back).Length;
               D : constant Natural := Path (Back).Distance;
            begin
               Pending := Pending + 1;
               Path (Span - Pending + 1).Distance := D;
               Path (Span - Pending + 1).Length := N;
               Back := Back - N;
            end;
         end loop;
         --  Move the reverse path into the low end in forward order.
         for J in 1 .. Pending loop
            Path (J) := Path (Span - Pending + J);
         end loop;
      end Plan;

      Len, Dist, Next_Len, Next_Dist, Context, Slot, K : Natural;
      Step : Natural := 0;
   begin
      Core.Init_Probs (T.Literals);
      Core.Init_Probs (T.Matches);
      Core.Init_Probs (T.Long);
      Core.Init_Probs (T.Reps);
      Core.Init_Probs (T.Group);
      Core.Init_Probs (T.Group1);
      Core.Init_Probs (T.Group2);
      Core.Init_Probs (T.Slots);
      Core.Init_Probs (T.Special);
      Core.Init_Probs (T.Align);
      Core.Init_Len (T.Lengths);
      Core.Init_Len (T.Rep_Lengths);
      while I <= Data'Last loop
         if Pending = 0 then
            Find (I, Reps, Len, Dist);
            if Options.Level >= 7 and then Len < 32 then
               Plan;
               Step := 0;
            else
               Insert (I);
               if Options.Level >= 4 and then Len in 2 .. 31 and then I + Len <= Last then
                  Find (I + 1, Reps, Next_Len, Next_Dist);
                  if Next_Len > Len + Boolean'Pos (Rep_Index (Reps, Next_Dist) = 4) then
                     Len := 0;
                     Dist := 0;
                  end if;
               end if;
               if Options.Level >= 2 then
                  for P in I + 1 .. I + Len - 1 loop
                     Insert (P);
                  end loop;
               end if;
            end if;
         end if;
         if Pending > 0 then
            Step := Step + 1;
            Len := T.Path (Step).Length;
            Dist := T.Path (Step).Distance;
            Pending := Pending - 1;
         end if;
         K := Rep_Index (Reps, Dist);
         Context := (I - 1) mod 2 ** Core.Default_PB;
         Slot := State * Core.Num_Pos_States_Max + Context;
         RC.Encode_Bit (E, T.Matches (Slot), Boolean'Pos (Dist /= 0));
         if Dist = 0 then
            LZMA_Literals.Encode
              (E, T.Literals, Data, I, State, Reps (0), I - 1, Core.Default_LC, Core.Default_LP, Prev);
            State := Core.Literal_State_After (State);
            Len := 1;
         elsif K < 4 then
            RC.Encode_Bit (E, T.Reps (State), 1);
            RC.Encode_Bit (E, T.Group (State), Boolean'Pos (K /= 0));
            if K = 0 then
               RC.Encode_Bit (E, T.Long (Slot), Boolean'Pos (Len > 1));
            else
               RC.Encode_Bit (E, T.Group1 (State), Boolean'Pos (K /= 1));
               if K >= 2 then
                  RC.Encode_Bit (E, T.Group2 (State), K - 2);
               end if;
               Reps := Core.Reorder_Reps (Reps, K);
            end if;
            if Len = 1 then
               State := Core.Short_Rep_State_After (State);
            else
               RC.Encode_Len (E, T.Rep_Lengths, Context, Len - 2);
               State := Core.Rep_State_After (State);
            end if;
         else
            RC.Encode_Bit (E, T.Reps (State), 0);
            RC.Encode_Len (E, T.Lengths, Context, Len - 2);
            RC.Encode_Distance (E, T.Slots, T.Special, T.Align, Len, Dist);
            State := Core.Match_State_After (State);
            Reps := Core.Shift_Reps (Reps, Dist);
         end if;
         I := I + Len;
         Prev := Data (I - 1);
         exit when Pending = 0 and then Last - Cursor > 65_536
           and then Bit_Writer.Byte_Count (E.Writer) + E.Cache_Size >= 64_512;
      end loop;
      declare
         Coded : constant Byte_Array := RC.Finish (E);
         N : Natural := I - 1 - Cursor;
         function Hi (Value : Positive) return Byte is (Byte (((Value - 1) / 256) mod 256));
         function Lo (Value : Positive) return Byte is (Byte ((Value - 1) mod 256));
      begin
         if Coded'Length <= 65_536 and then Coded'Length + 3 < N then
            Append_Bytes (Output,
              [Byte ((if Cursor = 0 then 16#E0# else 16#C0#) + (N - 1) / 65_536), Hi (N), Lo (N),
               Hi (Coded'Length), Lo (Coded'Length), Core.Default_Props]);
            Append_Bytes (Output, Coded);
            Cursor := Cursor + N;
         else
            while N > 0 loop
               Len := Natural'Min (N, 65_536);
               Append_Bytes (Output, [(if Cursor = 0 then 1 else 2), Hi (Len), Lo (Len)]);
               Append_Bytes (Output, Data (Cursor + 1 .. Cursor + Len));
               N := N - Len;
               Cursor := Cursor + Len;
            end loop;
         end if;
      end;
   end Chunk;
begin
   if Input'Length > 0 and then
     (Workspace.Positions = null or else Workspace.Positions'Length < Capacity)
   then
      Finalize (Workspace);
      Workspace.Positions := new XZ_Positions (0 .. Capacity - 1);
   end if;
   if Input'Length > 0 then
      Workspace.Positions (0 .. Hash_Size - 1) := [others => 0];
   end if;
   while Cursor < Input'Length loop
      Chunk;
   end loop;
   Output.Append (0);
   return To_Byte_Array (Output);
end XZ_Pack;
