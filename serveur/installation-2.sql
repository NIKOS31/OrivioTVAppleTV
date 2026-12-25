-- nTV, base de synchronisation : partie 2 sur 4
-- D'après NuvioMedia/self-host (licence Apache 2.0), adapté à Supabase.
BEGIN;
SET LOCAL search_path = '';
SET LOCAL check_function_bodies = false;
DO $$ BEGIN
  IF (SELECT count(*) FROM nuvio_migrations.ntv_parts) <> 1 THEN RAISE EXCEPTION 'Partie 2 : lancez les parties dans l''ordre, une seule fois chacune'; END IF;
END $$;
--
-- Name: sync_push_library_items(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_library_items(p_items jsonb, p_profile_id integer DEFAULT 1, p_origin_client_id text DEFAULT NULL::text) RETURNS void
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

    with normalized as (
        select
            e.ordinality,
            (e.item->>'content_id')::text as content_id,
            (e.item->>'content_type')::text as content_type,
            coalesce((e.item->>'name')::text, '') as name,
            (e.item->>'poster')::text as poster,
            coalesce((e.item->>'poster_shape')::text, 'POSTER') as poster_shape,
            (e.item->>'background')::text as background,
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
       or library_items.description is distinct from excluded.description
       or library_items.release_info is distinct from excluded.release_info
       or library_items.imdb_rating is distinct from excluded.imdb_rating
       or library_items.genres is distinct from excluded.genres
       or library_items.addon_base_url is distinct from excluded.addon_base_url
       or library_items.added_at is distinct from excluded.added_at;
end;
$$;

--
-- Name: sync_push_plugins(jsonb, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_plugins(p_plugins jsonb, p_profile_id integer DEFAULT 1) RETURNS void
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
    v_repo_types text[];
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
        coalesce(array_agg(i.repo_type order by i.ordinality), array[]::text[]),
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
                            i.sort_order,
                            i.repo_type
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
        v_repo_types,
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
            (e.item->>'repo_type')::text as repo_type,
            md5((e.item->>'url')::text) as url_hash
        from jsonb_array_elements(coalesce(p_plugins, '[]'::jsonb))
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
                            p.url,
                            p.name,
                            p.enabled,
                            p.sort_order,
                            p.repo_type
                        )::text,
                        E'\n'
                        order by md5(p.url), p.url
                    ),
                    ''
                ),
                'sha256'
            ),
            'hex'
        ),
        count(*) filter (
            where not coalesce(md5(p.url) = any(v_url_hashes), false)
        ),
        coalesce(
            jsonb_agg(md5(p.url) order by md5(p.url)) filter (
                where not coalesce(md5(p.url) = any(v_url_hashes), false)
            ),
            '[]'::jsonb
        )
    into
        v_old_count,
        v_old_hash,
        v_deleted_count,
        v_deleted_hashes
    from public.plugins as p
    where p.user_id = v_user_id
      and p.profile_id = p_profile_id;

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
        'plugins',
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

    insert into public.plugins (
        user_id,
        url,
        name,
        enabled,
        sort_order,
        profile_id,
        repo_type
    )
    select
        v_user_id,
        i.url,
        i.name,
        i.enabled,
        i.sort_order,
        p_profile_id,
        i.repo_type
    from unnest(
        v_urls,
        v_names,
        v_enabled_values,
        v_sort_orders,
        v_repo_types
    ) as i(url, name, enabled, sort_order, repo_type)
    on conflict (user_id, md5(url), profile_id)
    do update set
        name = excluded.name,
        enabled = excluded.enabled,
        sort_order = excluded.sort_order,
        repo_type = excluded.repo_type
    where plugins.name is distinct from excluded.name
       or plugins.enabled is distinct from excluded.enabled
       or plugins.sort_order is distinct from excluded.sort_order
       or plugins.repo_type is distinct from excluded.repo_type;

    delete from public.plugins as p
    where p.user_id = v_user_id
      and p.profile_id = p_profile_id
      and not coalesce(md5(p.url) = any(v_url_hashes), false);
end;
$$;

