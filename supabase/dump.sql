-- Archive dump made 2026-12-03 12:37 UTC
-- Your schemas, tables, functions, policies, triggers, grants and rows, plus storage bucket settings and policies.
-- No user accounts, no keys, no photo files. Email columns are replaced with placeholders.
begin;
set local check_function_bodies = off;
set local search_path = public, extensions;

create extension if not exists pgcrypto with schema extensions;
create extension if not exists "uuid-ossp" with schema extensions;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.admins
        WHERE user_id = auth.uid()
    );
$function$
;

CREATE OR REPLACE FUNCTION public.guard_entry_status()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status THEN

    -- Admin review: pending -> published or returned.
    IF public.is_admin()
       AND OLD.status = 'pending'
       AND NEW.status IN ('published', 'returned') THEN
      RETURN NEW;
    END IF;

    -- Original owner resubmits: returned -> pending.
    IF OLD.status = 'returned'
       AND NEW.status = 'pending'
       AND NEW.owner = OLD.owner
       AND OLD.owner = auth.uid() THEN
      RETURN NEW;
    END IF;

    RAISE EXCEPTION 'Only an admin can change entry status';
  END IF;

  RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.set_pending_on_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status IS NULL THEN
    NEW.status := 'pending';
  END IF;
  RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.is_localized_text(v jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
    SELECT COALESCE(
        v IS NOT NULL
        AND jsonb_typeof(v) = 'object'
        AND jsonb_typeof(v -> 'en') = 'string'
        AND jsonb_typeof(v -> 'km') = 'string'
        AND btrim(v ->> 'en') <> ''
        AND btrim(v ->> 'km') <> '',
        FALSE
    );
$function$
;

CREATE OR REPLACE FUNCTION public.admin_approve_edit(p_entry_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_status text;
    v_edit public.pending_entry_edits%rowtype;
begin
    if auth.uid() is null or not coalesce(public.is_admin(), false) then
        return jsonb_build_object('ok', false, 'error', 'Not authorized');
    end if;

    select e.status
      into v_status
      from public.entries e
     where e.id = p_entry_id
     for update;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'Entry not found');
    end if;

    if v_status is not null and v_status <> 'published' then
        return jsonb_build_object('ok', false, 'error', 'Entry is no longer eligible');
    end if;

    select pe.*
      into v_edit
      from public.pending_entry_edits pe
     where pe.entry_id = p_entry_id
     for update;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'No pending edit found');
    end if;

    update public.entries
       set title = v_edit.title,
           description = v_edit.description,
           contributor = v_edit.contributor,
           place = v_edit.place,
           image_url = coalesce(v_edit.image_url, image_url),
           audio_url = coalesce(v_edit.audio_url, audio_url),
           admin_edited_by = auth.uid(),
           admin_edited_at = now()
     where id = p_entry_id;

    delete from public.pending_entry_edits
     where id = v_edit.id;

    return jsonb_build_object('ok', true);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.admin_reject_edit(p_entry_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_status text;
    v_edit_id uuid;
begin

    -- Verify administrator.
    if auth.uid() is null
       or not coalesce(public.is_admin(), false) then

        return jsonb_build_object(
            'ok', false,
            'error', 'Not authorized'
        );
    end if;

    -- Lock original entry.
    select e.status
      into v_status
      from public.entries e
     where e.id = p_entry_id
     for update;

    if not found then
        return jsonb_build_object(
            'ok', false,
            'error', 'Entry not found'
        );
    end if;

    -- Ensure entry is still eligible.
    if v_status is not null and v_status <> 'published' then
        return jsonb_build_object(
            'ok', false,
            'error', 'Entry is no longer eligible for edit rejection'
        );
    end if;

    -- Find the pending proposal.
    select pe.id
      into v_edit_id
      from public.pending_entry_edits pe
     where pe.entry_id = p_entry_id
     for update;

    if not found then
        return jsonb_build_object(
            'ok', false,
            'error', 'No pending edit found'
        );
    end if;

    -- Discard proposed changes.
    -- Original published content is never modified.
    delete from public.pending_entry_edits
     where id = v_edit_id;

    return jsonb_build_object(
        'ok', true,
        'message', 'Edit rejected successfully'
    );

end;
$function$
;

CREATE OR REPLACE FUNCTION public.submit_edit_published_entry(p_entry_id uuid, p_title jsonb, p_description jsonb, p_contributor jsonb, p_place jsonb, p_image_url text, p_audio_url text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_owner uuid;
    v_status text;
begin
    if auth.uid() is null then
        return jsonb_build_object('ok', false, 'error', 'Authentication required');
    end if;

    if not public.is_localized_text(p_title)
       or not public.is_localized_text(p_description)
       or not public.is_localized_text(p_contributor)
       or not public.is_localized_text(p_place) then
        return jsonb_build_object('ok', false, 'error', 'Invalid localized content');
    end if;

    select e.owner, e.status
      into v_owner, v_status
      from public.entries e
     where e.id = p_entry_id
     for update;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'Entry not found');
    end if;

    if v_owner is distinct from auth.uid() then
        return jsonb_build_object('ok', false, 'error', 'Not authorized');
    end if;

    if v_status is not null and v_status <> 'published' then
        return jsonb_build_object('ok', false, 'error', 'Only published entries can be edited');
    end if;

    if exists (
        select 1 from public.pending_entry_edits
        where entry_id = p_entry_id
    ) then
        return jsonb_build_object('ok', false, 'error', 'A pending edit already exists');
    end if;

    insert into public.pending_entry_edits (
        entry_id, owner, title, description, contributor, place,
        image_url, audio_url
    )
    values (
        p_entry_id, v_owner, p_title, p_description, p_contributor, p_place,
        p_image_url, p_audio_url
    );

    return jsonb_build_object('ok', true);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.resubmit_entry(p_entry_id uuid, p_title jsonb, p_description jsonb, p_contributor jsonb, p_place jsonb, p_image_url text, p_audio_url text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_owner uuid;
    v_status text;
    v_updated integer;
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Not authenticated'
        );
    END IF;

    -- Validate localized content
    IF NOT public.is_localized_text(p_title)
       OR NOT public.is_localized_text(p_description)
       OR NOT public.is_localized_text(p_contributor)
       OR NOT public.is_localized_text(p_place) THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Invalid localized content'
        );
    END IF;

    -- Lock entry and retrieve ownership/status
    SELECT e.owner, e.status
    INTO v_owner, v_status
    FROM public.entries e
    WHERE e.id = p_entry_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Entry not found'
        );
    END IF;

    IF v_owner IS DISTINCT FROM auth.uid() THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Not authorized'
        );
    END IF;

    IF v_status IS DISTINCT FROM 'returned' THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Only returned entries can be resubmitted'
        );
    END IF;

    -- Update entry and clear previous admin feedback
    UPDATE public.entries
    SET title = p_title,
        description = p_description,
        contributor = p_contributor,
        place = p_place,
        image_url = COALESCE(p_image_url, image_url),
        audio_url = COALESCE(p_audio_url, audio_url),
        status = 'pending',
        review_comment = NULL
    WHERE id = p_entry_id
      AND owner = auth.uid()
      AND status = 'returned';

    GET DIAGNOSTICS v_updated = ROW_COUNT;

    IF v_updated <> 1 THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Update failed'
        );
    END IF;

    RETURN jsonb_build_object('ok', true);
