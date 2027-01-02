--  Support level: private internal implementation.
--
--  File-system orchestration for single-entry 7z extraction. Archive decoding
--  and raw file IO remain supplied by the root body through callbacks.

package Zlib.Seven_Zip_File_Extraction is

   function Extract_Metadata
     (Archive_Image  : Byte_Array;
      Entry_Name     : String;
      Extract_Entry  : not null access function
        (Archive      : Byte_Array;
         Entry_Name   : String;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status         : out Status_Code) return Seven_Zip_Entry_Metadata;
   --  Extract Entry_Name metadata without writing the entry payload.

   --  The Extract_Entry callbacks below decode one member from the archive
   --  file. An empty Target only checks the member. Otherwise regular files
   --  and links are written to Target, and Published is set; Relative is the
   --  path below the destination that a link must stay within. Directories
   --  and empty files are left to the caller.

   procedure Extract_File
     (Output_Path   : String;
      Entry_Name    : String;
      Write_File    : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Extract_Entry : not null access function
        (Entry_Name   : String;
         Target       : String;
         Relative     : String;
         Published    : out Boolean;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status        : out Status_Code);
   --  Check Entry_Name, then write it to Output_Path and restore metadata.

   procedure Extract_Files
     (Output_Dir    : String;
      Entry_Names   : Text_Array;
      Write_File    : not null access procedure
        (Path : String; Data : Byte_Array; Status : out Status_Code);
      Extract_Entry : not null access function
        (Entry_Name   : String;
         Target       : String;
         Relative     : String;
         Published    : out Boolean;
         Status       : out Status_Code;
         Is_Directory : out Boolean;
         Metadata     : out Seven_Zip_Entry_Metadata) return Byte_Array;
      Status        : out Status_Code);
   --  Check all selected entries before writing any of them below Output_Dir.

end Zlib.Seven_Zip_File_Extraction;
