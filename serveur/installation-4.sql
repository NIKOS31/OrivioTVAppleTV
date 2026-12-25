-- nTV, base de synchronisation : partie 4 sur 4
-- D'après NuvioMedia/self-host (licence Apache 2.0), adapté à Supabase.
BEGIN;
SET LOCAL search_path = public, extensions;
SET LOCAL check_function_bodies = false;
DO $$ BEGIN
  IF (SELECT count(*) FROM nuvio_migrations.ntv_parts) <> 3 THEN RAISE EXCEPTION 'Partie 4 : lancez les parties dans l''ordre, une seule fois chacune'; END IF;
END $$;
CREATE FUNCTION public.sync_patch_profile(
    p_profile_id integer,
    p_name text DEFAULT NULL,
    p_avatar_color_hex text DEFAULT NULL,
    p_uses_primary_addons boolean DEFAULT NULL,
    p_uses_primary_plugins boolean DEFAULT NULL,
    p_avatar_url text DEFAULT NULL,
    p_avatar_url_provided boolean DEFAULT false,
    p_avatar_id text DEFAULT NULL,
    p_avatar_id_provided boolean DEFAULT false,
    p_profile_background_id text DEFAULT NULL,
    p_profile_background_id_provided boolean DEFAULT false,
    p_profile_background_url text DEFAULT NULL,
    p_profile_background_url_provided boolean DEFAULT false
)
RETURNS TABLE (
    id uuid,
    user_id uuid,
    profile_index integer,
    name text,
    avatar_color_hex text,
    uses_primary_addons boolean,
    uses_primary_plugins boolean,
    avatar_id text,
    avatar_url text,
    profile_background_id text,
    profile_background_url text,
    created_at timestamptz,
    updated_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
DECLARE
    v_user_id uuid := public.get_sync_owner();
    v_avatar_id text := NULLIF(btrim(COALESCE(p_avatar_id, '')), '');
    v_avatar_url text := NULLIF(btrim(COALESCE(p_avatar_url, '')), '');
    v_background_id text := NULLIF(btrim(COALESCE(p_profile_background_id, '')), '');
    v_background_url text := NULLIF(btrim(COALESCE(p_profile_background_url, '')), '');
BEGIN
    IF p_profile_id < 1 OR p_profile_id > 6 THEN
        RAISE EXCEPTION 'Invalid profile id' USING ERRCODE = '22023';
    END IF;

    IF p_name IS NOT NULL AND btrim(p_name) = '' THEN
        RAISE EXCEPTION 'Profile name cannot be empty' USING ERRCODE = '22023';
    END IF;

    IF p_avatar_url_provided
       AND v_avatar_url IS NOT NULL
       AND (
           char_length(v_avatar_url) > 2048
           OR v_avatar_url !~* '^https?://\S+$'
       ) THEN
        RAISE EXCEPTION 'Enter a valid http:// or https:// avatar image URL'
            USING ERRCODE = '22023';
    END IF;

    IF p_avatar_id_provided
       AND v_avatar_id IS NOT NULL
       AND NOT EXISTS (
           SELECT 1
           FROM public.avatar_catalog AS avatar
           WHERE avatar.id = v_avatar_id
             AND avatar.is_active
       ) THEN
        RAISE EXCEPTION 'This profile avatar is not available on this server'
            USING ERRCODE = '42501';
    END IF;

    IF p_profile_background_url_provided
       AND v_background_url IS NOT NULL
       AND (
           char_length(v_background_url) > 2048
           OR v_background_url !~* '^https?://\S+$'
       ) THEN
        RAISE EXCEPTION 'Enter a valid http:// or https:// profile background image URL'
            USING ERRCODE = '22023';
    END IF;

    IF (p_profile_background_id_provided AND v_background_id IS NOT NULL)
       OR (p_profile_background_url_provided AND v_background_url IS NOT NULL) THEN
        RAISE EXCEPTION 'Profile backgrounds are not available on self-hosted Nuvio'
            USING ERRCODE = '0A000';
    END IF;

    IF p_name IS NULL
       AND p_avatar_color_hex IS NULL
       AND p_uses_primary_addons IS NULL
       AND p_uses_primary_plugins IS NULL
       AND NOT p_avatar_url_provided
       AND NOT p_avatar_id_provided THEN
        RETURN QUERY
        SELECT
            profile.id,
            profile.user_id,
            profile.profile_index,
            profile.name,
            profile.avatar_color_hex,
            profile.uses_primary_addons,
            profile.uses_primary_plugins,
            profile.avatar_id,
            profile.avatar_url,
            NULL::text,
            NULL::text,
            profile.created_at,
            profile.updated_at
        FROM public.profiles AS profile
        WHERE profile.user_id = v_user_id
          AND profile.profile_index = p_profile_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0002';
        END IF;
        RETURN;
    END IF;

    RETURN QUERY
    UPDATE public.profiles AS profile
    SET
        name = CASE
            WHEN p_name IS NULL THEN profile.name
            ELSE btrim(p_name)
        END,
        avatar_color_hex = CASE
            WHEN p_avatar_color_hex IS NULL THEN profile.avatar_color_hex
            ELSE btrim(p_avatar_color_hex)
        END,
        uses_primary_addons = CASE
            WHEN profile.profile_index = 1 THEN false
            ELSE COALESCE(p_uses_primary_addons, profile.uses_primary_addons)
        END,
        uses_primary_plugins = CASE
            WHEN profile.profile_index = 1 THEN false
            ELSE COALESCE(p_uses_primary_plugins, profile.uses_primary_plugins)
        END,
        avatar_id = CASE
            WHEN p_avatar_url_provided AND v_avatar_url IS NOT NULL THEN NULL
            WHEN p_avatar_id_provided THEN v_avatar_id
            WHEN p_avatar_url_provided THEN NULL
            ELSE profile.avatar_id
        END,
        avatar_url = CASE
            WHEN p_avatar_url_provided THEN v_avatar_url
            WHEN p_avatar_id_provided THEN NULL
            ELSE profile.avatar_url
        END,
        updated_at = now()
    WHERE profile.user_id = v_user_id
      AND profile.profile_index = p_profile_id
    RETURNING
        profile.id,
        profile.user_id,
        profile.profile_index,
        profile.name,
        profile.avatar_color_hex,
        profile.uses_primary_addons,
        profile.uses_primary_plugins,
        profile.avatar_id,
        profile.avatar_url,
        NULL::text,
        NULL::text,
        profile.created_at,
        profile.updated_at;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Profile not found' USING ERRCODE = 'P0002';
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_patch_profile(
    integer,
    text,
    text,
    boolean,
    boolean,
    text,
    boolean,
    text,
    boolean,
    text,
    boolean,
    text,
    boolean
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.sync_patch_profile(
    integer,
    text,
    text,
    boolean,
    boolean,
    text,
    boolean,
    text,
    boolean,
    text,
    boolean,
    text,
    boolean
) TO authenticated, service_role;

COMMENT ON FUNCTION public.sync_patch_profile(
    integer,
    text,
    text,
    boolean,
    boolean,
    text,
    boolean,
    text,
    boolean,
    text,
    boolean,
    text,
    boolean
) IS
    'Updates only profile fields explicitly changed by the account dashboard. Self-hosted servers accept catalog or custom avatars and do not expose membership backgrounds.';

-- Existing PostgREST containers should expose the new RPC immediately after
-- an upgrade, without requiring operators to restart the stack.
NOTIFY pgrst, 'reload schema';

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000010')
ON CONFLICT (version) DO NOTHING;

-- Client sync changes that shipped on the hosted backend after
-- 00000000000010. Hosted-only features (memberships, profile backgrounds,
-- supporter tooling) stay out of self-hosted Nuvio.

-------------------------------------------------------------------------------
-- Profile pushes must never delete profiles.
--
-- A profile payload can be empty or incomplete after a failed pull, a stale
-- client cache, or a retry from another device. The previous implementation
-- deleted every profile missing from the payload, and the profile cleanup
-- trigger then removed all of that profile's data. Treat the payload as a set
-- of upserts. Deleting a profile goes through sync_delete_profile_data.
-------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sync_push_profiles(
    p_profiles jsonb,
    p_client_max_profiles integer
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
declare
    v_user_id uuid := get_sync_owner();
begin
    if p_client_max_profiles < 1 or p_client_max_profiles > 6 then
        raise exception 'Invalid client max profiles';
    end if;

    with incoming as (
        select
            row_number() over () as payload_order,
            (e->>'profile_index')::integer as profile_index,
            coalesce((e->>'name')::text, '') as name,
            coalesce((e->>'avatar_color_hex')::text, '#1E88E5') as avatar_color_hex,
            case when (e->>'profile_index')::integer = 1 then false
                 else coalesce((e->>'uses_primary_addons')::boolean, false)
            end as uses_primary_addons,
            case when (e->>'profile_index')::integer = 1 then false
                 else coalesce((e->>'uses_primary_plugins')::boolean, false)
            end as uses_primary_plugins,
            nullif(trim(coalesce(e->>'avatar_id', '')), '') as avatar_id,
            e ? 'avatar_url' as avatar_url_provided,
            nullif(trim(coalesce(e->>'avatar_url', '')), '') as avatar_url
        from jsonb_array_elements(coalesce(p_profiles, '[]'::jsonb)) as e
    ),
    validated as (
        select distinct on (profile_index) *
        from incoming
        where profile_index between 1 and 6
        order by profile_index, payload_order desc
    )
    insert into public.profiles (
        user_id,
        profile_index,
        profile_id,
        name,
        avatar_color_hex,
        uses_primary_addons,
        uses_primary_plugins,
        avatar_id,
        avatar_url,
        pin_enabled,
        pin_hash,
        pin_updated_at,
        failed_pin_attempts,
        pin_locked_until
    )
    select
        v_user_id,
        v.profile_index,
        v.profile_index,
        v.name,
        v.avatar_color_hex,
        v.uses_primary_addons,
        v.uses_primary_plugins,
        case when v.avatar_url is not null then null else v.avatar_id end,
        v.avatar_url,
        false,
        null,
        null,
        0,
        null
    from validated v
    on conflict (user_id, profile_index)
    do update set
        profile_id = excluded.profile_id,
        name = excluded.name,
        avatar_color_hex = excluded.avatar_color_hex,
        uses_primary_addons = excluded.uses_primary_addons,
        uses_primary_plugins = excluded.uses_primary_plugins,
        avatar_url = case
            when excluded.avatar_url is not null then excluded.avatar_url
            when exists (
                select 1
                from validated v
                where v.profile_index = excluded.profile_index
                  and v.avatar_url_provided
            ) then null
            else profiles.avatar_url
        end,
        avatar_id = case
            when excluded.avatar_url is not null then null
            when exists (
                select 1
                from validated v
                where v.profile_index = excluded.profile_index
                  and v.avatar_url_provided
            ) then excluded.avatar_id
            else coalesce(excluded.avatar_id, profiles.avatar_id)
        end,
        updated_at = now();
end;
$function$;

COMMENT ON FUNCTION public.sync_push_profiles(jsonb, integer) IS
    'Upserts supplied profiles without deleting omitted profiles. Use sync_delete_profile_data(integer) for explicit deletion.';

-------------------------------------------------------------------------------
-- Report settings conflicts as HTTP 409.
--
-- SQLSTATE 40001 (serialization_failure) makes PostgREST retry the whole
-- transaction, so a stale dashboard save retried forever and held pool
-- connections. PT409 returns the same message as HTTP 409 and is not retried.
-------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sync_push_profile_settings_blob_guarded(
    p_profile_id integer,
    p_settings_json jsonb,
    p_platform text,
    p_expected_updated_at timestamptz
)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
DECLARE
    v_user_id uuid := public.get_sync_owner();
    v_current_updated_at timestamptz;
    v_saved_updated_at timestamptz;
BEGIN
    IF p_profile_id < 1 OR p_profile_id > 6 THEN
        RAISE EXCEPTION 'Invalid profile id' USING ERRCODE = '22023';
    END IF;

    SELECT settings.updated_at
    INTO v_current_updated_at
    FROM public.profile_settings_blobs AS settings
    WHERE settings.user_id = v_user_id
      AND settings.profile_id = p_profile_id
      AND settings.platform = p_platform
    FOR UPDATE;

    IF FOUND THEN
        IF p_expected_updated_at IS NULL
           OR v_current_updated_at IS DISTINCT FROM p_expected_updated_at THEN
            RAISE EXCEPTION 'Settings changed on another device. Reload and try again.'
                USING ERRCODE = 'PT409';
        END IF;
    ELSIF p_expected_updated_at IS NOT NULL THEN
        RAISE EXCEPTION 'Settings changed on another device. Reload and try again.'
            USING ERRCODE = 'PT409';
    END IF;

    PERFORM public.sync_push_profile_settings_blob(
        p_profile_id,
        p_settings_json,
        p_platform
    );

    SELECT settings.updated_at
    INTO v_saved_updated_at
    FROM public.profile_settings_blobs AS settings
    WHERE settings.user_id = v_user_id
      AND settings.profile_id = p_profile_id
      AND settings.platform = p_platform;

    RETURN v_saved_updated_at;
END;
$$;

-------------------------------------------------------------------------------
-- Ignore stale watch-progress pushes.
--
-- A client with an old cache must not move progress backwards, resurrect
-- progress that another device removed, or reopen an item that was marked
-- watched after the pushed position was recorded.
-------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer DEFAULT 1)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
declare
  v_uid uuid := (select auth.uid());
  v_owner uuid;
  v_headers jsonb := coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  v_min_position_delta_ms constant bigint := 15000;
  v_min_progress_update_interval_ms constant bigint := 30000;
  v_min_watched_update_interval_ms constant bigint := 60000;
  v_incoming_count integer := 0;
  v_normalized_count integer := 0;
  v_inserted_progress_count integer := 0;
  v_updated_progress_count integer := 0;
  v_inserted_watched_count integer := 0;
  v_updated_watched_count integer := 0;
  v_inserted_watched_event_count integer := 0;
  v_payload_hash text;
begin
  set local statement_timeout = '30s';

  v_owner := public.get_sync_owner();

  with normalized as (
    select
      incoming.content_id,
      incoming.content_type,
      incoming.video_id,
      incoming.season,
      incoming.episode,
      incoming.position,
      incoming.duration,
      incoming.last_watched,
      coalesce(
        nullif(incoming.payload_progress_key, ''),
        case
          when incoming.season is not null and incoming.episode is not null
            then incoming.content_id || '_s' || incoming.season || 'e' || incoming.episode
          else incoming.content_id
        end
      ) as progress_key
    from (
      select
        (e->>'content_id')::text as content_id,
        coalesce((e->>'content_type')::text, '') as content_type,
        coalesce((e->>'video_id')::text, '') as video_id,
        nullif(e->>'season', '')::integer as season,
        nullif(e->>'episode', '')::integer as episode,
        coalesce(nullif(e->>'position', '')::bigint, 0) as position,
        coalesce(nullif(e->>'duration', '')::bigint, 0) as duration,
        coalesce(nullif(e->>'last_watched', '')::bigint, 0) as last_watched,
        nullif((e->>'progress_key')::text, '') as payload_progress_key
      from jsonb_array_elements(coalesce(p_entries, '[]'::jsonb)) as e
      where coalesce((e->>'content_id')::text, '') <> ''
    ) incoming
  ), dedup as (
    select distinct on (progress_key)
      content_id,
      content_type,
      video_id,
      season,
      episode,
      position,
      duration,
      last_watched,
      progress_key
    from normalized
    where coalesce(progress_key, '') <> ''
    order by progress_key, last_watched desc
  ), dedup_count as (
    select count(*)::integer as count from dedup
  ), eligible as (
    select d.*
    from dedup d
    cross join lateral (
      select case
        when d.content_id in ('tmdb', 'kitsu')
          and d.content_type = 'movie'
          and d.video_id ~ '^\d+$'
          then d.content_id || ':' || d.video_id
        else d.content_id
      end as content_id
    ) identity
    cross join lateral (
      select case
        when d.season is not null and d.episode is not null
          then identity.content_id || '_s' || d.season || 'e' || d.episode
        else identity.content_id
      end as progress_key
    ) canonical
    left join public.watch_progress current_progress
      on current_progress.user_id = v_owner
      and current_progress.profile_id = p_profile_id
      and current_progress.progress_key = canonical.progress_key
    where (
      current_progress.progress_key is null
      or d.last_watched >= current_progress.last_watched
    )
      and (
        (d.duration > 0 and d.position >= d.duration * 0.9)
        or not exists (
          select 1
          from public.watched_items watched
          where watched.user_id = v_owner
            and watched.profile_id = p_profile_id
            and watched.content_id = identity.content_id
            and coalesce(watched.season, -1) = coalesce(d.season, -1)
            and coalesce(watched.episode, -1) = coalesce(d.episode, -1)
            and watched.watched_at >= d.last_watched
        )
      )
      and case
        when current_progress.progress_key is not null then true
        else not exists (
          select 1
          from public.watch_progress_events event
          where event.user_id = v_owner
            and event.profile_id = p_profile_id
            and event.progress_key = canonical.progress_key
            and event.operation = 'delete'
            and event.created_at >= to_timestamp(d.last_watched / 1000.0)
        )
      end
  ), inserted_progress as (
    insert into public.watch_progress (
      user_id,
      content_id,
      content_type,
      video_id,
      season,
      episode,
      position,
      duration,
      last_watched,
      progress_key,
      profile_id
    )
    select
      v_owner,
      d.content_id,
      d.content_type,
      d.video_id,
      d.season,
      d.episode,
      d.position,
      d.duration,
      d.last_watched,
      d.progress_key,
      p_profile_id
    from eligible d
    on conflict (user_id, profile_id, progress_key) do nothing
    returning 1
  ), updated_progress as (
    update public.watch_progress wp
    set
      content_id = d.content_id,
      content_type = d.content_type,
      video_id = d.video_id,
      season = d.season,
      episode = d.episode,
      position = d.position,
      duration = d.duration,
      last_watched = d.last_watched
    from eligible d
    where wp.user_id = v_owner
      and wp.profile_id = p_profile_id
      and wp.progress_key = d.progress_key
      and d.last_watched >= wp.last_watched
      and (
        wp.content_id is distinct from d.content_id
        or wp.content_type is distinct from d.content_type
        or wp.video_id is distinct from d.video_id
        or wp.season is distinct from d.season
        or wp.episode is distinct from d.episode
        or wp.duration is distinct from d.duration
        or (
          (
            wp.position is distinct from d.position
            or wp.last_watched is distinct from d.last_watched
          )
          and (
            abs(wp.position - d.position) >= v_min_position_delta_ms
            or d.last_watched >= wp.last_watched + v_min_progress_update_interval_ms
            or (
              d.duration >= 60000
              and d.position >= (d.duration * 0.9)
              and not (
                wp.duration >= 60000
                and wp.position >= (wp.duration * 0.9)
              )
            )
          )
        )
      )
    returning 1
  ), completed as (
    select distinct on (content_id, coalesce(season, -1), coalesce(episode, -1))
      content_id,
      case
        when coalesce(nullif(content_type, ''), '') <> '' then content_type
        when season is not null and episode is not null then 'series'
        else 'movie'
      end as content_type,
      season,
      episode,
      case
        when last_watched between 946684800000
          and (extract(epoch from (now() + interval '1 day')) * 1000)::bigint
          then last_watched
        else (extract(epoch from now()) * 1000)::bigint
      end as watched_at
    from eligible
    where duration >= 60000
      and position >= (duration * 0.9)
    order by content_id, coalesce(season, -1), coalesce(episode, -1), last_watched desc
  ), inserted_watched as (
    insert into public.watched_items (
      user_id,
      content_id,
      content_type,
      title,
      season,
      episode,
      watched_at,
      profile_id
    )
    select
      v_owner,
      c.content_id,
      c.content_type,
      '',
      c.season,
      c.episode,
      c.watched_at,
      p_profile_id
    from completed c
    on conflict (user_id, content_id, coalesce(season, -1), coalesce(episode, -1), profile_id) do nothing
    returning
      user_id,
      profile_id,
      content_id,
      content_type,
      title,
      season,
      episode,
      watched_at
  ), updated_watched as (
    update public.watched_items wi
    set
      content_type = c.content_type,
      watched_at = greatest(wi.watched_at, c.watched_at)
    from completed c
    where wi.user_id = v_owner
      and wi.profile_id = p_profile_id
      and wi.content_id = c.content_id
      and coalesce(wi.season, -1) = coalesce(c.season, -1)
      and coalesce(wi.episode, -1) = coalesce(c.episode, -1)
      and (
        wi.content_type is distinct from c.content_type
        or c.watched_at >= wi.watched_at + v_min_watched_update_interval_ms
      )
    returning
      wi.user_id,
      wi.profile_id,
      wi.content_id,
      wi.content_type,
      wi.title,
      wi.season,
      wi.episode,
      wi.watched_at
  ), watched_changes as (
    select * from inserted_watched
    union all
    select * from updated_watched
  ), inserted_watched_events as (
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
      w.user_id,
      w.profile_id,
      'upsert',
      w.content_id,
      w.content_type,
      w.title,
      w.season,
      w.episode,
      w.watched_at
    from watched_changes w
    returning 1
  )
  select
    (select count from dedup_count),
    (select count(*)::integer from inserted_progress),
    (select count(*)::integer from updated_progress),
    (select count(*)::integer from inserted_watched),
    (select count(*)::integer from updated_watched),
    (select count(*)::integer from inserted_watched_events)
  into
    v_normalized_count,
    v_inserted_progress_count,
    v_updated_progress_count,
    v_inserted_watched_count,
    v_updated_watched_count,
    v_inserted_watched_event_count;
end;
$function$;

-------------------------------------------------------------------------------
-- Sync library title logos.
-------------------------------------------------------------------------------
ALTER TABLE public.library_items ADD COLUMN IF NOT EXISTS logo text;

ALTER TABLE public.library_item_events ADD COLUMN IF NOT EXISTS logo text;

CREATE OR REPLACE FUNCTION public.record_library_item_delta_event()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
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
            logo,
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
            old.logo,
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
        logo,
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
        new.logo,
        new.description,
        new.release_info,
        new.imdb_rating,
        coalesce(new.genres, '{}'::text[]),
        new.addon_base_url,
        coalesce(new.added_at, 0)
    );
    return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer DEFAULT 1)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
