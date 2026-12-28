function Zlib.Join_Strings (Left, Right : String) return String is
begin
   return Result : String (1 .. Left'Length + Right'Length) do
      Result (1 .. Left'Length) := Left;
      Result (Left'Length + 1 .. Result'Last) := Right;
   end return;
end Zlib.Join_Strings;
