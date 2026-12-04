-- ============================================================
-- 卡密批量删除(Bulk Delete Access Cards)
--   · 新增 admin_delete_access_cards(p_codes text[]) RPC
--   · 仅管理员可调用(public.is_admin()),一次最多删 200 张
--   · 传规范化后的卡密数组;库内用 normalize_access_code 匹配,兼容连字符
--   · 可重复执行,不修改任何已有卡密数据
-- 用法:Supabase → SQL Editor → New query → 粘贴全文 → Run
-- ============================================================

create or replace function public.admin_delete_access_cards(p_codes text[])
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_codes text[] := coalesce(p_codes, '{}'::text[]);
  v_deleted integer;
begin
  if not coalesce(public.is_admin(), false) then
    return jsonb_build_object('ok', false, 'reason', 'FORBIDDEN', 'message', '无管理员权限');
  end if;

  -- 规范化去重:去空格/连字符、统一大写,与库内 normalize_access_code 口径一致
  select coalesce(array_agg(distinct public.normalize_access_code(c)), '{}'::text[])
    into v_codes
    from unnest(v_codes) as c
    where public.normalize_access_code(c) is not null;

  if coalesce(array_length(v_codes, 1), 0) = 0 then
    return jsonb_build_object('ok', false, 'reason', 'INVALID', 'message', '没有可删除的卡密');
  end if;
  if array_length(v_codes, 1) > 200 then
    return jsonb_build_object('ok', false, 'reason', 'TOO_MANY', 'message', '一次最多删除 200 张卡密');
  end if;

  delete from public.access_cards
   where public.normalize_access_code(code) = any(v_codes);
  get diagnostics v_deleted = row_count;

  return jsonb_build_object('ok', true, 'deleted', v_deleted);
end;
$$;
revoke all on function public.admin_delete_access_cards(text[]) from public;
grant execute on function public.admin_delete_access_cards(text[]) to authenticated;

-- 刷新 PostgREST schema 缓存,让新函数立即可用
notify pgrst, 'reload schema';
