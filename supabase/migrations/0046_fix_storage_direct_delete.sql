-- ============================================================
-- 修复 Supabase 新版 Storage 保护：禁止 SQL 直删 storage.objects
--
-- 报错：Direct deletion from storage tables is not allowed.
--       Use the Storage API instead.
--
-- 影响：admin_delete_user / revoke_work_share /
--       admin_freeze_work_share 里原来的 delete from storage.objects
--       会在新版项目里直接抛错，导致“删除用户”“撤销分享”“冻结分享”失败。
--
-- 处理：保留全部数据库行清理与状态变更，移除 SQL 直删 storage.objects。
--       分享状态仍会变成 revoked，前端不再展示；头像/分享卡对象文件
--       如需回收，请到 Supabase Dashboard → Storage 用 API/界面删除。
--
-- 幂等，可重复执行。
-- ============================================================

create or replace function public.admin_delete_user(p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_email text;
  v_username text;
  v_role text;
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;

  select u.email, u.raw_user_meta_data ->> 'username', p.role
    into v_email, v_username, v_role
  from auth.users u
  left join public.profiles p on p.id = u.id
  where u.id = p_user_id;

  if v_role = 'admin' then
    raise exception 'cannot_modify_admin';
  end if;

  -- 墓碑：阻止同一邮箱/用户名重新注册。与 0030 保持一致。
  if v_email is not null then
    insert into public.removed_accounts(email, username, reason)
    values (v_email, v_username, 'deleted')
    on conflict (email) do update
      set username = excluded.username,
          reason = 'deleted',
          removed_at = now();
  end if;

  -- 审计必须在删除主体前写入：actor_email 还要从 auth.users 读取。
  insert into public.admin_audit_log (actor, actor_email, action, target, target_email, detail)
  values (
    auth.uid(),
    (select email::text from auth.users where id = auth.uid()),
    'user_delete',
    p_user_id,
    v_email,
    jsonb_build_object('username', v_username)
  );

  -- 1) 公开分享行：report 通过 share_id 外键级联，owner 映射随分享删除级联。
  --    注意：不再直删 storage.objects；对象文件如需回收请走 Storage API。
  delete from public.work_shares s
  using private.work_share_owners w
  where w.owner_id = p_user_id
    and s.id = w.share_id;

  -- 2) 留言线程：participant_id 没有外键，必须显式删除。
  delete from public.contact_messages
  where participant_id = p_user_id::text;

  delete from public.contact_participants
  where participant_id = p_user_id::text;

  -- 3) 原有主体删除：works -> profiles -> auth.users。
  delete from public.works where user_id = p_user_id;
  delete from public.profiles where id = p_user_id;
  delete from auth.users where id = p_user_id;
end;
$$;

revoke execute on function public.admin_delete_user(uuid) from public;
grant execute on function public.admin_delete_user(uuid) to authenticated;

comment on function public.admin_delete_user(uuid) is
  '管理员删除用户：清理分享/留言/works/profiles/auth.users；不直删 storage.objects，对象文件需走 Storage API。拒绝删除管理员。';


-- ============================================================
-- 分享撤销同样移除 SQL 直删对象，只改数据库状态。
-- ============================================================
create or replace function public.revoke_work_share(p_share_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_status text;
begin
  if v_uid is null then
    raise exception 'not_authenticated';
  end if;

  if not exists (
    select 1 from private.work_share_owners o
    where o.share_id = p_share_id and o.owner_id = v_uid
  ) then
    raise exception 'not_owner';
  end if;

  select s.status into v_status from public.work_shares s where s.id = p_share_id;
  if v_status is null then
    raise exception 'share_not_found';
  end if;
  if v_status = 'revoked' then
    return;
  end if;

  update public.work_shares
  set status = 'revoked',
      revoked_at = now(),
      updated_at = now()
  where id = p_share_id;

  -- 不再直删 storage.objects；状态已 revoked，前端不再展示。
end;
$$;

revoke execute on function public.revoke_work_share(uuid) from public, anon;
grant execute on function public.revoke_work_share(uuid) to authenticated;

comment on function public.revoke_work_share(uuid) is
  '撤销分享：将分享标记为 revoked；不直删 storage.objects，公开卡片对象需走 Storage API 回收。';


-- ============================================================
-- 管理员冻结分享同样移除 SQL 直删对象。
-- ============================================================
create or replace function public.admin_freeze_work_share(p_share_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := left(btrim(coalesce(p_reason, '')), 500);
begin
  if not public.is_admin() then
    raise exception 'not_authorized';
  end if;
  if v_reason = '' then
    raise exception 'reason_required';
  end if;

  update public.work_shares
  set status = 'revoked',
      revoked_at = coalesce(revoked_at, now()),
      updated_at = now()
  where id = p_share_id;

  if not found then
    raise exception 'share_not_found';
  end if;

  -- 不再直删 storage.objects；状态已 revoked，前端不再展示。
  insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
  values (p_share_id, auth.uid(), 'freeze', v_reason);
end;
$$;

revoke execute on function public.admin_freeze_work_share(uuid, text) from public, anon;
grant execute on function public.admin_freeze_work_share(uuid, text) to authenticated;

comment on function public.admin_freeze_work_share(uuid, text) is
  '管理员冻结分享：标记 revoked 并写审计；不直删 storage.objects，公开卡片对象需走 Storage API 回收。';

notify pgrst, 'reload schema';
