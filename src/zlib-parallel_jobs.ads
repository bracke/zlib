private package Zlib.Parallel_Jobs is
   --  Support level: private internal implementation.
   --  One task per slot. The caller owns all buffers and publishes in order
   --  after the master joins. Work may only update its own slot.
   procedure Run
     (Count : Compression_Workers;
      Work : not null access procedure (Index : Positive; Status : out Status_Code);
      Status : out Status_Code);
end Zlib.Parallel_Jobs;
