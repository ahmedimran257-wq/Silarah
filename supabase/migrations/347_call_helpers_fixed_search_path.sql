-- Security advisor "function_search_path_mutable" (29 Nov 2026): four pure
-- voice-call helper functions had no fixed search_path. They use only
-- built-in operators and functions, which are always found in pg_catalog,
-- so an empty search_path changes nothing about what they return.

ALTER FUNCTION private.call_is_uuid(text) SET search_path = '';
ALTER FUNCTION private.call_missed_for_callee(text, text) SET search_path = '';
ALTER FUNCTION private.call_version_at_least(text, text) SET search_path = '';
ALTER FUNCTION private.call_outcome_for(uuid, uuid, text, integer, text, boolean) SET search_path = '';
