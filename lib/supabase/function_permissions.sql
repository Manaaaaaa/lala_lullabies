-- Khmer Living Archive: Function execution permissions
-- Exported from the live Supabase project (EXECUTE grants on public functions).
-- None of these grants are grantable. All functions are owned by postgres.

-- Remove default PUBLIC (and anon) execution access.
REVOKE EXECUTE ON FUNCTION public.admin_approve_edit(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_reject_edit(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_review_entry(uuid, text, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_update_entry(uuid, jsonb, jsonb, jsonb, text, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.guard_entry_status() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.is_admin() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.is_localized_text(jsonb) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.resubmit_entry(uuid, jsonb, jsonb, jsonb, jsonb, text, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.set_pending_on_insert() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.submit_edit_published_entry(uuid, jsonb, jsonb, jsonb, jsonb, text, text) FROM PUBLIC, anon;

-- Admin RPCs (each checks is_admin() internally)
GRANT EXECUTE ON FUNCTION public.admin_approve_edit(uuid) TO authenticated, postgres, service_role;
GRANT EXECUTE ON FUNCTION public.admin_reject_edit(uuid) TO authenticated, postgres, service_role;
GRANT EXECUTE ON FUNCTION public.admin_review_entry(uuid, text, text) TO authenticated, postgres, service_role;
GRANT EXECUTE ON FUNCTION public.admin_update_entry(uuid, jsonb, jsonb, jsonb, text, text) TO authenticated, postgres, service_role;

-- Trigger functions (internal only)
GRANT EXECUTE ON FUNCTION public.guard_entry_status() TO postgres, service_role;
GRANT EXECUTE ON FUNCTION public.set_pending_on_insert() TO postgres, service_role;

-- Utility functions
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated, postgres, service_role;
GRANT EXECUTE ON FUNCTION public.is_localized_text(jsonb) TO authenticated, postgres, service_role;

-- Contributor RPCs
GRANT EXECUTE ON FUNCTION public.resubmit_entry(uuid, jsonb, jsonb, jsonb, jsonb, text, text) TO authenticated, postgres, service_role;
GRANT EXECUTE ON FUNCTION public.submit_edit_published_entry(uuid, jsonb, jsonb, jsonb, jsonb, text, text) TO authenticated, postgres, service_role;
