
DROP POLICY IF EXISTS og_wall_read_anon ON public.og_members;
DROP POLICY IF EXISTS og_wall_read_authenticated ON public.og_members;

DROP VIEW IF EXISTS public.og_wall_public;

CREATE VIEW public.og_wall_public
WITH (security_invoker = on) AS
SELECT
  id,
  profile_id,
  full_name,
  username,
  city,
  state,
  builder_type,
  primary_tool,
  other_tools,
  what_building,
  linkedin_url,
  twitter_url,
  github_url,
  og_number,
  wall_tagline,
  ai_content,
  signed_up_at
FROM public.og_members
WHERE show_on_wall = true
  AND username IS NOT NULL;

GRANT SELECT (
  id, profile_id, full_name, username, city, state, builder_type,
  primary_tool, other_tools, what_building, linkedin_url, twitter_url,
  github_url, og_number, wall_tagline, ai_content, signed_up_at, show_on_wall
) ON public.og_members TO anon, authenticated;

GRANT SELECT ON public.og_wall_public TO anon, authenticated;

CREATE POLICY og_wall_view_row_filter
  ON public.og_members
  FOR SELECT
  TO anon, authenticated
  USING (show_on_wall = true AND username IS NOT NULL);

DROP POLICY IF EXISTS search_app_insert_auth ON public.search_appearances;
CREATE POLICY search_app_insert_own
  ON public.search_appearances
  FOR INSERT
  TO authenticated
  WITH CHECK (profile_id = auth.uid());