END;
$function$
;

CREATE OR REPLACE FUNCTION public.admin_update_entry(p_entry_id uuid, p_title jsonb, p_description jsonb, p_place jsonb, p_image_url text, p_audio_url text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
    v_status text;
    v_updated integer;
    v_now timestamptz;
begin
    if auth.uid() is null or not public.is_admin() then
        return jsonb_build_object('ok', false, 'error', 'Not authorized');
    end if;

    if not public.is_localized_text(p_title)
       or not public.is_localized_text(p_description)
       or not public.is_localized_text(p_place) then
        return jsonb_build_object('ok', false, 'error', 'Invalid localized content');
    end if;

    select e.status
      into v_status
      from public.entries e
     where e.id = p_entry_id
     for update;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'Entry not found');
    end if;

    if v_status is distinct from 'pending' then
        return jsonb_build_object('ok', false, 'error', 'Only pending entries can be edited');
    end if;

    v_now := now();

    update public.entries
       set title = p_title,
           description = p_description,
           place = p_place,
           image_url = coalesce(p_image_url, image_url),
           audio_url = coalesce(p_audio_url, audio_url),
           admin_edited_by = auth.uid(),
           admin_edited_at = v_now
     where id = p_entry_id
       and status = 'pending';

    get diagnostics v_updated = row_count;

    if v_updated <> 1 then
        return jsonb_build_object('ok', false, 'error', 'Update failed');
    end if;

    return jsonb_build_object(
        'ok', true,
        'admin_edited_by', auth.uid(),
        'admin_edited_at', v_now
    );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.admin_review_entry(p_entry_id uuid, p_new_status text, p_comment text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_admin_id UUID;
    v_found_id UUID;
    v_entry JSONB;
BEGIN
    -- Verify authentication
    v_admin_id := auth.uid();

    IF v_admin_id IS NULL THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Not authenticated.'
        );
    END IF;

    -- Verify administrator privileges
    IF NOT EXISTS (
        SELECT 1
        FROM public.admins
        WHERE user_id = v_admin_id
    ) THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Not authorized. Only administrators may review entries.'
        );
    END IF;

    -- Validate target status
    IF p_new_status IS NULL
       OR p_new_status NOT IN ('published', 'returned') THEN
        RETURN jsonb_build_object(
            'ok', false,
            'error', 'Invalid target status. Allowed values: published, returned.'
        );
    END IF;

    -- Update only pending entries and save/clear feedback
    UPDATE public.entries
    SET status = p_new_status,
        review_comment = CASE
            WHEN p_new_status = 'returned'
                THEN NULLIF(BTRIM(p_comment), '')
            ELSE NULL
        END
    WHERE id = p_entry_id
      AND status = 'pending'
    RETURNING id INTO v_found_id;

    -- Handle missing entries or incorrect status
    IF v_found_id IS NULL THEN
        IF EXISTS (
            SELECT 1
            FROM public.entries
            WHERE id = p_entry_id
        ) THEN
            RETURN jsonb_build_object(
                'ok', false,
                'error', 'Entry exists but its status is not "pending". Only pending entries can be reviewed.'
            );
        ELSE
            RETURN jsonb_build_object(
                'ok', false,
                'error', 'Entry not found.'
            );
        END IF;
    END IF;

    -- Return updated entry
    SELECT row_to_json(e)::jsonb
    INTO v_entry
    FROM public.entries e
    WHERE id = p_entry_id;

    RETURN jsonb_build_object(
        'ok', true,
        'entry', v_entry
    );
