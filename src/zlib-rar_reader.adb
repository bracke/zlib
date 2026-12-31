with Zlib.Rar_Crypto;
with Zlib.Heap_Bytes;
with Zlib.Heap_Objects;
with Ada.Containers.Vectors;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;

with CryptoLib.Checksums;
with Zlib.Native_Files;

package body Zlib.Rar_Reader is
   use Ada.Strings.Unbounded;
   use type Zlib.Native_Files.File_Size;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;

   package RC renames Rar_Crypto;
   use type RC.Scheme;
   subtype SE is Ada.Streams.Stream_Element_Offset;
   Marker_Size              : constant := 7;
   Base_Header_Size         : constant := 7;
   File_Header_Payload_Size : constant := 25;

   Block_File : constant := 16#74#;
   Block_End  : constant := 16#7B#;

   No_Flags       : constant Interfaces.Unsigned_16 := 0;
   Flag_Add_Size  : constant Interfaces.Unsigned_16 := 16#8000#;
   Flag_Large     : constant Interfaces.Unsigned_16 := 16#0100#;
   Flag_Directory : constant Interfaces.Unsigned_16 := 16#00E0#;
   Flag_Encrypted : constant Interfaces.Unsigned_16 := 16#0004#;

   Method_Store : constant := 16#30#;

   subtype Wide is Long_Long_Integer range 0 .. Long_Long_Integer'Last;
   subtype Size_Type is Interfaces.Unsigned_64;
   type Segment is record
      Volume : Positive;
      Offset, Size : Wide;
      Check : Boolean;
      CRC : Interfaces.Unsigned_32;
   end record;
   package Segments is new Ada.Containers.Vectors (Positive, Segment);
   type Member is record
      Parts : Segments.Vector;
      Before, After : Boolean := False;
      Link : Natural := 0;
      Destination : Unbounded_String;
      Security : RC.Parameters;
      Name         : Unbounded_String;
      Data_Offset : Wide := 0;
      Payload : Wide := 0;
      Packed : Wide := 0;
      Has_CRC      : Boolean := True;
      Is_Directory : Boolean := False;
      Streamable   : Boolean := False;
      Compressed, Solid, Legacy, Extended : Boolean := False;
      Window : Wide := 0;
      CRC          : Interfaces.Unsigned_32 := 0;
      Meta         : Unbounded_String;
      Compression  : Interfaces.Unsigned_16 := 0;
   end record;

   package Member_Vectors is new Ada.Containers.Vectors (Positive, Member);

   function Byte_At
     (Bytes : Ada.Streams.Stream_Element_Array;
      Index : Natural)
      return Natural
   is (Natural (Bytes (Bytes'First + Ada.Streams.Stream_Element_Offset (Index))));

   function U16_LE
     (Bytes : Ada.Streams.Stream_Element_Array;
      Index : Natural)
      return Natural
   is (Byte_At (Bytes, Index) + Byte_At (Bytes, Index + 1) * 256);

   function U32_LE
     (Bytes : Ada.Streams.Stream_Element_Array;
      Index : Natural)
      return Interfaces.Unsigned_64
   is (Interfaces.Unsigned_64 (Byte_At (Bytes, Index))
       + Interfaces.Unsigned_64 (Byte_At (Bytes, Index + 1)) * 16#100#
       + Interfaces.Unsigned_64 (Byte_At (Bytes, Index + 2)) * 16#1_0000#
       + Interfaces.Unsigned_64 (Byte_At (Bytes, Index + 3)) * 16#100_0000#);

   function U64_From_High_Low
     (High : Interfaces.Unsigned_64;
      Low  : Interfaces.Unsigned_64)
      return Interfaces.Unsigned_64
   is (High * 16#1_0000_0000# + Low);

   function Bytes_To_String
     (Bytes : Ada.Streams.Stream_Element_Array;
      First : Ada.Streams.Stream_Element_Offset;
      Count : Natural)
      return String
   is
      Result : String (1 .. Count);
   begin
      for Index in Result'Range loop
         Result (Index) :=
           Character'Val
             (Bytes (First + Ada.Streams.Stream_Element_Offset (Index - 1)));
      end loop;
      return Result;
   end Bytes_To_String;

   function Read_Exact
     (File  : in out Ada.Streams.Stream_IO.File_Type;
      Count : Natural;
      Bytes : out Ada.Streams.Stream_Element_Array)
      return Boolean
   is
      Last : Ada.Streams.Stream_Element_Offset := 0;
   begin
      if Count = 0 then
         return True;
      end if;
      Ada.Streams.Stream_IO.Read (File, Bytes, Last);
      return Last >= Bytes'First
        and then Natural (Last - Bytes'First + 1) = Count;
   end Read_Exact;

   function Hex2 (Value : Natural) return String is
      Hex_Digits : constant String := "0123456789ABCDEF";
   begin
      return Hex_Digits (Hex_Digits'First + (Value / 16) mod 16)
        & Hex_Digits (Hex_Digits'First + Value mod 16);
   end Hex2;

   function U64_Image (Value : Interfaces.Unsigned_64) return String is
      Image : constant String := Interfaces.Unsigned_64'Image (Value);
   begin
      if Image (Image'First) = ' ' then
         return Image (Image'First + 1 .. Image'Last);
      end if;
      return Image;
   end U64_Image;

   function Is_Rar4_Marker
     (Bytes : Ada.Streams.Stream_Element_Array)
      return Boolean
   is (Bytes'Length = Marker_Size
       and then Byte_At (Bytes, 0) = 16#52#
       and then Byte_At (Bytes, 1) = 16#61#
       and then Byte_At (Bytes, 2) = 16#72#
       and then Byte_At (Bytes, 3) = 16#21#
       and then Byte_At (Bytes, 4) = 16#1A#
       and then Byte_At (Bytes, 5) = 16#07#
       and then Byte_At (Bytes, 6) = 16#00#);

   --  RAR 5 uses variable-size fields and a CRC32 over the encoded header
   --  size and body. Keep a single header resident and seek past file data.
   function Rounded (N : Natural) return Natural is ((N + 15) / 16 * 16);

   --  Each encrypted header has an independent IV or salt. Read only the
   --  requested prefix and round the physical extent up to a CBC block.
   procedure Read_Header
     (File : in out Ada.Streams.Stream_IO.File_Type; Start : Wide; Key : RC.Context;
      Skip : Natural; Data : out RC.Bytes)
   is
      package IO renames Ada.Streams.Stream_IO;
      Cipher : RC.Context := Key;
   begin
      if Key.Mode = RC.Clear then
         IO.Set_Index (File, IO.Count (Start + Wide (Skip) + 1));
         if not Read_Exact (File, Data'Length, Data) then
            raise RC.Malformed;
         end if;
      else
         declare
            N : constant Natural := Rounded (Skip + Data'Length);
            Store : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (SE (N));
         begin
            IO.Set_Index (File, IO.Count (Start + 1));
            if not Read_Exact (File, N, Store.Data.all) then
               raise RC.Malformed;
            end if;
            RC.Decrypt (Cipher, Store.Data.all);
            Data := Store.Data (SE (Skip + 1) .. SE (Skip + Data'Length));
         end;
      end if;
   end Read_Header;

   type Catalogue_Budget is record
      Memory, Metadata, Max_Entry : Size_Type;
      Remaining : Natural;
   end record;

   procedure Reserve (Budget : in out Catalogue_Budget; M : Member) is
      N : constant Size_Type := Size_Type (Length (M.Name) + Length (M.Meta));
      Space : constant Size_Type := 1024 + N * 4;
   begin
      if (not M.Before and then (Budget.Remaining = 0 or else N > Budget.Metadata))
        or else Space > Budget.Memory or else Size_Type (M.Payload) > Budget.Max_Entry
      then
         raise Storage_Error;
      end if;
      Budget.Memory := Budget.Memory - Space;
      if not M.Before then
         Budget.Remaining := Budget.Remaining - 1;
         Budget.Metadata := Budget.Metadata - N;
      end if;
   end Reserve;

   procedure Index_Rar5
     (File : in out Ada.Streams.Stream_IO.File_Type; Size : Wide;
      Members : in out Member_Vectors.Vector; Status : out Status_Code; Password : String;
      Volume : Natural; Multiple : Boolean; More : out Boolean; Budget : in out Catalogue_Budget)
   is
      package IO renames Ada.Streams.Stream_IO;
      subtype U64 is Interfaces.Unsigned_64;
      subtype Offset is Ada.Streams.Stream_Element_Offset;
      Bad_Header : exception;
      Start : Wide := 8;
      Main : Boolean := False;
      Header_Key : RC.Context;
      Prefix : Ada.Streams.Stream_Element_Array (1 .. 7);
      Bytes : Natural;
   begin
      More := False;
      Status := Invalid_Header;
      if not Read_Exact (File, 1, Prefix (1 .. 1)) or else Byte_At (Prefix, 0) /= 0 then
         return;
      end if;
      while Size - Start >= 7 loop
         IO.Set_Index (File, IO.Count (Start + 1));
         if Header_Key.Mode /= RC.Clear then
            if Size - Start < 32 or else not Read_Exact (File, 16, Header_Key.IV) then
               return;
            end if;
            Start := Start + 16;
         end if;
         Read_Header (File, Start, Header_Key, 0, Prefix);
         Bytes := 0;
         declare
            Width : Natural := 0;
         begin
            for I in 0 .. 2 loop
               Width := Width + 1;
               Bytes := Bytes + (Byte_At (Prefix, 4 + I) mod 128) * 2 ** (7 * I);
               exit when Byte_At (Prefix, 4 + I) < 128;
            end loop;
            if Byte_At (Prefix, 3 + Width) >= 128 or else Bytes < 2 or else Wide (Bytes + Width) > Size - Start - 4 then
               return;
            end if;
            if Size_Type (Bytes + Width + 32) * 4 > Budget.Memory then
               raise Storage_Error;
            end if;
            declare
               Owner : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (Offset (Bytes + Width));
               Data : Ada.Streams.Stream_Element_Array renames Owner.Data.all;
               Pos : Natural := Width;
               Bound : Natural := Data'Length;
               Payload_Start : constant Wide := Start +
                 Wide (if Header_Key.Mode = RC.Clear then 4 + Bound else Rounded (4 + Bound));
               Kind, Flags, Extra : Natural := 0;
               Packed : Wide := 0;

               function Vint return U64 is
                  Result : U64 := 0;
                  B : Natural;
               begin
                  for I in 0 .. 9 loop
                     if Pos >= Bound then
                        raise Bad_Header;
                     end if;
                     B := Byte_At (Data, Pos);
                     Pos := Pos + 1;
                     if I = 9 and then B > 1 then
                        raise Bad_Header;
                     end if;
                     Result := Result or Interfaces.Shift_Left (U64 (B mod 128), I * 7);
                     exit when B < 128;
                  end loop;
                  return Result;
               end Vint;

               function Number return Natural is
                  N : constant U64 := Vint;
               begin
                  if N > U64 (Natural'Last) then
                     raise Bad_Header;
                  end if;
                  return Natural (N);
               end Number;

               function Encryption (Is_File : Boolean) return RC.Parameters is
                  Version : constant Natural := Number;
                  Options : constant Natural := Number;
                  P : RC.Parameters;
                  procedure Copy (Dest : out RC.Bytes) is
                  begin
                     if Dest'Length > Bound - Pos then
                        raise Bad_Header;
                     end if;
                     Dest := Data (SE (Pos + 1) .. SE (Pos + Dest'Length));
                     Pos := Pos + Dest'Length;
                  end Copy;
               begin
                  if Version /= 0 or else Options > 3 then
                     raise RC.Not_Supported;
                  elsif Pos >= Bound then
                     raise Bad_Header;
                  end if;
                  P.Mode := RC.RAR5;
                  P.Log := Byte_At (Data, Pos);
                  Pos := Pos + 1;
                  P.Check := Options mod 2 = 1;
                  P.Keyed_CRC := Options >= 2;
                  Copy (P.Salt);
                  if Is_File then
                     Copy (P.IV);
                  end if;
                  if P.Check then
                     Copy (P.Verifier);
                  end if;
                  return P;
               end Encryption;

               procedure Add_File is
                  File_Flags : constant Natural := Number;
                  Plain : constant Wide := Wide (Vint);
                  Attributes : constant U64 := Vint;
                  Has_CRC : constant Boolean := File_Flags / 4 mod 2 = 1;
                  CRC : Interfaces.Unsigned_32 := 0;
                  Method, N, Coding, Log, Version : Natural;
                  Dictionary : Wide;
                  Name : Unbounded_String;
                  Directory : constant Boolean := File_Flags mod 2 = 1;
                  Encrypted, Redirect : Boolean := False;
                  Link, Options : Natural := 0;
                  Destination : Unbounded_String;
                  Security : RC.Parameters;
                  Host : U64;
                  pragma Unreferenced (Attributes, Host);
               begin
                  if File_Flags / 2 mod 2 = 1 then
                     Pos := Pos + 4;
                  end if;
                  if Has_CRC then
                     if Pos + 4 > Bound then
                        raise Bad_Header;
                     end if;
                     CRC := Interfaces.Unsigned_32 (U32_LE (Data, Pos));
                     Pos := Pos + 4;
                  end if;
                  Coding := Number;
                  Method := Coding / 128 mod 8;
                  Log := Coding / 1024 mod 32;
                  Version := Coding mod 64;
                  if Version > 1 or else Log > (if Version = 0 then 15 else 23) then
                     raise RC.Not_Supported;
                  end if;
                  Dictionary := 131_072 * 2 ** Log;
                  if Version = 1 then
                     Dictionary := Dictionary + Dictionary / 32 * Wide (Coding / 32_768 mod 32);
                  end if;
                  Host := Vint;
                  N := Number;
                  if N = 0 or else N > Bound - Pos then
                     raise Bad_Header;
                  end if;
                  for I in Pos .. Pos + N - 1 loop
                     if Byte_At (Data, I) = 0 then
                        raise Bad_Header;
                     end if;
                     Append (Name, Character'Val (Byte_At (Data, I)));
                  end loop;
                  Pos := Bound;
                  Bound := Data'Length;
                  while Pos < Bound loop
                     N := Number;
                     if N = 0 or else N > Bound - Pos then
                        raise Bad_Header;
                     end if;
                     Bound := Pos + N;
                     case Number is
                        when 1 =>
                           if Encrypted then
                              raise Bad_Header;
                           end if;
                           Security := Encryption (True);
                           Encrypted := True;
                        when 5 =>
                           if Redirect or else Packed /= 0 or else Flags / 8 mod 4 /= 0 then
                              raise Bad_Header;
                           end if;
                           Redirect := True;
                           Link := Number;
                           Options := Number;
                           N := Number;
                           if Link not in 1 .. 5 or else Options > 1 or else N = 0 or else N /= Bound - Pos then
                              raise Bad_Header;
                           end if;
                           for I in Pos .. Bound - 1 loop
                              if Byte_At (Data, I) = 0 then
                                 raise Bad_Header;
                              end if;
                              Append (Destination, Character'Val (Byte_At (Data, I)));
                           end loop;
                        when others => null;
                     end case;
                     Pos := Bound;
                     Bound := Data'Length;
                  end loop;
                  Members.Append
                    (Member'(Name => Name, Security => Security, Data_Offset => Payload_Start,
                             Packed => Packed, Payload => Plain, Parts => <>,
                             Before => Flags / 8 mod 2 = 1, After => Flags / 16 mod 2 = 1,
                             Link => Link, Destination => Destination,
                             Is_Directory => Directory, Has_CRC => Has_CRC, CRC => CRC,
                             Compressed => Method in 1 .. 5
                               and then not Directory and then not Redirect
                               and then File_Flags / 8 mod 2 = 0,
                             Legacy => False, Solid => Coding / 64 mod 2 = 1,
                             Window => Dictionary, Extended => Version = 1 and then Coding / 1_048_576 mod 2 = 0,
                             Streamable => Method = 0 and then not Directory
                               and then not Redirect
                               and then File_Flags / 8 mod 2 = 0,
                             Meta => To_Unbounded_String
                               ("rar.version=5;rar.method=0x" & Hex2 (Method)
                                & ";rar.header_offset=" & U64_Image (U64 (Start))
                                & (if Encrypted then ";rar.encrypted=1" else "")
                                & (if Redirect then ";rar.redirect=" & Hex2 (Link)
                                   & ";rar.directory_target=" & Hex2 (Options)
                                   & ";rar.target=" & To_String (Destination) else "")),
                             Compression => Interfaces.Unsigned_16 (Method)));
                  Reserve (Budget, Members.Last_Element);
               end Add_File;
            begin
               Read_Header (File, Start, Header_Key, 4, Data);
               if U64 (CryptoLib.Checksums.CRC32 (Data)) /= U32_LE (Prefix, 0) then
                  Status := Invalid_Checksum;
                  return;
               end if;
               Kind := Number;
               Flags := Number;
               if Flags mod 2 = 1 then
                  Extra := Number;
               end if;
               if Flags / 2 mod 2 = 1 then
                  Packed := Wide (Vint);
               end if;
               if Extra > Bound - Pos or else Packed > Size - Payload_Start then
                  return;
               end if;
               Bound := Bound - Extra;
               if Kind = 4 then
                  if Main or else Header_Key.Mode /= RC.Clear then
                     raise Bad_Header;
                  end if;
                  RC.Initialize (Header_Key, Encryption (False), Password);
               elsif Kind = 1 and then not Main then
                  declare
                     Options : constant Natural := Number;
                     Index : constant Natural := (if Options / 2 mod 2 = 1 then Number else 0);
                  begin
                     if Index /= Volume or else (Multiple and then Options mod 2 = 0) then
                        raise Bad_Header;
                     end if;
                  end;
                  Main := True;
               elsif not Main or else Kind = 1 then
                  return;
               elsif Kind = 2 then
                  Add_File;
               elsif Kind = 5 then
                  More := Number mod 2 = 1;
                  Status := Ok;
                  return;
               elsif Kind /= 3 and then Flags / 4 mod 2 = 0 then
                  Status := Unsupported_Method;
                  return;
               end if;
               Start := Payload_Start + Packed;
            end;
         end;
      end loop;
   exception
      when Bad_Header => Status := Invalid_Header;
   end Index_Rar5;

   --  Walk the RAR4 block chain, collecting one Member per file header. The
   --  chain must end with an End_Of_Archive block.
   procedure Index_Volume
     (Archive_Path : String;
      Members      : out Member_Vectors.Vector; Password : String;
      Volume : Natural; Multiple : Boolean; Modern, More : out Boolean;
      Status       : out Status_Code; Budget : in out Catalogue_Budget)
   is
      File    : Ada.Streams.Stream_IO.File_Type;
      Size    : constant Zlib.Native_Files.File_Size :=
        Zlib.Native_Files.Size (Archive_Path);
      Offset  : Wide := Marker_Size;
      Saw_End, Hidden : Boolean := False;

      procedure Fail (Code : Status_Code) is
      begin
         if Ada.Streams.Stream_IO.Is_Open (File) then
            Ada.Streams.Stream_IO.Close (File);
         end if;
         Members := Member_Vectors.Empty_Vector;
         Status := Code;
      end Fail;
   begin
      Modern := False;
      More := False;
      Members := Member_Vectors.Empty_Vector;
      Status := Ok;

      if Size < Zlib.Native_Files.File_Size (Marker_Size + Base_Header_Size)
      then
         Status := Invalid_Header;
         return;
      end if;

      Zlib.Native_Files.Open
        (File, Ada.Streams.Stream_IO.In_File, Archive_Path, Form => "shared=no");

      declare
         Marker : Ada.Streams.Stream_Element_Array (1 .. Marker_Size);
      begin
         if not Read_Exact (File, Marker_Size, Marker) then
            Fail (Input_File_Error);
            return;
         elsif not Is_Rar4_Marker (Marker) then
            if Byte_At (Marker, 6) = 1 then
               Marker (Marker'Last) := 0;
               if Is_Rar4_Marker (Marker) then
                  Modern := True;
                  Index_Rar5 (File, Wide (Size), Members, Status, Password, Volume, Multiple, More, Budget);
                  Ada.Streams.Stream_IO.Close (File);
                  return;
               end if;
            end if;
            Fail (Unsupported_Method);
            return;
         end if;
      end;

      while Offset < Wide (Size) loop
         declare
            Header       : Ada.Streams.Stream_Element_Array
              (1 .. Base_Header_Size);
            Header_Type  : Natural;
            Flags        : Interfaces.Unsigned_16;
            Header_Size  : Natural;
            Add_Size     : Interfaces.Unsigned_64 := 0;
            Header_Start : constant Wide := Offset;
            Key : RC.Context;
            Physical : Natural;
         begin
            if Wide (Size) - Offset < Base_Header_Size then
               Fail (Invalid_Header);
               return;
            end if;

            Ada.Streams.Stream_IO.Set_Index
              (File, Ada.Streams.Stream_IO.Count (Offset + 1));
            if Hidden then
               declare
                  P : RC.Parameters := (Mode => RC.RAR4, Salted => True, others => <>);
               begin
                  if not Read_Exact (File, 8, P.Salt (1 .. 8)) then
                     raise RC.Malformed;
                  end if;
                  RC.Initialize (Key, P, Password);
                  Offset := Offset + 8;
               end;
            end if;
            Read_Header (File, Offset, Key, 0, Header);

            Header_Type := Byte_At (Header, 2);
            Flags       := Interfaces.Unsigned_16 (U16_LE (Header, 3));
            Header_Size := U16_LE (Header, 5);
            Physical := (if Hidden then Rounded (Header_Size) else Header_Size);
            if Hidden then
               if 4 * Size_Type (Header_Size + 32) > Budget.Memory then
                  raise Storage_Error;
               end if;
               if Header_Size < Base_Header_Size or else Wide (Physical) > Wide (Size) - Offset then
                  raise RC.Wrong_Password;
               end if;
               declare
                  Body_Data : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (SE (Header_Size - 2));
               begin
                  Read_Header (File, Offset, Key, 2, Body_Data.Data.all);
                  if Natural (CryptoLib.Checksums.CRC32 (Body_Data.Data.all) and 65_535) /= U16_LE (Header, 0) then
                     raise RC.Wrong_Password;
                  end if;
               end;
            elsif Header_Size < Base_Header_Size or else Wide (Header_Size) > Wide (Size) - Offset then
               Fail (Invalid_Header);
               return;
            end if;

            if Header_Type /= Block_File and then (Flags and Flag_Add_Size) /= No_Flags then
               declare
                  Add : Ada.Streams.Stream_Element_Array (1 .. 4);
               begin
                  Read_Header (File, Offset, Key, Base_Header_Size, Add);
                  Add_Size := U32_LE (Add, 0);
               end;
            end if;

            if Header_Type = Block_End then
               if (Flags and 8) /= 0 then
                  declare
                     Skip : constant Natural := Base_Header_Size + (if (Flags and 2) /= 0 then 4 else 0);
                     Number : RC.Bytes (1 .. 2);
                  begin
                     if Header_Size < Skip + 2 then
                        raise RC.Malformed;
                     end if;
                     Read_Header (File, Offset, Key, Skip, Number);
                     if U16_LE (Number, 0) /= Volume then
                        raise RC.Malformed;
                     end if;
                  end;
               end if;
               More := (Flags and 1) /= 0;
               Saw_End := True;
               exit;
            elsif Header_Type = Block_File then
               declare
                  Body_Size    : constant Natural :=
                    Header_Size - Base_Header_Size;
                  Pack_Low     : Interfaces.Unsigned_64;
                  Unpack_Low   : Interfaces.Unsigned_64;
                  Pack_Size    : Interfaces.Unsigned_64;
                  Unpack_Size  : Interfaces.Unsigned_64;
                  File_CRC     : Interfaces.Unsigned_64;
                  Method       : Natural;
                  Name_Size    : Natural;
                  Extra_Offset : Natural := File_Header_Payload_Size;
                  Data_Offset  : constant Wide := Offset + Wide (Physical);
               begin
                  if 4 * Size_Type (Header_Size + 32) > Budget.Memory then
                     raise Storage_Error;
                  end if;
                  if Body_Size < File_Header_Payload_Size then
                     Fail (Invalid_Header);
                     return;
                  end if;

                  declare
                     Header_Body_Store : constant Heap_Bytes.Stream_Holder :=
                       Heap_Bytes.Stream (Ada.Streams.Stream_Element_Offset (Body_Size));
                     Header_Body : Ada.Streams.Stream_Element_Array renames Header_Body_Store.Data.all;
                  begin
                     Read_Header (File, Offset, Key, Base_Header_Size, Header_Body);

                     Pack_Low   := U32_LE (Header_Body, 0);
                     Unpack_Low := U32_LE (Header_Body, 4);
                     File_CRC   := U32_LE (Header_Body, 9);
                     Method     := Byte_At (Header_Body, 18);
                     Name_Size  := U16_LE (Header_Body, 19);

                     if (Flags and Flag_Large) /= No_Flags then
                        if Body_Size < File_Header_Payload_Size + 8 then
                           Fail (Invalid_Header);
                           return;
                        end if;
                        Pack_Size :=
                          U64_From_High_Low
                            (U32_LE (Header_Body, 25), Pack_Low);
                        Unpack_Size :=
                          U64_From_High_Low
                            (U32_LE (Header_Body, 29), Unpack_Low);
                        Extra_Offset := Extra_Offset + 8;
                     else
                        Pack_Size   := Pack_Low;
                        Unpack_Size := Unpack_Low;
                     end if;

                     if Name_Size = 0
                       or else Name_Size > Body_Size - Extra_Offset
                       or else Pack_Size > Interfaces.Unsigned_64 (Wide'Last)
                       or else
                         Unpack_Size > Interfaces.Unsigned_64 (Wide'Last)
                       or else
                         Wide (Pack_Size) > Wide (Size) - Data_Offset
                     then
                        Fail (Invalid_Header);
                        return;
                     end if;

                     declare
                        Name      : String :=
                          Bytes_To_String
                            (Header_Body,
                             Header_Body'First
                               + Ada.Streams.Stream_Element_Offset
                                   (Extra_Offset),
                             Name_Size);
                        Stored    : constant Boolean := Method = Method_Store;
                        Is_Dir    : constant Boolean :=
                          (Flags and Flag_Directory) = Flag_Directory;
                        Security : RC.Parameters;
                        Encrypted : constant Boolean :=
                          (Flags and Flag_Encrypted) /= No_Flags;
                        Meta      : constant String :=
                          "rar.version=4;rar.method=0x" & Hex2 (Method)
                          & ";rar.header_offset="
                          & U64_Image (Interfaces.Unsigned_64 (Header_Start))
                          & (if Encrypted then ";rar.encrypted=1" else "");
                     begin
                        for Ch of Name loop
                           if Ch = '\' then
                              Ch := '/';
                           end if;
                        end loop;
                        if Encrypted then
                           Security.Mode := RC.RAR4;
                           Security.Salted := (Flags and 16#0400#) /= 0;
                           if Security.Salted then
                              if Extra_Offset + Name_Size + 8 > Body_Size then
                                 raise RC.Malformed;
                              end if;
                              Security.Salt (1 .. 8) :=
                                Header_Body (SE (Extra_Offset + Name_Size + 1) .. SE (Extra_Offset + Name_Size + 8));
                           end if;
                        end if;
                        Members.Append
                          (Member'(Security => Security, Name => To_Unbounded_String (Name),
                                   Data_Offset  => Data_Offset,
                                   Payload      => Wide (Unpack_Size),
                                   Packed       => Wide (Pack_Size),
                                   Has_CRC => True, Legacy => True, Extended => False, Parts => <>,
                                   Link => 0, Destination => <>,
                                   Before => (Flags and 1) /= 0, After => (Flags and 2) /= 0,
                                   Compressed => Method in 16#31# .. 16#35#
                                     and then Byte_At (Header_Body, 17) in 29 .. 36
                                     and then not Is_Dir,
                                   Solid => (Flags and 16#10#) /= 0,
                                   Window => 65_536 * 2 ** (Natural (Flags) / 32 mod 8),
                                   Is_Directory => Is_Dir,
                                   Streamable   =>
                                     not Is_Dir and then Stored,
                                   CRC          =>
                                     Interfaces.Unsigned_32 (File_CRC),
                                   Meta         => To_Unbounded_String (Meta),
                                   Compression  =>
                                     (if Stored then 0
                                      else Interfaces.Unsigned_16 (Method))));
                        Reserve (Budget, Members.Last_Element);
                     end;
                  end;

                  Offset := Data_Offset + Wide (Pack_Size);
               end;
            else
               if Add_Size > Interfaces.Unsigned_64 (Wide'Last)
                 or else
                   Wide (Add_Size) > Wide (Size) - (Offset + Wide (Physical))
               then
                  Fail (Invalid_Header);
                  return;
               end if;
               if Header_Type = 16#73# and then Multiple
                 and then ((Flags and 1) = 0 or else (Volume > 0 and then (Flags and 256) /= 0))
               then
                  raise RC.Malformed;
               end if;
               if Header_Type = 16#73# and then (Flags and 16#0080#) /= 0 then
                  Hidden := True;
               end if;
               Offset := Offset + Wide (Physical) + Wide (Add_Size);
            end if;
         end;
      end loop;

      Ada.Streams.Stream_IO.Close (File);
      if not Saw_End then
         Members := Member_Vectors.Empty_Vector;
         Status := Invalid_Header;   --  no End_Of_Archive block
      else
         Status := Ok;
      end if;
   exception
      when RC.Wrong_Password => Fail (if Password = "" then Password_Required else Invalid_Password);
      when RC.Malformed | Constraint_Error => Fail (Invalid_Header);
      when RC.Not_Supported => Fail (Unsupported_Method);
      when Storage_Error =>
         Fail (Insufficient_Memory);
      when others =>
         Fail (Input_File_Error);
   end Index_Volume;

   procedure Index_Members
     (Paths : Text_Array; Members : out Member_Vectors.Vector; Password : String; Status : out Status_Code;
      Limits : Archive_Limits; Room : out Size_Type)
   is
      Input : Size_Type := Limits.Max_Input_Bytes;
      Budget : Catalogue_Budget :=
        (Limits.Max_Memory_Bytes, Limits.Max_Metadata_Bytes, Limits.Max_Entry_Bytes, Limits.Max_Entries);
      Batch : Member_Vectors.Vector;
      Modern, Previous, More, Split : Boolean := False;
   begin
      Members.Clear;
      Room := Limits.Max_Memory_Bytes;
      Status := Invalid_Header;
      for V in Paths'Range loop
         declare
            N : constant Size_Type := Size_Type (Native_Files.Size (To_String (Paths (V))));
         begin
            if N > Input then
               Status := Insufficient_Memory;
               return;
            end if;
            Input := Input - N;
         end;
         Index_Volume (To_String (Paths (V)), Batch, Password, V - Paths'First, Paths'Length > 1,
                       Modern, More, Status, Budget);
         if Status /= Ok then
            return;
         end if;
         Status := Invalid_Header;
         if (V /= Paths'First and then Previous /= Modern) or else (Split and then Batch.Is_Empty) then
            return;
         elsif More /= (V /= Paths'Last) then
            Status := (if More then Unexpected_End_Of_Input else Invalid_Header);
            return;
         end if;
         Room := Budget.Memory;
         Previous := Modern;
         for I in 1 .. Batch.Last_Index loop
            declare
               M : Member renames Batch (I);
               Part : constant Segment := (V, M.Data_Offset, M.Packed, M.After and then M.Has_CRC, M.CRC);
            begin
               if M.Before /= Split or else (M.Before and then I /= 1)
                 or else (M.After and then (I /= Batch.Last_Index or else not More))
               then
                  return;
               end if;
               if Split then
                  declare
                     A : Member renames Members (Members.Last_Index);
                  begin
                     if A.Name /= M.Name or else A.Compression /= M.Compression or else A.Payload /= M.Payload
                       or else A.Security.Mode /= M.Security.Mode or else A.Is_Directory or else M.Is_Directory
                       or else A.Compressed /= M.Compressed or else A.Streamable /= M.Streamable
                     then
                        return;
                     end if;
                     A.Packed := A.Packed + M.Packed;
                     A.CRC := M.CRC;
                     A.Has_CRC := M.Has_CRC;
                     A.After := M.After;
                  end;
               else
                  Members.Append (M);
               end if;
               Members (Members.Last_Index).Parts.Append (Part);
               Split := M.After;
            end;
         end loop;
      end loop;
      if Paths'Length > 0 then
         for M of Members loop
            if M.Streamable then
               M.Streamable := M.Packed - M.Payload in 0 .. (if M.Security.Mode = RC.Clear then 0 else 15);
            end if;
         end loop;
         Status := Ok;
      end if;
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when Constraint_Error => Status := Invalid_Header;
      when others => Status := Input_File_Error;
   end Index_Members;

   function List_Entries
     (Volume_Paths : Text_Array;
      Status       : out Status_Code; Password : String := "";
      Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array
   is
      Members : Member_Vectors.Vector;
      Room : Size_Type;
   begin
      Index_Members (Volume_Paths, Members, Password, Status, Limits, Room);
      if Status /= Ok then
         return Empty : Archive_Entry_Array (1 .. 0);
      end if;

      declare
         subtype Entries is Archive_Entry_Array (1 .. Natural (Members.Length));
         package Entry_Storage is new Heap_Objects (Entries);
         Store : Entry_Storage.Holder;
         Result : Entries renames Store.Data.all;
         Index  : Positive := 1;
      begin
         for M of Members loop
            Result (Index).Name := M.Name;
            Result (Index).Is_Directory := M.Is_Directory;
            Result (Index).Compression := M.Compression;
            Result (Index).Uncompressed_Size :=
              Interfaces.Unsigned_64 (M.Payload);
            Result (Index).Compressed_Size :=
              Interfaces.Unsigned_64 (M.Packed);
            Result (Index).CRC_32 := M.CRC;
            Result (Index).Metadata := M.Meta;
            Index := Index + 1;
         end loop;
         return Result;
      end;
   end List_Entries;

   procedure Decode
     (Paths : Text_Array; Members : Member_Vectors.Vector; Target : Positive;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Password : String; Budget : Size_Type; Allow_Unverified : Boolean) is separate;

   procedure Extract_Entry
     (Volume_Paths : Text_Array;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code; Password : String := "";
      Max_Temporary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Limits : Archive_Limits := (others => <>);
      Allow_Unverified : Boolean := False)
   is
      Members     : Member_Vectors.Vector;
      Target : Natural := 0;
      Room : Size_Type;
   begin
      Index_Members (Volume_Paths, Members, Password, Status, Limits, Room);
      if Status /= Ok then
         return;
      end if;
      Status := Invalid_Header;
      for I in 1 .. Members.Last_Index loop
         if Members (I).Name = Entry_Name then
            Target := I;
            exit;
         end if;
      end loop;
      while Target /= 0 loop
         declare
            M : Member renames Members (Target);
         begin
            if (if M.Link in 1 .. 3 then Size_Type (Length (M.Destination)) else Size_Type (M.Payload))
              > Size_Type'Min (Limits.Max_Entry_Bytes, Limits.Max_Output_Bytes)
            then
               Status := Insufficient_Memory;
               return;
            end if;
            case M.Link is
               when 0 =>
                  if M.Security.Mode /= RC.Clear and then Size_Type (M.Payload) >
                    Size_Type'Min (Max_Temporary_Bytes, Limits.Max_Temporary_Bytes)
                  then
                     Status := Insufficient_Memory;
                     return;
                  end if;
                  Decode (Volume_Paths, Members, Target, Consumer, Status, Password, Room, Allow_Unverified);
                  return;
               when 1 .. 3 =>
                  --  A symbolic link is data. Never traverse a host path.
                  declare
                     Bytes : constant Heap_Bytes.Holder := Heap_Bytes.Create (1, Length (M.Destination));
                     Continue : Boolean := True;
                  begin
                     for I in Bytes.Data'Range loop
                        Bytes.Data (I) := Character'Pos (Element (M.Destination, I));
                     end loop;
                     Consumer (Bytes.Data.all, Continue);
                     Status := Ok;
                     return;
                  end;
               when others =>
                  --  Hard links and file copies refer to an earlier archive member.
                  --  Strictly decreasing indices rule out cycles.
                  declare
                     Prior : Natural := 0;
                  begin
                     for I in reverse 1 .. Target - 1 loop
                        if Members (I).Name = M.Destination then
                           Prior := I;
                           exit;
                        end if;
                     end loop;
                     Target := Prior;
                  end;
            end case;
         end;
      end loop;
   exception
      when Storage_Error => Status := Insufficient_Memory;
      when others => Status := Input_File_Error;
   end Extract_Entry;

end Zlib.Rar_Reader;
