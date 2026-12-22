with AUnit.Assertions; use AUnit.Assertions;
with Zlib;

package body Zlib_Compression_Level_Tests is
   use type Zlib.Byte;
   use type Zlib.Status_Code;

   overriding function Name
     (T : Test_Case)
      return AUnit.Message_String
   is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Zlib compression level API");
   end Name;

   procedure Assert_Same
     (Actual   : Zlib.Byte_Array;
      Expected : Zlib.Byte_Array;
      Message  : String)
   is
   begin
      Assert (Actual'Length = Expected'Length, Message & ": length mismatch");
      for I in Expected'Range loop
         Assert
           (Actual (Actual'First + (I - Expected'First)) = Expected (I),
            Message & ": byte mismatch");
      end loop;
   end Assert_Same;

   function Binary_Input return Zlib.Byte_Array is
      Result : Zlib.Byte_Array (1 .. 512);
   begin
      for I in Result'Range loop
         Result (I) := Zlib.Byte ((I * 37 + I / 3) mod 256);
      end loop;
      return Result;
   end Binary_Input;

   function Repeated_Input return Zlib.Byte_Array is
      Result : Zlib.Byte_Array (1 .. 4096);
   begin
      for I in Result'Range loop
         Result (I) := Zlib.Byte (Character'Pos ('A') + (I mod 4));
      end loop;
      return Result;
   end Repeated_Input;

   function Distance_Choice_Input return Zlib.Byte_Array is
      Result : Zlib.Byte_Array (1 .. 8192);
   begin
      for I in Result'Range loop
         case I mod 97 is
            when 0 .. 31 =>
               Result (I) := Zlib.Byte (Character'Pos ('a') + (I mod 7));
            when 32 .. 63 =>
               Result (I) := Zlib.Byte (Character'Pos ('A') + (I mod 5));
            when others =>
               Result (I) := Zlib.Byte ((I * 19 + I / 11) mod 251);
         end case;
      end loop;

      for Base in 1 .. 16 loop
         declare
            Target : constant Natural := 4096 + Base * 64;
         begin
            for Offset in 0 .. 47 loop
               Result (Target + Offset) := Result (Base * 64 + Offset);
            end loop;
            for Offset in 0 .. 47 loop
               Result (Target + 128 + Offset) := Result (Target + Offset);
            end loop;
         end;
      end loop;

      return Result;
   end Distance_Choice_Input;

   function Git_Shaped_Input return Zlib.Byte_Array is
   begin
      return
        [1  => Zlib.Byte (Character'Pos ('b')),
         2  => Zlib.Byte (Character'Pos ('l')),
         3  => Zlib.Byte (Character'Pos ('o')),
         4  => Zlib.Byte (Character'Pos ('b')),
         5  => Zlib.Byte (Character'Pos (' ')),
         6  => Zlib.Byte (Character'Pos ('1')),
         7  => Zlib.Byte (Character'Pos ('2')),
         8  => 0,
         9  => Zlib.Byte (Character'Pos ('h')),
         10 => Zlib.Byte (Character'Pos ('e')),
         11 => Zlib.Byte (Character'Pos ('l')),
         12 => Zlib.Byte (Character'Pos ('l')),
         13 => Zlib.Byte (Character'Pos ('o')),
         14 => Zlib.Byte (Character'Pos (ASCII.LF))];
   end Git_Shaped_Input;

   procedure Assert_Level_Roundtrip
     (Input   : Zlib.Byte_Array;
      Wrapper : Zlib.Header_Type;
      Level   : Zlib.Compression_Level;
      Message : String)
   is
   begin
      case Wrapper is
         when Zlib.GZip =>
            declare
               Compress_Status : Zlib.Status_Code := Zlib.Ok;
               Inflate_Status  : Zlib.Status_Code := Zlib.Ok;
               Compressed      : constant Zlib.Byte_Array :=
                 Zlib.GZip (Input, Level, Compress_Status);
               Inflated        : constant Zlib.Byte_Array :=
                 Zlib.Inflate_With_Header (Compressed, Zlib.GZip, Inflate_Status);
            begin
               Assert (Compress_Status = Zlib.Ok, Message & ": compression status");
               Assert (Inflate_Status = Zlib.Ok, Message & ": inflate status");
               Assert_Same (Inflated, Input, Message & ": roundtrip");
            end;

         when Zlib.Raw_Deflate =>
            declare
               Compress_Status : Zlib.Status_Code := Zlib.Ok;
               Inflate_Status  : Zlib.Status_Code := Zlib.Ok;
               Compressed      : constant Zlib.Byte_Array :=
                 Zlib.Deflate_Raw (Input, Level, Compress_Status);
               Inflated        : constant Zlib.Byte_Array :=
                 Zlib.Inflate_With_Header (Compressed, Zlib.Raw_Deflate, Inflate_Status);
            begin
               Assert (Compress_Status = Zlib.Ok, Message & ": compression status");
               Assert (Inflate_Status = Zlib.Ok, Message & ": inflate status");
               Assert_Same (Inflated, Input, Message & ": roundtrip");
            end;

         when others =>
            declare
               Compress_Status : Zlib.Status_Code := Zlib.Ok;
               Inflate_Status  : Zlib.Status_Code := Zlib.Ok;
               Compressed      : constant Zlib.Byte_Array :=
                 Zlib.Deflate (Input, Level, Compress_Status);
               Inflated        : constant Zlib.Byte_Array :=
                 Zlib.Inflate (Compressed, Inflate_Status);
            begin
               Assert (Compress_Status = Zlib.Ok, Message & ": compression status");
               Assert (Inflate_Status = Zlib.Ok, Message & ": inflate status");
               Assert_Same (Inflated, Input, Message & ": roundtrip");
            end;
      end case;
   end Assert_Level_Roundtrip;

   procedure Test_Level_Constants
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
   begin
      Assert (Zlib.Compression_Level'Image (Zlib.Compression_Level'First) = " 0",
              "Compression_Level first must be 0");
      Assert (Zlib.Compression_Level'Image (Zlib.Compression_Level'Last) = " 9",
              "Compression_Level last must be 9");
      Assert (Zlib.Compression_Level'Image (Zlib.Default_Level) = " 6",
              "Default_Level must be 6");
   end Test_Level_Constants;

   procedure Test_Representative_Levels_Roundtrip
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Input : constant Zlib.Byte_Array := Binary_Input;
   begin
      declare
         Levels : constant array (Positive range 1 .. 3) of Zlib.Compression_Level :=
           [1 => 0, 2 => 1, 3 => 6];
      begin
         for Level of Levels loop
            Assert_Level_Roundtrip (Input, Zlib.Zlib_Header, Level, "zlib level" & Level'Image);
            Assert_Level_Roundtrip (Input, Zlib.GZip, Level, "gzip level" & Level'Image);
            Assert_Level_Roundtrip (Input, Zlib.Raw_Deflate, Level, "raw level" & Level'Image);
         end loop;
      end;
   end Test_Representative_Levels_Roundtrip;

   procedure Test_All_Levels_Roundtrip
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
   begin
      for Level in Zlib.Compression_Level loop
         Assert_Level_Roundtrip (Binary_Input, Zlib.Zlib_Header, Level, "binary all levels" & Level'Image);
         Assert_Level_Roundtrip (Git_Shaped_Input, Zlib.GZip, Level, "Git-shaped all levels" & Level'Image);
         Assert_Level_Roundtrip (Repeated_Input, Zlib.Raw_Deflate, Level, "repeated all levels" & Level'Image);
      end loop;
   end Test_All_Levels_Roundtrip;

   procedure Test_Level_Zero_Equals_Stored
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Input    : constant Zlib.Byte_Array := Binary_Input;
      Status_A : Zlib.Status_Code;
      Status_B : Zlib.Status_Code;
      A        : constant Zlib.Byte_Array := Zlib.Deflate (Input, Zlib.Compression_Level'(0), Status_A);
      B        : constant Zlib.Byte_Array := Zlib.Deflate_Stored (Input, Status_B);
   begin
      Assert (Status_A = Zlib.Ok, "level 0 Deflate status");
      Assert (Status_B = Zlib.Ok, "Deflate_Stored status");
      Assert_Same (A, B, "level 0 must equal stored zlib output");
   end Test_Level_Zero_Equals_Stored;

   procedure Test_Level_One_Equals_Fixed
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Input    : constant Zlib.Byte_Array := Binary_Input;
      Status_A : Zlib.Status_Code;
      Status_B : Zlib.Status_Code;
      A        : constant Zlib.Byte_Array := Zlib.Deflate (Input, Zlib.Compression_Level'(1), Status_A);
      B        : constant Zlib.Byte_Array := Zlib.Deflate_Fixed (Input, Status_B);
   begin
      Assert (Status_A = Zlib.Ok, "level 1 Deflate status");
      Assert (Status_B = Zlib.Ok, "Deflate_Fixed status");
      Assert_Same (A, B, "level 1 must equal fixed zlib output");
   end Test_Level_One_Equals_Fixed;

   procedure Test_GZip_Metadata_Level_Roundtrip
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Input    : constant Zlib.Byte_Array := Git_Shaped_Input;
      Metadata : Zlib.GZip_Metadata := Zlib.No_GZip_Metadata;
      Compress_Status : Zlib.Status_Code := Zlib.Ok;
      Inflate_Status  : Zlib.Status_Code := Zlib.Ok;
   begin
      Zlib.Set_Name (Metadata, "level-one-shot.txt");
      Zlib.Set_Comment (Metadata, "one-shot compression level metadata");
      Zlib.Set_MTime (Metadata, 42);
      Zlib.Set_OS (Metadata, 3);
      Zlib.Set_Header_CRC (Metadata, True);

      declare
         Compressed : constant Zlib.Byte_Array :=
           Zlib.GZip (Input, Zlib.Default_Level, Metadata, Compress_Status);
         Inflated   : constant Zlib.Byte_Array :=
           Zlib.Inflate_With_Header (Compressed, Zlib.GZip, Inflate_Status);
      begin
         Assert (Compress_Status = Zlib.Ok, "gzip metadata level compression status");
         Assert (Inflate_Status = Zlib.Ok, "gzip metadata level inflate status");
         Assert_Same (Inflated, Input, "gzip metadata level roundtrip");
      end;
   end Test_GZip_Metadata_Level_Roundtrip;

   procedure Test_Level_Output_Deterministic
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Input : constant Zlib.Byte_Array := Repeated_Input;
   begin
      for Level in Zlib.Compression_Level loop
         declare
            Status_A : Zlib.Status_Code;
            Status_B : Zlib.Status_Code;
            A : constant Zlib.Byte_Array := Zlib.Deflate_Raw (Input, Level, Status_A);
            B : constant Zlib.Byte_Array := Zlib.Deflate_Raw (Input, Level, Status_B);
         begin
            Assert (Status_A = Zlib.Ok and then Status_B = Zlib.Ok,
                    "level deterministic statuses" & Level'Image);
            Assert_Same (A, B, "raw level deterministic output" & Level'Image);
         end;
      end loop;
   end Test_Level_Output_Deterministic;

   procedure Test_High_Level_Distance_Tuning_Does_Not_Regress
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Input          : constant Zlib.Byte_Array := Distance_Choice_Input;
      Default_Status : Zlib.Status_Code;
      High_Status    : Zlib.Status_Code;
      Default_Output : constant Zlib.Byte_Array :=
        Zlib.Deflate_Raw (Input, Zlib.Default_Level, Default_Status);
      High_Output    : constant Zlib.Byte_Array :=
        Zlib.Deflate_Raw (Input, Zlib.Compression_Level'(9), High_Status);
   begin
      Assert (Default_Status = Zlib.Ok, "default-level distance tuning setup");
      Assert (High_Status = Zlib.Ok, "level 9 distance tuning status");
      Assert
        (High_Output'Length <= Default_Output'Length,
         "level 9 distance tuning must not produce larger raw output than default level");
   end Test_High_Level_Distance_Tuning_Does_Not_Regress;

   --  Long repetitive inputs: zeros across a block boundary and a 37-byte period. The optimal-parse levels
   --  once took seconds per 10 KB here and produced larger output than the default level.
   procedure Test_High_Levels_Not_Larger_On_Repetitive_Input
     (T : in out AUnit.Test_Cases.Test_Case'Class)
   is
      pragma Unreferenced (T);
      Zeros  : constant Zlib.Byte_Array (1 .. 100_000) := [others => 0];
      Period : Zlib.Byte_Array (1 .. 100_000);

      procedure Check (Input : Zlib.Byte_Array) is
         Default_Status : Zlib.Status_Code;
         Default_Output : constant Zlib.Byte_Array := Zlib.Deflate (Input, Zlib.Default_Level, Default_Status);
      begin
         Assert (Default_Status = Zlib.Ok, "default level status");
         for Level in Zlib.Compression_Level range 7 .. 9 loop
            declare
               Status : Zlib.Status_Code;
               Output : constant Zlib.Byte_Array := Zlib.Deflate (Input, Level, Status);
            begin
               Assert (Status = Zlib.Ok, "level" & Level'Image & " status");
               Assert (Output'Length <= Default_Output'Length,
                       "level" & Level'Image & " output" & Output'Length'Image & " larger than default"
                       & Default_Output'Length'Image & " for" & Input'Length'Image & " bytes");
            end;
            Assert_Level_Roundtrip (Input, Zlib.Zlib_Header, Level, "repetitive level" & Level'Image);
         end loop;
      end Check;
   begin
      for I in Period'Range loop
         Period (I) := Zlib.Byte (I mod 37 + 65);
      end loop;
      Check (Zeros (1 .. 65_535));
      Check (Zeros);
      Check (Period);
   end Test_High_Levels_Not_Larger_On_Repetitive_Input;

   overriding procedure Register_Tests
     (T : in out Test_Case)
   is
      use AUnit.Test_Cases;
   begin
      Registration.Register_Routine (T, Test_Level_Constants'Access,
                                     "Compression_Level constants are stable");
      Registration.Register_Routine (T, Test_Representative_Levels_Roundtrip'Access,
                                     "representative levels roundtrip through every wrapper");
      Registration.Register_Routine (T, Test_All_Levels_Roundtrip'Access,
                                     "all levels roundtrip representative payloads");
      Registration.Register_Routine (T, Test_Level_Zero_Equals_Stored'Access,
                                     "level 0 maps to Stored");
      Registration.Register_Routine (T, Test_Level_One_Equals_Fixed'Access,
                                     "level 1 maps to Fixed");
      Registration.Register_Routine (T, Test_GZip_Metadata_Level_Roundtrip'Access,
                                     "gzip metadata level overload roundtrips");
      Registration.Register_Routine (T, Test_Level_Output_Deterministic'Access,
                                     "level outputs are deterministic");
      Registration.Register_Routine
        (T, Test_High_Levels_Not_Larger_On_Repetitive_Input'Access,
         "levels 7 .. 9 are never larger than the default on long repetitive input");
      Registration.Register_Routine
        (T, Test_High_Level_Distance_Tuning_Does_Not_Regress'Access,
         "high levels keep distance-tuned output bounded");
   end Register_Tests;
end Zlib_Compression_Level_Tests;
