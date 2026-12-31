with Ada.Streams;
with Interfaces;

private package Zlib.Rar_Crypto is
   --  Support level: private internal implementation.
   subtype Bytes is Ada.Streams.Stream_Element_Array;
   type Scheme is (Clear, RAR4, RAR5);
   type Parameters is record
      Mode : Scheme := Clear;
      Log : Natural := 0;
      Salted, Check, Keyed_CRC : Boolean := False;
      Salt, IV : Bytes (1 .. 16) := [others => 0];
      Verifier : Bytes (1 .. 12) := [others => 0];
   end record;
   type Context is record
      Mode : Scheme := Clear;
      Key, MAC : Bytes (1 .. 32) := [others => 0];
      IV : Bytes (1 .. 16) := [others => 0];
      Keyed_CRC : Boolean := False;
   end record;
   Wrong_Password, Malformed, Not_Supported : exception;
   procedure Initialize (C : out Context; P : Parameters; Password : String);
   procedure Decrypt (C : in out Context; Data : in out Bytes);
   function File_CRC (C : Context; Value : Interfaces.Unsigned_32) return Interfaces.Unsigned_32;
end Zlib.Rar_Crypto;
