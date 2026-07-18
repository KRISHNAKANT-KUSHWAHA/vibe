
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS is_seed boolean NOT NULL DEFAULT false;

ALTER TABLE public.posts
  ADD COLUMN IF NOT EXISTS bot_engaged_at timestamptz;

CREATE INDEX IF NOT EXISTS idx_posts_seed_scan
  ON public.posts (created_at)
  WHERE bot_engaged_at IS NULL AND is_deleted = false;

CREATE INDEX IF NOT EXISTS idx_profiles_is_seed
  ON public.profiles (is_seed) WHERE is_seed = true;