END;
$function$
;

create table public.entries (
  id uuid default gen_random_uuid() not null,
  created_at timestamp with time zone default now() not null,
  owner uuid not null,
  title jsonb not null,
  description jsonb not null,
  contributor jsonb not null,
  place jsonb not null,
  image_url text not null,
  audio_url text not null,
  category text not null,
  language text not null,
  status text default 'pending'::text,
  admin_edited_by uuid,
  admin_edited_at timestamp with time zone,
  review_comment text,
  constraint entries_pkey PRIMARY KEY (id)
);

create table public.admins (
  user_id uuid not null,
  constraint admins_pkey PRIMARY KEY (user_id)
);

create table public.pending_entry_edits (
  id uuid default gen_random_uuid() not null,
  entry_id uuid not null,
  owner uuid not null,
  title jsonb not null,
  description jsonb not null,
  contributor jsonb not null,
  place jsonb not null,
  submitted_at timestamp with time zone default now() not null,
  image_url text,
  audio_url text,
  constraint pending_entry_edits_pkey PRIMARY KEY (id),
  constraint pending_entry_edits_one_per_entry UNIQUE (entry_id)
);

CREATE INDEX idx_pending_entry_edits_owner ON public.pending_entry_edits USING btree (owner, submitted_at DESC);

insert into public.entries (id, created_at, owner, title, description, contributor, place, image_url, audio_url, category, language, status, admin_edited_by, admin_edited_at, review_comment) overriding system value select id, created_at, owner, title, description, contributor, place, image_url, audio_url, category, language, status, admin_edited_by, admin_edited_at, review_comment from json_populate_recordset(null::public.entries, '[{"id":"aace95ee-4360-4934-8d72-c4c3e770011a","created_at":"2026-10-02T02:28:56.397477+00:00","owner":"176d0c51-3186-48a8-81c1-22402e1cc1ea","title":{"en": "Lullaby (Bompe Kon)", "km": "បំពេរកូន"},"description":{"en": "Traditional lullaby sung by mothers, sisters, and grandmothers in Cambodia to soothe their children to sleep.", "km": "បទចម្រៀងបំពេរកូនបែបបុរាណ ដែលម្ដាយ បងស្រី និងលោកយាយក្នុងប្រទេសកម្ពុជាច្រៀងដើម្បីឲ្យកូនៗគេងលក់ស្រួល។"},"contributor":{"en": "Thorng Amara", "km": "ថោង អមរា"},"place":{"en": "Takeo", "km": "តាកែវ"},"image_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/image/lullaby-01.jpg","audio_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/audio/lullaby-01.mp3","category":"Lullaby","language":"Khmer","status":null,"admin_edited_by":null,"admin_edited_at":null,"review_comment":null}, 
 {"id":"822d3bbc-7a14-4e97-b32d-11e276b61a4d","created_at":"2026-10-02T02:28:56.397477+00:00","owner":"176d0c51-3186-48a8-81c1-22402e1cc1ea","title":{"en": "Rooster Crowing (Morn Rongeav)", "km": "មាន់រងាវ"},"description":{"en": "A song sang to help the children fall asleep, with a voice that soothes the heart.", "km": "នេះជាចម្រៀងដែលច្រៀងឲ្យក្មេងៗគេងលក់ព្រោះវាមានសំលេងរន្តំចិត្ត។"},"contributor":{"en": "Mang Malis", "km": "ម៉ាង​ ម៉ាលីស"},"place":{"en": "Takeo", "km": "តាកែវ"},"image_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/image/lullaby-02.jpg","audio_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/audio/lullaby-02.mp3","category":"Lullaby","language":"Khmer","status":null,"admin_edited_by":null,"admin_edited_at":null,"review_comment":null}, 
 {"id":"3dfc4eb0-cc97-47c7-a1de-0801dfd614a3","created_at":"2026-10-02T02:28:56.397477+00:00","owner":"176d0c51-3186-48a8-81c1-22402e1cc1ea","title":{"en": "Gloomy Sky (Pel Mek Srotom)", "km": "ពេលមេឃស្រទុំ"},"description":{"en": "A song of deep, melancholy emotion, filled with tenderness and affection.", "km": "ជាបទដែលមានអត្ថន័យក្រៀមក្រោះ បង្កប់ដោយមនោសញ្ចេតនាជ្រាលជ្រៅ ដែលពោរពេញដោយការស្រណោះស្រទន់"},"contributor":{"en": "Mang Malis", "km": "ម៉ាង​ ម៉ាលីស"},"place":{"en": "Takeo", "km": "តាកែវ"},"image_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/image/lullaby-03.jpg","audio_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/audio/lullaby-03.mp3","category":"Lullaby","language":"Khmer","status":null,"admin_edited_by":null,"admin_edited_at":null,"review_comment":null}, 
 {"id":"035c4c9b-9c43-4657-ad26-80143095464c","created_at":"2026-10-02T02:28:56.397477+00:00","owner":"176d0c51-3186-48a8-81c1-22402e1cc1ea","title":{"en": "Tak Ting Nung Nung", "km": "តាក់ទីងណឹងៗ"},"description":{"en": "A song that many older sisters sang to soothe their younger siblings to sleep when their younger siblings were crying.", "km": "ជាចម្រៀងដែលនិយាយពីបងស្រីបានច្រៀងដើម្បីបំពេរឲ្យប្អូនៗរបស់គេគេងលក់ពេលប្អូនយំ។"},"contributor":{"en": "Seang Kunthea", "km": "សាង​ គន្ធា"},"place":{"en": "Takeo", "km": "តាកែវ"},"image_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/image/lullaby-04.jpg","audio_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/audio/lullaby-04.mp3","category":"Lullaby","language":"Khmer","status":null,"admin_edited_by":null,"admin_edited_at":null,"review_comment":null}, 
 {"id":"b7a3dd84-e8c5-42ff-bdb7-0203281654d6","created_at":"2026-10-02T02:28:56.397477+00:00","owner":"176d0c51-3186-48a8-81c1-22402e1cc1ea","title":{"en": "Years of waiting for you (Yoo Chnam Del Cham Aun)", "km": "យូរឆ្នាំដែលចាំអូន"},"description":{"en": "This song is gentle, showing true love, waiting, and longing that lasts for a long time.", "km": "បទនេះមានភាពស្រទន់បង្ហាញពីសេចក្តីស្នេហាដ៏ស្មោះស្ម័គ្រការរង់ចាំនិងក្តីនឹករលឹកដែលឆ្លងកាត់ពេលវេលាយ៉ាងយូរ។"},"contributor":{"en": "Sath Kunthy", "km": "សាទ គន្ធី"},"place":{"en": "Takeo", "km": "តាកែវ"},"image_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/image/lullaby-06.jpg","audio_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/audio/lullaby-06.mp3","category":"Lullaby","language":"Khmer","status":null,"admin_edited_by":null,"admin_edited_at":null,"review_comment":null}, 
 {"id":"2c8a31fc-a17a-426d-b654-f2d8915206a6","created_at":"2026-10-02T02:28:56.397477+00:00","owner":"176d0c51-3186-48a8-81c1-22402e1cc1ea","title":{"en": "The breeze of Pailin (Jumno Pailin)", "km": "ជំនោរប៉ៃលិន"},"description":{"en": "It is a timeless song filled with nostalgia and soft emotion.", "km": "បទនេះរៀបរាប់ពីខ្យល់ត្រជាក់ដែលបក់នាំមកនូវអនុស្សាវរីយ៍ និងក្តីនឹករលឹក"},"contributor":{"en": "Sath Kunthy", "km": "សាទ គន្ធី"},"place":{"en": "Takeo", "km": "តាកែវ"},"image_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/image/lullaby-07.jpg","audio_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/audio/lullaby-07.mp3","category":"Lullaby","language":"Khmer","status":null,"admin_edited_by":null,"admin_edited_at":null,"review_comment":null}, 
 {"id":"f4e15da4-3524-4ad6-a303-8821fd1ca8fe","created_at":"2026-10-02T02:28:56.397477+00:00","owner":"176d0c51-3186-48a8-81c1-22402e1cc1ea","title":{"en": "The Fisherman''s Daughter (Kon Srey Neak Nesat)", "km": "កូនស្រីអ្នកនេសាទ"},"description":{"en": "The song portrays a touching story of simple life, devotion, and gentle emotion along the peaceful waterside.", "km": "បទចម្រៀងដ៏ស្រទន់និងរំលេចពីមនោសញ្ចេតនាដ៏ស៊ីជម្រៅនាំយើងឱ្យស្រមៃឃើញនូវសម្រស់ធម្មជាតិ និងភាពបរិសុទ្ធនៃបេះដូងកូនស្រីអ្នកនេសាទ"},"contributor":{"en": "Sath Kunthy", "km": "សាទ គន្ធី"},"place":{"en": "Takeo", "km": "តាកែវ"},"image_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/image/lullaby-08.jpg","audio_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/audio/lullaby-08.mp3","category":"Lullaby","language":"Khmer","status":null,"admin_edited_by":null,"admin_edited_at":null,"review_comment":null}, 
 {"id":"4f9f0f6a-dcd9-4667-a551-0080d4e9fe19","created_at":"2026-10-02T02:28:56.397477+00:00","owner":"176d0c51-3186-48a8-81c1-22402e1cc1ea","title":{"en": "Reminiscing Mother''s Love (Sronos Mday Thnom)", "km": "ស្រណោះម្ដាយថ្នម"},"description":{"en": "A song of a mother''s love, cherishing her child from infancy until they grow up and marry.", "km": "ជាបទបង្កប់ដោយមនោសញ្ចេតនាពីម្តាយស្រឡាញ់មើលថែរកូនពីតូចដល់ពេញវ័យរៀបការ។"},"contributor":{"en": "Ly Sokpisey", "km": "លី សុខពិសី"},"place":{"en": "Kampong Speu", "km": "កំពង់ស្ពឺ"},"image_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/image/lullaby-05.jpg","audio_url":"https://qcuqinbygnnoxtcgqfbt.supabase.co/storage/v1/object/public/audio/lullaby-05.mp3","category":"Lullaby","language":"Khmer","status":null,"admin_edited_by":null,"admin_edited_at":null,"review_comment":null}]');

