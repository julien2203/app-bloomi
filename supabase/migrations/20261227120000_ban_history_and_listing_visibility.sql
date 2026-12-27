-- Ban : masquer vraiment les annonces, et garder un historique des bans / débans.

-- ---------------------------------------------------------------------------
-- Visibilité des annonces : l'ancienne policy « published » ouvrait tout le catalogue
-- et annulait le filtre is_user_banned.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Order participants can view ordered listings" ON public.listings;
CREATE POLICY "Order participants can view ordered listings"
  ON public.listings
  FOR SELECT
  USING (
    seller_id = auth.uid()
    OR EXISTS (
      SELECT 1
      FROM public.orders o
      WHERE o.listing_id = listings.id
        AND (o.buyer_id = auth.uid() OR o.seller_id = auth.uid())
    )
  );

DROP POLICY IF EXISTS "Photos of published listings are viewable by everyone" ON public.listing_photos;
CREATE POLICY "Photos of published listings are viewable by everyone"
  ON public.listing_photos
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1
      FROM public.listings
      WHERE listings.id = listing_photos.listing_id
        AND (
          (
            listings.status IN ('published', 'reserved', 'sold')
            AND NOT public.is_user_banned(listings.seller_id)
          )
          OR listings.seller_id = auth.uid()
        )
    )
  );

DROP POLICY IF EXISTS "Order participants can view ordered listing photos" ON public.listing_photos;
CREATE POLICY "Order participants can view ordered listing photos"
  ON public.listing_photos
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1
      FROM public.listings l
      WHERE l.id = listing_photos.listing_id
        AND l.seller_id = auth.uid()
    )
    OR EXISTS (
      SELECT 1
      FROM public.orders o
      WHERE o.listing_id = listing_photos.listing_id
        AND (o.buyer_id = auth.uid() OR o.seller_id = auth.uid())
    )
  );

-- ---------------------------------------------------------------------------
-- Historique
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.user_ban_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  action text NOT NULL CHECK (action IN ('banned', 'unbanned')),
  banned_until timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS user_ban_events_created_at_idx
  ON public.user_ban_events (created_at DESC);

CREATE INDEX IF NOT EXISTS user_ban_events_user_id_idx
  ON public.user_ban_events (user_id, created_at DESC);

ALTER TABLE public.user_ban_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.user_ban_events FROM PUBLIC;
REVOKE ALL ON TABLE public.user_ban_events FROM anon;
REVOKE ALL ON TABLE public.user_ban_events FROM authenticated;
GRANT SELECT, INSERT ON TABLE public.user_ban_events TO service_role;

COMMENT ON TABLE public.user_ban_events IS
  'Historique des bans et débans Auth (banned_until).';

CREATE OR REPLACE FUNCTION public.log_auth_user_ban_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  was_banned boolean := OLD.banned_until IS NOT NULL AND OLD.banned_until > now();
  is_banned boolean := NEW.banned_until IS NOT NULL AND NEW.banned_until > now();
BEGIN
  IF was_banned = is_banned THEN
    RETURN NEW;
  END IF;

  INSERT INTO public.user_ban_events (user_id, action, banned_until)
  VALUES (
    NEW.id,
    CASE WHEN is_banned THEN 'banned' ELSE 'unbanned' END,
    NEW.banned_until
  );

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.log_auth_user_ban_change() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_log_auth_user_ban_change ON auth.users;
CREATE TRIGGER trg_log_auth_user_ban_change
  AFTER UPDATE OF banned_until ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.log_auth_user_ban_change();

INSERT INTO public.user_ban_events (user_id, action, banned_until, created_at)
SELECT
  u.id,
  'banned',
  u.banned_until,
  COALESCE(u.updated_at, now())
FROM auth.users u
WHERE u.banned_until IS NOT NULL
  AND u.banned_until > now()
  AND NOT EXISTS (
    SELECT 1
    FROM public.user_ban_events e
    WHERE e.user_id = u.id
      AND e.action = 'banned'
  );

CREATE OR REPLACE FUNCTION public.current_banned_user_ids()
RETURNS SETOF uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT u.id
  FROM auth.users u
  WHERE u.banned_until IS NOT NULL
    AND u.banned_until > now();
$$;

REVOKE ALL ON FUNCTION public.current_banned_user_ids() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.current_banned_user_ids() TO service_role;
