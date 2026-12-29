-- A badge belongs to one reviewed, live main photo. A maintenance write
-- mentioning a column, a secondary photo or disposal of an old upload is
-- not a replacement of that photo. Never grant or restore a badge here.
CREATE OR REPLACE FUNCTION private.pause_photo_verification_on_primary_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  old_owner uuid;
  new_owner uuid;
BEGIN
  IF TG_OP <> 'INSERT' AND OLD.order_index = 0 AND OLD.status = 'active'
      AND OLD.admin_approved AND OLD.nsfw_cleared THEN
    old_owner := OLD.profile_id;
  END IF;
  IF TG_OP <> 'DELETE' AND NEW.order_index = 0 AND NEW.status = 'active'
      AND NEW.admin_approved AND NEW.nsfw_cleared THEN
    new_owner := NEW.profile_id;
  END IF;

  IF (old_owner IS NOT NULL OR new_owner IS NOT NULL) AND NOT (
    TG_OP = 'UPDATE' AND old_owner IS NOT DISTINCT FROM new_owner
    AND OLD.id IS NOT DISTINCT FROM NEW.id
    AND OLD.storage_path IS NOT DISTINCT FROM NEW.storage_path
  ) THEN
    UPDATE public.profiles p
    SET photo_verification_paused_at = now(),
        photo_verification_pause_reason = 'primary_photo_changed',
        has_verification_badge = false,
        verification_status = 'unverified',
        verified_at = NULL,
        is_verified = false
    WHERE p.id IN (old_owner, new_owner)
      AND p.photo_verified_at IS NOT NULL
      AND p.photo_verification_paused_at IS NULL;
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION private.pause_photo_verification_on_primary_change()
  FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS trg_pause_photo_verification_on_primary_change ON public.photos;
CREATE TRIGGER trg_pause_photo_verification_on_primary_change
AFTER INSERT OR DELETE OR UPDATE OF id, profile_id, status, order_index,
  admin_approved, nsfw_cleared, storage_path ON public.photos
FOR EACH ROW EXECUTE FUNCTION private.pause_photo_verification_on_primary_change();
