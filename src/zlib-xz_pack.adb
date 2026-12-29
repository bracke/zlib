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

   type Models is record
      Literals : Core.Prob_Array (0 .. 2 ** Core.Default_LC * Core.Literal_Probs - 1);
      Matches, Long : Core.Prob_Array (0 .. Core.Num_States * Core.Num_Pos_States_Max - 1);
      Reps, Group : Core.Prob_Array (0 .. Core.Num_States - 1);
      Slots : Core.Prob_Array (0 .. Core.Num_Len_To_Pos_States * 64 - 1);
      Special : Core.Prob_Array (0 .. Core.Num_Full_Distances - Core.End_Pos_Model_Index - 1);
      Align : Core.Prob_Array (0 .. Core.Align_Table_Size - 1);
      Lengths, Rep_Lengths : Core.Len_Encoder;
   end record;
   package Model_Storage is new Heap_Objects (Models);
   Storage : Model_Storage.Holder;
   T : Models renames Storage.Data.all;

   --  Each compressed chunk resets its models and dictionary. Stop as soon
   --  as its packed size reaches the 16-bit LZMA2 limit. Store incompressible
   --  prefixes directly, without retrying the same search at smaller sizes.
   procedure Chunk (Source : Byte_Array) is
      Data : constant Byte_Array (1 .. Source'Length) with Import, Address => Source'Address;
      Table : XZ_Positions renames Workspace.Positions.all;
      E : RC.Encoder;
      State : Natural := 0;
      Rep : Positive := 1;
      I : Positive := 1;
      Prev : Byte := 0;

      procedure Insert (P : Positive) is
         H : Natural;
      begin
         if P + 2 <= Data'Last then
            H := Finder.Hash3 (Data, P);
            Table (Hash_Size + P - 1) := Table (H);
            Table (H) := P;
         end if;
      end Insert;

      procedure Find (P : Positive; Best, Distance : out Natural) is
         Limit : constant Natural := Natural'Min (Finder.Max_Match, Data'Last - P + 1);
         Candidate, Len : Natural;
      begin
         Best := 0;
         Distance := Rep;
         if Rep < P then
            Best := Finder.Match_Length (Data, P, Rep);
         end if;
         if Limit < 3 or else Best = Limit then
            return;
         end if;
         Candidate := Table (Finder.Hash3 (Data, P));
         for Step in 1 .. Depth loop
            exit when Candidate = 0;
            --  A candidate has to improve the current match to be useful.
            if P - Candidate /= Rep and then Data (Candidate + Best) = Data (P + Best) then
               Len := Finder.Match_Length (Data, P, P - Candidate);
               if Len >= 3 and then Len > Best + Boolean'Pos (Distance = Rep and then Best >= 2) then
                  Best := Len;
                  Distance := P - Candidate;
                  exit when Best = Limit or else Best >= Finder.Nice_Len;
               end if;
            end if;
            Candidate := Table (Hash_Size + Candidate - 1);
         end loop;
      end Find;

      Len, Dist, Next_Len, Next_Dist, Context, Slot : Natural;
   begin
      Table (0 .. Hash_Size - 1) := [others => 0];
      Core.Init_Probs (T.Literals);
      Core.Init_Probs (T.Matches);
      Core.Init_Probs (T.Long);
      Core.Init_Probs (T.Reps);
      Core.Init_Probs (T.Group);
      Core.Init_Probs (T.Slots);
      Core.Init_Probs (T.Special);
      Core.Init_Probs (T.Align);
      Core.Init_Len (T.Lengths);
      Core.Init_Len (T.Rep_Lengths);
      while I <= Data'Last loop
         Find (I, Len, Dist);
         Insert (I);
         if Options.Level >= 4 and then Len in 2 .. 31 and then I + Len <= Data'Last then
            Find (I + 1, Next_Len, Next_Dist);
            if Next_Len > Len + Boolean'Pos (Next_Dist /= Rep) then
               Len := 0;
            end if;
         end if;
         Context := (I - 1) mod 2 ** Core.Default_PB;
         Slot := State * Core.Num_Pos_States_Max + Context;
         RC.Encode_Bit (E, T.Matches (Slot), Boolean'Pos (Len > 0));
         if Len = 0 then
            LZMA_Literals.Encode
              (E, T.Literals, Data, I, State, Rep, I - 1, Core.Default_LC, Core.Default_LP, Prev);
            State := Core.Literal_State_After (State);
            Len := 1;
         elsif Dist = Rep then
            RC.Encode_Bit (E, T.Reps (State), 1);
            RC.Encode_Bit (E, T.Group (State), 0);
            RC.Encode_Bit (E, T.Long (Slot), Boolean'Pos (Len > 1));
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
            Rep := Dist;
         end if;
         if Options.Level >= 2 then
            for P in I + 1 .. I + Len - 1 loop
               Insert (P);
            end loop;
         end if;
         I := I + Len;
         Prev := Data (I - 1);
         exit when Data'Length > 65_536 and then Bit_Writer.Byte_Count (E.Writer) + E.Cache_Size >= 65_520;
      end loop;
      declare
         Coded : constant Byte_Array := RC.Finish (E);
         N : Natural := I - 1;
         function Hi (Value : Positive) return Byte is (Byte (((Value - 1) / 256) mod 256));
         function Lo (Value : Positive) return Byte is (Byte ((Value - 1) mod 256));
      begin
         if Coded'Length <= 65_536 and then Coded'Length + 3 < N then
            Append_Bytes (Output, [Byte (16#E0# + (N - 1) / 65_536), Hi (N), Lo (N),
                                   Hi (Coded'Length), Lo (Coded'Length), Core.Default_Props]);
            Append_Bytes (Output, Coded);
         else
            N := Natural'Min (Data'Length, 65_536);
            Append_Bytes (Output, [1, Hi (N), Lo (N)]);
            Append_Bytes (Output, Data (1 .. N));
         end if;
         Cursor := Cursor + N;
      end;
   end Chunk;
begin
   if Input'Length > 0 and then
     (Workspace.Positions = null or else Workspace.Positions'Length < Capacity)
   then
      Finalize (Workspace);
      Workspace.Positions := new XZ_Positions (0 .. Capacity - 1);
   end if;
   while Cursor < Input'Length loop
      declare
         First : constant Natural := Input'First + Cursor;
         Count : constant Positive := Natural'Min (Input'Length - Cursor, Window);
      begin
         Chunk (Input (First .. First + (Count - 1)));
      end;
   end loop;
   Output.Append (0);
   return To_Byte_Array (Output);
end XZ_Pack;
