with Ada.Synchronous_Task_Control;
with Ada.Finalization;
with Ada.Streams;
with Tarlib.Errors;
with Tarlib.Inputs;
with Tarlib.Outputs;
with Zlib;

package Tar_Streams is
   type Format is (Gzip, Zstandard, XZ, BZip2);
   type Sink (Target : not null access Tarlib.Outputs.Output_Sink'Class; Codec : Format) is
     new Ada.Finalization.Limited_Controlled and Tarlib.Outputs.Output_Sink with private;
   type Source (Origin : not null access Tarlib.Inputs.Input_Source'Class; Codec : Format) is
     new Ada.Finalization.Limited_Controlled and Tarlib.Inputs.Input_Source with private;

   overriding procedure Write
     (Sink : in out Tar_Streams.Sink; Data : Ada.Streams.Stream_Element_Array; Result : out Tarlib.Errors.Status);
   overriding procedure Read
     (Source : in out Tar_Streams.Source; Data : out Ada.Streams.Stream_Element_Array;
      Last : out Ada.Streams.Stream_Element_Offset; Result : out Tarlib.Errors.Status);

   --  Call after Tarlib.Writers.Finish or after the last TAR entry respectively.
   --  Neither operation closes the caller's underlying stream.
   procedure Finish (Item : in out Sink; Result : out Tarlib.Errors.Status);
   procedure Finish (Item : in out Source; Result : out Tarlib.Errors.Status);

   function Codec_Status (Item : Source) return Zlib.Status_Code;
   function Codec_Status (Item : Sink) return Zlib.Status_Code;
   --  Preserve explicit codec failures. Input and output errors from Tarlib
   --  are reported separately through Result.

private
   type Block_Access is access Zlib.Byte_Array;
   type Event is (Need_Input, Have_Output, Done, Error);
   type Channel is limited record
      Resume, Ready : Ada.Synchronous_Task_Control.Suspension_Object;
      Buffer : Ada.Streams.Stream_Element_Array (1 .. 4_096);
      Last : Ada.Streams.Stream_Element_Offset := 0;
      Action : Event := Need_Input;
      Stop : Boolean := False with Atomic;
      Code : Zlib.Status_Code := Zlib.Ok;
   end record;
   type Channel_Access is access Channel;
   task type Decoder (Pipe : Channel_Access; Codec : Format);
   type Decoder_Access is access Decoder;
   type Phase is (Fresh, Active, Complete, Failed);
   type Sink (Target : not null access Tarlib.Outputs.Output_Sink'Class; Codec : Format) is
     new Ada.Finalization.Limited_Controlled and Tarlib.Outputs.Output_Sink with record
      State : Phase := Fresh;
      Code : Zlib.Status_Code := Zlib.Ok;
      Buffer : Block_Access;
      Used : Natural := 0;
      G : Zlib.Compression_Filter_Type;
      Z : Zlib.Zstd_Filter;
   end record;
   overriding procedure Finalize (Item : in out Sink);

   type Source (Origin : not null access Tarlib.Inputs.Input_Source'Class; Codec : Format) is
     new Ada.Finalization.Limited_Controlled and Tarlib.Inputs.Input_Source with record
      State : Phase := Fresh;
      Code : Zlib.Status_Code := Zlib.Ok;
      G : Zlib.Filter_Type;
      Z : Zlib.Zstd_Filter;
      Input : Ada.Streams.Stream_Element_Array (1 .. 4096);
      Next : Ada.Streams.Stream_Element_Offset := 1;
      Tail : Ada.Streams.Stream_Element_Offset := 0;
      EOF : Boolean := False;
      Pipe : Channel_Access;
      Worker : Decoder_Access;
   end record;
   overriding procedure Finalize (Item : in out Source);
end Tar_Streams;
