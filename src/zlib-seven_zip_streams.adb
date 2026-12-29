with Zlib.Seven_Zip_Numbers;
with Zlib.Heap_Objects;

package body Zlib.Seven_Zip_Streams is
   use type U64;

   function End_Section
     (Header : Byte_Array; P : in out Natural; Count : Natural;
      CRCs : out Seven_Zip_Digests.Checks.Vector) return Boolean is
   begin
      CRCs.Clear;
      if P <= Header'Last and then Header (P) = 16#0A# then
         P := P + 1;
         Seven_Zip_Digests.Read (Header, P, Count, CRCs);
      end if;
      return Seven_Zip_Container.Expect_Byte (Header, P, Header'Last, 0);
   exception
      when Constraint_Error => return False;
   end End_Section;

   function Read_Layout
     (Header : Byte_Array; P : in out Natural; Info : out Layout;
      Save : access procedure (Index : Positive; Size : U64) := null;
      CRCs : out Seven_Zip_Digests.Checks.Vector) return Boolean
   is
      function Expect (B : Byte) return Boolean is
        (Seven_Zip_Container.Expect_Byte (Header, P, Header'Last, B));
      function Number (N : out U64) return Boolean is
        (Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, N));
      N : U64;
   begin
      Info := (others => <>);
      if not Expect (4) or else not Expect (6) or else not Number (Info.Offset)
        or else not Number (N) or else N = 0 or else N > U64 (Header'Length) or else not Expect (9)
      then
         return False;
      end if;
      Info.Streams := Natural (N);
      for I in 1 .. Info.Streams loop
         if not Number (N) or else N > U64'Last - Info.Packed_Bytes then
            return False;
         end if;
         Info.Packed_Bytes := Info.Packed_Bytes + N;
         if Save /= null then
            Save (I, N);
         end if;
      end loop;
      if not End_Section (Header, P, Info.Streams, CRCs)
        or else not Expect (7) or else not Expect (11) or else not Number (N)
        or else N = 0 or else N > U64 (Info.Streams) or else not Expect (0)
      then
         return False;
      end if;
      Info.Folders := Natural (N);
      return True;
   end Read_Layout;

   function Read_Coder (Header : Byte_Array; P : in out Natural; Item : out Coder) return Boolean is
      Flags : Byte;
   begin
      if not Seven_Zip_Container.Read_Byte (Header, P, Header'Last, Flags) or else (Flags and 16#C0#) /= 0 then
         return False;
      end if;
      Item.Length := Natural (Flags and 15);
      if Item.Length = 0 or else not Seven_Zip_Container.Has_Bytes (P, Header'Last, Item.Length) then
         return False;
      end if;
      Item.ID (1 .. Item.Length) := Header (P .. P + Item.Length - 1);
      P := P + Item.Length;
      Item.Explicit_Ports := (Flags and 16#10#) /= 0;
      Item.Properties := (Flags and 16#20#) /= 0;
      Item.Inputs := 1;
      Item.Outputs := 1;
      return not Item.Explicit_Ports
        or else (Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, Item.Inputs)
                 and then Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, Item.Outputs));
   end Read_Coder;

   function Parse_Substreams
     (Header : Byte_Array; P : in out Natural; Folders : Positive;
      Size_Of : not null access function (F : Positive) return U64;
      CRC_Of : not null access function (F : Positive) return Seven_Zip_Digests.Digest;
      Save_Size : not null access procedure (Index, Folder : Positive; Size : U64);
      Save_CRC : not null access procedure (Index : Positive; Value : Seven_Zip_Digests.Digest);
      Total : out Natural) return Boolean is
      use Seven_Zip_Digests;
      type Counts is array (1 .. Folders) of Positive;
      package Storage is new Heap_Objects (Counts);
      Owner : Storage.Holder;
      Per : Counts renames Owner.Data.all;
      Values : Checks.Vector;
      Needed, Index, Next : Natural := 0;
      Value, Left : U64;
      function Take (Tag : Byte) return Boolean is
      begin
         if P <= Header'Last and then Header (P) = Tag then
            P := P + 1;
            return True;
         end if;
         return False;
      end Take;
      Present : constant Boolean := Take (8);
      --  Dummy properties can pad the section between ordered fields.
      function Property (Tag : Byte) return Boolean is
         Length : U64;
      begin
         while Take (16#19#) loop
            if not Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, Length)
              or else Length > U64 (Header'Last - P + 1)
            then
               raise Constraint_Error;
            end if;
            P := P + Natural (Length);
         end loop;
         return Take (Tag);
      end Property;
      Has_Counts, Has_Sizes : Boolean;
   begin
      Total := 0;
      Has_Counts := Present and then Property (13);
      for F in Per'Range loop
         Value := 1;
         if Has_Counts and then not Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, Value) then
            return False;
         end if;
         if Value = 0 or else Value > U64 (Header'Length - Total) then
            return False;
         end if;
         Per (F) := Positive (Value);
         Total := Total + Per (F);
         if Per (F) /= 1 or else not CRC_Of (F).Defined then
            Needed := Needed + Per (F);
         end if;
      end loop;

      Has_Sizes := Present and then Property (9);
      for F in Per'Range loop
         Left := Size_Of (F);
         for J in 1 .. Per (F) loop
            if J = Per (F) then
               Value := Left;
            elsif not Has_Sizes or else not Seven_Zip_Numbers.Read_Number (Header, P, Header'Last, Value)
              or else Value > Left
            then
               return False;
            end if;
            Index := Index + 1;
            Save_Size (Index, F, Value);
            Left := Left - Value;
         end loop;
      end loop;
      if Present and then Property (10) then
         Read (Header, P, Needed, Values);
         if Needed = 0 and then Total = 1 then
            Skip_Duplicate (Header, P, CRC_Of (1).Value);
         end if;
      end if;
      if (Present and then not Property (0)) or else not Take (0) then
         return False;
      end if;
      Index := 0;
      for F in Per'Range loop
         for J in 1 .. Per (F) loop
            Index := Index + 1;
            if Per (F) = 1 and then CRC_Of (F).Defined then
               Save_CRC (Index, CRC_Of (F));
            elsif not Values.Is_Empty then
               Next := Next + 1;
               Save_CRC (Index, Values.Element (Next));
            else
               Save_CRC (Index, (False, 0));
            end if;
         end loop;
      end loop;
      return True;
   exception
      when Constraint_Error => return False;
   end Parse_Substreams;

   function Read_Substreams
     (Archive_Image : Byte_Array; Pos : in out Natural; Folder_Count : Positive;
      Unpack_Sizes : Seven_Zip_Container.U64_Array; Unpack_CRCs : Seven_Zip_Container.U32_Array;
      Unpack_CRC_Defined : Seven_Zip_Container.Boolean_Array;
      Substream_Sizes : in out Seven_Zip_Container.U64_Array; Substream_Folders : in out Folder_Indices;
      Substream_CRCs : in out Seven_Zip_Container.U32_Array;
      Substream_CRC_Defined : in out Seven_Zip_Container.Boolean_Array;
      Substream_Count : out Natural; Value : out U64) return Boolean is
      Header_Last : constant Natural := Archive_Image'Last;
      function Size_Of (F : Positive) return U64 is (Unpack_Sizes (F));
      function CRC_Of (F : Positive) return Seven_Zip_Digests.Digest is
        (if Unpack_CRC_Defined (F) then (True, Unpack_CRCs (F)) else (False, 0));
      procedure Save_Size (Index, Folder : Positive; Size : U64) is
      begin
         Substream_Sizes (Index) := Size;
         Substream_Folders (Index) := Folder;
      end Save_Size;
      procedure Save_CRC (Index : Positive; Value : Seven_Zip_Digests.Digest) is
      begin
         Substream_CRC_Defined (Index) := Value.Defined;
         Substream_CRCs (Index) := Value.Value;
      end Save_CRC;
   begin
      return Parse_Substreams
        (Archive_Image, Pos, Folder_Count, Size_Of'Access, CRC_Of'Access,
         Save_Size'Access, Save_CRC'Access, Substream_Count)
        and then Seven_Zip_Container.Expect_Byte (Archive_Image, Pos, Header_Last, 5)
        and then Seven_Zip_Numbers.Read_Number (Archive_Image, Pos, Header_Last, Value)
        and then Value <= U64 (Header_Last - Pos + 1);
   end Read_Substreams;
end Zlib.Seven_Zip_Streams;
