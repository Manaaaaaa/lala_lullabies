-- Khmer Living Archive: Database schema
-- WARNING: This schema is for context only and is not meant to be run.
-- Table order and constraints may not be valid for execution.
-- Exported from information_schema.columns, pg_constraint and pg_indexes
-- of the live Supabase project.

CREATE TABLE public.admins (
  user_id uuid NOT NULL,
  CONSTRAINT admins_pkey PRIMARY KEY (user_id),
  CONSTRAINT admins_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE
);

CREATE TABLE public.entries (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  created_at timestamp with time zone NOT NULL DEFAULT now(),
  owner uuid NOT NULL,
  title jsonb NOT NULL,
  description jsonb NOT NULL,
  contributor jsonb NOT NULL,
  place jsonb NOT NULL,
  image_url text NOT NULL,
  audio_url text NOT NULL,
  category text NOT NULL,
  language text NOT NULL,
  status text DEFAULT 'pending'::text,
  admin_edited_by uuid,
  admin_edited_at timestamp with time zone,
  review_comment text,
  CONSTRAINT entries_pkey PRIMARY KEY (id),
  CONSTRAINT entries_owner_fkey FOREIGN KEY (owner) REFERENCES auth.users(id),
  CONSTRAINT entries_admin_edited_by_fkey FOREIGN KEY (admin_edited_by) REFERENCES auth.users(id) ON DELETE SET NULL,
  CONSTRAINT entries_title_valid CHECK (is_localized_text(title)),
  CONSTRAINT entries_description_valid CHECK (is_localized_text(description)),
  CONSTRAINT entries_contributor_valid CHECK (is_localized_text(contributor)),
  CONSTRAINT entries_place_valid CHECK (is_localized_text(place)),
  CONSTRAINT entries_status_check CHECK (status IS NULL OR (status = ANY (ARRAY['draft'::text, 'pending'::text, 'published'::text, 'returned'::text])))
);

CREATE TABLE public.pending_entry_edits (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  entry_id uuid NOT NULL,
  owner uuid NOT NULL,
  title jsonb NOT NULL,
  description jsonb NOT NULL,
  contributor jsonb NOT NULL,
  place jsonb NOT NULL,
  submitted_at timestamp with time zone NOT NULL DEFAULT now(),
  image_url text,
  audio_url text,
  CONSTRAINT pending_entry_edits_pkey PRIMARY KEY (id),
  CONSTRAINT pending_entry_edits_entry_id_fkey FOREIGN KEY (entry_id) REFERENCES public.entries(id) ON DELETE CASCADE,
  CONSTRAINT pending_entry_edits_one_per_entry UNIQUE (entry_id),
  CONSTRAINT pending_entry_edits_title_valid CHECK (is_localized_text(title)),
  CONSTRAINT pending_entry_edits_description_valid CHECK (is_localized_text(description)),
  CONSTRAINT pending_entry_edits_contributor_valid CHECK (is_localized_text(contributor)),
  CONSTRAINT pending_entry_edits_place_valid CHECK (is_localized_text(place))
);

-- Indexes (primary key and unique indexes above are created by their constraints)

CREATE INDEX idx_pending_entry_edits_owner
  ON public.pending_entry_edits USING btree (owner, submitted_at DESC);
