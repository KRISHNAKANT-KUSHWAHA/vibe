
-- 1. Helpers
CREATE OR REPLACE FUNCTION public.is_community_owner_or_moderator(_community_id uuid, _user_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.communities c
    WHERE c.id = _community_id AND c.created_by = _user_id
  ) OR EXISTS (
    SELECT 1 FROM public.community_members m
    WHERE m.community_id = _community_id
      AND m.profile_id = _user_id
      AND m.role IN ('owner','admin','moderator')
      AND m.banned = false
  );
$$;

CREATE OR REPLACE FUNCTION public.can_watch_community(_community_id uuid, _user_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT
    public.is_community_owner_or_moderator(_community_id, _user_id)
    OR EXISTS (
      SELECT 1
      FROM public.communities c
      JOIN public.community_members m
        ON m.community_id = c.id AND m.profile_id = _user_id
      WHERE c.id = _community_id
        AND m.status = 'active'
        AND m.banned = false
        AND (
          COALESCE(c.pricing_type,'free') = 'free'
          OR (m.paid_until IS NOT NULL AND m.paid_until > now())
        )
    );
$$;

-- 2. community_lectures
CREATE TABLE public.community_lectures (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  community_id   uuid NOT NULL REFERENCES public.communities(id) ON DELETE CASCADE,
  channel_id     uuid REFERENCES public.community_channels(id) ON DELETE SET NULL,
  uploader_id    uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title          text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 120),
  description    text CHECK (description IS NULL OR char_length(description) <= 2000),
  video_url      text,
  thumbnail_url  text,
  duration_sec   int,
  tags           text[] NOT NULL DEFAULT ARRAY[]::text[],
  is_published   boolean NOT NULL DEFAULT false,
  view_count     int NOT NULL DEFAULT 0,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX community_lectures_community_created_idx
  ON public.community_lectures(community_id, created_at DESC);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.community_lectures TO authenticated;
GRANT ALL ON public.community_lectures TO service_role;

ALTER TABLE public.community_lectures ENABLE ROW LEVEL SECURITY;

CREATE POLICY lectures_select ON public.community_lectures
  FOR SELECT TO authenticated
  USING (
    (is_published = true AND public.can_watch_community(community_id, auth.uid()))
    OR public.is_community_owner_or_moderator(community_id, auth.uid())
  );

CREATE POLICY lectures_insert ON public.community_lectures
  FOR INSERT TO authenticated
  WITH CHECK (
    uploader_id = auth.uid()
    AND public.is_community_owner_or_moderator(community_id, auth.uid())
  );

CREATE POLICY lectures_update ON public.community_lectures
  FOR UPDATE TO authenticated
  USING (public.is_community_owner_or_moderator(community_id, auth.uid()))
  WITH CHECK (public.is_community_owner_or_moderator(community_id, auth.uid()));

CREATE POLICY lectures_delete ON public.community_lectures
  FOR DELETE TO authenticated
  USING (public.is_community_owner_or_moderator(community_id, auth.uid()));

CREATE TRIGGER community_lectures_touch
  BEFORE UPDATE ON public.community_lectures
  FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();

-- 3. lecture_views
CREATE TABLE public.lecture_views (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lecture_id        uuid NOT NULL REFERENCES public.community_lectures(id) ON DELETE CASCADE,
  viewer_id         uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  watched_sec       int NOT NULL DEFAULT 0,
  last_position_sec int NOT NULL DEFAULT 0,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  UNIQUE (lecture_id, viewer_id)
);

CREATE INDEX lecture_views_lecture_idx ON public.lecture_views(lecture_id);
CREATE INDEX lecture_views_viewer_idx  ON public.lecture_views(viewer_id);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.lecture_views TO authenticated;
GRANT ALL ON public.lecture_views TO service_role;

ALTER TABLE public.lecture_views ENABLE ROW LEVEL SECURITY;

CREATE POLICY lecture_views_select ON public.lecture_views
  FOR SELECT TO authenticated
  USING (
    viewer_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.community_lectures l
      WHERE l.id = lecture_id
        AND public.is_community_owner_or_moderator(l.community_id, auth.uid())
    )
  );

