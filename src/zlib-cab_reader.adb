with Ada.Streams.Stream_IO;
with Zlib.ZIP_End_Records;
with Zlib.Native_Files;
with Ada.Containers.Vectors;
with Zlib.Heap_Bytes;
with Zlib.Heap_Objects;
with Ada.Strings.Unbounded;
with Interfaces; use type Interfaces.Unsigned_32;

package body Zlib.Cab_Reader is

   package US renames Ada.Strings.Unbounded;

   Header_Size            : constant Natural := 36;
   Folder_Size            : constant Natural := 8;
   File_Record_Fixed_Size : constant Natural := 16;
   Data_Block_Header_Size : constant Natural := 8;
   Max_Name_Length        : constant Natural := 4_096;

   Empty_Bytes   : constant Byte_Array (1 .. 0) := [others => 0];
   Default_Entry : constant Archive_Entry := (others => <>);
   No_Entries    : constant Archive_Entry_Array (1 .. 0) := [others => Default_Entry];

   --  Little-endian field reads, relative to Image'First. The caller guarantees
   --  the bytes are in range before reading.
   function U16 (Image : Byte_Array; Off : Natural) return Natural is
     (Natural (Image (Image'First + Off))
      + Natural (Image (Image'First + Off + 1)) * 256);

   function U32 (Image : Byte_Array; Off : Natural) return Interfaces.Unsigned_32 is
     (Interfaces.Unsigned_32 (Image (Image'First + Off))
      + Interfaces.Shift_Left (Interfaces.Unsigned_32 (Image (Image'First + Off + 1)), 8)
      + Interfaces.Shift_Left (Interfaces.Unsigned_32 (Image (Image'First + Off + 2)), 16)
      + Interfaces.Shift_Left (Interfaces.Unsigned_32 (Image (Image'First + Off + 3)), 24));

   use type Interfaces.Unsigned_64;
   subtype U64 is Interfaces.Unsigned_64;
   package IO renames Ada.Streams.Stream_IO;

   type Extent is record
      Volume : Positive;
      Location : U64;
      Blocks, Reserve : Natural;
   end record;
   package Extents is new Ada.Containers.Vectors (Positive, Extent);
   type Folder is record
      First, Last, Blocks, Compression, Bits : Natural := 0;
      Packed, Plain : U64 := 0;
   end record;
   package Folder_Lists is new Ada.Containers.Vectors (Natural, Folder);
   type File_Record is record
      Name : US.Unbounded_String;
      Size, Offset : U64;
      Folder_Index : Natural;
      Is_Directory : Boolean;
   end record;
   package File_Lists is new Ada.Containers.Vectors (Positive, File_Record);

   function Checksum (Image : Byte_Array; Start, Length : Natural) return Interfaces.Unsigned_32 is
      Sum, Tail : Interfaces.Unsigned_32 := 0;
      Pos : Natural := Start;
   begin
      while Start + Length - Pos >= 4 loop
         Sum := Sum xor U32 (Image, Pos);
         Pos := Pos + 4;
      end loop;
      while Pos < Start + Length loop
         Tail := Tail * 256 + Interfaces.Unsigned_32 (Image (Image'First + Pos));
         Pos := Pos + 1;
      end loop;
      return Sum xor Tail;
   end Checksum;

   procedure Expand
     (F : Folder; Needed : U64;
      Next_Block : not null access procedure (Data : out Byte_Array; Packed, Plain : out Natural);
      Emit : not null access procedure (Data : Byte_Array); Status : out Status_Code) is separate;

   procedure Process
     (Paths : Text_Array; Image : Byte_Array; Limits : Archive_Limits; Listing : Boolean;
      Name : String; Consumer : access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Entries : out File_Lists.Vector; Folders : out Folder_Lists.Vector;
      Result : in out Heap_Bytes.Holder; Status : out Status_Code) is separate;

   function Catalogue
     (Paths : Text_Array; Image : Byte_Array; Limits : Archive_Limits;
      Status : out Status_Code) return Archive_Entry_Array
   is
      Files : File_Lists.Vector;
      Folders : Folder_Lists.Vector;
      Payload : Heap_Bytes.Holder;
   begin
      Process (Paths, Image, Limits, True, "", null, Files, Folders, Payload, Status);
      if Status /= Ok then
         return No_Entries;
      end if;
      return Result : Archive_Entry_Array (1 .. Files.Last_Index) do
         for I in Result'Range loop
            declare
               Rec : File_Record renames Files (I);
               F : Folder renames Folders (Rec.Folder_Index);
            begin
               Result (I).Name := Rec.Name;
               Result (I).Is_Directory := Rec.Is_Directory;
               Result (I).Compression := Interfaces.Unsigned_16 (if F.Compression = 1 then 8 else F.Compression);
               Result (I).Uncompressed_Size := Rec.Size;
               Result (I).Compressed_Size := (if F.Compression = 0 then Rec.Size else F.Packed);
            end;
         end loop;
      end return;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return No_Entries;
   end Catalogue;

   function List_Entries
     (Volume_Paths : Text_Array;
      Status : out Status_Code; Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array
   is (Catalogue (Volume_Paths, Empty_Bytes, Limits, Status));

   function List_Entries
     (Archive_Image : Byte_Array; Status : out Status_Code) return Archive_Entry_Array
   is (Catalogue ([], Archive_Image, (others => <>), Status));

   procedure Extract_Entry
     (Volume_Paths : Text_Array; Entry_Name : String;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Limits : Archive_Limits := (others => <>))
   is
      Files : File_Lists.Vector;
      Folders : Folder_Lists.Vector;
      Payload : Heap_Bytes.Holder;
   begin
      Process (Volume_Paths, Empty_Bytes, Limits, False, Entry_Name, Consumer, Files, Folders, Payload, Status);
   end Extract_Entry;

   function Extract
     (Paths : Text_Array; Image : Byte_Array; Name : String; Limits : Archive_Limits;
      Status : out Status_Code) return Byte_Array
   is
      Files : File_Lists.Vector;
      Folders : Folder_Lists.Vector;
      Payload : Heap_Bytes.Holder;
   begin
      Process (Paths, Image, Limits, False, Name, null, Files, Folders, Payload, Status);
      if Status = Ok then
         return Payload.Data.all;
      end if;
      return Empty_Bytes;
   exception
      when Storage_Error =>
         Status := Insufficient_Memory;
         return Empty_Bytes;
   end Extract;

   function Extract_Entry
     (Volume_Paths : Text_Array; Entry_Name : String;
      Status : out Status_Code; Limits : Archive_Limits := (others => <>)) return Byte_Array
   is (Extract (Volume_Paths, Empty_Bytes, Entry_Name, Limits, Status));

   function Extract_Entry
     (Archive_Image : Byte_Array; Entry_Name : String; Status : out Status_Code) return Byte_Array
   is (Extract ([], Archive_Image, Entry_Name, (others => <>), Status));

end Zlib.Cab_Reader;
