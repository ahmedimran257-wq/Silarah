-- Keep the existing text RPC and readable stored values for installed clients.
-- Never interpret member input as a template language or render substitutions.
CREATE FUNCTION private.is_interest_note(p_text text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT p_text IS NULL OR p_text COLLATE "C" IN (
    'Assalamu alaikum. I liked your profile.',
    'It seems we share similar values.',
    'Would you like to talk about our plans for the future?',
    'Could our families speak when you feel ready?'
  );
$$;
REVOKE ALL ON FUNCTION private.is_interest_note(text) FROM PUBLIC, anon, authenticated, service_role;

-- Preserve the live relationship, standing, access, chat-safety and quota checks.
-- Reject custom text before it can trigger a notification or spend a credit.
DO $patch$
DECLARE
  src text := pg_get_functiondef('public.send_interest(uuid,text)'::regprocedure);
  anchor text := 'IF v_note IS NOT NULL THEN';
BEGIN
  IF array_length(string_to_array(src,anchor),1) <> 2 THEN
    RAISE EXCEPTION 'unexpected send_interest definition';
  END IF;
  EXECUTE replace(src,anchor,$q$IF NOT private.is_interest_note(v_note) THEN
    RAISE EXCEPTION 'interest_note_blocked' USING ERRCODE='P0001';
  END IF;
  IF v_note IS NOT NULL THEN$q$);
END;
$patch$;

-- Defense in depth for future write paths. Do not rewrite history or interrupt
-- accept, withdrawal, deletion or expiry of an existing free-text interest.
CREATE FUNCTION private.guard_interest_note() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF TG_OP='UPDATE' AND NEW.note IS NOT DISTINCT FROM OLD.note THEN RETURN NEW; END IF;
  IF NOT private.is_interest_note(NEW.note) THEN
    RAISE EXCEPTION 'interest_note_blocked' USING ERRCODE='P0001';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.guard_interest_note() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER trg_interest_note_preset BEFORE INSERT OR UPDATE OF note ON public.interests
FOR EACH ROW EXECUTE FUNCTION private.guard_interest_note();
