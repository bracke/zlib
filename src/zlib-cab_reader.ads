--  Support level: private internal implementation.
--
--  Microsoft Cabinet reader for multi-block Store, MSZIP, Quantum and
--  LZX folders in a single cabinet or an explicitly ordered cabinet set.
package Zlib.Cab_Reader is

   function List_Entries
     (Volume_Paths : Text_Array;
      Status        : out Status_Code; Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array;

   procedure Extract_Entry
     (Volume_Paths : Text_Array; Entry_Name : String;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Limits : Archive_Limits := (others => <>));

   function Extract_Entry
     (Volume_Paths : Text_Array;
      Entry_Name    : String;
      Status        : out Status_Code; Limits : Archive_Limits := (others => <>)) return Byte_Array;

   function List_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array;

   function Extract_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array;

end Zlib.Cab_Reader;
