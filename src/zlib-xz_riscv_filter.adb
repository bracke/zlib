--  XZ BCJ filter 0x0B. Format reference (0BSD)
--  https://github.com/tukaani-project/xz/blob/master/src/liblzma/simple/riscv.c
package body Zlib.XZ_RISCV_Filter is
   use Interfaces;
   subtype Word is Unsigned_32;

   procedure Convert (Data : in out Byte_Array; Origin : Word; Encoding : Boolean; Used : out Natural) is
      function Read (Pos : Natural; Big : Boolean := False) return Word is
         Value : Word := 0;
      begin
         for J in 0 .. 3 loop
            Value := Shift_Left (Value, 8) or Word (Data (Pos + (if Big then J else 3 - J)));
         end loop;
         return Value;
      end Read;

      procedure Write (Pos : Natural; Value : Word; Big : Boolean := False) is
      begin
         for J in 0 .. 3 loop
            Data (Pos + (if Big then 3 - J else J)) := Byte (Shift_Right (Value, J * 8) and 255);
         end loop;
      end Write;

      I : Natural := Data'First;
   begin
      --  All instructions start at halfword boundaries. Leave the last
      --  incomplete instruction pair untouched, including a standalone JAL.
      while I <= Data'Last - 7 loop
         declare
            Insn : constant Word := Read (I);
            PC : constant Word := Origin + Word (I - Data'First);
            Rd : constant Word := Shift_Right (Insn, 7) and 31;
            Address : Word;
            Step : Positive := 2;
         begin
            if (Insn and 127) = 16#6F# and then Rd in 1 | 5 then
               Step := 4;
               if Encoding then
                  Address := PC + ((Insn and 16#FF000#)
                    or Shift_Left (Shift_Right (Insn, 31), 20)
                    or (Shift_Right (Insn, 9) and 16#800#)
                    or (Shift_Right (Insn, 20) and 16#7FE#));
                  Data (I + 1) := (Data (I + 1) and 15) or Byte (Shift_Right (Address, 13) and 240);
                  Data (I + 2) := Byte (Shift_Right (Address, 9) and 255);
                  Data (I + 3) := Byte (Shift_Right (Address, 1) and 255);
               else
                  Address := (Shift_Left (Word (Data (I + 1) and 240), 13)
                    or Shift_Left (Word (Data (I + 2)), 9) or Shift_Left (Word (Data (I + 3)), 1)) - PC;
                  Write (I, (Insn and 16#FFF#) or (Address and 16#FF000#)
                         or Shift_Left (Address and 16#100000#, 11)
                         or Shift_Left (Address and 16#800#, 9)
                         or Shift_Left (Address and 16#7FE#, 20));
               end if;
            elsif (Insn and 127) = 16#17# then
               if Rd not in 0 | 2 then
                  declare
                     Second : constant Word := Read (I + 4);
                  begin
                     Step := 6;
                     if (Second and 3) = 3 and then (Shift_Right (Second, 15) and 31) = Rd then
                        Step := 8;
                        Address := (Insn and 16#FFFFF000#) + Shift_Right (Second, 20);
                        if Encoding then
                           Address := Address + PC - (Shift_Right (Second, 19) and 16#1000#);
                        end if;
                        Write (I, 16#117# or Shift_Left (Second, 12));
                        Write (I + 4, Address, Big => Encoding);
                     end if;
                  end;
               else
                  --  An input resembling an already converted pair needs
                  --  the inverse mapping too, so arbitrary bytes round-trip.
                  declare
                     Reg : constant Word := Shift_Right (Insn, 27);
                  begin
                     Step := 4;
                     if (Insn and 16#3FFF#) = 16#3117# and then Reg not in 0 | 2 then
                        Step := 8;
                        Address := Read (I + 4, Big => not Encoding);
                        if not Encoding then
                           Address := Address - PC;
                        end if;
                        Write (I + 4, Shift_Right (Insn, 12) or Shift_Left (Address, 20));
                        if not Encoding then
                           Address := Address + 16#800#;
                        end if;
                        Write (I, 16#17# or Shift_Left (Reg, 7) or (Address and 16#FFFFF000#));
                     end if;
                  end;
               end if;
            end if;
            I := I + Step;
         end;
      end loop;
      Used := I - Data'First;
   end Convert;
end Zlib.XZ_RISCV_Filter;
