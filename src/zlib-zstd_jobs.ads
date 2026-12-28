private package Zlib.Zstd_Jobs is
   --  Support level: private internal implementation.
   procedure Zstd_Submit
     (Job : in out Zstd_Async; Mode : Zstd_Mode; Input : Byte_Array;
      Level : Zstd_Level := 3; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>));
   function Zstd_Ready (Job : Zstd_Async) return Boolean;
   function Zstd_Wait (Job : in out Zstd_Async; Status : out Status_Code) return Byte_Array;
   procedure Close (Job : in out Zstd_Async);
end Zlib.Zstd_Jobs;