insert into public.admins (user_id) overriding system value select user_id from json_populate_recordset(null::public.admins, '[{"user_id":"aef3fee7-a4fd-4872-9b91-5382ce87467c"}]');

alter table public.entries add constraint entries_status_check CHECK (((status IS NULL) OR (status = ANY (ARRAY['draft'::text, 'pending'::text, 'published'::text, 'returned'::text]))));
alter table public.pending_entry_edits add constraint pending_entry_edits_title_valid CHECK (is_localized_text(title));
alter table public.pending_entry_edits add constraint pending_entry_edits_description_valid CHECK (is_localized_text(description));
alter table public.pending_entry_edits add constraint pending_entry_edits_contributor_valid CHECK (is_localized_text(contributor));
alter table public.pending_entry_edits add constraint pending_entry_edits_place_valid CHECK (is_localized_text(place));
alter table public.entries add constraint entries_title_valid CHECK (is_localized_text(title));
alter table public.entries add constraint entries_description_valid CHECK (is_localized_text(description));
alter table public.entries add constraint entries_contributor_valid CHECK (is_localized_text(contributor));
alter table public.entries add constraint entries_place_valid CHECK (is_localized_text(place));
alter table public.entries add constraint entries_owner_fkey FOREIGN KEY (owner) REFERENCES auth.users(id) NOT VALID;
alter table public.admins add constraint admins_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE NOT VALID;
alter table public.entries add constraint entries_admin_edited_by_fkey FOREIGN KEY (admin_edited_by) REFERENCES auth.users(id) ON DELETE SET NULL NOT VALID;
alter table public.pending_entry_edits add constraint pending_entry_edits_entry_id_fkey FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE;

