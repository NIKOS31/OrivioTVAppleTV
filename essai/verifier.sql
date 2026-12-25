\set QUIET on
\pset tuples_only on
INSERT INTO auth.users (id, email) VALUES ('00000000-0000-4000-8000-00000000000a', 'a@ntv.test'), ('00000000-0000-4000-8000-00000000000b', 'b@ntv.test');
CREATE SCHEMA essai; GRANT USAGE ON SCHEMA essai TO authenticated, anon;
CREATE TABLE essai.v (k text PRIMARY KEY, v jsonb); GRANT ALL ON essai.v TO authenticated;
CREATE FUNCTION essai.as_user(u text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', CASE WHEN u IS NULL THEN '' ELSE jsonb_build_object('role', 'authenticated',
    'sub', '00000000-0000-4000-8000-00000000000' || u)::text END, false) $$;
CREATE FUNCTION essai.ok(what text, good boolean) RETURNS text LANGUAGE plpgsql AS $$
BEGIN IF good IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', what; END IF; RETURN 'ok  ' || what; END $$;
CREATE FUNCTION essai.keep(p_k text, p_v jsonb) RETURNS void LANGUAGE sql AS $$
  INSERT INTO essai.v VALUES (p_k, p_v) ON CONFLICT (k) DO UPDATE SET v = excluded.v $$;
