with Zlib.Native_Files;
with Zlib.ZIP_End_Records;

package body Zlib.Archive_Parts is
   use type Size_64;
   use type Disk_Id;

   procedure Open
     (Parts : in out Layout; File : in out SIO.File_Type; Path : String; Paths : Text_Array)
   is
   begin
      for Name of Paths loop
         declare
            N : constant Size_64 := Size_64 (Native_Files.Size (US.To_String (Name)));
         begin
            if N = 0 or else N > Size_64'Last - Parts.Total then
               raise Constraint_Error;
            end if;
            Parts.Items.Append (Disk'(Name, Parts.Total, N));
            Parts.Total := Parts.Total + N;
         end;
      end loop;
      Native_Files.Open (File, SIO.In_File, Path, Form => "shared=no");
      if Paths'Length = 0 then
         Parts.Total := Size_64 (SIO.Size (File));
      else
         Parts.Active := Parts.Items.Last_Index;
      end if;
   end Open;

   function Absolute (Parts : Layout; Id : Disk_Id; Offset : Size_64) return Size_64 is
   begin
      if Parts.Items.Is_Empty or else Parts.Flat then
         if Id /= 0 or else Parts.Prefix > Parts.Total or else Offset > Parts.Total - Parts.Prefix then
            raise Constraint_Error;
         end if;
         return Parts.Prefix + Offset;
      end if;
      declare
         D : constant Disk := Parts.Items.Element (Natural (Id));
      begin
         if Offset > D.Size then
            raise Constraint_Error;
         end if;
         return D.Base + Offset;
      end;
   end Absolute;

   procedure Read_At
     (Parts : access Layout; File : in out SIO.File_Type; Offset : Size_64; Into : out Byte_Array; Ok : out Boolean)
   is
      Cursor : Size_64 := Offset;
      Done : Natural := 0;
   begin
      if Parts = null or else Parts.Items.Is_Empty then
         ZIP_End_Records.Read_At (File, Offset, Into, Ok);
         return;
      end if;
      Ok := False;
      if Offset > Parts.Total or else Size_64 (Into'Length) > Parts.Total - Offset then
         return;
      end if;
      while Done < Into'Length loop
         declare
            Low : Natural := 0;
            High : Natural := Parts.Items.Last_Index;
         begin
            while Low < High loop
               declare
                  Mid : constant Natural := Low + (High - Low + 1) / 2;
               begin
                  if Parts.Items (Mid).Base <= Cursor then
                     Low := Mid;
                  else
                     High := Mid - 1;
                  end if;
               end;
            end loop;
            declare
               D : Disk renames Parts.Items (Low);
               Pos : constant Size_64 := Cursor - D.Base;
               N : constant Natural := Natural (Size_64'Min (D.Size - Pos, Size_64 (Into'Length - Done)));
            begin
               if Parts.Active /= Low then
                  SIO.Close (File);
                  Native_Files.Open (File, SIO.In_File, US.To_String (D.Path), Form => "shared=no");
                  Parts.Active := Low;
               end if;
               ZIP_End_Records.Read_At (File, Pos, Into (Into'First + Done .. Into'First + Done + N - 1), Ok);
               if not Ok then
                  return;
               end if;
               Done := Done + N;
               Cursor := Cursor + Size_64 (N);
            end;
         end;
      end loop;
      Ok := True;
   end Read_At;

end Zlib.Archive_Parts;