alter table public.entries enable row level security;
alter table public.admins enable row level security;
alter table public.pending_entry_edits enable row level security;

drop policy if exists "users can read their own admin row" on public.admins;
create policy "users can read their own admin row" on public.admins as PERMISSIVE for SELECT to authenticated
  using ((user_id = auth.uid()));

drop policy if exists "Admins delete any entry" on public.entries;
create policy "Admins delete any entry" on public.entries as PERMISSIVE for DELETE to authenticated
  using (is_admin());

drop policy if exists "Admins read all entries" on public.entries;
create policy "Admins read all entries" on public.entries as PERMISSIVE for SELECT to authenticated
  using (is_admin());

drop policy if exists "Owners delete own entries" on public.entries;
create policy "Owners delete own entries" on public.entries as PERMISSIVE for DELETE to authenticated
  using ((auth.uid() = owner));

drop policy if exists "Owners edit drafts and returned entries" on public.entries;
create policy "Owners edit drafts and returned entries" on public.entries as PERMISSIVE for UPDATE to authenticated
  using (((auth.uid() = owner) AND (status = ANY (ARRAY['draft'::text, 'returned'::text]))))
  with check (((auth.uid() = owner) AND (status = ANY (ARRAY['draft'::text, 'returned'::text]))));

drop policy if exists "Owners insert own submissions" on public.entries;
create policy "Owners insert own submissions" on public.entries as PERMISSIVE for INSERT to authenticated
  with check (((auth.uid() = owner) AND (status = ANY (ARRAY['pending'::text, 'draft'::text]))));

