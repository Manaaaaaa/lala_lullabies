-- Khmer Living Archive: Database functions
-- Exported from the live Supabase project. All 10 functions in the public schema.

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;


