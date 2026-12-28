with Interfaces;

private package Zlib.Zstd_Limits is
   --  Support level: private internal implementation.
   subtype U64 is Interfaces.Unsigned_64;
   use type U64;
   MiB : constant := 1_048_576;

   --  Include transient table builders, vector growth, frame buffers and
   --  worker stacks. Returned arrays may coexist with the vector and copies.
   function Encoder (Options : Zstd_Options) return U64 is
     (24 * MiB + 2 ** Options.Window_Log);

   function Decoder (Window : Positive) return U64 is
     (3 * MiB + 4 * U64 (Window));

   function Output_Limit (Options : Zstd_Options; Window : Positive; Workers : Positive) return U64 is
     (if Options.Max_Memory_Bytes = U64'Last then U64'Last
      elsif Options.Max_Memory_Bytes <= Decoder (Window) * U64 (Workers) then 0
      else (Options.Max_Memory_Bytes - Decoder (Window) * U64 (Workers)) / 12);
end Zlib.Zstd_Limits;
