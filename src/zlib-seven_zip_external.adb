with Ada.Containers.Vectors;
with Zlib.Heap_Bytes;
with Zlib.Seven_Zip_Container;
with Zlib.Seven_Zip_Digests;
with Zlib.Seven_Zip_Numbers;

package body Zlib.Seven_Zip_External is
   use type Offset;
   package Bytes is new Ada.Containers.Vectors (Positive, Byte);
   function Image is new Heap_Bytes.Vector_To_Array (Bytes);

   function Expand
     (Header : Byte_Array; Base, Available : Offset; Password : String;
      Fetch : not null access function (First, Last : Offset) return Byte_Array;
      Start, Length : out Offset; Status : out Status_Code; Encoded : Boolean := False) return Byte_Array
   is
      P : Natural := Header'First;
      Result : Bytes.Vector;
      Auxiliary : Heap_Bytes.Holder;
      Auxiliary_Count : Natural := 0;
      Failed : exception;

      procedure Put (Data : Byte_Array) is
      begin
         for B of Data loop
            Result.Append (B);
         end loop;
      end Put;

      procedure Number (N : Natural) is
      begin
         Put (Seven_Zip_Numbers.Encode_Number (Offset (N)));
      end Number;

      function Num return Offset is
         V : Offset;
      begin
         if not Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, V) then
            raise Constraint_Error;
         end if;
         return V;
      end Num;

      function Take (Tag : Byte) return Boolean is
      begin
         if Header (P) /= Tag then
            return False;
         end if;
         P := P + 1;
         return True;
      end Take;

      procedure Expect (Tag : Byte) is
      begin
         if not Take (Tag) then
            raise Constraint_Error;
         end if;
      end Expect;

      function Name (Index : Natural) return String is
         S : constant String := Index'Image;
      begin
         return S (2 .. S'Last);
      end Name;

      function Resolve (Index : Natural) return Byte_Array is
      begin
         if Index >= Auxiliary_Count then
            raise Constraint_Error;
         end if;
         declare
            Data : constant Byte_Array := Extract_Seven_Zip (Auxiliary.Data.all, Name (Index), Password, Status);
         begin
            if Status /= Ok then
               raise Failed;
            end if;
            return Data;
         end;
      end Resolve;

      --  Walk the descriptors to locate the unpack sizes. The ordinary
      --  folder parser validates methods and graph bindings on extraction.
      function Folders (Data : Byte_Array; Cursor : in out Natural; Count : Positive) return Natural is
         Total : Natural := 0;
         function Read return Natural is
            Value : Offset;
         begin
            if not Seven_Zip_Numbers.Read_Number (Data, Cursor, Data'Last, Value) then
               raise Constraint_Error;
            end if;
            return Natural (Value);
         end Read;
         procedure Skip (N : Natural) is
         begin
            Cursor := Cursor + N;
            if Cursor > Data'Last + 1 then
               raise Constraint_Error;
            end if;
         end Skip;
      begin
         for I in 1 .. Count loop
            declare
               Coders : constant Positive := Read;
               Inputs, Outputs : Natural := 0;
            begin
               for J in 1 .. Coders loop
                  declare
                     Flag : constant Byte := Data (Cursor);
                  begin
                     Skip (1 + Natural (Flag and 15));
                     if (Flag and 16) /= 0 then
                        Inputs := Inputs + Read;
                        Outputs := Outputs + Read;
                     else
                        Inputs := Inputs + 1;
                        Outputs := Outputs + 1;
                     end if;
                     if (Flag and 32) /= 0 then
                        Skip (Read);
                     end if;
                  end;
               end loop;
               if Outputs = 0 or else Outputs > Inputs then
                  raise Constraint_Error;
               end if;
               Total := Total + Outputs;
               for J in 1 .. 2 * (Outputs - 1) + (if Inputs > Outputs then Inputs - Outputs + 1 else 0) loop
                  declare
                     Ignored : constant Natural := Read;
                     pragma Unreferenced (Ignored);
                  begin
                     null;
                  end;
               end loop;
            end;
         end loop;
         return Total;
      end Folders;

      procedure Streams (Additional : Boolean) is
         N, Count, Outputs, First, Substreams : Natural;
         Checks : Seven_Zip_Digests.Checks.Vector;
         procedure Skip_Numbers (How_Many : Natural) is
         begin
            for I in 1 .. How_Many loop
               declare
                  Ignored : constant Offset := Num;
                  pragma Unreferenced (Ignored);
               begin
                  null;
               end;
            end loop;
         end Skip_Numbers;
      begin
         Expect (6);
         Start := Num;
         if Start > Available then
            raise Constraint_Error;
         end if;
         Put ([4, 6, 0]);
         First := P;
         N := Positive (Num);
         Expect (9);
         Length := 0;
         for I in 1 .. N loop
            declare
               Size : constant Offset := Num;
            begin
               if Size > Available - Start - Length then
                  raise Constraint_Error;
               end if;
               Length := Length + Size;
            end;
         end loop;
         if Take (10) then
            Seven_Zip_Digests.Read (Header, P, N, Checks);
         end if;
         Expect (0);
         Expect (7);
         Expect (11);
         Count := Positive (Num);
         if Count > N then
            raise Constraint_Error;
         end if;
         Put (Header (First .. P - 1));
         Result.Append (0);
         if Take (0) then
            First := P;
            Outputs := Folders (Header, P, Count);
            Put (Header (First .. P - 1));
         else
            Expect (1);
            if Additional then
               raise Constraint_Error;
            end if;
            declare
               Data : constant Byte_Array := Resolve (Natural (Num));
               Cursor : Natural := Data'First;
            begin
               Outputs := Folders (Data, Cursor, Count);
               if Cursor /= Data'Last + 1 then
                  raise Constraint_Error;
               end if;
               Put (Data);
            end;
         end if;
         First := P;
         Expect (12);
         Skip_Numbers (Outputs);
         Checks.Clear;
         if Take (10) then
            Seven_Zip_Digests.Read (Header, P, Count, Checks);
         end if;
         Expect (0);
         Substreams := Count;
         if Take (8) then
            declare
               Explicit : constant Boolean := Take (13);
               Sizes, Digests : Natural := 0;
            begin
               Substreams := 0;
               for F in 1 .. Count loop
                  N := (if Explicit then Natural (Num) else 1);
                  if N > Header'Length - Substreams then
                     raise Constraint_Error;
                  end if;
                  Substreams := Substreams + N;
                  Sizes := Sizes + Integer'Max (0, N - 1);
                  if N /= 1 or else Checks.Is_Empty or else not Checks (F).Defined then
                     Digests := Digests + N;
                  end if;
               end loop;
               if Take (9) then
                  Skip_Numbers (Sizes);
               elsif Sizes /= 0 then
                  raise Constraint_Error;
               end if;
               if Take (10) then
                  Seven_Zip_Digests.Read (Header, P, Digests, Checks);
               end if;
            end;
            Expect (0);
         end if;
         Expect (0);
         Put (Header (First .. P - 1));
         if Additional then
            Auxiliary_Count := Substreams;
         end if;
      end Streams;

      procedure Build_Auxiliary is
         Size : Natural := 1;
      begin
         --  Give each additional substream a numeric name so the normal
         --  decoder checks all folder, encryption and checksum rules.
         Result.Append (5);
         Number (Auxiliary_Count);
         Result.Append (17);
         for I in 0 .. Auxiliary_Count - 1 loop
            Size := Size + 2 * (Name (I)'Length + 1);
         end loop;
         Number (Size);
         Result.Append (0);
         for I in 0 .. Auxiliary_Count - 1 loop
            for C of Name (I) loop
               Put ([Character'Pos (C), 0]);
            end loop;
            Put ([0, 0]);
         end loop;
         Put ([0, 0]);
         if Length > Offset (Natural'Last) or else Base > Offset'Last - Available then
            raise Constraint_Error;
         end if;
         declare
            Payload : constant Byte_Array :=
              (if Length = 0 then [] else Fetch (Base + Start, Base + Start + Length - 1));
         begin
            if Payload'Length /= Length then
               raise Constraint_Error;
            end if;
            Auxiliary.Data := new Byte_Array'(Seven_Zip_Container.Build_Archive (Image (Result), Payload));
         end;
      end Build_Auxiliary;

      procedure Files is
         Count : constant Natural := Natural (Num);
      begin
         Result.Append (5);
         Number (Count);
         while not Take (0) loop
            declare
               Id : constant Byte := Header (P);
               First, Stop, Size : Natural;
            begin
               P := P + 1;
               Size := Natural (Num);
               First := P;
               Stop := P + Size;
               if Stop > Header'Last + 1 then
                  raise Constraint_Error;
               end if;
               Result.Append (Id);
               if Id in 17 .. 21 | 24 then
                  if Id /= 17 then
                     if Take (0) then
                        P := P + (Count + 7) / 8;
                     else
                        Expect (1);
                     end if;
                  end if;
                  if P >= Stop then
                     raise Constraint_Error;
                  end if;
                  if Take (1) then
                     declare
                        Prefix : constant Natural := P - First - 1;
                        Index : constant Natural := Natural (Num);
                     begin
                        if P /= Stop then
                           raise Constraint_Error;
                        end if;
                        declare
                           Data : constant Byte_Array := Resolve (Index);
                        begin
                           Number (Prefix + 1 + Data'Length);
                           Put (Header (First .. First + Prefix - 1));
                           Result.Append (0);
                           Put (Data);
                        end;
                     end;
                  else
                     Expect (0);
                     Number (Size);
                     Put (Header (First .. Stop - 1));
                  end if;
               else
                  Number (Size);
                  Put (Header (First .. Stop - 1));
               end if;
               P := Stop;
            end;
         end loop;
         Result.Append (0);
      end Files;
   begin
      Status := Invalid_Header;
      if Encoded then
         Expect (16#17#);
         if Header (P) = 4 then
            P := P + 1;
         end if;
      else
         Expect (3);
      end if;
      Result.Append (1);
      Streams (True);
      if Encoded and then (P /= Header'Last + 1 or else Auxiliary_Count = 0) then
         raise Constraint_Error;
      end if;
      Build_Auxiliary;
      Result.Clear;
      if Encoded then
         --  The synthetic archive always has an inline header. This
         --  routes each fragment through the normal folder graph once.
         for I in 0 .. Auxiliary_Count - 1 loop
            Put (Resolve (I));
         end loop;
         Status := Ok;
         return Image (Result);
      end if;
      Result.Append (1);
      Start := 0;
      Length := 0;
      if Take (4) then
         Streams (False);
      end if;
      Expect (5);
      Files;
      Expect (0);
      if P /= Header'Last + 1 then
         raise Constraint_Error;
      end if;
      Result.Append (0);
      Status := Ok;
      return Image (Result);
   exception
      when Failed => return [];
      when Constraint_Error => Status := Invalid_Header; return [];
      when Storage_Error => Status := Insufficient_Memory; return [];
   end Expand;
end Zlib.Seven_Zip_External;
