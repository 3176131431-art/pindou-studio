-- ============================================================
-- 卡密计时授权(Access Cards)
--   · access_cards:卡密本体。RLS 不开任何 anon 策略,客户端只能经 RPC 触达。
--   · 计时口径:首次兑换激活,expires_at = 激活时刻 + duration_days 个自然日;
--     到期即停用。新卡续时长时,若提供仍在有效期内的旧卡,
--     则新到期时间 = 旧到期时间 + 新卡天数(未过期时间不浪费)。
--   · 纯卡密模式:不做设备/账号绑定,卡密本身即凭证。
--   · 管理端 RPC 全部经 public.is_admin() 校验(角色 + 白名单 + 可选 MFA)。
-- 幂等,可重复执行。
-- ============================================================

create table if not exists public.access_cards (
  code text primary key,
  -- duration_days = 0 表示永久卡:兑换后 expires_at 为 null,永不过期
  duration_days integer not null check (duration_days between 0 and 3650),
  status text not null default 'active' check (status in ('active', 'disabled')),
  note text,
  created_at timestamptz not null default now(),
  activated_at timestamptz,
  expires_at timestamptz,
  last_redeemed_at timestamptz,
  redeemed_count integer not null default 0
);

create index if not exists access_cards_status_expires_idx
  on public.access_cards (status, expires_at);

alter table public.access_cards enable row level security;
-- 故意不建 anon/authenticated 策略:所有读写都走下面的 SECURITY DEFINER RPC。

-- ── 卡密规范化:去空格/连字符,统一大写 ──────────────────────
create or replace function public.normalize_access_code(p_code text)
returns text
language sql
immutable
set search_path = public
as $$
  select nullif(regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g'), '');
$$;

-- ── 用户端:兑换卡密 ────────────────────────────────────────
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
    if v_card.expires_at is null or v_card.expires_at > now() then
      return jsonb_build_object(
        'ok', true, 'code', v_code, 'activatedAt', v_card.activated_at,
        'expiresAt', v_card.expires_at, 'permanent', v_card.expires_at is null,
        'reused', true,
        'message', case when v_card.expires_at is null
          then '这是永久卡密,无需续时长' else '卡密仍在有效期内,到期时间不变' end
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
  -- duration_days = 0 为永久卡:到期时间留空,校验时视为永不过期
  if v_card.duration_days = 0 then
    v_expires := null;
  else
    v_expires := v_base + make_interval(days => v_card.duration_days);
  end if;

  update public.access_cards
     set activated_at = now(),
         expires_at = v_expires,
         last_redeemed_at = now(),
         redeemed_count = coalesce(redeemed_count, 0) + 1
   where normalize_access_code(code) = v_code;

  return jsonb_build_object(
    'ok', true, 'code', v_code, 'activatedAt', now(), 'expiresAt', v_expires,
    'permanent', v_card.duration_days = 0, 'reused', false,
    'message', case when v_card.duration_days = 0 then '永久卡密兑换成功' else '兑换成功' end
  );
end;
$$;
revoke all on function public.redeem_access_code(text, text) from public;
grant execute on function public.redeem_access_code(text, text) to anon, authenticated;

-- ── 用户端:校验卡密状态(只读、不激活) ──────────────────────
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
  -- 永久卡(duration_days = 0):已激活即长期有效
  if v_card.duration_days = 0 then
    return jsonb_build_object(
      'ok', true, 'code', v_code, 'activatedAt', v_card.activated_at,
      'expiresAt', null, 'permanent', true, 'remainingSeconds', null
    );
  end if;
  if v_card.expires_at is null or v_card.expires_at <= now() then
    return jsonb_build_object('ok', false, 'reason', 'EXPIRED', 'message', '使用时长已到期');
  end if;

  return jsonb_build_object(
    'ok', true, 'code', v_code, 'activatedAt', v_card.activated_at,
    'expiresAt', v_card.expires_at, 'permanent', false,
    'remainingSeconds', greatest(0, floor(extract(epoch from (v_card.expires_at - now()))))::bigint
  );
end;
$$;
revoke all on function public.check_access_code(text) from public;
grant execute on function public.check_access_code(text) to anon, authenticated;

-- ── 管理端:批量生成卡密 ────────────────────────────────────
create or replace function public.admin_create_access_cards(
  p_count integer,
  p_duration_days integer,
  p_note text default null,
  p_prefix text default 'PD'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_count integer := least(greatest(coalesce(p_count, 1), 1), 200);
  -- 0 = 永久卡;其余按天数,上限 3650
  v_days integer := least(greatest(coalesce(p_duration_days, 0), 0), 3650);
  v_prefix text := upper(regexp_replace(coalesce(p_prefix, 'PD'), '[^A-Za-z0-9]', '', 'g'));
  v_codes text[] := '{}'::text[];
  v_code text;
  i integer;
begin
  if not coalesce(public.is_admin(), false) then
    return jsonb_build_object('ok', false, 'reason', 'FORBIDDEN', 'message', '无管理员权限');
  end if;
  if v_prefix = '' then
    v_prefix := 'PD';
  end if;
  if length(v_prefix) > 8 then
    v_prefix := substr(v_prefix, 1, 8);
  end if;

  for i in 1..v_count loop
    loop
      v_code := v_prefix || '-' ||
        upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 4)) || '-' ||
        upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 4)) || '-' ||
        upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 4));
      exit when not exists (select 1 from public.access_cards where code = v_code);
    end loop;
    insert into public.access_cards (code, duration_days, note)
      values (v_code, v_days, nullif(btrim(coalesce(p_note, '')), ''));
    v_codes := array_append(v_codes, v_code);
  end loop;

  return jsonb_build_object('ok', true, 'count', array_length(v_codes, 1), 'codes', to_jsonb(v_codes));
