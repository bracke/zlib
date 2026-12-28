with Interfaces;

private package Zlib.Zstd_Frames is
   --  Support level: private internal implementation.
   procedure Zstd_Open_Index
     (Index : in out Zstd_Seek_Index; Input_Path : String; Status : out Status_Code;
      Options : Zstd_Options := (others => <>));
   function Zstd_Read_Indexed
     (Index : in out Zstd_Seek_Index;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   procedure Zstd_Close_Index (Index : in out Zstd_Seek_Index);

   function Parallel_Decode
     (Input : Byte_Array;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   procedure Decode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Window_Bytes : Positive;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64;
      Dictionary : Byte_Array;
      Options : Zstd_Options);
   procedure Encode_Frames
     (Length : Interfaces.Unsigned_64;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code;
      Level : Zstd_Level;
      Dictionary : Byte_Array;
      Workers : Zstd_Workers;
      Frame_Size : Positive;
      Seekable : Boolean;
      Options : Zstd_Options := (others => <>));
   function Zstd_Compress
     (Input : Byte_Array;
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Frame_Size : Positive := 1_048_576;
      Seekable : Boolean := False;
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   function Zstd_Read_Range
     (Input : Byte_Array;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   function Zstd_Read_File_Range
     (Input_Path : String;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array;
end Zlib.Zstd_Frames;