DECLARE v_user_id uuid := get_sync_owner();
BEGIN
    INSERT INTO library_items (
        user_id, content_id, content_type, name, poster, poster_shape,
        background, logo, description, release_info, imdb_rating, genres,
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
        NULLIF(BTRIM(e->>'logo'), ''),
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
        logo           = COALESCE(EXCLUDED.logo, library_items.logo),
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
       OR library_items.logo IS DISTINCT FROM COALESCE(EXCLUDED.logo, library_items.logo)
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
$function$;

CREATE OR REPLACE FUNCTION public.sync_push_library_items(p_items jsonb, p_profile_id integer DEFAULT 1, p_origin_client_id text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
declare
    v_user_id uuid := public.get_sync_owner();
begin
    if p_profile_id is null or p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id';
    end if;

    perform public.sync_set_origin_client_id(p_origin_client_id);

    with normalized as (
        select
            e.ordinality,
            (e.item->>'content_id')::text as content_id,
            (e.item->>'content_type')::text as content_type,
            coalesce((e.item->>'name')::text, '') as name,
            (e.item->>'poster')::text as poster,
            coalesce((e.item->>'poster_shape')::text, 'POSTER') as poster_shape,
            (e.item->>'background')::text as background,
            nullif(btrim(e.item->>'logo'), '') as logo,
            (e.item->>'description')::text as description,
            (e.item->>'release_info')::text as release_info,
            nullif(e.item->>'imdb_rating', '')::real as imdb_rating,
            case
                when jsonb_typeof(e.item->'genres') = 'array'
                    then array(select jsonb_array_elements_text(e.item->'genres'))
                else '{}'::text[]
            end as genres,
            (e.item->>'addon_base_url')::text as addon_base_url,
            coalesce(nullif(e.item->>'added_at', '')::bigint, 0) as added_at
        from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
            with ordinality as e(item, ordinality)
        where btrim(coalesce(e.item->>'content_id', '')) <> ''
          and btrim(coalesce(e.item->>'content_type', '')) <> ''
    ), deduplicated as (
        select distinct on (content_id, content_type)
            content_id,
            content_type,
            name,
            poster,
            poster_shape,
            background,
            logo,
            description,
            release_info,
            imdb_rating,
            genres,
            addon_base_url,
            added_at
        from normalized
        order by content_id, content_type, ordinality desc
    )
    insert into public.library_items (
        user_id,
        profile_id,
        content_id,
        content_type,
        name,
        poster,
        poster_shape,
        background,
        logo,
        description,
        release_info,
        imdb_rating,
        genres,
        addon_base_url,
        added_at
    )
    select
        v_user_id,
        p_profile_id,
        d.content_id,
        d.content_type,
        d.name,
        d.poster,
        d.poster_shape,
        d.background,
        d.logo,
        d.description,
        d.release_info,
        d.imdb_rating,
        d.genres,
        d.addon_base_url,
        d.added_at
    from deduplicated d
    on conflict on constraint library_items_user_id_content_id_content_type_profile_id_key
    do update set
        name = excluded.name,
        poster = excluded.poster,
        poster_shape = excluded.poster_shape,
        background = excluded.background,
        logo = coalesce(excluded.logo, library_items.logo),
        description = excluded.description,
        release_info = excluded.release_info,
        imdb_rating = excluded.imdb_rating,
        genres = excluded.genres,
        addon_base_url = excluded.addon_base_url,
        added_at = excluded.added_at,
        updated_at = now()
    where library_items.name is distinct from excluded.name
       or library_items.poster is distinct from excluded.poster
       or library_items.poster_shape is distinct from excluded.poster_shape
       or library_items.background is distinct from excluded.background
       or library_items.logo is distinct from coalesce(excluded.logo, library_items.logo)
       or library_items.description is distinct from excluded.description
       or library_items.release_info is distinct from excluded.release_info
       or library_items.imdb_rating is distinct from excluded.imdb_rating
       or library_items.genres is distinct from excluded.genres
       or library_items.addon_base_url is distinct from excluded.addon_base_url
       or library_items.added_at is distinct from excluded.added_at;
end;
$function$;

-- The delta result gains a column, which CREATE OR REPLACE cannot change.
DROP FUNCTION IF EXISTS public.sync_pull_library_delta(integer, bigint, integer);

CREATE FUNCTION public.sync_pull_library_delta(
    p_profile_id integer DEFAULT 1,
    p_since_event_id bigint DEFAULT 0,
    p_limit integer DEFAULT 1000
)
RETURNS TABLE (
    event_id bigint,
    operation text,
    content_id text,
    content_type text,
    name text,
    poster text,
    poster_shape text,
    background text,
    description text,
    release_info text,
    imdb_rating real,
    genres text[],
    addon_base_url text,
    added_at bigint,
    logo text
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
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
        e.added_at,
        e.logo
    from public.library_item_events e
    where e.user_id = public.get_sync_owner()
      and e.profile_id = p_profile_id
      and e.event_id > greatest(coalesce(p_since_event_id, 0), 0)
    order by e.event_id asc
    limit least(greatest(coalesce(p_limit, 1000), 1), 1000);
$function$;

REVOKE ALL ON FUNCTION public.sync_pull_library_delta(integer, bigint, integer) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.sync_pull_library_delta(integer, bigint, integer) TO authenticated, service_role;

-------------------------------------------------------------------------------
-- Store TV subtitle colors in the integer format the TV app reads.
--
-- Other clients may write #RRGGBB or #AARRGGBB strings into TV settings.
-------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.normalize_tv_subtitle_colors(p_settings jsonb)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE STRICT
SET search_path = ''
AS $function$
DECLARE
    v_settings jsonb := p_settings;
    v_key text;
    v_entry jsonb;
    v_text text;
    v_color bigint;
BEGIN
    IF jsonb_typeof(p_settings #> '{features,player_settings}') IS DISTINCT FROM 'object' THEN
        RETURN p_settings;
    END IF;
    FOREACH v_key IN ARRAY ARRAY['subtitle_text_color', 'subtitle_background_color', 'subtitle_outline_color']
    LOOP
        v_entry := p_settings #> ARRAY['features', 'player_settings', v_key];
        IF v_entry->>'type' IS NULL THEN
            CONTINUE;
        END IF;
        IF v_entry->>'type' NOT IN ('int', 'string') THEN
            RAISE EXCEPTION 'Invalid TV subtitle color type for %', v_key USING ERRCODE = '22023';
        END IF;
        v_text := btrim(v_entry->>'value');
        IF v_text ~ '^#[0-9A-Fa-f]{8}$' THEN
            v_color := ('x' || substr(v_text, 2))::bit(32)::bigint;
        ELSIF v_text ~ '^#[0-9A-Fa-f]{6}$' THEN
            v_color := ('xFF' || substr(v_text, 2))::bit(32)::bigint;
        ELSIF v_text ~ '^-?[0-9]{1,10}$' THEN
            v_color := v_text::bigint;
        ELSE
            RAISE EXCEPTION 'Invalid TV subtitle color value for %', v_key USING ERRCODE = '22023';
        END IF;
        IF v_color < -2147483648 OR v_color > 4294967295 THEN
            RAISE EXCEPTION 'TV subtitle color out of range for %', v_key USING ERRCODE = '22023';
        END IF;
        IF v_color > 2147483647 THEN
            v_color := v_color - 4294967296;
        END IF;
        v_settings := jsonb_set(
            v_settings,
            ARRAY['features', 'player_settings', v_key],
            v_entry || jsonb_build_object('type', 'int', 'value', v_color::integer),
            false
        );
    END LOOP;
    RETURN v_settings;
END;
$function$;

CREATE OR REPLACE FUNCTION public.normalize_tv_profile_settings_colors()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    NEW.settings_json := public.normalize_tv_subtitle_colors(NEW.settings_json);
    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.normalize_tv_subtitle_colors(jsonb) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.normalize_tv_profile_settings_colors() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS normalize_tv_subtitle_colors ON public.profile_settings_blobs;

CREATE TRIGGER normalize_tv_subtitle_colors
BEFORE INSERT OR UPDATE OF settings_json, platform ON public.profile_settings_blobs
FOR EACH ROW
WHEN (NEW.platform = 'tv')
EXECUTE FUNCTION public.normalize_tv_profile_settings_colors();

-------------------------------------------------------------------------------
-- Sync Jellyfin and Emby servers per profile.
-------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.media_servers (
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    profile_id integer NOT NULL,
    servers_json jsonb NOT NULL DEFAULT '[]'::jsonb,
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT media_servers_pkey PRIMARY KEY (user_id, profile_id),
    CONSTRAINT media_servers_profile_id_range CHECK (profile_id BETWEEN 1 AND 6),
    CONSTRAINT media_servers_servers_json_array CHECK (jsonb_typeof(servers_json) = 'array')
);

ALTER TABLE public.media_servers ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can manage own media servers" ON public.media_servers;

CREATE POLICY "Users can manage own media servers"
ON public.media_servers
TO authenticated
USING ((SELECT auth.uid()) = user_id)
WITH CHECK ((SELECT auth.uid()) = user_id);

-- Server entries include access tokens. Clients use the RPCs below.
REVOKE ALL ON TABLE public.media_servers FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.sync_normalize_media_server(p_server jsonb)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $function$
declare
    v_field text;
    v_limit integer;
    v_value text;
    v_result jsonb := '{}'::jsonb;
    v_libraries jsonb := '[]'::jsonb;
    v_library jsonb;
    v_library_id text;
    v_library_ids text[] := array[]::text[];
begin
    if p_server is null or jsonb_typeof(p_server) <> 'object' then
        raise exception 'Invalid media server entry'
            using errcode = '22023';
    end if;

    for v_field, v_limit in
        select field, max_length
        from (values
            ('id', 64),
            ('provider_id', 32),
            ('name', 256),
            ('address', 2048),
            ('remote_server_id', 256),
            ('remote_user_id', 256),
            ('user_name', 256),
            ('token', 1024)
        ) as fields(field, max_length)
    loop
        if jsonb_typeof(p_server -> v_field) is distinct from 'string' then
            raise exception 'Invalid media server field: %', v_field
                using errcode = '22023';
        end if;
        v_value := btrim(p_server ->> v_field);
        if length(v_value) > v_limit or (v_value = '' and v_field <> 'name') then
            raise exception 'Invalid media server field: %', v_field
                using errcode = '22023';
        end if;
        v_result := v_result || jsonb_build_object(v_field, v_value);
    end loop;

    if v_result ->> 'provider_id' not in ('jellyfin', 'emby') then
        raise exception 'Unsupported media server provider: %', v_result ->> 'provider_id'
            using errcode = '22023';
    end if;

    if jsonb_typeof(p_server -> 'enabled') is distinct from 'boolean'
        or jsonb_typeof(p_server -> 'use_catalog_metadata') is distinct from 'boolean'
        or jsonb_typeof(p_server -> 'libraries') is distinct from 'array'
    then
        raise exception 'Invalid media server settings'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_server -> 'libraries') > 500 then
        raise exception 'Too many media server libraries'
            using errcode = '22023';
    end if;

    for v_library in
        select value
        from jsonb_array_elements(p_server -> 'libraries')
    loop
        if jsonb_typeof(v_library) <> 'object'
            or jsonb_typeof(v_library -> 'id') is distinct from 'string'
            or jsonb_typeof(v_library -> 'name') is distinct from 'string'
            or jsonb_typeof(v_library -> 'kind') is distinct from 'string'
            or jsonb_typeof(v_library -> 'selected') is distinct from 'boolean'
            or v_library ->> 'kind' not in ('movie', 'series', 'collection', 'mixed')
        then
            raise exception 'Invalid media server library'
                using errcode = '22023';
        end if;

        v_library_id := btrim(v_library ->> 'id');
        if v_library_id = ''
            or length(v_library_id) > 256
            or length(v_library ->> 'name') > 256
            or v_library_id = any(v_library_ids)
        then
            raise exception 'Invalid media server library'
                using errcode = '22023';
        end if;
        v_library_ids := array_append(v_library_ids, v_library_id);

        v_libraries := v_libraries || jsonb_build_array(jsonb_build_object(
            'id', v_library_id,
            'name', btrim(v_library ->> 'name'),
            'kind', v_library ->> 'kind',
            'selected', v_library -> 'selected'
        ));
    end loop;

    return v_result || jsonb_build_object(
        'libraries', v_libraries,
        'enabled', p_server -> 'enabled',
        'use_catalog_metadata', p_server -> 'use_catalog_metadata'
    ) || case
        when jsonb_typeof(p_server -> 'import_watch_state') = 'boolean'
            then jsonb_build_object('import_watch_state', p_server -> 'import_watch_state')
        else '{}'::jsonb
    end;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_push_media_servers(
    p_profile_id integer,
    p_servers jsonb,
    p_origin_client_id text
)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
declare
    v_user_id uuid := public.get_sync_owner();
    v_item jsonb;
    v_key text;
    v_keys text[] := array[]::text[];
    v_servers jsonb := '[]'::jsonb;
    v_updated_at timestamptz;
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id'
            using errcode = '22023';
    end if;

    if p_servers is null or jsonb_typeof(p_servers) <> 'array' then
        raise exception 'Media servers must be an array'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_servers) > 16 then
        raise exception 'Too many media servers'
            using errcode = '22023';
    end if;

    perform public.sync_set_origin_client_id(p_origin_client_id);

    for v_item in
        select value
        from jsonb_array_elements(p_servers)
    loop
        v_item := public.sync_normalize_media_server(v_item);
        v_key := (v_item ->> 'provider_id') || '|' || (v_item ->> 'remote_server_id') || '|' || (v_item ->> 'remote_user_id');
        if v_key = any(v_keys) then
            raise exception 'Duplicate media server'
                using errcode = '22023';
        end if;
        v_keys := array_append(v_keys, v_key);
        v_servers := v_servers || jsonb_build_array(v_item);
    end loop;

    insert into public.media_servers (user_id, profile_id, servers_json, updated_at)
    values (v_user_id, p_profile_id, v_servers, now())
    on conflict (user_id, profile_id)
    do update set
        servers_json = excluded.servers_json,
        updated_at = now()
    where public.media_servers.servers_json is distinct from excluded.servers_json
    returning public.media_servers.updated_at into v_updated_at;

    if v_updated_at is null then
        select ms.updated_at into v_updated_at
        from public.media_servers ms
        where ms.user_id = v_user_id
          and ms.profile_id = p_profile_id;
    end if;

    return v_updated_at;
end;
$function$;

CREATE OR REPLACE FUNCTION public.sync_pull_media_servers(p_profile_id integer)
RETURNS TABLE (servers_json jsonb, updated_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
declare
    v_user_id uuid := public.get_sync_owner();
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id'
            using errcode = '22023';
    end if;

    return query
    select ms.servers_json, ms.updated_at
    from public.media_servers ms
    where ms.user_id = v_user_id
      and ms.profile_id = p_profile_id;
end;
$function$;

REVOKE ALL ON FUNCTION public.sync_normalize_media_server(jsonb) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.sync_push_media_servers(integer, jsonb, text) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.sync_pull_media_servers(integer) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.sync_push_media_servers(integer, jsonb, text) TO authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.sync_pull_media_servers(integer) TO authenticated, service_role;

-- Remove a deleted profile's media servers together with its other data.
CREATE OR REPLACE FUNCTION public.delete_profile_scoped_data(
    p_user_id uuid,
    p_profile_id integer
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $function$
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

    delete from public.media_servers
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
$function$;

-------------------------------------------------------------------------------
-- Device linking with short user codes.
--
-- A device shows a six-character code and polls with poll_tv_login_session as
-- before. A signed-in account looks up and approves the code.
-------------------------------------------------------------------------------
ALTER TABLE public.tv_login_sessions
    ADD COLUMN IF NOT EXISTS user_code text,
    ADD COLUMN IF NOT EXISTS device_type text;

CREATE UNIQUE INDEX IF NOT EXISTS idx_tv_login_sessions_pending_user_code
    ON public.tv_login_sessions (user_code)
    WHERE status = 'pending' AND user_code IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.device_login_code_attempts (
    id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    attempted_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_device_login_code_attempts_user_time
    ON public.device_login_code_attempts (user_id, attempted_at DESC);

ALTER TABLE public.device_login_code_attempts ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.device_login_code_attempts FROM PUBLIC, anon, authenticated;

REVOKE ALL ON SEQUENCE public.device_login_code_attempts_id_seq FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.normalize_device_login_user_code(p_code text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
    SELECT regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g');
$$;

CREATE OR REPLACE FUNCTION public.random_device_login_user_code()
RETURNS text
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
    v_alphabet CONSTANT TEXT := '23456789ABCDEFGHJKMNPQRSTUVWXYZ';
    v_bytes BYTEA := extensions.gen_random_bytes(6);
    v_code TEXT := '';
    v_index INTEGER;
BEGIN
    FOR v_index IN 0..5 LOOP
        v_code := v_code || substr(
            v_alphabet,
            (get_byte(v_bytes, v_index) % length(v_alphabet)) + 1,
            1
        );
    END LOOP;

    RETURN v_code;
END;
$$;

CREATE OR REPLACE FUNCTION public.assert_device_login_code_attempt_allowed(p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(hashtextextended(p_user_id::TEXT, 14873));

    DELETE FROM public.device_login_code_attempts
    WHERE user_id = p_user_id
      AND attempted_at < NOW() - INTERVAL '1 day';

    IF (
        SELECT count(*)
        FROM public.device_login_code_attempts
        WHERE user_id = p_user_id
          AND attempted_at >= NOW() - INTERVAL '5 minutes'
    ) >= 5 THEN
        RAISE EXCEPTION 'Too many device code attempts. Try again in five minutes.';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.start_device_login_session(
    p_device_nonce text,
    p_redirect_base_url text,
    p_device_name text DEFAULT NULL,
    p_device_type text DEFAULT 'device'
)
RETURNS TABLE (
    device_code text,
    user_code text,
    verification_uri text,
    verification_uri_complete text,
    expires_at timestamptz,
    poll_interval_seconds integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
DECLARE
    v_device_code TEXT;
    v_user_code TEXT;
    v_redirect_base_url TEXT;
    v_device_name TEXT;
    v_device_type TEXT;
    v_expires_at TIMESTAMPTZ;
    v_created BOOLEAN := false;
    v_attempt INTEGER;
BEGIN
    IF p_device_nonce IS NULL OR length(trim(p_device_nonce)) < 12 THEN
        RAISE EXCEPTION 'Invalid device nonce';
    END IF;

    v_redirect_base_url := rtrim(trim(coalesce(p_redirect_base_url, '')), '/');
    IF (
        v_redirect_base_url = ''
        OR (
            left(lower(v_redirect_base_url), 8) <> 'https://'
            AND left(lower(v_redirect_base_url), 7) <> 'http://'
        )
        OR position('/link' IN lower(v_redirect_base_url)) = 0
        OR position('?' IN v_redirect_base_url) > 0
        OR position('#' IN v_redirect_base_url) > 0
    ) THEN
        RAISE EXCEPTION 'Invalid device login redirect base URL';
    END IF;

    v_device_name := left(nullif(trim(p_device_name), ''), 120);
    v_device_type := left(coalesce(nullif(lower(trim(p_device_type)), ''), 'device'), 32);

    PERFORM public.expire_old_tv_login_sessions();

    IF (
        SELECT count(*)
        FROM public.tv_login_sessions
        WHERE created_at >= NOW() - INTERVAL '1 minute'
    ) > 200 THEN
        RAISE EXCEPTION 'Rate limit exceeded';
    END IF;

    v_expires_at := NOW() + INTERVAL '5 minutes';

    FOR v_attempt IN 1..10 LOOP
        v_device_code := public.random_tv_login_code();
        v_user_code := public.random_device_login_user_code();

        BEGIN
            INSERT INTO public.tv_login_sessions (
                code,
                user_code,
                device_nonce,
                device_name,
                device_type,
                status,
                expires_at,
                poll_interval_seconds
            )
            VALUES (
                v_device_code,
                v_user_code,
                trim(p_device_nonce),
                v_device_name,
                v_device_type,
                'pending',
                v_expires_at,
                3
            );

            v_created := true;
        EXCEPTION
            WHEN unique_violation THEN
                v_created := false;
        END;

        EXIT WHEN v_created;
    END LOOP;

    IF NOT v_created THEN
        RAISE EXCEPTION 'Unable to create a unique device login code';
    END IF;

    RETURN QUERY
    SELECT
        v_device_code,
        v_user_code,
        v_redirect_base_url,
        v_redirect_base_url || '?code=' || v_user_code,
        v_expires_at,
        3;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_device_login_session(p_user_code text)
RETURNS TABLE (
    success boolean,
    message text,
    user_code text,
    device_name text,
    device_type text,
    expires_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
DECLARE
    v_user_id UUID;
    v_user_code TEXT;
    v_device_name TEXT;
    v_device_type TEXT;
    v_expires_at TIMESTAMPTZ;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    PERFORM public.assert_device_login_code_attempt_allowed(v_user_id);
    PERFORM public.expire_old_tv_login_sessions();

    v_user_code := public.normalize_device_login_user_code(p_user_code);

    SELECT s.device_name, s.device_type, s.expires_at
    INTO v_device_name, v_device_type, v_expires_at
    FROM public.tv_login_sessions s
    WHERE s.user_code = v_user_code
      AND s.status = 'pending'
      AND s.expires_at > NOW()
    ORDER BY s.created_at DESC
    LIMIT 1;

    IF NOT FOUND THEN
        INSERT INTO public.device_login_code_attempts (user_id)
        VALUES (v_user_id);

        RETURN QUERY
        SELECT false, 'Invalid or expired device code'::TEXT, NULL::TEXT, NULL::TEXT, NULL::TEXT, NULL::TIMESTAMPTZ;
        RETURN;
    END IF;

    RETURN QUERY
    SELECT true, 'Device is ready to link'::TEXT, v_user_code, v_device_name, v_device_type, v_expires_at;
END;
$$;

CREATE OR REPLACE FUNCTION public.approve_device_login_session(p_user_code text)
RETURNS TABLE (
    success boolean,
    message text,
    device_name text,
    device_type text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
DECLARE
    v_user_id UUID;
    v_user_code TEXT;
    v_device_name TEXT;
    v_device_type TEXT;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    PERFORM public.assert_device_login_code_attempt_allowed(v_user_id);
    PERFORM public.expire_old_tv_login_sessions();

    v_user_code := public.normalize_device_login_user_code(p_user_code);

    UPDATE public.tv_login_sessions s
    SET
        status = 'approved',
        approved_user_id = v_user_id,
        approved_at = NOW()
    WHERE s.user_code = v_user_code
      AND s.status = 'pending'
      AND s.expires_at > NOW()
    RETURNING s.device_name, s.device_type
    INTO v_device_name, v_device_type;

    IF NOT FOUND THEN
        INSERT INTO public.device_login_code_attempts (user_id)
        VALUES (v_user_id);

        RETURN QUERY
        SELECT false, 'Invalid or expired device code'::TEXT, NULL::TEXT, NULL::TEXT;
        RETURN;
    END IF;

    DELETE FROM public.device_login_code_attempts
    WHERE user_id = v_user_id;

    RETURN QUERY
    SELECT true, 'Device login approved'::TEXT, v_device_name, v_device_type;
END;
$$;

REVOKE ALL ON FUNCTION public.normalize_device_login_user_code(text) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.random_device_login_user_code() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.assert_device_login_code_attempt_allowed(uuid) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.start_device_login_session(text, text, text, text) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.get_device_login_session(text) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.approve_device_login_session(text) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.start_device_login_session(text, text, text, text) TO anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.get_device_login_session(text) TO authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.approve_device_login_session(text) TO authenticated, service_role;

-- Existing PostgREST containers should expose the new RPCs immediately after
-- an upgrade, without requiring operators to restart the stack.
NOTIFY pgrst, 'reload schema';

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000011')
ON CONFLICT (version) DO NOTHING;

-- nTV watch parties. The apps' protocol is Nuvio's; this server side is nTV's own.
-- Tables are closed to clients: everything goes through the functions below.
CREATE TABLE public.watch_parties (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL CHECK (code ~ '^[A-HJ-NP-Z2-9]{6}$'),
  host_member_id uuid,
  host_only boolean NOT NULL DEFAULT false,
  media jsonb NOT NULL,
  playback jsonb,
  max_members integer NOT NULL DEFAULT 6,
  created_at timestamptz NOT NULL DEFAULT now(),
  active_at timestamptz NOT NULL DEFAULT now(),
  ended_at timestamptz
);

CREATE UNIQUE INDEX watch_parties_open_code ON public.watch_parties (code) WHERE ended_at IS NULL;

-- One seat per device: the same account can watch on two of its devices.
CREATE TABLE public.watch_party_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  party_id uuid NOT NULL REFERENCES public.watch_parties (id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  device_id text NOT NULL,
  profile_index integer,
  display_name text NOT NULL,
  avatar_url text,
  avatar_color text,
  joined_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  seen_at timestamptz NOT NULL DEFAULT now(),
  left_at timestamptz,
  removed boolean NOT NULL DEFAULT false,
  UNIQUE (party_id, user_id, device_id)
);

CREATE INDEX watch_party_members_user ON public.watch_party_members (user_id, device_id);

-- A phone or computer that only follows the chat of a seat taken by the same profile.
CREATE TABLE public.watch_party_companions (
  member_id uuid NOT NULL REFERENCES public.watch_party_members (id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  device_id text NOT NULL,
  PRIMARY KEY (member_id, device_id)
);

CREATE TABLE public.watch_party_messages (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  party_id uuid NOT NULL REFERENCES public.watch_parties (id) ON DELETE CASCADE,
  member_id uuid NOT NULL REFERENCES public.watch_party_members (id) ON DELETE CASCADE,
  body text NOT NULL,
  client_id text NOT NULL,
  sent_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (member_id, client_id)
);

CREATE INDEX watch_party_messages_party ON public.watch_party_messages (party_id, id);

ALTER TABLE public.watch_parties ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.watch_party_members ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.watch_party_companions ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.watch_party_messages ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.watch_parties, public.watch_party_members, public.watch_party_companions, public.watch_party_messages
  FROM PUBLIC, anon, authenticated;

-- Internal pieces -----------------------------------------------------------

CREATE FUNCTION public.watch_party_ms(p_at timestamptz) RETURNS bigint
  LANGUAGE sql IMMUTABLE SET search_path TO '' AS
$$ SELECT floor(extract(epoch FROM p_at) * 1000)::bigint $$;

CREATE FUNCTION public.watch_party_notify(p_party uuid, p_event text, p_payload jsonb) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM realtime.send(p_payload, p_event, 'watch-party:' || p_party::text, true);
END $$;

CREATE FUNCTION public.watch_party_member_json(m public.watch_party_members) RETURNS jsonb
  LANGUAGE sql STABLE SET search_path TO '' AS $$
  SELECT jsonb_build_object('id', m.id, 'display_name', m.display_name, 'avatar_url', m.avatar_url, 'avatar_color', m.avatar_color)
$$;

CREATE FUNCTION public.watch_party_snapshot(p_party uuid, p_member uuid) RETURNS jsonb
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT jsonb_build_object(
    'party', jsonb_build_object('id', p.id, 'code', p.code, 'host_member_id', p.host_member_id, 'host_only', p.host_only,
                                'media', p.media, 'playback', p.playback, 'max_members', p.max_members),
    'members', (SELECT coalesce(jsonb_agg(public.watch_party_member_json(m) ORDER BY m.joined_at, m.id), '[]'::jsonb)
                  FROM public.watch_party_members m WHERE m.party_id = p.id AND m.left_at IS NULL),
    'member_id', p_member,
    'server_time_ms', public.watch_party_ms(clock_timestamp()))
  FROM public.watch_parties p WHERE p.id = p_party
$$;

-- Frees a seat, hands the party to the next oldest member, ends it when nobody is left.
CREATE FUNCTION public.watch_party_drop(p_member uuid, p_reason text) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_party uuid; v_next uuid; v_host uuid;
BEGIN
  UPDATE public.watch_party_members SET left_at = now(), removed = removed OR p_reason = 'removed'
   WHERE id = p_member AND left_at IS NULL RETURNING party_id INTO v_party;
  IF v_party IS NULL THEN RETURN; END IF;
  SELECT id INTO v_next FROM public.watch_party_members
   WHERE party_id = v_party AND left_at IS NULL ORDER BY joined_at, id LIMIT 1;
  UPDATE public.watch_parties
     SET host_member_id = CASE WHEN host_member_id = p_member THEN v_next ELSE host_member_id END,
         ended_at = CASE WHEN v_next IS NULL THEN now() ELSE ended_at END
   WHERE id = v_party RETURNING host_member_id INTO v_host;
  PERFORM public.watch_party_notify(v_party, 'member_left',
    jsonb_build_object('member_id', p_member, 'reason', p_reason, 'host_member_id', v_host));
END $$;

-- The apps report every two minutes; a device that went silent gives its seat back.
CREATE FUNCTION public.watch_party_prune(p_party uuid) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_member uuid;
BEGIN
  FOR v_member IN SELECT id FROM public.watch_party_members
    WHERE party_id = p_party AND left_at IS NULL AND seen_at < now() - interval '10 minutes'
  LOOP PERFORM public.watch_party_drop(v_member, 'timeout'); END LOOP;
END $$;

-- Locks the party, then returns the caller's seat, or the reason why there is none.
CREATE FUNCTION public.watch_party_seat(p_party uuid, p_device text, OUT member_id uuid, OUT is_host boolean, OUT error text)
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_party public.watch_parties; v_member public.watch_party_members;
BEGIN
  SELECT * INTO v_party FROM public.watch_parties WHERE id = p_party FOR UPDATE;
  SELECT * INTO v_member FROM public.watch_party_members
   WHERE party_id = p_party AND user_id = auth.uid() AND device_id = p_device;
  IF v_member.id IS NULL THEN error := 'not_member';
  ELSIF v_party.ended_at IS NOT NULL THEN error := 'party_ended';
  ELSIF v_member.left_at IS NOT NULL THEN error := 'not_member';
  ELSE
    member_id := v_member.id;
    is_host := v_party.host_member_id = v_member.id;
    UPDATE public.watch_party_members SET seen_at = now() WHERE id = member_id;
    UPDATE public.watch_parties SET active_at = now() WHERE id = p_party;
  END IF;
END $$;

-- The seat this device may speak for in the chat: its own, or the one it accompanies.
CREATE FUNCTION public.watch_party_chat_seat(p_party uuid, p_device text) RETURNS uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT m.id FROM public.watch_party_members m JOIN public.watch_parties p ON p.id = m.party_id
   WHERE m.party_id = p_party AND p.ended_at IS NULL AND m.left_at IS NULL AND m.user_id = auth.uid()
     AND (m.device_id = p_device
          OR EXISTS (SELECT 1 FROM public.watch_party_companions c WHERE c.member_id = m.id AND c.device_id = p_device))
   ORDER BY (m.device_id = p_device) DESC LIMIT 1
$$;

CREATE FUNCTION public.watch_party_message_json(g public.watch_party_messages, p_mine boolean) RETURNS jsonb
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT jsonb_build_object('id', g.id, 'member_id', g.member_id, 'name', m.display_name, 'avatar_url', m.avatar_url,
    'avatar_color', m.avatar_color, 'body', g.body, 'client_id', g.client_id, 'sent_at', public.watch_party_ms(g.sent_at), 'mine', p_mine)
  FROM public.watch_party_members m WHERE m.id = g.member_id
$$;

CREATE FUNCTION public.watch_party_check(p_device text, p_media jsonb, p_playback jsonb) RETURNS void
  LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $$
BEGIN
  IF p_device IS NULL OR length(p_device) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'invalid device' USING errcode = '22023';
  END IF;
  IF p_media IS NOT NULL AND (jsonb_typeof(p_media) <> 'object' OR length(p_media::text) > 20000
       OR NOT (p_media ? 'type' AND p_media ? 'meta_id' AND p_media ? 'meta_type')) THEN
    RAISE EXCEPTION 'invalid media' USING errcode = '22023';
  END IF;
  IF p_playback IS NOT NULL AND (jsonb_typeof(p_playback) <> 'object' OR length(p_playback::text) > 2000
       OR jsonb_typeof(p_playback -> 'seq') IS DISTINCT FROM 'number') THEN
    RAISE EXCEPTION 'invalid playback' USING errcode = '22023';
  END IF;
END $$;

-- What the apps call --------------------------------------------------------

CREATE FUNCTION public.watch_party_enabled() RETURNS boolean
  LANGUAGE sql STABLE SET search_path TO '' AS $$ SELECT true $$;

CREATE FUNCTION public.watch_party_clock() RETURNS bigint
  LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path TO '' AS $$ SELECT public.watch_party_ms(clock_timestamp()) $$;

CREATE FUNCTION public.watch_party_join(p_code text, p_device_id text, p_display_name text, p_avatar_url text DEFAULT NULL,
    p_avatar_color text DEFAULT NULL, p_profile_index integer DEFAULT NULL) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_uid uuid := public.get_sync_owner(); v_party public.watch_parties; v_member public.watch_party_members;
        v_other uuid; v_id uuid; v_was_here boolean;
BEGIN
  PERFORM public.watch_party_check(p_device_id, NULL, NULL);
  SELECT * INTO v_party FROM public.watch_parties WHERE code = upper(p_code)
   ORDER BY ended_at DESC NULLS FIRST LIMIT 1 FOR UPDATE;
  IF v_party.id IS NULL THEN RETURN jsonb_build_object('error', 'party_not_found'); END IF;
  IF v_party.ended_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'party_ended'); END IF;
  SELECT * INTO v_member FROM public.watch_party_members
   WHERE party_id = v_party.id AND user_id = v_uid AND device_id = p_device_id;
  IF v_member.removed THEN RETURN jsonb_build_object('error', 'removed'); END IF;
  v_was_here := v_member.id IS NOT NULL AND v_member.left_at IS NULL;
  -- The caller first, so that a device waking up does not end the party it returns to.
  UPDATE public.watch_party_members SET seen_at = now() WHERE id = v_member.id AND v_was_here;
  PERFORM public.watch_party_prune(v_party.id);
  SELECT * INTO v_party FROM public.watch_parties WHERE id = v_party.id;
  IF v_party.ended_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'party_ended'); END IF;
  IF NOT v_was_here AND (SELECT count(*) FROM public.watch_party_members WHERE party_id = v_party.id AND left_at IS NULL) >= v_party.max_members THEN
    RETURN jsonb_build_object('error', 'party_full');
  END IF;
  -- A device watches in one party at a time.
  FOR v_other IN SELECT id FROM public.watch_party_members
    WHERE user_id = v_uid AND device_id = p_device_id AND party_id <> v_party.id AND left_at IS NULL
  LOOP PERFORM public.watch_party_drop(v_other, 'left'); END LOOP;
  INSERT INTO public.watch_party_members AS m (party_id, user_id, device_id, profile_index, display_name, avatar_url, avatar_color)
  VALUES (v_party.id, v_uid, p_device_id, p_profile_index,
          coalesce(nullif(left(btrim(p_display_name), 40), ''), 'nTV'),
          CASE WHEN p_avatar_url LIKE 'https://%' AND length(p_avatar_url) <= 512 THEN p_avatar_url END,
          CASE WHEN p_avatar_color ~ '^#[0-9A-Fa-f]{6}$' THEN p_avatar_color END)
  ON CONFLICT (party_id, user_id, device_id) DO UPDATE
     SET profile_index = excluded.profile_index, display_name = excluded.display_name, avatar_url = excluded.avatar_url,
         avatar_color = excluded.avatar_color, seen_at = now(), left_at = NULL,
         joined_at = CASE WHEN m.left_at IS NULL THEN m.joined_at ELSE clock_timestamp() END
  RETURNING m.id INTO v_id;
  UPDATE public.watch_parties SET active_at = now(), host_member_id = coalesce(host_member_id, v_id) WHERE id = v_party.id;
  IF NOT v_was_here THEN
    PERFORM public.watch_party_notify(v_party.id, 'member_joined', jsonb_build_object('member_id', v_id));
  END IF;
  RETURN public.watch_party_snapshot(v_party.id, v_id);
END $$;

CREATE FUNCTION public.watch_party_create(p_device_id text, p_display_name text, p_media jsonb, p_playback jsonb DEFAULT NULL,
    p_avatar_url text DEFAULT NULL, p_avatar_color text DEFAULT NULL, p_profile_index integer DEFAULT NULL) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_code text; v_bytes bytea;
BEGIN
  PERFORM public.get_sync_owner();
  p_playback := nullif(p_playback, 'null'::jsonb);
  PERFORM public.watch_party_check(p_device_id, coalesce(p_media, 'null'::jsonb), p_playback);
  -- Nothing is kept: yesterday's parties go, with their members and messages.
  DELETE FROM public.watch_parties WHERE active_at < now() - interval '1 day';
  LOOP
    v_bytes := uuid_send(gen_random_uuid());
    SELECT string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', get_byte(v_bytes, i) % 32 + 1, 1), '') INTO v_code
      FROM generate_series(0, 5) AS i;
    BEGIN
      INSERT INTO public.watch_parties (code, media, playback) VALUES (v_code, p_media, p_playback);
      EXIT;
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
  END LOOP;
  RETURN public.watch_party_join(v_code, p_device_id, p_display_name, p_avatar_url, p_avatar_color, p_profile_index);
END $$;

CREATE FUNCTION public.watch_party_preview(p_code text) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_party public.watch_parties;
BEGIN
  PERFORM public.get_sync_owner();
  SELECT * INTO v_party FROM public.watch_parties WHERE code = upper(p_code) ORDER BY ended_at DESC NULLS FIRST LIMIT 1;
  IF v_party.id IS NULL THEN RETURN jsonb_build_object('error', 'party_not_found'); END IF;
  IF v_party.ended_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'party_ended'); END IF;
  RETURN jsonb_build_object('media', v_party.media,
    'host', (SELECT public.watch_party_member_json(m) FROM public.watch_party_members m WHERE m.id = v_party.host_member_id),
    'members', (SELECT count(*) FROM public.watch_party_members WHERE party_id = v_party.id AND left_at IS NULL),
    'max_members', v_party.max_members);
END $$;

CREATE FUNCTION public.watch_party_heartbeat(p_party_id uuid, p_device_id text) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s record;
BEGIN
  SELECT * INTO s FROM public.watch_party_seat(p_party_id, p_device_id);
  IF s.error IS NOT NULL THEN RETURN jsonb_build_object('error', s.error); END IF;
  PERFORM public.watch_party_prune(p_party_id);
  RETURN public.watch_party_snapshot(p_party_id, s.member_id);
END $$;

CREATE FUNCTION public.watch_party_update(p_party_id uuid, p_device_id text, p_media jsonb DEFAULT NULL, p_playback jsonb DEFAULT NULL)
  RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s record; v_party public.watch_parties; v_changes boolean := false;
BEGIN
  p_media := nullif(p_media, 'null'::jsonb);
  p_playback := nullif(p_playback, 'null'::jsonb);
  PERFORM public.watch_party_check(p_device_id, p_media, p_playback);
  SELECT * INTO s FROM public.watch_party_seat(p_party_id, p_device_id);
  IF s.error IS NOT NULL THEN RETURN jsonb_build_object('error', s.error); END IF;
  SELECT * INTO v_party FROM public.watch_parties WHERE id = p_party_id;
  -- Only the host changes what is being watched.
  IF p_media IS NOT NULL AND s.is_host THEN
    -- Same title in another version: seasons and ids count, the file each one plays does not.
    v_changes := (lower(p_media ->> 'meta_type'), p_media ->> 'meta_id', p_media ->> 'season', p_media ->> 'episode')
      IS DISTINCT FROM (lower(v_party.media ->> 'meta_type'), v_party.media ->> 'meta_id', v_party.media ->> 'season', v_party.media ->> 'episode');
    UPDATE public.watch_parties SET media = p_media, playback = CASE WHEN v_changes THEN p_playback ELSE playback END
     WHERE id = p_party_id;
  END IF;
  IF p_playback IS NOT NULL AND NOT v_changes AND (s.is_host OR NOT v_party.host_only) THEN
    UPDATE public.watch_parties SET playback = p_playback
     WHERE id = p_party_id AND (playback IS NULL OR (p_playback ->> 'seq')::numeric > (playback ->> 'seq')::numeric);
  END IF;
  IF p_media IS NOT NULL AND s.is_host THEN
    SELECT * INTO v_party FROM public.watch_parties WHERE id = p_party_id;
    PERFORM public.watch_party_notify(p_party_id, 'media', jsonb_build_object('media', v_party.media, 'playback', v_party.playback));
  END IF;
  RETURN public.watch_party_snapshot(p_party_id, s.member_id);
END $$;

CREATE FUNCTION public.watch_party_leave(p_party_id uuid, p_device_id text) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s record;
BEGIN
  SELECT * INTO s FROM public.watch_party_seat(p_party_id, p_device_id);
  IF s.error IS NULL THEN PERFORM public.watch_party_drop(s.member_id, 'left'); END IF;
  RETURN jsonb_build_object('ok', true);
END $$;

CREATE FUNCTION public.watch_party_end(p_party_id uuid, p_device_id text) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s record;
BEGIN
  SELECT * INTO s FROM public.watch_party_seat(p_party_id, p_device_id);
  IF s.error = 'party_ended' THEN RETURN jsonb_build_object('ok', true); END IF;
  IF s.error IS NOT NULL THEN RETURN jsonb_build_object('error', s.error); END IF;
  IF NOT s.is_host THEN RETURN jsonb_build_object('error', 'not_host'); END IF;
  -- Told first: once it has ended, nobody may listen any more.
  PERFORM public.watch_party_notify(p_party_id, 'ended', jsonb_build_object('reason', 'host'));
  UPDATE public.watch_parties SET ended_at = now() WHERE id = p_party_id;
  RETURN jsonb_build_object('ok', true);
END $$;

CREATE FUNCTION public.watch_party_set_host_only(p_party_id uuid, p_device_id text, p_host_only boolean) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s record;
BEGIN
  SELECT * INTO s FROM public.watch_party_seat(p_party_id, p_device_id);
  IF s.error IS NOT NULL THEN RETURN jsonb_build_object('error', s.error); END IF;
  IF NOT s.is_host THEN RETURN jsonb_build_object('error', 'not_host'); END IF;
  UPDATE public.watch_parties SET host_only = coalesce(p_host_only, false) WHERE id = p_party_id;
  PERFORM public.watch_party_notify(p_party_id, 'control', jsonb_build_object('host_only', coalesce(p_host_only, false)));
  RETURN public.watch_party_snapshot(p_party_id, s.member_id);
END $$;

CREATE FUNCTION public.watch_party_remove_member(p_party_id uuid, p_device_id text, p_member_id uuid) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE s record;
BEGIN
  SELECT * INTO s FROM public.watch_party_seat(p_party_id, p_device_id);
  IF s.error IS NOT NULL THEN RETURN jsonb_build_object('error', s.error); END IF;
  IF NOT s.is_host THEN RETURN jsonb_build_object('error', 'not_host'); END IF;
  IF p_member_id <> s.member_id AND EXISTS (SELECT 1 FROM public.watch_party_members WHERE id = p_member_id AND party_id = p_party_id) THEN
    PERFORM public.watch_party_drop(p_member_id, 'removed');
  END IF;
  RETURN public.watch_party_snapshot(p_party_id, s.member_id);
END $$;

CREATE FUNCTION public.watch_party_link_profile(p_device_id text, p_profile_index integer, p_member_id uuid DEFAULT NULL) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_uid uuid := public.get_sync_owner(); v_member public.watch_party_members; v_ended timestamptz;
BEGIN
  PERFORM public.watch_party_check(p_device_id, NULL, NULL);
  SELECT m.* INTO v_member FROM public.watch_party_members m JOIN public.watch_parties p ON p.id = m.party_id
   WHERE m.user_id = v_uid AND m.device_id <> p_device_id AND m.profile_index = p_profile_index
     AND (m.id = p_member_id OR (p_member_id IS NULL AND m.left_at IS NULL AND p.ended_at IS NULL
                                 AND m.seen_at > now() - interval '10 minutes'))
   ORDER BY m.seen_at DESC LIMIT 1;
  IF v_member.id IS NULL THEN RETURN jsonb_build_object('error', 'party_not_found'); END IF;
  SELECT ended_at INTO v_ended FROM public.watch_parties WHERE id = v_member.party_id;
  IF v_ended IS NOT NULL THEN RETURN jsonb_build_object('error', 'party_ended'); END IF;
  IF v_member.left_at IS NOT NULL THEN RETURN jsonb_build_object('error', 'not_member'); END IF;
  INSERT INTO public.watch_party_companions (member_id, user_id, device_id) VALUES (v_member.id, v_uid, p_device_id)
  ON CONFLICT DO NOTHING;
  RETURN public.watch_party_snapshot(v_member.party_id, v_member.id);
END $$;

CREATE FUNCTION public.watch_party_send_message(p_party_id uuid, p_device_id text, p_body text, p_client_id text) RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_seat uuid := public.watch_party_chat_seat(p_party_id, p_device_id); v_body text := left(btrim(p_body), 500);
        v_message public.watch_party_messages;
BEGIN
  IF v_seat IS NULL THEN RETURN jsonb_build_object('error', 'not_member'); END IF;
  IF coalesce(v_body, '') = '' OR p_client_id IS NULL OR length(p_client_id) NOT BETWEEN 1 AND 64 THEN
    RETURN jsonb_build_object('error', 'invalid_message');
  END IF;
  IF (SELECT count(*) FROM public.watch_party_messages WHERE member_id = v_seat AND sent_at > now() - interval '10 seconds') >= 10 THEN
    RETURN jsonb_build_object('error', 'rate_limited');
  END IF;
  INSERT INTO public.watch_party_messages (party_id, member_id, body, client_id) VALUES (p_party_id, v_seat, v_body, p_client_id)
  ON CONFLICT (member_id, client_id) DO NOTHING RETURNING * INTO v_message;
  IF v_message.id IS NULL THEN  -- a retry of a message that did arrive
    SELECT * INTO v_message FROM public.watch_party_messages WHERE member_id = v_seat AND client_id = p_client_id;
  ELSE
    PERFORM public.watch_party_notify(p_party_id, 'chat', public.watch_party_message_json(v_message, false));
  END IF;
  RETURN jsonb_build_object('message', public.watch_party_message_json(v_message, true));
END $$;

CREATE FUNCTION public.watch_party_list_messages(p_party_id uuid, p_device_id text, p_after bigint DEFAULT NULL) RETURNS jsonb
  LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_seat uuid := public.watch_party_chat_seat(p_party_id, p_device_id);
BEGIN
  IF v_seat IS NULL THEN RETURN jsonb_build_object('error', 'not_member'); END IF;
  RETURN jsonb_build_object('messages', (
    SELECT coalesce(jsonb_agg(public.watch_party_message_json(g, g.member_id = v_seat) ORDER BY g.id), '[]'::jsonb)
      FROM (SELECT * FROM public.watch_party_messages WHERE party_id = p_party_id AND id > coalesce(p_after, 0)
             ORDER BY id DESC LIMIT 100) g));
END $$;

-- Who may listen and speak on a party's live channel: its members, on that channel only.
CREATE FUNCTION public.watch_party_allows(p_topic text) RETURNS boolean
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.watch_party_members m JOIN public.watch_parties p ON p.id = m.party_id
     WHERE 'watch-party:' || p.id::text = p_topic AND p.ended_at IS NULL AND m.left_at IS NULL AND m.user_id = auth.uid())
$$;

CREATE POLICY ntv_watch_party_listen ON realtime.messages FOR SELECT TO authenticated
  USING (extension IN ('broadcast', 'presence') AND public.watch_party_allows((SELECT realtime.topic())));

CREATE POLICY ntv_watch_party_speak ON realtime.messages FOR INSERT TO authenticated
  WITH CHECK (extension IN ('broadcast', 'presence') AND public.watch_party_allows((SELECT realtime.topic())));

DO $$ DECLARE f record; BEGIN
  FOR f IN SELECT p.oid::regprocedure AS name, p.proname IN ('watch_party_enabled', 'watch_party_clock', 'watch_party_create',
      'watch_party_join', 'watch_party_preview', 'watch_party_heartbeat', 'watch_party_update', 'watch_party_leave', 'watch_party_end',
      'watch_party_set_host_only', 'watch_party_remove_member', 'watch_party_link_profile', 'watch_party_send_message',
      'watch_party_list_messages', 'watch_party_allows') AS client
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname LIKE 'watch\_party\_%'
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f.name);
    IF f.client THEN EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.name); END IF;
  END LOOP;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon;

DO $$ DECLARE f record; t text; BEGIN
  -- A visitor who is not signed in gets nothing but the health check: Supabase opens every new
  -- function to visitors, and the sign-in by code needs a web page this base does not have.
  FOR f IN SELECT p.oid::regprocedure AS name, has_function_privilege('authenticated', p.oid, 'EXECUTE') AS member
             FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public' AND p.proname <> 'health_ping' AND has_function_privilege('anon', p.oid, 'EXECUTE')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f.name);
    IF f.member THEN EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f.name); END IF;
  END LOOP;
  -- Last check: this whole part is undone if a table or a function is left open.
  SELECT string_agg(c.relname, ', ') INTO t FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND NOT c.relrowsecurity;
  IF t IS NOT NULL THEN RAISE EXCEPTION 'Tables sans protection : %', t; END IF;
  SELECT string_agg(p.proname, ', ') INTO t FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname <> 'health_ping' AND has_function_privilege('anon', p.oid, 'EXECUTE');
  IF t IS NOT NULL THEN RAISE EXCEPTION 'Fonctions ouvertes aux visiteurs : %', t; END IF;
END $$;
INSERT INTO nuvio_migrations.ntv_parts VALUES (4);
COMMIT;
SELECT 'Partie 4 sur 4 : installée' AS nTV;