drop policy if exists "Owners read own entries" on public.entries;
create policy "Owners read own entries" on public.entries as PERMISSIVE for SELECT to authenticated
  using ((auth.uid() = owner));

drop policy if exists "Public read published entries" on public.entries;
create policy "Public read published entries" on public.entries as PERMISSIVE for SELECT to public
  using (((status IS NULL) OR (status = 'published'::text)));

drop policy if exists "Owners and admins read pending entry edits" on public.pending_entry_edits;
create policy "Owners and admins read pending entry edits" on public.pending_entry_edits as PERMISSIVE for SELECT to authenticated
  using (((owner = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin)));

drop policy if exists "Allow authenticated uploads to storage" on storage.objects;
create policy "Allow authenticated uploads to storage" on storage.objects as PERMISSIVE for INSERT to authenticated
  with check (((bucket_id = ANY (ARRAY['image'::text, 'audio'::text])) AND ((storage.foldername(name))[1] = (auth.uid())::text)));

drop policy if exists "Allow owners to delete storage objects" on storage.objects;
create policy "Allow owners to delete storage objects" on storage.objects as PERMISSIVE for DELETE to authenticated
  using (((bucket_id = ANY (ARRAY['image'::text, 'audio'::text])) AND ((storage.foldername(name))[1] = (auth.uid())::text)));

