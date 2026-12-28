with Ada.Unchecked_Deallocation;
with Zlib.Heap_Bytes;

package body Zlib.Zstd_Jobs is
   task type Worker with Storage_Size => 4 * 1_024 * 1_024 is
      entry Start (Value : Zstd_Context_Access);
      entry Stop;
      entry Join;
   end Worker;

   type Session is new Zstd_Context with record
      Engine : Worker;
      Pending : Boolean := False;
      Done : Boolean := False with Atomic;
      Source, Target : Heap_Bytes.Holder;
      Mode : Zstd_Mode;
      Level : Zstd_Level;
      Limit : Interfaces.Unsigned_64;
      Settings : Zstd_Options;
      Result : Status_Code;
   end record;

   procedure Process (S : in out Session) is
      Bytes : constant Byte_Array :=
        (if S.Mode = Zstd_Encode then Zstd_Compress (S.Source.Data.all, S.Result, S.Level, Options => S.Settings)
         else Zstd_Decompress (S.Source.Data.all, S.Result, S.Limit, Options => S.Settings));
   begin
      Heap_Bytes.Allocate (S.Target, Bytes'Length);
      S.Target.Data.all := Bytes;
   end Process;

   task body Worker is
      Context : Zstd_Context_Access;
   begin
      loop
         select
            accept Start (Value : Zstd_Context_Access) do
               Context := Value;
            end Start;
         or
            accept Join;
            Context := null;
         or
            accept Stop;
            exit;
         or
            terminate;
         end select;
         if Context /= null then
            declare
               S : Session renames Session (Context.all);
            begin
               begin
                  Process (S);
               exception
                  when Storage_Error => S.Result := Insufficient_Memory;
                  when others => S.Result := Invalid_Block_Type;
               end;
               S.Done := True;
            end;
         end if;
      end loop;
   end Worker;

   procedure Zstd_Submit
     (Job : in out Zstd_Async; Mode : Zstd_Mode; Input : Byte_Array;
      Level : Zstd_Level := 3; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>))
   is
   begin
      if Job.Context = null then
         Job.Context := new Session;
      end if;
      declare
         S : Session renames Session (Job.Context.all);
      begin
         if S.Pending then
            raise Status_Error;
         end if;
         Heap_Bytes.Allocate (S.Source, Input'Length);
         S.Source.Data.all := Input;
         S.Settings := Options;
         S.Mode := Mode;
         S.Level := Level;
         S.Limit := Max_Output_Bytes;
         S.Done := False;
         S.Pending := True;
         S.Engine.Start (Job.Context);
      end;
   end Zstd_Submit;

   function Zstd_Ready (Job : Zstd_Async) return Boolean is
     (Job.Context /= null and then Session (Job.Context.all).Pending and then Session (Job.Context.all).Done);

   function Zstd_Wait (Job : in out Zstd_Async; Status : out Status_Code) return Byte_Array
   is
   begin
      if Job.Context = null or else not Session (Job.Context.all).Pending then
         raise Status_Error;
      end if;
      declare
         S : Session renames Session (Job.Context.all);
      begin
         S.Engine.Join;
         S.Pending := False;
         Status := S.Result;
         if Status = Ok then
            return S.Target.Data.all;
         end if;
         return [];
      end;
   end Zstd_Wait;

   procedure Free is new Ada.Unchecked_Deallocation (Zstd_Context'Class, Zstd_Context_Access);
   procedure Close (Job : in out Zstd_Async) is
   begin
      if Job.Context /= null then
         declare
            S : Session renames Session (Job.Context.all);
         begin
            S.Engine.Stop;
            while not S.Engine'Terminated loop
               delay 0.0001;
            end loop;
         end;
         Free (Job.Context);
      end if;
   end Close;
end Zlib.Zstd_Jobs;
