with Ada.Synchronous_Task_Control; use Ada.Synchronous_Task_Control;
with Ada.Unchecked_Deallocation;
with Interfaces;
package body Tar_Streams is
   use Ada.Streams;
   use Tarlib.Errors;
   pragma Compile_Time_Error
     (Zlib.Byte_Array'Component_Size /= Stream_Element_Array'Component_Size
      or else Zlib.Byte_Array'Alignment > Stream_Element_Array'Alignment, "incompatible byte buffers");

   function Codec_Status (Item : Source) return Zlib.Status_Code is (Item.Code);
   function Codec_Status (Item : Sink) return Zlib.Status_Code is (Item.Code);

   procedure Free is new Ada.Unchecked_Deallocation (Zlib.Byte_Array, Block_Access);

   procedure Free is new Ada.Unchecked_Deallocation (Channel, Channel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Decoder, Decoder_Access);

   --  A single bounded slot transfers ownership at each suspension. Only
   --  the caller touches the underlying stream. The worker never holds a
   --  pointer to an archive or a caller-owned buffer.
   task body Decoder is
      use type Zlib.Status_Code;
      Status : Zlib.Status_Code;
      Total : Interfaces.Unsigned_64;
      Cancelled : exception;

      procedure Exchange (Action : Event) is
      begin
         Pipe.Action := Action;
         Set_True (Pipe.Ready);
         Suspend_Until_True (Pipe.Resume);
         if Pipe.Stop then
            raise Cancelled;
         end if;
      end Exchange;

      procedure Supply (Bytes : out Zlib.Byte_Array; Count : out Natural) is
      begin
         Pipe.Last := Stream_Element_Offset (Natural'Min (Pipe.Buffer'Length, Bytes'Length));
         Exchange (Need_Input);
         Count := Natural (Pipe.Last);
         for I in 1 .. Count loop
            Bytes (Bytes'First + I - 1) := Zlib.Byte (Pipe.Buffer (Stream_Element_Offset (I)));
         end loop;
      end Supply;

      procedure Deliver (Bytes : Zlib.Byte_Array; Continue : in out Boolean) is
         Next : Natural := Bytes'First;
      begin
         Continue := True;
         while Next <= Bytes'Last loop
            Pipe.Last := Stream_Element_Offset (Natural'Min (Pipe.Buffer'Length, Bytes'Last - Next + 1));
            for I in 1 .. Pipe.Last loop
               Pipe.Buffer (I) := Stream_Element (Bytes (Next));
               Next := Next + 1;
            end loop;
            Exchange (Have_Output);
         end loop;
      end Deliver;
   begin
      if Codec = XZ then
         Zlib.XZ_Decompress_Stream (Supply'Access, Deliver'Access, Natural'Last, Total, Status);
      else
         Zlib.BZip2_Decompress_Stream (Supply'Access, Deliver'Access, Natural'Last, Total, Status);
      end if;
      Pipe.Code := Status;
      Pipe.Action := (if Status = Zlib.Ok then Done else Error);
      Set_True (Pipe.Ready);
   exception
      when Cancelled => null;
      when Storage_Error =>
         Pipe.Code := Zlib.Insufficient_Memory;
         Pipe.Action := Error;
         Set_True (Pipe.Ready);
      when others =>
         Pipe.Code := Zlib.Invalid_Header;
         Pipe.Action := Error;
         Set_True (Pipe.Ready);
   end Decoder;

   overriding procedure Finalize (Item : in out Sink) is
   begin
      Free (Item.Buffer);
      Zlib.Compress_Close (Item.G, Ignore_Error => True);
   end Finalize;

   overriding procedure Finalize (Item : in out Source) is
   begin
      if Item.Worker /= null then
         Item.Pipe.Stop := True;
         Set_True (Item.Pipe.Resume);
         while not Item.Worker'Terminated loop
            delay 0.001;
         end loop;
         Free (Item.Worker);
      end if;
      Free (Item.Pipe);
      Zlib.Close (Item.G, Ignore_Error => True);
   end Finalize;

   procedure Step
     (Filter : in out Zlib.Zstd_Filter; Input : Stream_Element_Array;
      Taken : out Stream_Element_Offset; Output : out Stream_Element_Array;
      Last : out Stream_Element_Offset; Flush : Zlib.Flush_Mode)
   is
      Plain : Zlib.Byte_Array (1 .. Input'Length) with Import, Address => Input'Address;
      Buffer : Zlib.Byte_Array (1 .. Output'Length) with Import, Address => Output'Address;
      Used, Made : Natural;
   begin
      Zlib.Zstd_Translate (Filter, Plain, Used, Buffer, Made, Flush);
      Taken := Input'First - 1 + Stream_Element_Offset (Used);
      Last := Output'First - 1 + Stream_Element_Offset (Made);
   end Step;

   procedure Emit_Block (Item : in out Sink) is
      use type Zlib.Status_Code;
      Status : Zlib.Status_Code;
      Cursor : Natural := 0;
      procedure Read (Bytes : out Zlib.Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (Bytes'Length, Item.Used - Cursor);
         if Count > 0 then
            Bytes (Bytes'First .. Bytes'First + Count - 1) := Item.Buffer (Cursor + 1 .. Cursor + Count);
            Cursor := Cursor + Count;
         end if;
      end Read;
      procedure Write (Bytes : Zlib.Byte_Array) is
         Data : Stream_Element_Array (1 .. Bytes'Length) with Import, Address => Bytes'Address;
         Result : Tarlib.Errors.Status;
      begin
         Item.Target.Write (Data, Result);
         if not Is_Success (Result) then
            raise Zlib.Zlib_Error;
         end if;
      end Write;
   begin
      Zlib.Compress_Stream
        ((if Item.Codec = XZ then Zlib.XZ_Stream else Zlib.BZip2_Stream), Read'Access, Write'Access, Status);
      Item.Code := Status;
      if Status /= Zlib.Ok then
         raise Zlib.Zlib_Error;
      end if;
      Item.Used := 0;
   end Emit_Block;

   procedure Pump (Item : in out Sink; Data : Stream_Element_Array; Ending : Boolean; Result : out Status) is
      Next : Stream_Element_Offset := Data'First;
      Taken, Last : Stream_Element_Offset;
      Buffer : Stream_Element_Array (1 .. 4096);
      Flush : constant Zlib.Flush_Mode := (if Ending then Zlib.Finish else Zlib.No_Flush);
   begin
      if Item.State in Complete | Failed then
         Result := (Code => Invalid_State);
         return;
      elsif Item.Codec in XZ | BZip2 then
         if Item.State = Fresh then
            Item.Buffer := new Zlib.Byte_Array (1 .. 65_536);
            Item.State := Active;
         end if;
         for B of Data loop
            Item.Used := Item.Used + 1;
            Item.Buffer (Item.Used) := Zlib.Byte (B);
            if Item.Used = Item.Buffer'Length then
               Emit_Block (Item);
            end if;
         end loop;
         if Ending then
            if Item.Used > 0 then
               Emit_Block (Item);
            end if;
            Item.State := Complete;
         end if;
         Result := OK;
         return;
      elsif Item.State = Fresh then
         if Item.Codec = Gzip then
            Zlib.Deflate_Init (Item.G, Zlib.GZip);
         else
            Zlib.Zstd_Init (Item.Z, Zlib.Zstd_Encode);
         end if;
         Item.State := Active;
      end if;
      Result := OK;
      while Next <= Data'Last or else Ending loop
         if Item.Codec = Gzip then
            Zlib.Compress (Item.G, Data (Next .. Data'Last), Taken, Buffer, Last, Flush);
         else
            Step (Item.Z, Data (Next .. Data'Last), Taken, Buffer, Last, Flush);
         end if;
         if Last > 0 then
            Item.Target.Write (Buffer (1 .. Last), Result);
            if not Is_Success (Result) then
               Item.State := Failed;
               return;
            end if;
         end if;
         if Ending and then (if Item.Codec = Gzip then Zlib.Compress_Stream_End (Item.G)
                             else Zlib.Zstd_Stream_End (Item.Z))
         then
            Item.State := Complete;
            return;
         end if;
         if Taken < Next and then Last = 0 then
            raise Zlib.Zlib_Error;
         end if;
         Next := Taken + 1;
      end loop;
   exception
      when Storage_Error =>
         Item.Code := Zlib.Insufficient_Memory;
         Item.State := Failed;
         Result := (Code => Output_Failure);
      when Zlib.Zlib_Error | Zlib.Status_Error =>
         Item.State := Failed;
         Result := (Code => Output_Failure);
   end Pump;

   overriding procedure Write
     (Sink : in out Tar_Streams.Sink; Data : Stream_Element_Array; Result : out Status) is
   begin
      Pump (Sink, Data, False, Result);
   end Write;

   procedure Finish (Item : in out Sink; Result : out Status) is
   begin
      Pump (Item, [1 .. 0 => 0], True, Result);
   end Finish;

   overriding procedure Read
     (Source : in out Tar_Streams.Source; Data : out Stream_Element_Array;
      Last : out Stream_Element_Offset; Result : out Status)
   is
      Taken : Stream_Element_Offset;
      Flush : Zlib.Flush_Mode;
   begin
      Last := Data'First - 1;
      Result := OK;
      if Source.State = Failed then
         Result := (Code => Input_Failure);
         return;
      elsif Source.State = Complete or else Data'Length = 0 then
         return;
      elsif Source.Codec in XZ | BZip2 then
         if Source.State = Fresh then
            Source.Pipe := new Channel;
            Source.Worker := new Decoder (Source.Pipe, Source.Codec);
            Source.State := Active;
         end if;
         while Source.Next > Source.Tail loop
            Suspend_Until_True (Source.Pipe.Ready);
            case Source.Pipe.Action is
               when Need_Input =>
                  Source.Origin.Read (Source.Pipe.Buffer (1 .. Source.Pipe.Last), Source.Pipe.Last, Result);
                  if not Is_Success (Result) then
                     Source.State := Failed;
                     return;
                  end if;
               when Have_Output =>
                  Source.Next := 1;
                  Source.Tail := Source.Pipe.Last;
                  Source.Input (1 .. Source.Tail) := Source.Pipe.Buffer (1 .. Source.Tail);
               when Done =>
                  Source.State := Complete;
                  return;
               when Error =>
                  Source.Code := Source.Pipe.Code;
                  Source.State := Failed;
                  Result := (Code => Input_Failure);
                  return;
            end case;
            Set_True (Source.Pipe.Resume);
         end loop;
         for I in Data'Range loop
            Data (I) := Source.Input (Source.Next);
            Source.Next := Source.Next + 1;
            Last := I;
            exit when Source.Next > Source.Tail;
         end loop;
         return;
      elsif Source.State = Fresh then
         if Source.Codec = Gzip then
            Zlib.Inflate_Init (Source.G, Zlib.GZip);
         else
            Zlib.Zstd_Init (Source.Z, Zlib.Zstd_Decode);
         end if;
         Source.State := Active;
      end if;
      while Source.State = Active and then Last < Data'First and then Data'Length > 0 loop
         if Source.Next > Source.Tail and then not Source.EOF then
            Source.Origin.Read (Source.Input, Source.Tail, Result);
            if not Is_Success (Result) then
               Source.State := Failed;
               return;
            end if;
            Source.Next := 1;
            Source.EOF := Source.Tail = 0;
         end if;
         Flush := (if Source.EOF then Zlib.Finish else Zlib.No_Flush);
         if Source.Codec = Gzip then
            Zlib.Translate (Source.G, Source.Input (Source.Next .. Source.Tail), Taken, Data, Last, Flush);
         else
            Step (Source.Z, Source.Input (Source.Next .. Source.Tail), Taken, Data, Last, Flush);
         end if;
         if (if Source.Codec = Gzip then Zlib.Stream_End (Source.G) else Zlib.Zstd_Stream_End (Source.Z)) then
            if Taken < Source.Tail then
               raise Zlib.Zlib_Error;
            end if;
            Source.State := Complete;
         elsif Taken < Source.Next and then Last < Data'First then
            raise Zlib.Zlib_Error;
         end if;
         Source.Next := Taken + 1;
      end loop;
   exception
      when Storage_Error | Tasking_Error =>
         Source.Code := Zlib.Insufficient_Memory;
         Source.State := Failed;
         Last := Data'First - 1;
         Result := (Code => Input_Failure);
      when Zlib.Zlib_Error | Zlib.Status_Error =>
         Source.Code := Zlib.Invalid_Header;
         Source.State := Failed;
         Last := Data'First - 1;
         Result := (Code => Input_Failure);
   end Read;

   procedure Finish (Item : in out Source; Result : out Status) is
      Buffer : Stream_Element_Array (1 .. 4096);
      Last : Stream_Element_Offset;
   begin
      loop
         Item.Read (Buffer, Last, Result);
         exit when Last = 0 or else not Is_Success (Result);
      end loop;
   end Finish;
end Tar_Streams;
