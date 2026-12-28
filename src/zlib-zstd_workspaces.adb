with Zlib.Zstd_Limits;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Zlib.Zstd_Decoder;
with Zlib.Zstd_Encoder;

package body Zlib.Zstd_Workspaces is
   subtype U64 is Interfaces.Unsigned_64;
   use type U64;
   Max_Block : constant := 131_072;
   type Scratch is new Zstd_Context with record
      Decoder : Zstd_Decoder.State;
      Encoder : Zstd_Encoder.State;
      Window : Positive := Max_Block;
      Decoder_Cost : U64 := 0;
      Plain : Byte_Array (1 .. Max_Block);
      Packed : Byte_Array (1 .. Max_Block + 7);
   end record;

   procedure Free is new Ada.Unchecked_Deallocation (Zstd_Context'Class, Zstd_Context_Access);

   procedure Zstd_Release (Workspace : in out Zstd_Workspace) is
   begin
      Free (Workspace.Context);
   end Zstd_Release;

   procedure Zstd_Prepare
     (Workspace : in out Zstd_Workspace; Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
   is
      Window : constant Positive := Positive'Max (Max_Block, Positive'Min (Max_Window_Bytes, 2 ** 26));
      Required : constant U64 := 24 * 1_048_576 + U64 (Max_Window_Bytes) + U64 (Window);
   begin
      if Required > Max_Memory_Bytes then
         raise Storage_Error with "Zstandard workspace exceeds memory budget";
      end if;
      Free (Workspace.Context);
      Workspace.Context := new Scratch;
      declare
         S : Scratch renames Scratch (Workspace.Context.all);
      begin
         S.Window := Window;
         S.Decoder_Cost := Zstd_Limits.Decoder (Max_Window_Bytes);
         Zstd_Encoder.Reserve (S.Encoder, S.Window);
         --  The ring remains available at the minimum reservation.
         Zstd_Decoder.Prepare
           (S.Decoder, Max_Window_Bytes,
            Spare_Blocks => Max_Window_Bytes in Max_Block .. 8 * 1_048_576
              and then Max_Memory_Bytes - Required >= U64 (2 * Max_Block));
      end;
   exception
      when others =>
         Free (Workspace.Context);
         raise;
   end Zstd_Prepare;

   procedure Encode
     (S : in out Scratch;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Level : Zstd_Level; Options : Zstd_Options; Length : U64; Status : out Status_Code)
   is
   begin
      if 2 ** Options.Window_Log > S.Window then
         Status := Insufficient_Memory;
         return;
      end if;
      Zstd_Encoder.Initialize (S.Encoder, Level, [], Status, Options);
      if Status /= Ok then
         return;
      end if;
      Zstd_Encoder.Pump (S.Encoder, S.Packed, Read, Write, Length, Status);
   end Encode;

   procedure Zstd_Compress_Stream
     (Workspace : in out Zstd_Workspace;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Level : Zstd_Level := 3;
      Options : Zstd_Options := (others => <>))
   is
      Status : Status_Code;
   begin
      if Workspace.Context = null then
         raise Status_Error;
      end if;
      Encode (Scratch (Workspace.Context.all), Read, Write, Level, Options, U64'Last, Status);
      if Status /= Ok then
         raise Zlib_Error with Status'Image;
      end if;
   end Zstd_Compress_Stream;

   procedure Zstd_Decompress_Stream
     (Workspace : in out Zstd_Workspace;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>))
   is
      Status : Status_Code;
      Taken, Count, Start, Used : Natural;
      More : Boolean := True;
   begin
      if Workspace.Context = null then
         raise Status_Error;
      end if;
      declare
         S : Scratch renames Scratch (Workspace.Context.all);
      begin
         if Options.Max_Memory_Bytes < S.Decoder_Cost then
            raise Zlib_Error with Insufficient_Memory'Image;
         end if;
         Zstd_Decoder.Restart (S.Decoder, Max_Output_Bytes, Options);
         loop
            Taken := 0;
            declare
               N : constant Natural := Zstd_Decoder.Needed (S.Decoder);
            begin
               while Taken < N loop
                  Read (S.Packed (Taken + 1 .. N), Count);
                  if Count > N - Taken then
                     raise Status_Error;
                  elsif Count = 0 then
                     if Taken /= 0 or else not Zstd_Decoder.Complete (S.Decoder) then
                        raise Zlib_Error with "incomplete Zstandard frame";
                     end if;
                     return;
                  end if;
                  Taken := Taken + Count;
               end loop;
            end;
            Zstd_Decoder.Stream_Step (S.Decoder, S.Packed (1 .. Taken), S.Plain, Start, Used, Status);
            if Status /= Ok then
               raise Zlib_Error with Status'Image;
            end if;
            if Used > 0 then
               if Start > 0 then
                  Consumer (Zstd_Decoder.History (S.Decoder) (Start .. Start + Used - 1), More);
               else
                  Consumer (S.Plain (1 .. Used), More);
               end if;
               exit when not More;
            end if;
         end loop;
      end;
   end Zstd_Decompress_Stream;

   procedure Zstd_Compress_Into
     (Workspace : in out Zstd_Workspace;
      Input : Byte_Array;
      Output : out Byte_Array;
      Produced : out Natural;
      Status : out Status_Code;
      Checksum : Boolean := True;
      Magicless : Boolean := False;
      Level : Zstd_Level := 3;
      Options : Zstd_Options := (others => <>))
   is
      Local : Zstd_Options := Options;
      Written, Taken : Natural := 0;
      No_Space : exception;

      procedure Read (Bytes : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Input'Length - Taken);
         if Count > 0 then
            Bytes (Bytes'First .. Bytes'First + Count - 1) :=
              Input (Input'First + Taken .. Input'First + (Taken + Count - 1));
            Taken := Taken + Count;
         end if;
      end Read;

      procedure Write (Bytes : Byte_Array) is
      begin
         if Bytes'Length > Output'Length - Written then
            raise No_Space;
         end if;
         Output (Output'First + Written .. Output'First + (Written + Bytes'Length - 1)) := Bytes;
         Written := Written + Bytes'Length;
      end Write;
   begin
      if Workspace.Context = null then
         raise Status_Error;
      end if;
      Produced := 0;
      Local.Magicless := Magicless or else Options.Magicless;
      Local.Checksum := Checksum and then Options.Checksum;
      Encode (Scratch (Workspace.Context.all), Read'Access, Write'Access, Level, Local, Input'Length, Status);
      if Status = Ok then
         Produced := Written;
      end if;
   exception
      when No_Space =>
         Status := Insufficient_Memory;
   end Zstd_Compress_Into;

   procedure Zstd_Decompress_Into
     (Workspace : in out Zstd_Workspace;
      Input : Byte_Array;
      Output : out Byte_Array;
      Produced : out Natural;
      Status : out Status_Code;
      Options : Zstd_Options := (others => <>))
   is
      Taken, Written, Start, Used : Natural := 0;
   begin
      if Workspace.Context = null then
         raise Status_Error with "Zstandard workspace not prepared";
      end if;
      Produced := 0;
      declare
         S : Scratch renames Scratch (Workspace.Context.all);
      begin
         if Options.Max_Memory_Bytes < S.Decoder_Cost then
            Status := Insufficient_Memory;
            return;
         end if;
         Zstd_Decoder.Restart (S.Decoder, Output'Length, Options);
         loop
            declare
               N : constant Natural := Zstd_Decoder.Needed (S.Decoder);
            begin
               if N > Input'Length - Taken then
                  Status := Unexpected_End_Of_Input;
                  return;
               end if;
               if N = 0 then
                  Zstd_Decoder.Output_Step (S.Decoder, [], S.Plain, Output, Written, Start, Used, Status);
               else
                  Zstd_Decoder.Output_Step
                    (S.Decoder, Input (Input'First + Taken .. Input'First + (Taken + N - 1)),
                     S.Plain, Output, Written, Start, Used, Status);
               end if;
               Taken := Taken + N;
               if Status /= Ok then
                  return;
               end if;
               if Used > 0 then
                  declare
                     Part : Byte_Array renames Output (Output'First + Written .. Output'First + (Written + Used - 1));
                  begin
                     if Start > 0 then
                        Part := Zstd_Decoder.History (S.Decoder) (Start .. Start + Used - 1);
                     else
                        Part := S.Plain (1 .. Used);
                     end if;
                  end;
                  Written := Written + Used;
               end if;
               exit when Taken = Input'Length and then Zstd_Decoder.Complete (S.Decoder);
            end;
         end loop;
      end;
      Produced := Written;
   end Zstd_Decompress_Into;
end Zlib.Zstd_Workspaces;
