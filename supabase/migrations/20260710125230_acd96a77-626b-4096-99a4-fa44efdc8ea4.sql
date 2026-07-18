
-- Retention email opt-outs
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS notify_weekly_digest boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS notify_streak_reminder boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS notify_winback boolean NOT NULL DEFAULT true;

-- Weekly missions
CREATE TABLE IF NOT EXISTS public.weekly_missions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  week_start date NOT NULL UNIQUE,
  title text NOT NULL,
  description text NOT NULL,
  cta_label text NOT NULL DEFAULT 'Join challenge',
  cta_href text NOT NULL DEFAULT '/vibe',
  reward_coins int NOT NULL DEFAULT 25,
  bonus_first_n int NOT NULL DEFAULT 10,
  bonus_coins int NOT NULL DEFAULT 50,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT ON public.weekly_missions TO authenticated;
GRANT ALL ON public.weekly_missions TO service_role;
ALTER TABLE public.weekly_missions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "read missions" ON public.weekly_missions;
CREATE POLICY "read missions" ON public.weekly_missions FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "admin manage missions" ON public.weekly_missions;
CREATE POLICY "admin manage missions" ON public.weekly_missions FOR ALL TO authenticated
  USING (public.has_role(auth.uid(), 'admin'::public.app_role))
  WITH CHECK (public.has_role(auth.uid(), 'admin'::public.app_role));

CREATE TABLE IF NOT EXISTS public.weekly_mission_participants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  mission_id uuid NOT NULL REFERENCES public.weekly_missions(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  completed_at timestamptz NOT NULL DEFAULT now(),
  coins_awarded int NOT NULL DEFAULT 0,
  got_bonus boolean NOT NULL DEFAULT false,
  UNIQUE (mission_id, user_id)
);
GRANT SELECT, INSERT ON public.weekly_mission_participants TO authenticated;
GRANT ALL ON public.weekly_mission_participants TO service_role;
ALTER TABLE public.weekly_mission_participants ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "read own participation" ON public.weekly_mission_participants;
CREATE POLICY "read own participation" ON public.weekly_mission_participants FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.has_role(auth.uid(), 'admin'::public.app_role));

-- complete_mission: idempotent per (mission,user), awards coins + bonus for first N
CREATE OR REPLACE FUNCTION public.complete_mission(_mission_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _uid uuid := auth.uid();
  _m public.weekly_missions;
  _count int;
  _bonus boolean := false;
  _award int;
BEGIN
  IF _uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  SELECT * INTO _m FROM public.weekly_missions WHERE id = _mission_id;
  IF _m.id IS NULL THEN RETURN jsonb_build_object('ok', false, 'reason', 'not_found'); END IF;

  IF EXISTS (SELECT 1 FROM public.weekly_mission_participants WHERE mission_id = _mission_id AND user_id = _uid) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'already_completed');
  END IF;

  SELECT COUNT(*) INTO _count FROM public.weekly_mission_participants WHERE mission_id = _mission_id;
  IF _count < _m.bonus_first_n THEN
    _bonus := true;
    _award := _m.reward_coins + _m.bonus_coins;
  ELSE
    _award := _m.reward_coins;
  END IF;

  INSERT INTO public.weekly_mission_participants (mission_id, user_id, coins_awarded, got_bonus)
  VALUES (_mission_id, _uid, _award, _bonus);

  UPDATE public.profiles SET vibecoin_balance = COALESCE(vibecoin_balance,0) + _award WHERE id = _uid;
  INSERT INTO public.vibecoin_transactions (profile_id, type, amount, reason, reference_id)
  VALUES (_uid, 'earned', _award, 'weekly_mission:' || _m.title, _mission_id);

  INSERT INTO public.notifications (user_id, actor_id, type, title, body, link)
  VALUES (_uid, NULL, 'mission',
    CASE WHEN _bonus THEN '🎯 Mission bonus unlocked!' ELSE '🎯 Mission completed' END,
    'You earned ' || _award || ' VibeCoins for "' || _m.title || '"',
    '/dashboard');

  RETURN jsonb_build_object('ok', true, 'coins', _award, 'bonus', _bonus);
END $$;

GRANT EXECUTE ON FUNCTION public.complete_mission(uuid) TO authenticated;
