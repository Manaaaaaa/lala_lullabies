-- Khmer Living Archive: Row Level Security policies
-- Exported from the pg_policies view of the live Supabase project.
-- Apply only after the tables and the public.is_admin() function exist.

ALTER TABLE public.admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pending_entry_edits ENABLE ROW LEVEL SECURITY;

-- admins

CREATE POLICY "users can read their own admin row"
ON public.admins
AS PERMISSIVE
FOR SELECT
TO authenticated
USING (user_id = auth.uid());

-- entries

CREATE POLICY "Admins delete any entry"
ON public.entries
AS PERMISSIVE
FOR DELETE
TO authenticated
USING (is_admin());

CREATE POLICY "Admins read all entries"
ON public.entries
AS PERMISSIVE
FOR SELECT
TO authenticated
USING (is_admin());

CREATE POLICY "Owners delete own entries"
ON public.entries
AS PERMISSIVE
FOR DELETE
TO authenticated
USING (auth.uid() = owner);

CREATE POLICY "Owners edit drafts and returned entries"
ON public.entries
AS PERMISSIVE
FOR UPDATE
TO authenticated
USING (
    (auth.uid() = owner)
    AND (status = ANY (ARRAY['draft'::text, 'returned'::text]))
)
WITH CHECK (
    (auth.uid() = owner)
    AND (status = ANY (ARRAY['draft'::text, 'returned'::text]))
);

CREATE POLICY "Owners insert own submissions"
ON public.entries
AS PERMISSIVE
FOR INSERT
TO authenticated
WITH CHECK (
    (auth.uid() = owner)
    AND (status = ANY (ARRAY['pending'::text, 'draft'::text]))
);

CREATE POLICY "Owners read own entries"
ON public.entries
AS PERMISSIVE
FOR SELECT
TO authenticated
USING (auth.uid() = owner);

CREATE POLICY "Public read published entries"
ON public.entries
AS PERMISSIVE
FOR SELECT
TO public
USING ((status IS NULL) OR (status = 'published'::text));

-- pending_entry_edits

CREATE POLICY "Owners and admins read pending entry edits"
ON public.pending_entry_edits
AS PERMISSIVE
FOR SELECT
TO authenticated
USING (
    (owner = (SELECT auth.uid() AS uid))
    OR (SELECT is_admin() AS is_admin)
);
