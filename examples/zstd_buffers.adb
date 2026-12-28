with Ada.Command_Line;
with Ada.Text_IO;
with Zlib;

procedure Zstd_Buffers is
   use type Zlib.Byte;
   use type Zlib.Flush_Mode;
   Encoder, Decoder : Zlib.Zstd_Filter;
   Plain : Zlib.Byte_Array (1 .. 4_096);
   Wire : Zlib.Byte_Array (1 .. 7);
   Decoded : Zlib.Byte_Array (1 .. 11);
   Seen : Natural := 0;

   procedure Check (Count : Natural) is
   begin
      for I in 1 .. Count loop
         Seen := Seen + 1;
         if Seen > Plain'Last or else Plain (Seen) /= Decoded (I) then
            raise Zlib.Zlib_Error with "round trip mismatch";
         end if;
      end loop;
   end Check;

   procedure Deliver (Count : Natural) is
      Start : Positive := 1;
      Used, Made : Natural;
   begin
      while Start <= Count loop
         Zlib.Zstd_Translate (Decoder, Wire (Start .. Count), Used, Decoded, Made);
         Check (Made);
         Start := Start + Used;
      end loop;
   end Deliver;

   procedure Send (Bytes : Zlib.Byte_Array; Request : Zlib.Flush_Mode) is
      Start : Positive := Bytes'First;
      Used, Made : Natural;
   begin
      while Start <= Bytes'Last loop
         Zlib.Zstd_Translate (Encoder, Bytes (Start .. Bytes'Last), Used, Wire, Made);
         Deliver (Made);
         Start := Start + Used;
      end loop;

      loop
         Zlib.Zstd_Flush (Encoder, Wire, Made, Request);
         Deliver (Made);
         exit when Zlib.Zstd_Stream_End (Encoder)
           or else (Request /= Zlib.Finish and then Made < Wire'Length);
      end loop;
   end Send;

   Made : Natural;
begin
   for I in Plain'Range loop
      Plain (I) := Zlib.Byte (I mod 31);
   end loop;
   Zlib.Zstd_Init (Encoder, Zlib.Zstd_Encode, Level => 5,
                   Options => (Strategy => Zlib.Zstd_Lazy, others => <>));
   Zlib.Zstd_Init (Decoder, Zlib.Zstd_Decode, Max_Output_Bytes => Plain'Length);
   Send (Plain (1 .. 1_024), Zlib.Sync_Flush);
   Send (Plain (1_025 .. 2_048), Zlib.Full_Flush);
   Send (Plain (2_049 .. Plain'Last), Zlib.Finish);
   Zlib.Zstd_Close (Encoder);

   while not Zlib.Zstd_Stream_End (Decoder) loop
      Zlib.Zstd_Flush (Decoder, Decoded, Made);
      Check (Made);
   end loop;
   Zlib.Zstd_Close (Decoder);
   if Seen /= Plain'Length then
      raise Zlib.Zlib_Error with "short output";
   end if;
   Ada.Text_IO.Put_Line ("Verified" & Seen'Image & " bytes");
exception
   when others =>
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      Ada.Text_IO.Put_Line ("Zstandard buffer round trip failed");
end Zstd_Buffers;
