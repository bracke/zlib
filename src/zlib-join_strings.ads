--  Support level: private internal implementation.
--  Build path strings directly in the returned storage. In particular,
--  avoid a path-sized temporary on the task stack during error handling.
private function Zlib.Join_Strings (Left, Right : String) return String with No_Inline;
