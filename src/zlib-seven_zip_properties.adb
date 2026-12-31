with Zlib.Archive_Paths;
with Zlib.Archive_Metadata;
with Ada.Strings.UTF_Encoding.Conversions;
with Zlib.Heap_Objects;
with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Containers.Vectors;
with Zlib.Heap_Bytes;
with Zlib.Seven_Zip_Numbers;
with Zlib.Native_Files;

package body Zlib.Seven_Zip_Properties is
   use type Ada.Calendar.Time;
   use type Zlib.Native_Files.File_Kind;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   package Byte_Vectors is new Ada.Containers.Vectors
     (Index_Type   => Positive,
      Element_Type => Byte);

   function To_Byte_Array is new Zlib.Heap_Bytes.Vector_To_Array (Byte_Vectors);

   procedure Append_Bytes
     (Output : in out Byte_Vectors.Vector;
      Data   : Byte_Array) is
   begin
      for B of Data loop
         Output.Append (B);
      end loop;
   end Append_Bytes;

   procedure Append_U32_LE
     (Output : in out Byte_Vectors.Vector;
      Value  : Interfaces.Unsigned_32)
   is
      V : Interfaces.Unsigned_32 := Value;
   begin
      for I in 1 .. 4 loop
         pragma Unreferenced (I);
         Output.Append (Byte (V mod 256));
         V := V / 256;
      end loop;
   end Append_U32_LE;

   procedure Append_U64_LE
     (Output : in out Byte_Vectors.Vector;
      Value  : Interfaces.Unsigned_64)
   is
      V : Interfaces.Unsigned_64 := Value;
   begin
      for I in 1 .. 8 loop
         pragma Unreferenced (I);
         Output.Append (Byte (V mod 256));
         V := V / 256;
      end loop;
   end Append_U64_LE;

   function Bit_Is_Set
     (Data  : Byte_Array;
      First : Natural;
      Index : Natural) return Boolean
     with SPARK_Mode => On
   is
      Offset : Natural;
      Byte_Pos : Natural;
      Mask     : Byte;
   begin
      if Index = 0 then
         return False;
      end if;

      Offset := (Index - 1) / 8;
      if First > Natural'Last - Offset then
         return False;
      end if;

      Byte_Pos := First + Offset;
      if Byte_Pos not in Data'Range then
         return False;
      end if;

      Mask :=
        Byte
          (Interfaces.Shift_Right
             (Interfaces.Unsigned_8'(16#80#), (Index - 1) mod 8));
      return (Data (Byte_Pos) and Mask) /= 0;
   end Bit_Is_Set;

   function U64_LE
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_64
     with SPARK_Mode => On
   is
      Result : Interfaces.Unsigned_64 := 0;
   begin
      if Pos not in Data'Range
        or else Pos > Natural'Last - 7
        or else Pos + 7 > Data'Last
      then
         return 0;
      end if;

      for I in 0 .. 7 loop
         Result :=
           Result
           or Interfaces.Shift_Left
             (Interfaces.Unsigned_64 (Data (Pos + I)), 8 * I);
      end loop;
      return Result;
   end U64_LE;

   function U32_LE
     (Data : Byte_Array;
      Pos  : Natural) return Interfaces.Unsigned_32
     with SPARK_Mode => On
   is
      Result : Interfaces.Unsigned_32 := 0;
   begin
      if Pos not in Data'Range
        or else Pos > Natural'Last - 3
        or else Pos + 3 > Data'Last
      then
         return 0;
      end if;

      for I in 0 .. 3 loop
         Result :=
           Result
           or Interfaces.Shift_Left
             (Interfaces.Unsigned_32 (Data (Pos + I)), 8 * I);
      end loop;
      return Result;
   end U32_LE;

   function Read_Metadata
     (Data : Byte_Array; First, Count, File_Count : Natural; Is_Time : Boolean;
      Items : in out Entry_Metadata_Array) return Boolean
   is
      P : Natural := First;
      Width : constant Positive := (if Is_Time then 8 else 4);
      Remaining : Natural := Count;
      Partial : Boolean;
      Defined : Natural := 0;
      function Present (I : Positive) return Boolean is
        (not Partial or else Bit_Is_Set (Data, First + 1, I));
   begin
      if Count = 0 or else First not in Data'Range or else Count - 1 > Data'Last - First
        or else File_Count = 0 or else Items'Last > File_Count
      then
         return False;
      end if;
      Partial := Data (P) = 0;
      P := P + 1;
      Remaining := Remaining - 1;
      if Partial then
         if Remaining < (File_Count + 7) / 8 then
            return False;
         end if;
         P := P + (File_Count + 7) / 8;
         Remaining := Remaining - (File_Count + 7) / 8;
      end if;
      for I in 1 .. File_Count loop
         if Present (I) then
            Defined := Defined + 1;
         end if;
      end loop;
      if Defined > Remaining / Width then
         return False;
      end if;
      --  Some older attribute properties omit the inline flag.
      if Remaining - Defined * Width = 1 and then Data (P) = 0 then
         P := P + 1;
      elsif Is_Time or else Remaining /= Defined * Width then
         return False;
      end if;
      for I in 1 .. File_Count loop
         if Present (I) then
            if I in Items'Range then
               if Is_Time then
                  Items (I).Has_Modification_Time := True;
                  Items (I).Modification_Time := U64_LE (Data, P);
               else
                  Items (I).Has_Windows_Attributes := True;
                  Items (I).Windows_Attributes := U32_LE (Data, P);
               end if;
            end if;
            P := P + Width;
         end if;
      end loop;
      return True;
   end Read_Metadata;

   function Read_File_Time_Property
     (Data       : Byte_Array;
      First      : Natural;
      Count      : Natural;
      File_Count : Natural;
      Target     : Natural;
      Has_Time   : out Boolean;
      Time       : out Interfaces.Unsigned_64) return Boolean
   is
   begin
      Has_Time := False;
      Time := 0;
      if Target not in 1 .. File_Count then
         return False;
      end if;
      declare
         Selected : Entry_Metadata_Array (Target .. Target);
      begin
         if not Read_Metadata (Data, First, Count, File_Count, True, Selected) then
            return False;
         end if;
         Has_Time := Selected (Target).Has_Modification_Time;
         Time := Selected (Target).Modification_Time;
      end;
      return True;
   end Read_File_Time_Property;

   function Read_U32_Property
     (Data       : Byte_Array;
      First      : Natural;
      Count      : Natural;
      File_Count : Natural;
      Target     : Natural;
      Has_Value  : out Boolean;
      Value      : out Interfaces.Unsigned_32) return Boolean
   is
   begin
      Has_Value := False;
      Value := 0;
      if Target not in 1 .. File_Count then
         return False;
      end if;
      declare
         Selected : Entry_Metadata_Array (Target .. Target);
      begin
         if not Read_Metadata (Data, First, Count, File_Count, False, Selected) then
            return False;
         end if;
         Has_Value := Selected (Target).Has_Windows_Attributes;
         Value := Selected (Target).Windows_Attributes;
      end;
      return True;
   end Read_U32_Property;

   --  The leading space keeps a leading U+FEFF in a filename from being
   --  interpreted as a byte order marker by the runtime converters.
   function UTF16LE (Text : String; Terminated : Boolean) return Byte_Array is
      package UTF renames Ada.Strings.UTF_Encoding;
      Raw : constant String := UTF.Conversions.Convert (" " & Text, UTF.UTF_8, UTF.UTF_16LE);
   begin
      if UTF.Conversions.Convert (Raw, UTF.UTF_16LE, UTF.UTF_8) /= " " & Text then
         raise Constraint_Error;
      end if;
      return Result : Byte_Array (1 .. Raw'Length - (if Terminated then 0 else 2)) do
         for I in 1 .. Raw'Length - 2 loop
            Result (I) := Character'Pos (Raw (Raw'First + I + 1));
         end loop;
         if Terminated then
            Result (Result'Last - 1 .. Result'Last) := [0, 0];
         end if;
      end return;
   end UTF16LE;

   --  Validate every name during lookup without allocating a UTF-8
   --  copy of each unrelated entry on every extraction.
   procedure Advance_Name (Data : Byte_Array; Pos : in out Natural; Last : Natural) is
   begin
      while Pos < Last loop
         if Data (Pos) = 0 and then Data (Pos + 1) = 0 then
            Pos := Pos + 2;
            return;
         elsif Data (Pos + 1) in 16#D8# .. 16#DB# then
            if Last - Pos < 3 or else Data (Pos + 3) not in 16#DC# .. 16#DF# then
               raise Constraint_Error;
            end if;
            Pos := Pos + 4;
         elsif Data (Pos + 1) in 16#DC# .. 16#DF# then
            raise Constraint_Error;
         else
            Pos := Pos + 2;
         end if;
      end loop;
      raise Constraint_Error;
   end Advance_Name;

   function Read_Name (Data : Byte_Array; Pos : in out Natural; Last : Natural) return String is
      package UTF renames Ada.Strings.UTF_Encoding;
      First : constant Natural := Pos;
   begin
      Advance_Name (Data, Pos, Last);
      declare
         Raw : constant String (1 .. Pos - First - 2) with Import, Address => Data (First)'Address;
         Text : constant String := UTF.Conversions.Convert (" " & ASCII.NUL & Raw, UTF.UTF_16LE, UTF.UTF_8);
      begin
         return Text (Text'First + 1 .. Text'Last);
      end;
   end Read_Name;

   function Name_Index
     (Data       : Byte_Array;
      First      : Natural;
      Count      : Natural;
      File_Count : Natural;
      Entry_Name : String;
      Index      : out Natural) return Boolean
   is
      Encoded : constant Byte_Array := UTF16LE (Entry_Name, Terminated => True);
      Start : Natural;
      Last : constant Natural := First + Count - 1;
      Pos : Natural := First + 1;
   begin
      Index := 0;
      if Count = 0 or else Data (First) /= 0 then
         return False;
      end if;
      for I in 1 .. File_Count loop
         Start := Pos;
         Advance_Name (Data, Pos, Last);
         if Data (Start .. Pos - 1) = Encoded then
            if Index /= 0 then
               Index := 0;
               return False;
            end if;
            Index := I;
         end if;
      end loop;
      return Pos = Last + 1 and then Index /= 0;
   exception
      when Constraint_Error | Ada.Strings.UTF_Encoding.Encoding_Error =>
         Index := 0;
         return False;
   end Name_Index;

   function Read_Target_Entry
     (Data        : Byte_Array;
      Pos         : in out Natural;
      Last        : Natural;
      File_Count  : Natural;
      Entry_Name  : String;
      Target      : out Files_Info_Target;
      Stream_Count : out Natural) return Boolean
   is
      type Boolean_Array is array (Positive range <>) of Boolean;
      type Files_Record is record
         File_Has_Stream : Boolean_Array (1 .. File_Count) := [others => True];
         File_Is_Directory : Boolean_Array (1 .. File_Count) := [others => False];
         Info : Entry_Metadata_Array (1 .. File_Count);
      end record;
      package Files_Storage is new Heap_Objects (Files_Record);
      Files : Files_Storage.Holder;
      File_Has_Stream : Boolean_Array renames Files.Data.File_Has_Stream;
      File_Is_Directory : Boolean_Array renames Files.Data.File_Is_Directory;
      Empty_Count         : Natural := 0;
      Name_Found          : Boolean := False;
      Seen_Empty, Seen_Files : Boolean := False;
      Prop_Id             : Byte := 0;
      Prop_Size_U64       : Interfaces.Unsigned_64 := 0;
   begin
      Target := (others => <>);
      Stream_Count := 0;

      if File_Count = 0 then
         return False;
      end if;

      loop
         if Pos > Last then
            return False;
         end if;

         Prop_Id := Data (Pos);
         Pos := Pos + 1;
         exit when Prop_Id = 0;

         if not Zlib.Seven_Zip_Numbers.Read_Number
           (Data, Pos, Last, Prop_Size_U64)
           or else Prop_Size_U64 > Interfaces.Unsigned_64 (Natural'Last)
           or else Prop_Size_U64 > Interfaces.Unsigned_64 (Last - Pos + 1)
         then
            return False;
         end if;

         declare
            Prop_Size  : constant Natural := Natural (Prop_Size_U64);
            Prop_First : constant Natural := Pos;
            Prop_Last  : constant Natural :=
              (if Prop_Size = 0 then Prop_First - 1 else Prop_First + Prop_Size - 1);
         begin
            case Prop_Id is
               when 16#11# =>
                  if Name_Found or else Prop_Size = 0
                    or else Prop_Size mod 2 = 0
                    or else Prop_Size < 1 + 2 * File_Count
                    or else not Name_Index
                      (Data, Prop_First, Prop_Size, File_Count, Entry_Name,
                       Target.File_Index)
                  then
                     return False;
                  end if;
                  Name_Found := True;

               when 16#0E# =>
                  if Seen_Empty or else Prop_Size /= (File_Count + 7) / 8 then
                     return False;
                  end if;

                  Seen_Empty := True;
                  Empty_Count := 0;
                  for I in 1 .. File_Count loop
                     if Bit_Is_Set (Data, Prop_First, I) then
                        File_Has_Stream (I) := False;
                        File_Is_Directory (I) := True;
                        Empty_Count := Empty_Count + 1;
                     else
                        File_Has_Stream (I) := True;
                        File_Is_Directory (I) := False;
                     end if;
                  end loop;

               when 16#0F# =>
                  if not Seen_Empty or else Seen_Files
                    or else Prop_Size /= (Empty_Count + 7) / 8
                  then
                     return False;
                  end if;

                  Seen_Files := True;
                  declare
                     Empty_Index : Natural := 0;
                  begin
                     for I in 1 .. File_Count loop
                        if not File_Has_Stream (I) then
                           Empty_Index := Empty_Index + 1;
                           File_Is_Directory (I) :=
                             not Bit_Is_Set (Data, Prop_First, Empty_Index);
                        end if;
                     end loop;
                  end;

               when 16#10# =>
                  for I in 1 .. File_Count loop
                     if Bit_Is_Set (Data, Prop_First, I) then
                        return False;
                     end if;
                  end loop;

               when 16#14# | 16#15# =>
                  if not Read_Metadata (Data, Prop_First, Prop_Size, File_Count, Prop_Id = 16#14#, Files.Data.Info) then
                     return False;
                  end if;

               when others =>
                  null;
            end case;

            Pos := Prop_Last + 1;
         end;
      end loop;

      if not Name_Found or else Target.File_Index = 0 then
         return False;
      end if;

      Target.Has_Stream := File_Has_Stream (Target.File_Index);
      Target.Is_Directory := File_Is_Directory (Target.File_Index);
      if not Archive_Paths.Matches_Kind (Entry_Name, Target.Is_Directory) then
         return False;
      end if;
      Target.Metadata := Files.Data.Info (Target.File_Index);
      Target.Metadata.Is_Directory := Target.Is_Directory;

      for I in 1 .. File_Count loop
         if File_Has_Stream (I) then
            Stream_Count := Stream_Count + 1;
            if I = Target.File_Index then
               Target.Stream_Index := Stream_Count;
            end if;
         end if;
      end loop;

      return True;
   exception
      when Storage_Error => raise;
      when others =>
         Target := (others => <>);
         Stream_Count := 0;
         return False;
   end Read_Target_Entry;

   function Metadata_Image (Metadata : Seven_Zip_Entry_Metadata) return Byte_Array
   is
      Header : Byte_Vectors.Vector;
   begin
      if Metadata.Has_Modification_Time then
         Header.Append (16#14#); --  MTime
         Append_Bytes (Header, Zlib.Seven_Zip_Numbers.Encode_Number (10));
         Header.Append (1); --  all entries defined
         Header.Append (0); --  inline values, not external
         Append_U64_LE (Header, Metadata.Modification_Time);
      end if;

      if Metadata.Has_Windows_Attributes then
         Header.Append (16#15#); --  WinAttributes
         Append_Bytes (Header, Zlib.Seven_Zip_Numbers.Encode_Number (6));
         Header.Append (1); --  all entries defined
         Header.Append (0); --  inline values, not external
         Append_U32_LE (Header, Metadata.Windows_Attributes);
      end if;

      return To_Byte_Array (Header);
   end Metadata_Image;

   function Metadata_Image (Metadata : Entry_Metadata_Array) return Byte_Array
   is
      Header              : Byte_Vectors.Vector;
      All_Have_MTime      : Boolean := Metadata'Length > 0;
      All_Have_Attributes : Boolean := Metadata'Length > 0;
   begin
      for Item of Metadata loop
         All_Have_MTime :=
           All_Have_MTime and then Item.Has_Modification_Time;
         All_Have_Attributes :=
           All_Have_Attributes and then Item.Has_Windows_Attributes;
      end loop;

      if All_Have_MTime then
         Header.Append (16#14#); --  MTime
         Append_Bytes
           (Header,
            Zlib.Seven_Zip_Numbers.Encode_Number
              (Interfaces.Unsigned_64 (2 + 8 * Metadata'Length)));
         Header.Append (1); --  all entries defined
         Header.Append (0); --  inline values, not external
         for Item of Metadata loop
            Append_U64_LE (Header, Item.Modification_Time);
         end loop;
      end if;

      if All_Have_Attributes then
         Header.Append (16#15#); --  WinAttributes
         Append_Bytes
           (Header,
            Zlib.Seven_Zip_Numbers.Encode_Number
              (Interfaces.Unsigned_64 (2 + 4 * Metadata'Length)));
         Header.Append (1); --  all entries defined
         Header.Append (0); --  inline values, not external
         for Item of Metadata loop
            Append_U32_LE (Header, Item.Windows_Attributes);
         end loop;
      end if;

      return To_Byte_Array (Header);
   end Metadata_Image;

   function Source_Metadata
     (Input_Path : String) return Seven_Zip_Entry_Metadata
   is
      --  The epoch in UTC: Ada.Calendar.Time_Of reads its arguments as local
      --  time, which shifted every stored time by the zone's offset.
      Unix_Epoch          : constant Ada.Calendar.Time :=
        Ada.Calendar.Formatting.Time_Of (1970, 1, 1, 0.0, Time_Zone => 0);
      Filetime_Unix_Epoch : constant Interfaces.Unsigned_64 :=
        116_444_736_000_000_000;
      Ticks_Per_Second    : constant Long_Long_Float := 10_000_000.0;
      Metadata            : Seven_Zip_Entry_Metadata :=
        No_Seven_Zip_Entry_Metadata;
      Link : constant Boolean := Native_Files.Is_Link (Input_Path);
      Is_Directory : constant Boolean := not Link and then Native_Files.Kind (Input_Path) = Native_Files.Directory;
      Seconds             : Duration;
      Ticks               : Interfaces.Unsigned_64 := 0;
   begin
      Metadata.Is_Directory := Is_Directory;
      if Link then
         Native_Files.Source_Attributes (Input_Path, Metadata);
         return Metadata;
      end if;
      Seconds := Zlib.Native_Files.Modification_Time (Input_Path) - Unix_Epoch;
      Metadata.Has_Modification_Time := True;

      if Seconds >= 0.0 then
         Ticks :=
           Interfaces.Unsigned_64
             (Long_Long_Integer (Long_Long_Float (Seconds) * Ticks_Per_Second));
         Metadata.Modification_Time := Filetime_Unix_Epoch + Ticks;
      else
         Ticks :=
           Interfaces.Unsigned_64
             (Long_Long_Integer
                (Long_Long_Float (-Seconds) * Ticks_Per_Second));
         if Ticks <= Filetime_Unix_Epoch then
            Metadata.Modification_Time := Filetime_Unix_Epoch - Ticks;
         else
            Metadata.Has_Modification_Time := False;
         end if;
      end if;

      Metadata.Has_Windows_Attributes := True;
      Metadata.Windows_Attributes :=
        (if Is_Directory then 16#0000_0010# else 16#0000_0020#);
      if not Zlib.Native_Files.Is_Owner_Writable (Input_Path) then
         Metadata.Windows_Attributes :=
           Metadata.Windows_Attributes or 16#0000_0001#;
      end if;

      Native_Files.Source_Attributes (Input_Path, Metadata);
      return Metadata;
   exception
      when others =>
         return No_Seven_Zip_Entry_Metadata;
   end Source_Metadata;

   procedure Apply_Metadata
     (Path     : String;
      Metadata : Seven_Zip_Entry_Metadata)
   is
   begin
      Archive_Metadata.Apply (Path, Archive_Metadata.Seven (Metadata));
   end Apply_Metadata;

end Zlib.Seven_Zip_Properties;
