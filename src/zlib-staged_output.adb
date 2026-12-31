with Zlib.Heap_Bytes;
with Zlib.Join_Strings;
with Ada.IO_Exceptions;

package body Zlib.Staged_Output is

   package CRT renames Interfaces.C_Streams;
   use type CRT.FILEs, CRT.size_t;
   package SIO renames Ada.Streams.Stream_IO;
   package US renames Ada.Strings.Unbounded;
   use type Zlib.Native_Files.File_Kind;

   Chunk_Size : constant := 64 * 1024;

   Max_Name_Length : constant := 200;
   --  A target name longer than this does not take the suffix: names are
   --  limited to 255 bytes (UTF-16 units on Windows) on common file systems.

   Max_Attempts : constant := 1_000;
   --  Names tried before giving up when every one is taken.

   Suffix : constant String := ".zlib-partial-";

   protected Counter is
      procedure Next (Value : out Natural);
   private
      Last : Natural := 0;
   end Counter;

   protected body Counter is
      procedure Next (Value : out Natural) is
      begin
         Last := (if Last = Natural'Last then 1 else Last + 1);
         Value := Last;
      end Next;
   end Counter;

   function Is_Separator (Item : Character) return Boolean is
     (Item = '/' or else (Item = '\' and then Zlib.Native_Files.Colon_Is_Path_Syntax));

   --  The N-th temporary name for Target, in Target's directory.
   function Temp_Name (Target : String; N : Natural) return String is
      Image      : constant String := Natural'Image (N);
      Tail       : constant String := Suffix & Image (Image'First + 1 .. Image'Last);
      Name_First : Natural := Target'First;
   begin
      for I in reverse Target'Range loop
         if Is_Separator (Target (I)) then
            Name_First := I + 1;
            exit;
         end if;
      end loop;

      if Target'Last - Name_First + 1 <= Max_Name_Length then
         return Join_Strings (Target, Tail);
      end if;
      return Join_Strings (Target (Target'First .. Name_First - 1), Tail);
   end Temp_Name;

   procedure Scratch (Output : in out Staged_File) is
   begin
      Discard (Output);
      SIO.Create (Output.File, SIO.Out_File);
   exception
      when Storage_Error => raise;
      when others => raise Output_Failed;
   end Scratch;

   procedure Create (Output : in out Staged_File; Target : String; Confined : Boolean := False) is
   begin
      if Output.Active or else SIO.Is_Open (Output.File) then
         raise Output_Failed with "output already in progress";
      end if;
      if Confined then
         Native_Files.Pin (Output.Parent, Native_Files.Containing_Directory (Target));
         Output.Target := US.To_Unbounded_String
           (Native_Files.Child (Output.Parent, Native_Files.Simple_Name (Target)));
      else
         Output.Target := US.To_Unbounded_String (Target);
      end if;

      for Attempt in 1 .. Max_Attempts loop
         declare
            N    : Natural;
            Temp : US.Unbounded_String renames Output.Temp;
         begin
            Counter.Next (N);
            Temp := US.To_Unbounded_String (Temp_Name (US.To_String (Output.Target), N));
            begin
               Output.Handle := Native_Files.Create_New (Output.Parent, US.To_String (Temp));
               Output.Active := True;
               return;
            exception
               when Ada.IO_Exceptions.Use_Error | Ada.IO_Exceptions.Name_Error =>
                  --  Taken: try the next name. Anything else is a refusal no
                  --  other name would get past.
                  if Zlib.Native_Files.Kind (US.To_String (Temp)) = Zlib.Native_Files.Missing then
                     raise Output_Failed with Join_Strings ("cannot create a file beside ", Target);
                  end if;
            end;
         end;
      end loop;

      raise Output_Failed with Join_Strings ("no free temporary name beside ", Target);
   exception
      when Output_Failed | Storage_Error =>
         raise;
      when others =>
         raise Output_Failed with Join_Strings ("cannot create a file beside ", Target);
   end Create;

   procedure Write (Output : in out Staged_File; Data : Ada.Streams.Stream_Element_Array) is
   begin
      if Data'Length > 0 then
         if Output.Handle = CRT.NULL_Stream then
            SIO.Write (Output.File, Data);
         elsif CRT.fwrite (Data'Address, 1, CRT.size_t (Data'Length), Output.Handle) /= CRT.size_t (Data'Length) then
            raise Output_Failed;
         end if;
      end if;
   exception
      when Storage_Error =>
         Discard (Output);
         raise;
      when others =>
         Discard (Output);
         raise Output_Failed with "cannot write " & US.To_String (Output.Target);
   end Write;

   procedure Write (Output : in out Staged_File; Data : Byte_Array) is
      use Ada.Streams;
      pragma Compile_Time_Error
        (Byte_Array'Component_Size /= Stream_Element_Array'Component_Size
         or else Byte_Array'Alignment < Stream_Element_Array'Alignment,
         "incompatible byte and stream element arrays");
      --  The synchronous write borrows Data only for this call.
      Buffer : constant Stream_Element_Array (1 .. Stream_Element_Offset (Data'Length))
        with Import, Address => Data'Address;
      First : Stream_Element_Offset := 1;
   begin
      while First <= Buffer'Last loop
         declare
            Count : constant Stream_Element_Offset :=
              Stream_Element_Offset'Min (Stream_Element_Offset (Chunk_Size), Buffer'Last - First + 1);
         begin
            Write (Output, Buffer (First .. First + (Count - 1)));
            exit when Buffer'Last - First < Count;
            First := First + Count;
         end;
      end loop;
   end Write;

   procedure With_Input
     (Source : in out Staged_File;
      Process : not null access procedure (File : in out Ada.Streams.Stream_IO.File_Type))
   is
   begin
      SIO.Reset (Source.File, SIO.In_File);
      Process (Source.File);
   end With_Input;

   procedure Read_Slice
     (Source : in out Staged_File; Offset, Size : Interfaces.Unsigned_64;
      Consume : not null access procedure (Data : Byte_Array)) is
      Buffer : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (Chunk_Size);
      use type Interfaces.Unsigned_64;
      Left : Interfaces.Unsigned_64 := Size;
      Last : Ada.Streams.Stream_Element_Offset;
      use type SIO.File_Mode;
      use type SIO.Count;
   begin
      if Source.Handle /= CRT.NULL_Stream then
         if CRT.fseek64 (Source.Handle, CRT.int64 (Offset), CRT.SEEK_SET) /= 0 then
            raise Output_Failed;
         end if;
      else
         if SIO.Mode (Source.File) /= SIO.In_File then
            SIO.Reset (Source.File, SIO.In_File);
         end if;
         SIO.Set_Index (Source.File, SIO.Count (Offset) + 1);
      end if;
      while Left /= 0 loop
         declare
            N : constant Natural := Natural (Interfaces.Unsigned_64'Min (Left, Chunk_Size));
            View : Byte_Array (1 .. N) with Import, Address => Buffer.Data.all'Address;
         begin
            if Source.Handle /= CRT.NULL_Stream then
               Last := Ada.Streams.Stream_Element_Offset (CRT.fread (View'Address, 1, CRT.size_t (N), Source.Handle));
            else
               SIO.Read (Source.File, Buffer.Data (1 .. Ada.Streams.Stream_Element_Offset (N)), Last);
            end if;
            if Natural (Last) /= N then
               raise Output_Failed;
            end if;
            Consume (View);
            Left := Left - Interfaces.Unsigned_64 (N);
         end;
      end loop;
   exception
      when Ada.IO_Exceptions.Device_Error | Ada.IO_Exceptions.End_Error => raise Output_Failed;
   end Read_Slice;

   procedure Replay (Source, Target : in out Staged_File) is
      Buffer : constant Heap_Bytes.Stream_Holder := Heap_Bytes.Stream (Chunk_Size);
      Last : Ada.Streams.Stream_Element_Offset;
   begin
      if Source.Handle = CRT.NULL_Stream or else CRT.fseek (Source.Handle, 0, CRT.SEEK_SET) /= 0 then
         raise Output_Failed;
      end if;
      loop
         Last := Ada.Streams.Stream_Element_Offset
           (CRT.fread (Buffer.Data.all'Address, 1, Chunk_Size, Source.Handle));
         if CRT.ferror (Source.Handle) /= 0 then
            raise Output_Failed;
         end if;
         exit when Natural (Last) = 0;
         Write (Target, Buffer.Data (1 .. Last));
      end loop;
      Discard (Source);
   exception
      when Storage_Error => raise;
      when others => raise Output_Failed with "cannot replay archive member";
   end Replay;

   procedure Close_Handle (Output : in out Staged_File) is
      Handle : constant CRT.FILEs := Output.Handle;
   begin
      Output.Handle := CRT.NULL_Stream;
      if Handle /= CRT.NULL_Stream and then CRT.fclose (Handle) /= 0 then
         raise Ada.IO_Exceptions.Device_Error;
      end if;
   end Close_Handle;

   procedure Commit (Output : in out Staged_File) is
   begin
      if not Output.Active then
         raise Output_Failed with "no output in progress";
      end if;
      Close_Handle (Output);
      Native_Files.Publish_Temp (Output.Parent, US.To_String (Output.Temp), US.To_String (Output.Target));
      Output.Active := False;
   exception
      when Output_Failed =>
         raise;
      when Storage_Error =>
         Discard (Output);
         raise;
      when others =>
         Discard (Output);
         raise Output_Failed with "cannot complete " & US.To_String (Output.Target);
   end Commit;

   procedure Discard (Output : in out Staged_File) is
   begin
      if Output.Handle /= CRT.NULL_Stream or else SIO.Is_Open (Output.File) then
         begin
            if Output.Handle /= CRT.NULL_Stream then
               Close_Handle (Output);
            else
               SIO.Close (Output.File);
            end if;
         exception
            when others =>
               null;
         end;
      end if;

      if Output.Active then
         Output.Active := False;
         declare
            Temp : constant String := US.To_String (Output.Temp);
         begin
            Native_Files.Remove_Temp (Output.Parent, Temp);
         end;
      end if;
   exception
      when others =>
         null;
   end Discard;

   overriding procedure Finalize (Output : in out Staged_File) is
   begin
      Discard (Output);
   end Finalize;

end Zlib.Staged_Output;
