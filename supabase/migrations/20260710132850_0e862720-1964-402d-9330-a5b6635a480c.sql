
-- Kinds enum
DO $$ BEGIN
  CREATE TYPE public.rvm_kind AS ENUM ('hire','freelance','collab','feature','prompt_saved_time','cashout','followers_boost','other');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE public.real_value_moments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  kind public.rvm_kind NOT NULL,
  title text NOT NULL,
  description text,
  amount_inr integer,
  hours_saved integer,
  evidence_url text,
  source text NOT NULL DEFAULT 'manual',
  source_ref uuid,
  verified boolean NOT NULL DEFAULT false,
  featured boolean NOT NULL DEFAULT false,
  verified_at timestamptz,
  verified_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX rvm_created_idx ON public.real_value_moments (created_at DESC);
CREATE INDEX rvm_user_idx ON public.real_value_moments (user_id);
CREATE INDEX rvm_verified_idx ON public.real_value_moments (verified, created_at DESC);
CREATE UNIQUE INDEX rvm_source_unique_idx ON public.real_value_moments (source, source_ref) WHERE source_ref IS NOT NULL;

GRANT SELECT, INSERT ON public.real_value_moments TO authenticated;
GRANT SELECT ON public.real_value_moments TO anon;
GRANT ALL ON public.real_value_moments TO service_role;

ALTER TABLE public.real_value_moments ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Anyone can view verified moments"
  ON public.real_value_moments FOR SELECT
  USING (verified = true);

CREATE POLICY "Owners can view their own moments"
  ON public.real_value_moments FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Admins can view all moments"
  ON public.real_value_moments FOR SELECT
  TO authenticated
  USING (public.has_role(auth.uid(), 'admin'));

CREATE POLICY "Users can submit their own moments"
  ON public.real_value_moments FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Admins can update moments"
  ON public.real_value_moments FOR UPDATE
  TO authenticated
  USING (public.has_role(auth.uid(), 'admin'))
  WITH CHECK (public.has_role(auth.uid(), 'admin'));

CREATE POLICY "Admins can delete moments"
  ON public.real_value_moments FOR DELETE
  TO authenticated
  USING (public.has_role(auth.uid(), 'admin'));

-- Auto-detect on job hire
CREATE OR REPLACE FUNCTION public.rvm_on_job_hired()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  job_title text;
BEGIN
  IF NEW.status = 'hired' AND (OLD.status IS DISTINCT FROM 'hired') THEN
    SELECT title INTO job_title FROM public.jobs WHERE id = NEW.job_id;
    INSERT INTO public.real_value_moments (user_id, kind, title, description, source, source_ref)
    VALUES (
      NEW.applicant_id,
      'hire',
      'Got hired: ' || COALESCE(job_title, 'a role'),
      'Marked hired via VibeCode job application.',
      'auto:job_hired',
      NEW.id
    )
    ON CONFLICT (source, source_ref) DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_rvm_job_hired ON public.job_applications;
CREATE TRIGGER trg_rvm_job_hired
  AFTER UPDATE ON public.job_applications
  FOR EACH ROW EXECUTE FUNCTION public.rvm_on_job_hired();

-- Auto-detect on paid VibeCoin cashout
CREATE OR REPLACE FUNCTION public.rvm_on_cashout_paid()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status = 'paid' AND (OLD.status IS DISTINCT FROM 'paid') AND NEW.amount_inr >= 500 THEN
    INSERT INTO public.real_value_moments (user_id, kind, title, description, amount_inr, source, source_ref)
    VALUES (
      NEW.profile_id,
      'cashout',
      'Cashed out ₹' || NEW.amount_inr || ' from VibeCoins',
      'Redeemed ' || NEW.amount_coins || ' VibeCoins for real money.',
      NEW.amount_inr,
      'auto:cashout',
      NEW.id
    )
    ON CONFLICT (source, source_ref) DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_rvm_cashout ON public.vibecoin_redemptions;
CREATE TRIGGER trg_rvm_cashout
  AFTER UPDATE ON public.vibecoin_redemptions
  FOR EACH ROW EXECUTE FUNCTION public.rvm_on_cashout_paid();

-- Weekly count RPC
CREATE OR REPLACE FUNCTION public.rvm_weekly_count()
RETURNS TABLE(week_start date, total bigint, verified bigint)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    date_trunc('week', created_at)::date AS week_start,
    count(*) AS total,
    count(*) FILTER (WHERE verified) AS verified
  FROM public.real_value_moments
  WHERE created_at >= now() - interval '12 weeks'
  GROUP BY 1
  ORDER BY 1 DESC;
$$;

GRANT EXECUTE ON FUNCTION public.rvm_weekly_count() TO anon, authenticated;
