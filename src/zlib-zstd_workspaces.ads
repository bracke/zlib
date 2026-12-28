private package Zlib.Zstd_Workspaces is
   --  Support level: private internal implementation.
   procedure Zstd_Prepare
     (Workspace : in out Zstd_Workspace; Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last);
   procedure Zstd_Compress_Stream
     (Workspace : in out Zstd_Workspace;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Level : Zstd_Level := 3;
      Options : Zstd_Options := (others => <>));
   procedure Zstd_Decompress_Stream
     (Workspace : in out Zstd_Workspace;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>));
   procedure Zstd_Compress_Into
     (Workspace : in out Zstd_Workspace;
      Input : Byte_Array;
      Output : out Byte_Array;
      Produced : out Natural;
      Status : out Status_Code;
      Checksum : Boolean := True;
      Magicless : Boolean := False;
      Level : Zstd_Level := 3;
      Options : Zstd_Options := (others => <>));
   procedure Zstd_Decompress_Into
     (Workspace : in out Zstd_Workspace;
      Input : Byte_Array;
      Output : out Byte_Array;
      Produced : out Natural;
      Status : out Status_Code;
      Options : Zstd_Options := (others => <>));
   procedure Zstd_Release (Workspace : in out Zstd_Workspace);
end Zlib.Zstd_Workspaces;
