with System.Atomic_Operations.Test_And_Set; use System.Atomic_Operations.Test_And_Set;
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
   Blocks : array (1 .. Capacity) of Allocation;
   Count, Pending, Attempt, Target : Natural := 0;
   Current, Maximum : Bytes := 0;
   Active, Hit, Full : Boolean := False;

   --  Linux audit only. Identify the owner without invoking Ada tasking
   --  from inside an allocator hook.
   function Thread return Interfaces.C.unsigned_long
     with Import, Convention => C, External_Name => "pthread_self";
   use type Interfaces.C.unsigned_long;
   Owner : Interfaces.C.unsigned_long;
   Fail_Worker : Boolean := False;

   procedure Start (Refuse : Natural; Worker : Boolean := False) is
   begin
      pragma Assert (not Active and then Count = 0 and then Pending = 0);
      Owner := Thread;
      Fail_Worker := Worker;
      Target := Refuse;
      Attempt := 0;
      Hit := False;
      Full := False;
      Maximum := 0;
      Active := True;
   end Start;

   procedure Stop is
   begin
      Active := False;
   end Stop;

   function Overflowed return Boolean is (Full);
   function Live return Bytes is (Current);
   function Peak return Bytes is (Maximum);
   function Calls return Natural is (Attempt);
   function Refused return Boolean is (Hit);

   --  The hooks run even before the tasking runtime is initialized.
   --  Reserve a table slot across each allocation. Realloc must also
   --  serialize removal of the old address with publication of the new one.
   Lock : aliased Test_And_Set_Flag;
   procedure Acquire is
   begin
      while Atomic_Test_And_Set (Lock) loop
         null;
      end loop;
   end Acquire;

   procedure Before (Size : Bytes; Track : out Boolean) is
   begin
      Acquire;
      Track := Active and then not Full;
      if Track then
         if Count + Pending = Capacity or else Attempt = Natural'Last then
            --  GNAT allocates the exception occurrence through these same
            --  hooks. Invalidate this run before raising to avoid recursion.
            --  In-flight reservations still complete and frees remain tracked.
            Full := True;
            Atomic_Clear (Lock);
            raise Storage_Error with "heap meter capacity exhausted";
         end if;
         Attempt := Attempt + 1;
         if Attempt = Target or else (Fail_Worker and then not Hit and then Size >= 32_768 and then Thread /= Owner)
         then
            Hit := True;
            Atomic_Clear (Lock);
            raise Storage_Error with "injected GNAT allocation failure";
         end if;
         Pending := Pending + 1;
      end if;
      Atomic_Clear (Lock);
   end Before;

   procedure Remember (P : Pointer; Size : Bytes) is
   begin
      Pending := Pending - 1;
      Count := Count + 1;
      Blocks (Count) := (P, Size);
      Current := Current + Size;
      Maximum := Bytes'Max (Maximum, Current);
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
      Track : Boolean;
   begin
      Before (Size, Track);
      begin
         Result := Allocate (Size);
      exception
         when others =>
            Acquire;
            if Track then
               Pending := Pending - 1;
            end if;
            Atomic_Clear (Lock);
            raise;
      end;
      Acquire;
      if Track then
         Remember (Result, Size);
      end if;
      Atomic_Clear (Lock);
      return Result;
   end Hook_Allocate;

   function Hook_Resize (P : Pointer; Size : Bytes) return Pointer is
      Result : Pointer;
      Track : Boolean;
      --  Keep the old size charged until realloc succeeds. A stack address
      --  uniquely marks this in-flight entry even if the allocator reuses P
      --  on another thread before we regain the lock.
      Marker : constant Pointer := Result'Address;
      procedure Relabel (From, To : Pointer) is
      begin
         for I in reverse 1 .. Count loop
            if Blocks (I).Address = From then
               Blocks (I).Address := To;
               return;
            end if;
         end loop;
      end Relabel;
   begin
      Before (Size, Track);
      Acquire;
      Relabel (P, Marker);
      Atomic_Clear (Lock);
      begin
         Result := Resize (P, Size);
      exception
         when others =>
            Acquire;
            Relabel (Marker, P);
            if Track then
               Pending := Pending - 1;
            end if;
            Atomic_Clear (Lock);
            raise;
      end;
      Acquire;
      Forget (Marker);
      if Track then
         Remember (Result, Size);
      end if;
      Atomic_Clear (Lock);
      return Result;
   end Hook_Resize;

   procedure Hook_Release (P : Pointer) is
   begin
      Acquire;
      Forget (P);
      Atomic_Clear (Lock);
      Release (P);
   end Hook_Release;
end Heap_Meter;
