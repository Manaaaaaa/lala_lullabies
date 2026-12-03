-- Khmer Living Archive: Triggers
-- Exported from information_schema.triggers of the live Supabase project.
-- Both triggers are on public.entries and run BEFORE each affected row.

-- Blocks any status change that is not an admin review or an owner resubmit.
CREATE TRIGGER guard_entry_status_trigger
BEFORE UPDATE ON public.entries
FOR EACH ROW
EXECUTE FUNCTION public.guard_entry_status();

-- Gives every new entry the status 'pending' when none is supplied.
CREATE TRIGGER trg_set_pending_on_insert
BEFORE INSERT ON public.entries
FOR EACH ROW
EXECUTE FUNCTION public.set_pending_on_insert();
