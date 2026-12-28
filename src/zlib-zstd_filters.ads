private package Zlib.Zstd_Filters is
   --  Support level: private internal implementation.
   procedure Zstd_Init
     (Filter : in out Zstd_Filter;
      Mode : Zstd_Mode;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>));
   procedure Zstd_Translate
     (Filter : in out Zstd_Filter;
      Input : Byte_Array;
      Consumed : out Natural;
      Output : out Byte_Array;
      Produced : out Natural;
      Flush : Flush_Mode := No_Flush);
   procedure Zstd_Close
     (Filter : in out Zstd_Filter;
      Ignore_Error : Boolean := False);
end Zlib.Zstd_Filters;
