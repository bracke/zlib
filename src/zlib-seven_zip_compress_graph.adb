with Zlib.Seven_Zip_Graphs;

separate (Zlib)
function Seven_Zip_Compress_Graph
  (Input : Byte_Array;
   Entry_Name : String;
   Coders : Seven_Zip_Graph_Coder_Array;
   Bind_Pairs : Seven_Zip_Bind_Pair_Array;
   Status : out Status_Code;
   Metadata : Seven_Zip_Entry_Metadata := No_Seven_Zip_Entry_Metadata) return Byte_Array
is
   use Seven_Zip_Graphs;
   Failed : exception;

   function Apply (Coder : Seven_Zip_Graph_Coder; Data : Byte_Array) return Byte_Array is
      Props : Byte;
      Code : Status_Code;
      function Compress (Method : Seven_Zip_Codec_Method) return Byte_Array is
         Result : constant Byte_Array := Seven_Zip_Pack_Filtered (Data, Method, Props, Code);
      begin
         if Code /= Ok then
            Status := Code;
            raise Failed;
         end if;
         return Result;
      end Compress;
      function Filter (Method : Seven_Zip_Filter_Method) return Byte_Array is
        (Seven_Zip_Filters.Apply_Filter (Data, Method, Coder.Delta_Distance));
   begin
      case Coder.Method is
         when Seven_Zip_Graph_Copy => return Data;
         when Seven_Zip_Graph_Deflate => return Compress (Seven_Zip_Codec_Deflate);
         when Seven_Zip_Graph_Deflate64 => return Compress (Seven_Zip_Codec_Deflate64);
         when Seven_Zip_Graph_BZip2 => return Compress (Seven_Zip_Codec_BZip2);
         --  The low-level descriptor specifies the default literal properties.
         when Seven_Zip_Graph_LZMA => return LZMA_Encoder.Encode_Bounded (Data);
         when Seven_Zip_Graph_LZMA2 => return Compress (Seven_Zip_Codec_LZMA2);
         when Seven_Zip_Graph_PPMd => return Compress (Seven_Zip_Codec_PPMd);
         when Seven_Zip_Graph_Delta => return Filter (Seven_Zip_Filter_Delta);
         when Seven_Zip_Graph_X86_BCJ => return Filter (Seven_Zip_Filter_X86_BCJ);
         when Seven_Zip_Graph_ARM_BCJ => return Filter (Seven_Zip_Filter_ARM_BCJ);
         when Seven_Zip_Graph_ARMT_BCJ => return Filter (Seven_Zip_Filter_ARMT_BCJ);
         when Seven_Zip_Graph_ARM64_BCJ => return Filter (Seven_Zip_Filter_ARM64_BCJ);
         when Seven_Zip_Graph_PPC_BCJ => return Filter (Seven_Zip_Filter_PPC_BCJ);
         when Seven_Zip_Graph_SPARC_BCJ => return Filter (Seven_Zip_Filter_SPARC_BCJ);
         when Seven_Zip_Graph_IA64_BCJ => return Filter (Seven_Zip_Filter_IA64_BCJ);
         when Seven_Zip_Graph_Swap2 => return Filter (Seven_Zip_Filter_Swap2);
         when Seven_Zip_Graph_Swap4 => return Filter (Seven_Zip_Filter_Swap4);
         when Seven_Zip_Graph_RISCV_BCJ | Seven_Zip_Graph_BCJ2 => raise Failed;
      end case;
   end Apply;
