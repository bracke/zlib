with Ada.Command_Line;
with Ada.Text_IO;
with Zlib; use Zlib;

procedure LZMA_Alone_Roundtrip is
   Input : constant Byte_Array := [65, 66, 65, 66, 65, 66, 65];
   Status : Status_Code;
   Image : constant Byte_Array := LZMA_Alone_Compress (Input, Status);
   Stream : Byte_Array (1 .. 128);
   Sent, Used : Natural := 0;
   procedure Read (B : out Byte_Array; Count : out Natural) is
   begin
      Count := Natural'Min (2, Natural'Min (Input'Length - Sent, B'Length));
      B (B'First .. B'First + Count - 1) := Input (Input'First + Sent .. Input'First + Sent + Count - 1);
      Sent := Sent + Count;
   end Read;
   procedure Write (B : Byte_Array) is
   begin
      Stream (Used + 1 .. Used + B'Length) := B;
      Used := Used + B'Length;
   end Write;
   function Verified (Bytes : Byte_Array) return Boolean is
     (Status = Ok and then LZMA_Alone (Bytes, Status, Input'Length) = Input and then Status = Ok);
begin
   if not Verified (Image) then
      Ada.Text_IO.Put_Line ("Array round trip failed " & Status'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;
   LZMA_Alone_Compress_Stream (Read'Access, Write'Access, Status);
   if not Verified (Stream (1 .. Used)) then
      Ada.Text_IO.Put_Line ("Stream round trip failed " & Status'Image);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line ("Verified both writers on" & Input'Length'Image & " bytes");
   end if;
end LZMA_Alone_Roundtrip;
