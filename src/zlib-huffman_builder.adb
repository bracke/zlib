with Zlib.BZip2_Lengths;

package body Zlib.Huffman_Builder is

   procedure Build_Lengths
     (Frequencies     : Frequency_Array;
      Lengths         : out Length_Array;
      Required_Symbol : Natural;
      Max_Length      : Positive := Max_Deflate_Code_Length)
   is
      function Present (Symbol : Natural) return Boolean is
        (Frequencies (Symbol) /= 0 or else Symbol = Required_Symbol);

      Present_Count : Natural := 0;
      Extra_Symbol  : Integer := -1;   --  added to reach two symbols, or -1
   begin
      pragma Assert
        (Frequencies'First = Lengths'First and then Frequencies'Last = Lengths'Last,
         "Huffman_Builder.Build_Lengths requires matching frequency/length ranges");
      pragma Assert
        (Required_Symbol in Frequencies'Range,
         "Huffman_Builder.Build_Lengths required symbol outside frequency range");

      Lengths := [others => 0];

      for Symbol in Frequencies'Range loop
         if Present (Symbol) then
            Present_Count := Present_Count + 1;
         end if;
      end loop;

      if Present_Count = 1 then
         if Frequencies'Length = 1 then
            Lengths (Frequencies'First) := 1;
            return;
         end if;
         for Symbol in Frequencies'Range loop
            if not Present (Symbol) then
               Extra_Symbol := Symbol;
               exit;
            end if;
         end loop;
         Present_Count := 2;
      end if;

      declare
         --  The present symbols, in ascending order, and their weights.
         Symbols : array (0 .. Present_Count - 1) of Natural;
         Weights : Zlib.BZip2_Lengths.Frequency_Array (0 .. Present_Count - 1);
         Built   : Zlib.BZip2_Lengths.Length_Array (0 .. Present_Count - 1);
         Next    : Natural := 0;
      begin
         for Symbol in Frequencies'Range loop
            if Present (Symbol) or else Symbol = Extra_Symbol then
               Symbols (Next) := Symbol;
               Weights (Next) := Frequencies (Symbol);   --  zero is weighted as one
               Next := Next + 1;
            end if;
         end loop;

         Zlib.BZip2_Lengths.Make_Code_Lengths (Weights, Built, Max_Length);

         for K in Symbols'Range loop
            pragma Assert (Built (K) in 1 .. Max_Length, "Huffman length outside 1 .. Max_Length");
            Lengths (Symbols (K)) := Built (K);
         end loop;
      end;
   end Build_Lengths;

end Zlib.Huffman_Builder;
