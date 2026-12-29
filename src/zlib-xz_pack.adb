with Zlib.LZMA_Repetitions;
with System.Storage_Elements;
with Zlib.LZMA_Literals;
with Zlib.LZMA_Match_Finder;
with Zlib.LZMA_Range_Encoder;

separate (Zlib)
procedure XZ_Pack
  (Input : Byte_Array; Workspace : in out XZ_Workspace; Options : XZ_Options; Tuning : XZ_Tuning;
   Emit : not null access procedure (Data : Byte_Array); Arena : System.Address := System.Null_Address;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Dictionary : Natural := 0; Prefix : Natural := 0; Reset_Properties : Boolean := True)
is
   package Core renames LZMA_Core;
   package RC renames LZMA_Range_Encoder;
   package Finder renames LZMA_Match_Finder;
   Hash_Size : constant := 2 ** Finder.Hash_Bits;
   Ring : constant Positive := 2 ** Options.Dictionary_Log;
   Window : constant Positive := (if Dictionary = 0 then Ring else Positive'Max (4_096, Dictionary));
   Optimal : constant Boolean := Tuning.Finder = Full_Optimal;
   --  Sample a bounded prefix. High-entropy bytes rarely repay long
   --  searches. Dense text and repeated data favor deeper tree searches.
   function Select_Finder return XZ_Match_Finder is
      N : constant Natural := Natural'Min (Input'Length, 8_192);
      Seen : array (Byte) of Boolean := [others => False];
      Text, Symbols, Repeated : Natural := 0;
   begin
      if Tuning.Finder /= Adaptive then
         return Tuning.Finder;
      end if;
      for J in 0 .. N - 1 loop
         declare
            B : constant Byte := Input (Input'First + J);
         begin
            if not Seen (B) then
               Seen (B) := True;
               Symbols := Symbols + 1;
            end if;
            if B in 9 | 10 | 13 | 32 .. 126 then
               Text := Text + 1;
            end if;
            if J >= 4 and then Input (Input'First + J - 4) = B then
               Repeated := Repeated + 1;
            end if;
         end;
      end loop;
      if N < 128 or else Options.Level <= 2 then
         return Hash_Chain;
      elsif 10 * Text >= 9 * N or else Symbols < 128 then
         return (if Options.Level >= 5 then Binary_Tree else Hash_Chain);
      elsif Repeated * 16 >= N then
         return Binary_Tree_4;
      end if;
      return Hash_Chain_4;
   end Select_Finder;

   Method : constant XZ_Match_Finder := Select_Finder;
   Level : constant Positive :=
     (if Tuning.Finder = Adaptive and then Method = Hash_Chain_4 then Positive'Min (3, Options.Level)
      else Options.Level);
   Four : constant Boolean := Method in Hash_Chain_4 | Binary_Tree_4;
   Produced, Next_Poll : Natural := 0;

   procedure Send (Data : Byte_Array) is
   begin
      Emit (Data);
      Produced := Produced + Data'Length;
   end Send;

   procedure Poll (Consumed : Natural) is
   begin
      if Progress /= null and then not Progress
        (Interfaces.Unsigned_64 (Consumed), Interfaces.Unsigned_64 (Produced))
      then
         raise XZ_Interrupted;
      end if;
      Next_Poll := Consumed + Natural'Min (65_536, Natural'Last - Consumed);
   end Poll;

   Depth : constant Positive :=
     (if Tuning.Search_Depth = 0 then 2 ** (Level - 1) else Tuning.Search_Depth);
   Tree : constant Boolean := Method in Binary_Tree | Binary_Tree_4 | Full_Optimal;
   Stride : constant Natural := (if Tree then 2 else 1);
   Props : constant Byte := Byte ((Tuning.PB * 5 + Tuning.LP) * 9 + Tuning.LC);
   Capacity : constant XZ_Link_Index :=
     Hash_Size + XZ_Link_Index (Stride) * XZ_Link_Index (Natural'Min (Input'Length, Ring));
   Cursor : Natural := Prefix;

   --  The high-effort parser prices paths through a bounded lookahead.
   --  Keep its nodes with the probability models, off the worker stack.
   type Node is record
      Cost, State, Length, Distance : Natural;
      Reps : Core.Rep_Quad;
   end record;
   Horizon : constant Positive := (if Optimal then 65_536 elsif Tree then 256 else 128);
   type Paths is array (0 .. Horizon) of Node;
   type Prices is array (2 .. Natural'Min (273, Horizon)) of Natural;
   type Price_Row is record
      Ready : Natural;
      Value : Prices;
   end record;
   type Price_Table is array (0 .. 2 ** Tuning.PB - 1) of Price_Row;
   type Models is record
      Coded : aliased RC.Chunk_Buffer;
      Normal, Repeated : Price_Table;
      Path : Paths;
      Literals : Core.Prob_Array (0 .. 2 ** (Tuning.LC + Tuning.LP) * Core.Literal_Probs - 1);
      Matches, Long : Core.Prob_Array (0 .. Core.Num_States * Core.Num_Pos_States_Max - 1);
      Reps, Group, Group1, Group2 : Core.Prob_Array (0 .. Core.Num_States - 1);
      Slots : Core.Prob_Array (0 .. Core.Num_Len_To_Pos_States * 64 - 1);
      Special : Core.Prob_Array (0 .. Core.Num_Full_Distances - Core.End_Pos_Model_Index - 1);
      Align : Core.Prob_Array (0 .. Core.Align_Table_Size - 1);
      Lengths, Rep_Lengths : Core.Len_Encoder;
   end record;
   Plain : constant Byte_Array (1 .. Input'Length) with Import, Address => Input'Address;
   procedure Run (T : in out Models; Table : in out XZ_Positions) is
      --  The hash chain is a sliding dictionary, shared across packed and
      --  stored chunks. A state reset retains the dictionary and position.
      procedure Chunk is
         Last : constant Natural := Cursor + Natural'Min ((if Optimal then 65_536 else 2 ** 21), Plain'Length - Cursor);
         Data : Byte_Array renames Plain (1 .. Last);
         E : RC.Encoder;
         State : Natural := 0;
         Reps : Core.Rep_Quad := [others => 1];
         I : Positive := Cursor + 1;
         Prev : Byte := (if Cursor = 0 then 0 else Plain (Cursor));
         --  The dictionary is always a power of two.
         Mask : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Ring - 1);
         function Hash (P : Positive) return Natural is
            H : constant Natural := Finder.Hash3 (Plain, P);
         begin
            if Four and then Plain'Last - P >= 3 then
               return Natural ((Interfaces.Unsigned_32 (H) xor
                 (Interfaces.Unsigned_32 (Plain (P + 3)) * 16#9E37#)) and (Hash_Size - 1));
            end if;
            return H;
         end Hash;

         function Link (P : Positive) return XZ_Link_Index is
           (Hash_Size + XZ_Link_Index (Stride) * XZ_Link_Index (Interfaces.Unsigned_32 (P - 1) and Mask));
         function Rep_Index (R : Core.Rep_Quad; Dist : Natural) return Natural is
         begin
            for J in R'Range loop
               if R (J) = Dist then
                  return J;
               end if;
            end loop;
            return 4;
         end Rep_Index;

         --  Split the old suffix tree around the new root. Each open link
         --  names the next subtree to splice into one side of the partition.
         procedure Split (P, H : Natural) is
            Smaller : XZ_Link_Index := Link (P);
            Larger : XZ_Link_Index := Smaller + 1;
            C : Natural := Table (XZ_Link_Index (H));
            L : Natural;
         begin
            for Step in 1 .. Depth loop
               exit when C = 0 or else P - C >= Window;
               L := Finder.Match_Length (Plain, P, P - C);
               if L = Finder.Max_Match or else L > Plain'Last - P then
                  Table (Smaller) := Table (Link (C));
                  Table (Larger) := Table (Link (C) + 1);
                  return;
               elsif Plain (C + L) < Plain (P + L) then
                  Table (Smaller) := C;
                  Smaller := Link (C) + 1;
                  C := Table (Smaller);
               else
                  Table (Larger) := C;
                  Larger := Link (C);
                  C := Table (Larger);
               end if;
            end loop;
            Table (Smaller) := 0;
            Table (Larger) := 0;
         end Split;

         procedure Insert (P : Positive) is
            H : Natural;
         begin
            if Plain'Last - P >= 2 then
               H := Hash (P);
               if Tree then
                  Split (P, H);
               else
                  Table (Link (P)) := Table (XZ_Link_Index (H));
               end if;
               Table (XZ_Link_Index (H)) := P;
            end if;
         end Insert;

         --  Keep improving match lengths so the price parser can use a
         --  nearer distance for short prefixes of a more distant match.
         type Choice is record
            Length, Distance : Natural;
         end record;
         Choices : array (1 .. 16) of Choice;
         Count : Natural := 0;
         procedure Find
           (P : Positive; R : Core.Rep_Quad; Best, Distance : out Natural; Collect : Boolean := False)
         is
            Limit : constant Natural := Natural'Min (Finder.Max_Match, Last - P + 1);
            Candidate, Len : Natural;
         begin
            Best := 0;
            Distance := 0;
            Count := 0;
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
            Candidate := Table (XZ_Link_Index (Hash (P)));
            for Step in 1 .. Depth loop
               exit when Candidate = 0 or else P - Candidate > Window;
               if Tree or else
                 (P - Candidate /= Distance and then Data (Candidate + Best) = Data (P + Best))
               then
                  Len := Finder.Match_Length (Data, P, P - Candidate);
                  if Len >= 3 and then Len > Best +
                    Boolean'Pos (not Collect and then Best >= 2 and then Rep_Index (R, Distance) < 4)
                  then
                     Best := Len;
                     Distance := P - Candidate;
                     if Collect and then Rep_Index (R, Distance) = 4 then
                        Count := Natural'Min (Count + 1, Choices'Last);
                        Choices (Count) := (Len, Distance);
                     end if;
                     exit when Best = Limit or else Best >= Tuning.Nice_Length;
                  end if;
               end if;
               if Tree then
                  exit when Len = Limit;
                  Candidate := Table (Link (Candidate) + Boolean'Pos (Data (Candidate + Len) < Data (P + Len)));
               else
                  Candidate := Table (Link (Candidate));
               end if;
            end loop;
         end Find;

         Pending : Natural := 0;
         procedure Plan is
            Span : constant Positive := Natural'Min (Last - I + 1,
              (if Optimal then Horizon else (Horizon / 4) * (Level - 5)));
            Path : Paths renames T.Path;
            Back : Natural := Span;
            use Core;

            --  Probabilities stay fixed until the chosen path is emitted.
            --  Price each length once per position state within this plan.
            procedure Prepare (Row : in out Price_Row; Model : Len_Encoder; PS, Max : Natural) is
            begin
               for N in Row.Ready + 1 .. Max loop
                  Row.Value (N) := RC.Len_Price (Model, PS, N - 2);
               end loop;
               Row.Ready := Natural'Max (Row.Ready, Max);
            end Prepare;
         begin
            for PS in Price_Table'Range loop
               T.Normal (PS).Ready := 1;
               T.Repeated (PS).Ready := 1;
            end loop;
            Path (0) := (0, State, 0, 0, Reps);
            for J in 1 .. Span loop
               Path (J).Cost := Natural'Last;
            end loop;
            for J in 0 .. Span - 1 loop
               declare
                  P : constant Positive := I + J;
                  S : constant Natural := Path (J).State;
                  R : constant Rep_Quad := Path (J).Reps;
                  PS : constant Natural := (P - 1) mod 2 ** Tuning.PB;
                  Slot : constant Natural := S * Num_Pos_States_Max + PS;
                  Base : constant Natural := Bit_Price (T.Matches (Slot), 1);
                  L, D : Natural;
                  Low : Natural := 3;
                  procedure Relax (N, Dist, Price, New_State : Natural; New_Reps : Rep_Quad) is
                     Cost : constant Natural := Path (J).Cost + Price;
                  begin
                     if Cost < Path (J + N).Cost then
                        Path (J + N) := (Cost, New_State, N, Dist, New_Reps);
                     end if;
                  end Relax;
               begin
                  Relax (1, 0, Bit_Price (T.Matches (Slot), 0) +
                           LZMA_Literals.Price (T.Literals, Data, P, S, R (0), P - 1, Tuning.LC, Tuning.LP),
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
                              Updated : constant Rep_Quad := Reorder_Reps (R, K);
                           begin
                              Prepare (T.Repeated (PS), T.Rep_Lengths, PS, L);
                              for N in 2 .. L loop
                                 Relax (N, R (K), Price + T.Repeated (PS).Value (N),
                                        Rep_State_After (S), Updated);
                              end loop;
                           end;
                        end if;
                     end if;
                  end loop;
                  if Span - J >= 3 then
                     Find (P, R, L, D, Collect => Tree or Four);
                     if not Tree and then not Four and then L >= 3 and then Rep_Index (R, D) = 4 then
                        Count := 1;
                        Choices (1) := (L, D);
                     end if;
                     for C in 1 .. Count loop
                        L := Choices (C).Length;
                        D := Choices (C).Distance;
                        declare
                           Updated : constant Rep_Quad := Shift_Reps (R, D);
                           Price : constant Natural := Base + Bit_Price (T.Reps (S), 0);
                           Distance_Cost : Natural := 0;
                        begin
                           L := Natural'Min (L, Span - J);
                           Prepare (T.Normal (PS), T.Lengths, PS, L);
                           --  In full parsing price overlapping prefixes as well.
                           --  A farther slot can have a lower adaptive price.
                           if Optimal then
                              Low := 3;
                           end if;
                           for N in Low .. L loop
                              --  Longer matches share the last distance model.
                              if N = Low or else N <= Min_Match_Length + Num_Len_To_Pos_States - 1 then
                                 Distance_Cost := RC.Distance_Price (T.Slots, T.Special, T.Align, N, D);
                              end if;
                              Relax (N, D, Price + T.Normal (PS).Value (N) + Distance_Cost,
                                     Match_State_After (S), Updated);
                           end loop;
                        end;
                        Low := L + 1;
                        exit when not Optimal and then Low > Span - J;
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
         Counts : XZ_Block_Statistics;
      begin
         if Cursor = Prefix and then Prefix /= 0 then
            for P in 1 .. Prefix loop
               Insert (P);
            end loop;
         end if;
         E.Buffer := T.Coded'Unchecked_Access;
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
            if Progress /= null and then I - 1 >= Next_Poll then
               Poll (I - 1);
            end if;
            if Pending = 0 then
               Find (I, Reps, Len, Dist);
               if Optimal or else (Level >= 7 and then Len < (if Tree then Tuning.Nice_Length else 32)) then
                  Plan;
                  Step := 0;
               else
                  Insert (I);
                  if Level >= 4 and then Len in 2 .. 31 and then I + Len <= Last then
                     Find (I + 1, Reps, Next_Len, Next_Dist);
                     if Next_Len > Len + Boolean'Pos (Rep_Index (Reps, Next_Dist) = 4) then
                        Len := 0;
                        Dist := 0;
                     end if;
                  end if;
                  if Level >= 2 then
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
            if Dist = 0 then
               Counts.Literals := Counts.Literals + 1;
            else
               Counts.Matched_Bytes := Counts.Matched_Bytes + Len;
               if K = 4 then
                  Counts.Matches := Counts.Matches + 1;
               elsif Len = 1 then
                  Counts.Short_Reps := Counts.Short_Reps + 1;
               else
                  Counts.Repeated_Matches := Counts.Repeated_Matches + 1;
               end if;
            end if;
            Context := (I - 1) mod 2 ** Tuning.PB;
            Slot := State * Core.Num_Pos_States_Max + Context;
            RC.Encode_Bit (E, T.Matches (Slot), Boolean'Pos (Dist /= 0));
            if Dist = 0 then
               LZMA_Literals.Encode
                 (E, T.Literals, Data, I, State, Reps (0), I - 1, Tuning.LC, Tuning.LP, Prev);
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
              and then E.Used + E.Cache_Size >= 64_512;
         end loop;
         for J in 1 .. 5 loop
            RC.Shift_Low (E);
         end loop;
         declare
            N : Natural := I - 1 - Cursor;
            function Hi (Value : Positive) return Byte is (Byte (((Value - 1) / 256) mod 256));
            function Lo (Value : Positive) return Byte is (Byte ((Value - 1) mod 256));
         begin
            if E.Used <= 65_536 and then E.Used + 3 < N then
               if Cursor = Prefix and then Prefix /= 0 and then not Reset_Properties then
                  Send ([Byte (16#A0# + (N - 1) / 65_536), Hi (N), Lo (N), Hi (E.Used), Lo (E.Used)]);
               else
                  Send ([Byte ((if Cursor = 0 then 16#E0# else 16#C0#) + (N - 1) / 65_536), Hi (N), Lo (N),
                         Hi (E.Used), Lo (E.Used), Props]);
               end if;
               Send (T.Coded (1 .. E.Used));
               Workspace.Stats.Literals := Workspace.Stats.Literals + Counts.Literals;
               Workspace.Stats.Matched_Bytes := Workspace.Stats.Matched_Bytes + Counts.Matched_Bytes;
               Workspace.Stats.Matches := Workspace.Stats.Matches + Counts.Matches;
               Workspace.Stats.Short_Reps := Workspace.Stats.Short_Reps + Counts.Short_Reps;
               Workspace.Stats.Repeated_Matches := Workspace.Stats.Repeated_Matches + Counts.Repeated_Matches;

               Cursor := Cursor + N;
            else
               Workspace.Stats.Stored_Bytes := Workspace.Stats.Stored_Bytes + N;
               while N > 0 loop
                  Len := Natural'Min (N, 65_536);
                  Send ([(if Cursor = 0 then 1 else 2), Hi (Len), Lo (Len)]);
                  Send (Data (Cursor + 1 .. Cursor + Len));
                  N := N - Len;
                  Cursor := Cursor + Len;
               end loop;
            end if;
         end;
      end Chunk;
   begin
      Table (0 .. Hash_Size - 1) := [others => 0];
      while Cursor < Input'Length loop
         Chunk;
      end loop;
      Send ([0]);
   end Run;
begin
   Workspace.Stats := (Plain_Bytes => Input'Length - Prefix, others => <>);
   Poll (0);
   if Input'Length = 0 then
      Send ([0]);
   elsif Arena /= System.Null_Address then
      --  The public size query includes alignment slack and the maximum
      --  model layout. Never give a borrowed address to the owning workspace.
      if Models'Object_Size > Model_Bytes (Tuning.Finder) * 8 or else Models'Alignment > 16 then
         raise Storage_Error;
      end if;
      declare
         use System.Storage_Elements;
         T : Models with Import, Address => Arena;
         Table : XZ_Positions (0 .. Capacity - 1) with Import, Address =>
           Arena + Storage_Offset (Model_Bytes (Tuning.Finder));
      begin
         Run (T, Table);
      end;
   else
      if Workspace.Positions = null or else Workspace.Positions'Length < Capacity then
         Finalize (Workspace);
         Workspace.Positions := new XZ_Positions (0 .. Capacity - 1);
      end if;
      declare
         use System.Storage_Elements;
         procedure Release is new Ada.Unchecked_Deallocation (Byte_Array, XZ_Buffer);
         Bytes : constant Positive := Models'Object_Size / 8 + 15;
      begin
         if Workspace.Models = null or else Workspace.Models'Length < Bytes then
            Release (Workspace.Models);
            Workspace.Models := new Byte_Array (1 .. Bytes);
         end if;
         declare
            Start : constant System.Address := Workspace.Models.all'Address;
            T : Models with Import, Address => Start + Storage_Offset ((-To_Integer (Start)) mod 16);
         begin
            Run (T, Workspace.Positions.all);
         end;
      end;
   end if;
end XZ_Pack;