CREATE FUNCTION essai.g(p_k text) RETURNS jsonb LANGUAGE sql STABLE AS $$ SELECT v FROM essai.v WHERE k = p_k $$;
CREATE FUNCTION essai.refused(q text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN EXECUTE q; RETURN false; EXCEPTION WHEN insufficient_privilege OR invalid_authorization_specification THEN RETURN true; END $$;
CREATE FUNCTION essai.last_event(p_event text) RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT payload FROM realtime.messages WHERE event = p_event ORDER BY ctid DESC LIMIT 1 $$;
CREATE FUNCTION essai.age(p_device text, p_by interval) RETURNS void LANGUAGE sql SECURITY DEFINER AS $$
  UPDATE public.watch_party_members SET seen_at = now() - p_by WHERE device_id = p_device $$;

-- Synchronisation: what one device sends, another one of the same account gets back.
SET ROLE authenticated; SELECT essai.as_user('a');
SELECT public.sync_push_profiles('[{"profile_index":1,"name":"Un","avatar_id":"ntv.glasses"},{"profile_index":2,"name":"Deux","avatar_id":"ntv.curls"}]'::jsonb, 6, 'apple-tv');
SELECT essai.ok('profiles come back with their nTV portrait', (SELECT array_agg(name || ' ' || avatar_id ORDER BY profile_index) FROM public.sync_pull_profiles()) = ARRAY['Un ntv.glasses', 'Deux ntv.curls']);
SELECT public.sync_push_watch_progress('[{"content_id":"tt0000001","content_type":"series","video_id":"tt0000001:1:2","season":1,"episode":2,"position":600000,"duration":2400000,"last_watched":1700000000000}]'::jsonb, 1, 'apple-tv');
SELECT essai.ok('a position comes back', (SELECT position FROM public.sync_pull_watch_progress(1)) = 600000);
SELECT essai.ok('a position stays in its profile', NOT EXISTS (SELECT 1 FROM public.sync_pull_watch_progress(2)));
SELECT public.sync_push_watched_items('[{"content_id":"tt0000002","content_type":"movie","title":"Essai","watched_at":1700000000000}]'::jsonb, 1, 'windows');
SELECT essai.ok('a watched film comes back', (SELECT count(*) FROM public.sync_pull_watched_items(1)) = 1);
SELECT essai.as_user('b');
SELECT essai.ok('the other account sees none of it', (SELECT count(*) FROM public.sync_pull_watch_progress(1)) + (SELECT count(*) FROM public.sync_pull_watched_items(1)) + (SELECT count(*) FROM public.sync_pull_profiles()) + (SELECT count(*) FROM public.watch_progress) = 0);
RESET ROLE; SET ROLE anon; SELECT essai.as_user(NULL);
SELECT essai.ok('a visitor is turned away', essai.refused('SELECT public.sync_pull_profiles()') AND essai.refused('SELECT * FROM public.profiles') AND essai.refused('SELECT public.watch_party_preview(''AAAAAA'')'));
RESET ROLE;

-- Watch parties
SET ROLE authenticated; SELECT essai.as_user('a');
SELECT essai.ok('parties are enabled', public.watch_party_enabled() AND abs(public.watch_party_clock() - extract(epoch FROM clock_timestamp()) * 1000) < 5000);
SELECT essai.keep('a', public.watch_party_create(p_device_id => 'atv', p_display_name => 'Un', p_media => '{"type":"movie","meta_id":"tt1","meta_type":"movie","title":"Film","source":{"name":"4K DV"}}', p_playback => NULL, p_avatar_url => NULL, p_avatar_color => '#112233', p_profile_index => 1));
SELECT essai.ok('a party has a code and its host', essai.g('a') #>> '{party,code}' ~ '^[A-HJ-NP-Z2-9]{6}$' AND essai.g('a') #>> '{party,host_member_id}' = essai.g('a') ->> 'member_id' AND jsonb_array_length(essai.g('a') -> 'members') = 1);
SELECT essai.keep('pc', public.watch_party_join(essai.g('a') #>> '{party,code}', 'pc', 'Un', NULL, NULL, 1));
SELECT essai.ok('a second device of the same account takes its own seat', jsonb_array_length(essai.g('pc') -> 'members') = 2 AND essai.g('pc') ->> 'member_id' <> essai.g('a') ->> 'member_id');
SELECT essai.as_user('b');
SELECT essai.ok('an unknown code is reported', public.watch_party_join('ZZZZZZ', 'fire', 'Elle') ->> 'error' = 'party_not_found');
SELECT set_config('realtime.topic', 'watch-party:' || (essai.g('a') #>> '{party,id}'), false);
SELECT essai.ok('an outsider hears nothing', NOT EXISTS (SELECT 1 FROM realtime.messages));
SELECT essai.ok('an outsider cannot speak', essai.refused($q$INSERT INTO realtime.messages (topic, extension, event) VALUES (realtime.topic(), 'broadcast', 'state')$q$));
SELECT essai.ok('an outsider cannot steer', public.watch_party_update((essai.g('a') #>> '{party,id}')::uuid, 'atv', NULL, '{"seq":99}') ->> 'error' = 'not_member');
SELECT essai.ok('a preview names the host', public.watch_party_preview(lower(essai.g('a') #>> '{party,code}')) #>> '{host,display_name}' = 'Un');
SELECT essai.keep('b', public.watch_party_join(essai.g('a') #>> '{party,code}', 'fire', '  Elle ', 'http://nope', 'red', 1));
SELECT essai.ok('another account joins', jsonb_array_length(essai.g('b') -> 'members') = 3 AND essai.g('b') #>> '{members,2,display_name}' = 'Elle' AND essai.g('b') #>> '{members,2,avatar_url}' IS NULL);
SELECT essai.ok('the others are told', essai.last_event('member_joined') ->> 'member_id' = essai.g('b') ->> 'member_id');
SELECT essai.ok('a member hears the channel', EXISTS (SELECT 1 FROM realtime.messages));
INSERT INTO realtime.messages (topic, extension, event) VALUES (realtime.topic(), 'broadcast', 'state');
SELECT essai.ok('a member may speak', true);
SELECT essai.ok('a member steers', public.watch_party_update((essai.g('a') #>> '{party,id}')::uuid, 'fire', NULL, '{"seq":5,"paused":true,"position_ms":1000,"at":1}') #>> '{party,playback,seq}' = '5');
SELECT essai.ok('an older order is dropped', public.watch_party_update((essai.g('a') #>> '{party,id}')::uuid, 'fire', NULL, '{"seq":4,"paused":false,"position_ms":1,"at":1}') #>> '{party,playback,seq}' = '5');
SELECT essai.ok('a guest does not change the title', public.watch_party_update((essai.g('a') #>> '{party,id}')::uuid, 'fire', '{"type":"movie","meta_id":"tt9","meta_type":"movie"}') #>> '{party,media,meta_id}' = 'tt1');
SELECT essai.ok('a guest does not rule', public.watch_party_set_host_only((essai.g('a') #>> '{party,id}')::uuid, 'fire', true) ->> 'error' = 'not_host' AND public.watch_party_end((essai.g('a') #>> '{party,id}')::uuid, 'fire') ->> 'error' = 'not_host');
SELECT essai.keep('m', public.watch_party_send_message((essai.g('a') #>> '{party,id}')::uuid, 'fire', ' Coucou ', 'c1'));
SELECT essai.ok('a message is delivered once', essai.g('m') #>> '{message,body}' = 'Coucou' AND public.watch_party_send_message((essai.g('a') #>> '{party,id}')::uuid, 'fire', 'Coucou', 'c1') #> '{message,id}' = essai.g('m') #> '{message,id}' AND essai.last_event('chat') ->> 'mine' = 'false');
SELECT essai.as_user('a');
SELECT essai.ok('the host changes the version, the playback stays', public.watch_party_update((essai.g('a') #>> '{party,id}')::uuid, 'atv', '{"type":"movie","meta_id":"tt1","meta_type":"movie","source":{"name":"1080p"}}') #>> '{party,playback,seq}' = '5');
SELECT essai.ok('the host changes the title, the playback restarts', public.watch_party_update((essai.g('a') #>> '{party,id}')::uuid, 'atv', '{"type":"series","meta_id":"tt2","meta_type":"series","season":1,"episode":1}', '{"seq":6,"paused":false,"position_ms":0,"at":2}') #>> '{party,playback,seq}' = '6' AND essai.last_event('media') #>> '{media,meta_id}' = 'tt2');
SELECT essai.ok('host only', public.watch_party_set_host_only((essai.g('a') #>> '{party,id}')::uuid, 'atv', true) #>> '{party,host_only}' = 'true');
SELECT essai.ok('messages are listed', jsonb_array_length(public.watch_party_list_messages((essai.g('a') #>> '{party,id}')::uuid, 'pc') -> 'messages') = 1);
SELECT essai.ok('a phone follows its profile''s seat', public.watch_party_link_profile('phone', 1) ->> 'member_id' IN (essai.g('a') ->> 'member_id', essai.g('pc') ->> 'member_id') AND public.watch_party_send_message((essai.g('a') #>> '{party,id}')::uuid, 'phone', 'Salut', 'p1') ? 'message');
SELECT essai.as_user('b');
SELECT essai.ok('a guest no longer steers', public.watch_party_update((essai.g('a') #>> '{party,id}')::uuid, 'fire', NULL, '{"seq":50}') #>> '{party,playback,seq}' = '6');
SELECT essai.as_user('a');
SELECT essai.age('atv', '11 minutes');
SELECT essai.ok('a silent host hands over', public.watch_party_heartbeat((essai.g('a') #>> '{party,id}')::uuid, 'pc') #>> '{party,host_member_id}' = essai.g('pc') ->> 'member_id' AND essai.last_event('member_left') ->> 'reason' = 'timeout');
SELECT essai.ok('and can come back to the same seat', public.watch_party_heartbeat((essai.g('a') #>> '{party,id}')::uuid, 'atv') ->> 'error' = 'not_member' AND public.watch_party_join(essai.g('a') #>> '{party,code}', 'atv', 'Un') ->> 'member_id' = essai.g('a') ->> 'member_id');
SELECT essai.ok('a removed guest is out', jsonb_array_length(public.watch_party_remove_member((essai.g('a') #>> '{party,id}')::uuid, 'pc', (essai.g('b') ->> 'member_id')::uuid) -> 'members') = 2);
SELECT essai.as_user('b');
SELECT essai.ok('and stays out', public.watch_party_join(essai.g('a') #>> '{party,code}', 'fire', 'Elle') ->> 'error' = 'removed' AND NOT EXISTS (SELECT 1 FROM realtime.messages));
SELECT essai.ok('internal functions are closed', essai.refused(format('SELECT public.watch_party_drop(%L, ''left'')', essai.g('a') ->> 'member_id')) AND essai.refused('SELECT * FROM public.watch_parties'));
SELECT essai.as_user('a');
SELECT public.watch_party_leave((essai.g('a') #>> '{party,id}')::uuid, 'atv');
SELECT essai.ok('the host ends the party', public.watch_party_end((essai.g('a') #>> '{party,id}')::uuid, 'pc') ->> 'ok' = 'true' AND public.watch_party_join(essai.g('a') #>> '{party,code}', 'pc', 'Un') ->> 'error' = 'party_ended' AND public.watch_party_heartbeat((essai.g('a') #>> '{party,id}')::uuid, 'pc') ->> 'error' = 'party_ended');
SELECT essai.keep('solo', public.watch_party_create('atv', 'Un', '{"type":"movie","meta_id":"tt3","meta_type":"movie"}'));
SELECT public.watch_party_leave((essai.g('solo') #>> '{party,id}')::uuid, 'atv');
SELECT essai.ok('an empty party ends', public.watch_party_preview(essai.g('solo') #>> '{party,code}') ->> 'error' = 'party_ended');
RESET ROLE;
DELETE FROM auth.users WHERE id = '00000000-0000-4000-8000-00000000000a';
SELECT essai.ok('deleting an account deletes its data', NOT EXISTS (SELECT 1 FROM public.profiles) AND NOT EXISTS (SELECT 1 FROM public.watch_progress) AND NOT EXISTS (SELECT 1 FROM public.watch_party_members WHERE user_id = '00000000-0000-4000-8000-00000000000a'));
