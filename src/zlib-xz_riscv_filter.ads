--  Support level: private internal implementation.
private package Zlib.XZ_RISCV_Filter is
   procedure Convert (Data : in out Byte_Array; Origin : Interfaces.Unsigned_32; Encoding : Boolean;
                      Used : out Natural);
end Zlib.XZ_RISCV_Filter;
