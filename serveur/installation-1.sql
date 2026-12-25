-- nTV, base de synchronisation : partie 1 sur 4
-- D'après NuvioMedia/self-host (licence Apache 2.0), adapté à Supabase.
BEGIN;
SET LOCAL search_path = '';
SET LOCAL check_function_bodies = false;
DO $$ BEGIN
  IF to_regclass('public.profiles') IS NOT NULL THEN RAISE EXCEPTION 'nTV est déjà installé dans cette base : rien n''a été changé'; END IF;
END $$;
CREATE SCHEMA IF NOT EXISTS nuvio_migrations;

REVOKE ALL ON SCHEMA nuvio_migrations FROM PUBLIC;

CREATE TABLE IF NOT EXISTS nuvio_migrations.schema_migrations (
    version text PRIMARY KEY,
    applied_at timestamp with time zone NOT NULL DEFAULT now()
);

REVOKE ALL ON TABLE nuvio_migrations.schema_migrations FROM PUBLIC;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_roles
        WHERE rolname = 'supabase_monitor'
    ) THEN
        CREATE ROLE supabase_monitor NOLOGIN;
    END IF;
END;
$$;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

--
-- Name: approve_tv_login_session(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.approve_tv_login_session(p_code text) RETURNS TABLE(success boolean, message text)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_user_id UUID;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    PERFORM expire_old_tv_login_sessions();

    UPDATE tv_login_sessions
    SET
        status = 'approved',
        approved_user_id = v_user_id,
        approved_at = NOW()
    WHERE code = p_code
      AND status = 'pending'
      AND expires_at > NOW();

    IF NOT FOUND THEN
        RETURN QUERY SELECT false, 'Invalid or expired TV login code';
        RETURN;
    END IF;

    RETURN QUERY SELECT true, 'TV login approved';
END;
$$;

--
-- Name: can_access_user_data(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.can_access_user_data(p_user_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select coalesce(auth.uid() = p_user_id, false);
$$;

--
-- Name: cleanup_anonymous_users(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cleanup_anonymous_users() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'auth'
    AS $$
DECLARE
  batch_user_ids uuid[];
  deleted_count integer := 0;
BEGIN
  IF NOT pg_try_advisory_lock(hashtext('cleanup_anonymous_users')) THEN
    RETURN 0;
  END IF;

  LOOP
    SELECT array_agg(id) INTO batch_user_ids
    FROM (
      SELECT id FROM auth.users
      WHERE is_anonymous = true
        AND email IS NULL
        AND created_at < NOW() - INTERVAL '30 minutes'
      LIMIT 500
    ) sub;

    EXIT WHEN batch_user_ids IS NULL OR array_length(batch_user_ids, 1) = 0;

    DELETE FROM auth.sessions WHERE user_id = ANY(batch_user_ids);
    DELETE FROM auth.users WHERE id = ANY(batch_user_ids);

    deleted_count := deleted_count + array_length(batch_user_ids, 1);

    EXIT WHEN deleted_count >= 5000;
  END LOOP;

  PERFORM pg_advisory_unlock(hashtext('cleanup_anonymous_users'));
  RETURN deleted_count;
END;
$$;

--
-- Name: cleanup_profile_scoped_data_on_delete(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cleanup_profile_scoped_data_on_delete() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
    perform public.delete_profile_scoped_data(old.user_id, old.profile_index);
    return old;
end;
$$;

--
-- Name: FUNCTION cleanup_profile_scoped_data_on_delete(); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.cleanup_profile_scoped_data_on_delete() IS 'Deletes profile-scoped rows before a public.profiles row is removed.';

--
-- Name: clear_profile_pin(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.clear_profile_pin(p_profile_id integer, p_current_pin text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
declare
    v_user_id uuid := get_sync_owner();
    v_updated_rows integer;
    v_pin_enabled boolean;
    v_pin_hash text;
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id';
    end if;

    select pin_enabled, pin_hash
    into v_pin_enabled, v_pin_hash
    from public.profiles
    where user_id = v_user_id
      and profile_index = p_profile_id;

    if not found then
        raise exception 'Profile not found for current user';
    end if;

    if v_pin_enabled is true and v_pin_hash is not null then
        if p_current_pin is null
           or p_current_pin !~ '^[0-9]{4}$'
           or extensions.crypt(p_current_pin, v_pin_hash) <> v_pin_hash then
            raise exception 'Current PIN is required to remove PIN';
        end if;
    end if;

    update public.profiles
    set
        pin_enabled = false,
        pin_hash = null,
        pin_updated_at = now(),
        failed_pin_attempts = 0,
        pin_locked_until = null,
        updated_at = now()
    where user_id = v_user_id
      and profile_index = p_profile_id;

    get diagnostics v_updated_rows = row_count;
    if v_updated_rows = 0 then
        raise exception 'Profile not found for current user';
    end if;
end;
$_$;

--
-- Name: clear_profile_pin_with_account_password(text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.clear_profile_pin_with_account_password(p_account_password text, p_profile_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := get_sync_owner();
    v_encrypted_password text;
    v_updated_rows integer;
begin
    if v_user_id is null then
        raise exception 'Not authenticated';
    end if;

    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id';
    end if;

    if p_account_password is null or btrim(p_account_password) = '' then
        raise exception 'Account password is required';
    end if;

    select encrypted_password
    into v_encrypted_password
    from auth.users
    where id = v_user_id;

    if v_encrypted_password is null then
        raise exception 'Account password verification is unavailable for this account';
    end if;

    if extensions.crypt(p_account_password, v_encrypted_password) <> v_encrypted_password then
        raise exception 'Invalid account password';
    end if;

    update public.profiles
    set
        pin_enabled = false,
        pin_hash = null,
        pin_updated_at = now(),
        failed_pin_attempts = 0,
        pin_locked_until = null,
        updated_at = now()
    where user_id = v_user_id
      and profile_index = p_profile_id;

    get diagnostics v_updated_rows = row_count;
    if v_updated_rows = 0 then
        raise exception 'Profile not found for current user';
    end if;
end;
$$;

--
-- Name: clear_tracker_tokens(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.clear_tracker_tokens(p_profile_id integer, p_tracker text) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    DELETE FROM public.user_tracker_tokens
    WHERE user_id = public.get_sync_owner()
      AND profile_id = p_profile_id
      AND tracker = p_tracker;
$$;

--
-- Name: consume_tv_login_session(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.consume_tv_login_session(p_code text, p_device_nonce text) RETURNS TABLE(approved_user_id uuid)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_user_id UUID;
BEGIN
    PERFORM expire_old_tv_login_sessions();

    SELECT s.approved_user_id
    INTO v_user_id
    FROM tv_login_sessions s
    WHERE s.code = p_code
      AND s.device_nonce = p_device_nonce
      AND s.status = 'approved'
      AND s.expires_at > NOW()
    FOR UPDATE;

    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'TV login not approved or expired';
    END IF;

    UPDATE tv_login_sessions
    SET
        status = 'exchanged',
        exchanged_at = NOW()
    WHERE code = p_code
      AND device_nonce = p_device_nonce;

    RETURN QUERY SELECT v_user_id;
END;
$$;

--
-- Name: delete_profile_scoped_data(uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.delete_profile_scoped_data(p_user_id uuid, p_profile_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
begin
    if p_user_id is null or p_profile_id is null then
        return;
    end if;

    -- Delete source rows before their delta-event rows. Source-row triggers may
    -- emit tombstones, which are removed by the event-table deletes below.
    delete from public.addons
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.plugins
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.collections
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.home_catalog_settings
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.profile_settings_blobs
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.profile_tracker_settings
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.provider_credentials
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.user_tracker_tokens
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.watch_progress
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.library_items
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.watched_items
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.library_item_events
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.watch_progress_events
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.watched_item_events
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.sync_push_audit_logs
    where user_id = p_user_id and profile_id = p_profile_id;

    delete from public.user_activity_events
    where user_id = p_user_id and profile_id = p_profile_id;
end;
$$;

--
-- Name: FUNCTION delete_profile_scoped_data(p_user_id uuid, p_profile_id integer); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.delete_profile_scoped_data(p_user_id uuid, p_profile_id integer) IS 'Internal helper that permanently removes all database rows owned by one user profile.';

--
-- Name: emit_sync_invalidation(uuid, integer, text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.emit_sync_invalidation(p_user_id uuid, p_profile_id integer, p_surface text, p_metadata jsonb DEFAULT '{}'::jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
    if p_user_id is null then
        return;
    end if;

    insert into public.sync_invalidations (user_id, profile_id, surface, metadata)
    values (
        p_user_id,
        p_profile_id,
        p_surface,
        coalesce(p_metadata, '{}'::jsonb)
    );
end;
$$;

--
-- Name: expire_old_tv_login_sessions(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.expire_old_tv_login_sessions() RETURNS void
    LANGUAGE sql
    AS $$
UPDATE tv_login_sessions
SET status = 'expired'
WHERE status = 'pending'
  AND expires_at <= NOW();
$$;

--
-- Name: fix_watch_progress_key(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fix_watch_progress_key() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
BEGIN
  -- Reject bare prefix content_ids (tmdb, kitsu without numeric part)
  IF NEW.content_id IN ('tmdb', 'kitsu') THEN
    -- For movies, try to recover from video_id
    IF NEW.content_type = 'movie' AND NEW.video_id ~ '^\d+$' THEN
      NEW.content_id := NEW.content_id || ':' || NEW.video_id;
      NEW.video_id := NEW.content_id;
    ELSE
      -- Cannot fix: skip the insert/update by returning NULL
      RETURN NULL;
    END IF;
  END IF;

  -- Fix progress_key corruption patterns
  IF NEW.season IS NOT NULL AND NEW.episode IS NOT NULL THEN
    -- Series episode: ensure progress_key = content_id_sXeY
    IF NEW.progress_key != (NEW.content_id || '_s' || NEW.season || 'e' || NEW.episode) THEN
      NEW.progress_key := NEW.content_id || '_s' || NEW.season || 'e' || NEW.episode;
    END IF;
  ELSE
    -- Movie / series-level: ensure progress_key = content_id
    IF NEW.progress_key != NEW.content_id THEN
      NEW.progress_key := NEW.content_id;
    END IF;
  END IF;

  RETURN NEW;
END;
$_$;

--
-- Name: avatar_catalog; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.avatar_catalog (
    id text NOT NULL,
    display_name text NOT NULL,
    storage_path text NOT NULL,
    category text DEFAULT 'character'::text,
    sort_order integer DEFAULT 0,
    is_active boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT now(),
    bg_color text
);

--
-- Name: get_avatar_catalog(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_avatar_catalog() RETURNS SETOF public.avatar_catalog
    LANGUAGE sql STABLE SECURITY DEFINER
    AS $$
  SELECT * FROM avatar_catalog WHERE is_active = true ORDER BY category, sort_order;
$$;

--
-- Name: profile_tracker_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profile_tracker_settings (
    user_id uuid NOT NULL,
    profile_id integer NOT NULL,
    tracker text NOT NULL,
    enabled_statuses text[] DEFAULT '{}'::text[] NOT NULL,
    row_order text[] DEFAULT '{}'::text[] NOT NULL,
    send_progress boolean DEFAULT true NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT profile_tracker_settings_tracker_check CHECK ((tracker = ANY (ARRAY['mal'::text, 'anilist'::text, 'kitsu'::text])))
);

--
-- Name: get_profile_tracker_settings(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_profile_tracker_settings(p_profile_id integer) RETURNS SETOF public.profile_tracker_settings
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT *
    FROM public.profile_tracker_settings
    WHERE user_id = public.get_sync_owner()
      AND profile_id = p_profile_id;
$$;

--
-- Name: get_sync_overview(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_sync_overview() RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  DECLARE
    v_user_id uuid := get_sync_owner();
    v_result jsonb;
  BEGIN
    SELECT jsonb_build_object(
      'addons', COALESCE((
        SELECT jsonb_object_agg(profile_id::text, cnt)
        FROM (SELECT profile_id, count(*)::int as cnt FROM addons WHERE user_id = v_user_id GROUP BY profile_id) t
      ), '{}'::jsonb),
      'plugins', COALESCE((
        SELECT jsonb_object_agg(profile_id::text, cnt)
        FROM (SELECT profile_id, count(*)::int as cnt FROM plugins WHERE user_id = v_user_id GROUP BY profile_id) t
      ), '{}'::jsonb),
      'library_items', COALESCE((
        SELECT jsonb_object_agg(profile_id::text, cnt)
        FROM (SELECT profile_id, count(*)::int as cnt FROM library_items WHERE user_id = v_user_id GROUP BY profile_id) t
      ), '{}'::jsonb),
      'watch_progress', COALESCE((
        SELECT jsonb_object_agg(profile_id::text, cnt)
        FROM (SELECT profile_id, count(DISTINCT content_id)::int as cnt FROM watch_progress WHERE user_id = v_user_id GROUP BY profile_id)
  t
      ), '{}'::jsonb),
      'watched_items', COALESCE((
        SELECT jsonb_object_agg(profile_id::text, cnt)
        FROM (SELECT profile_id, count(DISTINCT content_id)::int as cnt FROM watched_items WHERE user_id = v_user_id GROUP BY profile_id) t
      ), '{}'::jsonb),
      'profiles', COALESCE((
        SELECT jsonb_object_agg(profile_index::text, jsonb_build_object('name', name, 'color', avatar_color_hex))
        FROM profiles WHERE user_id = v_user_id
      ), '{}'::jsonb)
    ) INTO v_result;
    RETURN v_result;
  END; $$;

--
-- Name: get_sync_owner(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_sync_owner() RETURNS uuid
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_uid uuid;
begin
  v_uid := auth.uid();

  if v_uid is null then
    raise exception using
      errcode = '28000',
      message = 'Unauthorized: valid session required for sync.';
  end if;

  return v_uid;
end;
$$;

--
-- Name: user_tracker_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_tracker_tokens (
    user_id uuid NOT NULL,
    profile_id integer NOT NULL,
    tracker text NOT NULL,
    access_token text NOT NULL,
    refresh_token text,
    expires_at timestamp with time zone,
    tracker_user_id text,
    tracker_username text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_tracker_tokens_tracker_check CHECK ((tracker = ANY (ARRAY['mal'::text, 'anilist'::text, 'kitsu'::text])))
);

--
-- Name: get_tracker_tokens(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_tracker_tokens(p_profile_id integer) RETURNS SETOF public.user_tracker_tokens
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT *
    FROM public.user_tracker_tokens
    WHERE user_id = public.get_sync_owner()
      AND profile_id = p_profile_id;
$$;

--
-- Name: handle_new_profile_default_addons(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.handle_new_profile_default_addons() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
begin
  if new.uses_primary_addons = false then
    insert into public.addons (user_id, profile_id, url, name, enabled, sort_order)
    select new.user_id, new.profile_index, 'https://v3-cinemeta.strem.io/manifest.json', 'Cinemeta', true, 0
    where not exists (
      select 1
      from public.addons
      where user_id = new.user_id
        and profile_id = new.profile_index
        and md5(url) = md5('https://v3-cinemeta.strem.io/manifest.json')
    );

    insert into public.addons (user_id, profile_id, url, name, enabled, sort_order)
    select new.user_id, new.profile_index, 'https://opensubtitles-v3.strem.io', 'OpenSubtitles v3', true, 1
    where not exists (
      select 1
      from public.addons
      where user_id = new.user_id
        and profile_id = new.profile_index
        and md5(url) = md5('https://opensubtitles-v3.strem.io')
    );
  end if;

  return new;
end;
$$;

--
-- Name: handle_new_user_default_addons(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.handle_new_user_default_addons() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
begin
  insert into public.addons (user_id, profile_id, url, name, enabled, sort_order)
  select new.id, 1, 'https://v3-cinemeta.strem.io/manifest.json', 'Cinemeta', true, 0
  where not exists (
    select 1
    from public.addons
    where user_id = new.id
      and profile_id = 1
      and md5(url) = md5('https://v3-cinemeta.strem.io/manifest.json')
  );

  insert into public.addons (user_id, profile_id, url, name, enabled, sort_order)
  select new.id, 1, 'https://opensubtitles-v3.strem.io', 'OpenSubtitles v3', true, 1
  where not exists (
    select 1
    from public.addons
    where user_id = new.id
      and profile_id = 1
      and md5(url) = md5('https://opensubtitles-v3.strem.io')
  );

  return new;
end;
$$;

--
-- Name: health_ping(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.health_ping() RETURNS boolean
    LANGUAGE sql SECURITY DEFINER
    AS $$
  SELECT true;
$$;

--
-- Name: list_my_sessions(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.list_my_sessions() RETURNS TABLE(session_id uuid, created_at timestamp with time zone, last_active_at timestamp with time zone, client_name text, client_version text, platform text, device_name text, user_agent text, is_current boolean)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO ''
    AS $$
    select
        sessions.id,
        sessions.created_at,
        greatest(
            devices.last_seen_at,
            sessions.refreshed_at at time zone 'UTC',
            sessions.updated_at,
            sessions.created_at
        ),
        devices.client_name,
        devices.client_version,
        devices.platform,
        devices.device_name,
        left(sessions.user_agent, 512),
        sessions.id = nullif(auth.jwt() ->> 'session_id', '')::uuid
    from public.user_session_devices as devices
    join auth.sessions as sessions
      on sessions.id = devices.session_id
     and sessions.user_id = devices.user_id
    where devices.user_id = auth.uid()
      and devices.client_name in (
          'Nuvio Web',
          'Nuvio Mobile',
          'Nuvio TV',
          'Nuvio Desktop'
      )
      and (sessions.not_after is null or sessions.not_after > now())
    order by
        sessions.id = nullif(auth.jwt() ->> 'session_id', '')::uuid desc,
        greatest(
            devices.last_seen_at,
            sessions.refreshed_at at time zone 'UTC',
            sessions.updated_at,
            sessions.created_at
        ) desc;
$$;

--
-- Name: poll_tracker_tv_login_session(text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.poll_tracker_tv_login_session(p_tracker text, p_code text, p_device_nonce text) RETURNS TABLE(status text, access_token text, refresh_token text, expires_in integer, user_id text, username text, poll_interval_seconds integer)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    WITH picked AS (
        SELECT *
        FROM public.tracker_tv_login_sessions
        WHERE code = p_code
          AND tracker = p_tracker
          AND device_nonce = p_device_nonce
    ),
    classified AS (
        SELECT
            p.access_token,
            p.refresh_token,
            p.expires_in,
            p.tracker_user_id,
            p.tracker_username,
            CASE
                WHEN p.code IS NULL THEN 'expired'
                WHEN p.expires_at < now() THEN 'expired'
                WHEN p.status = 'ready' THEN 'ready'
                ELSE 'pending'
            END AS eff_status
        FROM (SELECT 1) AS base
        LEFT JOIN picked p ON TRUE
    ),
    deleted AS (
        DELETE FROM public.tracker_tv_login_sessions t
        WHERE t.code = p_code
          AND EXISTS (
              SELECT 1 FROM classified c WHERE c.eff_status IN ('expired','ready')
          )
        RETURNING t.code
    )
    SELECT
        c.eff_status::TEXT,
        CASE WHEN c.eff_status = 'ready' THEN c.access_token END::TEXT,
        CASE WHEN c.eff_status = 'ready' THEN c.refresh_token END::TEXT,
        CASE WHEN c.eff_status = 'ready' THEN c.expires_in END::INTEGER,
        CASE WHEN c.eff_status = 'ready' THEN c.tracker_user_id END::TEXT,
        CASE WHEN c.eff_status = 'ready' THEN c.tracker_username END::TEXT,
        3
    FROM classified c
    LEFT JOIN deleted d ON TRUE;
$$;

--
-- Name: poll_tv_login_session(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.poll_tv_login_session(p_code text, p_device_nonce text) RETURNS TABLE(status text, expires_at timestamp with time zone, poll_interval_seconds integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_status TEXT;
    v_expires TIMESTAMPTZ;
    v_poll_interval INT;
    v_poll_count INT;
BEGIN
    PERFORM expire_old_tv_login_sessions();

    SELECT s.status, s.expires_at, s.poll_interval_seconds, s.poll_count
    INTO v_status, v_expires, v_poll_interval, v_poll_count
    FROM tv_login_sessions s
    WHERE s.code = p_code
      AND s.device_nonce = p_device_nonce
    FOR UPDATE;

    IF v_status IS NULL THEN
        RAISE EXCEPTION 'Invalid TV login session';
    END IF;

    IF v_status = 'expired' THEN
        RETURN QUERY SELECT 'expired'::text, v_expires, v_poll_interval;
        RETURN;
    END IF;

    IF v_poll_count >= 240 THEN
        UPDATE tv_login_sessions
        SET status = 'expired'
        WHERE code = p_code AND device_nonce = p_device_nonce;
        RETURN QUERY SELECT 'expired'::text, v_expires, v_poll_interval;
        RETURN;
    END IF;

    UPDATE tv_login_sessions
    SET poll_count = poll_count + 1
    WHERE code = p_code
      AND device_nonce = p_device_nonce;

    RETURN QUERY SELECT v_status, v_expires, v_poll_interval;
END;
$$;

--
-- Name: random_tv_login_code(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.random_tv_login_code() RETURNS text
    LANGUAGE sql
    AS $$
  select encode(extensions.gen_random_bytes(16), 'hex');
$$;

--
-- Name: record_activity_event(text, text, integer, text, text, text, text, text, text, text, integer, integer, text, text, uuid, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_activity_event(p_event_type text, p_status text, p_profile_id integer DEFAULT NULL::integer, p_platform text DEFAULT 'unknown'::text, p_app_version text DEFAULT NULL::text, p_device_id text DEFAULT NULL::text, p_device_name text DEFAULT NULL::text, p_entity_type text DEFAULT NULL::text, p_entity_key text DEFAULT NULL::text, p_action text DEFAULT NULL::text, p_duration_ms integer DEFAULT NULL::integer, p_item_count integer DEFAULT NULL::integer, p_error_code text DEFAULT NULL::text, p_error_message text DEFAULT NULL::text, p_correlation_id uuid DEFAULT NULL::uuid, p_metadata jsonb DEFAULT '{}'::jsonb) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'auth'
    AS $$
declare
  v_actor_user_id uuid := auth.uid();
  v_user_id uuid;
  v_event_id uuid;
  v_metadata jsonb := coalesce(p_metadata, '{}'::jsonb);
  v_event_type text := nullif(left(btrim(coalesce(p_event_type, '')), 128), '');
  v_status text := nullif(btrim(coalesce(p_status, '')), '');
begin
  if v_actor_user_id is null then
    raise exception 'record_activity_event requires an authenticated session';
  end if;

  if v_event_type is null then
    raise exception 'event_type is required';
  end if;

  if v_status not in ('started', 'succeeded', 'failed', 'skipped') then
    raise exception 'status must be one of started, succeeded, failed, skipped';
  end if;

  if pg_column_size(v_metadata) > 32768 then
    v_metadata := jsonb_build_object(
      'truncated', true,
      'reason', 'metadata exceeded 32KB limit'
    );
  end if;

  v_user_id := public.get_sync_owner();

  insert into public.user_activity_events (
    user_id,
    actor_user_id,
    profile_id,
    platform,
    app_version,
    device_id,
    device_name,
    event_type,
    entity_type,
    entity_key,
    action,
    status,
    duration_ms,
    item_count,
    error_code,
    error_message,
    correlation_id,
    metadata
  ) values (
    v_user_id,
    v_actor_user_id,
    p_profile_id,
    coalesce(nullif(left(btrim(coalesce(p_platform, '')), 64), ''), 'unknown'),
    nullif(left(btrim(coalesce(p_app_version, '')), 64), ''),
    nullif(left(btrim(coalesce(p_device_id, '')), 128), ''),
    nullif(left(btrim(coalesce(p_device_name, '')), 128), ''),
    v_event_type,
    nullif(left(btrim(coalesce(p_entity_type, '')), 64), ''),
    nullif(left(btrim(coalesce(p_entity_key, '')), 512), ''),
    nullif(left(btrim(coalesce(p_action, '')), 64), ''),
    v_status,
    case when p_duration_ms is null then null else greatest(p_duration_ms, 0) end,
    case when p_item_count is null then null else greatest(p_item_count, 0) end,
    nullif(left(btrim(coalesce(p_error_code, '')), 128), ''),
    nullif(left(btrim(coalesce(p_error_message, '')), 1024), ''),
    p_correlation_id,
    v_metadata
  )
  returning id into v_event_id;

  return v_event_id;
end;
$$;

--
-- Name: record_library_item_delta_event(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_library_item_delta_event() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
    if tg_op = 'DELETE' then
        if not exists (
            select 1
            from auth.users
            where id = old.user_id
        ) then
            return old;
        end if;

        insert into public.library_item_events (
            user_id,
            profile_id,
            operation,
            content_id,
            content_type,
            name,
            poster,
            poster_shape,
            background,
            description,
            release_info,
            imdb_rating,
            genres,
            addon_base_url,
            added_at
        ) values (
            old.user_id,
            old.profile_id,
            'delete',
            old.content_id,
            old.content_type,
            coalesce(old.name, ''),
            old.poster,
            coalesce(old.poster_shape, 'POSTER'),
            old.background,
            old.description,
            old.release_info,
            old.imdb_rating,
            coalesce(old.genres, '{}'::text[]),
            old.addon_base_url,
            coalesce(old.added_at, 0)
        );
        return old;
    end if;

    insert into public.library_item_events (
        user_id,
        profile_id,
        operation,
        content_id,
        content_type,
        name,
        poster,
        poster_shape,
        background,
        description,
        release_info,
        imdb_rating,
        genres,
        addon_base_url,
        added_at
    ) values (
        new.user_id,
        new.profile_id,
        'upsert',
        new.content_id,
        new.content_type,
        coalesce(new.name, ''),
        new.poster,
        coalesce(new.poster_shape, 'POSTER'),
        new.background,
        new.description,
        new.release_info,
        new.imdb_rating,
        coalesce(new.genres, '{}'::text[]),
        new.addon_base_url,
        coalesce(new.added_at, 0)
    );
    return new;
end;
$$;

--
-- Name: FUNCTION record_library_item_delta_event(); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.record_library_item_delta_event() IS 'Records library sync deltas, except deletes caused by an auth.users account-deletion cascade.';

--
-- Name: record_watch_progress_delta_event(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_watch_progress_delta_event() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  if tg_op = 'DELETE' then
    insert into public.watch_progress_events (
      user_id,
      profile_id,
      operation,
      progress_key,
      content_id,
      content_type,
      video_id,
      season,
      episode,
      position,
      duration,
      last_watched
    ) values (
      old.user_id,
      old.profile_id,
      'delete',
      old.progress_key,
      old.content_id,
      old.content_type,
      old.video_id,
      old.season,
      old.episode,
      old.position,
      old.duration,
      old.last_watched
    );
    return old;
  end if;

  insert into public.watch_progress_events (
    user_id,
    profile_id,
    operation,
    progress_key,
    content_id,
    content_type,
    video_id,
    season,
    episode,
    position,
    duration,
    last_watched
  ) values (
    new.user_id,
    new.profile_id,
    'upsert',
    new.progress_key,
    new.content_id,
    new.content_type,
    new.video_id,
    new.season,
    new.episode,
    new.position,
    new.duration,
    new.last_watched
  );
  return new;
end;
$$;

--
-- Name: register_current_device(text, text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.register_current_device(p_installation_id text, p_client_name text, p_client_version text DEFAULT NULL::text, p_platform text DEFAULT NULL::text, p_device_name text DEFAULT NULL::text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $_$
declare
    v_user_id uuid := auth.uid();
    v_session_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
    v_installation_id text := nullif(btrim(p_installation_id), '');
    v_client_name text := nullif(btrim(p_client_name), '');
    v_previous_session_id uuid;
begin
    if v_user_id is null or v_session_id is null then
        raise exception using errcode = '42501', message = 'Authentication required';
    end if;

    if (
        v_installation_id is null
        or char_length(v_installation_id) not between 16 and 96
        or v_installation_id !~ '^[A-Za-z0-9_-]+$'
    ) then
        raise exception using errcode = '22023', message = 'Invalid installation identifier';
    end if;

    if v_client_name not in (
        'Nuvio Web',
        'Nuvio Mobile',
        'Nuvio TV',
        'Nuvio Desktop'
    ) then
        raise exception using errcode = '22023', message = 'Unsupported Nuvio client';
    end if;

    if not exists (
        select 1
        from auth.sessions
        where id = v_session_id
          and user_id = v_user_id
    ) then
        raise exception using errcode = '42501', message = 'Session is no longer active';
    end if;

    perform pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            v_user_id::text || ':' || v_installation_id,
            0
        )
    );

    delete from public.user_session_devices
    where session_id = v_session_id;

    select session_id
    into v_previous_session_id
    from public.user_session_devices
    where user_id = v_user_id
      and installation_id = v_installation_id
    for update;

    insert into public.user_session_devices (
        session_id,
        user_id,
        installation_id,
        client_name,
        client_version,
        platform,
        device_name,
        last_seen_at
    )
    values (
        v_session_id,
        v_user_id,
        v_installation_id,
        v_client_name,
        left(nullif(btrim(p_client_version), ''), 40),
        left(coalesce(nullif(btrim(p_platform), ''), 'Unknown'), 80),
        left(nullif(btrim(p_device_name), ''), 160),
        now()
    )
    on conflict (user_id, installation_id) do update
    set session_id = excluded.session_id,
        client_name = excluded.client_name,
        client_version = excluded.client_version,
        platform = excluded.platform,
        device_name = excluded.device_name,
        last_seen_at = excluded.last_seen_at;

    if (
        v_previous_session_id is not null
        and v_previous_session_id <> v_session_id
    ) then
        delete from auth.sessions
        where id = v_previous_session_id
          and user_id = v_user_id;
    end if;

    return true;
end;
$_$;

--
-- Name: register_current_session(text, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.register_current_session(p_client_name text, p_client_version text DEFAULT NULL::text, p_platform text DEFAULT NULL::text, p_device_name text DEFAULT NULL::text) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
    v_session_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
begin
    if v_session_id is null then
        raise exception using errcode = '42501', message = 'Authentication required';
    end if;

    return public.register_current_device(
        'nuvio-session-' || replace(v_session_id::text, '-', ''),
        p_client_name,
        p_client_version,
        p_platform,
        p_device_name
    );
end;
$$;

--
-- Name: revoke_my_session(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.revoke_my_session(p_session_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
    v_user_id uuid := auth.uid();
    v_current_session_id uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
begin
    if v_user_id is null or v_current_session_id is null then
        raise exception using errcode = '42501', message = 'Authentication required';
    end if;

    if p_session_id = v_current_session_id then
        raise exception using errcode = '22023', message = 'Use local sign out for the current session';
    end if;

    delete from auth.sessions
    where id = p_session_id
      and user_id = v_user_id;

    return found;
end;
$$;

--
-- Name: set_profile_pin(integer, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_profile_pin(p_profile_id integer, p_pin text, p_current_pin text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
declare
    v_user_id uuid := get_sync_owner();
    v_updated_rows integer;
    v_pin_enabled boolean;
    v_pin_hash text;
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id';
    end if;

    if p_pin !~ '^[0-9]{4}$' then
        raise exception 'PIN must be exactly 4 digits';
    end if;

    select pin_enabled, pin_hash
    into v_pin_enabled, v_pin_hash
    from public.profiles
    where user_id = v_user_id
      and profile_index = p_profile_id;

    if not found then
        raise exception 'Profile not found for current user';
    end if;

    if v_pin_enabled is true and v_pin_hash is not null then
        if p_current_pin is null
           or p_current_pin !~ '^[0-9]{4}$'
           or extensions.crypt(p_current_pin, v_pin_hash) <> v_pin_hash then
            raise exception 'Current PIN is required to change PIN';
        end if;
    end if;

    update public.profiles
    set
        pin_enabled = true,
        pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf', 10)),
        pin_updated_at = now(),
        failed_pin_attempts = 0,
        pin_locked_until = null,
        updated_at = now()
    where user_id = v_user_id
      and profile_index = p_profile_id;

    get diagnostics v_updated_rows = row_count;
    if v_updated_rows = 0 then
        raise exception 'Profile not found for current user';
    end if;
end;
$_$;

--
-- Name: set_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;

--
-- Name: start_tracker_tv_login_session(text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_tracker_tv_login_session(p_tracker text, p_device_nonce text, p_redirect_base_url text) RETURNS TABLE(code text, web_url text, expires_at timestamp with time zone, poll_interval_seconds integer)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    WITH inserted AS (
        INSERT INTO public.tracker_tv_login_sessions
            (code, tracker, device_nonce, owner_user_id, redirect_base_url, expires_at)
        SELECT
            upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)),
            p_tracker,
            p_device_nonce,
            public.get_sync_owner(),
            p_redirect_base_url,
            now() + interval '5 minutes'
        WHERE public.get_sync_owner() IS NOT NULL
          AND p_tracker IN ('mal','anilist','kitsu')
          AND p_device_nonce IS NOT NULL
          AND length(p_device_nonce) >= 8
        RETURNING
            tracker_tv_login_sessions.code,
            tracker_tv_login_sessions.expires_at
    )
    SELECT
        inserted.code,
        p_redirect_base_url || '?code=' || inserted.code || '&t=' || p_tracker,
        inserted.expires_at,
        3
    FROM inserted;
$$;

--
-- Name: start_tv_login_session(text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_tv_login_session(p_device_nonce text, p_redirect_base_url text, p_device_name text DEFAULT NULL::text) RETURNS TABLE(code text, web_url text, expires_at timestamp with time zone, poll_interval_seconds integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_code TEXT;
    v_expires TIMESTAMPTZ;
BEGIN
    IF p_device_nonce IS NULL OR length(trim(p_device_nonce)) < 12 THEN
        RAISE EXCEPTION 'Invalid device nonce';
    END IF;

    IF p_redirect_base_url IS NULL OR position('/tv-login' IN p_redirect_base_url) = 0 THEN
        RAISE EXCEPTION 'Invalid TV login redirect base URL';
    END IF;

    PERFORM expire_old_tv_login_sessions();

    IF (
        SELECT count(*)
        FROM tv_login_sessions
        WHERE created_at >= NOW() - INTERVAL '1 minute'
    ) > 200 THEN
        RAISE EXCEPTION 'Rate limit exceeded';
    END IF;

    v_code := random_tv_login_code();
    v_expires := NOW() + INTERVAL '5 minutes';

    INSERT INTO tv_login_sessions (
        code,
        device_nonce,
        device_name,
        status,
        expires_at,
        poll_interval_seconds
    )
    VALUES (
        v_code,
        p_device_nonce,
        p_device_name,
        'pending',
        v_expires,
        3
    );

    RETURN QUERY
    SELECT
        v_code,
        p_redirect_base_url || '?code=' || v_code,
        v_expires,
        3;
END;
$$;

--
-- Name: sync_current_origin_client_id(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_current_origin_client_id() RETURNS text
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
  select nullif(current_setting('app.origin_client_id', true), '')
$$;

--
-- Name: sync_delete_library_items(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_library_items(p_keys jsonb, p_profile_id integer DEFAULT 1, p_origin_client_id text DEFAULT NULL::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := public.get_sync_owner();
begin
    if p_profile_id is null or p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id';
    end if;

    perform public.sync_set_origin_client_id(p_origin_client_id);

    with keys as (
        select distinct
            (e->>'content_id')::text as content_id,
            (e->>'content_type')::text as content_type
        from jsonb_array_elements(coalesce(p_keys, '[]'::jsonb)) e
        where btrim(coalesce(e->>'content_id', '')) <> ''
          and btrim(coalesce(e->>'content_type', '')) <> ''
    )
    delete from public.library_items li
    using keys k
    where li.user_id = v_user_id
      and li.profile_id = p_profile_id
      and li.content_id = k.content_id
      and li.content_type = k.content_type;
end;
$$;

--
-- Name: sync_delete_profile_data(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_profile_data(p_profile_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := get_sync_owner();
begin
    -- The trigger performs normal cleanup. The explicit helper call also clears
    -- orphaned rows left by profile deletions that happened before this patch.
    delete from public.profiles
    where user_id = v_user_id
      and profile_index = p_profile_id;

    perform public.delete_profile_scoped_data(v_user_id, p_profile_id);
end;
$$;

--
-- Name: FUNCTION sync_delete_profile_data(p_profile_id integer); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.sync_delete_profile_data(p_profile_id integer) IS 'Deletes a profile and every database row scoped to that profile, including legacy orphans.';

--
-- Name: sync_delete_profile_data(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_profile_data(p_profile_id integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_delete_profile_data(p_profile_id);
end;
$$;

--
-- Name: sync_delete_provider_credentials(integer, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_provider_credentials(p_profile_id integer, p_provider text, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := get_sync_owner();
    v_provider text := lower(btrim(coalesce(p_provider, '')));
begin
    perform set_config('app.sync_origin_client_id', coalesce(p_origin_client_id, ''), true);

    if v_provider = '' then
        return;
    end if;

    delete from public.provider_credentials pc
    where pc.user_id = v_user_id
      and pc.profile_id = p_profile_id
      and pc.provider = v_provider;
end;
$$;

--
-- Name: sync_delete_watch_progress(jsonb, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer DEFAULT 1) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_effective_user_id uuid;
  v_auth_uid uuid := auth.uid();
  v_headers jsonb := coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  v_incoming_count integer := 0;
  v_deleted_count integer := 0;
  v_payload_hash text;
begin
  v_effective_user_id := get_sync_owner();

  select count(*) into v_incoming_count
  from jsonb_array_elements_text(coalesce(p_keys, '[]'::jsonb)) as k;

  select encode(
    extensions.digest(coalesce(string_agg(k, ',' order by k), ''), 'sha256'),
    'hex'
  ) into v_payload_hash
  from jsonb_array_elements_text(coalesce(p_keys, '[]'::jsonb)) as k;

  with deleted as (
    delete from watch_progress
    where user_id = v_effective_user_id
      and profile_id = p_profile_id
      and progress_key in (
        select jsonb_array_elements_text(coalesce(p_keys, '[]'::jsonb))
      )
    returning 1
  )
  select count(*)::integer into v_deleted_count from deleted;

end;
$$;

--
-- Name: sync_delete_watch_progress(text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_watch_progress(p_progress_key text, p_profile_id integer DEFAULT 1) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_user_id uuid := get_sync_owner();
  v_auth_uid uuid := auth.uid();
  v_headers jsonb := coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  v_deleted_count integer := 0;
begin
  with deleted as (
    delete from watch_progress
    where user_id = v_user_id and profile_id = p_profile_id and progress_key = p_progress_key
    returning 1
  )
  select count(*)::integer into v_deleted_count from deleted;

end;
$$;

--
-- Name: sync_delete_watch_progress(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_delete_watch_progress(p_keys, p_profile_id);
end;
$$;

--
-- Name: sync_delete_watched_items(jsonb, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer DEFAULT 0) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_user_id uuid := public.get_sync_owner();
begin
  with keys as (
    select
      (k->>'content_id')::text as content_id,
      coalesce((k->>'season')::integer, -1) as season_key,
      coalesce((k->>'episode')::integer, -1) as episode_key
    from jsonb_array_elements(coalesce(p_keys, '[]'::jsonb)) as k
    where coalesce((k->>'content_id')::text, '') <> ''
  ), deleted as (
    delete from public.watched_items w
    using keys k
    where w.user_id = v_user_id
      and w.profile_id = p_profile_id
      and w.content_id = k.content_id
      and coalesce(w.season, -1) = k.season_key
      and coalesce(w.episode, -1) = k.episode_key
    returning w.user_id, w.profile_id, w.content_id, w.content_type, w.title, w.season, w.episode, w.watched_at
  )
  insert into public.watched_item_events (
    user_id,
    profile_id,
    operation,
    content_id,
    content_type,
    title,
    season,
    episode,
    watched_at
  )
  select
    user_id,
    profile_id,
    'delete',
    content_id,
    content_type,
    title,
    season,
    episode,
    watched_at
  from deleted;
end;
$$;

--
-- Name: sync_delete_watched_items(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_delete_watched_items(p_keys, p_profile_id);
end;
$$;

--
-- Name: sync_export_account_backup(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_export_account_backup() RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_owner uuid;
    v_data jsonb;
BEGIN
    v_owner := public.get_sync_owner();

    IF v_owner IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    v_data := jsonb_build_object(
        'profiles', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_index), '[]'::jsonb)
            FROM (
                SELECT
                    profile_index,
                    profile_id,
                    name,
                    avatar_color_hex,
                    uses_primary_addons,
                    uses_primary_plugins,
                    avatar_id,
                    avatar_url,
                    created_at,
                    updated_at
                FROM public.profiles
                WHERE user_id = v_owner
                ORDER BY profile_index
            ) AS src
        ),
        'addons', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.sort_order, src.created_at), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    url,
                    name,
                    enabled,
                    sort_order,
                    created_at,
                    updated_at
                FROM public.addons
                WHERE user_id = v_owner
                ORDER BY profile_id, sort_order, created_at
            ) AS src
        ),
        'plugins', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.sort_order, src.created_at), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    url,
                    name,
                    enabled,
                    sort_order,
                    repo_type,
                    created_at,
                    updated_at
                FROM public.plugins
                WHERE user_id = v_owner
                ORDER BY profile_id, sort_order, created_at
            ) AS src
        ),
        'library_items', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.added_at DESC, src.created_at), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    content_id,
                    content_type,
                    name,
                    poster,
                    poster_shape,
                    background,
                    description,
                    release_info,
                    imdb_rating,
                    genres,
                    addon_base_url,
                    added_at,
                    created_at,
                    updated_at
                FROM public.library_items
                WHERE user_id = v_owner
                ORDER BY profile_id, added_at DESC, created_at
            ) AS src
        ),
        'watch_progress', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.last_watched DESC, src.progress_key), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    content_id,
                    content_type,
                    video_id,
                    season,
                    episode,
                    position,
                    duration,
                    last_watched,
                    progress_key
                FROM public.watch_progress
                WHERE user_id = v_owner
                ORDER BY profile_id, last_watched DESC, progress_key
            ) AS src
        ),
        'watched_items', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.watched_at DESC, src.content_id), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    content_id,
                    content_type,
                    title,
                    season,
                    episode,
                    watched_at,
                    created_at
                FROM public.watched_items
                WHERE user_id = v_owner
                ORDER BY profile_id, watched_at DESC, content_id
            ) AS src
        ),
        'profile_settings_blobs', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.platform, src.updated_at), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    platform,
                    settings_json,
                    created_at,
                    updated_at
                FROM public.profile_settings_blobs
                WHERE user_id = v_owner
                ORDER BY profile_id, platform, updated_at
            ) AS src
        ),
        'home_catalog_settings', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.platform, src.updated_at), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    platform,
                    settings_json,
                    updated_at
                FROM public.home_catalog_settings
                WHERE user_id = v_owner
                ORDER BY profile_id, platform, updated_at
            ) AS src
        ),
        'collections', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.updated_at), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    collections_json,
                    created_at,
                    updated_at
                FROM public.collections
                WHERE user_id = v_owner
                ORDER BY profile_id, updated_at
            ) AS src
        ),
        'profile_tracker_settings', (
            SELECT COALESCE(jsonb_agg(to_jsonb(src) ORDER BY src.profile_id, src.tracker), '[]'::jsonb)
            FROM (
                SELECT
                    profile_id,
                    tracker,
                    enabled_statuses,
                    row_order,
                    send_progress,
                    updated_at
                FROM public.profile_tracker_settings
                WHERE user_id = v_owner
                ORDER BY profile_id, tracker
            ) AS src
        )
    );

    RETURN jsonb_build_object(
        'format', 'nuvio_account_backup',
        'version', 1,
        'scope', 'account',
        'exported_at', to_jsonb(now()),
        'sensitive_data_excluded', jsonb_build_array(
            'auth_sessions',
            'linked_devices',
            'profile_pin_hashes',
            'tracker_tokens',
            'provider_credentials',
            'audit_logs',
            'login_sessions'
        ),
        'counts', jsonb_build_object(
            'profiles', jsonb_array_length(v_data->'profiles'),
            'addons', jsonb_array_length(v_data->'addons'),
            'plugins', jsonb_array_length(v_data->'plugins'),
            'library_items', jsonb_array_length(v_data->'library_items'),
            'watch_progress', jsonb_array_length(v_data->'watch_progress'),
            'watched_items', jsonb_array_length(v_data->'watched_items'),
            'profile_settings_blobs', jsonb_array_length(v_data->'profile_settings_blobs'),
            'home_catalog_settings', jsonb_array_length(v_data->'home_catalog_settings'),
            'collections', jsonb_array_length(v_data->'collections'),
            'profile_tracker_settings', jsonb_array_length(v_data->'profile_tracker_settings')
        ),
        'data', v_data
    );
END;
$$;

--
-- Name: FUNCTION sync_export_account_backup(); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.sync_export_account_backup() IS 'Exports a versioned Nuvio account backup for the authenticated sync owner. Sensitive auth, credential, token, session, device, and audit data are intentionally excluded.';

--
-- Name: sync_get_library_delta_cursor(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_get_library_delta_cursor(p_profile_id integer DEFAULT 1) RETURNS bigint
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    select coalesce(max(e.event_id), 0)::bigint
    from public.library_item_events e
    where e.user_id = public.get_sync_owner()
      and e.profile_id = p_profile_id;
$$;

--
-- Name: sync_get_watch_progress_delta_cursor(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_get_watch_progress_delta_cursor(p_profile_id integer DEFAULT 1) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_user_id uuid := public.get_sync_owner();
  v_auth_uid uuid := auth.uid();
  v_headers jsonb := coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  v_cursor bigint;
begin
  select coalesce(max(event_id), 0)::bigint into v_cursor
  from public.watch_progress_events
  where user_id = v_user_id
    and profile_id = p_profile_id;


  return v_cursor;
end;
$$;

--
-- Name: sync_get_watched_items_delta_cursor(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_get_watched_items_delta_cursor(p_profile_id integer DEFAULT 1) RETURNS bigint
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select coalesce(max(event_id), 0)::bigint
  from public.watched_item_events
  where user_id = public.get_sync_owner()
    and profile_id = p_profile_id;
$$;

--
-- Name: sync_normalize_non_tracker_provider_credential(text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_normalize_non_tracker_provider_credential(p_provider text, p_credential_json jsonb) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE
    SET search_path TO 'public'
    AS $$
declare
    v_provider text := lower(btrim(coalesce(p_provider, '')));
    v_field text;
    v_value text;
begin
    v_field := case
        when v_provider in (
            'debrid:torbox',
            'debrid:premiumize',
            'debrid:realdebrid',
            'tmdb',
            'mdblist',
            'introdb'
        ) then 'api_key'
        when v_provider = 'animeskip' then 'client_id'
        else null
    end;

    if v_field is null then
        raise exception 'Unsupported provider credential: %', v_provider
            using errcode = '22023';
    end if;

    if p_credential_json is null
        or jsonb_typeof(p_credential_json) <> 'object'
        or not (p_credential_json ? v_field)
        or p_credential_json - v_field <> '{}'::jsonb
        or jsonb_typeof(p_credential_json -> v_field) <> 'string'
    then
        raise exception 'Invalid credential payload for provider: %', v_provider
            using errcode = '22023';
    end if;

    v_value := btrim(p_credential_json ->> v_field);
    if length(v_value) > 8192 then
        raise exception 'Credential value is too long for provider: %', v_provider
            using errcode = '22023';
    end if;

    return jsonb_build_object(v_field, v_value);
end;
$$;

--
-- Name: sync_pull_collections(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_collections(p_profile_id integer) RETURNS TABLE(profile_id integer, collections_json jsonb, updated_at timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        c.profile_id,
        c.collections_json,
        c.updated_at
    FROM public.collections c
    WHERE c.user_id = get_sync_owner()
      AND c.profile_id = p_profile_id
    LIMIT 1;
$$;

--
-- Name: home_catalog_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.home_catalog_settings (
    user_id uuid DEFAULT auth.uid() NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL,
    settings_json jsonb DEFAULT '{}'::jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    platform text DEFAULT 'tv'::text NOT NULL,
    id uuid DEFAULT gen_random_uuid() NOT NULL
)
WITH (autovacuum_vacuum_scale_factor='0.02', autovacuum_vacuum_threshold='500', autovacuum_analyze_scale_factor='0.02', autovacuum_analyze_threshold='500', autovacuum_vacuum_cost_limit='800', autovacuum_vacuum_cost_delay='5');

--
-- Name: sync_pull_home_catalog_settings(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_home_catalog_settings(p_profile_id integer) RETURNS SETOF public.home_catalog_settings
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid;
begin
    v_user_id := get_sync_owner();
    return query
        select *
        from public.home_catalog_settings
        where user_id = v_user_id
          and profile_id = p_profile_id;
end;
$$;

--
-- Name: sync_pull_home_catalog_settings(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_home_catalog_settings(p_profile_id integer, p_platform text DEFAULT 'tv'::text) RETURNS SETOF public.home_catalog_settings
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_user_id uuid;
BEGIN
    v_user_id := get_sync_owner();
    RETURN QUERY
        SELECT *
        FROM public.home_catalog_settings
        WHERE user_id = v_user_id
          AND profile_id = p_profile_id
          AND platform = p_platform;
END;
$$;

--
-- Name: library_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.library_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    content_id text NOT NULL,
    content_type text NOT NULL,
    name text DEFAULT ''::text NOT NULL,
    poster text,
    poster_shape text DEFAULT 'POSTER'::text NOT NULL,
    background text,
    description text,
    release_info text,
    imdb_rating real,
    genres text[] DEFAULT '{}'::text[],
    addon_base_url text,
    added_at bigint DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    profile_id integer DEFAULT 1 NOT NULL
)
WITH (autovacuum_vacuum_scale_factor='0.03', autovacuum_vacuum_threshold='1000', autovacuum_analyze_scale_factor='0.03', autovacuum_analyze_threshold='1000', autovacuum_vacuum_cost_limit='800', autovacuum_vacuum_cost_delay='5');

--
-- Name: sync_pull_library(integer, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_library(p_profile_id integer DEFAULT 1, p_limit integer DEFAULT 500, p_offset integer DEFAULT 0) RETURNS SETOF public.library_items
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
      SELECT * FROM library_items
      WHERE user_id = get_sync_owner() AND profile_id = p_profile_id
      ORDER BY added_at DESC
      LIMIT p_limit
      OFFSET p_offset;
  $$;

--
-- Name: sync_pull_library_delta(integer, bigint, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_library_delta(p_profile_id integer DEFAULT 1, p_since_event_id bigint DEFAULT 0, p_limit integer DEFAULT 1000) RETURNS TABLE(event_id bigint, operation text, content_id text, content_type text, name text, poster text, poster_shape text, background text, description text, release_info text, imdb_rating real, genres text[], addon_base_url text, added_at bigint)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    select
        e.event_id,
        e.operation,
        e.content_id,
        e.content_type,
        e.name,
        e.poster,
        e.poster_shape,
        e.background,
        e.description,
        e.release_info,
        e.imdb_rating,
        e.genres,
        e.addon_base_url,
        e.added_at
    from public.library_item_events e
    where e.user_id = public.get_sync_owner()
      and e.profile_id = p_profile_id
      and e.event_id > greatest(coalesce(p_since_event_id, 0), 0)
    order by e.event_id asc
    limit least(greatest(coalesce(p_limit, 1000), 1), 1000);
$$;

--
-- Name: sync_pull_profile_locks(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_profile_locks() RETURNS TABLE(profile_index integer, pin_enabled boolean, pin_locked_until timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        p.profile_index,
        p.pin_enabled,
        p.pin_locked_until
    FROM public.profiles p
    WHERE p.user_id = get_sync_owner()
    ORDER BY p.profile_index;
$$;

--
-- Name: sync_pull_profile_settings_blob(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_profile_settings_blob(p_profile_id integer) RETURNS TABLE(profile_id integer, settings_json jsonb, updated_at timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        b.profile_id,
        b.settings_json,
        b.updated_at
    FROM public.profile_settings_blobs b
    WHERE b.user_id = get_sync_owner()
      AND b.profile_id = p_profile_id
    ORDER BY b.updated_at DESC
    LIMIT 1;
$$;

--
-- Name: sync_pull_profile_settings_blob(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_profile_settings_blob(p_profile_id integer, p_platform text DEFAULT 'tv'::text) RETURNS TABLE(profile_id integer, settings_json jsonb, updated_at timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT
        b.profile_id,
        b.settings_json,
        b.updated_at
    FROM public.profile_settings_blobs b
    WHERE b.user_id = get_sync_owner()
      AND b.profile_id = p_profile_id
      AND b.platform = p_platform
    ORDER BY b.updated_at DESC
    LIMIT 1;
$$;

--
-- Name: sync_pull_profiles(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_profiles() RETURNS TABLE(id uuid, user_id uuid, profile_index integer, name text, avatar_color_hex text, uses_primary_addons boolean, uses_primary_plugins boolean, avatar_id text, avatar_url text, pin_enabled boolean, pin_locked_until timestamp with time zone, created_at timestamp with time zone, updated_at timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    select
        p.id,
        p.user_id,
        p.profile_index,
        p.name,
        p.avatar_color_hex,
        p.uses_primary_addons,
        p.uses_primary_plugins,
        p.avatar_id,
        p.avatar_url,
        p.pin_enabled,
        p.pin_locked_until,
        p.created_at,
        p.updated_at
    from public.profiles p
    where p.user_id = get_sync_owner()
    order by p.profile_index;
$$;

--
-- Name: sync_pull_provider_credentials(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_provider_credentials(p_profile_id integer) RETURNS TABLE(provider text, credential_json jsonb, updated_at timestamp with time zone)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := public.get_sync_owner();
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id'
            using errcode = '22023';
    end if;

    return query
    select
        pc.provider,
        pc.credential_json,
        pc.updated_at
    from public.provider_credentials pc
    where pc.user_id = v_user_id
      and pc.profile_id = p_profile_id
      and pc.provider in (
          'debrid:torbox',
          'debrid:premiumize',
          'debrid:realdebrid',
          'tmdb',
          'mdblist',
          'animeskip',
          'introdb'
      )
    order by pc.provider;
end;
$$;

--
-- Name: watch_progress; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.watch_progress (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    content_id text NOT NULL,
    content_type text NOT NULL,
    video_id text NOT NULL,
    season integer,
    episode integer,
    "position" bigint DEFAULT 0 NOT NULL,
    duration bigint DEFAULT 0 NOT NULL,
    last_watched bigint DEFAULT 0 NOT NULL,
    progress_key text NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL
)
WITH (autovacuum_vacuum_cost_limit='1000', autovacuum_vacuum_cost_delay='5', autovacuum_vacuum_scale_factor='0.02', autovacuum_analyze_scale_factor='0.01', autovacuum_vacuum_threshold='50', autovacuum_analyze_threshold='50');

--
-- Name: sync_pull_watch_progress(integer, bigint, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_watch_progress(p_profile_id integer DEFAULT 1, p_since_last_watched bigint DEFAULT NULL::bigint, p_limit integer DEFAULT NULL::integer) RETURNS SETOF public.watch_progress
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_uid uuid := (select auth.uid());
  v_owner uuid;
  v_headers jsonb := coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  v_limit integer;
  v_returned_count integer := 0;
  v_max_last_watched bigint;
begin
  set local statement_timeout = '30s';

  v_owner := public.get_sync_owner();

  v_limit := case
    when p_limit is null or p_limit <= 0 then null
    else p_limit
  end;

  if p_since_last_watched is null then
    create temporary table pg_temp._watch_progress_pull_result on commit drop as
    select *
    from public.watch_progress
    where user_id = v_owner
      and profile_id = p_profile_id
    order by last_watched desc
    limit v_limit;
  else
    create temporary table pg_temp._watch_progress_pull_result on commit drop as
    select *
    from public.watch_progress
    where user_id = v_owner
      and profile_id = p_profile_id
      and last_watched > p_since_last_watched
    order by last_watched desc
    limit v_limit;
  end if;

  select count(*)::integer, max(last_watched)
    into v_returned_count, v_max_last_watched
  from pg_temp._watch_progress_pull_result;


  return query select * from pg_temp._watch_progress_pull_result;
end;
$$;

--
-- Name: sync_pull_watch_progress_delta(integer, bigint, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_watch_progress_delta(p_profile_id integer DEFAULT 1, p_since_event_id bigint DEFAULT 0, p_limit integer DEFAULT 1000) RETURNS TABLE(event_id bigint, operation text, progress_key text, content_id text, content_type text, video_id text, season integer, episode integer, "position" bigint, duration bigint, last_watched bigint)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_user_id uuid := public.get_sync_owner();
  v_auth_uid uuid := auth.uid();
  v_headers jsonb := coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  v_limit integer := least(greatest(coalesce(p_limit, 1000), 1), 1000);
  v_returned_count integer := 0;
  v_min_event_id bigint;
  v_max_event_id bigint;
begin
  create temporary table pg_temp._watch_progress_delta_result on commit drop as
  select
    e.event_id,
    e.operation,
    e.progress_key,
    e.content_id,
    e.content_type,
    e.video_id,
    e.season,
    e.episode,
    e.position,
    e.duration,
    e.last_watched
  from public.watch_progress_events e
  where e.user_id = v_user_id
    and e.profile_id = p_profile_id
    and e.event_id > greatest(coalesce(p_since_event_id, 0), 0)
  order by e.event_id asc
  limit v_limit;

  select count(*)::integer, min(r.event_id), max(r.event_id)
    into v_returned_count, v_min_event_id, v_max_event_id
  from pg_temp._watch_progress_delta_result r;


  return query
  select
    r.event_id,
    r.operation,
    r.progress_key,
    r.content_id,
    r.content_type,
    r.video_id,
    r.season,
    r.episode,
    r.position,
    r.duration,
    r.last_watched
  from pg_temp._watch_progress_delta_result r;
end;
$$;

--
-- Name: watched_items; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.watched_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    content_id text NOT NULL,
    content_type text NOT NULL,
    title text DEFAULT ''::text NOT NULL,
    season integer,
    episode integer,
    watched_at bigint NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    profile_id integer DEFAULT 1 NOT NULL
)
WITH (autovacuum_vacuum_cost_limit='1000', autovacuum_vacuum_cost_delay='5', autovacuum_vacuum_scale_factor='0.02', autovacuum_analyze_scale_factor='0.01', autovacuum_vacuum_threshold='50', autovacuum_analyze_threshold='50');

--
-- Name: sync_pull_watched_items(integer, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_watched_items(p_profile_id integer DEFAULT 1, p_page integer DEFAULT 1, p_page_size integer DEFAULT 100000) RETURNS SETOF public.watched_items
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    SELECT * FROM watched_items
    WHERE user_id = get_sync_owner() AND profile_id = p_profile_id
    ORDER BY watched_at DESC
    LIMIT p_page_size
    OFFSET (p_page - 1) * p_page_size;
$$;

--
-- Name: sync_pull_watched_items_delta(integer, bigint, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_pull_watched_items_delta(p_profile_id integer DEFAULT 1, p_since_event_id bigint DEFAULT 0, p_limit integer DEFAULT 1000) RETURNS TABLE(event_id bigint, operation text, content_id text, content_type text, title text, season integer, episode integer, watched_at bigint)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_user_id uuid := public.get_sync_owner();
  v_limit integer := least(greatest(coalesce(p_limit, 1000), 1), 1000);
begin
  return query
  select
    e.event_id,
    e.operation,
    e.content_id,
    e.content_type,
    e.title,
    e.season,
    e.episode,
    e.watched_at
  from public.watched_item_events e
  where e.user_id = v_user_id
    and e.profile_id = p_profile_id
    and e.event_id > greatest(coalesce(p_since_event_id, 0), 0)
  order by e.event_id asc
  limit v_limit;
end;
$$;

--
-- Name: sync_push_addons(jsonb, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_addons(p_addons jsonb, p_profile_id integer DEFAULT 1) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := get_sync_owner();
    v_headers jsonb := coalesce(
        nullif(current_setting('request.headers', true), '')::jsonb,
        '{}'::jsonb
    );
    v_urls text[];
    v_names text[];
    v_enabled_values boolean[];
    v_sort_orders integer[];
    v_url_hashes text[];
    v_old_count integer := 0;
    v_incoming_count integer := 0;
    v_deleted_count integer := 0;
    v_old_hash text;
    v_incoming_hash text;
    v_deleted_hashes jsonb := '[]'::jsonb;
begin
    -- Expand and type the incoming JSON exactly once. The aligned arrays are
    -- reused by the hash comparison, upsert, and delete.
    select
        coalesce(array_agg(i.url order by i.ordinality), array[]::text[]),
        coalesce(array_agg(i.name order by i.ordinality), array[]::text[]),
        coalesce(array_agg(i.enabled order by i.ordinality), array[]::boolean[]),
        coalesce(array_agg(i.sort_order order by i.ordinality), array[]::integer[]),
        coalesce(array_agg(i.url_hash order by i.ordinality), array[]::text[]),
        count(*)::integer,
        encode(
            extensions.digest(
                coalesce(
                    string_agg(
                        jsonb_build_array(
                            i.url,
                            i.name,
                            i.enabled,
                            i.sort_order
                        )::text,
                        E'\n'
                        order by i.url_hash, i.url
                    ),
                    ''
                ),
                'sha256'
            ),
            'hex'
        )
    into
        v_urls,
        v_names,
        v_enabled_values,
        v_sort_orders,
        v_url_hashes,
        v_incoming_count,
        v_incoming_hash
    from (
        select
            e.ordinality,
            (e.item->>'url')::text as url,
            (e.item->>'name')::text as name,
            coalesce((e.item->>'enabled')::boolean, true) as enabled,
            coalesce((e.item->>'sort_order')::integer, 0) as sort_order,
            md5((e.item->>'url')::text) as url_hash
        from jsonb_array_elements(coalesce(p_addons, '[]'::jsonb))
            with ordinality as e(item, ordinality)
    ) as i;

    -- Read the existing profile once, producing both its normalized state hash
    -- and the deletion audit data.
    select
        count(*)::integer,
        encode(
            extensions.digest(
                coalesce(
                    string_agg(
                        jsonb_build_array(
                            a.url,
                            a.name,
                            a.enabled,
                            a.sort_order
                        )::text,
                        E'\n'
                        order by md5(a.url), a.url
                    ),
                    ''
                ),
                'sha256'
            ),
            'hex'
        ),
        count(*) filter (
            where not coalesce(md5(a.url) = any(v_url_hashes), false)
        ),
        coalesce(
            jsonb_agg(md5(a.url) order by md5(a.url)) filter (
                where not coalesce(md5(a.url) = any(v_url_hashes), false)
            ),
            '[]'::jsonb
        )
    into
        v_old_count,
        v_old_hash,
        v_deleted_count,
        v_deleted_hashes
    from public.addons as a
    where a.user_id = v_user_id
      and a.profile_id = p_profile_id;

    -- Identical retries perform no audit insert, upsert, or delete.
    if v_old_count = v_incoming_count
       and v_old_hash = v_incoming_hash then
        return;
    end if;

    insert into public.sync_push_audit_logs (
        surface,
        user_id,
        auth_uid,
        profile_id,
        request_user_agent,
        request_ip,
        request_method,
        request_path,
        old_row_count,
        incoming_row_count,
        deleted_row_count,
        old_payload_hash,
        incoming_payload_hash,
        deleted_item_hashes,
        metadata
    ) values (
        'addons',
        v_user_id,
        auth.uid(),
        p_profile_id,
        coalesce(v_headers->>'user-agent', v_headers->>'User-Agent'),
        nullif(
            split_part(
                coalesce(
                    v_headers->>'x-forwarded-for',
                    v_headers->>'X-Forwarded-For',
                    ''
                ),
                ',',
                1
            ),
            ''
        ),
        current_setting('request.method', true),
        current_setting('request.path', true),
        v_old_count,
        v_incoming_count,
        v_deleted_count,
        v_old_hash,
        v_incoming_hash,
        v_deleted_hashes,
        jsonb_build_object('would_delete_existing_rows', v_deleted_count > 0)
    );

    insert into public.addons (
        user_id,
        url,
        name,
        enabled,
        sort_order,
        profile_id
    )
    select
        v_user_id,
        i.url,
        i.name,
        i.enabled,
        i.sort_order,
        p_profile_id
    from unnest(
        v_urls,
        v_names,
        v_enabled_values,
        v_sort_orders
    ) as i(url, name, enabled, sort_order)
    on conflict (user_id, md5(url), profile_id)
    do update set
        name = excluded.name,
        enabled = excluded.enabled,
        sort_order = excluded.sort_order
    where addons.name is distinct from excluded.name
       or addons.enabled is distinct from excluded.enabled
       or addons.sort_order is distinct from excluded.sort_order;

    delete from public.addons as a
    where a.user_id = v_user_id
      and a.profile_id = p_profile_id
      and not coalesce(md5(a.url) = any(v_url_hashes), false);
end;
$$;

--
-- Name: sync_push_addons(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_addons(p_addons jsonb, p_profile_id integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_push_addons(p_addons, p_profile_id);
end;
$$;

--
-- Name: sync_push_collections(integer, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := get_sync_owner();
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id';
    end if;

    insert into public.collections (
        user_id,
        profile_id,
        collections_json,
        updated_at
    ) values (
        v_user_id,
        p_profile_id,
        coalesce(p_collections_json, '[]'::jsonb),
        now()
    )
    on conflict (user_id, profile_id)
    do update set
        collections_json = excluded.collections_json,
        updated_at = now()
    where public.collections.collections_json is distinct from excluded.collections_json;
end;
$$;

--
-- Name: sync_push_collections(integer, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_push_collections(p_profile_id, p_collections_json);
end;
$$;

--
-- Name: sync_push_home_catalog_settings(integer, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
    perform public.sync_push_home_catalog_settings(p_profile_id, p_settings_json, 'tv'::text);
end;
$$;

--
-- Name: sync_push_home_catalog_settings(integer, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text DEFAULT 'tv'::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid;
begin
    v_user_id := get_sync_owner();
    insert into public.home_catalog_settings (user_id, profile_id, platform, settings_json, updated_at)
    values (v_user_id, p_profile_id, p_platform, p_settings_json, now())
    on conflict (user_id, profile_id, platform)
    do update set
        settings_json = excluded.settings_json,
        updated_at = excluded.updated_at
    where public.home_catalog_settings.settings_json is distinct from excluded.settings_json;
end;
$$;

--
-- Name: sync_push_home_catalog_settings(integer, jsonb, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_push_home_catalog_settings(p_profile_id, p_settings_json, p_platform);
end;
$$;

--
-- Name: sync_push_library(jsonb, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer DEFAULT 1) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE v_user_id uuid := get_sync_owner();
BEGIN
    INSERT INTO library_items (
        user_id, content_id, content_type, name, poster, poster_shape,
        background, description, release_info, imdb_rating, genres,
        addon_base_url, added_at, profile_id
    )
    SELECT
        v_user_id,
        (e->>'content_id')::text,
        (e->>'content_type')::text,
        COALESCE((e->>'name')::text, ''),
        (e->>'poster')::text,
        COALESCE((e->>'poster_shape')::text, 'POSTER'),
        (e->>'background')::text,
        (e->>'description')::text,
        (e->>'release_info')::text,
        (e->>'imdb_rating')::real,
        COALESCE(ARRAY(SELECT jsonb_array_elements_text(e->'genres')), '{}'::text[]),
        (e->>'addon_base_url')::text,
        COALESCE((e->>'added_at')::bigint, 0),
        p_profile_id
    FROM jsonb_array_elements(p_items) AS e
    ON CONFLICT ON CONSTRAINT library_items_user_id_content_id_content_type_profile_id_key
    DO UPDATE SET
        name           = EXCLUDED.name,
        poster         = EXCLUDED.poster,
        poster_shape   = EXCLUDED.poster_shape,
        background     = EXCLUDED.background,
        description    = EXCLUDED.description,
        release_info   = EXCLUDED.release_info,
        imdb_rating    = EXCLUDED.imdb_rating,
        genres         = EXCLUDED.genres,
        addon_base_url = EXCLUDED.addon_base_url,
        added_at       = EXCLUDED.added_at
    WHERE library_items.name IS DISTINCT FROM EXCLUDED.name
       OR library_items.poster IS DISTINCT FROM EXCLUDED.poster
       OR library_items.poster_shape IS DISTINCT FROM EXCLUDED.poster_shape
       OR library_items.background IS DISTINCT FROM EXCLUDED.background
       OR library_items.description IS DISTINCT FROM EXCLUDED.description
       OR library_items.release_info IS DISTINCT FROM EXCLUDED.release_info
       OR library_items.imdb_rating IS DISTINCT FROM EXCLUDED.imdb_rating
       OR library_items.genres IS DISTINCT FROM EXCLUDED.genres
       OR library_items.addon_base_url IS DISTINCT FROM EXCLUDED.addon_base_url
       OR library_items.added_at IS DISTINCT FROM EXCLUDED.added_at;

    DELETE FROM library_items li
    WHERE li.user_id    = v_user_id
      AND li.profile_id = p_profile_id
      AND NOT EXISTS (
          SELECT 1 FROM jsonb_array_elements(p_items) AS e
          WHERE (e->>'content_id')::text   = li.content_id
            AND (e->>'content_type')::text = li.content_type
      );
END;
$$;

--
-- Name: sync_push_library(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_push_library(p_items, p_profile_id);
end;
$$;
CREATE TABLE nuvio_migrations.ntv_parts (part int PRIMARY KEY);
REVOKE ALL ON nuvio_migrations.ntv_parts FROM PUBLIC;
INSERT INTO nuvio_migrations.ntv_parts VALUES (1);
COMMIT;
SELECT 'Partie 1 sur 4 : installée' AS nTV;