drop policy if exists "Allow public read access to storage" on storage.objects;
create policy "Allow public read access to storage" on storage.objects as PERMISSIVE for SELECT to public
  using ((bucket_id = ANY (ARRAY['image'::text, 'audio'::text])));

drop policy if exists "admins delete any storage object" on storage.objects;
create policy "admins delete any storage object" on storage.objects as PERMISSIVE for DELETE to authenticated
  using (((bucket_id = ANY (ARRAY['image'::text, 'audio'::text])) AND is_admin()));

CREATE TRIGGER trg_set_pending_on_insert BEFORE INSERT ON public.entries FOR EACH ROW EXECUTE FUNCTION set_pending_on_insert();
CREATE TRIGGER guard_entry_status_trigger BEFORE UPDATE ON public.entries FOR EACH ROW EXECUTE FUNCTION guard_entry_status();

revoke all on table public.entries from anon, authenticated;
grant select on table public.entries to anon;
grant delete, insert, select, update on table public.entries to authenticated;
revoke all on table public.admins from anon, authenticated;
grant select on table public.admins to authenticated;
revoke all on table public.pending_entry_edits from anon, authenticated;
grant select on table public.pending_entry_edits to authenticated;

revoke all on function is_admin() from public, anon, authenticated;
grant execute on function is_admin() to authenticated;
revoke all on function guard_entry_status() from public, anon, authenticated;
revoke all on function set_pending_on_insert() from public, anon, authenticated;
revoke all on function is_localized_text(jsonb) from public, anon, authenticated;
grant execute on function is_localized_text(jsonb) to authenticated;
revoke all on function admin_approve_edit(uuid) from public, anon, authenticated;
grant execute on function admin_approve_edit(uuid) to authenticated;
revoke all on function admin_reject_edit(uuid) from public, anon, authenticated;
grant execute on function admin_reject_edit(uuid) to authenticated;
revoke all on function submit_edit_published_entry(uuid,jsonb,jsonb,jsonb,jsonb,text,text) from public, anon, authenticated;
grant execute on function submit_edit_published_entry(uuid,jsonb,jsonb,jsonb,jsonb,text,text) to authenticated;
revoke all on function resubmit_entry(uuid,jsonb,jsonb,jsonb,jsonb,text,text) from public, anon, authenticated;
grant execute on function resubmit_entry(uuid,jsonb,jsonb,jsonb,jsonb,text,text) to authenticated;
revoke all on function admin_update_entry(uuid,jsonb,jsonb,jsonb,text,text) from public, anon, authenticated;
grant execute on function admin_update_entry(uuid,jsonb,jsonb,jsonb,text,text) to authenticated;
revoke all on function admin_review_entry(uuid,text,text) from public, anon, authenticated;
grant execute on function admin_review_entry(uuid,text,text) to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('audio', 'audio', 't', '2097152', '{audio/mp3,audio/mpeg}') on conflict (id) do nothing;
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('image', 'image', 't', '1048576', '{image/jpeg,image/png}') on conflict (id) do nothing;

commit;