--
-- Name: sync_push_plugins(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_plugins(p_plugins jsonb, p_profile_id integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
    perform set_config('app.sync_origin_client_id', coalesce(p_origin_client_id, ''), true);
    perform public.sync_push_plugins(p_plugins, p_profile_id);
end;
$$;

--
-- Name: sync_push_profile_settings_blob(integer, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
    perform public.sync_push_profile_settings_blob(p_profile_id, p_settings_json, 'tv'::text);
end;
$$;

--
-- Name: sync_push_profile_settings_blob(integer, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text DEFAULT 'tv'::text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
declare
    v_user_id uuid := get_sync_owner();
    v_headers jsonb := coalesce(
        nullif(current_setting('request.headers', true), '')::jsonb,
        '{}'::jsonb
    );
    v_old_settings jsonb;
    v_new_settings jsonb := coalesce(p_settings_json, '{}'::jsonb);
    v_old_text text;
    v_incoming_text text;
    v_old_hash text;
    v_incoming_hash text;
    v_old_size integer;
    v_incoming_size integer;
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id';
    end if;

    if v_new_settings #>> '{features,player_settings,next_episode_threshold_percent_v2,value}' ~ '^-?[0-9]+(\.[0-9]+)?$' then
        v_new_settings := jsonb_set(
            v_new_settings,
            '{features,player_settings,next_episode_threshold_percent_v2}',
            jsonb_build_object(
                'type', 'float',
                'value', ((v_new_settings #>> '{features,player_settings,next_episode_threshold_percent_v2,value}')::numeric)
            ),
            true
        );
    end if;

    if v_new_settings #>> '{features,player_settings,next_episode_threshold_minutes_before_end_v2,value}' ~ '^-?[0-9]+(\.[0-9]+)?$' then
        v_new_settings := jsonb_set(
            v_new_settings,
            '{features,player_settings,next_episode_threshold_minutes_before_end_v2}',
            jsonb_build_object(
                'type', 'float',
                'value', ((v_new_settings #>> '{features,player_settings,next_episode_threshold_minutes_before_end_v2,value}')::numeric)
            ),
            true
        );
    end if;

    select b.settings_json into v_old_settings
    from public.profile_settings_blobs b
    where b.user_id = v_user_id
      and b.profile_id = p_profile_id
      and b.platform = p_platform
    order by b.updated_at desc
    limit 1;

    -- An identical retry cannot be a destructive shrink. Return before any
    -- audit or write while preserving normalization and authorization.
    if v_old_settings is not distinct from v_new_settings then
        return;
    end if;

    -- Serialize each changed value once and reuse it for hashing and sizing.
    v_old_text := coalesce(v_old_settings::text, '');
    v_incoming_text := coalesce(v_new_settings::text, '');
    v_old_hash := encode(
        extensions.digest(v_old_text, 'sha256'),
        'hex'
    );
    v_incoming_hash := encode(
        extensions.digest(v_incoming_text, 'sha256'),
        'hex'
    );
    v_old_size := length(v_old_text);
    v_incoming_size := length(v_incoming_text);

    insert into public.sync_push_audit_logs (
        surface,
        user_id,
        auth_uid,
        profile_id,
        platform,
        request_user_agent,
        request_ip,
        request_method,
        request_path,
        old_row_count,
        incoming_row_count,
        deleted_row_count,
        old_payload_hash,
        incoming_payload_hash,
        metadata
    ) values (
        'profile_settings',
        v_user_id,
        auth.uid(),
        p_profile_id,
        p_platform,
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
        case when v_old_settings is null then 0 else 1 end,
        1,
        null,
        v_old_hash,
        v_incoming_hash,
        jsonb_build_object(
            'old_size_bytes', v_old_size,
            'incoming_size_bytes', v_incoming_size,
            'settings_changed', true,
            'shrink_guard_checked', false
        )
    );

    insert into public.profile_settings_blobs (
        user_id,
        profile_id,
        platform,
        settings_json,
        updated_at
    ) values (
        v_user_id,
        p_profile_id,
        p_platform,
        v_new_settings,
        now()
    )
    on conflict (user_id, profile_id, platform)
    do update set
        settings_json = excluded.settings_json,
        updated_at = now()
    where public.profile_settings_blobs.settings_json is distinct from excluded.settings_json;
end;
$_$;

--
-- Name: FUNCTION sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text) IS 'Pushes and audits profile settings without size-based shrink rejection.';

--
-- Name: sync_push_profile_settings_blob(integer, jsonb, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_push_profile_settings_blob(p_profile_id, p_settings_json, p_platform);
end;
$$;

--
-- Name: sync_push_profiles(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_profiles(p_profiles jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
    perform public.sync_push_profiles(p_profiles, 4);
end;
$$;

--
-- Name: sync_push_profiles(jsonb, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := get_sync_owner();
    v_client_max_profiles integer;
begin
    if p_client_max_profiles < 1 or p_client_max_profiles > 6 then
        raise exception 'Invalid client max profiles';
    end if;

    v_client_max_profiles := p_client_max_profiles;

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
    ),
    deleted as (
        delete from public.profiles p
        where p.user_id = v_user_id
          and p.profile_index between 1 and v_client_max_profiles
          and not exists (
            select 1
            from validated v
            where v.profile_index = p.profile_index
          )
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
$$;

--
-- Name: sync_push_profiles(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_push_profiles(p_profiles, p_client_max_profiles);
end;
$$;

--
-- Name: sync_push_provider_credentials(integer, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := public.get_sync_owner();
    v_item jsonb;
    v_provider text;
    v_credential_json jsonb;
    v_seen text[] := array[]::text[];
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id'
            using errcode = '22023';
    end if;

    if p_credentials is null or jsonb_typeof(p_credentials) <> 'array' then
        raise exception 'Provider credentials must be an array'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_credentials) > 16 then
        raise exception 'Too many provider credentials'
            using errcode = '22023';
    end if;

    perform public.sync_set_origin_client_id(p_origin_client_id);

    for v_item in
        select value
        from jsonb_array_elements(p_credentials)
    loop
        if jsonb_typeof(v_item) <> 'object'
            or jsonb_typeof(v_item -> 'provider') <> 'string'
            or not (v_item ? 'credential_json')
        then
            raise exception 'Invalid provider credential entry'
                using errcode = '22023';
        end if;

        v_provider := lower(btrim(v_item ->> 'provider'));
        if v_provider = any(v_seen) then
            raise exception 'Duplicate provider credential: %', v_provider
                using errcode = '22023';
        end if;
        v_seen := array_append(v_seen, v_provider);
        v_credential_json := public.sync_normalize_non_tracker_provider_credential(
            v_provider,
            v_item -> 'credential_json'
        );

        insert into public.provider_credentials (
            user_id,
            profile_id,
            provider,
            credential_json,
            updated_at
        ) values (
            v_user_id,
            p_profile_id,
            v_provider,
            v_credential_json,
            now()
        )
        on conflict (user_id, profile_id, provider)
        do update set
            credential_json = excluded.credential_json,
            updated_at = now()
        where public.provider_credentials.credential_json
            is distinct from excluded.credential_json;
    end loop;
end;
$$;

--
-- Name: sync_push_watch_progress(jsonb, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer DEFAULT 1) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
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
    from dedup d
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
    from dedup d
    where wp.user_id = v_owner
      and wp.profile_id = p_profile_id
      and wp.progress_key = d.progress_key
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
    from dedup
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
$$;

--
-- Name: sync_push_watch_progress(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_push_watch_progress(p_entries, p_profile_id);
end;
$$;

--
-- Name: sync_push_watched_items(jsonb, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer DEFAULT 1) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_user_id uuid := public.get_sync_owner();
begin
  with normalized as (
    select
      (e->>'content_id')::text as content_id,
      coalesce((e->>'content_type')::text, 'movie') as content_type,
      coalesce((e->>'title')::text, '') as title,
      (e->>'season')::integer as season,
      (e->>'episode')::integer as episode,
      coalesce((e->>'watched_at')::bigint, 0) as watched_at
    from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) as e
    where coalesce((e->>'content_id')::text, '') <> ''
  ), dedup as (
    select distinct on (content_id, coalesce(season, -1), coalesce(episode, -1))
      content_id,
      content_type,
      title,
      season,
      episode,
      watched_at
    from normalized
    order by content_id, coalesce(season, -1), coalesce(episode, -1), watched_at desc
  ), upserted as (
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
      v_user_id,
      d.content_id,
      d.content_type,
      d.title,
      d.season,
      d.episode,
      d.watched_at,
      p_profile_id
    from dedup d
    on conflict (user_id, content_id, coalesce(season, -1), coalesce(episode, -1), profile_id)
    do update set
      content_type = excluded.content_type,
      title = excluded.title,
      watched_at = excluded.watched_at
    where public.watched_items.content_type is distinct from excluded.content_type
       or public.watched_items.title is distinct from excluded.title
       or public.watched_items.watched_at is distinct from excluded.watched_at
    returning user_id, profile_id, content_id, content_type, title, season, episode, watched_at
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
    'upsert',
    content_id,
    content_type,
    title,
    season,
    episode,
    watched_at
  from upserted;
end;
$$;

--
-- Name: sync_push_watched_items(jsonb, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform public.sync_set_origin_client_id(p_origin_client_id);
  perform public.sync_push_watched_items(p_items, p_profile_id);
end;
$$;

--
-- Name: sync_restore_account_backup(jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_restore_account_backup(p_backup jsonb, p_mode text DEFAULT 'replace'::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
DECLARE
    v_owner uuid;
    v_mode text;
    v_version integer;
    v_data jsonb;
    v_key text;
    v_counts jsonb;
BEGIN
    v_owner := public.get_sync_owner();

    IF v_owner IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    v_mode := lower(COALESCE(NULLIF(btrim(p_mode), ''), 'replace'));

    IF v_mode <> 'replace' THEN
        RAISE EXCEPTION 'Unsupported restore mode: %. Only replace is supported.', v_mode
            USING ERRCODE = '22023';
    END IF;

    IF p_backup IS NULL OR jsonb_typeof(p_backup) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Invalid Nuvio backup file' USING ERRCODE = '22023';
    END IF;

    IF p_backup->>'format' IS DISTINCT FROM 'nuvio_account_backup' THEN
        RAISE EXCEPTION 'Unsupported Nuvio backup format' USING ERRCODE = '22023';
    END IF;

    IF COALESCE(p_backup->>'version', '') !~ '^[0-9]+$' THEN
        RAISE EXCEPTION 'Unsupported Nuvio backup version' USING ERRCODE = '22023';
    END IF;

    v_version := (p_backup->>'version')::integer;

    IF v_version <> 1 THEN
        RAISE EXCEPTION 'Unsupported Nuvio backup version: %', v_version
            USING ERRCODE = '22023';
    END IF;

    v_data := COALESCE(p_backup->'data', '{}'::jsonb);

    IF jsonb_typeof(v_data) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Invalid Nuvio backup data' USING ERRCODE = '22023';
    END IF;

    FOREACH v_key IN ARRAY ARRAY[
        'profiles',
        'addons',
        'plugins',
        'library_items',
        'watch_progress',
        'watched_items',
        'profile_settings_blobs',
        'home_catalog_settings',
        'collections',
        'profile_tracker_settings'
    ]
    LOOP
        IF v_data ? v_key AND jsonb_typeof(v_data->v_key) IS DISTINCT FROM 'array' THEN
            RAISE EXCEPTION 'Invalid Nuvio backup data section: %', v_key
                USING ERRCODE = '22023';
        END IF;
    END LOOP;

    INSERT INTO public.watch_progress_events (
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
    )
    SELECT
        user_id,
        profile_id,
        'delete',
        progress_key,
        content_id,
        content_type,
        COALESCE(video_id, ''),
        season,
        episode,
        COALESCE(position, 0),
        COALESCE(duration, 0),
        COALESCE(last_watched, 0)
    FROM public.watch_progress
    WHERE user_id = v_owner;

    INSERT INTO public.watched_item_events (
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
    SELECT
        user_id,
        profile_id,
        'delete',
        content_id,
        content_type,
        COALESCE(title, ''),
        season,
        episode,
        COALESCE(watched_at, 0)
    FROM public.watched_items
    WHERE user_id = v_owner;

    DELETE FROM public.profile_tracker_settings WHERE user_id = v_owner;
    DELETE FROM public.home_catalog_settings WHERE user_id = v_owner;
    DELETE FROM public.profile_settings_blobs WHERE user_id = v_owner;
    DELETE FROM public.collections WHERE user_id = v_owner;
    DELETE FROM public.library_items WHERE user_id = v_owner;
    DELETE FROM public.watch_progress WHERE user_id = v_owner;
    DELETE FROM public.watched_items WHERE user_id = v_owner;
    DELETE FROM public.addons WHERE user_id = v_owner;
    DELETE FROM public.plugins WHERE user_id = v_owner;
    DELETE FROM public.profiles WHERE user_id = v_owner;

    INSERT INTO public.profiles (
        user_id,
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
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_index', '')::integer, 1),
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, NULLIF(item.value->>'profile_index', '')::integer, 1),
        COALESCE(item.value->>'name', ''),
        COALESCE(NULLIF(item.value->>'avatar_color_hex', ''), '#1E88E5'),
        CASE
            WHEN COALESCE(NULLIF(item.value->>'profile_index', '')::integer, 1) = 1 THEN false
            ELSE COALESCE((item.value->>'uses_primary_addons')::boolean, false)
        END,
        CASE
            WHEN COALESCE(NULLIF(item.value->>'profile_index', '')::integer, 1) = 1 THEN false
            ELSE COALESCE((item.value->>'uses_primary_plugins')::boolean, false)
        END,
        avatar.id,
        NULLIF(item.value->>'avatar_url', ''),
        COALESCE(NULLIF(item.value->>'created_at', '')::timestamptz, now()),
        COALESCE(NULLIF(item.value->>'updated_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'profiles', '[]'::jsonb)) AS item(value)
    LEFT JOIN public.avatar_catalog AS avatar
        ON avatar.id = NULLIF(item.value->>'avatar_id', '')
    WHERE jsonb_typeof(item.value) = 'object';

    INSERT INTO public.addons (
        user_id,
        profile_id,
        url,
        name,
        enabled,
        sort_order,
        created_at,
        updated_at
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        NULLIF(item.value->>'url', ''),
        NULLIF(item.value->>'name', ''),
        COALESCE((item.value->>'enabled')::boolean, true),
        COALESCE(NULLIF(item.value->>'sort_order', '')::integer, 0),
        COALESCE(NULLIF(item.value->>'created_at', '')::timestamptz, now()),
        COALESCE(NULLIF(item.value->>'updated_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'addons', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object'
        AND NULLIF(item.value->>'url', '') IS NOT NULL;

    INSERT INTO public.plugins (
        user_id,
        profile_id,
        url,
        name,
        enabled,
        sort_order,
        repo_type,
        created_at,
        updated_at
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        NULLIF(item.value->>'url', ''),
        NULLIF(item.value->>'name', ''),
        COALESCE((item.value->>'enabled')::boolean, true),
        COALESCE(NULLIF(item.value->>'sort_order', '')::integer, 0),
        NULLIF(item.value->>'repo_type', ''),
        COALESCE(NULLIF(item.value->>'created_at', '')::timestamptz, now()),
        COALESCE(NULLIF(item.value->>'updated_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'plugins', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object'
        AND NULLIF(item.value->>'url', '') IS NOT NULL;

    INSERT INTO public.library_items (
        user_id,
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
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        NULLIF(item.value->>'content_id', ''),
        NULLIF(item.value->>'content_type', ''),
        COALESCE(item.value->>'name', ''),
        NULLIF(item.value->>'poster', ''),
        COALESCE(NULLIF(item.value->>'poster_shape', ''), 'POSTER'),
        NULLIF(item.value->>'background', ''),
        NULLIF(item.value->>'description', ''),
        NULLIF(item.value->>'release_info', ''),
        NULLIF(item.value->>'imdb_rating', '')::real,
        CASE
            WHEN jsonb_typeof(item.value->'genres') = 'array'
                THEN ARRAY(SELECT jsonb_array_elements_text(item.value->'genres'))
            ELSE '{}'::text[]
        END,
        NULLIF(item.value->>'addon_base_url', ''),
        COALESCE(NULLIF(item.value->>'added_at', '')::bigint, 0),
        COALESCE(NULLIF(item.value->>'created_at', '')::timestamptz, now()),
        COALESCE(NULLIF(item.value->>'updated_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'library_items', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object'
        AND NULLIF(item.value->>'content_id', '') IS NOT NULL
        AND NULLIF(item.value->>'content_type', '') IS NOT NULL;

    INSERT INTO public.watch_progress (
        user_id,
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
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        NULLIF(item.value->>'content_id', ''),
        NULLIF(item.value->>'content_type', ''),
        COALESCE(item.value->>'video_id', ''),
        NULLIF(item.value->>'season', '')::integer,
        NULLIF(item.value->>'episode', '')::integer,
        COALESCE(NULLIF(item.value->>'position', '')::bigint, 0),
        COALESCE(NULLIF(item.value->>'duration', '')::bigint, 0),
        COALESCE(NULLIF(item.value->>'last_watched', '')::bigint, 0),
        NULLIF(item.value->>'progress_key', '')
    FROM jsonb_array_elements(COALESCE(v_data->'watch_progress', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object'
        AND NULLIF(item.value->>'content_id', '') IS NOT NULL
        AND NULLIF(item.value->>'content_type', '') IS NOT NULL
        AND NULLIF(item.value->>'progress_key', '') IS NOT NULL;

    INSERT INTO public.watched_items (
        user_id,
        profile_id,
        content_id,
        content_type,
        title,
        season,
        episode,
        watched_at,
        created_at
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        NULLIF(item.value->>'content_id', ''),
        COALESCE(NULLIF(item.value->>'content_type', ''), 'movie'),
        COALESCE(item.value->>'title', ''),
        NULLIF(item.value->>'season', '')::integer,
        NULLIF(item.value->>'episode', '')::integer,
        COALESCE(NULLIF(item.value->>'watched_at', '')::bigint, 0),
        COALESCE(NULLIF(item.value->>'created_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'watched_items', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object'
        AND NULLIF(item.value->>'content_id', '') IS NOT NULL;

    INSERT INTO public.profile_settings_blobs (
        user_id,
        profile_id,
        platform,
        settings_json,
        created_at,
        updated_at
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        COALESCE(NULLIF(item.value->>'platform', ''), 'tv'),
        CASE
            WHEN item.value ? 'settings_json' AND jsonb_typeof(item.value->'settings_json') <> 'null'
                THEN item.value->'settings_json'
            ELSE '{}'::jsonb
        END,
        COALESCE(NULLIF(item.value->>'created_at', '')::timestamptz, now()),
        COALESCE(NULLIF(item.value->>'updated_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'profile_settings_blobs', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object';

    INSERT INTO public.home_catalog_settings (
        user_id,
        profile_id,
        platform,
        settings_json,
        updated_at
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        COALESCE(NULLIF(item.value->>'platform', ''), 'tv'),
        CASE
            WHEN item.value ? 'settings_json' AND jsonb_typeof(item.value->'settings_json') <> 'null'
                THEN item.value->'settings_json'
            ELSE '{}'::jsonb
        END,
        COALESCE(NULLIF(item.value->>'updated_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'home_catalog_settings', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object';

    INSERT INTO public.collections (
        user_id,
        profile_id,
        collections_json,
        created_at,
        updated_at
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        CASE
            WHEN jsonb_typeof(item.value->'collections_json') = 'array'
                THEN item.value->'collections_json'
            ELSE '[]'::jsonb
        END,
        COALESCE(NULLIF(item.value->>'created_at', '')::timestamptz, now()),
        COALESCE(NULLIF(item.value->>'updated_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'collections', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object';

    INSERT INTO public.profile_tracker_settings (
        user_id,
        profile_id,
        tracker,
        enabled_statuses,
        row_order,
        send_progress,
        updated_at
    )
    SELECT
        v_owner,
        COALESCE(NULLIF(item.value->>'profile_id', '')::integer, 1),
        NULLIF(item.value->>'tracker', ''),
        CASE
            WHEN jsonb_typeof(item.value->'enabled_statuses') = 'array'
                THEN ARRAY(SELECT jsonb_array_elements_text(item.value->'enabled_statuses'))
            ELSE '{}'::text[]
        END,
        CASE
            WHEN jsonb_typeof(item.value->'row_order') = 'array'
                THEN ARRAY(SELECT jsonb_array_elements_text(item.value->'row_order'))
            ELSE '{}'::text[]
        END,
        COALESCE((item.value->>'send_progress')::boolean, true),
        COALESCE(NULLIF(item.value->>'updated_at', '')::timestamptz, now())
    FROM jsonb_array_elements(COALESCE(v_data->'profile_tracker_settings', '[]'::jsonb)) AS item(value)
    WHERE jsonb_typeof(item.value) = 'object'
        AND NULLIF(item.value->>'tracker', '') IS NOT NULL;

    INSERT INTO public.watch_progress_events (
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
    )
    SELECT
        user_id,
        profile_id,
        'upsert',
        progress_key,
        content_id,
        content_type,
        COALESCE(video_id, ''),
        season,
        episode,
        COALESCE(position, 0),
        COALESCE(duration, 0),
        COALESCE(last_watched, 0)
    FROM public.watch_progress
    WHERE user_id = v_owner;

    INSERT INTO public.watched_item_events (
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
    SELECT
        user_id,
        profile_id,
        'upsert',
        content_id,
        content_type,
        COALESCE(title, ''),
        season,
        episode,
        COALESCE(watched_at, 0)
    FROM public.watched_items
    WHERE user_id = v_owner;

    v_counts := jsonb_build_object(
        'profiles', (SELECT COUNT(*) FROM public.profiles WHERE user_id = v_owner),
        'addons', (SELECT COUNT(*) FROM public.addons WHERE user_id = v_owner),
        'plugins', (SELECT COUNT(*) FROM public.plugins WHERE user_id = v_owner),
        'library_items', (SELECT COUNT(*) FROM public.library_items WHERE user_id = v_owner),
        'watch_progress', (SELECT COUNT(*) FROM public.watch_progress WHERE user_id = v_owner),
        'watched_items', (SELECT COUNT(*) FROM public.watched_items WHERE user_id = v_owner),
        'profile_settings_blobs', (SELECT COUNT(*) FROM public.profile_settings_blobs WHERE user_id = v_owner),
        'home_catalog_settings', (SELECT COUNT(*) FROM public.home_catalog_settings WHERE user_id = v_owner),
        'collections', (SELECT COUNT(*) FROM public.collections WHERE user_id = v_owner),
        'profile_tracker_settings', (SELECT COUNT(*) FROM public.profile_tracker_settings WHERE user_id = v_owner)
    );

    RETURN jsonb_build_object(
        'restored_at', to_jsonb(now()),
        'mode', v_mode,
        'counts', v_counts,
        'sensitive_data_excluded', COALESCE(p_backup->'sensitive_data_excluded', '[]'::jsonb)
    );
END;
$_$;

--
-- Name: FUNCTION sync_restore_account_backup(p_backup jsonb, p_mode text); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.sync_restore_account_backup(p_backup jsonb, p_mode text) IS 'Restores a versioned Nuvio account backup for the authenticated sync owner in replace mode. Sensitive auth, credential, token, session, device, and audit data are not restored.';

--
-- Name: sync_seed_provider_credentials(integer, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_seed_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
    v_user_id uuid := public.get_sync_owner();
    v_item jsonb;
    v_provider text;
    v_credential_json jsonb;
    v_seen text[] := array[]::text[];
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        raise exception 'Invalid profile id'
            using errcode = '22023';
    end if;

    if p_credentials is null or jsonb_typeof(p_credentials) <> 'array' then
        raise exception 'Provider credentials must be an array'
            using errcode = '22023';
    end if;

    if jsonb_array_length(p_credentials) > 16 then
        raise exception 'Too many provider credentials'
            using errcode = '22023';
    end if;

    perform public.sync_set_origin_client_id(p_origin_client_id);

    for v_item in
        select value
        from jsonb_array_elements(p_credentials)
    loop
        if jsonb_typeof(v_item) <> 'object'
            or jsonb_typeof(v_item -> 'provider') <> 'string'
            or not (v_item ? 'credential_json')
        then
            raise exception 'Invalid provider credential entry'
                using errcode = '22023';
        end if;

        v_provider := lower(btrim(v_item ->> 'provider'));
        if v_provider = any(v_seen) then
            raise exception 'Duplicate provider credential: %', v_provider
                using errcode = '22023';
        end if;
        v_seen := array_append(v_seen, v_provider);
        v_credential_json := public.sync_normalize_non_tracker_provider_credential(
            v_provider,
            v_item -> 'credential_json'
        );

        insert into public.provider_credentials (
            user_id,
            profile_id,
            provider,
            credential_json,
            updated_at
        ) values (
            v_user_id,
            p_profile_id,
            v_provider,
            v_credential_json,
            now()
        )
        on conflict (user_id, profile_id, provider) do nothing;
    end loop;
end;
$$;

--
-- Name: sync_set_origin_client_id(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_set_origin_client_id(p_origin_client_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  perform set_config(
    'app.origin_client_id',
    coalesce(left(nullif(trim(p_origin_client_id), ''), 96), ''),
    true
  );
end;
$$;

--
-- Name: upsert_profile_tracker_settings(integer, text, text[], text[], boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.upsert_profile_tracker_settings(p_profile_id integer, p_tracker text, p_enabled_statuses text[], p_row_order text[], p_send_progress boolean) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_owner UUID := public.get_sync_owner();
BEGIN
    IF v_owner IS NULL THEN
        RAISE EXCEPTION 'not authenticated';
    END IF;
    IF p_tracker NOT IN ('mal','anilist','kitsu') THEN
        RAISE EXCEPTION 'bad tracker: %', p_tracker;
    END IF;

    INSERT INTO public.profile_tracker_settings
        (user_id, profile_id, tracker, enabled_statuses, row_order, send_progress, updated_at)
    VALUES
        (v_owner, p_profile_id, p_tracker,
         COALESCE(p_enabled_statuses, '{}'),
         COALESCE(p_row_order, '{}'),
         COALESCE(p_send_progress, true),
         now())
    ON CONFLICT (user_id, profile_id, tracker) DO UPDATE SET
        enabled_statuses = EXCLUDED.enabled_statuses,
        row_order = EXCLUDED.row_order,
        send_progress = EXCLUDED.send_progress,
        updated_at = now();
END;
$$;

--
-- Name: upsert_tracker_tokens(integer, text, text, text, integer, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.upsert_tracker_tokens(p_profile_id integer, p_tracker text, p_access_token text, p_refresh_token text, p_expires_in_seconds integer, p_tracker_user_id text, p_username text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_owner UUID := public.get_sync_owner();
BEGIN
    IF v_owner IS NULL THEN
        RAISE EXCEPTION 'not authenticated';
    END IF;
    IF p_tracker NOT IN ('mal','anilist','kitsu') THEN
        RAISE EXCEPTION 'bad tracker: %', p_tracker;
    END IF;
    IF p_access_token IS NULL OR length(p_access_token) = 0 THEN
        RAISE EXCEPTION 'missing access_token';
    END IF;

    INSERT INTO public.user_tracker_tokens
        (user_id, profile_id, tracker, access_token, refresh_token,
         expires_at, tracker_user_id, tracker_username, updated_at)
    VALUES
        (v_owner, p_profile_id, p_tracker, p_access_token, p_refresh_token,
         CASE WHEN p_expires_in_seconds IS NULL THEN NULL
              ELSE now() + make_interval(secs => p_expires_in_seconds) END,
         p_tracker_user_id, p_username, now())
    ON CONFLICT (user_id, profile_id, tracker) DO UPDATE SET
        access_token = EXCLUDED.access_token,
        refresh_token = COALESCE(EXCLUDED.refresh_token, public.user_tracker_tokens.refresh_token),
        expires_at = EXCLUDED.expires_at,
        tracker_user_id = COALESCE(EXCLUDED.tracker_user_id, public.user_tracker_tokens.tracker_user_id),
        tracker_username = COALESCE(EXCLUDED.tracker_username, public.user_tracker_tokens.tracker_username),
        updated_at = now();
END;
$$;

--
-- Name: verify_profile_pin(integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.verify_profile_pin(p_profile_id integer, p_pin text) RETURNS TABLE(unlocked boolean, retry_after_seconds integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
declare
    v_user_id uuid := get_sync_owner();
    v_pin_enabled boolean;
    v_pin_hash text;
    v_locked_until timestamp with time zone;
    v_failed_attempts integer;
    v_remaining_seconds integer;
begin
    if p_profile_id < 1 or p_profile_id > 6 then
        return query select false, 0;
        return;
    end if;

    select
        p.pin_enabled,
        p.pin_hash,
        p.pin_locked_until,
        p.failed_pin_attempts
    into
        v_pin_enabled,
        v_pin_hash,
        v_locked_until,
        v_failed_attempts
    from public.profiles p
    where p.user_id = v_user_id
      and p.profile_index = p_profile_id;

    if not found then
        return query select false, 0;
        return;
    end if;

    if v_pin_enabled is distinct from true or v_pin_hash is null then
        return query select true, 0;
        return;
    end if;

    if v_locked_until is not null and v_locked_until > now() then
        v_remaining_seconds := greatest(0, ceil(extract(epoch from (v_locked_until - now())))::integer);
        return query select false, v_remaining_seconds;
        return;
    end if;

    if p_pin ~ '^[0-9]{4}$' and extensions.crypt(p_pin, v_pin_hash) = v_pin_hash then
        update public.profiles
        set
            failed_pin_attempts = 0,
            pin_locked_until = null,
            updated_at = now()
        where user_id = v_user_id
          and profile_index = p_profile_id;

        return query select true, 0;
        return;
    end if;

    v_failed_attempts := coalesce(v_failed_attempts, 0) + 1;

    if v_failed_attempts >= 5 then
        update public.profiles
        set
            failed_pin_attempts = 0,
            pin_locked_until = now() + interval '5 minutes',
            updated_at = now()
        where user_id = v_user_id
          and profile_index = p_profile_id;

        return query select false, 300;
        return;
    end if;

    update public.profiles
    set
        failed_pin_attempts = v_failed_attempts,
        updated_at = now()
    where user_id = v_user_id
      and profile_index = p_profile_id;

    return query select false, 0;
end;
$_$;

--
-- Name: addons; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.addons (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    url text NOT NULL,
    name text,
    enabled boolean DEFAULT true NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL
)
WITH (autovacuum_vacuum_scale_factor='0.03', autovacuum_vacuum_threshold='500', autovacuum_analyze_scale_factor='0.03', autovacuum_analyze_threshold='500', autovacuum_vacuum_cost_limit='800', autovacuum_vacuum_cost_delay='5');

--
-- Name: collections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.collections (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL,
    collections_json jsonb DEFAULT '[]'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT collections_profile_id_check CHECK (((profile_id >= 1) AND (profile_id <= 6)))
)
WITH (autovacuum_vacuum_scale_factor='0.02', autovacuum_vacuum_threshold='100', autovacuum_analyze_scale_factor='0.02', autovacuum_analyze_threshold='100', autovacuum_vacuum_cost_limit='800', autovacuum_vacuum_cost_delay='5');

--
-- Name: library_item_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.library_item_events (
    event_id bigint NOT NULL,
    user_id uuid NOT NULL,
    profile_id integer NOT NULL,
    operation text NOT NULL,
    content_id text NOT NULL,
    content_type text NOT NULL,
    name text DEFAULT ''::text NOT NULL,
    poster text,
    poster_shape text DEFAULT 'POSTER'::text NOT NULL,
    background text,
    description text,
    release_info text,
    imdb_rating real,
    genres text[] DEFAULT '{}'::text[] NOT NULL,
    addon_base_url text,
    added_at bigint DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT library_item_events_operation_check CHECK ((operation = ANY (ARRAY['upsert'::text, 'delete'::text])))
);

--
-- Name: library_item_events_event_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.library_item_events ALTER COLUMN event_id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.library_item_events_event_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

--
-- Name: plugins; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plugins (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    url text NOT NULL,
    name text,
    enabled boolean DEFAULT true NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL,
    repo_type text
);

--
-- Name: profile_settings_blobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profile_settings_blobs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    profile_id integer NOT NULL,
    settings_json jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    platform text DEFAULT 'tv'::text NOT NULL,
    CONSTRAINT profile_settings_blobs_profile_id_range CHECK (((profile_id >= 1) AND (profile_id <= 6)))
)
WITH (autovacuum_vacuum_scale_factor='0.02', autovacuum_vacuum_threshold='500', autovacuum_analyze_scale_factor='0.02', autovacuum_analyze_threshold='500', autovacuum_vacuum_cost_limit='800', autovacuum_vacuum_cost_delay='5');

--
-- Name: profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profiles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    profile_index integer NOT NULL,
    name text DEFAULT ''::text NOT NULL,
    avatar_color_hex text DEFAULT '#1E88E5'::text NOT NULL,
    uses_primary_addons boolean DEFAULT false NOT NULL,
    uses_primary_plugins boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL,
    avatar_id text,
    pin_enabled boolean DEFAULT false NOT NULL,
    pin_hash text,
    pin_updated_at timestamp with time zone,
    failed_pin_attempts integer DEFAULT 0 NOT NULL,
    pin_locked_until timestamp with time zone,
    avatar_url text,
    CONSTRAINT chk_primary_no_uses_primary CHECK (((profile_index > 1) OR ((uses_primary_addons = false) AND (uses_primary_plugins = false)))),
    CONSTRAINT profiles_failed_pin_attempts_non_negative CHECK ((failed_pin_attempts >= 0))
);

--
-- Name: COLUMN profiles.avatar_url; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.profiles.avatar_url IS 'Optional custom profile avatar image URL. When set, the client uses this instead of avatar_id.';

--
-- Name: provider_credentials; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.provider_credentials (
    user_id uuid NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL,
    provider text NOT NULL,
    credential_json jsonb DEFAULT '{}'::jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT provider_credentials_provider_not_blank CHECK ((btrim(provider) <> ''::text))
);

--
-- Name: sync_push_audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sync_push_audit_logs (
    id uuid DEFAULT extensions.gen_random_uuid() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    surface text NOT NULL,
    user_id uuid NOT NULL,
    auth_uid uuid,
    profile_id integer,
    platform text,
    request_user_agent text,
    request_ip text,
    request_method text,
    request_path text,
    old_row_count integer,
    incoming_row_count integer,
    deleted_row_count integer,
    old_payload_hash text,
    incoming_payload_hash text,
    deleted_item_hashes jsonb DEFAULT '[]'::jsonb NOT NULL,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT sync_push_audit_logs_surface_check CHECK ((surface = ANY (ARRAY['addons'::text, 'plugins'::text, 'profile_settings'::text])))
);

--
-- Name: tracker_tv_login_sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tracker_tv_login_sessions (
    code text NOT NULL,
    tracker text NOT NULL,
    device_nonce text NOT NULL,
    owner_user_id uuid NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    access_token text,
    refresh_token text,
    expires_in integer,
    tracker_user_id text,
    tracker_username text,
    redirect_base_url text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    CONSTRAINT tracker_tv_login_sessions_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'ready'::text, 'expired'::text]))),
    CONSTRAINT tracker_tv_login_sessions_tracker_check CHECK ((tracker = ANY (ARRAY['mal'::text, 'anilist'::text, 'kitsu'::text])))
);

--
-- Name: tv_login_sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tv_login_sessions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    code text NOT NULL,
    device_nonce text NOT NULL,
    device_name text,
    status text DEFAULT 'pending'::text NOT NULL,
    approved_user_id uuid,
    poll_interval_seconds integer DEFAULT 3 NOT NULL,
    poll_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone DEFAULT (now() + '00:02:00'::interval) NOT NULL,
    approved_at timestamp with time zone,
    exchanged_at timestamp with time zone,
    CONSTRAINT tv_login_sessions_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'exchanged'::text, 'expired'::text, 'cancelled'::text])))
);

--
-- Name: user_activity_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_activity_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    user_id uuid NOT NULL,
    actor_user_id uuid,
    profile_id integer,
    platform text DEFAULT 'unknown'::text NOT NULL,
    app_version text,
    device_id text,
    device_name text,
    event_type text NOT NULL,
    entity_type text,
    entity_key text,
    action text,
    status text NOT NULL,
    duration_ms integer,
    item_count integer,
    error_code text,
    error_message text,
    correlation_id uuid,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT user_activity_events_status_check CHECK ((status = ANY (ARRAY['started'::text, 'succeeded'::text, 'failed'::text, 'skipped'::text])))
);

--
-- Name: user_session_devices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_session_devices (
    session_id uuid NOT NULL,
    user_id uuid NOT NULL,
    client_name text NOT NULL,
    client_version text,
    platform text NOT NULL,
    device_name text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    installation_id text NOT NULL,
    CONSTRAINT user_session_devices_client_name_length CHECK ((char_length(client_name) <= 80)),
    CONSTRAINT user_session_devices_client_version_length CHECK ((char_length(client_version) <= 40)),
    CONSTRAINT user_session_devices_device_name_length CHECK ((char_length(device_name) <= 160)),
    CONSTRAINT user_session_devices_installation_id_format CHECK ((((char_length(installation_id) >= 16) AND (char_length(installation_id) <= 96)) AND (installation_id ~ '^[A-Za-z0-9_-]+$'::text))),
    CONSTRAINT user_session_devices_official_client CHECK ((client_name = ANY (ARRAY['Nuvio Web'::text, 'Nuvio Mobile'::text, 'Nuvio TV'::text, 'Nuvio Desktop'::text]))),
    CONSTRAINT user_session_devices_platform_length CHECK ((char_length(platform) <= 80))
);

--
-- Name: watch_progress_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.watch_progress_events (
    event_id bigint NOT NULL,
    user_id uuid NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL,
    operation text NOT NULL,
    progress_key text NOT NULL,
    content_id text NOT NULL,
    content_type text NOT NULL,
    video_id text DEFAULT ''::text NOT NULL,
    season integer,
    episode integer,
    "position" bigint DEFAULT 0 NOT NULL,
    duration bigint DEFAULT 0 NOT NULL,
    last_watched bigint DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT watch_progress_events_operation_check CHECK ((operation = ANY (ARRAY['upsert'::text, 'delete'::text])))
)
WITH (autovacuum_vacuum_scale_factor='0.02', autovacuum_vacuum_threshold='1000', autovacuum_analyze_scale_factor='0.01', autovacuum_analyze_threshold='1000');

--
-- Name: watch_progress_events_event_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.watch_progress_events_event_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

--
-- Name: watch_progress_events_event_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.watch_progress_events_event_id_seq OWNED BY public.watch_progress_events.event_id;

--
-- Name: watched_item_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.watched_item_events (
    event_id bigint NOT NULL,
    user_id uuid NOT NULL,
    profile_id integer DEFAULT 1 NOT NULL,
    operation text NOT NULL,
    content_id text NOT NULL,
    content_type text NOT NULL,
    title text DEFAULT ''::text NOT NULL,
    season integer,
    episode integer,
    watched_at bigint DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT watched_item_events_operation_check CHECK ((operation = ANY (ARRAY['upsert'::text, 'delete'::text])))
);

--
-- Name: watched_item_events_event_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.watched_item_events_event_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

--
-- Name: watched_item_events_event_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.watched_item_events_event_id_seq OWNED BY public.watched_item_events.event_id;

--
-- Name: watch_progress_events event_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watch_progress_events ALTER COLUMN event_id SET DEFAULT nextval('public.watch_progress_events_event_id_seq'::regclass);

--
-- Name: watched_item_events event_id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watched_item_events ALTER COLUMN event_id SET DEFAULT nextval('public.watched_item_events_event_id_seq'::regclass);

--
-- Name: addons addons_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.addons
    ADD CONSTRAINT addons_pkey PRIMARY KEY (id);

--
-- Name: avatar_catalog avatar_catalog_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.avatar_catalog
    ADD CONSTRAINT avatar_catalog_pkey PRIMARY KEY (id);

--
-- Name: collections collections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.collections
    ADD CONSTRAINT collections_pkey PRIMARY KEY (id);

--
-- Name: collections collections_user_profile_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.collections
    ADD CONSTRAINT collections_user_profile_unique UNIQUE (user_id, profile_id);

--
-- Name: home_catalog_settings home_catalog_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.home_catalog_settings
    ADD CONSTRAINT home_catalog_settings_pkey PRIMARY KEY (id);

--
-- Name: home_catalog_settings home_catalog_settings_user_profile_platform_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.home_catalog_settings
    ADD CONSTRAINT home_catalog_settings_user_profile_platform_unique UNIQUE (user_id, profile_id, platform);

--
-- Name: library_item_events library_item_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.library_item_events
    ADD CONSTRAINT library_item_events_pkey PRIMARY KEY (event_id);

--
-- Name: library_items library_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.library_items
    ADD CONSTRAINT library_items_pkey PRIMARY KEY (id);

--
-- Name: library_items library_items_user_id_content_id_content_type_profile_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.library_items
    ADD CONSTRAINT library_items_user_id_content_id_content_type_profile_id_key UNIQUE (user_id, content_id, content_type, profile_id);

--
-- Name: plugins plugins_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plugins
    ADD CONSTRAINT plugins_pkey PRIMARY KEY (id);

--
-- Name: profile_settings_blobs profile_settings_blobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profile_settings_blobs
    ADD CONSTRAINT profile_settings_blobs_pkey PRIMARY KEY (id);

--
-- Name: profile_settings_blobs profile_settings_blobs_user_profile_platform_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profile_settings_blobs
    ADD CONSTRAINT profile_settings_blobs_user_profile_platform_unique UNIQUE (user_id, profile_id, platform);

--
-- Name: profile_tracker_settings profile_tracker_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profile_tracker_settings
    ADD CONSTRAINT profile_tracker_settings_pkey PRIMARY KEY (user_id, profile_id, tracker);

--
-- Name: profiles profiles_avatar_url_http_check; Type: CHECK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE public.profiles
    ADD CONSTRAINT profiles_avatar_url_http_check CHECK (((avatar_url IS NULL) OR ((char_length(avatar_url) <= 2048) AND (avatar_url ~* '^https?://\S+$'::text)))) NOT VALID;

--
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);

--
-- Name: profiles profiles_user_id_profile_index_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_user_id_profile_index_key UNIQUE (user_id, profile_index);

--
-- Name: provider_credentials provider_credentials_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.provider_credentials
    ADD CONSTRAINT provider_credentials_pkey PRIMARY KEY (user_id, profile_id, provider);

--
-- Name: sync_push_audit_logs sync_push_audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sync_push_audit_logs
    ADD CONSTRAINT sync_push_audit_logs_pkey PRIMARY KEY (id);

--
-- Name: tracker_tv_login_sessions tracker_tv_login_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tracker_tv_login_sessions
    ADD CONSTRAINT tracker_tv_login_sessions_pkey PRIMARY KEY (code);

--
-- Name: tv_login_sessions tv_login_sessions_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tv_login_sessions
    ADD CONSTRAINT tv_login_sessions_code_key UNIQUE (code);

--
-- Name: tv_login_sessions tv_login_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tv_login_sessions
    ADD CONSTRAINT tv_login_sessions_pkey PRIMARY KEY (id);

--
-- Name: user_activity_events user_activity_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_activity_events
    ADD CONSTRAINT user_activity_events_pkey PRIMARY KEY (id);

--
-- Name: user_session_devices user_session_devices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_session_devices
    ADD CONSTRAINT user_session_devices_pkey PRIMARY KEY (session_id);

--
-- Name: user_session_devices user_session_devices_user_installation_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_session_devices
    ADD CONSTRAINT user_session_devices_user_installation_unique UNIQUE (user_id, installation_id);

--
-- Name: user_tracker_tokens user_tracker_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_tracker_tokens
    ADD CONSTRAINT user_tracker_tokens_pkey PRIMARY KEY (user_id, profile_id, tracker);

--
-- Name: watch_progress_events watch_progress_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watch_progress_events
    ADD CONSTRAINT watch_progress_events_pkey PRIMARY KEY (event_id);

--
-- Name: watch_progress watch_progress_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watch_progress
    ADD CONSTRAINT watch_progress_pkey PRIMARY KEY (id);

--
-- Name: watch_progress watch_progress_user_profile_progress_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watch_progress
    ADD CONSTRAINT watch_progress_user_profile_progress_key UNIQUE (user_id, profile_id, progress_key);

--
-- Name: watched_item_events watched_item_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watched_item_events
    ADD CONSTRAINT watched_item_events_pkey PRIMARY KEY (event_id);

--
-- Name: watched_items watched_items_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watched_items
    ADD CONSTRAINT watched_items_pkey PRIMARY KEY (id);

--
-- Name: addons_sort_order_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX addons_sort_order_idx ON public.addons USING btree (sort_order);

--
-- Name: idx_addons_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_addons_user_id ON public.addons USING btree (user_id);

--
-- Name: idx_addons_user_profile; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_addons_user_profile ON public.addons USING btree (user_id, profile_id);

--
-- Name: idx_avatar_catalog_active; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_avatar_catalog_active ON public.avatar_catalog USING btree (is_active, sort_order);

--
-- Name: idx_collections_user_profile; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_collections_user_profile ON public.collections USING btree (user_id, profile_id);

--
-- Name: idx_library_items_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_library_items_user_id ON public.library_items USING btree (user_id);

--
-- Name: idx_library_items_user_profile_added_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_library_items_user_profile_added_at ON public.library_items USING btree (user_id, profile_id, added_at DESC);

--
-- Name: idx_plugins_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_plugins_user_id ON public.plugins USING btree (user_id);

--
-- Name: idx_plugins_user_profile; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_plugins_user_profile ON public.plugins USING btree (user_id, profile_id);

--
-- Name: idx_profile_settings_blobs_user_profile; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_profile_settings_blobs_user_profile ON public.profile_settings_blobs USING btree (user_id, profile_id);

--
-- Name: idx_tv_login_sessions_approved_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tv_login_sessions_approved_user_id ON public.tv_login_sessions USING btree (approved_user_id);

--
-- Name: idx_tv_login_sessions_code; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tv_login_sessions_code ON public.tv_login_sessions USING btree (code);

--
-- Name: idx_tv_login_sessions_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tv_login_sessions_created_at ON public.tv_login_sessions USING btree (created_at);

--
-- Name: idx_tv_login_sessions_expires_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tv_login_sessions_expires_at ON public.tv_login_sessions USING btree (expires_at);

--
-- Name: idx_tv_login_sessions_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_tv_login_sessions_status ON public.tv_login_sessions USING btree (status);

--
-- Name: idx_watch_progress_events_owner_profile_event; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_watch_progress_events_owner_profile_event ON public.watch_progress_events USING btree (user_id, profile_id, event_id);

--
-- Name: idx_watched_item_events_owner_profile_event; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_watched_item_events_owner_profile_event ON public.watched_item_events USING btree (user_id, profile_id, event_id);

--
-- Name: idx_watched_items_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_watched_items_unique ON public.watched_items USING btree (user_id, content_id, COALESCE(season, '-1'::integer), COALESCE(episode, '-1'::integer), profile_id);

--
-- Name: idx_watched_items_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_watched_items_user_id ON public.watched_items USING btree (user_id);

--
-- Name: idx_watched_items_user_profile_watched_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_watched_items_user_profile_watched_at ON public.watched_items USING btree (user_id, profile_id, watched_at DESC);

--
-- Name: idx_wp_user_profile_lastwatched; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_wp_user_profile_lastwatched ON public.watch_progress USING btree (user_id, profile_id, last_watched DESC);

--
-- Name: library_item_events_owner_profile_event_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX library_item_events_owner_profile_event_idx ON public.library_item_events USING btree (user_id, profile_id, event_id);

--
-- Name: plugins_sort_order_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX plugins_sort_order_idx ON public.plugins USING btree (sort_order);

--
-- Name: sync_push_audit_logs_surface_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sync_push_audit_logs_surface_created_idx ON public.sync_push_audit_logs USING btree (surface, created_at DESC);

--
-- Name: sync_push_audit_logs_user_profile_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sync_push_audit_logs_user_profile_created_idx ON public.sync_push_audit_logs USING btree (user_id, profile_id, created_at DESC);

--
-- Name: tracker_tv_login_sessions_expires_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX tracker_tv_login_sessions_expires_idx ON public.tracker_tv_login_sessions USING btree (expires_at);

--
-- Name: tracker_tv_login_sessions_owner_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX tracker_tv_login_sessions_owner_idx ON public.tracker_tv_login_sessions USING btree (owner_user_id);

--
-- Name: uq_addon_url; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_addon_url ON public.addons USING btree (user_id, md5(url), profile_id);

--
-- Name: uq_plugin_url; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_plugin_url ON public.plugins USING btree (user_id, md5(url), profile_id);

--
-- Name: user_activity_events_actor_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_activity_events_actor_created_idx ON public.user_activity_events USING btree (actor_user_id, created_at DESC);

--
-- Name: user_activity_events_correlation_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_activity_events_correlation_idx ON public.user_activity_events USING btree (correlation_id) WHERE (correlation_id IS NOT NULL);

--
-- Name: user_activity_events_created_brin_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_activity_events_created_brin_idx ON public.user_activity_events USING brin (created_at);

--
-- Name: user_activity_events_event_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_activity_events_event_created_idx ON public.user_activity_events USING btree (event_type, created_at DESC);

--
-- Name: user_activity_events_non_success_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_activity_events_non_success_status_idx ON public.user_activity_events USING btree (status, created_at DESC) WHERE (status <> 'succeeded'::text);

--
-- Name: user_activity_events_user_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_activity_events_user_created_idx ON public.user_activity_events USING btree (user_id, created_at DESC);

--
-- Name: user_activity_events_user_profile_created_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_activity_events_user_profile_created_idx ON public.user_activity_events USING btree (user_id, profile_id, created_at DESC);

--
-- Name: user_session_devices_user_last_seen_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX user_session_devices_user_last_seen_idx ON public.user_session_devices USING btree (user_id, last_seen_at DESC);

--
-- Name: profiles cleanup_profile_scoped_data_before_delete; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER cleanup_profile_scoped_data_before_delete BEFORE DELETE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.cleanup_profile_scoped_data_on_delete();

--
-- Name: library_items library_item_delta_events_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER library_item_delta_events_trigger AFTER INSERT OR DELETE OR UPDATE ON public.library_items FOR EACH ROW EXECUTE FUNCTION public.record_library_item_delta_event();

--
-- Name: addons set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at BEFORE UPDATE ON public.addons FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

--
-- Name: plugins set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER set_updated_at BEFORE UPDATE ON public.plugins FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

--
-- Name: watch_progress trg_fix_watch_progress_key; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_fix_watch_progress_key BEFORE INSERT OR UPDATE ON public.watch_progress FOR EACH ROW EXECUTE FUNCTION public.fix_watch_progress_key();

--
-- Name: watch_progress watch_progress_delta_events_trigger; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER watch_progress_delta_events_trigger AFTER INSERT OR DELETE OR UPDATE ON public.watch_progress FOR EACH ROW EXECUTE FUNCTION public.record_watch_progress_delta_event();

--
-- Name: addons addons_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.addons
    ADD CONSTRAINT addons_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: collections collections_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.collections
    ADD CONSTRAINT collections_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: library_item_events library_item_events_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.library_item_events
    ADD CONSTRAINT library_item_events_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;
INSERT INTO nuvio_migrations.ntv_parts VALUES (2);
COMMIT;
SELECT 'Partie 2 sur 4 : installée' AS nTV;
