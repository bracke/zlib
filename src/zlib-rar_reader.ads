with Interfaces;
--  Support level: private internal implementation.
--
--  File-backed RAR 4.x and RAR5 catalogue and extraction. The decoder
--  replays earlier solid members and sends the requested bytes to a consumer.
package Zlib.Rar_Reader is

   function List_Entries
     (Volume_Paths : Text_Array;
      Status       : out Status_Code; Password : String := "";
      Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array;

   procedure Extract_Entry
     (Volume_Paths : Text_Array;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code; Password : String := "";
      Max_Temporary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Limits : Archive_Limits := (others => <>);
      Allow_Unverified : Boolean := False);

end Zlib.Rar_Reader;
