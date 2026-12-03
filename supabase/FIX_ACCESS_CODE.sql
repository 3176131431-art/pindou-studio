-- ============================================================================
-- 拼豆 Studio · 卡密兑换修复脚本
-- 问题：卡密生成时带连字符（PD-XXXX-XXXX-XXXX），兑换时被规范化成无连字符
--       导致查询不匹配，提示「卡密不存在」。
-- 修复：让所有查询先对库中存储的卡密做同样的规范化，兼容两种格式。
-- 用法：Supabase → SQL Editor → New query → 粘贴全文 → Run
-- 说明：仅重建 5 个函数，不修改任何卡密数据，已生成的卡密继续可用。
-- ============================================================================

create or replace function public.normalize_access_code(p_code text)
returns text
language sql
immutable
set search_path = public
as $$
  select nullif(regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g'), '');
$$;


create or replace function public.redeem_access_code(p_code text, p_current_code text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_code text := public.normalize_access_code(p_code);
  v_current text := public.normalize_access_code(p_current_code);
  v_card public.access_cards%rowtype;
  v_base timestamptz;
  v_expires timestamptz;
begin
  if v_code is null or length(v_code) < 6 then
    return jsonb_build_object('ok', false, 'reason', 'INVALID', 'message', '卡密格式不正确');
  end if;

  select * into v_card from public.access_cards where normalize_access_code(code) = v_code for update;
  if not found then
    return jsonb_build_object('ok', false, 'reason', 'NOT_FOUND', 'message', '卡密不存在');
  end if;
  if v_card.status <> 'active' then
    return jsonb_build_object('ok', false, 'reason', 'DISABLED', 'message', '该卡密已停用');
  end if;

  -- 同一张卡重复提交:直接返回原到期时间,不叠加、不重置
  if v_card.activated_at is not null then
    if v_card.expires_at is not null and v_card.expires_at > now() then
      return jsonb_build_object(
        'ok', true, 'code', v_code, 'activatedAt', v_card.activated_at,
        'expiresAt', v_card.expires_at, 'reused', true,
        'message', '卡密仍在有效期内,到期时间不变'
      );
    end if;
    return jsonb_build_object('ok', false, 'reason', 'EXPIRED', 'message', '该卡密已过期,请使用新卡密续时长');
  end if;

  -- 新卡续时长:提供仍在有效期内的旧卡时,在旧到期时间上叠加
  v_base := now();
  if v_current is not null and v_current <> v_code then
    select greatest(coalesce(expires_at, now()), now()) into v_base
      from public.access_cards
      where normalize_access_code(code) = v_current and status = 'active' and activated_at is not null and expires_at > now();
    if v_base is null then
      v_base := now();
    end if;
  end if;
  v_expires := v_base + make_interval(days => v_card.duration_days);

  update public.access_cards
     set activated_at = now(),
         expires_at = v_expires,
         last_redeemed_at = now(),
         redeemed_count = coalesce(redeemed_count, 0) + 1
   where normalize_access_code(code) = v_code;

  return jsonb_build_object(
    'ok', true, 'code', v_code, 'activatedAt', now(), 'expiresAt', v_expires,
    'reused', false, 'message', '兑换成功'
  );
end;
$$;
revoke all on function public.redeem_access_code(text, text) from public;
grant execute on function public.redeem_access_code(text, text) to anon, authenticated;

create or replace function public.check_access_code(p_code text)
returns jsonb
language plpgsql
security definer
stable
set search_path = public
as $$
declare
  v_code text := public.normalize_access_code(p_code);
  v_card public.access_cards%rowtype;
begin
  if v_code is null then
    return jsonb_build_object('ok', false, 'reason', 'INVALID', 'message', '卡密格式不正确');
  end if;

  select * into v_card from public.access_cards where normalize_access_code(code) = v_code;
  if not found then
    return jsonb_build_object('ok', false, 'reason', 'NOT_FOUND', 'message', '卡密不存在');
  end if;
  if v_card.status <> 'active' then
    return jsonb_build_object('ok', false, 'reason', 'DISABLED', 'message', '该卡密已停用');
  end if;
  if v_card.activated_at is null then
    return jsonb_build_object('ok', false, 'reason', 'NOT_ACTIVATED', 'message', '卡密尚未兑换');
  end if;
  if v_card.expires_at is null or v_card.expires_at <= now() then
    return jsonb_build_object('ok', false, 'reason', 'EXPIRED', 'message', '使用时长已到期');
  end if;

  return jsonb_build_object(
    'ok', true, 'code', v_code, 'activatedAt', v_card.activated_at,
    'expiresAt', v_card.expires_at,
    'remainingSeconds', greatest(0, floor(extract(epoch from (v_card.expires_at - now()))))::bigint
  );
end;
$$;
revoke all on function public.check_access_code(text) from public;
grant execute on function public.check_access_code(text) to anon, authenticated;

create or replace function public.admin_set_access_card_status(p_code text, p_status text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_code text := public.normalize_access_code(p_code);
  v_status text := lower(btrim(coalesce(p_status, '')));
begin
  if not coalesce(public.is_admin(), false) then
    return jsonb_build_object('ok', false, 'reason', 'FORBIDDEN', 'message', '无管理员权限');
  end if;
  if v_status not in ('active', 'disabled') then
    return jsonb_build_object('ok', false, 'reason', 'INVALID', 'message', '状态不合法');
  end if;

  update public.access_cards set status = v_status where normalize_access_code(code) = v_code;
  if not found then
    return jsonb_build_object('ok', false, 'reason', 'NOT_FOUND', 'message', '卡密不存在');
  end if;
  return jsonb_build_object('ok', true, 'code', v_code, 'status', v_status);
end;
$$;
revoke all on function public.admin_set_access_card_status(text, text) from public;
grant execute on function public.admin_set_access_card_status(text, text) to authenticated;

create or replace function public.admin_extend_access_card(p_code text, p_days integer)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_code text := public.normalize_access_code(p_code);
  v_days integer := least(greatest(coalesce(p_days, 0), 1), 3650);
  v_expires timestamptz;
begin
  if not coalesce(public.is_admin(), false) then
    return jsonb_build_object('ok', false, 'reason', 'FORBIDDEN', 'message', '无管理员权限');
  end if;

  select greatest(coalesce(expires_at, now()), now()) + make_interval(days => v_days)
    into v_expires
    from public.access_cards where normalize_access_code(code) = v_code;
  if v_expires is null then
    return jsonb_build_object('ok', false, 'reason', 'NOT_FOUND', 'message', '卡密不存在');
  end if;

  update public.access_cards
     set expires_at = v_expires,
         activated_at = coalesce(activated_at, now()),
         status = 'active'
   where normalize_access_code(code) = v_code;
  return jsonb_build_object('ok', true, 'code', v_code, 'expiresAt', v_expires);
end;
$$;
revoke all on function public.admin_extend_access_card(text, integer) from public;
grant execute on function public.admin_extend_access_card(text, integer) to authenticated;