end;
$$;
revoke all on function public.admin_create_access_cards(integer, integer, text, text) from public;
grant execute on function public.admin_create_access_cards(integer, integer, text, text) to authenticated;

-- ── 管理端:卡密列表 ────────────────────────────────────────
create or replace function public.admin_list_access_cards()
returns jsonb
language plpgsql
security definer
stable
set search_path = public
as $$
declare
  v_cards jsonb;
begin
  if not coalesce(public.is_admin(), false) then
    return jsonb_build_object('ok', false, 'reason', 'FORBIDDEN', 'message', '无管理员权限');
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'code', c.code,
        'durationDays', c.duration_days,
        'status', c.status,
        'note', c.note,
        'createdAt', c.created_at,
        'activatedAt', c.activated_at,
        'expiresAt', c.expires_at,
        'redeemedCount', c.redeemed_count
      ) order by c.created_at desc
    ),
    '[]'::jsonb
  ) into v_cards
  from public.access_cards c;

  return jsonb_build_object('ok', true, 'cards', v_cards);
end;
$$;
revoke all on function public.admin_list_access_cards() from public;
grant execute on function public.admin_list_access_cards() to authenticated;

-- ── 管理端:停用/启用卡密 ───────────────────────────────────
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

-- ── 管理端:直接为某张卡延长时长 ────────────────────────────
create or replace function public.admin_extend_access_card(p_code text, p_days integer)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_code text := public.normalize_access_code(p_code);
  v_days integer := least(greatest(coalesce(p_days, 0), 1), 3650);
  v_duration integer;
  v_expires timestamptz;
begin
  if not coalesce(public.is_admin(), false) then
    return jsonb_build_object('ok', false, 'reason', 'FORBIDDEN', 'message', '无管理员权限');
  end if;

  select duration_days into v_duration
    from public.access_cards where normalize_access_code(code) = v_code;
  if v_duration is null then
    return jsonb_build_object('ok', false, 'reason', 'NOT_FOUND', 'message', '卡密不存在');
  end if;
  -- 永久卡无需延长,保持 null 到期时间
  if v_duration = 0 then
    return jsonb_build_object('ok', true, 'code', v_code, 'expiresAt', null, 'permanent', true, 'message', '该卡已是永久卡,无需延长');
  end if;

  select greatest(coalesce(expires_at, now()), now()) + make_interval(days => v_days)
    into v_expires
    from public.access_cards where normalize_access_code(code) = v_code;

  update public.access_cards
     set expires_at = v_expires,
         activated_at = coalesce(activated_at, now()),
         status = 'active'
   where normalize_access_code(code) = v_code;
  return jsonb_build_object('ok', true, 'code', v_code, 'expiresAt', v_expires, 'permanent', false);
end;
$$;
revoke all on function public.admin_extend_access_card(text, integer) from public;
grant execute on function public.admin_extend_access_card(text, integer) to authenticated;