CREATE POLICY lecture_views_insert_self ON public.lecture_views
  FOR INSERT TO authenticated
  WITH CHECK (
    viewer_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.community_lectures l
      WHERE l.id = lecture_id
        AND l.is_published = true
        AND public.can_watch_community(l.community_id, auth.uid())
    )
  );

CREATE POLICY lecture_views_update_self ON public.lecture_views
  FOR UPDATE TO authenticated
  USING (viewer_id = auth.uid())
  WITH CHECK (viewer_id = auth.uid());

CREATE TRIGGER lecture_views_touch
  BEFORE UPDATE ON public.lecture_views
  FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();

-- 4. Storage policies (bucket already created). Path: {community_id}/{lecture_id}/{filename}
CREATE POLICY "community_lectures_read" ON storage.objects
  FOR SELECT TO authenticated
  USING (
    bucket_id = 'community-lectures'
    AND (
      public.is_community_owner_or_moderator(
        NULLIF(split_part(name, '/', 1),'')::uuid, auth.uid()
      )
      OR public.can_watch_community(
        NULLIF(split_part(name, '/', 1),'')::uuid, auth.uid()
      )
    )
  );

CREATE POLICY "community_lectures_write" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'community-lectures'
    AND public.is_community_owner_or_moderator(
      NULLIF(split_part(name, '/', 1),'')::uuid, auth.uid()
    )
  );

CREATE POLICY "community_lectures_update" ON storage.objects
  FOR UPDATE TO authenticated
  USING (
    bucket_id = 'community-lectures'
    AND public.is_community_owner_or_moderator(
      NULLIF(split_part(name, '/', 1),'')::uuid, auth.uid()
    )
  );

CREATE POLICY "community_lectures_delete" ON storage.objects
  FOR DELETE TO authenticated
  USING (
    bucket_id = 'community-lectures'
    AND public.is_community_owner_or_moderator(
      NULLIF(split_part(name, '/', 1),'')::uuid, auth.uid()
    )
  );

-- 5. Extend posts.kind — drop check constraint if it excludes 'lecture'
DO $$
DECLARE
  cname text;
BEGIN
  SELECT c.conname INTO cname
  FROM pg_constraint c
  JOIN pg_class t ON t.oid = c.conrelid
  JOIN pg_namespace n ON n.oid = t.relnamespace
  WHERE n.nspname = 'public' AND t.relname = 'posts'
    AND c.contype = 'c'
    AND pg_get_constraintdef(c.oid) ILIKE '%kind%';
  IF cname IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.posts DROP CONSTRAINT %I', cname);
  END IF;
END $$;

-- 6. Auto-share to Vibe feed on first publish
CREATE OR REPLACE FUNCTION public.autoshare_lecture_to_feed()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_community_name text;
  v_body text;
BEGIN
  IF NEW.is_published = true
     AND (TG_OP = 'INSERT' OR OLD.is_published = false) THEN
    SELECT name INTO v_community_name FROM public.communities WHERE id = NEW.community_id;
    v_body := 'New lecture in ' || COALESCE(v_community_name, 'a community') || ': ' || NEW.title;

    INSERT INTO public.posts (author_id, kind, body, image_urls)
    VALUES (
      NEW.uploader_id,
      'lecture',
      LEFT(v_body, 2000),
      CASE WHEN NEW.thumbnail_url IS NOT NULL
           THEN ARRAY[NEW.thumbnail_url]
           ELSE ARRAY[]::text[] END
    );
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER community_lectures_autoshare
  AFTER INSERT OR UPDATE OF is_published ON public.community_lectures
  FOR EACH ROW EXECUTE FUNCTION public.autoshare_lecture_to_feed();

-- 7. Realtime
ALTER PUBLICATION supabase_realtime ADD TABLE public.community_lectures;
ALTER PUBLICATION supabase_realtime ADD TABLE public.lecture_views;
