with Zlib.Zstd_Tables;
with Zlib.Zstd_XXH64;
with System.Atomic_Operations.Integer_Arithmetic;
with Ada.Unchecked_Deallocation;

package body Zlib.Zstd_Dictionaries is
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   Magic : constant Interfaces.Unsigned_32 := 16#EC30_A437#;

   type Reference_Count is new Integer with Atomic;
   package Counters is new System.Atomic_Operations.Integer_Arithmetic (Reference_Count);
   type Prepared is new Zstd_Context with record
      References : aliased Reference_Count := 1;
      Reserved : Interfaces.Unsigned_64 := 0;
      Next : Zstd_Context_Access;
      Info : Description;
      Content : Heap_Bytes.Holder;
   end record;
   procedure Free is new Ada.Unchecked_Deallocation (Zstd_Context'Class, Zstd_Context_Access);

   procedure Retain (Dictionaries : in out Zstd_Dictionary_Set) is
   begin
      if Dictionaries.Head /= null then
         Counters.Atomic_Add (Prepared (Dictionaries.Head.all).References, 1);
      end if;
   end Retain;

   procedure Release (Dictionaries : in out Zstd_Dictionary_Set) is
      Node : Zstd_Context_Access := Dictionaries.Head;
      Next : Zstd_Context_Access;
   begin
      Dictionaries.Head := null;
      while Node /= null loop
         exit when Counters.Atomic_Fetch_And_Subtract (Prepared (Node.all).References, 1) /= 1;
         Next := Prepared (Node.all).Next;
         Free (Node);
         Node := Next;
      end loop;
   end Release;

   procedure Add
     (Dictionaries : in out Zstd_Dictionary_Set; Dictionary : Byte_Array; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last)
   is
      Node : Zstd_Context_Access;
      Existing : constant Interfaces.Unsigned_64 :=
        (if Dictionaries.Head = null then 0 else Prepared (Dictionaries.Head.all).Reserved);
      Needed : constant Interfaces.Unsigned_64 := 131_072 + Interfaces.Unsigned_64 (Dictionary'Length);
   begin
      if Existing > Max_Memory_Bytes or else Needed > Max_Memory_Bytes - Existing then
         Status := Insufficient_Memory;
         return;
      end if;
      Node := new Prepared;
      Prepared (Node.all).Reserved := Existing + Needed;
      declare
         P : Prepared renames Prepared (Node.all);
      begin
         Parse (Dictionary, P.Info, Status);
         if Status = Ok then
            Heap_Bytes.Allocate (P.Content, Dictionary'Length - P.Info.Header);
            if P.Content.Data'Length > 0 then
               P.Content.Data.all := Dictionary (Dictionary'First + P.Info.Header .. Dictionary'Last);
            end if;
            P.Info.Header := 0;
            P.Next := Dictionaries.Head;
            Dictionaries.Head := Node;
         else
            Free (Node);
         end if;
      end;
   exception
      when Storage_Error =>
         Free (Node);
         Status := Insufficient_Memory;
   end Add;

   procedure Resolve
     (Dictionaries : Zstd_Dictionary_Set; ID : Interfaces.Unsigned_32; Encoding : Boolean;
      Info : out Description; Data : out Heap_Bytes.Byte_Array_Access)
   is
      Node : Zstd_Context_Access := Dictionaries.Head;
   begin
      while Node /= null loop
         declare
            P : Prepared renames Prepared (Node.all);
         begin
            if Encoding or else ID = P.Info.ID then
               Info := P.Info;
               Data := P.Content.Data;
               return;
            end if;
            Node := P.Next;
         end;
      end loop;
      Data := null;
      Info := (others => <>);
   end Resolve;

   function Word (Data : Byte_Array; Start : Natural) return Interfaces.Unsigned_32 is
      Result : Interfaces.Unsigned_32 := 0;
   begin
      for I in reverse 0 .. 3 loop
         Result := Result * 256 + Interfaces.Unsigned_32 (Data (Start + I));
      end loop;
      return Result;
   end Word;

   procedure Parse (Data : Byte_Array; Info : out Description; Status : out Status_Code) is
      Cursor : Natural := Data'First;
      Used : Natural;
      Bad_Dictionary : exception;

      procedure Load
        (Max_Code, Max_Log : Natural; Kind : Zstd_FSE.Field_Kind; Table : out Zstd_FSE.Decode_Table) is
         Counts : Zstd_Tables.Count_Array (0 .. Max_Code) := [others => 0];
         Log, Last : Natural;
      begin
         Zstd_FSE.Read_Counts (Data, Cursor, Max_Code, Counts, Log, Last, Used, Status);
         if Status /= Ok or else Log > Max_Log then
            raise Bad_Dictionary;
         end if;
         Cursor := Cursor + Used;
         Zstd_FSE.Build_Decode (Counts, Log, Table, Status, Kind);
         if Status /= Ok then
            raise Bad_Dictionary;
         end if;
      end Load;
   begin
      Status := Ok;
      Info := (others => <>);
      if Data'Length < 4 or else Word (Data, Cursor) /= Magic then
         return;
      end if;
      if Data'Length < 21 then
         raise Bad_Dictionary;
      end if;
      Info.ID := Word (Data, Cursor + 4);
      if Info.ID = 0 then
         raise Bad_Dictionary;
      end if;
      Cursor := Cursor + 8;
      Zstd_Huffman.Read_Table (Data, Cursor, Info.Literals, Used, Status);
      if Status /= Ok then
         raise Bad_Dictionary;
      end if;
      Cursor := Cursor + Used;
      Load (31, 8, Zstd_FSE.Offset_Code, Info.Sequences.Offset);
      Load (52, 9, Zstd_FSE.Match_Length, Info.Sequences.Match);
      Load (35, 9, Zstd_FSE.Literal_Length, Info.Sequences.Literal);
      Info.Sequences.Have := True;
      Info.Header := Cursor - Data'First + 12;
      if Info.Header >= Data'Length then
         raise Bad_Dictionary;
      end if;
      for D of Info.Repeats loop
         D := Positive (Word (Data, Cursor));
         if D > Data'Length - Info.Header then
            raise Bad_Dictionary;
         end if;
         Cursor := Cursor + 4;
      end loop;
   exception
      when Bad_Dictionary | Constraint_Error =>
         Status := Invalid_Header;
   end Parse;

   function Train
     (Samples : Byte_Array; Content_Size : Positive; Status : out Status_Code;
      Sample_Sizes : Zstd_Sample_Sizes := [];
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Segment_Size : Positive := 256) return Byte_Array is
      Size : constant Natural := Natural'Min (Samples'Length, Content_Size);
      Frequencies : Zstd_Tables.Value_Array (0 .. 255) := [others => 1];
      Hits : array (0 .. 4_095) of Natural := [others => 0];
      Present : array (Hits'Range) of Natural := [others => 0];
      Last_Seen : array (Hits'Range) of Natural := [others => 0];
      LL : Zstd_Tables.Value_Array (0 .. 35) := [others => 1];
      ML : Zstd_Tables.Value_Array (0 .. 52) := [others => 1];
      OFC : Zstd_Tables.Value_Array (0 .. 30) := [others => 1];
      Header : Byte_Array (1 .. 1_024);
      Used : Natural := 0;
      Length : Natural;
      Literals : Zstd_Huffman.Encode_Table;
      Usable : Boolean;
      Result : Heap_Bytes.Holder;

      function Bucket (I : Natural) return Natural is
        (Natural (Interfaces.Shift_Right (Word (Samples, I) * 2_654_435_761, 20)));

      procedure Put (Value : Interfaces.Unsigned_32) is
      begin
         for I in 0 .. 3 loop
            Used := Used + 1;
            Header (Used) := Byte (Interfaces.Shift_Right (Value, 8 * I) and 255);
         end loop;
      end Put;

      procedure Describe (Counts : Zstd_Tables.Count_Array; Log : Natural) is
      begin
         Zstd_FSE.Write_Counts (Counts, Log, Counts'Last, Header (Used + 1 .. Header'Last), Length, Status);
         if Status /= Ok then
            raise Constraint_Error;
         end if;
         Used := Used + Length;
      end Describe;

      procedure Learned (Freq : Zstd_Tables.Value_Array; Log : Positive) is
         Counts : Zstd_Tables.Count_Array (Freq'Range);
         Sum : Natural := 0;
      begin
         for N of Freq loop
            Sum := Sum + N;
         end loop;
         Zstd_FSE.Normalize (Freq, Sum, Freq'Last, Log, Counts, Status);
         if Status /= Ok then
            raise Constraint_Error;
         end if;
         Describe (Counts, Log);
      end Learned;

      procedure Each_Sample (Visit : not null access procedure (Offset, N_Bytes : Natural)) is
         Offset : Natural := 0;
      begin
         if Sample_Sizes'Length = 0 then
            Visit (0, Samples'Length);
            return;
         end if;
         for N of Sample_Sizes loop
            if N > Samples'Length - Offset then
               raise Constraint_Error;
            end if;
            Visit (Offset, N);
            Offset := Offset + N;
         end loop;
         if Offset /= Samples'Length then
            raise Constraint_Error;
         end if;
      end Each_Sample;

      procedure Observe (Offset, N_Bytes : Natural) is
         First : constant Natural := Samples'First + Offset;
         Last : constant Natural := First + (N_Bytes - 1);
         Run : Natural := 0;
         Skip : Natural := 0;
         procedure Hit (Frequency : in out Natural) is
         begin
            Frequency := Natural'Min (65_535, Frequency + 1);
         end Hit;
      begin
         for I in First .. Last - 3 loop
            declare
               Key : constant Natural := Bucket (I);
               Prior : constant Natural := Last_Seen (Key);
               Length : Natural := 0;
            begin
               Hits (Key) := Hits (Key) + 1;
               Last_Seen (Key) := I;
               if Skip > 0 then
                  Skip := Skip - 1;
               else
                  if Prior >= First and then Prior < I and then I - Prior <= 131_072 then
                     while Length < Natural'Min (Last - I + 1, 65_535)
                       and then Samples (Prior + Length) = Samples (I + Length)
                     loop
                        Length := Length + 1;
                     end loop;
                  end if;
                  if Length >= 4 then
                     Hit (LL (Zstd_Tables.Literal_Code (Run)));
                     Hit (ML (Zstd_Tables.Match_Code (Length)));
                     Hit (OFC (Zstd_Tables.Highest_Bit (I - Prior + 3)));
                     Skip := Length - 1;
                     Run := 0;
                  else
                     Run := (Run + 1) mod 131_072;
                  end if;
               end if;
            end;
         end loop;
      end Observe;

      procedure Select_Regions (Offset, N_Bytes : Natural) is
         function Share (N : Natural) return Natural is
           (Natural (Interfaces.Unsigned_64 (Size) * Interfaces.Unsigned_64 (N) / Samples'Length));
         First : constant Natural := Samples'First + Offset;
         Before : constant Natural := Share (Offset);
         Quota : constant Natural := Share (Offset + N_Bytes) - Before;
         Segments : constant Positive := 1 + (Integer'Max (Quota, 1) - 1) / Segment_Size;
      begin
         if Quota = 0 then
            return;
         end if;
         --  Search disjoint sample regions in linear time. Each chosen
         --  segment removes its features from subsequent coverage scores.
         for Part in 1 .. Segments loop
            declare
               function Boundary (N, K : Natural) return Natural is
                 (N / Segments * K + Natural'Min (K, N mod Segments));
               From : constant Natural := First + Boundary (N_Bytes, Part - 1);
               Stop : constant Natural := First + (Boundary (N_Bytes, Part) - 1);
               Base : constant Natural := Used + Before + Boundary (Quota, Part - 1);
               Width : constant Positive := Used + Before + Boundary (Quota, Part) - Base;
               Start : Natural := From;
               Score, Best : Interfaces.Unsigned_64 := 0;
               Key : Natural;
            begin
               if Width >= 4 then
                  for I in From .. Stop - 3 loop
                     Key := Bucket (I);
                     if Present (Key) = 0 then
                        Score := Score + Interfaces.Unsigned_64 (Hits (Key));
                     end if;
                     Present (Key) := Present (Key) + 1;
                     if I - From >= Width - 3 then
                        Key := Bucket (I - (Width - 3));
                        Present (Key) := Present (Key) - 1;
                        if Present (Key) = 0 then
                           Score := Score - Interfaces.Unsigned_64 (Hits (Key));
                        end if;
                     end if;
                     if I - From >= Width - 4 and then Score >= Best then
                        Best := Score;
                        Start := I - (Width - 4);
                     end if;
                  end loop;
                  for I in Stop - (Width - 1) .. Stop - 3 loop
                     Present (Bucket (I)) := 0;
                  end loop;
                  for I in Start .. Start + (Width - 4) loop
                     Hits (Bucket (I)) := 0;
                  end loop;
               end if;
               Result.Data (Base + 1 .. Base + Width) := Samples (Start .. Start + (Width - 1));
            end;
         end loop;
      end Select_Regions;
   begin
      if Size < 16 then
         Status := Invalid_Header;
         return [1 .. 0 => 0];
      end if;
      if Max_Memory_Bytes < 1_048_576 + 4 * Interfaces.Unsigned_64 (Size) then
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
      end if;
      Each_Sample (Observe'Access);
      for Item of Samples loop
         if Frequencies (Natural (Item)) < 65_535 then
            Frequencies (Natural (Item)) := Frequencies (Natural (Item)) + 1;
         end if;
      end loop;
      Put (Magic);
      Put (0);  --  Fill the ID after selecting the dictionary content.
      for Attempt in 1 .. 2 loop
         Zstd_Huffman.Build_Encode (Frequencies, Literals, Usable, Status);
         if Status = Ok and then Usable then
            Zstd_Huffman.Write_Table (Literals, Header (Used + 1 .. Header'Last), Length, Usable, Status);
            exit when Status = Ok and then Usable;
         end if;
         --  A uniform alphabet has no encodable weight variation.
         Frequencies (0) := 1_048_576;
      end loop;
      if Status /= Ok or else not Usable then
         Status := Invalid_Huffman_Code;
         return [1 .. 0 => 0];
      end if;
      Used := Used + Length;
      Learned (OFC, 8);
      Learned (ML, 9);
      Learned (LL, 9);
      Put (1);
      Put (4);
      Put (8);
      Heap_Bytes.Allocate (Result, Used + Size);
      Result.Data (1 .. Used) := Header (1 .. Used);
      Each_Sample (Select_Regions'Access);
      declare
         ID : constant Interfaces.Unsigned_32 := 32_768 + Interfaces.Unsigned_32
           (Zstd_XXH64.Compute (Result.Data (9 .. Result.Data'Last)) mod 2 ** 30);
      begin
         for I in 0 .. 3 loop
            Result.Data (5 + I) := Byte (Interfaces.Shift_Right (ID, I * 8) and 255);
         end loop;
      end;
      return Result.Data.all;
   exception
      when Constraint_Error =>
         Status := Invalid_Header;
         return [1 .. 0 => 0];
      when Storage_Error =>
         Status := Insufficient_Memory;
         return [1 .. 0 => 0];
   end Train;
end Zlib.Zstd_Dictionaries;
