-- nTV, base de synchronisation : partie 3 sur 4
-- D'après NuvioMedia/self-host (licence Apache 2.0), adapté à Supabase.
BEGIN;
SET LOCAL search_path = '';
SET LOCAL check_function_bodies = false;
DO $$ BEGIN
  IF (SELECT count(*) FROM nuvio_migrations.ntv_parts) <> 2 THEN RAISE EXCEPTION 'Partie 3 : lancez les parties dans l''ordre, une seule fois chacune'; END IF;
END $$;
--
-- Name: library_items library_items_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.library_items
    ADD CONSTRAINT library_items_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: plugins plugins_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plugins
    ADD CONSTRAINT plugins_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: profile_settings_blobs profile_settings_blobs_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profile_settings_blobs
    ADD CONSTRAINT profile_settings_blobs_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: profile_tracker_settings profile_tracker_settings_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profile_tracker_settings
    ADD CONSTRAINT profile_tracker_settings_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: profiles profiles_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: provider_credentials provider_credentials_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.provider_credentials
    ADD CONSTRAINT provider_credentials_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: tracker_tv_login_sessions tracker_tv_login_sessions_owner_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tracker_tv_login_sessions
    ADD CONSTRAINT tracker_tv_login_sessions_owner_user_id_fkey FOREIGN KEY (owner_user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: tv_login_sessions tv_login_sessions_approved_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tv_login_sessions
    ADD CONSTRAINT tv_login_sessions_approved_user_id_fkey FOREIGN KEY (approved_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;

--
-- Name: user_activity_events user_activity_events_actor_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_activity_events
    ADD CONSTRAINT user_activity_events_actor_user_id_fkey FOREIGN KEY (actor_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;

--
-- Name: user_activity_events user_activity_events_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_activity_events
    ADD CONSTRAINT user_activity_events_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: user_session_devices user_session_devices_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_session_devices
    ADD CONSTRAINT user_session_devices_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: user_tracker_tokens user_tracker_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_tracker_tokens
    ADD CONSTRAINT user_tracker_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: watch_progress watch_progress_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watch_progress
    ADD CONSTRAINT watch_progress_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: watched_item_events watched_item_events_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watched_item_events
    ADD CONSTRAINT watched_item_events_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: watched_items watched_items_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.watched_items
    ADD CONSTRAINT watched_items_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

--
-- Name: tv_login_sessions No direct access to tv_login_sessions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "No direct access to tv_login_sessions" ON public.tv_login_sessions TO authenticated, anon USING (false) WITH CHECK (false);

--
-- Name: home_catalog_settings Users can insert own home catalog settings; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can insert own home catalog settings" ON public.home_catalog_settings FOR INSERT WITH CHECK ((user_id = auth.uid()));

--
-- Name: addons Users can manage own addons; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own addons" ON public.addons USING ((( SELECT auth.uid() AS uid) = user_id)) WITH CHECK ((( SELECT auth.uid() AS uid) = user_id));

--
-- Name: collections Users can manage own collections; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own collections" ON public.collections USING ((( SELECT auth.uid() AS uid) = user_id)) WITH CHECK ((( SELECT auth.uid() AS uid) = user_id));

--
-- Name: library_items Users can manage own library items; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own library items" ON public.library_items USING ((( SELECT auth.uid() AS uid) = user_id)) WITH CHECK ((( SELECT auth.uid() AS uid) = user_id));

--
-- Name: plugins Users can manage own plugins; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own plugins" ON public.plugins USING ((auth.uid() = user_id)) WITH CHECK ((auth.uid() = user_id));

--
-- Name: profile_settings_blobs Users can manage own profile settings blobs; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own profile settings blobs" ON public.profile_settings_blobs USING ((( SELECT auth.uid() AS uid) = user_id)) WITH CHECK ((( SELECT auth.uid() AS uid) = user_id));

--
-- Name: provider_credentials Users can manage own provider credentials; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own provider credentials" ON public.provider_credentials USING ((( SELECT auth.uid() AS uid) = user_id)) WITH CHECK ((( SELECT auth.uid() AS uid) = user_id));

--
-- Name: watch_progress Users can manage own watch progress; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own watch progress" ON public.watch_progress USING ((( SELECT auth.uid() AS uid) = user_id)) WITH CHECK ((( SELECT auth.uid() AS uid) = user_id));

--
-- Name: watched_items Users can manage own watched items; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage own watched items" ON public.watched_items USING ((( SELECT auth.uid() AS uid) = user_id)) WITH CHECK ((( SELECT auth.uid() AS uid) = user_id));

--
-- Name: home_catalog_settings Users can read own home catalog settings; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can read own home catalog settings" ON public.home_catalog_settings FOR SELECT USING ((user_id = auth.uid()));

--
-- Name: user_session_devices Users can read their own session device metadata; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can read their own session device metadata" ON public.user_session_devices FOR SELECT TO authenticated USING ((user_id = auth.uid()));

--
-- Name: home_catalog_settings Users can update own home catalog settings; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can update own home catalog settings" ON public.home_catalog_settings FOR UPDATE USING ((user_id = auth.uid()));

--
-- Name: profiles Users manage own profiles; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users manage own profiles" ON public.profiles USING (public.can_access_user_data(user_id)) WITH CHECK ((user_id = public.get_sync_owner()));

--
-- Name: addons; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.addons ENABLE ROW LEVEL SECURITY;

--
-- Name: avatar_catalog; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.avatar_catalog ENABLE ROW LEVEL SECURITY;

--
-- Name: avatar_catalog avatar_catalog is world-readable; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "avatar_catalog is world-readable" ON public.avatar_catalog FOR SELECT TO authenticated, anon USING (true);

--
-- Name: collections; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.collections ENABLE ROW LEVEL SECURITY;

--
-- Name: home_catalog_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.home_catalog_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: library_item_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.library_item_events ENABLE ROW LEVEL SECURITY;

--
-- Name: library_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.library_items ENABLE ROW LEVEL SECURITY;

--
-- Name: plugins; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.plugins ENABLE ROW LEVEL SECURITY;

--
-- Name: profile_settings_blobs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profile_settings_blobs ENABLE ROW LEVEL SECURITY;

--
-- Name: profile_tracker_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profile_tracker_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: provider_credentials; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.provider_credentials ENABLE ROW LEVEL SECURITY;

--
-- Name: sync_push_audit_logs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sync_push_audit_logs ENABLE ROW LEVEL SECURITY;

--
-- Name: tracker_tv_login_sessions tracker_sessions_owner_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tracker_sessions_owner_read ON public.tracker_tv_login_sessions FOR SELECT USING ((auth.uid() = owner_user_id));

--
-- Name: profile_tracker_settings tracker_settings_owner_rw; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tracker_settings_owner_rw ON public.profile_tracker_settings USING ((user_id = public.get_sync_owner())) WITH CHECK ((user_id = public.get_sync_owner()));

--
-- Name: user_tracker_tokens tracker_tokens_owner_rw; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tracker_tokens_owner_rw ON public.user_tracker_tokens USING ((user_id = public.get_sync_owner())) WITH CHECK ((user_id = public.get_sync_owner()));

--
-- Name: tracker_tv_login_sessions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tracker_tv_login_sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: tv_login_sessions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tv_login_sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: user_activity_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_activity_events ENABLE ROW LEVEL SECURITY;

--
-- Name: user_session_devices; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_session_devices ENABLE ROW LEVEL SECURITY;

--
-- Name: user_tracker_tokens; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_tracker_tokens ENABLE ROW LEVEL SECURITY;

--
-- Name: watch_progress; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.watch_progress ENABLE ROW LEVEL SECURITY;

--
-- Name: watch_progress_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.watch_progress_events ENABLE ROW LEVEL SECURITY;

--
-- Name: watched_item_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.watched_item_events ENABLE ROW LEVEL SECURITY;

--
-- Name: watched_items; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.watched_items ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--

REVOKE USAGE ON SCHEMA public FROM PUBLIC;

GRANT USAGE ON SCHEMA public TO postgres;

GRANT USAGE ON SCHEMA public TO anon;

GRANT USAGE ON SCHEMA public TO authenticated;

GRANT USAGE ON SCHEMA public TO service_role;

GRANT USAGE ON SCHEMA public TO supabase_monitor;

--
-- Name: FUNCTION approve_tv_login_session(p_code text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.approve_tv_login_session(p_code text) TO anon;

GRANT ALL ON FUNCTION public.approve_tv_login_session(p_code text) TO authenticated;

GRANT ALL ON FUNCTION public.approve_tv_login_session(p_code text) TO service_role;

--
-- Name: FUNCTION can_access_user_data(p_user_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.can_access_user_data(p_user_id uuid) FROM PUBLIC;

GRANT ALL ON FUNCTION public.can_access_user_data(p_user_id uuid) TO authenticated;

GRANT ALL ON FUNCTION public.can_access_user_data(p_user_id uuid) TO service_role;

--
-- Name: FUNCTION cleanup_anonymous_users(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.cleanup_anonymous_users() TO anon;

GRANT ALL ON FUNCTION public.cleanup_anonymous_users() TO authenticated;

GRANT ALL ON FUNCTION public.cleanup_anonymous_users() TO service_role;

--
-- Name: FUNCTION cleanup_profile_scoped_data_on_delete(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.cleanup_profile_scoped_data_on_delete() FROM PUBLIC;

GRANT ALL ON FUNCTION public.cleanup_profile_scoped_data_on_delete() TO service_role;

--
-- Name: FUNCTION clear_profile_pin(p_profile_id integer, p_current_pin text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.clear_profile_pin(p_profile_id integer, p_current_pin text) TO anon;

GRANT ALL ON FUNCTION public.clear_profile_pin(p_profile_id integer, p_current_pin text) TO authenticated;

GRANT ALL ON FUNCTION public.clear_profile_pin(p_profile_id integer, p_current_pin text) TO service_role;

--
-- Name: FUNCTION clear_profile_pin_with_account_password(p_account_password text, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.clear_profile_pin_with_account_password(p_account_password text, p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.clear_profile_pin_with_account_password(p_account_password text, p_profile_id integer) TO authenticated;

GRANT ALL ON FUNCTION public.clear_profile_pin_with_account_password(p_account_password text, p_profile_id integer) TO service_role;

--
-- Name: FUNCTION clear_tracker_tokens(p_profile_id integer, p_tracker text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.clear_tracker_tokens(p_profile_id integer, p_tracker text) TO anon;

GRANT ALL ON FUNCTION public.clear_tracker_tokens(p_profile_id integer, p_tracker text) TO authenticated;

GRANT ALL ON FUNCTION public.clear_tracker_tokens(p_profile_id integer, p_tracker text) TO service_role;

--
-- Name: FUNCTION consume_tv_login_session(p_code text, p_device_nonce text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.consume_tv_login_session(p_code text, p_device_nonce text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.consume_tv_login_session(p_code text, p_device_nonce text) TO service_role;

--
-- Name: FUNCTION delete_profile_scoped_data(p_user_id uuid, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.delete_profile_scoped_data(p_user_id uuid, p_profile_id integer) FROM PUBLIC;

GRANT ALL ON FUNCTION public.delete_profile_scoped_data(p_user_id uuid, p_profile_id integer) TO service_role;

--
-- Name: FUNCTION emit_sync_invalidation(p_user_id uuid, p_profile_id integer, p_surface text, p_metadata jsonb); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.emit_sync_invalidation(p_user_id uuid, p_profile_id integer, p_surface text, p_metadata jsonb) TO postgres;

GRANT ALL ON FUNCTION public.emit_sync_invalidation(p_user_id uuid, p_profile_id integer, p_surface text, p_metadata jsonb) TO anon;

GRANT ALL ON FUNCTION public.emit_sync_invalidation(p_user_id uuid, p_profile_id integer, p_surface text, p_metadata jsonb) TO authenticated;

GRANT ALL ON FUNCTION public.emit_sync_invalidation(p_user_id uuid, p_profile_id integer, p_surface text, p_metadata jsonb) TO service_role;

--
-- Name: FUNCTION expire_old_tv_login_sessions(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.expire_old_tv_login_sessions() FROM PUBLIC;

GRANT ALL ON FUNCTION public.expire_old_tv_login_sessions() TO anon;

GRANT ALL ON FUNCTION public.expire_old_tv_login_sessions() TO authenticated;

GRANT ALL ON FUNCTION public.expire_old_tv_login_sessions() TO service_role;

--
-- Name: FUNCTION fix_watch_progress_key(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.fix_watch_progress_key() TO anon;

GRANT ALL ON FUNCTION public.fix_watch_progress_key() TO authenticated;

GRANT ALL ON FUNCTION public.fix_watch_progress_key() TO service_role;

--
-- Name: TABLE avatar_catalog; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.avatar_catalog TO anon;

GRANT ALL ON TABLE public.avatar_catalog TO authenticated;

GRANT ALL ON TABLE public.avatar_catalog TO service_role;

GRANT SELECT ON TABLE public.avatar_catalog TO supabase_monitor;

--
-- Name: FUNCTION get_avatar_catalog(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.get_avatar_catalog() TO anon;

GRANT ALL ON FUNCTION public.get_avatar_catalog() TO authenticated;

GRANT ALL ON FUNCTION public.get_avatar_catalog() TO service_role;

--
-- Name: TABLE profile_tracker_settings; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.profile_tracker_settings TO anon;

GRANT ALL ON TABLE public.profile_tracker_settings TO authenticated;

GRANT ALL ON TABLE public.profile_tracker_settings TO service_role;

GRANT SELECT ON TABLE public.profile_tracker_settings TO supabase_monitor;

--
-- Name: FUNCTION get_profile_tracker_settings(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.get_profile_tracker_settings(p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.get_profile_tracker_settings(p_profile_id integer) TO authenticated;

GRANT ALL ON FUNCTION public.get_profile_tracker_settings(p_profile_id integer) TO service_role;

--
-- Name: FUNCTION get_sync_overview(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.get_sync_overview() TO service_role;

GRANT ALL ON FUNCTION public.get_sync_overview() TO anon;

GRANT ALL ON FUNCTION public.get_sync_overview() TO authenticated;

--
-- Name: FUNCTION get_sync_owner(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.get_sync_owner() TO service_role;

GRANT ALL ON FUNCTION public.get_sync_owner() TO authenticated;

--
-- Name: TABLE user_tracker_tokens; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.user_tracker_tokens TO anon;

GRANT ALL ON TABLE public.user_tracker_tokens TO authenticated;

GRANT ALL ON TABLE public.user_tracker_tokens TO service_role;

GRANT SELECT ON TABLE public.user_tracker_tokens TO supabase_monitor;

--
-- Name: FUNCTION get_tracker_tokens(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.get_tracker_tokens(p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.get_tracker_tokens(p_profile_id integer) TO authenticated;

GRANT ALL ON FUNCTION public.get_tracker_tokens(p_profile_id integer) TO service_role;

--
-- Name: FUNCTION handle_new_profile_default_addons(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.handle_new_profile_default_addons() TO anon;

GRANT ALL ON FUNCTION public.handle_new_profile_default_addons() TO authenticated;

GRANT ALL ON FUNCTION public.handle_new_profile_default_addons() TO service_role;

--
-- Name: FUNCTION handle_new_user_default_addons(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.handle_new_user_default_addons() TO anon;

GRANT ALL ON FUNCTION public.handle_new_user_default_addons() TO authenticated;

GRANT ALL ON FUNCTION public.handle_new_user_default_addons() TO service_role;

--
-- Name: FUNCTION health_ping(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.health_ping() TO anon;

GRANT ALL ON FUNCTION public.health_ping() TO authenticated;

GRANT ALL ON FUNCTION public.health_ping() TO service_role;

--
-- Name: FUNCTION list_my_sessions(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.list_my_sessions() FROM PUBLIC;

GRANT ALL ON FUNCTION public.list_my_sessions() TO postgres;

GRANT ALL ON FUNCTION public.list_my_sessions() TO authenticated;

GRANT ALL ON FUNCTION public.list_my_sessions() TO service_role;

--
-- Name: FUNCTION poll_tracker_tv_login_session(p_tracker text, p_code text, p_device_nonce text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.poll_tracker_tv_login_session(p_tracker text, p_code text, p_device_nonce text) TO anon;

GRANT ALL ON FUNCTION public.poll_tracker_tv_login_session(p_tracker text, p_code text, p_device_nonce text) TO authenticated;

GRANT ALL ON FUNCTION public.poll_tracker_tv_login_session(p_tracker text, p_code text, p_device_nonce text) TO service_role;

--
-- Name: FUNCTION poll_tv_login_session(p_code text, p_device_nonce text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.poll_tv_login_session(p_code text, p_device_nonce text) TO anon;

GRANT ALL ON FUNCTION public.poll_tv_login_session(p_code text, p_device_nonce text) TO authenticated;

GRANT ALL ON FUNCTION public.poll_tv_login_session(p_code text, p_device_nonce text) TO service_role;

--
-- Name: FUNCTION random_tv_login_code(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.random_tv_login_code() FROM PUBLIC;

GRANT ALL ON FUNCTION public.random_tv_login_code() TO anon;

GRANT ALL ON FUNCTION public.random_tv_login_code() TO authenticated;

GRANT ALL ON FUNCTION public.random_tv_login_code() TO service_role;

--
-- Name: FUNCTION record_activity_event(p_event_type text, p_status text, p_profile_id integer, p_platform text, p_app_version text, p_device_id text, p_device_name text, p_entity_type text, p_entity_key text, p_action text, p_duration_ms integer, p_item_count integer, p_error_code text, p_error_message text, p_correlation_id uuid, p_metadata jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.record_activity_event(p_event_type text, p_status text, p_profile_id integer, p_platform text, p_app_version text, p_device_id text, p_device_name text, p_entity_type text, p_entity_key text, p_action text, p_duration_ms integer, p_item_count integer, p_error_code text, p_error_message text, p_correlation_id uuid, p_metadata jsonb) FROM PUBLIC;

GRANT ALL ON FUNCTION public.record_activity_event(p_event_type text, p_status text, p_profile_id integer, p_platform text, p_app_version text, p_device_id text, p_device_name text, p_entity_type text, p_entity_key text, p_action text, p_duration_ms integer, p_item_count integer, p_error_code text, p_error_message text, p_correlation_id uuid, p_metadata jsonb) TO anon;

GRANT ALL ON FUNCTION public.record_activity_event(p_event_type text, p_status text, p_profile_id integer, p_platform text, p_app_version text, p_device_id text, p_device_name text, p_entity_type text, p_entity_key text, p_action text, p_duration_ms integer, p_item_count integer, p_error_code text, p_error_message text, p_correlation_id uuid, p_metadata jsonb) TO authenticated;

GRANT ALL ON FUNCTION public.record_activity_event(p_event_type text, p_status text, p_profile_id integer, p_platform text, p_app_version text, p_device_id text, p_device_name text, p_entity_type text, p_entity_key text, p_action text, p_duration_ms integer, p_item_count integer, p_error_code text, p_error_message text, p_correlation_id uuid, p_metadata jsonb) TO service_role;

--
-- Name: FUNCTION record_library_item_delta_event(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.record_library_item_delta_event() FROM PUBLIC;

GRANT ALL ON FUNCTION public.record_library_item_delta_event() TO postgres;

--
-- Name: FUNCTION record_watch_progress_delta_event(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.record_watch_progress_delta_event() FROM PUBLIC;

GRANT ALL ON FUNCTION public.record_watch_progress_delta_event() TO service_role;

--
-- Name: FUNCTION register_current_device(p_installation_id text, p_client_name text, p_client_version text, p_platform text, p_device_name text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.register_current_device(p_installation_id text, p_client_name text, p_client_version text, p_platform text, p_device_name text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.register_current_device(p_installation_id text, p_client_name text, p_client_version text, p_platform text, p_device_name text) TO postgres;

GRANT ALL ON FUNCTION public.register_current_device(p_installation_id text, p_client_name text, p_client_version text, p_platform text, p_device_name text) TO authenticated;

GRANT ALL ON FUNCTION public.register_current_device(p_installation_id text, p_client_name text, p_client_version text, p_platform text, p_device_name text) TO service_role;

--
-- Name: FUNCTION register_current_session(p_client_name text, p_client_version text, p_platform text, p_device_name text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.register_current_session(p_client_name text, p_client_version text, p_platform text, p_device_name text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.register_current_session(p_client_name text, p_client_version text, p_platform text, p_device_name text) TO postgres;

GRANT ALL ON FUNCTION public.register_current_session(p_client_name text, p_client_version text, p_platform text, p_device_name text) TO authenticated;

GRANT ALL ON FUNCTION public.register_current_session(p_client_name text, p_client_version text, p_platform text, p_device_name text) TO service_role;

--
-- Name: FUNCTION revoke_my_session(p_session_id uuid); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.revoke_my_session(p_session_id uuid) FROM PUBLIC;

GRANT ALL ON FUNCTION public.revoke_my_session(p_session_id uuid) TO postgres;

GRANT ALL ON FUNCTION public.revoke_my_session(p_session_id uuid) TO authenticated;

GRANT ALL ON FUNCTION public.revoke_my_session(p_session_id uuid) TO service_role;

--
-- Name: FUNCTION set_profile_pin(p_profile_id integer, p_pin text, p_current_pin text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.set_profile_pin(p_profile_id integer, p_pin text, p_current_pin text) TO anon;

GRANT ALL ON FUNCTION public.set_profile_pin(p_profile_id integer, p_pin text, p_current_pin text) TO authenticated;

GRANT ALL ON FUNCTION public.set_profile_pin(p_profile_id integer, p_pin text, p_current_pin text) TO service_role;

--
-- Name: FUNCTION set_updated_at(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.set_updated_at() TO anon;

GRANT ALL ON FUNCTION public.set_updated_at() TO authenticated;

GRANT ALL ON FUNCTION public.set_updated_at() TO service_role;

--
-- Name: FUNCTION start_tracker_tv_login_session(p_tracker text, p_device_nonce text, p_redirect_base_url text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.start_tracker_tv_login_session(p_tracker text, p_device_nonce text, p_redirect_base_url text) TO anon;

GRANT ALL ON FUNCTION public.start_tracker_tv_login_session(p_tracker text, p_device_nonce text, p_redirect_base_url text) TO authenticated;

GRANT ALL ON FUNCTION public.start_tracker_tv_login_session(p_tracker text, p_device_nonce text, p_redirect_base_url text) TO service_role;

--
-- Name: FUNCTION start_tv_login_session(p_device_nonce text, p_redirect_base_url text, p_device_name text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.start_tv_login_session(p_device_nonce text, p_redirect_base_url text, p_device_name text) TO anon;

GRANT ALL ON FUNCTION public.start_tv_login_session(p_device_nonce text, p_redirect_base_url text, p_device_name text) TO authenticated;

GRANT ALL ON FUNCTION public.start_tv_login_session(p_device_nonce text, p_redirect_base_url text, p_device_name text) TO service_role;

--
-- Name: FUNCTION sync_current_origin_client_id(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_current_origin_client_id() TO postgres;

GRANT ALL ON FUNCTION public.sync_current_origin_client_id() TO anon;

GRANT ALL ON FUNCTION public.sync_current_origin_client_id() TO authenticated;

GRANT ALL ON FUNCTION public.sync_current_origin_client_id() TO service_role;

--
-- Name: FUNCTION sync_delete_library_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_delete_library_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_delete_library_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_delete_library_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_delete_library_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_delete_profile_data(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_delete_profile_data(p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_delete_profile_data(p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_delete_profile_data(p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_delete_profile_data(p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_delete_profile_data(p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_delete_profile_data(p_profile_id integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_delete_profile_data(p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_delete_profile_data(p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_delete_provider_credentials(p_profile_id integer, p_provider text, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_delete_provider_credentials(p_profile_id integer, p_provider text, p_origin_client_id text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_delete_provider_credentials(p_profile_id integer, p_provider text, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_delete_provider_credentials(p_profile_id integer, p_provider text, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_delete_provider_credentials(p_profile_id integer, p_provider text, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_delete_watch_progress(p_keys jsonb, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_delete_watch_progress(p_progress_key text, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_progress_key text, p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_progress_key text, p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_progress_key text, p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_delete_watch_progress(p_keys jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_delete_watch_progress(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_delete_watched_items(p_keys jsonb, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_delete_watched_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_delete_watched_items(p_keys jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_export_account_backup(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_export_account_backup() FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_export_account_backup() TO postgres;

GRANT ALL ON FUNCTION public.sync_export_account_backup() TO anon;

GRANT ALL ON FUNCTION public.sync_export_account_backup() TO authenticated;

GRANT ALL ON FUNCTION public.sync_export_account_backup() TO service_role;

--
-- Name: FUNCTION sync_get_library_delta_cursor(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_get_library_delta_cursor(p_profile_id integer) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_get_library_delta_cursor(p_profile_id integer) TO postgres;

GRANT ALL ON FUNCTION public.sync_get_library_delta_cursor(p_profile_id integer) TO authenticated;

GRANT ALL ON FUNCTION public.sync_get_library_delta_cursor(p_profile_id integer) TO service_role;

--
-- Name: FUNCTION sync_get_watch_progress_delta_cursor(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_get_watch_progress_delta_cursor(p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_get_watch_progress_delta_cursor(p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_get_watched_items_delta_cursor(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_get_watched_items_delta_cursor(p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_get_watched_items_delta_cursor(p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_normalize_non_tracker_provider_credential(p_provider text, p_credential_json jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_normalize_non_tracker_provider_credential(p_provider text, p_credential_json jsonb) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_normalize_non_tracker_provider_credential(p_provider text, p_credential_json jsonb) TO postgres;

GRANT ALL ON FUNCTION public.sync_normalize_non_tracker_provider_credential(p_provider text, p_credential_json jsonb) TO service_role;

--
-- Name: FUNCTION sync_pull_collections(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_collections(p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_collections(p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_pull_collections(p_profile_id integer) TO authenticated;

--
-- Name: TABLE home_catalog_settings; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.home_catalog_settings TO anon;

GRANT ALL ON TABLE public.home_catalog_settings TO authenticated;

GRANT ALL ON TABLE public.home_catalog_settings TO service_role;

GRANT SELECT ON TABLE public.home_catalog_settings TO supabase_monitor;

--
-- Name: FUNCTION sync_pull_home_catalog_settings(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_home_catalog_settings(p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_home_catalog_settings(p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_pull_home_catalog_settings(p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_pull_home_catalog_settings(p_profile_id integer, p_platform text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_home_catalog_settings(p_profile_id integer, p_platform text) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_home_catalog_settings(p_profile_id integer, p_platform text) TO anon;

GRANT ALL ON FUNCTION public.sync_pull_home_catalog_settings(p_profile_id integer, p_platform text) TO authenticated;

--
-- Name: TABLE library_items; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.library_items TO anon;

GRANT ALL ON TABLE public.library_items TO authenticated;

GRANT ALL ON TABLE public.library_items TO service_role;

GRANT SELECT ON TABLE public.library_items TO supabase_monitor;

--
-- Name: FUNCTION sync_pull_library(p_profile_id integer, p_limit integer, p_offset integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_library(p_profile_id integer, p_limit integer, p_offset integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_library(p_profile_id integer, p_limit integer, p_offset integer) TO anon;

GRANT ALL ON FUNCTION public.sync_pull_library(p_profile_id integer, p_limit integer, p_offset integer) TO authenticated;

--
-- Name: FUNCTION sync_pull_library_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_pull_library_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_pull_library_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer) TO postgres;

GRANT ALL ON FUNCTION public.sync_pull_library_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer) TO authenticated;

GRANT ALL ON FUNCTION public.sync_pull_library_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer) TO service_role;

--
-- Name: FUNCTION sync_pull_profile_locks(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_profile_locks() TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_profile_locks() TO anon;

GRANT ALL ON FUNCTION public.sync_pull_profile_locks() TO authenticated;

--
-- Name: FUNCTION sync_pull_profile_settings_blob(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_profile_settings_blob(p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_profile_settings_blob(p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_pull_profile_settings_blob(p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_pull_profile_settings_blob(p_profile_id integer, p_platform text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_profile_settings_blob(p_profile_id integer, p_platform text) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_profile_settings_blob(p_profile_id integer, p_platform text) TO anon;

GRANT ALL ON FUNCTION public.sync_pull_profile_settings_blob(p_profile_id integer, p_platform text) TO authenticated;

--
-- Name: FUNCTION sync_pull_profiles(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_profiles() TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_profiles() TO anon;

GRANT ALL ON FUNCTION public.sync_pull_profiles() TO authenticated;

--
-- Name: FUNCTION sync_pull_provider_credentials(p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_pull_provider_credentials(p_profile_id integer) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_pull_provider_credentials(p_profile_id integer) TO postgres;

GRANT ALL ON FUNCTION public.sync_pull_provider_credentials(p_profile_id integer) TO authenticated;

GRANT ALL ON FUNCTION public.sync_pull_provider_credentials(p_profile_id integer) TO service_role;

--
-- Name: TABLE watch_progress; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.watch_progress TO anon;

GRANT ALL ON TABLE public.watch_progress TO authenticated;

GRANT ALL ON TABLE public.watch_progress TO service_role;

GRANT SELECT ON TABLE public.watch_progress TO supabase_monitor;

--
-- Name: FUNCTION sync_pull_watch_progress(p_profile_id integer, p_since_last_watched bigint, p_limit integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_watch_progress(p_profile_id integer, p_since_last_watched bigint, p_limit integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_watch_progress(p_profile_id integer, p_since_last_watched bigint, p_limit integer) TO anon;

GRANT ALL ON FUNCTION public.sync_pull_watch_progress(p_profile_id integer, p_since_last_watched bigint, p_limit integer) TO authenticated;

--
-- Name: FUNCTION sync_pull_watch_progress_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_watch_progress_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_watch_progress_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer) TO authenticated;

--
-- Name: TABLE watched_items; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.watched_items TO anon;

GRANT ALL ON TABLE public.watched_items TO authenticated;

GRANT ALL ON TABLE public.watched_items TO service_role;

GRANT SELECT ON TABLE public.watched_items TO supabase_monitor;

--
-- Name: FUNCTION sync_pull_watched_items(p_profile_id integer, p_page integer, p_page_size integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_watched_items(p_profile_id integer, p_page integer, p_page_size integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_watched_items(p_profile_id integer, p_page integer, p_page_size integer) TO anon;

GRANT ALL ON FUNCTION public.sync_pull_watched_items(p_profile_id integer, p_page integer, p_page_size integer) TO authenticated;

--
-- Name: FUNCTION sync_pull_watched_items_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_pull_watched_items_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_pull_watched_items_delta(p_profile_id integer, p_since_event_id bigint, p_limit integer) TO authenticated;

--
-- Name: FUNCTION sync_push_addons(p_addons jsonb, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_addons(p_addons jsonb, p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_addons(p_addons jsonb, p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_push_addons(p_addons jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_addons(p_addons jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_addons(p_addons jsonb, p_profile_id integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_addons(p_addons jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_addons(p_addons jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_collections(p_profile_id integer, p_collections_json jsonb); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb) TO anon;

GRANT ALL ON FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb) TO authenticated;

--
-- Name: FUNCTION sync_push_collections(p_profile_id integer, p_collections_json jsonb, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_collections(p_profile_id integer, p_collections_json jsonb, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb) TO anon;

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb) TO authenticated;

--
-- Name: FUNCTION sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text) TO authenticated;

--
-- Name: FUNCTION sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_home_catalog_settings(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_library(p_items jsonb, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_push_library(p_items jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_library(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_library_items(p_items jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_push_library_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_push_library_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_library_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_library_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_plugins(p_plugins jsonb, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_plugins(p_plugins jsonb, p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_plugins(p_plugins jsonb, p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_push_plugins(p_plugins jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_plugins(p_plugins jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_plugins(p_plugins jsonb, p_profile_id integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_plugins(p_plugins jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_plugins(p_plugins jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb) TO anon;

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb) TO authenticated;

--
-- Name: FUNCTION sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text) TO authenticated;

--
-- Name: FUNCTION sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_profile_settings_blob(p_profile_id integer, p_settings_json jsonb, p_platform text, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_profiles(p_profiles jsonb); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb) TO anon;

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb) TO authenticated;

--
-- Name: FUNCTION sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer) TO anon;

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer) TO authenticated;

--
-- Name: FUNCTION sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_profiles(p_profiles jsonb, p_client_max_profiles integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_push_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_push_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_watch_progress(p_entries jsonb, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_push_watch_progress(p_entries jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_watch_progress(p_entries jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_push_watched_items(p_items jsonb, p_profile_id integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer) TO service_role;

GRANT ALL ON FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer) TO anon;

GRANT ALL ON FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer) TO authenticated;

--
-- Name: FUNCTION sync_push_watched_items(p_items jsonb, p_profile_id integer, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_push_watched_items(p_items jsonb, p_profile_id integer, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_restore_account_backup(p_backup jsonb, p_mode text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_restore_account_backup(p_backup jsonb, p_mode text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_restore_account_backup(p_backup jsonb, p_mode text) TO postgres;

--
-- Name: FUNCTION sync_seed_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.sync_seed_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) FROM PUBLIC;

GRANT ALL ON FUNCTION public.sync_seed_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_seed_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_seed_provider_credentials(p_profile_id integer, p_credentials jsonb, p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION sync_set_origin_client_id(p_origin_client_id text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.sync_set_origin_client_id(p_origin_client_id text) TO postgres;

GRANT ALL ON FUNCTION public.sync_set_origin_client_id(p_origin_client_id text) TO anon;

GRANT ALL ON FUNCTION public.sync_set_origin_client_id(p_origin_client_id text) TO authenticated;

GRANT ALL ON FUNCTION public.sync_set_origin_client_id(p_origin_client_id text) TO service_role;

--
-- Name: FUNCTION upsert_profile_tracker_settings(p_profile_id integer, p_tracker text, p_enabled_statuses text[], p_row_order text[], p_send_progress boolean); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.upsert_profile_tracker_settings(p_profile_id integer, p_tracker text, p_enabled_statuses text[], p_row_order text[], p_send_progress boolean) TO anon;

GRANT ALL ON FUNCTION public.upsert_profile_tracker_settings(p_profile_id integer, p_tracker text, p_enabled_statuses text[], p_row_order text[], p_send_progress boolean) TO authenticated;

GRANT ALL ON FUNCTION public.upsert_profile_tracker_settings(p_profile_id integer, p_tracker text, p_enabled_statuses text[], p_row_order text[], p_send_progress boolean) TO service_role;

--
-- Name: FUNCTION upsert_tracker_tokens(p_profile_id integer, p_tracker text, p_access_token text, p_refresh_token text, p_expires_in_seconds integer, p_tracker_user_id text, p_username text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.upsert_tracker_tokens(p_profile_id integer, p_tracker text, p_access_token text, p_refresh_token text, p_expires_in_seconds integer, p_tracker_user_id text, p_username text) TO anon;

GRANT ALL ON FUNCTION public.upsert_tracker_tokens(p_profile_id integer, p_tracker text, p_access_token text, p_refresh_token text, p_expires_in_seconds integer, p_tracker_user_id text, p_username text) TO authenticated;

GRANT ALL ON FUNCTION public.upsert_tracker_tokens(p_profile_id integer, p_tracker text, p_access_token text, p_refresh_token text, p_expires_in_seconds integer, p_tracker_user_id text, p_username text) TO service_role;

--
-- Name: FUNCTION verify_profile_pin(p_profile_id integer, p_pin text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.verify_profile_pin(p_profile_id integer, p_pin text) TO anon;

GRANT ALL ON FUNCTION public.verify_profile_pin(p_profile_id integer, p_pin text) TO authenticated;

GRANT ALL ON FUNCTION public.verify_profile_pin(p_profile_id integer, p_pin text) TO service_role;

--
-- Name: TABLE addons; Type: ACL; Schema: public; Owner: -
--

-- Supabase bootstrap default privileges grant API roles on new public tables.
-- Revoke them explicitly where the production ACL intentionally omits access.
REVOKE ALL ON TABLE public.addons FROM PUBLIC, anon;

GRANT ALL ON TABLE public.addons TO authenticated;

GRANT ALL ON TABLE public.addons TO service_role;

GRANT SELECT ON TABLE public.addons TO supabase_monitor;

--
-- Name: TABLE collections; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.collections TO anon;

GRANT ALL ON TABLE public.collections TO authenticated;

GRANT ALL ON TABLE public.collections TO service_role;

GRANT SELECT ON TABLE public.collections TO supabase_monitor;

--
-- Name: TABLE library_item_events; Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON TABLE public.library_item_events FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE public.library_item_events TO postgres;

GRANT ALL ON TABLE public.library_item_events TO service_role;

GRANT SELECT ON TABLE public.library_item_events TO supabase_monitor;

--
-- Name: SEQUENCE library_item_events_event_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.library_item_events_event_id_seq TO postgres;

GRANT ALL ON SEQUENCE public.library_item_events_event_id_seq TO anon;

GRANT ALL ON SEQUENCE public.library_item_events_event_id_seq TO authenticated;

GRANT ALL ON SEQUENCE public.library_item_events_event_id_seq TO service_role;

--
-- Name: TABLE plugins; Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON TABLE public.plugins FROM PUBLIC, anon;

GRANT ALL ON TABLE public.plugins TO authenticated;

GRANT ALL ON TABLE public.plugins TO service_role;

GRANT SELECT ON TABLE public.plugins TO supabase_monitor;

--
-- Name: TABLE profile_settings_blobs; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.profile_settings_blobs TO anon;

GRANT ALL ON TABLE public.profile_settings_blobs TO authenticated;

GRANT ALL ON TABLE public.profile_settings_blobs TO service_role;

GRANT SELECT ON TABLE public.profile_settings_blobs TO supabase_monitor;

--
-- Name: TABLE profiles; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.profiles TO anon;

GRANT ALL ON TABLE public.profiles TO authenticated;

GRANT ALL ON TABLE public.profiles TO service_role;

GRANT SELECT ON TABLE public.profiles TO supabase_monitor;

--
-- Name: TABLE provider_credentials; Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON TABLE public.provider_credentials FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE public.provider_credentials TO postgres;

GRANT ALL ON TABLE public.provider_credentials TO service_role;

GRANT SELECT ON TABLE public.provider_credentials TO supabase_monitor;

--
-- Name: TABLE sync_push_audit_logs; Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON TABLE public.sync_push_audit_logs FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE public.sync_push_audit_logs TO service_role;

GRANT SELECT ON TABLE public.sync_push_audit_logs TO supabase_monitor;

--
-- Name: TABLE tracker_tv_login_sessions; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.tracker_tv_login_sessions TO anon;

GRANT ALL ON TABLE public.tracker_tv_login_sessions TO authenticated;

GRANT ALL ON TABLE public.tracker_tv_login_sessions TO service_role;

GRANT SELECT ON TABLE public.tracker_tv_login_sessions TO supabase_monitor;

--
-- Name: TABLE tv_login_sessions; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.tv_login_sessions TO anon;

GRANT ALL ON TABLE public.tv_login_sessions TO authenticated;

GRANT ALL ON TABLE public.tv_login_sessions TO service_role;

GRANT SELECT ON TABLE public.tv_login_sessions TO supabase_monitor;

--
-- Name: TABLE user_activity_events; Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON TABLE public.user_activity_events FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE public.user_activity_events TO service_role;

GRANT SELECT ON TABLE public.user_activity_events TO supabase_monitor;

--
-- Name: TABLE user_session_devices; Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON TABLE public.user_session_devices FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE public.user_session_devices TO postgres;

GRANT ALL ON TABLE public.user_session_devices TO service_role;

GRANT SELECT ON TABLE public.user_session_devices TO supabase_monitor;

--
-- Name: TABLE watch_progress_events; Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON TABLE public.watch_progress_events FROM PUBLIC, anon, authenticated;

GRANT ALL ON TABLE public.watch_progress_events TO service_role;

GRANT SELECT ON TABLE public.watch_progress_events TO supabase_monitor;

--
-- Name: SEQUENCE watch_progress_events_event_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.watch_progress_events_event_id_seq TO anon;

GRANT ALL ON SEQUENCE public.watch_progress_events_event_id_seq TO authenticated;

GRANT ALL ON SEQUENCE public.watch_progress_events_event_id_seq TO service_role;

--
-- Name: TABLE watched_item_events; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.watched_item_events TO anon;

GRANT ALL ON TABLE public.watched_item_events TO authenticated;

GRANT ALL ON TABLE public.watched_item_events TO service_role;

GRANT SELECT ON TABLE public.watched_item_events TO supabase_monitor;

--
-- Name: SEQUENCE watched_item_events_event_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.watched_item_events_event_id_seq TO anon;

GRANT ALL ON SEQUENCE public.watched_item_events_event_id_seq TO authenticated;

GRANT ALL ON SEQUENCE public.watched_item_events_event_id_seq TO service_role;

--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO postgres;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO anon;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO authenticated;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;

--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO postgres;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO authenticated;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO service_role;

--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO postgres;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO anon;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO authenticated;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO service_role;

--
-- PostgreSQL database dump complete
--




INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000000')
ON CONFLICT (version) DO NOTHING;

DROP TRIGGER IF EXISTS on_auth_user_created_addons ON auth.users;

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000001')
ON CONFLICT (version) DO NOTHING;

INSERT INTO nuvio_migrations.schema_migrations (version) VALUES ('00000000000002') ON CONFLICT (version) DO NOTHING;

SET LOCAL search_path = public, extensions;

CREATE SCHEMA IF NOT EXISTS nuvio_private;

REVOKE ALL ON SCHEMA nuvio_private FROM PUBLIC;

CREATE TABLE IF NOT EXISTS nuvio_private.instance_settings (
    key text PRIMARY KEY,
    value text NOT NULL,
    updated_at timestamp with time zone NOT NULL DEFAULT now()
);

REVOKE ALL ON TABLE nuvio_private.instance_settings FROM PUBLIC;

INSERT INTO nuvio_private.instance_settings (key, value)
VALUES ('default_catalog_url', 'https://v3-cinemeta.strem.io/manifest.json')
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.nuvio_default_catalog_url()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT COALESCE(
        (
            SELECT value
            FROM nuvio_private.instance_settings
            WHERE key = 'default_catalog_url'
        ),
        'https://v3-cinemeta.strem.io/manifest.json'
    );
$$;

REVOKE ALL ON FUNCTION public.nuvio_default_catalog_url() FROM PUBLIC;

CREATE OR REPLACE FUNCTION public.handle_new_profile_default_addons()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    catalog_url text := public.nuvio_default_catalog_url();
BEGIN
    IF current_setting('nuvio.skip_profile_defaults', true) = 'on' THEN
        RETURN new;
    END IF;

    IF new.uses_primary_addons = false THEN
        INSERT INTO public.addons (user_id, profile_id, url, name, enabled, sort_order)
        SELECT new.user_id, new.profile_index, catalog_url, 'Nuvio Catalog Addon', true, 0
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.addons
            WHERE user_id = new.user_id
              AND profile_id = new.profile_index
              AND md5(url) = md5(catalog_url)
        );

        INSERT INTO public.addons (user_id, profile_id, url, name, enabled, sort_order)
        SELECT new.user_id, new.profile_index, 'https://opensubtitles-v3.strem.io', 'OpenSubtitles v3', true, 1
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.addons
            WHERE user_id = new.user_id
              AND profile_id = new.profile_index
              AND md5(url) = md5('https://opensubtitles-v3.strem.io')
        );
    END IF;

    RETURN new;
END;
$$;

CREATE OR REPLACE FUNCTION public.handle_new_user_default_addons()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    catalog_url text := public.nuvio_default_catalog_url();
BEGIN
    INSERT INTO public.addons (user_id, profile_id, url, name, enabled, sort_order)
    SELECT new.id, 1, catalog_url, 'Nuvio Catalog Addon', true, 0
    WHERE NOT EXISTS (
        SELECT 1
        FROM public.addons
        WHERE user_id = new.id
          AND profile_id = 1
          AND md5(url) = md5(catalog_url)
    );

    INSERT INTO public.addons (user_id, profile_id, url, name, enabled, sort_order)
    SELECT new.id, 1, 'https://opensubtitles-v3.strem.io', 'OpenSubtitles v3', true, 1
    WHERE NOT EXISTS (
        SELECT 1
        FROM public.addons
        WHERE user_id = new.id
          AND profile_id = 1
          AND md5(url) = md5('https://opensubtitles-v3.strem.io')
    );

    RETURN new;
END;
$$;

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000003')
ON CONFLICT (version) DO NOTHING;

-- SECURITY DEFINER functions must resolve trusted schemas before any session
-- schema. Supabase's bootstrap grants are also explicit, so revoke API access
-- first and then grant only the RPC surface used by clients.
DO $$
DECLARE
    routine record;
BEGIN
    FOR routine IN
        SELECT
            format(
                '%I.%I(%s)',
                n.nspname,
                p.proname,
                pg_get_function_identity_arguments(p.oid)
            ) AS signature
        FROM pg_proc AS p
        JOIN pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.prosecdef
    LOOP
        EXECUTE 'ALTER FUNCTION ' || routine.signature ||
            ' SET search_path = pg_catalog, public, auth, extensions, pg_temp';
    END LOOP;
END;
$$;

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC, anon, authenticated;

DO $$
DECLARE
    routine record;
BEGIN
    FOR routine IN
        SELECT
            format(
                '%I.%I(%s)',
                n.nspname,
                p.proname,
                pg_get_function_identity_arguments(p.oid)
            ) AS signature
        FROM pg_proc AS p
        JOIN pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = ANY (ARRAY[
              'approve_tv_login_session',
              'can_access_user_data',
              'clear_profile_pin',
              'clear_profile_pin_with_account_password',
              'clear_tracker_tokens',
              'get_avatar_catalog',
              'get_profile_tracker_settings',
              'get_sync_overview',
              'get_sync_owner',
              'get_tracker_tokens',
              'health_ping',
              'list_my_sessions',
              'poll_tracker_tv_login_session',
              'poll_tv_login_session',
              'record_activity_event',
              'register_current_device',
              'register_current_session',
              'revoke_my_session',
              'set_profile_pin',
              'start_tracker_tv_login_session',
              'start_tv_login_session',
              'sync_delete_library_items',
              'sync_delete_profile_data',
              'sync_delete_provider_credentials',
              'sync_delete_watch_progress',
              'sync_delete_watched_items',
              'sync_export_account_backup',
              'sync_get_library_delta_cursor',
              'sync_get_watch_progress_delta_cursor',
              'sync_get_watched_items_delta_cursor',
              'sync_pull_collections',
              'sync_pull_home_catalog_settings',
              'sync_pull_library',
              'sync_pull_library_delta',
              'sync_pull_profile_locks',
              'sync_pull_profile_settings_blob',
              'sync_pull_profiles',
              'sync_pull_provider_credentials',
              'sync_pull_watch_progress',
              'sync_pull_watch_progress_delta',
              'sync_pull_watched_items',
              'sync_pull_watched_items_delta',
              'sync_push_addons',
              'sync_push_collections',
              'sync_push_home_catalog_settings',
              'sync_push_library',
              'sync_push_library_items',
              'sync_push_plugins',
              'sync_push_profile_settings_blob',
              'sync_push_profiles',
              'sync_push_provider_credentials',
              'sync_push_watch_progress',
              'sync_push_watched_items',
              'sync_restore_account_backup',
              'upsert_profile_tracker_settings',
              'upsert_tracker_tokens',
              'verify_profile_pin'
          ])
    LOOP
        EXECUTE 'GRANT EXECUTE ON FUNCTION ' || routine.signature || ' TO authenticated';
    END LOOP;
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_avatar_catalog() TO anon;

GRANT EXECUTE ON FUNCTION public.health_ping() TO anon;

GRANT EXECUTE ON FUNCTION public.poll_tv_login_session(text, text) TO anon;

GRANT EXECUTE ON FUNCTION public.start_tv_login_session(text, text, text) TO anon;

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000004')
ON CONFLICT (version) DO NOTHING;

INSERT INTO nuvio_migrations.schema_migrations (version) VALUES ('00000000000005') ON CONFLICT (version) DO NOTHING;

DO $$
BEGIN
    -- auth.sessions is created by the Auth service after PostgreSQL's
    -- entrypoint migrations finish, so this cross-service constraint cannot
    -- be part of the baseline dump.
    IF to_regclass('public.user_session_devices') IS NOT NULL THEN
        IF to_regclass('auth.sessions') IS NULL THEN
            RAISE EXCEPTION 'Supabase Auth sessions table is not ready';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_constraint
            WHERE conrelid = 'public.user_session_devices'::regclass
              AND conname = 'user_session_devices_session_id_fkey'
        ) THEN
            ALTER TABLE public.user_session_devices
                ADD CONSTRAINT user_session_devices_session_id_fkey
                FOREIGN KEY (session_id)
                REFERENCES auth.sessions(id)
                ON DELETE CASCADE;
        END IF;
    END IF;

    IF to_regclass('public.watch_progress_events') IS NOT NULL THEN
        -- The production schema predates this ownership constraint. Remove
        -- any already-orphaned deltas before enforcing account deletion.
        DELETE FROM public.watch_progress_events AS event
        WHERE NOT EXISTS (
            SELECT 1
            FROM auth.users
            WHERE id = event.user_id
        );

        IF NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_constraint
            WHERE conrelid = 'public.watch_progress_events'::regclass
              AND conname = 'watch_progress_events_user_id_fkey'
        ) THEN
            ALTER TABLE public.watch_progress_events
                ADD CONSTRAINT watch_progress_events_user_id_fkey
                FOREIGN KEY (user_id)
                REFERENCES auth.users(id)
                ON DELETE CASCADE;
        END IF;
    END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.record_library_item_delta_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        -- A cascading account deletion must not create a child row that
        -- references the auth.users row currently being removed.
        IF NOT EXISTS (
            SELECT 1
            FROM auth.users
            WHERE id = OLD.user_id
        ) THEN
            RETURN OLD;
        END IF;

        INSERT INTO public.library_item_events (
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
        ) VALUES (
            OLD.user_id,
            OLD.profile_id,
            'delete',
            OLD.content_id,
            OLD.content_type,
            COALESCE(OLD.name, ''),
            OLD.poster,
            COALESCE(OLD.poster_shape, 'POSTER'),
            OLD.background,
            OLD.description,
            OLD.release_info,
            OLD.imdb_rating,
            COALESCE(OLD.genres, '{}'::text[]),
            OLD.addon_base_url,
            COALESCE(OLD.added_at, 0)
        );
        RETURN OLD;
    END IF;

    INSERT INTO public.library_item_events (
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
    ) VALUES (
        NEW.user_id,
        NEW.profile_id,
        'upsert',
        NEW.content_id,
        NEW.content_type,
        COALESCE(NEW.name, ''),
        NEW.poster,
        COALESCE(NEW.poster_shape, 'POSTER'),
        NEW.background,
        NEW.description,
        NEW.release_info,
        NEW.imdb_rating,
        COALESCE(NEW.genres, '{}'::text[]),
        NEW.addon_base_url,
        COALESCE(NEW.added_at, 0)
    );
    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.record_watch_progress_delta_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        -- Avoid retaining a progress tombstone when the whole account is
        -- being removed through the auth.users cascade.
        IF NOT EXISTS (
            SELECT 1
            FROM auth.users
            WHERE id = OLD.user_id
        ) THEN
            RETURN OLD;
        END IF;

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
        ) VALUES (
            OLD.user_id,
            OLD.profile_id,
            'delete',
            OLD.progress_key,
            OLD.content_id,
            OLD.content_type,
            OLD.video_id,
            OLD.season,
            OLD.episode,
            OLD.position,
            OLD.duration,
            OLD.last_watched
        );
        RETURN OLD;
    END IF;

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
    ) VALUES (
        NEW.user_id,
        NEW.profile_id,
        'upsert',
        NEW.progress_key,
        NEW.content_id,
        NEW.content_type,
        NEW.video_id,
        NEW.season,
        NEW.episode,
        NEW.position,
        NEW.duration,
        NEW.last_watched
    );
    RETURN NEW;
END;
$$;

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000006')
ON CONFLICT (version) DO NOTHING;

-- A replace-mode account restore must reproduce the backup exactly. Profile
-- inserts normally seed instance defaults, which can collide with backed-up
-- addon URLs and can also make an intentionally empty backup non-empty.
CREATE OR REPLACE FUNCTION public.handle_new_profile_default_addons()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions, pg_temp
AS $$
DECLARE
    catalog_url text := public.nuvio_default_catalog_url();
BEGIN
    IF current_setting('nuvio.skip_profile_defaults', true) = 'on' THEN
        RETURN new;
    END IF;

    IF new.uses_primary_addons = false THEN
        INSERT INTO public.addons (user_id, profile_id, url, name, enabled, sort_order)
        SELECT new.user_id, new.profile_index, catalog_url, 'Nuvio Catalog Addon', true, 0
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.addons
            WHERE user_id = new.user_id
              AND profile_id = new.profile_index
              AND md5(url) = md5(catalog_url)
        );

        INSERT INTO public.addons (user_id, profile_id, url, name, enabled, sort_order)
        SELECT new.user_id, new.profile_index, 'https://opensubtitles-v3.strem.io', 'OpenSubtitles v3', true, 1
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.addons
            WHERE user_id = new.user_id
              AND profile_id = new.profile_index
              AND md5(url) = md5('https://opensubtitles-v3.strem.io')
        );
    END IF;

    RETURN new;
END;
$$;

-- Function-level settings are scoped to each invocation and restored on exit,
-- so concurrent profile creation retains the normal default-seeding behavior.
ALTER FUNCTION public.sync_restore_account_backup(jsonb, text)
    SET nuvio.skip_profile_defaults = 'on';

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000007')
ON CONFLICT (version) DO NOTHING;

-- These client RPCs were added to the refreshed baseline after the explicit
-- authenticated-function allowlist. Migration 00000000000004 consequently
-- revoked their baseline grants without restoring them.
REVOKE ALL ON FUNCTION public.list_my_sessions() FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.register_current_device(text, text, text, text, text) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.register_current_session(text, text, text, text) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.revoke_my_session(uuid) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.sync_delete_library_items(jsonb, integer, text) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.sync_get_library_delta_cursor(integer) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.sync_pull_library_delta(integer, bigint, integer) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.sync_push_library_items(jsonb, integer, text) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.sync_seed_provider_credentials(integer, jsonb, text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.list_my_sessions() TO authenticated;

GRANT EXECUTE ON FUNCTION public.register_current_device(text, text, text, text, text) TO authenticated;

GRANT EXECUTE ON FUNCTION public.register_current_session(text, text, text, text) TO authenticated;

GRANT EXECUTE ON FUNCTION public.revoke_my_session(uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION public.sync_delete_library_items(jsonb, integer, text) TO authenticated;

GRANT EXECUTE ON FUNCTION public.sync_get_library_delta_cursor(integer) TO authenticated;

GRANT EXECUTE ON FUNCTION public.sync_pull_library_delta(integer, bigint, integer) TO authenticated;

GRANT EXECUTE ON FUNCTION public.sync_push_library_items(jsonb, integer, text) TO authenticated;

GRANT EXECUTE ON FUNCTION public.sync_seed_provider_credentials(integer, jsonb, text) TO authenticated;

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000008')
ON CONFLICT (version) DO NOTHING;

-- Dashboard edits include the timestamp of the settings snapshot they loaded.
-- Reject the write when another client has saved newer settings in the
-- meantime, rather than silently replacing those changes.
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
                USING ERRCODE = '40001';
        END IF;
    ELSIF p_expected_updated_at IS NOT NULL THEN
        RAISE EXCEPTION 'Settings changed on another device. Reload and try again.'
            USING ERRCODE = '40001';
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

REVOKE ALL ON FUNCTION public.sync_push_profile_settings_blob_guarded(
    integer,
    jsonb,
    text,
    timestamptz
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.sync_push_profile_settings_blob_guarded(
    integer,
    jsonb,
    text,
    timestamptz
) TO authenticated, service_role;

COMMENT ON FUNCTION public.sync_push_profile_settings_blob_guarded(
    integer,
    jsonb,
    text,
    timestamptz
) IS
    'Writes a settings snapshot only when it still matches the version read by the dashboard, preventing a stale save from replacing newer client settings.';

-- Existing PostgREST containers should expose the new RPC immediately after
-- an upgrade, without requiring operators to restart the stack.
NOTIFY pgrst, 'reload schema';

INSERT INTO nuvio_migrations.schema_migrations (version)
VALUES ('00000000000009')
ON CONFLICT (version) DO NOTHING;

-- The account dashboard sends a sparse profile patch instead of replacing the
-- complete profile list. Keep the hosted RPC signature so the same dashboard
-- image works here, while limiting visual choices to self-hosted capabilities.
DROP FUNCTION IF EXISTS public.sync_patch_profile(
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
);
INSERT INTO nuvio_migrations.ntv_parts VALUES (3);
COMMIT;
SELECT 'Partie 3 sur 4 : installée' AS nTV;
