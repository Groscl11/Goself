-- BenefitX: cashback timeline dates on My offers, and a points statement for members.
-- Replaces benefitx_site_cb_mine (same arguments) to add when each order was reported, confirmed and paid.
-- Adds benefitx_site_points_history: the member's own ledger with plain labels. No other member is ever named
-- (an invite shows as "A colleague verified…"), and admin adjustment notes stay internal.
-- Read-only functions; no table changes.

CREATE OR REPLACE FUNCTION public.benefitx_site_cb_mine(p_key text, p_session_hash text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object(
    'pending',   (SELECT coalesce(sum(points), 0) FROM public.benefitx_cb_transactions WHERE member_id = v_member AND status = 'pending'),
    'confirmed', (SELECT coalesce(sum(points), 0) FROM public.benefitx_cb_transactions WHERE member_id = v_member AND status = 'confirmed'),
    'paid',      (SELECT coalesce(sum(points), 0) FROM public.benefitx_cb_transactions WHERE member_id = v_member AND status = 'paid'),
    'balance',   public.benefitx_points_balance(v_member),
    'trips',     (SELECT count(*) FROM public.benefitx_cb_clicks WHERE member_id = v_member AND created_at > now() - interval '30 days'),
    'items', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'at' DESC), '[]'::jsonb) FROM (
      SELECT jsonb_build_object(
        'brand', coalesce(t.brand_name, 'Order'), 'status', t.status, 'points', t.points, 'amount', t.order_amount,
        'at', t.occurred_at, 'reported_at', t.created_at, 'confirmed_at', t.confirmed_at, 'paid_at', t.paid_at,
        'rejected_at', CASE WHEN t.status = 'rejected' THEN
          (SELECT max(e.created_at) FROM public.benefitx_cb_txn_events e WHERE e.transaction_id = t.id AND e.to_status = 'rejected') END,
        'note', CASE WHEN t.status = 'rejected' THEN t.status_note END) AS x
      FROM public.benefitx_cb_transactions t WHERE t.member_id = v_member ORDER BY t.occurred_at DESC LIMIT 50) s));
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_site_points_history(p_key text, p_session_hash text, p_limit integer DEFAULT 100)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object(
    'balance', public.benefitx_points_balance(v_member),
    'earned',  (SELECT coalesce(sum(delta), 0) FROM public.benefitx_points WHERE member_id = v_member AND delta > 0 AND reason <> 'refund'),
    'spent',   (SELECT coalesce(-sum(delta), 0) FROM public.benefitx_points WHERE member_id = v_member AND delta < 0),
    'returned',(SELECT coalesce(sum(delta), 0) FROM public.benefitx_points WHERE member_id = v_member AND reason = 'refund'),
    'points_per_invite', public.benefitx_points_per_invite(),
    'cashback_live', EXISTS (SELECT 1 FROM public.benefitx_cb_live_programmes()),
    'store_open', EXISTS (SELECT 1 FROM public.benefitx_store_items WHERE is_active),
    'next_milestone', (SELECT jsonb_build_object('needed', ms.referrals_needed, 'title', ms.title, 'bonus', ms.bonus_points,
                              'have', (SELECT count(*) FROM public.benefitx_referrals WHERE referrer_id = v_member))
                       FROM public.benefitx_milestones ms
                       WHERE ms.is_active AND ms.bonus_points > 0
                         AND ms.referrals_needed > (SELECT count(*) FROM public.benefitx_referrals WHERE referrer_id = v_member)
                         AND NOT EXISTS (SELECT 1 FROM public.benefitx_milestone_awards a WHERE a.member_id = v_member AND a.milestone_id = ms.id)
                       ORDER BY ms.referrals_needed LIMIT 1),
    'items', (SELECT coalesce(jsonb_agg(x ORDER BY (x->>'at') DESC, (x->>'id')::bigint DESC), '[]'::jsonb) FROM (
      SELECT jsonb_build_object('id', p.id, 'delta', p.delta, 'reason', p.reason, 'at', p.created_at,
        'label', left(CASE p.reason
          WHEN 'invite'    THEN 'A colleague verified through your invite link'
          WHEN 'milestone' THEN 'Milestone bonus' || coalesce(': ' || (SELECT ms.title FROM public.benefitx_milestones ms WHERE ms.id = p.ref_id), '')
          WHEN 'redeem'    THEN coalesce((SELECT 'Reward: ' || i.title FROM public.benefitx_store_redemptions r JOIN public.benefitx_store_items i ON i.id = r.item_id WHERE r.id = p.ref_id), p.note, 'Redeemed')
          WHEN 'refund'    THEN coalesce(p.note, 'Points returned')
          WHEN 'cashback'  THEN coalesce(p.note, 'Cashback')
          ELSE 'Adjustment by the BenefitX team' END, 120)) AS x
      FROM public.benefitx_points p WHERE p.member_id = v_member
      ORDER BY p.created_at DESC, p.id DESC LIMIT least(greatest(coalesce(p_limit, 100), 1), 300)) s));
END $$;

REVOKE ALL ON FUNCTION public.benefitx_site_cb_mine(text, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_cb_mine(text, text) TO anon;
REVOKE ALL ON FUNCTION public.benefitx_site_points_history(text, text, integer) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_points_history(text, text, integer) TO anon;
