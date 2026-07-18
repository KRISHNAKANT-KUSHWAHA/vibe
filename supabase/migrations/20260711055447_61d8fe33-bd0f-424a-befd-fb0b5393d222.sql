
-- 1. job_applications: prevent posters from modifying applicant-owned columns
CREATE OR REPLACE FUNCTION public.guard_job_applications_poster_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _is_admin boolean;
  _is_applicant boolean;
  _is_poster boolean;
BEGIN
  _is_admin := public.has_role(auth.uid(), 'admin'::public.app_role);
  IF _is_admin THEN RETURN NEW; END IF;

  _is_applicant := (auth.uid() = OLD.applicant_id);
  SELECT EXISTS (SELECT 1 FROM public.jobs j WHERE j.id = OLD.job_id AND j.posted_by = auth.uid())
    INTO _is_poster;

  -- Poster (not applicant) may only touch status
  IF _is_poster AND NOT _is_applicant THEN
    IF NEW.applicant_id  IS DISTINCT FROM OLD.applicant_id
    OR NEW.job_id        IS DISTINCT FROM OLD.job_id
    OR NEW.resume_url    IS DISTINCT FROM OLD.resume_url
    OR NEW.cover_note    IS DISTINCT FROM OLD.cover_note
    OR NEW.applied_at    IS DISTINCT FROM OLD.applied_at
    OR NEW.application_priority IS DISTINCT FROM OLD.application_priority
    THEN
      RAISE EXCEPTION 'Job posters may only change application status';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_job_applications_poster_scope ON public.job_applications;
CREATE TRIGGER trg_guard_job_applications_poster_scope
BEFORE UPDATE ON public.job_applications
FOR EACH ROW EXECUTE FUNCTION public.guard_job_applications_poster_scope();

-- 2. messages: recipients may only set read_at, never edit content
CREATE OR REPLACE FUNCTION public.guard_messages_recipient_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public.has_role(auth.uid(), 'admin'::public.app_role) THEN RETURN NEW; END IF;

  -- If the updater is the recipient (and not the sender), lock all columns except read_at
  IF auth.uid() = OLD.recipient_id AND auth.uid() <> OLD.sender_id THEN
    IF NEW.body            IS DISTINCT FROM OLD.body
    OR NEW.sender_id       IS DISTINCT FROM OLD.sender_id
    OR NEW.recipient_id    IS DISTINCT FROM OLD.recipient_id
    OR NEW.conversation_id IS DISTINCT FROM OLD.conversation_id
    OR NEW.attachment_url  IS DISTINCT FROM OLD.attachment_url
    OR NEW.attachment_name IS DISTINCT FROM OLD.attachment_name
    OR NEW.created_at      IS DISTINCT FROM OLD.created_at
    THEN
      RAISE EXCEPTION 'Recipients may only mark messages as read';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_messages_recipient_scope ON public.messages;
CREATE TRIGGER trg_guard_messages_recipient_scope
BEFORE UPDATE ON public.messages
FOR EACH ROW EXECUTE FUNCTION public.guard_messages_recipient_scope();

-- 3. Pin search_path on email-queue helpers (previously mutable)
ALTER FUNCTION public.enqueue_email(text, jsonb)   SET search_path = public, pgmq;
ALTER FUNCTION public.read_email_batch(text, integer, integer) SET search_path = public, pgmq;
ALTER FUNCTION public.move_to_dlq(text, text, bigint, jsonb)   SET search_path = public, pgmq;
ALTER FUNCTION public.delete_email(text, bigint)   SET search_path = public, pgmq;
