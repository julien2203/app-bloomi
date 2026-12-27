-- Le ban Auth (banned_until) n'empêche pas PostgREST d'accepter un JWT encore valide.
-- Ces gardes bloquent immédiatement messages, nouveaux fils et annonces.

CREATE OR REPLACE FUNCTION public.is_user_banned(p_uid uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM auth.users u
    WHERE u.id = p_uid
      AND u.banned_until IS NOT NULL
      AND u.banned_until > now()
  );
$$;

REVOKE ALL ON FUNCTION public.is_user_banned(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_user_banned(uuid) TO authenticated, anon, service_role;

CREATE OR REPLACE FUNCTION public.enforce_banned_user_messages()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.sender_id IS NOT NULL AND public.is_user_banned(NEW.sender_id) THEN
    RAISE EXCEPTION 'BLOOMI_USER_BANNED'
      USING ERRCODE = 'P0001',
            HINT = 'This account is banned.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_enforce_banned_user_messages ON public.messages;
CREATE TRIGGER trg_enforce_banned_user_messages
  BEFORE INSERT ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_banned_user_messages();

CREATE OR REPLACE FUNCTION public.enforce_banned_user_threads()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public.is_user_banned(NEW.buyer_id) OR public.is_user_banned(NEW.seller_id) THEN
    RAISE EXCEPTION 'BLOOMI_USER_BANNED'
      USING ERRCODE = 'P0001',
            HINT = 'This account is banned.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_enforce_banned_user_threads ON public.threads;
CREATE TRIGGER trg_enforce_banned_user_threads
  BEFORE INSERT ON public.threads
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_banned_user_threads();

CREATE OR REPLACE FUNCTION public.enforce_banned_user_listings()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public.is_user_banned(NEW.seller_id) THEN
    RAISE EXCEPTION 'BLOOMI_USER_BANNED'
      USING ERRCODE = 'P0001',
            HINT = 'This account is banned.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_enforce_banned_user_listings ON public.listings;
CREATE TRIGGER trg_enforce_banned_user_listings
  BEFORE INSERT OR UPDATE ON public.listings
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_banned_user_listings();

DROP POLICY IF EXISTS "Published listings are viewable by everyone" ON public.listings;
CREATE POLICY "Published listings are viewable by everyone"
  ON public.listings
  FOR SELECT
  USING (
    (
      status IN ('published', 'reserved', 'sold')
      AND NOT public.is_user_banned(seller_id)
    )
    OR seller_id = auth.uid()
  );

-- Contournement du filtre téléphone : demander d'écrire le numéro en lettres.
CREATE OR REPLACE FUNCTION public.message_blocked_contact_kind(p_body text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
  IF p_body IS NULL OR btrim(p_body) = '' THEN
    RETURN NULL;
  END IF;

  IF p_body LIKE '@@bloomi:%' THEN
    RETURN NULL;
  END IF;

  IF p_body ~* '(https?://|www\.)[^\s]+' THEN
    RETURN 'url';
  END IF;

  IF p_body ~* '\m(whats?[[:space:]]*app|whatsapp|telegram|signal|snapchat|w\.?[[:space:]]*a\.?)\M' THEN
    RETURN 'external_contact';
  END IF;

  IF p_body ~* '(num[eé]ro|natel).{0,48}(lettre|lettres|chiffre|chiffres)'
     OR p_body ~* '(lettre|lettres|chiffre|chiffres).{0,32}(num[eé]ro|natel)'
     OR p_body ~* '(number|numero).{0,40}(letter|letters|digit|digits)'
     OR p_body ~* '(letter|letters).{0,24}(number|numero)' THEN
    RETURN 'external_contact';
  END IF;

  IF p_body ~* '\m[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\M' THEN
    RETURN 'email';
  END IF;

  IF p_body ~* '(\+|00)?(41|33|49|39)[[:space:]./\-]?([[:digit:][:space:]./\-()]){8,14}' THEN
    RETURN 'phone';
  END IF;
  IF p_body ~* '\m0[1-9]([[:space:]./\-]?[[:digit:]]){8,10}\M' THEN
    RETURN 'phone';
  END IF;

  IF p_body ~* '\m(rue|avenue|av\.?|chemin|route|boulevard|bd\.?|place|impasse|all[eé]e|quai|strasse|str\.?|weg|gasse|via|viale)[[:space:]]+[A-Za-zÀ-ÿ0-9''’.\-[:space:]]{2,40}[[:space:]]+[[:digit:]]{1,4}\M' THEN
    RETURN 'address';
  END IF;

  IF p_body ~* '\m[1-9][[:digit:]]{3}[[:space:]]+[A-ZÀ-Ÿ][a-zà-ÿ''’\-]+([-[:space:]][A-ZÀ-Ÿ]?[a-zà-ÿ''’\-]+)*\M' THEN
    RETURN 'address';
  END IF;

  RETURN NULL;
END;
$$;

COMMENT ON FUNCTION public.is_user_banned(uuid) IS
  'True si auth.users.banned_until est encore dans le futur.';
