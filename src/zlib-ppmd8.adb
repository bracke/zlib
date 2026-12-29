--  ZIP method 98, PPMd variant I with restart and cut-off restoration.
--  Based on Igor Pavlov's public-domain 7-Zip Ppmd8.c, Ppmd8Enc.c
--  and Ppmd8Dec.c, using the byte pool representation of Zlib.PPMd7.
with Zlib.Heap_Bytes;
with Zlib.Heap_Objects;
with Interfaces;
with Ada.Containers.Vectors;

package body Zlib.PPMd8 is

   use Interfaces;

   subtype U16 is Interfaces.Unsigned_16;
   subtype U32 is Interfaces.Unsigned_32;

   Unit_Size        : constant := 12;
   Num_Indexes      : constant := 38;
   Bin_Scale        : constant := 2 ** 14;      --  PPMD_BIN_SCALE
   Period_Bits      : constant := 7;            --  PPMD_PERIOD_BITS
   Top_Value        : constant U32 := 2 ** 24;  --  range-coder kTopValue
   Max_Freq         : constant := 124;

   K_Init_Bin_Esc : constant array (0 .. 7) of U16 :=
     [16#3CDD#, 16#1F3F#, 16#59BF#, 16#48F3#,
      16#64A1#, 16#5ABC#, 16#6632#, 16#6051#];

   type See_Type is record
      Summ  : U16 := 0;
      Shift : Byte := 0;
      Count : Byte := 0;
   end record;

   type Nat_38 is array (0 .. Num_Indexes - 1) of Natural;
   type Nat_128 is array (0 .. 127) of Natural;
   type Nat_260 is array (0 .. 259) of Natural;
   type Nat_256 is array (0 .. 255) of Natural;
   type See_Grid is array (0 .. 23, 0 .. 31) of See_Type;
   type Bin_Grid is array (0 .. 24, 0 .. 63) of U16;

   --  The model. "Ref" fields and the Text/Unit pointers are 0-based byte
   --  offsets into Base.all; ref 0 means NULL.
   type Model is record
      Base        : Heap_Bytes.Byte_Array_Access;
      Size        : U32 := 0;
      Cut_Off     : Boolean := False;
      Align_Off   : Natural := 0;

      Min_Context : Natural := 0;   --  ref to current (deepest) context
      Max_Context : Natural := 0;   --  ref to current shallowest context
      Found_State : Natural := 0;   --  ref to the state just coded

      Text        : Natural := 0;   --  next text-pool write position
      Hi_Unit     : Natural := 0;
      Lo_Unit     : Natural := 0;
      Units_Start : Natural := 0;

      Glue_Count  : U32 := 0;
      Order_Fall  : Natural := 0;
      Run_Length  : Integer := 0;
      Init_RL     : Integer := 0;
      Prev_Success : Natural := 0;
      Max_Order   : Natural := 0;
      Init_Esc    : Natural := 0;

      Free_List   : Nat_38 := [others => 0];
      Indx2Units  : Nat_38 := [others => 0];
      Units2Indx  : Nat_128 := [others => 0];
      NS2BSIndx   : Nat_256 := [others => 0];
      NS2Indx     : Nat_260 := [others => 0];
      See         : See_Grid;
      Bin_Summ    : Bin_Grid := [others => [others => 0]];
   end record;

   function Get_U16 (P : Model; R : Natural) return U32 is
     (U32 (P.Base (R)) or Shift_Left (U32 (P.Base (R + 1)), 8));

   procedure Set_U16 (P : Model; R : Natural; V : U32) is
   begin
      P.Base (R) := Byte (V and 16#FF#);
      P.Base (R + 1) := Byte (Shift_Right (V, 8) and 16#FF#);
   end Set_U16;

   function Get_U32 (P : Model; R : Natural) return U32 is
     (U32 (P.Base (R))
      or Shift_Left (U32 (P.Base (R + 1)), 8)
      or Shift_Left (U32 (P.Base (R + 2)), 16)
      or Shift_Left (U32 (P.Base (R + 3)), 24));

   procedure Set_U32 (P : Model; R : Natural; V : U32) is
   begin
      P.Base (R) := Byte (V and 16#FF#);
      P.Base (R + 1) := Byte (Shift_Right (V, 8) and 16#FF#);
      P.Base (R + 2) := Byte (Shift_Right (V, 16) and 16#FF#);
      P.Base (R + 3) := Byte (Shift_Right (V, 24) and 16#FF#);
   end Set_U32;

   --  Context fields (C is a context ref).
   function Ctx_Num_Stats (P : Model; C : Natural) return Natural is
     (Natural (P.Base (C)));
   procedure Set_Num_Stats (P : Model; C : Natural; V : Natural) is
   begin
      P.Base (C) := Byte (V);
   end Set_Num_Stats;

   function Ctx_Summ_Freq (P : Model; C : Natural) return Natural is
     (Natural (Get_U16 (P, C + 2)));
   procedure Set_Summ_Freq (P : Model; C : Natural; V : Natural) is
   begin
      Set_U16 (P, C + 2, U32 (V));
   end Set_Summ_Freq;

   function Ctx_Stats (P : Model; C : Natural) return Natural is
     (Natural (Get_U32 (P, C + 4)));
   procedure Set_Stats (P : Model; C : Natural; V : Natural) is
   begin
      Set_U32 (P, C + 4, U32 (V));
   end Set_Stats;

   function Ctx_Suffix (P : Model; C : Natural) return Natural is
     (Natural (Get_U32 (P, C + 8)));
   procedure Set_Suffix (P : Model; C : Natural; V : Natural) is
   begin
      Set_U32 (P, C + 8, U32 (V));
   end Set_Suffix;

   --  The single state of a one-state context overlaps SummFreq/Stats.
   function One_State (C : Natural) return Natural is (C + 2);

   --  State fields (S is a state ref).
   function St_Symbol (P : Model; S : Natural) return Byte is (P.Base (S));
   procedure Set_Symbol (P : Model; S : Natural; V : Byte) is
   begin
      P.Base (S) := V;
   end Set_Symbol;

   function St_Freq (P : Model; S : Natural) return Natural is
     (Natural (P.Base (S + 1)));
   procedure Set_Freq (P : Model; S : Natural; V : Natural) is
   begin
      P.Base (S + 1) := Byte (V);
   end Set_Freq;

   function St_Successor (P : Model; S : Natural) return Natural is
     (Natural (Get_U16 (P, S + 2)) + Natural (Get_U16 (P, S + 4)) * 65536);
   procedure Set_Successor (P : Model; S : Natural; V : Natural) is
   begin
      Set_U16 (P, S + 2, U32 (V mod 65536));
      Set_U16 (P, S + 4, U32 (V / 65536));
   end Set_Successor;

   --  nu units <-> bytes and index conversions.
   function U2B (NU : Natural) return Natural is (NU * Unit_Size);
   function U2I (P : Model; NU : Natural) return Natural is
     (P.Units2Indx (NU - 1));
   function I2U (P : Model; Indx : Natural) return Natural is
     (P.Indx2Units (Indx));

   ----------------------------------------------------------------------
   --  Construction of the static tables (Ppmd7_Construct).
   ----------------------------------------------------------------------

   procedure Construct (P : in out Model) is
      K : Natural := 0;
      M : Natural;
      I : Natural;
   begin
      I := 0;
      while I < Num_Indexes loop
         declare
            Step : Natural := (if I >= 12 then 4 else (I / 4) + 1);
         begin
            loop
               P.Units2Indx (K) := I;
               K := K + 1;
               Step := Step - 1;
               exit when Step = 0;
            end loop;
            P.Indx2Units (I) := K;
         end;
         I := I + 1;
      end loop;

      P.NS2BSIndx (0) := 0;
      P.NS2BSIndx (1) := 2;
      for J in 2 .. 10 loop
         P.NS2BSIndx (J) := 4;
      end loop;
      for J in 11 .. 255 loop
         P.NS2BSIndx (J) := 6;
      end loop;

      for J in 0 .. 4 loop
         P.NS2Indx (J) := J;
      end loop;
      M := 5;
      K := 1;
      for J in 5 .. 259 loop
         P.NS2Indx (J) := M;
         K := K - 1;
         if K = 0 then
            M := M + 1;
            K := M - 4;
         end if;
      end loop;

   end Construct;

   ----------------------------------------------------------------------
   --  Sub-allocator (faithful to Ppmd7.c). Free nodes store their "next"
   --  ref in their first 4 bytes.
   ----------------------------------------------------------------------

   procedure Insert_Node (P : in out Model; Node : Natural; Indx : Natural) is
   begin
      Set_U32 (P, Node, U32 (P.Free_List (Indx)));
      P.Free_List (Indx) := Node;
   end Insert_Node;

   function Remove_Node (P : in out Model; Indx : Natural) return Natural is
      Node : constant Natural := P.Free_List (Indx);
   begin
      P.Free_List (Indx) := Natural (Get_U32 (P, Node));
      return Node;
   end Remove_Node;

   procedure Split_Block
     (P : in out Model; Ptr : Natural; Old_Indx, New_Indx : Natural)
   is
      NU : constant Natural := I2U (P, Old_Indx) - I2U (P, New_Indx);
      PV : constant Natural := Ptr + U2B (I2U (P, New_Indx));
      I  : Natural := U2I (P, NU);
   begin
      if I2U (P, I) /= NU then
         declare
            KK : constant Natural := I2U (P, I - 1);
         begin
            I := I - 1;
            Insert_Node (P, PV + U2B (KK), NU - KK - 1);
         end;
      end if;
      Insert_Node (P, PV, I);
   end Split_Block;

   procedure Glue_Free_Blocks (P : in out Model);
   --  Defined later; rebuilds/merges the free lists (OOM path).

   function Alloc_Units_Rare
     (P : in out Model; Indx : Natural) return Natural
   is
      I : Natural;
   begin
      if P.Glue_Count = 0 then
         Glue_Free_Blocks (P);
         if P.Free_List (Indx) /= 0 then
            return Remove_Node (P, Indx);
         end if;
      end if;
      I := Indx;
      loop
         I := I + 1;
         if I = Num_Indexes then
            declare
               Num_Bytes : constant Natural := U2B (I2U (P, Indx));
            begin
               P.Glue_Count := P.Glue_Count - 1;
               if P.Units_Start - P.Text > Num_Bytes then
                  P.Units_Start := P.Units_Start - Num_Bytes;
                  return P.Units_Start;
               else
                  return 0;
               end if;
            end;
         end if;
         exit when P.Free_List (I) /= 0;
      end loop;
      declare
         Ret : constant Natural := Remove_Node (P, I);
      begin
         Split_Block (P, Ret, I, Indx);
         return Ret;
      end;
   end Alloc_Units_Rare;

   function Alloc_Units (P : in out Model; Indx : Natural) return Natural is
      Num_Bytes : Natural;
   begin
      if P.Free_List (Indx) /= 0 then
         return Remove_Node (P, Indx);
      end if;
      Num_Bytes := U2B (I2U (P, Indx));
      if Num_Bytes <= P.Hi_Unit - P.Lo_Unit then
         declare
            Ret : constant Natural := P.Lo_Unit;
         begin
            P.Lo_Unit := P.Lo_Unit + Num_Bytes;
            return Ret;
         end;
      end if;
      return Alloc_Units_Rare (P, Indx);
   end Alloc_Units;

   function Shrink_Units
     (P : in out Model; Old_Ptr : Natural; Old_NU, New_NU : Natural)
      return Natural
   is
      I0 : constant Natural := U2I (P, Old_NU);
      I1 : constant Natural := U2I (P, New_NU);
   begin
      if I0 = I1 then
         return Old_Ptr;
      end if;
      if P.Free_List (I1) /= 0 then
         declare
            Ptr : constant Natural := Remove_Node (P, I1);
         begin
            P.Base (Ptr .. Ptr + U2B (New_NU) - 1) :=
              P.Base (Old_Ptr .. Old_Ptr + U2B (New_NU) - 1);
            Insert_Node (P, Old_Ptr, I0);
            return Ptr;
         end;
      end if;
      Split_Block (P, Old_Ptr, I0, I1);
      return Old_Ptr;
   end Shrink_Units;

   procedure Restart_Model (P : in out Model) is
      Stats : Natural;
      N : Natural := 0;
   begin
      P.Free_List := [others => 0];
      P.Text := P.Align_Off;
      P.Hi_Unit := P.Align_Off + Natural (P.Size);
      P.Lo_Unit := P.Hi_Unit - Natural (P.Size) / 8 / Unit_Size * 7 * Unit_Size;
      P.Units_Start := P.Lo_Unit;
      P.Glue_Count := 0;

      P.Order_Fall := P.Max_Order;
      P.Init_RL := -(if P.Max_Order < 12 then P.Max_Order else 12) - 1;
      P.Run_Length := P.Init_RL;
      P.Prev_Success := 0;

      --  Root context: one unit at the top of the pool.
      P.Hi_Unit := P.Hi_Unit - Unit_Size;
      P.Min_Context := P.Hi_Unit;
      P.Max_Context := P.Hi_Unit;
      Set_Suffix (P, P.Min_Context, 0);
      Set_Num_Stats (P, P.Min_Context, 255);
      P.Base (P.Min_Context + 1) := 0;
      Set_Summ_Freq (P, P.Min_Context, 256 + 1);

      P.Found_State := P.Lo_Unit;
      Stats := P.Lo_Unit;
      Set_Stats (P, P.Min_Context, Stats);
      P.Lo_Unit := P.Lo_Unit + U2B (256 / 2);
      for I in 0 .. 255 loop
         declare
            S : constant Natural := Stats + I * 6;
         begin
            Set_Symbol (P, S, Byte (I));
            Set_Freq (P, S, 1);
            Set_Successor (P, S, 0);
         end;
      end loop;

      for I in P.Bin_Summ'Range (1) loop
         while P.NS2Indx (N) = I loop
            N := N + 1;
         end loop;
         for J in 0 .. 63 loop
            P.Bin_Summ (I, J) := U16 (Bin_Scale - Natural (K_Init_Bin_Esc (J mod 8)) / (N + 1));
         end loop;
      end loop;
      N := 0;
      for I in P.See'Range (1) loop
         while P.NS2Indx (N + 3) = I + 3 loop
            N := N + 1;
         end loop;
         for J in 0 .. 31 loop
            P.See (I, J) := (U16 ((2 * N + 5) * 8), 3, 7);
         end loop;
      end loop;
   end Restart_Model;

   procedure Glue_Free_Blocks (P : in out Model) is
      --  A free slot carries its length in units. Mark the spare high
      --  word before coalescing, since a binary context has count zero.
      Head, Tail : Natural := 0;
      Node, Next, Length, Index : Natural;
   begin
      P.Glue_Count := 8192;
      if P.Lo_Unit /= P.Hi_Unit then
         Set_U32 (P, P.Lo_Unit, 0);
      end if;
      for I in P.Free_List'Range loop
         while P.Free_List (I) /= 0 loop
            Node := Remove_Node (P, I);
            Set_U32 (P, Node, U32'Last);
            Set_U32 (P, Node + 4, U32 (I2U (P, I)));
            --  Preserve traversal order. Cut-off uses the first free
            --  address in each size class when relocating statistics.
            Set_U32 (P, Node + 8, 0);
            if Tail = 0 then
               Head := Node;
            else
               Set_U32 (P, Tail + 8, U32 (Node));
            end if;
            Tail := Node;
         end loop;
      end loop;
      Node := Head;
      while Node /= 0 loop
         Length := Natural (Get_U32 (P, Node + 4));
         if Length /= 0 then
            Next := Node + U2B (Length);
            while Next < P.Align_Off + Natural (P.Size) and then Get_U32 (P, Next) = U32'Last loop
               Length := Length + Natural (Get_U32 (P, Next + 4));
               Set_U32 (P, Next + 4, 0);
               Next := Node + U2B (Length);
            end loop;
            Set_U32 (P, Node + 4, U32 (Length));
         end if;
         Node := Natural (Get_U32 (P, Node + 8));
      end loop;
      while Head /= 0 loop
         Node := Head;
         Head := Natural (Get_U32 (P, Head + 8));
         Length := Natural (Get_U32 (P, Node + 4));
         while Length > 128 loop
            Insert_Node (P, Node, Num_Indexes - 1);
            Node := Node + U2B (128);
            Length := Length - 128;
         end loop;
         if Length > 0 then
            Index := U2I (P, Length);
            if I2U (P, Index) /= Length then
               Index := Index - 1;
               Insert_Node (P, Node + U2B (I2U (P, Index)), Length - I2U (P, Index) - 1);
            end if;
            Insert_Node (P, Node, Index);
         end if;
      end loop;
   end Glue_Free_Blocks;

   State_Size      : constant := 6;

   K_Exp_Escape : constant array (0 .. 15) of Natural :=
     [25, 14, 9, 7, 5, 5, 4, 4, 4, 3, 3, 3, 2, 2, 2, 2];

   procedure Copy_State (P : Model; Dst, Src : Natural) is
   begin
      P.Base (Dst .. Dst + State_Size - 1) :=
        P.Base (Src .. Src + State_Size - 1);
   end Copy_State;

   procedure Swap_States (P : Model; A, B : Natural) is
      Tmp : constant Byte_Array := P.Base (A .. A + State_Size - 1);
   begin
      P.Base (A .. A + State_Size - 1) := P.Base (B .. B + State_Size - 1);
      P.Base (B .. B + State_Size - 1) := Tmp;
   end Swap_States;

   function Flag (B : Byte) return Byte is (if B >= 64 then 8 else 0);

   function Find (P : Model; C : Natural; Symbol : Byte) return Natural is
      S : Natural;
   begin
      if Ctx_Num_Stats (P, C) = 0 then
         return One_State (C);
      end if;
      S := Ctx_Stats (P, C);
      for I in 0 .. Ctx_Num_Stats (P, C) loop
         if St_Symbol (P, S) = Symbol then
            return S;
         end if;
         S := S + 6;
      end loop;
      raise Constraint_Error;
   end Find;

   procedure Increase (P : in out Model; C, S, Amount : Natural) is
   begin
      Set_Freq (P, S, St_Freq (P, S) + Amount);
      Set_Summ_Freq (P, C, Ctx_Summ_Freq (P, C) + Amount);
   end Increase;

   Pool_Full : exception;
   function Create_Successors (P : in out Model; Skip : Boolean; Prior, Start : Natural) return Natural is
      Up : constant Natural := St_Successor (P, P.Found_State);
      Chain : array (1 .. 17) of Natural;
      N : Natural := 0;
      C : Natural := Start;
      S, Child, F, CF, Den : Natural;
      First : Natural := Prior;
      Sym : constant Byte := St_Symbol (P, P.Found_State);
      New_Sym : Byte;
   begin
      if not Skip then
         N := 1;
         Chain (N) := P.Found_State;
      end if;
      while Ctx_Suffix (P, C) /= 0 loop
         C := Ctx_Suffix (P, C);
         if First /= 0 then
            S := First;
            First := 0;
         else
            S := Find (P, C, Sym);
            if Ctx_Num_Stats (P, C) /= 0 then
               if St_Freq (P, S) < Max_Freq - 9 then
                  Increase (P, C, S, 1);
               end if;
            elsif Ctx_Num_Stats (P, Ctx_Suffix (P, C)) = 0 and then St_Freq (P, S) < 24 then
               Set_Freq (P, S, St_Freq (P, S) + 1);
            end if;
         end if;
         if St_Successor (P, S) /= Up then
            C := St_Successor (P, S);
            exit;
         end if;
         N := N + 1;
         Chain (N) := S;
      end loop;
      if N = 0 then
         return C;
      end if;
      New_Sym := P.Base (Up);
      S := Find (P, C, New_Sym);
      F := St_Freq (P, S);
      if Ctx_Num_Stats (P, C) /= 0 then
         CF := F - 1;
         Den := Ctx_Summ_Freq (P, C) - Ctx_Num_Stats (P, C) - CF;
         F := 1 + (if 2 * CF <= Den then Boolean'Pos (5 * CF > Den) else (CF + 2 * Den - 3) / Den);
      end if;
      for I in reverse 1 .. N loop
         if P.Hi_Unit /= P.Lo_Unit then
            P.Hi_Unit := P.Hi_Unit - Unit_Size;
            Child := P.Hi_Unit;
         else
            Child := Alloc_Units (P, 0);
            if Child = 0 then
               raise Pool_Full;
            end if;
         end if;
         Set_Num_Stats (P, Child, 0);
         P.Base (Child + 1) := Flag (Sym) * 2 + Flag (New_Sym);
         Set_Symbol (P, Child + 2, New_Sym);
         Set_Freq (P, Child + 2, F);
         Set_Successor (P, Child + 2, Up + 1);
         Set_Suffix (P, Child, C);
         Set_Successor (P, Chain (I), Child);
         C := Child;
      end loop;
      return C;
   end Create_Successors;

   function Reduce_Order (P : in out Model; Prior : Natural) return Natural is
      Saved : constant Natural := P.Found_State;
      C : Natural := P.Min_Context;
      First : Natural := Prior;
      S, Next : Natural;
   begin
      Set_Successor (P, Saved, P.Text);
      P.Order_Fall := P.Order_Fall + 1;
      loop
         if Ctx_Suffix (P, C) = 0 then
            return C;
         end if;
         C := Ctx_Suffix (P, C);
         if First /= 0 then
            S := First;
            First := 0;
         else
            S := Find (P, C, St_Symbol (P, Saved));
            if Ctx_Num_Stats (P, C) = 0 then
               if St_Freq (P, S) < 32 then
                  Set_Freq (P, S, St_Freq (P, S) + 1);
               end if;
            elsif St_Freq (P, S) < Max_Freq - 9 then
               Increase (P, C, S, 2);
            end if;
         end if;
         Next := St_Successor (P, S);
         exit when Next /= 0;
         Set_Successor (P, S, P.Text);
         P.Order_Fall := P.Order_Fall + 1;
      end loop;
      if Next <= P.Text then
         P.Found_State := S;
         Next := Create_Successors (P, False, 0, C);
         Set_Successor (P, S, Next);
         P.Found_State := Saved;
      end if;
      if P.Order_Fall = 1 and then P.Min_Context = P.Max_Context then
         Set_Successor (P, Saved, Next);
         P.Text := P.Text - 1;
      end if;
      return Next;
   end Reduce_Order;

   --  Cut-off restoration keeps high-frequency states and frees subtrees
   --  that still point into the discarded text area.
   procedure Restore (P : in out Model; Failed : Natural) is
      C : Natural := P.Max_Context;

      procedure Release_Unit (R : Natural) is
      begin
         if R = P.Units_Start then
            P.Units_Start := R + Unit_Size;
         else
            Insert_Node (P, R, 0);
         end if;
      end Release_Unit;

      procedure Single (Context, Stats : Natural) is
      begin
         P.Base (Context + 1) := (P.Base (Context + 1) and 16) or Flag (St_Symbol (P, Stats));
         Copy_State (P, Context + 2, Stats);
         Set_Freq (P, Context + 2, (St_Freq (P, Stats) + 11) / 8);
      end Single;

      procedure Refresh (Context, Old : Natural; Reduce : Boolean) is
         N : constant Natural := Ctx_Num_Stats (P, Context);
         Stats : constant Natural := Shrink_Units (P, Ctx_Stats (P, Context), Old, N / 2 + 1);
         Escape : Natural := Ctx_Summ_Freq (P, Context);
         Scale : constant Boolean := Reduce or else Escape >= 32_768;
         Flags : Byte := P.Base (Context + 1) and (if Scale then 20 else 16);
         Sum : Natural := 0;
      begin
         Set_Stats (P, Context, Stats);
         for I in 0 .. N loop
            declare
               S : constant Natural := Stats + I * State_Size;
               F : Natural := St_Freq (P, S);
            begin
               Escape := Escape - F;
               if Scale then
                  F := (F + 1) / 2;
                  Set_Freq (P, S, F);
               end if;
               Sum := Sum + F;
               Flags := Flags or Flag (St_Symbol (P, S));
            end;
         end loop;
         P.Base (Context + 1) := Flags;
         Set_Summ_Freq (P, Context, Sum + (if Scale then (Escape + 1) / 2 else Escape));
      end Refresh;

      function Prune (Context, Depth : Natural) return Natural is
         N : Integer := Ctx_Num_Stats (P, Context);
         Units : constant Natural := N / 2 + 1;
         Index : constant Natural := U2I (P, Units);
         S, Stats, Child : Natural;
      begin
         if N = 0 then
            Child := St_Successor (P, Context + 2);
            if Child >= P.Units_Start then
               Child := (if Depth < P.Max_Order then Prune (Child, Depth + 1) else 0);
               Set_Successor (P, Context + 2, Child);
               if Child /= 0 or else Depth <= 9 then
                  return Context;
               end if;
            end if;
            Release_Unit (Context);
            return 0;
         end if;
         Stats := Ctx_Stats (P, Context);
         if Stats - P.Units_Start <= 16_384 and then Stats <= P.Free_List (Index) then
            S := Remove_Node (P, Index);
            P.Base (S .. S + U2B (Units) - 1) := P.Base (Stats .. Stats + U2B (Units) - 1);
            if Stats = P.Units_Start then
               P.Units_Start := Stats + U2B (I2U (P, Index));
            else
               Insert_Node (P, Stats, Index);
            end if;
            Stats := S;
            Set_Stats (P, Context, S);
         end if;
         for I in reverse 0 .. N loop
            S := Stats + I * State_Size;
            Child := St_Successor (P, S);
            if Child < P.Units_Start then
               if Depth = 0 then
                  Swap_States (P, S, Stats + N * State_Size);
                  Set_Successor (P, Stats + N * State_Size, 0);
               elsif I /= N then
                  Copy_State (P, S, Stats + N * State_Size);
               end if;
               N := N - 1;
            else
               Child := (if Depth < P.Max_Order then Prune (Child, Depth + 1) else 0);
               Set_Successor (P, S, Child);
            end if;
         end loop;
         if Depth > 0 and then N /= Ctx_Num_Stats (P, Context) then
            if N < 0 then
               Insert_Node (P, Stats, Index);
               Release_Unit (Context);
               return 0;
            end if;
            Set_Num_Stats (P, Context, N);
            if N = 0 then
               Single (Context, Stats);
               Insert_Node (P, Stats, Index);
            else
               Refresh (Context, Units, Ctx_Summ_Freq (P, Context) > 16 * N);
            end if;
         end if;
         return Context;
      end Prune;

      function Used_Memory return Natural is
         Free : Natural := P.Hi_Unit - P.Lo_Unit + (P.Units_Start - P.Text);
         Node : Natural;
      begin
         for I in P.Free_List'Range loop
            Node := P.Free_List (I);
            while Node /= 0 loop
               Free := Free + U2B (I2U (P, I));
               Node := Natural (Get_U32 (P, Node));
            end loop;
         end loop;
         return Natural (P.Size) - Free;
      end Used_Memory;

      procedure Expand_Text is
         Node, Prior, Next : Natural;
      begin
         --  Mark free units, keeping the links in their original order.
         if P.Lo_Unit /= P.Hi_Unit then
            Set_U32 (P, P.Lo_Unit, 0);
         end if;
         for I in P.Free_List'Range loop
            Node := P.Free_List (I);
            while Node /= 0 loop
               Next := Natural (Get_U32 (P, Node));
               Set_U32 (P, Node, U32'Last);
               Set_U32 (P, Node + 4, U32 (U2B (I2U (P, I))));
               Set_U32 (P, Node + 8, U32 (Next));
               Node := Next;
            end loop;
         end loop;
         while P.Units_Start < P.Hi_Unit and then Get_U32 (P, P.Units_Start) = U32'Last loop
            P.Units_Start := P.Units_Start + Natural (Get_U32 (P, P.Units_Start + 4));
         end loop;
         for I in P.Free_List'Range loop
            Prior := 0;
            Node := P.Free_List (I);
            P.Free_List (I) := 0;
            while Node /= 0 loop
               Next := Natural (Get_U32 (P, Node + 8));
               if Node >= P.Units_Start then
                  if Prior = 0 then
                     P.Free_List (I) := Node;
                  else
                     Set_U32 (P, Prior, U32 (Node));
                  end if;
                  Prior := Node;
                  Set_U32 (P, Node, 0);
               end if;
               Node := Next;
            end loop;
         end loop;
      end Expand_Text;

      N, Stats : Natural;
   begin
      if not P.Cut_Off then
         Restart_Model (P);
         return;
      end if;
      P.Text := P.Align_Off;
      while C /= Failed loop
         N := Ctx_Num_Stats (P, C) - 1;
         Set_Num_Stats (P, C, N);
         if N = 0 then
            Stats := Ctx_Stats (P, C);
            Single (C, Stats);
            Release_Unit (Stats);
         else
            Refresh (C, (N + 3) / 2, False);
         end if;
         C := Ctx_Suffix (P, C);
      end loop;
      while C /= P.Min_Context loop
         N := Ctx_Num_Stats (P, C);
         if N = 0 then
            Set_Freq (P, C + 2, (St_Freq (P, C + 2) + 1) / 2);
         else
            Set_Summ_Freq (P, C, Ctx_Summ_Freq (P, C) + 4);
            if Ctx_Summ_Freq (P, C) > 128 + 4 * N then
               Refresh (C, N / 2 + 1, True);
            end if;
         end if;
         C := Ctx_Suffix (P, C);
      end loop;
      if Used_Memory < Natural (P.Size) / 2 then
         Restart_Model (P);
         return;
      end if;
      while Ctx_Suffix (P, C) /= 0 loop
         C := Ctx_Suffix (P, C);
      end loop;
      loop
         C := Prune (C, 0);
         Expand_Text;
         exit when Used_Memory <= 3 * (Natural (P.Size) / 4);
      end loop;
      P.Glue_Count := 0;
      P.Order_Fall := P.Max_Order;
      P.Min_Context := C;
      P.Max_Context := C;
   end Restore;

   procedure Update_Model (P : in out Model) is
      Sym : constant Byte := St_Symbol (P, P.Found_State);
      F : constant Natural := St_Freq (P, P.Found_State);
      Min_Succ : Natural := St_Successor (P, P.Found_State);
      C : Natural := Ctx_Suffix (P, P.Min_Context);
      Prior : Natural := 0;
      S, Max_Succ, NS, NS1, Old, New_Ptr, Units, Index, Sum, CF, SF, Den : Natural;
   begin
      if F < Max_Freq / 4 and then C /= 0 then
         Prior := Find (P, C, Sym);
         if Ctx_Num_Stats (P, C) = 0 then
            if St_Freq (P, Prior) < 32 then
               Set_Freq (P, Prior, St_Freq (P, Prior) + 1);
            end if;
         else
            if Prior /= Ctx_Stats (P, C) and then St_Freq (P, Prior) >= St_Freq (P, Prior - 6) then
               Swap_States (P, Prior, Prior - 6);
               Prior := Prior - 6;
            end if;
            if St_Freq (P, Prior) < Max_Freq - 9 then
               Increase (P, C, Prior, 2);
            end if;
         end if;
      end if;
      C := P.Max_Context;
      if P.Order_Fall = 0 and then Min_Succ /= 0 then
         Min_Succ := Create_Successors (P, True, Prior, P.Min_Context);
         Set_Successor (P, P.Found_State, Min_Succ);
         P.Min_Context := Min_Succ;
         P.Max_Context := Min_Succ;
         return;
      end if;
      P.Base (P.Text) := Sym;
      P.Text := P.Text + 1;
      if P.Text >= P.Units_Start then
         raise Pool_Full;
      end if;
      Max_Succ := P.Text;
      if Min_Succ = 0 then
         Min_Succ := Reduce_Order (P, Prior);
      elsif Min_Succ < P.Units_Start then
         Min_Succ := Create_Successors (P, False, Prior, P.Min_Context);
      end if;
      P.Order_Fall := P.Order_Fall - 1;
      if P.Order_Fall = 0 then
         Max_Succ := Min_Succ;
         P.Text := P.Text - Boolean'Pos (C /= P.Min_Context);
      end if;
      NS := Ctx_Num_Stats (P, P.Min_Context);
      Den := Ctx_Summ_Freq (P, P.Min_Context) - NS - F;
      while C /= P.Min_Context loop
         NS1 := Ctx_Num_Stats (P, C);
         if NS1 > 0 then
            if NS1 mod 2 = 1 then
               Units := (NS1 + 1) / 2;
               Index := U2I (P, Units);
               if Index /= U2I (P, Units + 1) then
                  New_Ptr := Alloc_Units (P, Index + 1);
                  if New_Ptr = 0 then
                     raise Pool_Full;
                  end if;
                  Old := Ctx_Stats (P, C);
                  P.Base (New_Ptr .. New_Ptr + U2B (Units) - 1) := P.Base (Old .. Old + U2B (Units) - 1);
                  Insert_Node (P, Old, Index);
                  Set_Stats (P, C, New_Ptr);
               end if;
            end if;
            Sum := Ctx_Summ_Freq (P, C) + Boolean'Pos (3 * NS1 + 1 < NS);
         else
            New_Ptr := Alloc_Units (P, 0);
            if New_Ptr = 0 then
               raise Pool_Full;
            end if;
            Copy_State (P, New_Ptr, C + 2);
            Set_Stats (P, C, New_Ptr);
            Sum := St_Freq (P, New_Ptr);
            Sum := (if Sum < Max_Freq / 4 - 1 then Sum * 2 else Max_Freq - 4);
            Set_Freq (P, New_Ptr, Sum);
            Sum := Sum + P.Init_Esc + Boolean'Pos (NS > 2);
         end if;
         S := Ctx_Stats (P, C) + 6 * (NS1 + 1);
         CF := 2 * (Sum + 6) * F;
         SF := Den + Sum;
         Set_Symbol (P, S, Sym);
         Set_Num_Stats (P, C, NS1 + 1);
         Set_Successor (P, S, Max_Succ);
         P.Base (C + 1) := P.Base (C + 1) or Flag (Sym);
         if CF < 6 * SF then
            CF := 1 + Boolean'Pos (CF > SF) + Boolean'Pos (CF >= 4 * SF);
            Sum := Sum + 4;
         else
            CF := 4 + Boolean'Pos (CF > 9 * SF) + Boolean'Pos (CF > 12 * SF) + Boolean'Pos (CF > 15 * SF);
            Sum := Sum + CF;
         end if;
         Set_Summ_Freq (P, C, Sum);
         Set_Freq (P, S, CF);
         C := Ctx_Suffix (P, C);
      end loop;
      P.Max_Context := Min_Succ;
      P.Min_Context := Min_Succ;
   exception
      when Pool_Full => Restore (P, C);
   end Update_Model;

   procedure Rescale (P : in out Model) is
      C : constant Natural := P.Min_Context;
      Start : constant Natural := Ctx_Stats (P, C);
      Old : constant Natural := Ctx_Num_Stats (P, C);
      N : Natural := Old;
      Add : constant Natural := Boolean'Pos (P.Order_Fall /= 0);
      Total : Natural := 0;
      Esc : Natural := Ctx_Summ_Freq (P, C);
      S : Natural := P.Found_State;
      F : Natural;
   begin
      while S > Start loop
         Swap_States (P, S, S - 6);
         S := S - 6;
      end loop;
      for I in 0 .. Old loop
         S := Start + I * 6;
         F := St_Freq (P, S);
         Esc := Esc - F;
         F := (F + Add + (if I = 0 then 4 else 0)) / 2;
         Total := Total + F;
         Set_Freq (P, S, F);
         while S > Start and then F > St_Freq (P, S - 6) loop
            Swap_States (P, S, S - 6);
            S := S - 6;
         end loop;
      end loop;
      while N > 0 and then St_Freq (P, Start + N * 6) = 0 loop
         N := N - 1;
         Esc := Esc + 1;
      end loop;
      Set_Num_Stats (P, C, N);
      if N = 0 then
         F := Natural'Min (Max_Freq / 3, (2 * St_Freq (P, Start) + Esc - 1) / Esc);
         P.Base (C + 1) := (P.Base (C + 1) and 16) + Flag (St_Symbol (P, Start));
         Copy_State (P, C + 2, Start);
         Set_Freq (P, C + 2, F);
         P.Found_State := C + 2;
         Insert_Node (P, Start, U2I (P, Old / 2 + 1));
      else
         if N / 2 /= Old / 2 then
            S := Shrink_Units (P, Start, Old / 2 + 1, N / 2 + 1);
            Set_Stats (P, C, S);
         end if;
         Set_Summ_Freq (P, C, Total + Esc - Esc / 2);
         P.Base (C + 1) := P.Base (C + 1) or 4;
         P.Found_State := Ctx_Stats (P, C);
      end if;
   end Rescale;

   procedure Found (P : in out Model; S : Natural; Escaped : Boolean) is
      C : constant Natural := P.Min_Context;
      F : constant Natural := St_Freq (P, S);
      Next : Natural;
   begin
      P.Found_State := S;
      if Ctx_Num_Stats (P, C) = 0 then
         P.Prev_Success := 1;
         P.Run_Length := P.Run_Length + 1;
         Set_Freq (P, S, F + Boolean'Pos (F < 196));
      else
         if Escaped then
            P.Run_Length := P.Init_RL;
         elsif S = Ctx_Stats (P, C) then
            P.Prev_Success := Boolean'Pos (2 * F >= Ctx_Summ_Freq (P, C));
            P.Run_Length := P.Run_Length + P.Prev_Success;
         else
            P.Prev_Success := 0;
         end if;
         Increase (P, C, S, 4);
         if Escaped or else S = Ctx_Stats (P, C) then
            if F + 4 > Max_Freq then
               Rescale (P);
            end if;
         elsif F + 4 > St_Freq (P, S - 6) then
            Swap_States (P, S, S - 6);
            P.Found_State := S - 6;
            if F + 4 > Max_Freq then
               Rescale (P);
            end if;
         end if;
      end if;
      Next := St_Successor (P, P.Found_State);
      if not Escaped and then P.Order_Fall = 0 and then Next >= P.Units_Start then
         P.Min_Context := Next;
         P.Max_Context := Next;
      else
         Update_Model (P);
      end if;
   end Found;

   package Models is new Heap_Objects (Model);
   package Bytes is new Ada.Containers.Vectors (Natural, Byte);
   function To_Array is new Heap_Bytes.Vector_To_Array (Bytes);
   Invalid : exception;

   procedure Stream
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Encoding : Boolean; Size : Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Model_Bytes : Natural := 256 * 1_048_576)
   is
      Owner : Models.Holder;
      P : Model renames Owner.Data.all;
      Pool : Heap_Bytes.Holder;
      Input, Output : Heap_Bytes.Holder;
      Low, Code : U32 := 0;
      Span : U32 := U32'Last;
      Cursor, Available, Used : Natural := 0;

      function More return Boolean is
      begin
         if Cursor = Available then
            Read (Input.Data.all, Available);
            if Available > Input.Data'Length then
               raise Invalid;
            end if;
            Cursor := 0;
         end if;
         return Cursor < Available;
      end More;

      function Take return Byte is
      begin
         if not More then
            raise Invalid;
         end if;
         Cursor := Cursor + 1;
         return Input.Data (Cursor);
      end Take;

      procedure Put (B : Byte) is
      begin
         Used := Used + 1;
         Output.Data (Used) := B;
         if Used = Output.Data'Length then
            Write (Output.Data.all);
            Used := 0;
         end if;
      end Put;

      procedure Transfer is
      begin
         if Encoding then
            Put (Byte (Shift_Right (Low, 24)));
         else
            Code := Shift_Left (Code, 8) or U32 (Take);
         end if;
         Low := Shift_Left (Low, 8);
      end Transfer;

      procedure Select_Range (Offset, Width : U32) is
      begin
         if Width = 0 then
            raise Invalid;
         end if;
         Low := Low + Offset;
         Code := Code - Offset;
         Span := Width;
         loop
            if (Low xor (Low + Span)) >= Top_Value then
               exit when Span >= 32768;
               Span := (0 - Low) and 32767;
            end if;
            Transfer;
            Span := Shift_Left (Span, 8);
         end loop;
      end Select_Range;

      function Symbol (Wanted : Integer) return Integer is
         Masked : array (Byte) of Boolean := [others => False];
         Escaped : Boolean := False;
         C : Natural := P.Min_Context;
         N : Natural := Ctx_Num_Stats (P, C);
         Num_Masked : Natural := 0;
         S, Total, Sum, F, Esc, Row, Col : Natural;
         Scale, Bound : U32;
         B : Byte;
         See : See_Type;
      begin
         loop
            if N = 0 then
               S := One_State (C);
               Row := P.NS2Indx (St_Freq (P, S) - 1);
               Col := P.Prev_Success + (if P.Run_Length < 0 then 32 else 0)
                 + P.NS2BSIndx (Ctx_Num_Stats (P, Ctx_Suffix (P, C))) + Natural (P.Base (C + 1));
               F := Natural (P.Bin_Summ (Row, Col));
               Bound := Shift_Right (Span, 14) * U32 (F);
               F := F - (F + 32) / 128;
               B := St_Symbol (P, S);
               if (if Encoding then Wanted = Natural (B) else Code < Bound) then
                  P.Bin_Summ (Row, Col) := U16 (F + 128);
                  Select_Range (0, Bound);
                  Found (P, S, False);
                  return Natural (B);
               end if;
               P.Bin_Summ (Row, Col) := U16 (F);
               P.Init_Esc := K_Exp_Escape (F / 1024);
               Select_Range (Bound, (Span and 16#FFFF_C000#) - Bound);
               Masked (B) := True;
            else
               S := Ctx_Stats (P, C);
               Row := 0;
               Col := 0;
               if not Escaped then
                  Total := Ctx_Summ_Freq (P, C);
               else
                  Esc := 1;
                  if N /= 255 then
                     Row := P.NS2Indx (N + 2) - 3;
                     Col := Boolean'Pos (Ctx_Summ_Freq (P, C) > 11 * (N + 1))
                       + 2 * Boolean'Pos (2 * N < Ctx_Num_Stats (P, Ctx_Suffix (P, C)) + Num_Masked)
                       + Natural (P.Base (C + 1));
                     See := P.See (Row, Col);
                     Esc := Natural (Shift_Right (See.Summ, Natural (See.Shift)));
                     See.Summ := See.Summ - U16 (Esc);
                     Esc := Natural'Max (1, Esc);
                  end if;
                  Total := Esc;
                  for I in 0 .. N loop
                     if not Masked (St_Symbol (P, S + I * 6)) then
                        Total := Total + St_Freq (P, S + I * 6);
                     end if;
                  end loop;
               end if;
               Scale := Span / U32'Min (Span, U32 (Total));
               Sum := 0;
               for I in 0 .. N loop
                  B := St_Symbol (P, S);
                  if not Masked (B) then
                     F := St_Freq (P, S);
                     if (if Encoding then Wanted = Natural (B) else Code < Scale * U32 (Sum + F)) then
                        Select_Range (Scale * U32 (Sum), Scale * U32 (F));
                        if Escaped and then N /= 255 then
                           if See.Shift < Period_Bits then
                              See.Count := See.Count - 1;
                              if See.Count = 0 then
                                 See.Summ := See.Summ * 2;
                                 See.Count := 3 * 2 ** Natural (See.Shift);
                                 See.Shift := See.Shift + 1;
                              end if;
                           end if;
                           P.See (Row, Col) := See;
                        end if;
                        Found (P, S, Escaped);
                        return Natural (B);
                     end if;
                     Sum := Sum + F;
                     Masked (B) := True;
                  end if;
                  S := S + 6;
               end loop;
               if Escaped and then N /= 255 then
                  See.Summ := See.Summ + U16 (Total);
                  P.See (Row, Col) := See;
               end if;
               if not Encoding and then Code / Scale >= U32 (Total) then
                  raise Invalid;
               end if;
               Select_Range (Scale * U32 (Sum), Scale * (U32'Min (Span, U32 (Total)) - U32 (Sum)));
            end if;
            P.Prev_Success := 0;
            Escaped := True;
            Num_Masked := N;
            loop
               P.Order_Fall := P.Order_Fall + 1;
               C := Ctx_Suffix (P, C);
               if C = 0 then
                  return -1;
               end if;
               N := Ctx_Num_Stats (P, C);
               exit when N /= Num_Masked;
            end loop;
            P.Min_Context := C;
         end loop;
      end Symbol;

      Header : Natural := 5 + 7 * 16;
      Value : Integer;
   begin
      Status := Invalid_Block_Type;
      Heap_Bytes.Allocate (Input, 32_768);
      Heap_Bytes.Allocate (Output, 32_768);
      if Encoding then
         Put (Byte (Header));
         Put (0);
      else
         Header := Natural (Take);
         Header := Header + 256 * Natural (Take);
         if Header >= 8192 or else Header mod 16 = 0 then
            Status := Unsupported_Method;
            return;
         end if;
         for I in 1 .. 4 loop
            Transfer;
         end loop;
         if Code = U32'Last then
            raise Invalid;
         end if;
      end if;
      P.Cut_Off := Header >= 4096;
      P.Size := U32 (Header / 16 mod 256 + 1) * 1_048_576;
      if Natural (P.Size) > Max_Model_Bytes then
         Status := Insufficient_Memory;
         return;
      end if;
      P.Align_Off := 4;
      Heap_Bytes.Allocate (Pool, Natural (P.Size) + 4);
      P.Base := Pool.Data;
      Construct (P);
      P.Max_Order := Header mod 16 + 1;
      Restart_Model (P);
      if Encoding then
         while More loop
            Value := Symbol (Natural (Take));
            if Value < 0 then
               raise Invalid;
            end if;
         end loop;
         Value := Symbol (-1);
         for I in 1 .. 4 loop
            Transfer;
         end loop;
      else
         for I in Unsigned_64 range 1 .. Size loop
            Value := Symbol (-1);
            if Value < 0 then
               raise Invalid;
            end if;
            Put (Byte (Value));
         end loop;
         if Symbol (-1) /= -1 or else Code /= 0 or else More then
            raise Invalid;
         end if;
      end if;
      if Used > 0 then
         Write (Output.Data (1 .. Used));
      end if;
      Status := Ok;
   exception
      when Invalid | Constraint_Error => Status := Invalid_Block_Type;
      when Storage_Error => Status := Insufficient_Memory;
   end Stream;

   function Process (Data : Byte_Array; Encoding : Boolean; Size : Natural; Status : out Status_Code)
     return Byte_Array
   is
      Out_Data : Bytes.Vector;
      Cursor : Natural := Data'First;
      procedure Read (B : out Byte_Array; Count : out Natural) is
      begin
         Count := Natural'Min (B'Length, Data'Last - Cursor + 1);
         B (B'First .. B'First + Count - 1) := Data (Cursor .. Cursor + Count - 1);
         Cursor := Cursor + Count;
      end Read;
      procedure Write (B : Byte_Array) is
      begin
         for Item of B loop
            Out_Data.Append (Item);
         end loop;
      end Write;
   begin
      Stream (Read'Access, Write'Access, Encoding, Unsigned_64 (Size), Status);
      return (if Status = Ok then To_Array (Out_Data) else []);
   end Process;

   function Compress (Plain : Byte_Array) return Byte_Array is
      Status : Status_Code;
      Image : constant Byte_Array := Process (Plain, True, 0, Status);
   begin
      if Status = Insufficient_Memory then
         raise Storage_Error;
      elsif Status /= Ok then
         raise Constraint_Error;
      end if;
      return Image;
   end Compress;

   function Decompress (Input : Byte_Array; Size : Natural; Status : out Status_Code) return Byte_Array is
     (Process (Input, False, Size, Status));
end Zlib.PPMd8;
