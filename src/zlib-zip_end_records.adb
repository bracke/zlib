with Zlib.Heap_Bytes;
package body Zlib.ZIP_End_Records is

   package SIO renames Ada.Streams.Stream_IO;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   function Valid_Tail (Header : Byte_Array; Remaining : Interfaces.Unsigned_64) return Boolean is
     (Remaining = 0 or else
        (Header'Length >= 6 and then Header (Header'First .. Header'First + 3) = [16#50#, 16#4B#, 5, 5]
         and then Remaining = 6 + Interfaces.Unsigned_64 (Header (Header'First + 4))
           + 256 * Interfaces.Unsigned_64 (Header (Header'First + 5))))
     with SPARK_Mode => On;

   --  The end record's fixed part, the ZIP64 locator's and record's, and the
   --  most of the tail they can sit in (a comment is at most 65_535 bytes;
   --  the locator and the ZIP64 record come before the end record).
   Record_Length  : constant := 22;
   Locator_Length : constant := 20;
   Zip64_Length   : constant := 56;
   Tail_Window    : constant := Record_Length + 65_535 + Locator_Length + Zip64_Length;

   EOCD_Signature     : constant Interfaces.Unsigned_32 := 16#0605_4B50#;
   Locator_Signature  : constant Interfaces.Unsigned_32 := 16#0706_4B50#;
   Z64_EOCD_Signature : constant Interfaces.Unsigned_32 := 16#0606_4B50#;

   function U16_At
     (Data : Byte_Array; Pos : Natural) return Interfaces.Unsigned_16
   is
   begin
      return Interfaces.Unsigned_16 (Data (Pos))
        or Interfaces.Shift_Left (Interfaces.Unsigned_16 (Data (Pos + 1)), 8);
   end U16_At;

   function U32_At
     (Data : Byte_Array; Pos : Natural) return Interfaces.Unsigned_32
   is
      Result : Interfaces.Unsigned_32 := 0;
   begin
      for Offset in reverse 0 .. 3 loop
         Result := Interfaces.Shift_Left (Result, 8)
           or Interfaces.Unsigned_32 (Data (Pos + Offset));
      end loop;
      return Result;
   end U32_At;

   function U64_At
     (Data : Byte_Array; Pos : Natural) return Interfaces.Unsigned_64
   is
      Result : Interfaces.Unsigned_64 := 0;
   begin
      for Offset in reverse 0 .. 7 loop
         Result := Interfaces.Shift_Left (Result, 8)
           or Interfaces.Unsigned_64 (Data (Pos + Offset));
      end loop;
      return Result;
   end U64_At;

   --  Stream_IO indices are 1-based; ZIP offsets are 0-based.
   procedure Read_At
     (File   : in out SIO.File_Type;
      Offset : Interfaces.Unsigned_64;
      Into   : out Byte_Array;
      Ok     : out Boolean)
   is
      Buffer_Store : constant Heap_Bytes.Stream_Holder :=
        Heap_Bytes.Stream (Ada.Streams.Stream_Element_Offset (Into'Length));
      Buffer : Ada.Streams.Stream_Element_Array renames Buffer_Store.Data.all;
      Last   : Ada.Streams.Stream_Element_Offset;
   begin
      Into := [others => 0];
      Ok := False;

      if Into'Length = 0 then
         Ok := True;
         return;
      end if;

      SIO.Set_Index (File, SIO.Positive_Count (Offset + 1));
      SIO.Read (File, Buffer, Last);
      if Last /= Buffer'Last then
         return;
      end if;

      declare
         Target : Natural := Into'First;
      begin
         for I in Buffer'Range loop
            Into (Target) := Byte (Buffer (I));
            Target := Target + 1;
         end loop;
      end;
      Ok := True;
   end Read_At;

   procedure Locate
     (File      : in out SIO.File_Type;
      File_Size : Interfaces.Unsigned_64;
      Result    : out End_Record)
   is
      procedure Read (Offset : Interfaces.Unsigned_64; Into : out Byte_Array; Ok : out Boolean) is
      begin
         Read_At (File, Offset, Into, Ok);
      end Read;
   begin
      Locate (Read'Access, File_Size, Result);
   end Locate;

   procedure Locate
     (Read : not null access procedure (Offset : Interfaces.Unsigned_64; Into : out Byte_Array; Ok : out Boolean);
      File_Size : Interfaces.Unsigned_64;
      Result    : out End_Record)
   is
      Window_Length : constant Interfaces.Unsigned_64 :=
        Interfaces.Unsigned_64'Min (File_Size, Tail_Window);
      --  File position of the window's first byte.
      Start  : constant Interfaces.Unsigned_64 := File_Size - Window_Length;
      Window_Store : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, Natural'Max (1, Natural (Window_Length)) - 1);
      Window : Byte_Array renames Window_Store.Data.all;
      Ok     : Boolean;

      subtype Size is Interfaces.Unsigned_64;

      --  A prepended executable can shift both the directory and the
      --  ZIP64 record. The variable-size record must end at the locator.
      procedure Read_Zip64 (At_Index : Natural) is
         Header : Byte_Array (0 .. Zip64_Length - 1);
         Locator : Natural;
         Stated, Actual, Stop : Size;

         function Matches (Position : Size) return Boolean is
         begin
            Read (Position, Header, Ok);
            return Ok and then U32_At (Header, 0) = Z64_EOCD_Signature
              and then U64_At (Header, 4) = Stop - Position - 12;
         end Matches;

         function Find_Shifted return Boolean is
            Block : constant Heap_Bytes.Holder := Heap_Bytes.Create (0, 65_538);
            High : Size := Stop - Zip64_Length + 1;
         begin
            while High > Stated loop
               declare
                  N : constant Natural := Natural (Size'Min (High - Stated, 65_536));
                  Low : constant Size := High - Size (N);
               begin
                  Read (Low, Block.Data (0 .. N + 2), Ok);
                  if not Ok then
                     return False;
                  end if;
                  for J in reverse 0 .. N - 1 loop
                     if U32_At (Block.Data.all, J) = Z64_EOCD_Signature
                       and then Matches (Low + Size (J))
                     then
                        Actual := Low + Size (J);
                        return True;
                     end if;
                  end loop;
                  High := Low;
               end;
            end loop;
            return False;
         end Find_Shifted;
      begin
         if At_Index < Locator_Length then
            return;
         end if;
         Locator := At_Index - Locator_Length;
         if U32_At (Window, Locator) /= Locator_Signature then
            return;
         end if;
         Stop := Start + Size (Locator);
         Stated := U64_At (Window, Locator + 8);
         if Stop < Zip64_Length or else Stated > Stop - Zip64_Length then
            return;
         end if;
         Actual := Stated;
         if not Matches (Actual) and then not Find_Shifted then
            return;
         end if;
         declare
            --  Total number of entries (bytes 32 .. 39).
            Count : constant Interfaces.Unsigned_64 := U64_At (Header, 32);
            Over  : constant Boolean := Count > Interfaces.Unsigned_64 (Natural'Last);
         begin
            Result :=
              (Found     => True,
               Count     => (if Over then Natural'Last else Natural (Count)),
               Capped    => Over,
               CD_Size   => U64_At (Header, 40),
               CD_Offset => U64_At (Header, 48),
               Shifted   => Actual /= Stated,
               Prefix    => Actual - Stated,
               Extension => Stop - Actual - Zip64_Length);
         end;
      end Read_Zip64;
   begin
      Result := (others => <>);
      if File_Size < Record_Length then
         return;
      end if;
      Read (Start, Window, Ok);
      if not Ok then
         return;
      end if;

      for P in reverse Window'First .. Window'Last - (Record_Length - 1) loop
         --  A stored ZIP inside a 7z also has a plausible prefix. Its
         --  comment ends before the outer archive's next header.
         if U32_At (Window, P) = EOCD_Signature
           and then P + Record_Length + Natural (U16_At (Window, P + 20)) = Window'Length
         then
            declare
               Count16  : constant Interfaces.Unsigned_16 := U16_At (Window, P + 10);
               Size32   : constant Interfaces.Unsigned_32 := U32_At (Window, P + 12);
               Off32    : constant Interfaces.Unsigned_32 := U32_At (Window, P + 16);
               Position : constant Interfaces.Unsigned_64 := Start + Interfaces.Unsigned_64 (P);
            begin
               if Count16 = 16#FFFF# or else Size32 = 16#FFFF_FFFF# or else Off32 = 16#FFFF_FFFF#
                 or else (P >= Locator_Length
                          and then U32_At (Window, P - Locator_Length) = Locator_Signature)
               then
                  Read_Zip64 (P);
                  if Result.Found then
                     return;
                  end if;
               end if;
               if Count16 = 16#FFFF# then
                  return;
               elsif Interfaces.Unsigned_64 (Off32) + Interfaces.Unsigned_64 (Size32) <= Position then
                  Result :=
                    (Found     => True,
                     Count     => Natural (Count16),
                     Capped    => False,
                     CD_Offset => Interfaces.Unsigned_64 (Off32),
                     CD_Size   => Interfaces.Unsigned_64 (Size32),
                     Shifted   => False,
                     Prefix    => Position - Size (Off32) - Size (Size32),
                     Extension => 0);
                  return;
               end if;
            end;
         end if;
      end loop;
   end Locate;

end Zlib.ZIP_End_Records;