begin
   Status := Unsupported_Method;
   if not Seven_Zip_Paths.Entry_Name_Valid (Entry_Name) then
      return [];
   elsif Metadata.Is_Directory then
      return Seven_Zip_Method_Graph ([], Entry_Name, [], [], [], [], [], 0, Metadata, Status);
   elsif Coders'Length = 0 or else Bind_Pairs'Length /= Coders'Length - 1 then
      return [];
   end if;
   declare
      N : constant Positive := Coders'Length;
      Ports : constant Positive := Total_Input_Streams (Coders);
      Packs : constant Positive := Ports - Bind_Pairs'Length;
      type Buffers is array (Positive range <>) of Heap_Bytes.Holder;
      type Workspace is limited record
         First, Source, Queue : Seven_Zip_Stream_Index_Array (1 .. N) := [others => 0];
         Child : Seven_Zip_Stream_Index_Array (1 .. Ports) := [others => 0];
         Streams : Seven_Zip_Stream_Index_Array (1 .. Packs);
         Sizes : Seven_Zip_Size_Array (1 .. Packs);
         Unpacked : Seven_Zip_Size_Array (1 .. N);
         Parts : Buffers (1 .. Ports);
      end record;
      package Storage is new Heap_Objects (Workspace);
      Memory : Storage.Holder;
      W : Workspace renames Memory.Data.all;
      function Node (I : Positive) return Seven_Zip_Graph_Coder is (Coders (Coders'First + (I - 1)));
      Used, Count, Total : Natural := 0;
      Joined : Heap_Bytes.Holder;

      procedure Save (Port : Positive; Data : Byte_Array) is
      begin
         Heap_Bytes.Allocate (W.Parts (Port), Data'Length);
         W.Parts (Port).Data.all := Data;
      end Save;

      procedure Encode (I : Positive; Data : Byte_Array) is
         P : constant Positive := W.First (I);
      begin
         W.Unpacked (I) := Data'Length;
         if Node (I).Method = Seven_Zip_Graph_BCJ2 then
            declare
               Split : constant Seven_Zip_Filters.BCJ2_Encoded_Streams := Seven_Zip_Filters.BCJ2_Encode (Data);
            begin
               Save (P, Split.Main_Stream);
               Save (P + 1, Split.Call_Stream);
               Save (P + 2, Split.Jump_Stream);
               Save (P + 3, Split.RC_Stream);
            end;
         else
            Save (P, Apply (Node (I), Data));
         end if;
      end Encode;
   begin
      --  Each decoder output has exactly one owner except the root.
      for I in 1 .. N loop
         if Node (I).Delta_Distance > 256 or else Node (I).Method = Seven_Zip_Graph_RISCV_BCJ then
            return [];
         end if;
         W.First (I) := Used + 1;
         Used := Used + Coder_Input_Count (Node (I));
      end loop;
      for Pair of Bind_Pairs loop
         if Pair.In_Index >= Ports or else Pair.Out_Index >= N
           or else W.Child (Pair.In_Index + 1) /= 0 or else W.Source (Pair.Out_Index + 1) /= 0
         then
            return [];
         end if;
         W.Child (Pair.In_Index + 1) := Pair.Out_Index + 1;
         W.Source (Pair.Out_Index + 1) := Pair.In_Index + 1;
      end loop;
      for I in 1 .. N loop
         if W.Source (I) = 0 then
            W.Queue (1) := I;
         end if;
      end loop;
      --  Reject disconnected cycles before invoking any codec.
      Count := 1;
      for K in 1 .. N loop
         if K > Count then
            return [];
         end if;
         declare
            I : constant Positive := W.Queue (K);
         begin
            for P in W.First (I) .. W.First (I) + Coder_Input_Count (Node (I)) - 1 loop
               if W.Child (P) /= 0 then
                  Count := Count + 1;
                  W.Queue (Count) := W.Child (P);
               end if;
            end loop;
         end;
      end loop;
      Encode (W.Queue (1), Input);
      for K in 2 .. N loop
         declare
            I : constant Positive := W.Queue (K);
            B : Heap_Bytes.Holder renames W.Parts (W.Source (I));
         begin
            Encode (I, B.Data.all);
            Heap_Bytes.Finalize (B);
         end;
      end loop;
      Count := 0;
      for P in 1 .. Ports loop
         if W.Child (P) = 0 then
            Count := Count + 1;
            W.Streams (Count) := P - 1;
            W.Sizes (Count) := W.Parts (P).Data'Length;
            if W.Parts (P).Data'Length > Natural'Last - Total then
               raise Storage_Error;
            end if;
            Total := Total + W.Parts (P).Data'Length;
         end if;
      end loop;
      Heap_Bytes.Allocate (Joined, Total);
      Used := 0;
      for P of W.Streams loop
         declare
            B : Byte_Array renames W.Parts (P + 1).Data.all;
         begin
            Joined.Data (Used + 1 .. Used + B'Length) := B;
            Used := Used + B'Length;
         end;
      end loop;
      return Seven_Zip_Method_Graph
        (Joined.Data.all, Entry_Name, Coders, Bind_Pairs, W.Streams, W.Sizes, W.Unpacked,
         Compute_CRC32 (Input), Metadata, Status);
   end;
exception
   when Failed => return [];
   when Storage_Error =>
      Status := Insufficient_Memory;
      return [];
   when Constraint_Error =>
      Status := Unsupported_Method;
      return [];
end Seven_Zip_Compress_Graph;
