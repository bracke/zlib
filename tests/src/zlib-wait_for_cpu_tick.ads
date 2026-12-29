--  Test-only cancellation probe. Consume a measurable amount of thread CPU
--  time without asking the decoder to cancel.
function Zlib.Wait_For_CPU_Tick return Boolean;
