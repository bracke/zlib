with Ada.Tags;
with Ada.Unchecked_Deallocation;
with Zlib.Zstd_Decoder;
with Zlib.Zstd_Limits;
with Zlib.Zstd_Encoder;

package body Zlib.Zstd_Filters is
   Block_Size : constant := 131_072;
   type Session (Mode : Zstd_Mode) is new Zstd_Context with record
      Taken, Sent, Pending, Start : Natural := 0;
      Target : Byte_Array (1 .. Block_Size + 7);
      case Mode is
         when Zstd_Encode =>
            Encoder : Zstd_Encoder.State;
         when Zstd_Decode =>
            Decoder : Zstd_Decoder.State;
            Hash_On_Drain : aliased Boolean := False;
            Source : Byte_Array (1 .. Block_Size + 4);
      end case;
   end record;

   procedure Free is new Ada.Unchecked_Deallocation (Zstd_Context'Class, Zstd_Context_Access);

   type Session_Access is access all Session;

   --  Zstd_Init only allocates Session. Compare the exact tag instead of
   --  walking the type hierarchy for each transfer and end-of-stream query.
   function Current (Context : not null Zstd_Context_Access) return not null Session_Access with Inline_Always;
   function Current (Context : not null Zstd_Context_Access) return not null Session_Access is
      use type Ada.Tags.Tag;
      pragma Suppress (Tag_Check);
   begin
      if Context.all'Tag /= Session'Tag then
         raise Program_Error with "invalid Zstandard filter context";
      end if;
      return Session (Context.all)'Access;
   end Current;

   procedure Clear_View (Filter : in out Zstd_Filter) is
   begin
      Filter.History := null;
      Filter.Next := 0;
      Filter.Stop := 0;
   end Clear_View;

   procedure Queue (S : in out Session; Bytes : Byte_Array) is
   begin
      S.Target (1 .. Bytes'Length) := Bytes;
      S.Pending := Bytes'Length;
   end Queue;

   procedure Zstd_Init
     (Filter : in out Zstd_Filter;
      Mode : Zstd_Mode;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>))
   is
      Status : Status_Code;
   begin
      Clear_View (Filter);
      Filter.Phase := Filter_Active;
      Free (Filter.Context);
      declare
         use type Interfaces.Unsigned_64;
      begin
         if Options.Max_Memory_Bytes < (if Mode = Zstd_Encode then Zstd_Limits.Encoder (Options)
                                       else Zstd_Limits.Decoder (Max_Window_Bytes))
         then
            raise Zlib_Error with Insufficient_Memory'Image;
         end if;
      end;
      Filter.Context := new Session (Mode);
      declare
         S : Session renames Current (Filter.Context).all;
      begin
         case Mode is
            when Zstd_Encode =>
               --  A filter keeps one strategy for its whole lifetime.
               Zstd_Encoder.Reserve
                 (S.Encoder, 2 ** Options.Window_Log,
                  Options.Strategy = Zstd_Optimal or else (Options.Strategy = Zstd_Auto and then Level >= 16),
                  Two_Pass => Level >= 19, Large_Index => Level >= 11);
               Zstd_Encoder.Initialize (S.Encoder, Level, Dictionary, Status, Options);
               if Status = Ok then
                  Queue (S, Zstd_Encoder.Header (S.Encoder));
               end if;
            when Zstd_Decode =>
               Zstd_Decoder.Prepare (S.Decoder, Max_Window_Bytes);
               Zstd_Decoder.Initialize (S.Decoder, Max_Window_Bytes, Max_Output_Bytes, Dictionary, Status, Options);
         end case;
      end;
      if Status /= Ok then
         raise Zlib_Error with Status'Image;
      end if;
   exception
      when others =>
         Free (Filter.Context);
         raise;
   end Zstd_Init;

   procedure Drain (S : in out Session; Part : out Byte_Array) with Inline_Always;
   procedure Drain (S : in out Session; Part : out Byte_Array) is
      Count : constant Positive := Part'Length;
   begin
      --  Avoid a variable-length slice copy on every single-byte drain.
      if S.Mode = Zstd_Decode and then S.Hash_On_Drain then
         Zstd_Decoder.Drain_Checked (S.Decoder, S.Start + S.Sent, Part);
      elsif Count = 1 then
         Part (Part'First) :=
           (if S.Start = 0 then S.Target (S.Sent + 1)
            else Zstd_Decoder.History (S.Decoder) (S.Start + S.Sent));
      elsif S.Start = 0 then
         Part := S.Target (S.Sent + 1 .. S.Sent + Count);
      else
         Part := Zstd_Decoder.History (S.Decoder) (S.Start + S.Sent .. S.Start + S.Sent + Count - 1);
      end if;
      S.Sent := S.Sent + Count;
   end Drain;

   procedure Transfer
     (Filter : in out Zstd_Filter; S : in out Session;
      Input : Byte_Array; Consumed : in out Natural;
      Output : out Byte_Array; Produced : in out Natural; Flush : Flush_Mode)
   is
      --  Short drains return from Zstd_Translate without setting up this loop.
      pragma No_Inline (Transfer);
      Status : Status_Code := Ok;
      Need, Take : Natural;
   begin
      --  A fragment that cannot complete the current field needs no decoder
      --  step. Finish must still check for truncation, even with no input.
      if S.Pending = 0 and then S.Mode = Zstd_Decode and then Flush = No_Flush
        and then Output'Length > 0 and then Input'Length < Zstd_Decoder.Needed (S.Decoder) - S.Taken
      then
         if Input'Length = 1 then
            S.Source (S.Taken + 1) := Input (Input'First);
         else
            S.Source (S.Taken + 1 .. S.Taken + Input'Length) := Input;
         end if;
         S.Taken := S.Taken + Input'Length;
         Consumed := Input'Length;
         return;
      end if;
      loop
         --  Never consume another field until its predecessor has drained.
         Take := Natural'Min (S.Pending - S.Sent, Output'Length - Produced);
         if Take > 0 then
            Drain (S, Output (Output'First + Produced .. Output'First + (Produced + Take - 1)));
            Produced := Produced + Take;
         end if;
         exit when S.Sent < S.Pending;
         S.Sent := 0;
         S.Pending := 0;
         if Filter.Phase = Filter_Draining then
            Filter.Phase := Filter_Ended;
            return;
         end if;
         exit when Produced = Output'Length;
         Need := (if S.Mode = Zstd_Encode then Block_Size else Zstd_Decoder.Needed (S.Decoder));
         Take := Natural'Min (Input'Length - Consumed, Need - S.Taken);
         if Take > 0 then
            declare
               Part : Byte_Array renames Input (Input'First + Consumed .. Input'First + (Consumed + Take - 1));
            begin
               if S.Mode = Zstd_Encode then
                  Zstd_Encoder.Append (S.Encoder, S.Taken, Part);
               elsif Take = 1 and then Need > 1 then
                  S.Source (S.Taken + 1) := Part (Part'First);
               elsif Take < Need then
                  S.Source (S.Taken + 1 .. S.Taken + Take) := Part;
               end if;
            end;
            S.Taken := S.Taken + Take;
            Consumed := Consumed + Take;
         end if;
         case S.Mode is
            when Zstd_Encode =>
               exit when S.Taken < Need and then Flush = No_Flush;
               if S.Taken = 0 and then Flush /= Finish then
                  if Flush = Full_Flush then
                     Zstd_Encoder.Forget_History (S.Encoder);
                  end if;
                  return;
               end if;
               declare
                  Request : constant Flush_Mode := (if Consumed = Input'Length then Flush else No_Flush);
               begin
                  Zstd_Encoder.Encode_Buffer
                    (S.Encoder, S.Taken, Request, S.Target, S.Pending, Status);
                  if Request = Finish then
                     Filter.Phase := Filter_Draining;
                  end if;
               end;
            when Zstd_Decode =>
               if S.Taken < Need then
                  if Flush = Finish then
                     if S.Taken /= 0 or else not Zstd_Decoder.Complete (S.Decoder) then
                        raise Zlib_Error with "truncated Zstandard stream";
                     end if;
                     Filter.Phase := Filter_Ended;
                  end if;
                  return;
               end if;
               if Take = Need and then Take > 0 then
                  Zstd_Decoder.Output_Step
                    (S.Decoder, Input (Input'First + (Consumed - Take) .. Input'First + (Consumed - 1)),
                     S.Target, Output, Produced, S.Start, S.Pending, Status, S.Hash_On_Drain'Access);
               else
                  Zstd_Decoder.Output_Step
                    (S.Decoder, S.Source (1 .. S.Taken), S.Target, Output, Produced,
                     S.Start, S.Pending, Status, S.Hash_On_Drain'Access);
               end if;
         end case;
         S.Taken := 0;
         if Status /= Ok then
            raise Zlib_Error with Status'Image;
         end if;
      end loop;
   exception
      when Status_Error =>
         raise;
      when others =>
         Filter.Phase := Filter_Failed;
         raise;
   end Transfer;

   procedure Zstd_Translate
     (Filter : in out Zstd_Filter;
      Input : Byte_Array;
      Consumed : out Natural;
      Output : out Byte_Array;
      Produced : out Natural;
      Flush : Flush_Mode := No_Flush)
   is
   begin
      Consumed := 0;
      Produced := 0;
      if Filter.Context = null then
         raise Status_Error with "closed Zstandard stream";
      end if;
      declare
         S : Session renames Current (Filter.Context).all;
      begin
         if Filter.History /= null then
            --  Account for the bytes returned by inline calls before
            --  permitting the decoder to reuse its history.
            S.Sent := Filter.Next - S.Start;
            Clear_View (Filter);
         elsif Filter.Phase = Filter_Active and then S.Pending - S.Sent > Output'Length then
            --  Encoded data and fallback blocks use the session buffer.
            if Output'Length > 0 then
               Drain (S, Output);
               Produced := Output'Length;
            end if;
            return;
         end if;
         if Filter.Phase in Filter_Ended | Filter_Failed
           or else (Filter.Phase = Filter_Draining and then Input'Length /= 0)
         then
            raise Status_Error with "Zstandard stream no longer accepts input";
         end if;
         Transfer (Filter, S, Input, Consumed, Output, Produced, Flush);
         --  A nonzero Start comes only from Output_Step. The filter
         --  owns this buffer and no decoder step runs until it drains.
         --  An inline copy bypasses Drain, so publish the history
         --  view only when the checksum already covers this block.
         if S.Start > 0 and then S.Pending > S.Sent and then not S.Hash_On_Drain then
            Filter.History := Zstd_Decoder.History (S.Decoder);
            Filter.Next := S.Start + S.Sent;
            Filter.Stop := S.Start + S.Pending;
         end if;
      end;
   end Zstd_Translate;

   procedure Zstd_Close
     (Filter : in out Zstd_Filter;
      Ignore_Error : Boolean := False)
   is
      Open : constant Boolean := Filter.Context /= null;
      Finished : constant Boolean := Zstd_Stream_End (Filter);
   begin
      Clear_View (Filter);
      Filter.Phase := Filter_Active;
      Free (Filter.Context);
      if not Ignore_Error then
         if not Open then
            raise Status_Error;
         elsif not Finished then
            raise Zlib_Error;
         end if;
      end if;
   end Zstd_Close;
end Zlib.Zstd_Filters;
