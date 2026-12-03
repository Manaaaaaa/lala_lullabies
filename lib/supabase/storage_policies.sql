-- Khmer Living Archive: Storage policies
-- Exported from the pg_policies view of the live Supabase project.
-- Buckets: 'image' and 'audio'. Files are stored under a folder named
-- after the uploader's user id: <user_id>/<timestamp>.<ext>

CREATE POLICY "Allow authenticated uploads to storage"
ON storage.objects
AS PERMISSIVE
FOR INSERT
TO authenticated
WITH CHECK (
    (bucket_id = ANY (ARRAY['image'::text, 'audio'::text]))
    AND ((storage.foldername(name))[1] = (auth.uid())::text)
);

CREATE POLICY "Allow owners to delete storage objects"
ON storage.objects
AS PERMISSIVE
FOR DELETE
TO authenticated
USING (
    (bucket_id = ANY (ARRAY['image'::text, 'audio'::text]))
    AND ((storage.foldername(name))[1] = (auth.uid())::text)
);

CREATE POLICY "Allow public read access to storage"
ON storage.objects
AS PERMISSIVE
FOR SELECT
TO public
USING (bucket_id = ANY (ARRAY['image'::text, 'audio'::text]));

CREATE POLICY "admins delete any storage object"
ON storage.objects
AS PERMISSIVE
FOR DELETE
TO authenticated
USING (
    (bucket_id = ANY (ARRAY['image'::text, 'audio'::text]))
    AND is_admin()
);
