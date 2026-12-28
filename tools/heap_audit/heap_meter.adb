with System;
package body Heap_Meter is
   use type Bytes, System.Address;
   subtype Pointer is System.Address;
   function Allocate (Size : Bytes) return Pointer
     with Import, Convention => C, External_Name => "__real___gnat_malloc";
   function Resize (P : Pointer; Size : Bytes) return Pointer
     with Import, Convention => C, External_Name => "__real___gnat_realloc";
   procedure Release (P : Pointer)
     with Import, Convention => C, External_Name => "__real___gnat_free";

   function Hook_Allocate (Size : Bytes) return Pointer
     with Export, Convention => C, External_Name => "__wrap___gnat_malloc";
   function Hook_Resize (P : Pointer; Size : Bytes) return Pointer
     with Export, Convention => C, External_Name => "__wrap___gnat_realloc";
   procedure Hook_Release (P : Pointer)
     with Export, Convention => C, External_Name => "__wrap___gnat_free";

   --  No dynamic storage, including during elaboration or exception handling.
   type Allocation is record
      Address : Pointer;
      Size : Bytes;
   end record;
   Blocks : array (1 .. 16_384) of Allocation;
   Count, Attempt, Target : Natural := 0;
   Current, Maximum : Bytes := 0;
   Active, Hit : Boolean := False;

   procedure Start (Refuse : Natural) is
   begin
      pragma Assert (not Active and then Count = 0);
      Target := Refuse;
      Attempt := 0;
      Hit := False;
      Maximum := 0;
      Active := True;
   end Start;

   procedure Stop is
   begin
      Active := False;
   end Stop;

   function Live return Bytes is (Current);
   function Peak return Bytes is (Maximum);
   function Calls return Natural is (Attempt);
   function Refused return Boolean is (Hit);

   procedure Before is
   begin
      if Active then
         Attempt := Attempt + 1;
         if Attempt = Target then
            Hit := True;
            raise Storage_Error with "injected GNAT allocation failure";
         end if;
         pragma Assert (Count < Blocks'Last);
      end if;
   end Before;

   procedure Remember (P : Pointer; Size : Bytes) is
   begin
      if Active then
         Count := Count + 1;
         Blocks (Count) := (P, Size);
         Current := Current + Size;
         Maximum := Bytes'Max (Maximum, Current);
      end if;
   end Remember;

   procedure Forget (P : Pointer) is
   begin
      for I in reverse 1 .. Count loop
         if Blocks (I).Address = P then
            Current := Current - Blocks (I).Size;
            Blocks (I) := Blocks (Count);
            Count := Count - 1;
            return;
         end if;
      end loop;
   end Forget;

   function Hook_Allocate (Size : Bytes) return Pointer is
      Result : Pointer;
   begin
      Before;
      Result := Allocate (Size);
      Remember (Result, Size);
      return Result;
   end Hook_Allocate;

   function Hook_Resize (P : Pointer; Size : Bytes) return Pointer is
      Result : Pointer;
   begin
      Before;
      Result := Resize (P, Size);
      Forget (P);
      Remember (Result, Size);
      return Result;
   end Hook_Resize;

   procedure Hook_Release (P : Pointer) is
   begin
      Forget (P);
      Release (P);
   end Hook_Release;
end Heap_Meter;
