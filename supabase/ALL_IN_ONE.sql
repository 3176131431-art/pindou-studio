-- ============================================================================
-- 拼豆 Studio · Supabase 一键建库脚本（全部 44 个迁移按顺序合并）
--
-- 用法：Supabase 控制台 → 左侧 SQL Editor → New query → 粘贴本文件全部内容 → Run
-- 适用：全新空项目（一次性建库）。如果中途报错，把报错信息记下来即可定位到对应迁移段。
-- 特性：各段均为幂等设计（IF NOT EXISTS / IF EXISTS），重复执行不破坏数据。
-- ============================================================================


-- ==========================================================================
-- [01/44] 0001_init.sql
-- ==========================================================================

-- ============================================================
-- 拼豆 Studio 云端模板库初始化(在 Supabase SQL Editor 中一次性执行)
-- 表: templates / categories / profiles
-- 权限模型:
--   · templates / categories:匿名可读(游客浏览图库),仅 admin 可写
--   · profiles:本人可读自己,admin 可读全部
--   · 管理员身份:auth.users 注册后由 profiles.role = 'admin' 标记
-- ============================================================

-- ── 模板表(云端模板库,内置与自定义模板统一存放) ──────────────
create table if not exists public.templates (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  name_zh text,
  category text not null,
  difficulty text not null default 'easy',
  size integer not null,
  colors jsonb not null default '[]',
  pattern jsonb not null,
  source text not null default 'custom',      -- builtin | custom
  created_at timestamptz not null default now()
);

-- 同一来源下名称唯一(迁移/种子操作可幂等 upsert)
create unique index if not exists templates_source_name_key
  on public.templates (source, name);

-- ── 分类表(内置 + 管理员自定义) ──────────────────────────────
create table if not exists public.categories (
  id text primary key,
  label text not null,
  created_at timestamptz not null default now()
);

-- ── 用户角色表 ──────────────────────────────────────────────
create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  role text not null default 'user',           -- user | admin
  created_at timestamptz not null default now()
);

-- 新注册用户自动创建 profile(role 默认 user)
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  insert into public.profiles (id) values (new.id);
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();

-- ── 管理员判定函数(security definer 绕过 RLS,避免策略子查询递归) ──
-- 策略内禁止直接子查询 profiles(会触发 infinite recursion),统一走此函数。
create or replace function public.is_admin()
returns boolean
language sql
security definer
set search_path = public
stable
as $$
  select exists (
    select 1 from public.profiles where id = auth.uid() and role = 'admin'
  );
$$;

-- ── 行级安全(RLS) ───────────────────────────────────────────
alter table public.templates enable row level security;
alter table public.categories enable row level security;
alter table public.profiles enable row level security;

-- 模板:任何人可读(游客浏览图库)
drop policy if exists "templates_public_read" on public.templates;
create policy "templates_public_read"
  on public.templates for select
  using (true);

-- 模板:仅 admin 可写
drop policy if exists "templates_admin_write" on public.templates;
create policy "templates_admin_write"
  on public.templates for all
  using (public.is_admin())
  with check (public.is_admin());

-- 分类:任何人可读
drop policy if exists "categories_public_read" on public.categories;
create policy "categories_public_read"
  on public.categories for select
  using (true);

-- 分类:仅 admin 可写
drop policy if exists "categories_admin_write" on public.categories;
create policy "categories_admin_write"
  on public.categories for all
  using (public.is_admin())
  with check (public.is_admin());

-- profiles:本人可读自己,admin 可读全部
drop policy if exists "profiles_self_read" on public.profiles;
create policy "profiles_self_read"
  on public.profiles for select
  using (auth.uid() = id);

drop policy if exists "profiles_admin_read" on public.profiles;
create policy "profiles_admin_read"
  on public.profiles for select
  using (public.is_admin());

-- ── 管理员账号开通(注册并验证邮箱后执行,email 换成你的管理员邮箱) ──
-- 注意:trigger 只为新注册用户建 profiles 行,历史注册用户没有行时 UPDATE 命中 0 行且无提示,
-- 必须用 upsert 形式:
-- insert into public.profiles (id, role, updated_at)
--   select id, 'admin', now() from auth.users where email = 'admin@example.com' limit 1
--   on conflict (id) do update set role = 'admin';


-- ==========================================================================
-- [02/44] 0002_profiles_avatar.sql
-- ==========================================================================

-- ============================================================
-- 个人资料设置:profiles 增加昵称/头像字段 + 头像存储桶
-- 幂等,可重复执行
-- ============================================================

-- ── profiles 扩展字段 ────────────────────────────────────────
alter table public.profiles
  add column if not exists nickname text,
  add column if not exists avatar_url text;

-- ── 头像存储桶(公开读,本人读写) ──────────────────────────────
insert into storage.buckets (id, name, public)
values ('avatars', 'avatars', true)
on conflict (id) do nothing;

-- 公开读(头像展示)
drop policy if exists "avatars_public_read" on storage.objects;
create policy "avatars_public_read"
  on storage.objects for select
  using (bucket_id = 'avatars');

-- 本人可上传/更新/删除(bucket 内路径按 {userId}/ 组织)
drop policy if exists "avatars_insert_own" on storage.objects;
create policy "avatars_insert_own"
  on storage.objects for insert
  with check (
    bucket_id = 'avatars'
    and auth.uid()::text = (storage.foldername(name))[1]
  );

drop policy if exists "avatars_update_own" on storage.objects;
create policy "avatars_update_own"
  on storage.objects for update
  using (
    bucket_id = 'avatars'
    and auth.uid()::text = (storage.foldername(name))[1]
  );

drop policy if exists "avatars_delete_own" on storage.objects;
create policy "avatars_delete_own"
  on storage.objects for delete
  using (
    bucket_id = 'avatars'
    and auth.uid()::text = (storage.foldername(name))[1]
  );


-- ==========================================================================
-- [03/44] 0003_admin_users.sql
-- ==========================================================================

-- ============================================================
-- 用户管理面板:管理员查询注册用户列表与统计
-- 合规:仅返回平台运营管理所需的注册元数据(邮箱/昵称/角色/
--       验证状态/注册时间),不返回密码等任何敏感字段,
--       不做用户行为数据收集。
-- 安全:security definer 函数内部强制 is_admin() 校验,
--       非 admin 调用一律 raise exception。
-- ============================================================

-- ── 用户列表(搜索 + 分页) ──────────────────────────────────
-- 重跑安全:后续迁移(0008/0009/0010)改过此函数的返回列,create or replace 无法变更
-- 返回类型(42P13: cannot change return type),故先 drop 再建;末尾 grant 会重新授权。
drop function if exists public.admin_list_users(text, int, int);
create or replace function public.admin_list_users(
  search text default '',
  page int default 0,
  page_size int default 20
)
returns table (
  id uuid,
  email text,
  role text,
  nickname text,
  email_confirmed boolean,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  -- 分页上限保护,防止拖库
  page_size := least(greatest(page_size, 1), 100);
  page := greatest(page, 0);
  return query
    select u.id, u.email::text, p.role, p.nickname,
           (u.email_confirmed_at is not null) as email_confirmed,
           u.created_at
    from auth.users u
    left join public.profiles p on p.id = u.id
    where search = ''
       or u.email ilike '%' || search || '%'
       or coalesce(p.nickname, '') ilike '%' || search || '%'
    order by u.created_at desc
    limit page_size offset page * page_size;
end;
$$;

-- ── 用户统计(总数/验证/管理员/近30天) ────────────────────────
create or replace function public.admin_user_stats()
returns table (
  total bigint,
  verified bigint,
  unverified bigint,
  admins bigint,
  recent_30d bigint
)
language plpgsql
security definer
set search_path = public
as $$
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  return query
    select
      count(*)::bigint as total,
      count(*) filter (where u.email_confirmed_at is not null)::bigint as verified,
      count(*) filter (where u.email_confirmed_at is null)::bigint as unverified,
      count(p.id) filter (where p.role = 'admin')::bigint as admins,
      count(*) filter (where u.created_at > now() - interval '30 days')::bigint as recent_30d
    from auth.users u
    left join public.profiles p on p.id = u.id;
end;
$$;

-- 授权:authenticated 可调用(函数内部再做 admin 校验)
grant execute on function public.admin_list_users(text, int, int) to authenticated;
grant execute on function public.admin_user_stats() to authenticated;


-- ==========================================================================
-- [04/44] 0004_profiles_self_update.sql
-- ==========================================================================

-- ============================================================
-- 修复:profiles 缺少 UPDATE 策略,导致个人资料(昵称/头像)保存失败
-- 安全:with check 强制 role 与当前值一致 —— 用户无法篡改自己的
--       角色列(防自我提权为 admin);仅允许更新 nickname/avatar_url。
-- ============================================================

-- 读取当前用户角色的 security definer 函数(避免 with check 内
-- 子查询 profiles 触发 RLS 递归)
create or replace function public.profile_role()
returns text
language sql
security definer
set search_path = public
stable
as $$
  select role from public.profiles where id = auth.uid()
$$;

-- 本人可更新自己的资料,但 role 必须保持不变
drop policy if exists "profiles_self_update" on public.profiles;
create policy "profiles_self_update"
  on public.profiles for update
  using (auth.uid() = id)
  with check (
    auth.uid() = id
    and role = public.profile_role()
  );


-- ==========================================================================
-- [05/44] 0005_download_count.sql
-- ==========================================================================

-- ============================================================
-- 模板下载量统计:download_count 列 + 匿名可调用的递增函数
-- 游客与登录用户在图库中成功导出图纸均计数(任一格式)
-- 幂等,可重复执行
-- ============================================================

alter table public.templates
  add column if not exists download_count integer not null default 0;

-- security definer 递增:以函数所有者身份执行,绕过 RLS(匿名不可直接 UPDATE templates)
create or replace function public.increment_template_download(p_id uuid)
returns void
language sql
security definer
set search_path = public
as $$
  update public.templates
  set download_count = download_count + 1
  where id = p_id;
$$;

-- 授权匿名与登录用户调用
revoke execute on function public.increment_template_download(uuid) from public;
grant execute on function public.increment_template_download(uuid) to anon, authenticated;


-- ==========================================================================
-- [06/44] 0006_custom_accounts.sql
-- ==========================================================================

-- ============================================================
-- 自定义账号(用户名 + 安全密钥)支持
-- 方案:合成邮箱映射 —— 自定义账号以 `${username}@custom.local` 注册为
-- Supabase auth 用户,username 存于 raw_user_meta_data,登录时按用户名
-- 解析回合成邮箱。安全密钥哈希存 profiles.security_key_hash,用于找回密码。
-- 幂等,可重复执行
-- ============================================================

-- bcrypt 哈希(crypt/gen_salt)依赖 pgcrypto 扩展
create extension if not exists pgcrypto;

-- ── profiles 增加安全密钥哈希列 ─────────────────────────────
alter table public.profiles
  add column if not exists security_key_hash text;

-- ── 按用户名解析合成邮箱(登录用) ────────────────────────────
-- security definer:anon 无法直接读 auth.users
create or replace function public.resolve_auth_email(p_username text)
returns text
language sql
security definer
set search_path = public, extensions
as $$
  select email
  from auth.users
  where raw_user_meta_data->>'username' = p_username
  limit 1;
$$;
revoke execute on function public.resolve_auth_email(text) from public;
grant execute on function public.resolve_auth_email(text) to anon, authenticated;

-- ── 用户名是否已占用(注册校验) ──────────────────────────────
create or replace function public.username_exists(p_username text)
returns boolean
language sql
security definer
set search_path = public, extensions
as $$
  select exists(
    select 1 from auth.users
    where raw_user_meta_data->>'username' = p_username
  );
$$;
revoke execute on function public.username_exists(text) from public;
grant execute on function public.username_exists(text) to anon, authenticated;

-- ── 设置安全密钥哈希(注册时,需已登录会话) ──────────────────
create or replace function public.set_security_key(p_security_key text)
returns void
language sql
security definer
set search_path = public, extensions
as $$
  update public.profiles
  set security_key_hash = crypt(p_security_key, gen_salt('bf'))
  where id = auth.uid();
$$;
revoke execute on function public.set_security_key(text) from public;
grant execute on function public.set_security_key(text) to authenticated;

-- ── 自定义账号找回密码:用户名 + 安全密钥校验后重置密码 ───────
create or replace function public.reset_password_custom(
  p_username text,
  p_security_key text,
  p_new_password text
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_user_id uuid;
  v_key_hash text;
begin
  select id into v_user_id
  from auth.users
  where raw_user_meta_data->>'username' = p_username
  limit 1;
  if v_user_id is null then
    raise exception 'user_not_found';
  end if;

  select security_key_hash into v_key_hash
  from public.profiles where id = v_user_id;
  if v_key_hash is null or v_key_hash = '' or v_key_hash <> crypt(p_security_key, v_key_hash) then
    raise exception 'invalid_security_key';
  end if;

  update auth.users
  set encrypted_password = crypt(p_new_password, gen_salt('bf')),
      updated_at = now()
  where id = v_user_id;
end;
$$;
revoke execute on function public.reset_password_custom(text, text, text) from public;
grant execute on function public.reset_password_custom(text, text, text) to anon, authenticated;


-- ==========================================================================
-- [07/44] 0007_template_palette.sql
-- ==========================================================================

-- ============================================================
-- 模板所属拼豆品牌色卡持久化:palette_id 列
-- 幂等,可重复执行
-- ============================================================

alter table public.templates
  add column if not exists palette_id text not null default 'perler';


-- ==========================================================================
-- [08/44] 0008_admin_users_nickname_lastlogin.sql
-- ==========================================================================

-- ============================================================
-- 用户仪表盘修复与增强:
--   1. 昵称不显示:此前仅取 profiles.nickname,历史/邮箱 OTP 用户该列可能
--      为 NULL(昵称在注册后另行 update,或存于 auth.users 元数据),
--      现改为 coalesce(profiles.nickname, raw_user_meta_data->>'nickname')。
--   2. 最近登录:暴露 auth.users.last_sign_in_at(GoTrue 每次登录自动维护),
--      仪表盘展示最近一次登录在线时间戳。
-- 说明:admin_list_users 返回列结构变更,create or replace 无法修改函数
--       返回类型,必须先 drop 再重建(否则旧签名残留导致新列不生效)。
-- 合规不变:security definer 内强制 is_admin() 校验,仅返回注册元数据。
-- 幂等,可重复执行。
-- ============================================================

drop function if exists public.admin_list_users(text, int, int);

create function public.admin_list_users(
  search text default '',
  page int default 0,
  page_size int default 20
)
returns table (
  id uuid,
  email text,
  role text,
  nickname text,
  email_confirmed boolean,
  created_at timestamptz,
  last_sign_in_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  -- 分页上限保护,防止拖库
  page_size := least(greatest(page_size, 1), 100);
  page := greatest(page, 0);
  return query
    select u.id, u.email::text, p.role,
           -- 昵称回退:profiles 空则取 auth 元数据(自定义账号/历史用户)
           coalesce(nullif(p.nickname, ''), u.raw_user_meta_data->>'nickname') as nickname,
           (u.email_confirmed_at is not null) as email_confirmed,
           u.created_at,
           u.last_sign_in_at
    from auth.users u
    left join public.profiles p on p.id = u.id
    where search = ''
       or u.email ilike '%' || search || '%'
       or coalesce(p.nickname, u.raw_user_meta_data->>'nickname', '') ilike '%' || search || '%'
    order by u.created_at desc
    limit page_size offset page * page_size;
end;
$$;

-- 授权:authenticated 可调用(函数内部再做 admin 校验)
grant execute on function public.admin_list_users(text, int, int) to authenticated;


-- ==========================================================================
-- [09/44] 0009_admin_list_users_register_method.sql
-- ==========================================================================

-- ============================================================
-- 用户仪表盘:区分注册方式(邮箱注册 vs 自定义账号)
--   自定义账号以合成邮箱 `${username}@custom.local` 注册,username 存于
--   raw_user_meta_data(见 0006_custom_accounts.sql);邮箱 OTP 注册
--   (sendOtp)不写入 username。故 raw_user_meta_data->>'username'
--   IS NOT NULL 即可判定为自定义账号。
-- 说明:admin_list_users 返回列结构变更,create or replace 无法修改返回类型,
--       先 drop 再重建(与 0008 相同模式)。
-- 合规不变:security definer 内强制 is_admin() 校验,仅返回注册元数据。
-- 幂等,可重复执行。
-- ============================================================

drop function if exists public.admin_list_users(text, int, int);

create function public.admin_list_users(
  search text default '',
  page int default 0,
  page_size int default 20
)
returns table (
  id uuid,
  email text,
  role text,
  nickname text,
  email_confirmed boolean,
  created_at timestamptz,
  last_sign_in_at timestamptz,
  is_custom boolean
)
language plpgsql
security definer
set search_path = public
as $$
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  -- 分页上限保护,防止拖库
  page_size := least(greatest(page_size, 1), 100);
  page := greatest(page, 0);
  return query
    select u.id, u.email::text, p.role,
           -- 昵称回退:profiles 空则取 auth 元数据(自定义账号/历史用户)
           coalesce(nullif(p.nickname, ''), u.raw_user_meta_data->>'nickname') as nickname,
           (u.email_confirmed_at is not null) as email_confirmed,
           u.created_at,
           u.last_sign_in_at,
           -- 注册方式:自定义账号写入 username 元数据,邮箱注册没有
           (u.raw_user_meta_data->>'username' is not null) as is_custom
    from auth.users u
    left join public.profiles p on p.id = u.id
    where search = ''
       or u.email ilike '%' || search || '%'
       or coalesce(p.nickname, u.raw_user_meta_data->>'nickname', '') ilike '%' || search || '%'
    order by u.created_at desc
    limit page_size offset page * page_size;
end;
$$;

-- 授权:authenticated 可调用(函数内部再做 admin 校验)
grant execute on function public.admin_list_users(text, int, int) to authenticated;

-- ============================================================
-- 内置模板种子(幂等):确保空云库也有内置模板。
-- 数据来自 src/data/templates.js + 各 locale 模板名;
-- (source, name) 唯一,ON CONFLICT DO NOTHING 支持重复执行。
-- 注意:部分图案含未列入 colors 数组的颜色(源码固有),colors 仅作提示。
-- ============================================================
insert into public.templates (name, name_zh, category, difficulty, size, colors, pattern, source, palette_id)
values
  ('Bear', '小熊', 'animal', 'easy', 29, '["#8D6E63","#A1887F","#795548"]', '[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null],[null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#A1887F",null,null,null,null,null,null,null,null,null,"#A1887F","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null],[null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#A1887F",null,null,null,null,null,null,null,null,null,"#A1887F","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null],[null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#A1887F",null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,"#A1887F","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null],[null,null,null,null,null,null,"#A1887F","#A1887F","#A1887F","#A1887F","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#A1887F","#A1887F","#A1887F","#A1887F",null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#000000","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#000000","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#795548","#795548","#795548","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]]', 'builtin', 'perler'),
  ('Strawberry', '草莓', 'food', 'easy', 29, '["#E53935","#4CAF50","#FFEB3B"]', '[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50",null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,"#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#FFEB3B","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#FFEB3B","#E53935","#E53935","#E53935","#E53935","#E53935","#FFEB3B","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#FFEB3B","#E53935",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#FFEB3B","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#FFEB3B","#E53935","#E53935","#E53935","#E53935","#E53935","#FFEB3B","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#FFEB3B","#E53935","#E53935","#FFEB3B","#E53935","#E53935",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#FFEB3B","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]]', 'builtin', 'perler'),
  ('Heart', '爱心', 'icon', 'easy', 29, '["#E53935","#FF8A80"]', '[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935",null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80",null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80",null,null,"#FF8A80","#FF8A80","#FF8A80","#FF8A80","#FF8A80",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]]', 'builtin', 'perler'),
  ('Pikachu', '皮卡丘', 'animal', 'hard', 29, '["#FDD835","#000000","#E53935"]', '[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#000000",null,null,null,null,null,null,null,null,null,null,null,"#000000",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#FDD835",null,null,null,null,null,null,null,null,null,null,null,"#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FDD835",null,null,null,null,null,null,null,null,null,null,null,null,null,"#FDD835",null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#000000","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#000000","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#E53935","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#E53935","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#000000","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#000000","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]]', 'builtin', 'perler'),
  ('Christmas Tree', '圣诞树', 'holiday', 'medium', 29, '["#32CD32","#E53935","#FDD835"]', '[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,"#FDD835",null,"#FDD835",null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#32CD32","#32CD32","#FDD835","#32CD32","#32CD32",null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,"#32CD32","#32CD32","#FDD835","#32CD32","#FDD835","#32CD32","#32CD32",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32",null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#32CD32","#32CD32","#32CD32","#E53935","#32CD32","#32CD32","#32CD32","#E53935","#32CD32","#32CD32","#32CD32",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,"#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32",null,null,null,null,null,null,null],[null,null,null,null,null,null,"#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22",null,null,null,null,null,null],[null,null,null,null,null,"#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22",null,null,null,null,null],[null,null,null,null,"#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#E53935","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#E53935","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22",null,null,null,null],[null,null,null,"#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22",null,null,null],[null,null,"#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22","#228B22",null,null],[null,"#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32",null],["#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32"],["#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#E53935","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#E53935","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32"],["#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32"],["#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32","#32CD32"],[null,null,null,null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]]', 'builtin', 'perler'),
  ('Unicorn', '独角兽', 'animal', 'hard', 29, '["#F06292","#BA68C8","#FDD835"]', '[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,"#FDD835",null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835",null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#FDD835","#FDD835","#FDD835",null,null,null,null,null,"#F06292","#BA68C8","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,"#FDD835","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F06292","#BA68C8","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F06292","#BA68C8","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F06292","#BA68C8","#FDD835",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F06292","#BA68C8","#F8F8F8",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#BA68C8","#F8F8F8","#F8F8F8","#F8F8F8","#BA68C8","#F06292","#BA68C8","#F8F8F8",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#F8F8F8","#F06292","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F06292","#F8F8F8","#F8F8F8",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8",null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,"#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8","#F8F8F8",null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]]', 'builtin', 'perler'),
  ('Burger', '汉堡', 'food', 'medium', 29, '["#FFB74D","#8D6E63","#4CAF50","#E53935"]', '[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null,null,null],[null,null,null,null,null,"#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50",null,null,null,null,null],[null,null,null,null,null,"#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50",null,null,null,null,null],[null,null,null,null,null,"#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50",null,null,null,null,null],[null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null],[null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null],[null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null],[null,null,null,null,null,null,"#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63","#8D6E63",null,null,null,null,null,null],[null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null],[null,null,null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null],[null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,"#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D","#FFB74D",null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]]', 'builtin', 'perler'),
  ('Rainbow', '彩虹', 'icon', 'easy', 29, '["#E53935","#FF9800","#FDD835","#4CAF50","#1976D2"]', '[[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2","#1976D2",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50","#4CAF50",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835","#FDD835",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800","#FF9800",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,"#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935","#E53935",null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null],[null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null,null]]', 'builtin', 'perler')on conflict (source, name) do nothing;


-- ==========================================================================
-- [10/44] 0010_admin_user_moderation.sql
-- ==========================================================================

-- ============================================================
-- 用户管理:删除 / 锁定(封禁)站内违规用户
--   - 管理员自身拥有最高权限:所有操作拒绝作用于 admin 账号
--   - 删除:从 works/profiles/auth.users 级联移除,写墓碑(removed_accounts)
--     供登录时给出"因违反条款/不当行为被封禁删除"的明确提示
--   - 锁定:设置 auth.users.banned_until,冻结登录与使用权限,不删数据库行
--   - user_account_status:登录门禁查询,返回 'banned' | 'deleted' | 'none'
-- 幂等,可重复执行。
-- ============================================================

-- ── 被删除账号墓碑表(登录时提示用) ────────────────────────
create table if not exists public.removed_accounts (
  email text primary key,
  username text,
  reason text not null default 'violation',
  removed_at timestamptz not null default now()
);
alter table public.removed_accounts enable row level security;
drop policy if exists "removed_accounts_admin_all" on public.removed_accounts;
create policy "removed_accounts_admin_all"
  on public.removed_accounts for all
  using (public.is_admin()) with check (public.is_admin());

-- ── 登录门禁状态:解析邮箱/用户名 → banned | deleted | none ──
-- 重跑安全:0011 把返回类型改成了 table(status, frozen_days),create or replace 无法变更
-- 返回类型(42P13),故先 drop 再建;末尾 grant 会重新授权。
drop function if exists public.user_account_status(text, text);
create or replace function public.user_account_status(p_email text default null, p_username text default null)
returns text
language plpgsql security definer stable
set search_path = public
as $$
declare
  v_email text;
  v_uid uuid;
begin
  if p_email is null and p_username is not null then
    select email into v_email from auth.users
      where raw_user_meta_data->>'username' = lower(p_username) limit 1;
    if v_email is null then
      -- 已删除的自定义账号:resolve 不到,查墓碑
      if exists(select 1 from public.removed_accounts where username = lower(p_username)) then
        return 'deleted';
      end if;
      return 'none';
    end if;
  else
    v_email := p_email;
  end if;

  if v_email is null then return 'none'; end if;

  if exists(select 1 from public.removed_accounts where email = v_email) then
    return 'deleted';
  end if;

  select id into v_uid from auth.users where email = v_email limit 1;
  if v_uid is not null and exists(
    select 1 from auth.users
    where id = v_uid and banned_until is not null and banned_until > now()
  ) then
    return 'banned';
  end if;
  return 'none';
end;
$$;
revoke execute on function public.user_account_status(text, text) from public;
grant execute on function public.user_account_status(text, text) to anon, authenticated;

-- ── 删除用户(级联 + 墓碑) ────────────────────────────────
create or replace function public.admin_delete_user(p_user_id uuid)
returns void
language plpgsql security definer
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
  select u.email, u.raw_user_meta_data->>'username', p.role
    into v_email, v_username, v_role
  from auth.users u left join public.profiles p on p.id = u.id
  where u.id = p_user_id;
  if v_role = 'admin' then
    raise exception 'cannot_modify_admin';
  end if;
  if v_email is not null then
    insert into public.removed_accounts(email, username, reason)
    values (v_email, v_username, 'deleted')
    on conflict (email) do update
      set username = excluded.username, reason = 'deleted', removed_at = now();
  end if;
  delete from public.works where user_id = p_user_id;
  delete from public.profiles where id = p_user_id;
  delete from auth.users where id = p_user_id;
end;
$$;
revoke execute on function public.admin_delete_user(uuid) from public;
grant execute on function public.admin_delete_user(uuid) to authenticated;

-- ── 锁定用户(冻结登录,banned_until 设为远期,不删数据库行) ──
create or replace function public.admin_lock_user(p_user_id uuid)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  v_role text;
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  select p.role into v_role from public.profiles p where p.id = p_user_id;
  if v_role = 'admin' then
    raise exception 'cannot_modify_admin';
  end if;
  update auth.users set banned_until = now() + interval '100 years' where id = p_user_id;
end;
$$;
revoke execute on function public.admin_lock_user(uuid) from public;
grant execute on function public.admin_lock_user(uuid) to authenticated;

-- ── 解锁用户(清除 banned_until) ─────────────────────────
create or replace function public.admin_unlock_user(p_user_id uuid)
returns void
language plpgsql security definer
set search_path = public
as $$
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  update auth.users set banned_until = null where id = p_user_id;
end;
$$;
revoke execute on function public.admin_unlock_user(uuid) from public;
grant execute on function public.admin_unlock_user(uuid) to authenticated;

-- ── admin_list_users 增加 banned 列(锁定状态展示) ────────
drop function if exists public.admin_list_users(text, int, int);
create function public.admin_list_users(
  search text default '',
  page int default 0,
  page_size int default 20
)
returns table (
  id uuid,
  email text,
  role text,
  nickname text,
  email_confirmed boolean,
  created_at timestamptz,
  last_sign_in_at timestamptz,
  is_custom boolean,
  banned boolean
)
language plpgsql security definer
set search_path = public
as $$
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  page_size := least(greatest(page_size, 1), 100);
  page := greatest(page, 0);
  return query
    select u.id, u.email::text, p.role,
           coalesce(nullif(p.nickname, ''), u.raw_user_meta_data->>'nickname') as nickname,
           (u.email_confirmed_at is not null) as email_confirmed,
           u.created_at,
           u.last_sign_in_at,
           (u.raw_user_meta_data->>'username' is not null) as is_custom,
           (u.banned_until is not null and u.banned_until > now()) as banned
    from auth.users u
    left join public.profiles p on p.id = u.id
    where search = ''
       or u.email ilike '%' || search || '%'
       or coalesce(p.nickname, u.raw_user_meta_data->>'nickname', '') ilike '%' || search || '%'
    order by u.created_at desc
    limit page_size offset page * page_size;
end;
$$;
grant execute on function public.admin_list_users(text, int, int) to authenticated;


-- ==========================================================================
-- [11/44] 0011_lock_7days_frozen_status.sql
-- ==========================================================================

-- ============================================================
-- 冻结细化:锁定 7 天 + 登录门禁返回剩余冻结天数
--   - 冻结(banned_until)改为 7 天:到期自动解冻,无需管理员手动解锁
--   - user_account_status 返回 (status, frozen_days):前端 toast 可告知冻结限期
-- 幂等,可重复执行。
-- ============================================================

-- ── 锁定:7 天到期自动解冻 ────────────────────────────────
create or replace function public.admin_lock_user(p_user_id uuid)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  v_role text;
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  select p.role into v_role from public.profiles p where p.id = p_user_id;
  if v_role = 'admin' then
    raise exception 'cannot_modify_admin';
  end if;
  update auth.users set banned_until = now() + interval '7 days' where id = p_user_id;
end;
$$;

-- ── 登录门禁:返回 (status, frozen_days) ──────────────────
drop function if exists public.user_account_status(text, text);
create function public.user_account_status(p_email text default null, p_username text default null)
returns table (status text, frozen_days int)
language plpgsql security definer stable
set search_path = public
as $$
declare
  v_email text;
  v_until timestamptz;
begin
  if p_email is null and p_username is not null then
    select email into v_email from auth.users
      where raw_user_meta_data->>'username' = lower(p_username) limit 1;
    if v_email is null then
      if exists(select 1 from public.removed_accounts where username = lower(p_username)) then
        return query select 'deleted'::text, null::int;
        return;
      end if;
      return query select 'none'::text, null::int;
      return;
    end if;
  else
    v_email := p_email;
  end if;

  if v_email is null then
    return query select 'none'::text, null::int;
    return;
  end if;

  if exists(select 1 from public.removed_accounts where email = v_email) then
    return query select 'deleted'::text, null::int;
    return;
  end if;

  select banned_until into v_until from auth.users where email = v_email limit 1;
  if v_until is not null and v_until > now() then
    return query select 'banned'::text, greatest(1, ceil(extract(day from (v_until - now()))))::int;
    return;
  end if;

  return query select 'none'::text, null::int;
end;
$$;
revoke execute on function public.user_account_status(text, text) from public;
grant execute on function public.user_account_status(text, text) to anon, authenticated;

-- ============================================================
-- Realtime:将后台仪表盘关注的表加入 supabase_realtime 发布,
-- 使 postgres_changes 订阅在新注册/模板增删改时即时触发(幂等)。
-- ============================================================
do $$
begin
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='templates') then
    alter publication supabase_realtime add table public.templates;
  end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='categories') then
    alter publication supabase_realtime add table public.categories;
  end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='profiles') then
    alter publication supabase_realtime add table public.profiles;
  end if;
end $$;


-- ==========================================================================
-- [12/44] 0012_registration_notifications.sql
-- ==========================================================================

-- ============================================================
-- 新用户注册通知(入库):每次新用户创建(邮箱 / 用户名)自动写一条注册记录,
-- 管理员在后台「用户管理」页直接查看。不做任何发信,不触碰 163 邮箱。
--   · 触发器在 auth.users AFTER INSERT 时写入(与 handle_new_user 触发器并存互不干扰)
--   · 邮箱注册的昵称在注册时通过 sendOtp(email, true, { nickname }) 写入
--     auth.users.raw_user_meta_data;用户名注册的昵称本就写入 raw_user_meta_data
--   · RLS:仅管理员可读;读取走 security definer RPC + is_admin 校验
-- 幂等,可重复执行。
-- ============================================================

-- ── 注册记录表 ────────────────────────────────────────────────
create table if not exists public.registration_notifications (
  id bigint generated always as identity primary key,
  user_id uuid references auth.users (id) on delete cascade,
  email text,
  nickname text,
  method text not null default 'email',   -- email | username
  created_at timestamptz not null default now()
);

create index if not exists registration_notifications_created_at_idx
  on public.registration_notifications (created_at desc);

-- ── 触发器:新用户创建即入库 ───────────────────────────────────
create or replace function public.record_registration()
returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  insert into public.registration_notifications (user_id, email, nickname, method)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data ->> 'nickname', null),
    case when new.raw_user_meta_data ? 'username' then 'username' else 'email' end
  );
  return new;
end;
$$;

drop trigger if exists on_auth_user_registration on auth.users;
create trigger on_auth_user_registration
  after insert on auth.users
  for each row execute procedure public.record_registration();

-- ── 行级安全:仅管理员可读 ────────────────────────────────────
alter table public.registration_notifications enable row level security;

drop policy if exists "registration_notifications_admin_read" on public.registration_notifications;
create policy "registration_notifications_admin_read"
  on public.registration_notifications for select
  using (public.is_admin());

-- ── 读取最近注册(security definer + is_admin 校验) ───────────
create or replace function public.admin_list_registrations(p_limit int default 20)
returns table (id bigint, email text, nickname text, method text, created_at timestamptz)
language plpgsql security definer stable
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'not authorized';
  end if;
  return query
    select r.id, r.email, r.nickname, r.method, r.created_at
    from public.registration_notifications r
    order by r.created_at desc
    limit least(greatest(p_limit, 1), 200);
end;
$$;

revoke execute on function public.admin_list_registrations(int) from public;
grant execute on function public.admin_list_registrations(int) to authenticated;


-- ==========================================================================
-- [13/44] 0013_contact_messages.sql
-- ==========================================================================

-- ============================================================
-- 「联系我们」留言表:站点访客/用户通过「联系我们」聊天弹层提交的消息。
--   · 写入仅走 Edge Function contact-us(service_role,先做 Cloudflare Turnstile
--     service 端校验再入库);表中不授予 anon/authenticated 直接 insert 权限,
--     避免绕开人机验证。anon/authenticated 只能作为「被管理员」读取。
--   · 邮箱选填:未填为 null(前端发送时提示无法通过邮件收到回复)。
-- 幂等,可重复执行。
-- ============================================================

-- ── 留言表 ──────────────────────────────────────────────────
create table if not exists public.contact_messages (
  id bigint generated always as identity primary key,
  email text,
  message text not null,
  created_at timestamptz not null default now()
);

create index if not exists contact_messages_created_at_idx
  on public.contact_messages (created_at desc);

-- ── 行级安全:无普通写入口,仅管理员可读 ───────────────────────
alter table public.contact_messages enable row level security;

drop policy if exists "contact_messages_admin_read" on public.contact_messages;
create policy "contact_messages_admin_read"
  on public.contact_messages for select
  using (public.is_admin());

-- ── 读取留言(security definer + is_admin 校验) ───────────────
-- 重跑安全:0014 把返回列改成了 participant_id/author,create or replace 无法变更
-- 返回类型(42P13),故先 drop 再建;末尾 grant 会重新授权。
drop function if exists public.admin_list_contact_messages(int);
create or replace function public.admin_list_contact_messages(p_limit int default 30)
returns table (id bigint, email text, message text, created_at timestamptz)
language plpgsql security definer stable
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'not authorized';
  end if;
  return query
    select c.id, c.email, c.message, c.created_at
    from public.contact_messages c
    order by c.created_at desc
    limit least(greatest(p_limit, 1), 200);
end;
$$;

revoke execute on function public.admin_list_contact_messages(int) from public;
grant execute on function public.admin_list_contact_messages(int) to authenticated;


-- ==========================================================================
-- [14/44] 0014_contact_threads.sql
-- ==========================================================================

-- ============================================================
-- 「联系我们」升级为线程式 IM:一条留言 = 一个参与者(participant_id)的一段对话。
--   · contact_messages 增加 participant_id(登录用户 id 或访客 localStorage UUID)与
--     author('user' | 'admin');用户消息 author='user',管理员回复 author='admin'
--   · 访客凭 participant_id 拉取自己的线程(RPC get_contact_thread,按时间正序),
--     因此重新打开弹层可见历史消息与管理员回复
--   · 管理员回复:admin_reply_contact(security definer + is_admin)补一条 author='admin'
--   · 重写 admin_list_contact_messages(补 participant_id/author 列;不能改返回类型,
--     先 drop 再 create)
-- 幂等,可重复执行。
-- ============================================================

-- ── 线程列 ──────────────────────────────────────────────────
alter table public.contact_messages
  add column if not exists participant_id text,
  add column if not exists author text not null default 'user';

create index if not exists contact_messages_participant_idx
  on public.contact_messages (participant_id, created_at desc);

-- ── 管理员列表:补 participant_id/author(旧签名不允许改返回类型,先 drop) ──
drop function if exists public.admin_list_contact_messages(int);
create function public.admin_list_contact_messages(p_limit int default 30)
returns table (id bigint, participant_id text, email text, author text, message text, created_at timestamptz)
language plpgsql security definer stable
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'not authorized';
  end if;
  return query
    select c.id, c.participant_id, c.email, c.author, c.message, c.created_at
    from public.contact_messages c
    order by c.created_at desc
    limit least(greatest(p_limit, 1), 200);
end;
$$;
revoke execute on function public.admin_list_contact_messages(int) from public;
grant execute on function public.admin_list_contact_messages(int) to authenticated;

-- ── 拉取本人线程(能力即凭证:凭 participant_id,正序聊天流;管理员亦可拉任意线程) ──
create or replace function public.get_contact_thread(p_participant_id text, p_limit int default 60)
returns table (id bigint, author text, message text, created_at timestamptz)
language plpgsql security definer stable
set search_path = public
as $$
begin
  if p_participant_id is null or p_participant_id = '' then
    raise exception 'invalid_participant';
  end if;
  -- IDOR 修复:已认证用户只能读取自己的线程(auth.uid() = participant_id)
  -- 匿名访客(auth.uid() 为 null)保持原有行为
  if auth.uid() is not null and p_participant_id::uuid != auth.uid() then
    raise exception 'not authorized';
  end if;
  return query
    select c.id, c.author, c.message, c.created_at
    from public.contact_messages c
    where c.participant_id = p_participant_id
    order by c.created_at asc
    limit least(greatest(p_limit, 1), 100);
end;
$$;
revoke execute on function public.get_contact_thread(text, int) from public;
grant execute on function public.get_contact_thread(text, int) to anon, authenticated;

-- ── 管理员回复(补一条 author='admin',挂在同一 participant 线程下) ──
create or replace function public.admin_reply_contact(p_participant_id text, p_message text)
returns bigint
language plpgsql security definer
set search_path = public
as $$
declare
  v_id bigint;
  v_email text;
  v_msg text := nullif(trim(p_message), '');
begin
  if not public.is_admin() then
    raise exception 'not authorized';
  end if;
  if v_msg is null or length(v_msg) > 2000 then
    raise exception 'invalid_message';
  end if;
  if p_participant_id is null or p_participant_id = '' then
    raise exception 'invalid_participant';
  end if;
  select email into v_email
    from public.contact_messages
    where participant_id = p_participant_id
    order by created_at desc
    limit 1;
  insert into public.contact_messages (participant_id, email, message, author)
  values (p_participant_id, v_email, v_msg, 'admin')
  returning id into v_id;
  return v_id;
end;
$$;
revoke execute on function public.admin_reply_contact(text, text) from public;
grant execute on function public.admin_reply_contact(text, text) to authenticated;


-- ==========================================================================
-- [15/44] 0015_contact_verified_session.sql
-- ==========================================================================

-- ============================================================
-- 「联系我们」会话级人机验证 + 限流:
--   · Turnstile token 一次性,消费后即失效。为避免「每发一条就重新验证」,
--     改为「会话级信任」:首条消息带有效 token → 服务端记录 verified_at;
--     信任窗口(24h)内的后续消息免 token,由服务端按 participant 限流兜底。
--   · submit_contact_message 为 SECURITY DEFINER,仅 service_role 可执行
--     (Edge Function 用 secret key 调用);anon/authenticated 无权直接调用,
--     无法绕过 Turnstile(前端拿不到 verified_now=true 的能力)。
-- 幂等,可重复执行。
-- ============================================================

-- ── 参与者验证/限流状态(仅 service_role 经 SECURITY DEFINER 触达) ──
create table if not exists public.contact_participants (
  participant_id text primary key,
  verified_at timestamptz,                       -- 最近一次真实 Turnstile 验证通过时间
  window_start timestamptz not null default now(),-- 限流窗口起点
  window_count integer not null default 0,        -- 窗口内消息计数
  last_message_at timestamptz                     -- 最近发消息时间(防突发)
);

alter table public.contact_participants enable row level security;
-- 不设任何 anon/authenticated 策略:仅 service_role(绕过 RLS)可读写

-- ── 原子提交:限流 + 人机验证门禁 + 入库 ────────────────────────
-- p_verified_now:Edge Function 刚用有效 token 过了 siteverify 则为 true
-- 返回:'ok' | 'captcha_required' | 'rate_limited'
create or replace function public.submit_contact_message(
  p_participant_id text,
  p_email text,
  p_message text,
  p_verified_now boolean
)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_rec public.contact_participants%rowtype;
  v_now timestamptz := now();
  v_trust_window interval := interval '24 hours';  -- 验证信任窗口
  v_rate_window interval := interval '1 hour';     -- 限流窗口
  v_rate_max integer := 30;                        -- 每窗口每 participant 上限
  v_min_gap interval := interval '2 seconds';      -- 防突发最小间隔
  v_msg text := nullif(trim(p_message), '');
  v_is_verified boolean;
begin
  if p_participant_id is null or p_participant_id = '' then
    raise exception 'invalid_participant';
  end if;
  if v_msg is null or length(v_msg) > 2000 then
    raise exception 'invalid_message';
  end if;

  select * into v_rec from public.contact_participants
    where participant_id = p_participant_id for update;

  -- 验证判定:刚验证通过 OR 信任窗口内曾验证通过
  v_is_verified := p_verified_now
    or (v_rec.verified_at is not null and v_rec.verified_at > v_now - v_trust_window);
  if not v_is_verified then
    return 'captcha_required';
  end if;

  -- 防突发:距上条消息过近
  if v_rec.last_message_at is not null and v_rec.last_message_at > v_now - v_min_gap then
    return 'rate_limited';
  end if;

  if v_rec.participant_id is null then
    -- 新 participant
    insert into public.contact_participants
      (participant_id, verified_at, window_start, window_count, last_message_at)
    values (p_participant_id,
            case when p_verified_now then v_now else null end,
            v_now, 1, v_now);
  else
    -- 限流窗口过期则重置
    if v_rec.window_start < v_now - v_rate_window then
      v_rec.window_start := v_now;
      v_rec.window_count := 0;
    end if;
    if v_rec.window_count >= v_rate_max then
      return 'rate_limited';
    end if;
    update public.contact_participants
      set verified_at = case when p_verified_now then v_now else verified_at end,
          window_start = v_rec.window_start,
          window_count = v_rec.window_count + 1,
          last_message_at = v_now
      where participant_id = p_participant_id;
  end if;

  insert into public.contact_messages (participant_id, email, message, author)
  values (p_participant_id, p_email, v_msg, 'user');

  return 'ok';
end;
$$;

revoke execute on function public.submit_contact_message(text, text, text, boolean) from public;
revoke execute on function public.submit_contact_message(text, text, text, boolean) from anon, authenticated;
grant execute on function public.submit_contact_message(text, text, text, boolean) to service_role;


-- ==========================================================================
-- [16/44] 0016_contact_unique_nicknames.sql
-- ==========================================================================

-- ============================================================
-- 游客唯一昵称:为每位访客持久化分配「独一无二」的社交风昵称。
--   · 昵称在 contact_participants.nickname 持久化,首次需要时分配并全局唯一检查
--   · 注册用户返回 profiles.nickname(站内昵称);游客返回分配的唯一昵称
--   · anon_nickname_gen():形容词+名词+4位数字 → 20×20×9000 = 360万候选;
--     分配时 exists 检查是否已被占用,确保全局唯一(配合唯一索引双保险)
--   · submit_contact_message 新参与者入库时自动分配昵称,后续消息沿用
-- 幂等,可重复执行。
-- ============================================================

-- ── 昵称列 + 全局唯一(仅游客昵称,非空时唯一) ────────────────
alter table public.contact_participants
  add column if not exists nickname text;

create unique index if not exists contact_participants_nickname_key
  on public.contact_participants (nickname)
  where nickname is not null;

-- ── 生成候选昵称(形容词 + 的 + 名词 + 4位随机数) ─────────────
create or replace function public.anon_nickname_gen()
returns text
language plpgsql volatile
set search_path = public
as $$
declare
  v_adj text[] := array['快乐','元气','机智','暖暖','闪光','悠闲','手作','像素','缤纷','灵动','俏皮','温柔','酷炫','软萌','清爽','神秘','好奇','勇敢','梦幻','热情'];
  v_noun text[] := array['拼豆师','小豆丁','豆豆侠','像素手','手作者','豆工','拼客','豆芽','小匠人','手绘师','豆豆星','拼织客','色块君','图纸师','珠珠侠','小贝珠','胶珠手','点点匠','豆花糖','方块客'];
  v_num text;
begin
  v_num := floor(random() * 9000 + 1000)::text;
  return v_adj[1 + floor(random() * cardinality(v_adj))] || '的'
      || v_noun[1 + floor(random() * cardinality(v_noun))] || v_num;
end;
$$;

-- ── 确保参与者有唯一展示昵称:注册用户→profiles 昵称;游客→分配唯一昵称 ──
create or replace function public.ensure_contact_nickname(p_participant_id text)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_profile_nick text;
  v_nick text;
begin
  if p_participant_id is null or p_participant_id = '' then
    return null;
  end if;

  -- 注册用户:返回站内昵称(不占用游客昵称空间)
  begin
    select nickname into v_profile_nick from public.profiles
      where id = p_participant_id::uuid and nickname is not null;
    if v_profile_nick is not null then
      return v_profile_nick;
    end if;
  exception when invalid_text_representation then
    null; -- 非 uuid(游客 id),继续走游客昵称
  end;

  -- 已分配:返回现有昵称
  select nickname into v_nick from public.contact_participants
    where participant_id = p_participant_id;
  if v_nick is not null then
    return v_nick;
  end if;

  -- 未分配:生成一个全局未被占用的昵称并持久化(唯一索引兜底,冲突则换一个)
  loop
    v_nick := public.anon_nickname_gen();
    insert into public.contact_participants (participant_id, nickname)
    values (p_participant_id, v_nick)
    on conflict (participant_id) do nothing;
    exit when exists (
      select 1 from public.contact_participants where participant_id = p_participant_id and nickname = v_nick
    );
  end loop;
  return v_nick;
end;
$$;

revoke execute on function public.ensure_contact_nickname(text) from public, anon;
grant execute on function public.ensure_contact_nickname(text) to authenticated, service_role;

-- ── submit_contact_message:新参与者入库时分配唯一昵称 ────────────
create or replace function public.submit_contact_message(
  p_participant_id text,
  p_email text,
  p_message text,
  p_verified_now boolean
)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_rec public.contact_participants%rowtype;
  v_now timestamptz := now();
  v_trust_window interval := interval '24 hours';
  v_rate_window interval := interval '1 hour';
  v_rate_max integer := 30;
  v_min_gap interval := interval '2 seconds';
  v_msg text := nullif(trim(p_message), '');
  v_is_verified boolean;
  v_nick text;
begin
  if p_participant_id is null or p_participant_id = '' then
    raise exception 'invalid_participant';
  end if;
  if v_msg is null or length(v_msg) > 2000 then
    raise exception 'invalid_message';
  end if;

  select * into v_rec from public.contact_participants
    where participant_id = p_participant_id for update;

  v_is_verified := p_verified_now
    or (v_rec.verified_at is not null and v_rec.verified_at > v_now - v_trust_window);
  if not v_is_verified then
    return 'captcha_required';
  end if;

  if v_rec.last_message_at is not null and v_rec.last_message_at > v_now - v_min_gap then
    return 'rate_limited';
  end if;

  if v_rec.participant_id is null then
    -- 新参与者:先确保唯一昵称(会创建行),再补全限流/验证字段
    v_nick := public.ensure_contact_nickname(p_participant_id);
    insert into public.contact_participants
      (participant_id, nickname, verified_at, window_start, window_count, last_message_at)
    values (p_participant_id, v_nick,
            case when p_verified_now then v_now else null end,
            v_now, 1, v_now)
    on conflict (participant_id) do update
      set verified_at = excluded.verified_at,
          window_start = excluded.window_start,
          window_count = excluded.window_count,
          last_message_at = excluded.last_message_at;
  else
    if v_rec.window_start < v_now - v_rate_window then
      v_rec.window_start := v_now;
      v_rec.window_count := 0;
    end if;
    if v_rec.window_count >= v_rate_max then
      return 'rate_limited';
    end if;
    update public.contact_participants
      set verified_at = case when p_verified_now then v_now else verified_at end,
          window_start = v_rec.window_start,
          window_count = v_rec.window_count + 1,
          last_message_at = v_now
      where participant_id = p_participant_id;
  end if;

  insert into public.contact_messages (participant_id, email, message, author)
  values (p_participant_id, p_email, v_msg, 'user');

  return 'ok';
end;
$$;

revoke execute on function public.submit_contact_message(text, text, text, boolean) from public;
revoke execute on function public.submit_contact_message(text, text, text, boolean) from anon, authenticated;
grant execute on function public.submit_contact_message(text, text, text, boolean) to service_role;


-- ==========================================================================
-- [17/44] 0017_works.sql
-- ==========================================================================

-- ============================================================
-- 拼豆 Studio 作品云端同步(在 Supabase SQL Editor 中一次性执行,幂等可重跑)
-- 表: works(用户私有作品,RLS:仅本人可读写)
-- 权限模型:
--   · 每个用户只读写自己的 works(user_id = auth.uid())
--   · 游客不可见/不可写 —— 登录后作品从本机一次性同步到云端
-- 版本号必须唯一:本文件原为 0002_works.sql,与 0002_profiles_avatar.sql 撞版本,
--   `supabase db push` 写 supabase_migrations.schema_migrations 时主键冲突
--   (SQLSTATE 23505),故重编号为 0017(迁移顺序无所谓,SQL 本身幂等)。
-- ============================================================

-- ── 作品表(云端同步,跨设备) ──────────────────────────────
create table if not exists public.works (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  name text not null,
  canvas_data jsonb not null,
  grid_size integer not null,
  grid_width integer,
  grid_height integer,
  palette_id text not null default 'perler',
  saved_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists works_user_id_idx on public.works (user_id);

-- 迁移幂等:同用户下 (saved_at, name) 唯一 —— 登录时一次性合并本地作品,
-- 重复执行不产生重复(与 useSavedWorks 的 savedAt+name 去重键对应)
create unique index if not exists works_user_savedat_name_key
  on public.works (user_id, saved_at, name);

-- ── 行级安全(RLS):仅本人可读写 ─────────────────────────────
alter table public.works enable row level security;

drop policy if exists "works_own_all" on public.works;
create policy "works_own_all"
  on public.works for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);


-- ==========================================================================
-- [18/44] 0018_admin_overview.sql
-- ==========================================================================

-- ============================================================
-- 管理概览(/admin/dashboard)聚合数据源:一次调用返回后台首页所需的
-- 用户增长、14 天注册趋势、留言待办统计。
--
-- 为什么不复用 admin_user_stats / admin_list_users 在客户端拼装:
--   · 7 日活跃、冻结账号、用户名账号等口径需要遍历全部用户,而
--     admin_list_users 单页上限 100 条 —— 用户超过一页时客户端统计
--     会把「首页采样」当成全量,数字静默失真;
--   · 逐个 RPC 拼装要发 3~4 个请求,概览页首屏延迟与失败面都更大。
-- 安全:security definer + is_admin() 内部校验;只返回聚合计数、
--       日期序列与留言摘要(participant_id/正文/时间),不含密码等敏感字段。
-- 幂等,可重复执行。
-- ============================================================

create or replace function public.admin_overview()
returns jsonb
language plpgsql
security definer
stable
set search_path = public
as $$
declare
  v_users jsonb;
  v_regs jsonb;
  v_contact jsonb;
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;

  -- ── 用户口径 ──────────────────────────────────────────────
  select jsonb_build_object(
    'total', count(*),
    'verified', count(*) filter (where u.email_confirmed_at is not null),
    'unverified', count(*) filter (where u.email_confirmed_at is null),
    'admins', count(*) filter (where p.role = 'admin'),
    'new7d', count(*) filter (where u.created_at > now() - interval '7 days'),
    'new30d', count(*) filter (where u.created_at > now() - interval '30 days'),
    'active7d', count(*) filter (where u.last_sign_in_at > now() - interval '7 days'),
    'neverSignedIn', count(*) filter (where u.last_sign_in_at is null),
    'banned', count(*) filter (where u.banned_until is not null and u.banned_until > now()),
    'usernameAccounts', count(*) filter (where u.raw_user_meta_data ? 'username')
  )
  into v_users
  from auth.users u
  left join public.profiles p on p.id = u.id;

  -- ── 近 14 天注册趋势(逐日补零,按注册方式拆分) ────────────
  select coalesce(
           jsonb_agg(
             jsonb_build_object(
               'date', to_char(d.day, 'YYYY-MM-DD'),
               'email', coalesce(c.email_cnt, 0),
               'username', coalesce(c.username_cnt, 0)
             )
             order by d.day
           ),
           '[]'::jsonb
         )
  into v_regs
  from generate_series(
         (current_date - interval '13 days')::date,
         current_date,
         interval '1 day'
       ) as d(day)
  left join (
    select r.created_at::date as day,
           count(*) filter (where r.method = 'email') as email_cnt,
           count(*) filter (where r.method = 'username') as username_cnt
    from public.registration_notifications r
    where r.created_at >= (current_date - interval '13 days')
    group by 1
  ) c on c.day = d.day::date;

  -- ── 留言待办(一条线程 = 一个 participant_id) ───────────────
  -- pending:每个线程最后一条消息来自用户 → 尚未回复
  select jsonb_build_object(
    'threads', (
      select count(distinct cm.participant_id)
      from public.contact_messages cm
      where cm.participant_id is not null
    ),
    'messages', (select count(*) from public.contact_messages),
    'lastAt', (select max(cm.created_at) from public.contact_messages cm),
    'pending', (
      select count(*)
      from (
        select distinct on (cm.participant_id) cm.author
        from public.contact_messages cm
        where cm.participant_id is not null
        order by cm.participant_id, cm.created_at desc
      ) t
      where t.author = 'user'
    ),
    'pendingList', (
      select coalesce(
               jsonb_agg(
                 jsonb_build_object(
                   'participantId', t.participant_id,
                   'email', t.email,
                   'message', t.message,
                   'createdAt', t.created_at
                 )
                 order by t.created_at desc
               ),
               '[]'::jsonb
             )
      from (
        select cm.participant_id, cm.email, cm.message, cm.created_at, cm.author,
               row_number() over (
                 partition by cm.participant_id order by cm.created_at desc
               ) as rn
        from public.contact_messages cm
        where cm.participant_id is not null
      ) t
      where t.rn = 1 and t.author = 'user'
      limit 8
    )
  )
  into v_contact;

  return jsonb_build_object(
    'users', v_users,
    'registrations', v_regs,
    'contact', v_contact,
    'generatedAt', now()
  );
end;
$$;

revoke execute on function public.admin_overview() from public;
grant execute on function public.admin_overview() to authenticated;


-- ==========================================================================
-- [19/44] 0019_admin_hardening.sql
-- ==========================================================================

-- ============================================================
-- 后台访问的第二道独立判据 + 安全审计(2026-10-03)
--
-- 背景:此前「是否管理员」只由 profiles.role='admin' 单点决定 —— 任何能改动该列
-- 的路径(未来某个 RPC 疏漏、误操作 SQL、凭据泄漏)都会直接等于拿到管理员权限。
-- 本迁移增加三层,均为「只增不减」的收紧,不改变正常管理员的日常操作:
--   ① admin_allowlist:管理员白名单。is_admin() 改为「角色为 admin 且在白名单内」,
--      白名单表无任何 anon/authenticated 策略 → 客户端永远无法写入,只能由
--      service_role(SQL / Edge Function)维护。
--   ② security_settings.admin_require_mfa:管理员是否强制两步验证(aal2)。
--      默认 false,在你完成 TOTP 绑定后置为 true 即可**服务端强制**每次后台访问
--      都必须是已通过第二因子的会话;未开 MFA 时切换不影响使用。
--   ③ admin_audit_log:角色变更、白名单增删由触发器在服务端落库(客户端无法伪造),
--      便于事后发现「有人拿到了管理员」。
--
-- 播种:白名单在迁移内从当前 profiles.role='admin' 快照生成 → 不会把现有管理员锁在门外。
-- 恢复:万一白名单被清空导致进不去,用 service_role 执行
--       select public.admin_grant_by_email('你的邮箱');
-- 幂等,可重复执行。
-- ============================================================

-- ── ① 管理员白名单 ────────────────────────────────────────────
create table if not exists public.admin_allowlist (
  user_id uuid primary key references auth.users (id) on delete cascade,
  email text,                                   -- 冗余保存便于运维辨识(以 user_id 为准)
  note text,
  created_at timestamptz not null default now()
);

alter table public.admin_allowlist enable row level security;
-- 不设任何策略:仅 service_role 可读写(RLS 默认拒绝 anon/authenticated)

-- 从当前管理员快照播种(已存在则跳过)
insert into public.admin_allowlist (user_id, email, note)
select p.id, u.email::text, 'seeded from profiles.role=admin'
from public.profiles p
join auth.users u on u.id = p.id
where p.role = 'admin'
on conflict (user_id) do nothing;

-- ── ② 安全设置(单行表) ───────────────────────────────────────
create table if not exists public.security_settings (
  id boolean primary key default true check (id),                 -- 仅允许一行
  admin_require_mfa boolean not null default false,               -- 是否要求管理员 aal2
  updated_at timestamptz not null default now()
);

alter table public.security_settings enable row level security;
-- 同样不设策略:仅 service_role 可读写

insert into public.security_settings (id) values (true) on conflict (id) do nothing;

-- ── ③ 安全审计日志 ────────────────────────────────────────────
create table if not exists public.admin_audit_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  actor uuid,                                   -- 触发者(auth.uid();SQL/service_role 为 null)
  actor_email text,
  action text not null,                         -- role_grant | role_revoke | allowlist_add | allowlist_remove
  target uuid,
  target_email text,
  detail jsonb
);

create index if not exists admin_audit_log_at_idx on public.admin_audit_log (at desc);

alter table public.admin_audit_log enable row level security;
-- 不设策略:客户端不可读写;管理员经 admin_list_audit() RPC 读取

-- 角色变更 → 审计
create or replace function public.admin_audit_role_change()
returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  v_actor_email text;
begin
  if tg_op = 'UPDATE' and coalesce(new.role, '') is not distinct from coalesce(old.role, '') then
    return new;                                  -- 角色未变,不记录
  end if;

  select email::text into v_actor_email from auth.users where id = auth.uid();

  insert into public.admin_audit_log (actor, actor_email, action, target, target_email, detail)
  select auth.uid(),
         v_actor_email,
         case when new.role = 'admin' then 'role_grant' else 'role_revoke' end,
         new.id,
         u.email::text,
         jsonb_build_object('from', old.role, 'to', new.role)
  from (select 1) x
  left join auth.users u on u.id = new.id;

  return new;
end;
$$;

drop trigger if exists on_profile_role_change on public.profiles;
create trigger on_profile_role_change
  after update on public.profiles
  for each row execute procedure public.admin_audit_role_change();

-- 白名单增删 → 审计
create or replace function public.admin_audit_allowlist_change()
returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  v_actor_email text;
begin
  select email::text into v_actor_email from auth.users where id = auth.uid();

  insert into public.admin_audit_log (actor, actor_email, action, target, target_email, detail)
  values (
    auth.uid(),
    v_actor_email,
    case when tg_op = 'INSERT' then 'allowlist_add' else 'allowlist_remove' end,
    coalesce(new.user_id, old.user_id),
    coalesce(new.email, old.email),
    jsonb_build_object('note', coalesce(new.note, old.note))
  );
  return coalesce(new, old);
end;
$$;

drop trigger if exists on_allowlist_change on public.admin_allowlist;
create trigger on_allowlist_change
  after insert or delete on public.admin_allowlist
  for each row execute procedure public.admin_audit_allowlist_change();

-- ── is_admin():角色 + 白名单(+ 可选强制 aal2) ─────────────────
-- 收紧点:仅改 profiles.role 已不足以获得管理员权限,必须同时在白名单内。
create or replace function public.is_admin()
returns boolean
language sql
security definer
set search_path = public
stable
as $$
  select
    exists (
      select 1
      from public.profiles p
      join public.admin_allowlist a on a.user_id = p.id
      where p.id = auth.uid() and p.role = 'admin'
    )
    and (
      not coalesce((select s.admin_require_mfa from public.security_settings s limit 1), false)
      or coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    );
$$;

-- ── 运维助手:原子地授予/撤销管理员(SQL 与 Edge Function 专用) ──
create or replace function public.admin_grant_by_email(p_email text, p_note text default null)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  select id into v_id from auth.users where email = p_email limit 1;
  if v_id is null then
    return 'user_not_found';
  end if;
  insert into public.admin_allowlist (user_id, email, note)
    values (v_id, p_email, p_note)
    on conflict (user_id) do update set email = excluded.email, note = coalesce(excluded.note, public.admin_allowlist.note);
  update public.profiles set role = 'admin' where id = v_id;
  return 'granted';
end;
$$;

create or replace function public.admin_revoke_by_email(p_email text)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  select id into v_id from auth.users where email = p_email limit 1;
  if v_id is null then
    return 'user_not_found';
  end if;
  update public.profiles set role = 'user' where id = v_id;
  delete from public.admin_allowlist where user_id = v_id;
  return 'revoked';
end;
$$;

-- 仅 service_role 可执行(否则等于给了提权入口!)
revoke all on function public.admin_grant_by_email(text, text) from public, anon, authenticated;
revoke all on function public.admin_revoke_by_email(text) from public, anon, authenticated;
grant execute on function public.admin_grant_by_email(text, text) to service_role;
grant execute on function public.admin_revoke_by_email(text) to service_role;

-- 审计读取:管理员可读(security definer + is_admin 校验)
create or replace function public.admin_list_audit(p_limit int default 50)
returns table (id bigint, at timestamptz, actor_email text, action text, target_email text, detail jsonb)
language plpgsql security definer stable
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'not authorized';
  end if;
  return query
    select l.id, l.at, l.actor_email, l.action, l.target_email, l.detail
    from public.admin_audit_log l
    order by l.at desc
    limit least(greatest(p_limit, 1), 200);
end;
$$;

revoke all on function public.admin_list_audit(int) from public, anon;
grant execute on function public.admin_list_audit(int) to authenticated;


-- ==========================================================================
-- [20/44] 0020_admin_grant_email_case.sql
-- ==========================================================================

-- 0020: 管理员授予/撤销助手的邮箱匹配改为大小写不敏感。
-- GoTrue 注册时邮箱统一转小写,而 Postgres 的 = 区分大小写:
-- 用大写/混写邮箱调用会得到误导性的 user_not_found(fail-safe,无安全影响,纯运维体验)。
-- 函数体与 0019 一致,仅 select 条件改为 lower(email) = lower(p_email);
-- create or replace 幂等,可对已应用 0019 的库直接执行。

create or replace function public.admin_grant_by_email(p_email text, p_note text default null)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  select id into v_id from auth.users where lower(email) = lower(p_email) limit 1;
  if v_id is null then
    return 'user_not_found';
  end if;
  insert into public.admin_allowlist (user_id, email, note)
    values (v_id, p_email, p_note)
    on conflict (user_id) do update set email = excluded.email, note = coalesce(excluded.note, public.admin_allowlist.note);
  update public.profiles set role = 'admin' where id = v_id;
  return 'granted';
end;
$$;

create or replace function public.admin_revoke_by_email(p_email text)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  select id into v_id from auth.users where lower(email) = lower(p_email) limit 1;
  if v_id is null then
    return 'user_not_found';
  end if;
  update public.profiles set role = 'user' where id = v_id;
  delete from public.admin_allowlist where user_id = v_id;
  return 'revoked';
end;
$$;

-- 权限面与 0019 保持一致:仅 service_role 可执行(否则等于给了提权入口!)
revoke all on function public.admin_grant_by_email(text, text) from public, anon, authenticated;
revoke all on function public.admin_revoke_by_email(text) from public, anon, authenticated;
grant execute on function public.admin_grant_by_email(text, text) to service_role;
grant execute on function public.admin_revoke_by_email(text) to service_role;


-- ==========================================================================
-- [21/44] 0021_user_palettes_inventory.sql
-- ==========================================================================

-- ============================================================
-- 拼豆 Studio 个人色卡与豆子库存(在 Supabase SQL Editor 中执行,幂等可重跑)
-- 表:
--   user_palettes        个人色卡元数据(名称/品牌/系列/豆子直径)
--   user_palette_colors  个人色卡颜色(色号/名称/HEX/排序)
--   user_bead_inventory  库存记录(数量/状态;可关联个人颜色,也可记录内置色卡)
--
-- 权限模型(全部走 RLS,anon 没有任何策略 → 游客不可读写):
--   · 三张表都只允许本人读写(auth.uid() = user_id)
--   · 颜色行必须挂在本人色卡下(不能把别人的 palette_id 填进自己的颜色)
--   · 库存行若关联 palette_color_id,该颜色必须属于本人
--   · 内置色卡的库存用 palette_key('builtin:<paletteId>:<colorId>')记录,
--     palette_color_id 为 null —— 内置色卡不复制进公共表
--
-- 删除语义:删除个人色卡会级联删除其颜色与关联库存;
-- 已保存图纸的 canvasData 只存 HEX,不引用色卡行,因此不会被破坏。
-- ============================================================

-- ── 个人色卡 ────────────────────────────────────────────────
create table if not exists public.user_palettes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 60),
  brand_name text,
  series_name text,
  bead_size_mm numeric(4, 2) check (bead_size_mm is null or (bead_size_mm > 0 and bead_size_mm <= 20)),
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists user_palettes_user_id_idx on public.user_palettes (user_id);

-- ── 个人色卡颜色 ────────────────────────────────────────────
create table if not exists public.user_palette_colors (
  id uuid primary key default gen_random_uuid(),
  palette_id uuid not null references public.user_palettes (id) on delete cascade,
  -- 冗余 owner:RLS 直接判定,避免每次查询都 join 父表
  user_id uuid not null references auth.users (id) on delete cascade,
  code text not null check (char_length(btrim(code)) between 1 and 24),
  name text,
  -- 只接受大写 #RRGGBB;客户端写入前会规范化(见 personalPalette.normalizeHex)
  hex text not null check (hex ~ '^#[0-9A-F]{6}$'),
  notes text,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists user_palette_colors_palette_id_idx on public.user_palette_colors (palette_id);
create index if not exists user_palette_colors_user_id_idx on public.user_palette_colors (user_id);

-- 同一色卡内色号唯一(大小写不敏感):与客户端「重复色号」校验一致
create unique index if not exists user_palette_colors_palette_code_key
  on public.user_palette_colors (palette_id, lower(btrim(code)));

-- ── 库存 ────────────────────────────────────────────────────
create table if not exists public.user_bead_inventory (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  -- 个人色卡颜色;内置色卡库存为 null(用 palette_key 记录)
  palette_color_id uuid references public.user_palette_colors (id) on delete cascade,
  -- 稳定键:builtin:<paletteId>:<colorId> | user:<paletteId>:<colorId>
  palette_key text not null,
  -- null = 数量未知(只标记拥有),非负整数 = 已知数量
  quantity integer check (quantity is null or quantity >= 0),
  status text not null default 'owned' check (status in ('owned', 'low', 'out_of_stock')),
  notes text,
  updated_at timestamptz not null default now()
);

create index if not exists user_bead_inventory_user_id_idx on public.user_bead_inventory (user_id);
create unique index if not exists user_bead_inventory_user_key_key
  on public.user_bead_inventory (user_id, palette_key);

-- ── 一致性触发器(RLS 之外的防线)───────────────────────────
-- 颜色行的 user_id 必须与父色卡 owner 一致。
-- 触发器函数不用 security definer:以调用者身份执行,RLS 仍然生效;
-- 只有本人色卡能被看到,跨用户写入必然命中「不存在」分支。
create or replace function public.check_palette_color_owner()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if not exists (
    select 1
    from public.user_palettes p
    where p.id = new.palette_id
      and p.user_id = new.user_id
  ) then
    raise exception 'palette does not belong to the user';
  end if;
  return new;
end;
$$;

drop trigger if exists user_palette_colors_owner_check on public.user_palette_colors;
create trigger user_palette_colors_owner_check
  before insert or update on public.user_palette_colors
  for each row execute procedure public.check_palette_color_owner();

-- 库存行若引用个人颜色,该颜色必须属于同一用户。
create or replace function public.check_inventory_color_owner()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.palette_color_id is not null then
    if not exists (
      select 1
      from public.user_palette_colors c
      join public.user_palettes p on p.id = c.palette_id
      where c.id = new.palette_color_id
        and p.user_id = new.user_id
    ) then
      raise exception 'inventory color does not belong to the user';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists user_bead_inventory_color_owner on public.user_bead_inventory;
create trigger user_bead_inventory_color_owner
  before insert or update on public.user_bead_inventory
  for each row execute procedure public.check_inventory_color_owner();

-- ── 行级安全(RLS):仅本人可读写 ─────────────────────────────
alter table public.user_palettes enable row level security;
alter table public.user_palette_colors enable row level security;
alter table public.user_bead_inventory enable row level security;

drop policy if exists "user_palettes_own_all" on public.user_palettes;
create policy "user_palettes_own_all"
  on public.user_palettes for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- 颜色:本人所有 + 父色卡也必须属于本人(防止把别人的 palette_id 填进来)
drop policy if exists "user_palette_colors_own_all" on public.user_palette_colors;
create policy "user_palette_colors_own_all"
  on public.user_palette_colors for all
  using (auth.uid() = user_id)
  with check (
    auth.uid() = user_id
    and exists (
      select 1
      from public.user_palettes p
      where p.id = palette_id
        and p.user_id = auth.uid()
    )
  );

-- 库存:仅本人。关联颜色的归属由 check_inventory_color_owner 触发器保证。
drop policy if exists "user_bead_inventory_own_all" on public.user_bead_inventory;
create policy "user_bead_inventory_own_all"
  on public.user_bead_inventory for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- anon 没有任何策略 → 游客既读不到也写不了。
-- 管理员不默认读取用户私有库存(与 works 的隐私边界一致)。


-- ==========================================================================
-- [22/44] 0022_gallery_themes_collections.sql
-- ==========================================================================

-- ============================================================
-- 0022: 图库内容发现 —— 主题(themes)与合集(collections)
--
-- 在既有 templates / categories 之上增加「策展关系」,不复制图纸数据:
--   · gallery_themes          主题(封面、slug、多语言标题/简介、发布状态、排序)
--   · gallery_collections     合集(额外有策展说明)
--   · gallery_theme_templates / gallery_collection_templates  有序关联表
--
-- 权限模型(全部启用 RLS):
--   · 匿名/普通用户:只能 SELECT 已发布(status = 'published')的主题/合集,
--     以及它们关联的模板;草稿对公众不可见。
--   · 管理员:public.is_admin() 全权读写(与 templates/categories 同一判定函数)。
--   · 匿名/普通用户没有任何写策略 —— 前端 if (isAdmin) 只是界面控制,不是安全边界。
--
-- 幂等:create table/index if not exists + drop policy if exists,可重复执行。
-- ============================================================

-- ── 主题 ────────────────────────────────────────────────────
create table if not exists public.gallery_themes (
  id uuid primary key default gen_random_uuid(),
  slug text not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  title text not null check (char_length(btrim(title)) between 1 and 80),
  description text,
  cover_url text,
  status text not null default 'draft' check (status in ('draft', 'published')),
  is_featured boolean not null default false,
  sort_order integer not null default 0,
  -- 多语言字段:缺失时前端回退到 title/description(健康检查会提示缺失)
  title_en text,
  title_ja text,
  title_ko text,
  description_en text,
  description_ja text,
  description_ko text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- slug 唯一(大小写不敏感):URL /gallery/theme/:slug 的稳定标识
create unique index if not exists gallery_themes_slug_key
  on public.gallery_themes (lower(slug));
create index if not exists gallery_themes_status_sort_idx
  on public.gallery_themes (status, sort_order);

-- ── 合集 ────────────────────────────────────────────────────
create table if not exists public.gallery_collections (
  id uuid primary key default gen_random_uuid(),
  slug text not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  title text not null check (char_length(btrim(title)) between 1 and 80),
  description text,
  curation_note text,
  cover_url text,
  status text not null default 'draft' check (status in ('draft', 'published')),
  is_featured boolean not null default false,
  sort_order integer not null default 0,
  title_en text,
  title_ja text,
  title_ko text,
  description_en text,
  description_ja text,
  description_ko text,
  curation_note_en text,
  curation_note_ja text,
  curation_note_ko text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists gallery_collections_slug_key
  on public.gallery_collections (lower(slug));
create index if not exists gallery_collections_status_sort_idx
  on public.gallery_collections (status, sort_order);

-- ── 关联表(主键防重复,排序由管理员显式维护) ────────────────
create table if not exists public.gallery_theme_templates (
  theme_id uuid not null references public.gallery_themes (id) on delete cascade,
  template_id uuid not null references public.templates (id) on delete cascade,
  sort_order integer not null default 0,
  primary key (theme_id, template_id)
);
create index if not exists gallery_theme_templates_order_idx
  on public.gallery_theme_templates (theme_id, sort_order);

create table if not exists public.gallery_collection_templates (
  collection_id uuid not null references public.gallery_collections (id) on delete cascade,
  template_id uuid not null references public.templates (id) on delete cascade,
  sort_order integer not null default 0,
  primary key (collection_id, template_id)
);
create index if not exists gallery_collection_templates_order_idx
  on public.gallery_collection_templates (collection_id, sort_order);

-- ── 行级安全 ────────────────────────────────────────────────
alter table public.gallery_themes enable row level security;
alter table public.gallery_collections enable row level security;
alter table public.gallery_theme_templates enable row level security;
alter table public.gallery_collection_templates enable row level security;

-- 主题:公众只读已发布
drop policy if exists "gallery_themes_public_read" on public.gallery_themes;
create policy "gallery_themes_public_read"
  on public.gallery_themes for select
  using (status = 'published');

-- 主题:管理员全权(select 与写操作都走 is_admin)
drop policy if exists "gallery_themes_admin_all" on public.gallery_themes;
create policy "gallery_themes_admin_all"
  on public.gallery_themes for all
  using (public.is_admin())
  with check (public.is_admin());

-- 合集:公众只读已发布
drop policy if exists "gallery_collections_public_read" on public.gallery_collections;
create policy "gallery_collections_public_read"
  on public.gallery_collections for select
  using (status = 'published');

drop policy if exists "gallery_collections_admin_all" on public.gallery_collections;
create policy "gallery_collections_admin_all"
  on public.gallery_collections for all
  using (public.is_admin())
  with check (public.is_admin());

-- 关联表:只有父对象已发布时才公开可读(草稿的关联不会泄露内容组织)
drop policy if exists "gallery_theme_templates_public_read" on public.gallery_theme_templates;
create policy "gallery_theme_templates_public_read"
  on public.gallery_theme_templates for select
  using (exists (
    select 1 from public.gallery_themes t
    where t.id = theme_id and t.status = 'published'
  ));

drop policy if exists "gallery_theme_templates_admin_all" on public.gallery_theme_templates;
create policy "gallery_theme_templates_admin_all"
  on public.gallery_theme_templates for all
  using (public.is_admin())
  with check (public.is_admin());

drop policy if exists "gallery_collection_templates_public_read" on public.gallery_collection_templates;
create policy "gallery_collection_templates_public_read"
  on public.gallery_collection_templates for select
  using (exists (
    select 1 from public.gallery_collections c
    where c.id = collection_id and c.status = 'published'
  ));

drop policy if exists "gallery_collection_templates_admin_all" on public.gallery_collection_templates;
create policy "gallery_collection_templates_admin_all"
  on public.gallery_collection_templates for all
  using (public.is_admin())
  with check (public.is_admin());

-- ── 说明 ────────────────────────────────────────────────────
comment on table public.gallery_themes is
  '图库主题:策展维度,通过 gallery_theme_templates 关联既有 templates;公开仅已发布';
comment on table public.gallery_collections is
  '图库合集:管理员显式排序的策展集合;公开仅已发布';
comment on table public.gallery_theme_templates is
  '主题-模板关联;删除主题或模板级联清理,不复制 pattern 数据';
comment on table public.gallery_collection_templates is
  '合集-模板关联;sort_order 由管理员维护,不依赖 SQL 返回顺序';


-- ==========================================================================
-- [23/44] 0023_works_source_template.sql
-- ==========================================================================

-- ============================================================
-- 0023: 作品记录来源模板(图库复制溯源)
--
-- 从图库复制公共图纸生成个人作品时,记录来源模板 id:
--   · 内置模板 id 是数字,云端模板是 uuid —— 同一列必须容纳两种形态,
--     因此用 text 而不是 uuid + 外键(否则复制内置模板会直接违反外键);
--   · 删除源模板后,已有个人副本必须继续存在 —— 不设外键、不级联,
--     溯源信息失效时保留原值即可。
--
-- 幂等:add column if not exists。
-- RLS 无需改动:works 既有策略已按 user_id 隔离整行。
-- ============================================================

alter table public.works
  add column if not exists source_template_id text;

comment on column public.works.source_template_id is
  '复制来源的图库模板 id(内置为数字串、云端为 uuid);仅溯源用,不设外键';


-- ==========================================================================
-- [24/44] 0024_works_project_metadata.sql
-- ==========================================================================

-- ============================================================
-- 0024: 作品记录项目元数据(来源类别 + 项目 schema 版本 + 可见性)
--
-- 背景:项目模型(services/project)自 M1 起就带 schemaVersion / source.kind /
-- privacy.visibility,但这些字段此前**只存在于导出的 .pindou.json**,保存到
-- works 表后即丢失 —— 重新打开导入的图纸时无法区分「导入 / 图库复制 / 手绘」,
-- 也无法判断一行是哪个版本的模型写出来的。本迁移把它们落到可空列。
--
-- 设计约束(规格 06 §5「如果扩展 works」):
--   · 只新增可空列,不删除/重命名既有列,旧行无需回填;
--   · canvas_data / grid_size / palette_id 等既有列完全不动,老代码照常可读;
--   · RLS 不新增策略:works 既有 works_own_all 已按 auth.uid() = user_id 隔离整行,
--     新增列自动受同一策略保护 —— 私有作品不会因为多一列而变得可被他人读取;
--   · source_kind 用 check 约束收窄取值,数据库层拒绝白名单外的值
--     (客户端适配层已过滤,这里是第二道防线,防止未来旁路写入脏值);
--   · visibility 目前只有 'private' 一个合法值。加列不是为了让作品变公开 ——
--     公开内容走 templates / 图库策展表,个人 works 永远私有(规格 06 §2.7)。
--
-- 幂等:add column if not exists + drop constraint if exists + add constraint。
-- 重复执行安全。
-- ============================================================

alter table public.works
  add column if not exists source_kind text;

alter table public.works
  add column if not exists schema_version integer;

alter table public.works
  add column if not exists visibility text not null default 'private';

-- 来源类别白名单,与 src/services/project/projectModel.js 的 SOURCE_KINDS 一致。
-- 'legacy-work' 不作为存储值:它表示「读取时补的默认值」,不是真实来源。
alter table public.works
  drop constraint if exists works_source_kind_check;
alter table public.works
  add constraint works_source_kind_check
  check (
    source_kind is null
    or source_kind in ('blank', 'photo-quantized', 'chart-import', 'native-file', 'gallery-copy')
  );

-- 可见性目前只允许私有。将来若要支持发布,必须新增迁移并走复制/审核流程,
-- 不能直接把个人 works 行改成公开(规格 06 §5)。
alter table public.works
  drop constraint if exists works_visibility_check;
alter table public.works
  add constraint works_visibility_check
  check (visibility in ('private'));

comment on column public.works.source_kind is
  '图纸来源类别:blank/photo-quantized/chart-import/native-file/gallery-copy;null 表示历史行(按 legacy-work 读取)';
comment on column public.works.schema_version is
  '写入该行时使用的项目模型版本(projectModel.PROJECT_SCHEMA_VERSION);null 表示历史行';
comment on column public.works.visibility is
  '可见性,目前恒为 private;公开内容走 templates/策展表,个人 works 始终私有';


-- ==========================================================================
-- [25/44] 0025_user_palette_color_source.sql
-- ==========================================================================

-- ============================================================
-- 拼豆 Studio · 个人色卡颜色来源(幂等,可在 SQL Editor 重跑)
--
-- 规格 05 §2 P0:颜色记录需带「来源/置信度」——
--   factory   原厂色值(默认;从内置色卡复制来的颜色属于这一类)
--   measured  自己用色卡/取色器实测
--   estimated 凭屏幕或记忆估算
--
-- 只加一列,不改已有列、不新增表、不动 RLS:
-- 该列随 user_palette_colors 行走已有策略(auth.uid() = user_id)。
-- 旧行自动取默认值 'factory',旧客户端不读该列也不会报错。
-- ============================================================

alter table public.user_palette_colors
  add column if not exists source text not null default 'factory';

-- 约束单独添加:add column 里内联 check 在「列已存在」时不会补上,
-- 拆成独立的幂等块,保证重复执行后约束一定存在。
do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'user_palette_colors_source_check'
      and conrelid = 'public.user_palette_colors'::regclass
  ) then
    alter table public.user_palette_colors
      add constraint user_palette_colors_source_check
      check (source in ('factory', 'measured', 'estimated'));
  end if;
end
$$;


-- ==========================================================================
-- [26/44] 0026_gallery_home_sections.sql
-- ==========================================================================

-- ============================================================
-- 0026: 图库首页区块配置(gallery_home_sections)
--
-- 背景:0022 加了主题/合集,但首页区块的顺序、标题、数量、开关仍写死在前端。
-- 本表让管理员显式配置「首页展示哪些区块、按什么顺序、展示多少」。
--
-- 设计取舍:
--   · **不设外键**到 gallery_themes / gallery_collections:
--     被引用对象删除后配置行保留,由健康检查报告「引用了不存在的对象」,
--     而不是级联删掉运营配置(与 works.source_template_id 同一取舍)。
--   · **表为空 = 使用默认区块**:前端在无配置时回退到 精选/热门/最新/主题/合集,
--     保证未执行本迁移或管理员尚未配置时首页行为不变。
--   · kind='theme'|'collection' 时 source_id 必填;其余 kind 忽略 source_id。
--
-- 权限模型(与 0022 一致):
--   · 匿名/普通用户:只能 SELECT 已启用(is_enabled)的区块。
--   · 管理员:public.is_admin() 全权读写。
--   · 匿名/普通用户没有任何写策略 —— 前端 if (isAdmin) 只是界面控制。
--
-- 幂等:create table/index if not exists + drop policy if exists,可重复执行。
-- ============================================================

create table if not exists public.gallery_home_sections (
  id uuid primary key default gen_random_uuid(),
  -- featured=编辑精选(主题+合集合并) popular=热门 latest=最新
  -- themes=主题 rail collections=合集 rail
  -- theme/collection=单个对象独立成区块(需 source_id)
  kind text not null check (
    kind in ('featured', 'popular', 'latest', 'themes', 'collections', 'theme', 'collection')
  ),
  source_id uuid,
  -- 空 = 使用 i18n 默认标题;管理员可覆盖
  title text,
  subtitle text,
  limit_count integer not null default 12 check (limit_count between 1 and 50),
  is_enabled boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  -- theme/collection 必须有 source_id,其余 kind 不需要
  constraint gallery_home_sections_source_check check (
    (kind in ('theme', 'collection') and source_id is not null)
    or (kind not in ('theme', 'collection') and source_id is null)
  )
);

create index if not exists gallery_home_sections_order_idx
  on public.gallery_home_sections (is_enabled, sort_order);

-- ── 行级安全(RLS) ──────────────────────────────────────────
alter table public.gallery_home_sections enable row level security;

-- 匿名/普通用户:只能读启用中的区块;管理员读全部(后台需要看到禁用的)
drop policy if exists "gallery_home_sections_public_read" on public.gallery_home_sections;
create policy "gallery_home_sections_public_read"
  on public.gallery_home_sections for select
  using (is_enabled = true or public.is_admin());

-- 写:仅管理员
drop policy if exists "gallery_home_sections_admin_write" on public.gallery_home_sections;
create policy "gallery_home_sections_admin_write"
  on public.gallery_home_sections for all
  using (public.is_admin())
  with check (public.is_admin());


-- ==========================================================================
-- [27/44] 0027_gallery_theme_nesting.sql
-- ==========================================================================

-- ============================================================
-- 0027: 主题嵌套(子主题 / 主题下的合集)
--
-- 规格 02 §5 / 07 §3 允许「主题包含多个合集,也可以直接聚合图纸」,
-- 且主题页可展示「可选子主题/合集」。0022 只做了主题↔模板、合集↔模板,
-- 没有主题↔主题 / 主题↔合集的关系。本迁移补这两张表。
--
-- 设计取舍:
--   · **只做两层**:主题可以有子主题与合集,但子主题不能再有子主题。
--     用触发器阻止「把父主题设成自己的子主题」和「子主题再挂子主题」,
--     避免出现任意深度的环与 N+1 递归查询。
--   · **不设级联删除到父主题之外**:删主题会级联删它自己的子关系,
--     但不会删除被引用的子主题/合集本身(它们可能同时属于别处)。
--   · **公开可见性跟随父主题**:父主题未发布时,其子关系对匿名不可见。
--
-- 权限模型(与 0022 一致):
--   · 匿名/普通用户:只能 SELECT 父主题已发布的关系行。
--   · 管理员:public.is_admin() 全权读写。
--
-- 幂等:create table/index if not exists + drop policy if exists,可重复执行。
-- ============================================================

-- ── 主题 → 子主题 ──────────────────────────────────────────
create table if not exists public.gallery_theme_children (
  parent_id uuid not null references public.gallery_themes (id) on delete cascade,
  child_id uuid not null references public.gallery_themes (id) on delete cascade,
  sort_order integer not null default 0,
  primary key (parent_id, child_id),
  constraint gallery_theme_children_not_self check (parent_id <> child_id)
);
create index if not exists gallery_theme_children_order_idx
  on public.gallery_theme_children (parent_id, sort_order);

-- ── 主题 → 合集 ────────────────────────────────────────────
create table if not exists public.gallery_theme_collections (
  theme_id uuid not null references public.gallery_themes (id) on delete cascade,
  collection_id uuid not null references public.gallery_collections (id) on delete cascade,
  sort_order integer not null default 0,
  primary key (theme_id, collection_id)
);
create index if not exists gallery_theme_collections_order_idx
  on public.gallery_theme_collections (theme_id, sort_order);

-- ── 嵌套深度约束:子主题本身不能再有子主题 ──────────────────
-- 用触发器而不是 check 约束:check 不能跨行查询。
-- 函数不用 security definer:以调用者身份执行,RLS 仍然生效。
create or replace function public.check_theme_child_depth()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  -- 被挂为子主题的主题,自己不能已经有子主题(只允许两层)
  if exists (
    select 1 from public.gallery_theme_children
    where parent_id = new.child_id
  ) then
    raise exception 'nested theme depth exceeds 1 level';
  end if;
  -- 也不能把已经是别人子主题的主题当作父主题(反向同样只允许两层)
  if exists (
    select 1 from public.gallery_theme_children
    where child_id = new.parent_id
  ) then
    raise exception 'a child theme cannot have children';
  end if;
  return new;
end;
$$;

drop trigger if exists gallery_theme_children_depth on public.gallery_theme_children;
create trigger gallery_theme_children_depth
  before insert or update on public.gallery_theme_children
  for each row execute procedure public.check_theme_child_depth();

-- ── 行级安全 ────────────────────────────────────────────────
alter table public.gallery_theme_children enable row level security;
alter table public.gallery_theme_collections enable row level security;

-- 子主题关系:父主题已发布才公开可读(草稿的组织结构不泄露)
drop policy if exists "gallery_theme_children_public_read" on public.gallery_theme_children;
create policy "gallery_theme_children_public_read"
  on public.gallery_theme_children for select
  using (exists (
    select 1 from public.gallery_themes t
    where t.id = parent_id and t.status = 'published'
  ));

drop policy if exists "gallery_theme_children_admin_all" on public.gallery_theme_children;
create policy "gallery_theme_children_admin_all"
  on public.gallery_theme_children for all
  using (public.is_admin())
  with check (public.is_admin());

-- 主题→合集关系:同上
drop policy if exists "gallery_theme_collections_public_read" on public.gallery_theme_collections;
create policy "gallery_theme_collections_public_read"
  on public.gallery_theme_collections for select
  using (exists (
    select 1 from public.gallery_themes t
    where t.id = theme_id and t.status = 'published'
  ));

drop policy if exists "gallery_theme_collections_admin_all" on public.gallery_theme_collections;
create policy "gallery_theme_collections_admin_all"
  on public.gallery_theme_collections for all
  using (public.is_admin())
  with check (public.is_admin());

-- ── 说明 ────────────────────────────────────────────────────
comment on table public.gallery_theme_children is
  '主题→子主题(仅两层;触发器阻止更深嵌套与环)';
comment on table public.gallery_theme_collections is
  '主题→合集(主题页展示相关合集);删除主题或合集时级联清理关系';


-- ==========================================================================
-- [28/44] 0028_security_hardening.sql
-- ==========================================================================

-- ============================================================
-- 安全加固:收紧几处「授权面大于实际调用面」的 RPC,并修正两处
-- 依赖 NULL / MIME 语义的判断。
--
--   1. reset_password_custom:NULL 安全密钥会让 crypt() 返回 NULL,
--      PL/pgSQL 的 IF 把 NULL 当作非真,校验分支被整体跳过 ——
--      任何携带公钥 anon key 的访客都能重设他人密码。此处显式拒绝
--      NULL / 空密钥,并对新密码加上与服务端一致的 8 位下限。
--   2. ensure_contact_nickname:本身是 SECURITY DEFINER,却只授予
--      authenticated,函数体内不做任何归属/管理员判断,等于把
--      profiles.nickname 的 RLS 读限制绕开。拆成「内部实现 + 管理员
--      入口」两个函数:客户端只保留管理员入口,submit_contact_message
--      走内部实现。
--   3. admin_list_users / admin_user_stats:仍在默认的 PUBLIC EXECUTE
--      授权下,anon 可以调用(随后被 is_admin() 拒绝)。与其它管理
--      RPC 保持一致,撤销 PUBLIC 后仅授予 authenticated。
--   4. avatars 桶:未限制 MIME,且 SELECT 策略覆盖整个桶,使对象名
--      中的 {userId}/ 前缀成为可枚举的账号 UUID。限制 MIME 为图片,
--      并把 SELECT 收窄到本人目录;公开 URL 展示不经过 RLS,不受影响。
--
-- 幂等,可重复执行。
-- ============================================================

-- ── 1. 找回密码:显式拒绝 NULL / 空的安全密钥 ────────────────
create or replace function public.reset_password_custom(
  p_username text,
  p_security_key text,
  p_new_password text
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_user_id uuid;
  v_key_hash text;
begin
  -- crypt() 是 STRICT:密钥为 NULL 时比较结果整体为 NULL,
  -- 下面的 IF 不会进入,校验会被静默跳过。必须在比较之前拦下。
  if p_security_key is null or p_security_key = '' then
    raise exception 'invalid_security_key';
  end if;
  if p_new_password is null or length(p_new_password) < 8 then
    raise exception 'weak_password';
  end if;

  select id into v_user_id
  from auth.users
  where raw_user_meta_data->>'username' = p_username
  limit 1;
  if v_user_id is null then
    raise exception 'user_not_found';
  end if;

  select security_key_hash into v_key_hash
  from public.profiles where id = v_user_id;
  if v_key_hash is null or v_key_hash = '' or v_key_hash <> crypt(p_security_key, v_key_hash) then
    raise exception 'invalid_security_key';
  end if;

  update auth.users
  set encrypted_password = crypt(p_new_password, gen_salt('bf')),
      updated_at = now()
  where id = v_user_id;
end;
$$;
revoke execute on function public.reset_password_custom(text, text, text) from public;
grant execute on function public.reset_password_custom(text, text, text) to anon, authenticated;

-- ── 2. 昵称:内部实现 + 管理员入口 ────────────────────────────
-- 内部实现保留原有逻辑,但不向任何 API 角色授权;只有 SECURITY DEFINER
-- 的 submit_contact_message(以属主身份执行)可以调用。
create or replace function public.contact_nickname_internal(p_participant_id text)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_profile_nick text;
  v_nick text;
begin
  if p_participant_id is null or p_participant_id = '' then
    return null;
  end if;

  -- 注册用户:返回站内昵称(不占用游客昵称空间)
  begin
    select nickname into v_profile_nick from public.profiles
      where id = p_participant_id::uuid and nickname is not null;
    if v_profile_nick is not null then
      return v_profile_nick;
    end if;
  exception when invalid_text_representation then
    null; -- 非 uuid(游客 id),继续走游客昵称
  end;

  -- 已分配:返回现有昵称
  select nickname into v_nick from public.contact_participants
    where participant_id = p_participant_id;
  if v_nick is not null then
    return v_nick;
  end if;

  -- 未分配:生成一个全局未被占用的昵称并持久化(唯一索引兜底,冲突则换一个)
  loop
    v_nick := public.anon_nickname_gen();
    insert into public.contact_participants (participant_id, nickname)
    values (p_participant_id, v_nick)
    on conflict (participant_id) do nothing;
    exit when exists (
      select 1 from public.contact_participants where participant_id = p_participant_id and nickname = v_nick
    );
  end loop;
  return v_nick;
end;
$$;
revoke execute on function public.contact_nickname_internal(text) from public, anon, authenticated, service_role;

-- 管理员入口:仅站内管理员(且满足可选的 aal2 要求)可调用。
create or replace function public.ensure_contact_nickname(p_participant_id text)
returns text
language plpgsql security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
  return public.contact_nickname_internal(p_participant_id);
end;
$$;
revoke execute on function public.ensure_contact_nickname(text) from public, anon, service_role;
grant execute on function public.ensure_contact_nickname(text) to authenticated;

-- submit_contact_message 改调内部实现(其余逻辑与 0016 完全一致)
create or replace function public.submit_contact_message(
  p_participant_id text,
  p_email text,
  p_message text,
  p_verified_now boolean
)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_rec public.contact_participants%rowtype;
  v_now timestamptz := now();
  v_trust_window interval := interval '24 hours';
  v_rate_window interval := interval '1 hour';
  v_rate_max integer := 30;
  v_min_gap interval := interval '2 seconds';
  v_msg text := nullif(trim(p_message), '');
  v_is_verified boolean;
  v_nick text;
begin
  if p_participant_id is null or p_participant_id = '' then
    raise exception 'invalid_participant';
  end if;
  if v_msg is null or length(v_msg) > 2000 then
    raise exception 'invalid_message';
  end if;

  select * into v_rec from public.contact_participants
    where participant_id = p_participant_id for update;

  v_is_verified := p_verified_now
    or (v_rec.verified_at is not null and v_rec.verified_at > v_now - v_trust_window);
  if not v_is_verified then
    return 'captcha_required';
  end if;

  if v_rec.last_message_at is not null and v_rec.last_message_at > v_now - v_min_gap then
    return 'rate_limited';
  end if;

  if v_rec.participant_id is null then
    -- 新参与者:先确保唯一昵称(会创建行),再补全限流/验证字段
    v_nick := public.contact_nickname_internal(p_participant_id);
    insert into public.contact_participants
      (participant_id, nickname, verified_at, window_start, window_count, last_message_at)
    values (p_participant_id, v_nick,
            case when p_verified_now then v_now else null end,
            v_now, 1, v_now)
    on conflict (participant_id) do update
      set verified_at = excluded.verified_at,
          window_start = excluded.window_start,
          window_count = excluded.window_count,
          last_message_at = excluded.last_message_at;
  else
    if v_rec.window_start < v_now - v_rate_window then
      v_rec.window_start := v_now;
      v_rec.window_count := 0;
    end if;
    if v_rec.window_count >= v_rate_max then
      return 'rate_limited';
    end if;
    update public.contact_participants
      set verified_at = case when p_verified_now then v_now else verified_at end,
          window_start = v_rec.window_start,
          window_count = v_rec.window_count + 1,
          last_message_at = v_now
      where participant_id = p_participant_id;
  end if;

  insert into public.contact_messages (participant_id, email, message, author)
  values (p_participant_id, p_email, v_msg, 'user');

  return 'ok';
end;
$$;
revoke execute on function public.submit_contact_message(text, text, text, boolean) from public;
revoke execute on function public.submit_contact_message(text, text, text, boolean) from anon, authenticated;
grant execute on function public.submit_contact_message(text, text, text, boolean) to service_role;

-- ── 3. 管理 RPC:撤销默认的 PUBLIC EXECUTE ───────────────────
revoke execute on function public.admin_list_users(text, int, int) from public;
revoke execute on function public.admin_list_users(text, int, int) from anon;
grant execute on function public.admin_list_users(text, int, int) to authenticated;

revoke execute on function public.admin_user_stats() from public;
revoke execute on function public.admin_user_stats() from anon;
grant execute on function public.admin_user_stats() to authenticated;

-- ── 4. 头像桶:限制 MIME,SELECT 收窄到本人目录 ───────────────
update storage.buckets
set allowed_mime_types = array['image/webp', 'image/png', 'image/jpeg']
where id = 'avatars';

drop policy if exists "avatars_public_read" on storage.objects;
create policy "avatars_public_read"
  on storage.objects for select
  using (
    bucket_id = 'avatars'
    and auth.uid() is not null
    and auth.uid()::text = (storage.foldername(name))[1]
  );


-- ==========================================================================
-- [29/44] 0029_profile_write_scope.sql
-- ==========================================================================

-- ============================================================
-- 账号资料与安全密钥的写入面收紧:
--
--   1. profiles 列级授权:此前 authenticated 对整表持有 UPDATE,RLS 的
--      profiles_self_update 只拦「role 被改」—— 用户可以直接 UPDATE 自己的
--      security_key_hash(绕开 set_security_key 的语义)或 created_at。
--      改为列级授权:普通用户只能改 nickname / avatar_url,其余列
--      (role / created_at / security_key_hash / id)对 API 不可写。
--      SECURITY DEFINER 的管理 RPC 以表属主身份执行,不受影响。
--   2. set_security_key:此前接受任意值(含空串与 1 位密钥)。安全密钥是
--      用户名账号找回密码的唯一因子,过短的密钥等于没有。服务端加 6 位
--      下限,并把 bcrypt 成本显式提到 10(pgcrypto 默认 6)。
--   3. reset_password_custom:新密码哈希同样用 cost 10。
--      既有哈希仍按其内嵌成本校验,不需要迁移旧数据。
--
-- 幂等,可重复执行。
-- ============================================================

-- ── 1. profiles:收回表级 UPDATE,只放行昵称/头像两列 ────────
revoke update on public.profiles from anon, authenticated;
grant update (nickname, avatar_url) on public.profiles to authenticated;

-- ── 2. set_security_key:长度下限 + bcrypt cost 10 ──────────
create or replace function public.set_security_key(p_security_key text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  -- 找回密码的唯一因子不能是 1 位字符串;空值会让 crypt() 写入 NULL 哈希,
  -- 之后 reset_password_custom 直接按「未设置密钥」拒绝,找回通道整体失效。
  if p_security_key is null or length(p_security_key) < 6 then
    raise exception 'security_key_too_short';
  end if;

  update public.profiles
  set security_key_hash = crypt(p_security_key, gen_salt('bf', 10))
  where id = auth.uid();
end;
$$;
revoke execute on function public.set_security_key(text) from public;
grant execute on function public.set_security_key(text) to authenticated;

-- ── 3. reset_password_custom:新密码哈希 cost 10 ──
create or replace function public.reset_password_custom(
  p_username text,
  p_security_key text,
  p_new_password text
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_user_id uuid;
  v_key_hash text;
begin
  -- crypt() 是 STRICT:密钥为 NULL 时比较结果整体为 NULL,
  -- 下面的 IF 不会进入,校验会被静默跳过。必须在比较之前拦下。
  if p_security_key is null or p_security_key = '' then
    raise exception 'invalid_security_key';
  end if;
  if p_new_password is null or length(p_new_password) < 8 then
    raise exception 'weak_password';
  end if;

  select id into v_user_id
  from auth.users
  where raw_user_meta_data->>'username' = p_username
  limit 1;
  if v_user_id is null then
    raise exception 'user_not_found';
  end if;

  select security_key_hash into v_key_hash
  from public.profiles where id = v_user_id;
  if v_key_hash is null or v_key_hash = '' or v_key_hash <> crypt(p_security_key, v_key_hash) then
    raise exception 'invalid_security_key';
  end if;

  update auth.users
  set encrypted_password = crypt(p_new_password, gen_salt('bf', 10)),
      updated_at = now()
  where id = v_user_id;
end;
$$;
revoke execute on function public.reset_password_custom(text, text, text) from public;
grant execute on function public.reset_password_custom(text, text, text) to anon, authenticated;


-- ==========================================================================
-- [30/44] 0030_admin_moderation_audit.sql
-- ==========================================================================

-- ============================================================
-- 管理员用户管理操作补全审计与即时生效:
--
--   1. admin_audit_log 此前只覆盖「角色变更」与「白名单增删」(0019 触发器)。
--      删除 / 锁定 / 解锁用户这三个管理动作没有任何审计记录 —— 运营上是
--      最敏感的三个操作。改为在各 SECURITY DEFINER 函数内显式落审计行。
--   2. admin_lock_user 只设置 banned_until,拦不住**已经登录**的会话:
--      access token 在有效期内(默认 1 小时)照常读写。锁定时删除该用户的
--      refresh tokens / sessions,让既有会话立即失效,冻结真正即时生效。
--   3. 白名单审计触发器只挂了 insert or delete;admin_grant_by_email 的
--      ON CONFLICT DO UPDATE 路径(给已在白名单的用户换邮箱/备注)不会
--      触发任何审计。补上 UPDATE 分支。
--
-- 幂等,可重复执行。
-- ============================================================

-- ── 1. 锁定用户:7 天冻结 + 即时踢下线 + 审计 ────────────────
create or replace function public.admin_lock_user(p_user_id uuid)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  v_role text;
  v_email text;
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  select p.role, u.email::text into v_role, v_email
  from public.profiles p join auth.users u on u.id = p.id
  where p.id = p_user_id;
  if v_role = 'admin' then
    raise exception 'cannot_modify_admin';
  end if;
  update auth.users set banned_until = now() + interval '7 days' where id = p_user_id;

  -- 冻结要即时生效:已签发的 access token 在有效期内仍然可用,只靠
  -- banned_until 拦不住。删除会话记录与刷新令牌,下次刷新/请求即失败,
  -- 重新登录时被 banned_until 门禁拦住。sessions 表在旧版 GoTrue 不存在。
  begin
    delete from auth.sessions where user_id = p_user_id;
  exception
    when undefined_table then null;
  end;
  delete from auth.refresh_tokens where user_id = p_user_id;

  insert into public.admin_audit_log (actor, actor_email, action, target, target_email, detail)
  values (
    auth.uid(),
    (select email::text from auth.users where id = auth.uid()),
    'user_lock', p_user_id, v_email,
    jsonb_build_object('until', now() + interval '7 days')
  );
end;
$$;
revoke execute on function public.admin_lock_user(uuid) from public;
grant execute on function public.admin_lock_user(uuid) to authenticated;

-- ── 2. 解锁用户:清除冻结 + 审计 ─────────────────────────────
create or replace function public.admin_unlock_user(p_user_id uuid)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  v_email text;
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  select email::text into v_email from auth.users where id = p_user_id;
  update auth.users set banned_until = null where id = p_user_id;

  insert into public.admin_audit_log (actor, actor_email, action, target, target_email)
  values (
    auth.uid(),
    (select email::text from auth.users where id = auth.uid()),
    'user_unlock', p_user_id, v_email
  );
end;
$$;
revoke execute on function public.admin_unlock_user(uuid) from public;
grant execute on function public.admin_unlock_user(uuid) to authenticated;

-- ── 3. 删除用户:级联 + 墓碑 + 审计 ──────────────────────────
create or replace function public.admin_delete_user(p_user_id uuid)
returns void
language plpgsql security definer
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
  select u.email, u.raw_user_meta_data->>'username', p.role
    into v_email, v_username, v_role
  from auth.users u left join public.profiles p on p.id = u.id
  where u.id = p_user_id;
  if v_role = 'admin' then
    raise exception 'cannot_modify_admin';
  end if;
  if v_email is not null then
    insert into public.removed_accounts(email, username, reason)
    values (v_email, v_username, 'deleted')
    on conflict (email) do update
      set username = excluded.username, reason = 'deleted', removed_at = now();
  end if;

  insert into public.admin_audit_log (actor, actor_email, action, target, target_email, detail)
  values (
    auth.uid(),
    (select email::text from auth.users where id = auth.uid()),
    'user_delete', p_user_id, v_email,
    jsonb_build_object('username', v_username)
  );

  delete from public.works where user_id = p_user_id;
  delete from public.profiles where id = p_user_id;
  delete from auth.users where id = p_user_id;
end;
$$;
revoke execute on function public.admin_delete_user(uuid) from public;
grant execute on function public.admin_delete_user(uuid) to authenticated;

-- ── 4. 白名单审计:补上 UPDATE 路径 ──────────────────────────
create or replace function public.admin_audit_allowlist_change()
returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  v_actor_email text;
begin
  select email::text into v_actor_email from auth.users where id = auth.uid();

  insert into public.admin_audit_log (actor, actor_email, action, target, target_email, detail)
  values (
    auth.uid(),
    v_actor_email,
    case
      when tg_op = 'INSERT' then 'allowlist_add'
      when tg_op = 'UPDATE' then 'allowlist_update'
      else 'allowlist_remove'
    end,
    coalesce(new.user_id, old.user_id),
    coalesce(new.email, old.email),
    jsonb_build_object('note', coalesce(new.note, old.note))
  );
  return coalesce(new, old);
end;
$$;

drop trigger if exists on_allowlist_change on public.admin_allowlist;
create trigger on_allowlist_change
  after insert or update or delete on public.admin_allowlist
  for each row execute procedure public.admin_audit_allowlist_change();


-- ==========================================================================
-- [31/44] 0031_gallery_public_read_published.sql
-- ==========================================================================

-- ============================================================
-- 图库公开读门槛:引用对象未发布的关系行不再对匿名可见。
--
--   · gallery_home_sections(0026):kind='theme'/'collection' 的区块此前
--     只要求 is_enabled —— 区块行会向匿名泄露其 source_id(可能是草稿
--     主题/合集的 UUID)与管理员填写的标题。改为引用对象已发布才公开;
--     管理员仍经 admin_write(FOR ALL)看到全部区块。
--   · gallery_theme_children(0027):只要求父主题已发布,子主题可以是
--     草稿 —— 草稿子主题的 id 与排序经由关系行泄露。改为父子都已发布。
--   · gallery_theme_collections(0027):同上,合集未发布时关系行也不公开。
--
-- 前端已按 publishedOnly 再过滤(discovery.js),这里收紧后公开页行为不变;
-- 后台经 is_admin() 全量读写,不受影响。
--
-- 幂等,可重复执行。
-- ============================================================

drop policy if exists "gallery_home_sections_public_read" on public.gallery_home_sections;
create policy "gallery_home_sections_public_read"
  on public.gallery_home_sections for select
  using (
    is_enabled = true
    and (
      kind not in ('theme', 'collection')
      or exists (
        select 1 from public.gallery_themes t
        where t.id = gallery_home_sections.source_id and t.status = 'published'
      )
      or exists (
        select 1 from public.gallery_collections c
        where c.id = gallery_home_sections.source_id and c.status = 'published'
      )
    )
  );

drop policy if exists "gallery_theme_children_public_read" on public.gallery_theme_children;
create policy "gallery_theme_children_public_read"
  on public.gallery_theme_children for select
  using (
    exists (
      select 1 from public.gallery_themes p
      where p.id = gallery_theme_children.parent_id and p.status = 'published'
    )
    and exists (
      select 1 from public.gallery_themes c
      where c.id = gallery_theme_children.child_id and c.status = 'published'
    )
  );

drop policy if exists "gallery_theme_collections_public_read" on public.gallery_theme_collections;
create policy "gallery_theme_collections_public_read"
  on public.gallery_theme_collections for select
  using (
    exists (
      select 1 from public.gallery_themes t
      where t.id = gallery_theme_collections.theme_id and t.status = 'published'
    )
    and exists (
      select 1 from public.gallery_collections c
      where c.id = gallery_theme_collections.collection_id and c.status = 'published'
    )
  );


-- ==========================================================================
-- [32/44] 0032_gallery_featured_templates.sql
-- ==========================================================================

-- ============================================================
-- 0032: 精选资源(人工策展的单张图纸关系)
--
-- 「精选」此前只能表达为主题/合集(gallery_themes / gallery_collections 的
-- is_featured),热门/最新是按下载量与创建时间计算的数据 feed —— 都不等于
-- 「管理员人工挑选若干张图纸并手动排序」。本迁移补上这个最小关系:
--
--   · gallery_featured_templates:template_id 主键(同一模板不会重复精选),
--     引用 public.templates,on delete cascade 只清理精选关系本身,
--     不触碰作品副本与主题/合集内容;sort_order 表达管理员排序。
--
-- 权限模型(与 0022 策展关系表一致,全部依赖 RLS):
--   · 匿名/普通用户:只读 —— 且仅可见「模板本身可读」的关系行。
--     读取策略用 exists 子查询引用 public.templates,子查询会按查询角色
--     应用 templates 自己的 RLS;不可读的模板 id 不会暴露给匿名用户。
--   · 管理员:public.is_admin() 全权读写(与 templates/themes 同一判定)。
--   · 匿名/普通用户没有任何写策略 —— 前端 if (isAdmin) 只是界面控制。
--
-- 显式 GRANT:2026-10-30 起 PostgREST 对新表的自动暴露进入收紧阶段
-- (supabase/config.toml 注释),不依赖默认行为。读权限给匿名/登录用户,
-- 写权限只给 authenticated —— RLS 再把写操作限制到 is_admin()。
-- 只授予 select 会让后台保存(先写后清理)因表级权限不足直接 42501。
--
-- 幂等,可重复执行。
-- ============================================================

create table if not exists public.gallery_featured_templates (
  template_id uuid primary key references public.templates (id) on delete cascade,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

create index if not exists gallery_featured_templates_order_idx
  on public.gallery_featured_templates (sort_order);

alter table public.gallery_featured_templates enable row level security;

-- 公众只读:只有「模板本身可读」的关系行可见。
-- 子查询应用 public.templates 的 RLS,避免匿名用户看到不可读模板的 id。
drop policy if exists "gallery_featured_templates_public_read" on public.gallery_featured_templates;
create policy "gallery_featured_templates_public_read"
  on public.gallery_featured_templates for select
  using (
    exists (
      select 1
      from public.templates t
      where t.id = gallery_featured_templates.template_id
    )
  );

-- 管理员全权
drop policy if exists "gallery_featured_templates_admin_all" on public.gallery_featured_templates;
create policy "gallery_featured_templates_admin_all"
  on public.gallery_featured_templates for all
  using (public.is_admin())
  with check (public.is_admin());

grant select on public.gallery_featured_templates to anon, authenticated;
-- 后台保存走 authenticated 角色(RLS 内再校验 is_admin())
grant insert, update, delete on public.gallery_featured_templates to authenticated;


-- ==========================================================================
-- [33/44] 0033_work_shares.sql
-- ==========================================================================

-- ============================================================
-- 0033: 图纸分享(独立公开快照 + 私有归属映射 + 服务端发布门禁)
--
-- 背景:个人作品表 public.works 的 RLS 为「仅本人读写」,迁移 0024 明确
-- visibility 只有 private 一个合法值,并规定「将来如需分享,必须新增迁移与
-- 复制/审核流程,不能直接把 works 行改成公开」。本迁移实现该流程:
--
--   · public.work_shares          —— 显式发布产生的独立快照(白名单字段)
--   · private.work_share_owners   —— 私有归属映射(不进 Data API)
--   · private.work_share_release_gate —— 服务端发布开关,初始 false
--   · public.work_share_reports   —— 举报记录(受理人/处置在后台)
--   · public.work_share_moderation_log —— 处置留痕
--   · storage bucket work-share-cards —— 公开只读的分享卡 PNG
--
-- 权限铁律:
--   1. works 的 RLS / visibility CHECK 一律不变;匿名永远读不到 works。
--   2. work_shares 只允许匿名 SELECT status='published' 且门禁开启的行;
--      没有任何 INSERT/UPDATE/DELETE 策略 —— 生命周期只能走 SECURITY DEFINER RPC。
--   3. 归属映射在 private schema,anon/authenticated 无任何对象级权限。
--   4. 门禁在 publish RPC 与公开读策略两处同时校验;客户端没有写入口。
--   5. Storage 写入/删除只允许该 share 的 owner;读取是公开资产(有意为之)。
--
-- 幂等,可重复执行。
-- ============================================================

-- ── 0. 私有 schema ───────────────────────────────────────────
create schema if not exists private;

-- ── 1. 服务端发布门禁(默认关闭) ─────────────────────────────
-- 单行表:有没有这一行 = 配置是否初始化;enabled = 是否允许公开分享。
-- 仅运营者通过受控 SQL 修改;本迁移只写入 false,不提供任何客户端路径。
create table if not exists private.work_share_release_gate (
  id boolean primary key default true check (id),
  enabled boolean not null default false,
  updated_at timestamptz not null default now(),
  note text
);

insert into private.work_share_release_gate (id, enabled)
values (true, false)
on conflict (id) do nothing;

-- ── 2. 公开快照表 ───────────────────────────────────────────
-- 只存分享页展示所必需的字段:
--   · 不存 owner_id / user_id / 邮箱 / 用户名 / 头像路径 / security_key_hash
--   · 不存库存、个人色卡、收藏、版本历史、内部备注、原始上传文件名
create table if not exists public.work_shares (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(btrim(title)) between 1 and 80),
  description text not null default '' check (char_length(description) <= 160),
  -- 默认中性署名。MVP 不提供公开昵称/头像选项。
  author_label text not null default '拼豆创作者'
    check (char_length(btrim(author_label)) between 1 and 40),
  grid_width integer not null check (grid_width between 9 and 200),
  grid_height integer not null check (grid_height between 9 and 200),
  canvas_data jsonb not null,
  -- 与 src/data/palettes 的品牌 id 白名单一致
  palette_id text not null default 'perler'
    check (palette_id in ('coco', 'mard', 'mard291', 'perler', 'hama', 'artkal')),
  -- Storage 对象路径,固定 <share-id>/r1.png;draft 阶段可为空
  preview_image_path text,
  status text not null default 'draft'
    check (status in ('draft', 'published', 'revoked')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  published_at timestamptz,
  revoked_at timestamptz,
  -- 单张分享最多 200×200(与项目模型 MAX_GRID_CELLS 一致)
  constraint work_shares_cells_limit check (grid_width * grid_height <= 40000),
  -- 已发布必须有卡片图;否则 OG 抓取会拿到空图
  constraint work_shares_published_needs_preview
    check (status <> 'published' or preview_image_path is not null),
  -- 状态与时间戳一致性(防止后台误改出「published 但没有发布时间」的行)
  constraint work_shares_published_needs_time
    check (status <> 'published' or published_at is not null),
  constraint work_shares_revoked_needs_time
    check (status <> 'revoked' or revoked_at is not null)
);

create index if not exists work_shares_published_idx
  on public.work_shares (published_at desc)
  where status = 'published';

alter table public.work_shares enable row level security;

-- ── 3. 私有归属映射 ─────────────────────────────────────────
create table if not exists private.work_share_owners (
  share_id uuid primary key references public.work_shares (id) on delete cascade,
  owner_id uuid not null references auth.users (id) on delete cascade,
  -- 来源作品删除后分享继续存在(快照独立),这里置空
  source_work_id uuid references public.works (id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists work_share_owners_owner_created_idx
  on private.work_share_owners (owner_id, created_at desc);

-- 没有任何策略 = 任何 API 角色都读不到;只有 SECURITY DEFINER 函数内部可用
alter table private.work_share_owners enable row level security;

-- ── 4. 举报与处置记录 ───────────────────────────────────────
create table if not exists public.work_share_reports (
  id uuid primary key default gen_random_uuid(),
  share_id uuid not null references public.work_shares (id) on delete cascade,
  category text not null
    check (category in ('illegal', 'copyright', 'privacy', 'impersonation', 'other')),
  detail text not null default '' check (char_length(detail) <= 1000),
  -- 可选联系方式:仅用于处理投诉,不公开、不进入公开快照
  contact text check (contact is null or char_length(contact) <= 120),
  status text not null default 'received'
    check (status in ('received', 'reviewing', 'actioned', 'dismissed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists work_share_reports_share_idx
  on public.work_share_reports (share_id, created_at desc);

alter table public.work_share_reports enable row level security;

-- 处置留痕:share_id 不设外键 —— 分享行被删除后记录仍需保留
create table if not exists public.work_share_moderation_log (
  id bigint generated always as identity primary key,
  share_id uuid not null,
  actor_id uuid,
  action text not null check (action in ('freeze', 'restore', 'dismiss', 'note')),
  reason text not null default '' check (char_length(reason) <= 500),
  created_at timestamptz not null default now()
);

create index if not exists work_share_moderation_log_share_idx
  on public.work_share_moderation_log (share_id, created_at desc);

alter table public.work_share_moderation_log enable row level security;

-- ── 5. 显式 GRANT(新对象不自动暴露,见 config.toml 注释) ─────
revoke all on public.work_shares from anon, authenticated;
grant select on public.work_shares to anon, authenticated;

-- 举报:只允许经 RPC 写入,表本身不给写权限
revoke all on public.work_share_reports from anon, authenticated;
grant select on public.work_share_reports to authenticated;  -- 读取由 RLS 限定为管理员

revoke all on public.work_share_moderation_log from anon, authenticated;
grant select on public.work_share_moderation_log to authenticated;

-- ── 6. 安全判定函数(public schema,RLS/Storage 策略可用) ─────
-- 为什么放在 public:RLS 表达式以调用者权限求值。若判定函数位于 private,
-- anon 需要 USAGE ON SCHEMA private 才能解析它,等于把整个私有 schema 暴露给匿名角色。
-- 函数体内部只读 private 表,对外只返回布尔值,不泄漏任何行。

-- 6.1 门禁是否开启
create or replace function public.work_share_release_enabled()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select g.enabled from private.work_share_release_gate g where g.id = true),
    false
  );
$$;
revoke execute on function public.work_share_release_enabled() from public;
grant execute on function public.work_share_release_enabled() to anon, authenticated;

-- 6.2 发布资格(实名核验占位)
-- 默认实现只要求「有登录主体」。若 M0 结论确认本服务属于信息发布服务,
-- 运营者在此替换为受信任的核验实现(读取供应商签名状态),RPC 调用点不变。
-- 禁止在此读取客户端传入的布尔值或用户可写的 profiles 字段。
create or replace function public.work_share_identity_ok(p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_uid is not null;
$$;
revoke execute on function public.work_share_identity_ok(uuid) from public;
grant execute on function public.work_share_identity_ok(uuid) to authenticated;

-- 6.3 Storage 路径归属判定
-- 输入是对象名(如 <share-id>/r1.png),CASE 保证先做形状校验再 cast,
-- 避免非法路径在策略里触发 invalid input syntax for type uuid。
create or replace function public.is_work_share_owner_path(p_name text, p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_name is null or p_uid is null then false
    when split_part(p_name, '/', 1)
      !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then false
    when p_name <> split_part(p_name, '/', 1) || '/r1.png' then false
    else exists (
      select 1
      from private.work_share_owners o
      where o.share_id = split_part(p_name, '/', 1)::uuid
        and o.owner_id = p_uid
    )
  end;
$$;
revoke execute on function public.is_work_share_owner_path(text, uuid) from public, anon;
grant execute on function public.is_work_share_owner_path(text, uuid) to authenticated;

-- 6.4 矩阵合法性(行数/列数/HEX/null/尺寸/格数上限)
-- 纯函数,只用于 create_work_share 内部的第二道防线。
create or replace function public.work_share_matrix_valid(
  p_data jsonb,
  p_width integer,
  p_height integer
) returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_row jsonb;
  v_cell jsonb;
  v_index integer;
begin
  if p_data is null or jsonb_typeof(p_data) <> 'array' then
    return false;
  end if;
  if p_width is null or p_height is null then
    return false;
  end if;
  if p_width < 9 or p_width > 200 or p_height < 9 or p_height > 200 then
    return false;
  end if;
  if p_width * p_height > 40000 then
    return false;
  end if;
  if jsonb_array_length(p_data) <> p_height then
    return false;
  end if;

  for v_row in select value from jsonb_array_elements(p_data) loop
    if jsonb_typeof(v_row) <> 'array' then
      return false;
    end if;
    if jsonb_array_length(v_row) <> p_width then
      return false;
    end if;
    for v_index in 0 .. jsonb_array_length(v_row) - 1 loop
      v_cell := v_row -> v_index;
      if jsonb_typeof(v_cell) = 'null' then
        continue;
      end if;
      if jsonb_typeof(v_cell) <> 'string' then
        return false;
      end if;
      if (v_cell #>> '{}') !~* '^#[0-9a-f]{6}$' then
        return false;
      end if;
    end loop;
  end loop;

  return true;
end;
$$;
revoke execute on function public.work_share_matrix_valid(jsonb, integer, integer) from public;

-- ── 7. 公开读策略 ───────────────────────────────────────────
-- 只读已发布、未撤销、且门禁开启的行。draft / revoked 一律不可见。
-- 注意:这不是「ID 难猜所以安全」,而是 RLS 的确定性拒绝。
drop policy if exists "work_shares_public_read" on public.work_shares;
create policy "work_shares_public_read"
  on public.work_shares for select
  to anon, authenticated
  using (
    status = 'published'
    and revoked_at is null
    and public.work_share_release_enabled()
  );

-- 举报:管理员可读;写入只经 RPC(6.5)
drop policy if exists "work_share_reports_admin_read" on public.work_share_reports;
create policy "work_share_reports_admin_read"
  on public.work_share_reports for select
  to authenticated
  using (public.is_admin());

drop policy if exists "work_share_moderation_log_admin_read" on public.work_share_moderation_log;
create policy "work_share_moderation_log_admin_read"
  on public.work_share_moderation_log for select
  to authenticated
  using (public.is_admin());

-- ── 8. 生命周期 RPC(全部 SECURITY DEFINER) ─────────────────

-- 8.1 创建草稿:服务端从 works 读取本人作品,拒绝伪造 work id
create or replace function public.create_work_share(
  p_work_id uuid,
  p_title text,
  p_description text default '',
  p_author_label text default '拼豆创作者'
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_work public.works%rowtype;
  v_width integer;
  v_height integer;
  v_title text;
  v_desc text;
  v_author text;
  v_share_id uuid;
  v_recent integer;
  v_palette text;
begin
  if v_uid is null then
    raise exception 'not_authenticated';
  end if;
  if not public.work_share_identity_ok(v_uid) then
    raise exception 'identity_required';
  end if;

  -- 只接受当前用户自己的作品;客户端提交的矩阵不参与任何判定
  select * into v_work
  from public.works w
  where w.id = p_work_id and w.user_id = v_uid;

  if not found then
    raise exception 'work_not_found';
  end if;

  if v_work.canvas_data is null or jsonb_typeof(v_work.canvas_data) <> 'array' then
    raise exception 'invalid_pattern';
  end if;

  -- 尺寸以数据实际形状为准(与客户端 normalizeLegacyWork 同一纪律):
  -- 声明的 grid_size/grid_width 可能历史不一致,按声明裁剪会错位。
  v_height := jsonb_array_length(v_work.canvas_data);
  if v_height = 0 then
    raise exception 'invalid_pattern';
  end if;
  if exists (
    select 1
    from jsonb_array_elements(v_work.canvas_data) as t(elem)
    where jsonb_typeof(t.elem) <> 'array'
  ) then
    raise exception 'invalid_pattern';
  end if;
  select max(jsonb_array_length(t.elem)) into v_width
  from jsonb_array_elements(v_work.canvas_data) as t(elem);

  if not public.work_share_matrix_valid(v_work.canvas_data, v_width, v_height) then
    raise exception 'invalid_pattern';
  end if;

  -- 标题:优先用户输入;为空时退回作品名;仍为空则拒绝
  v_title := btrim(coalesce(p_title, ''));
  if v_title = '' then
    v_title := btrim(coalesce(v_work.name, ''));
  end if;
  if v_title = '' then
    raise exception 'title_required';
  end if;
  v_title := left(v_title, 80);

  v_desc := left(btrim(coalesce(p_description, '')), 160);

  -- 署名:默认中性;不接受空串
  v_author := btrim(coalesce(p_author_label, ''));
  if v_author = '' then
    v_author := '拼豆创作者';
  end if;
  v_author := left(v_author, 40);

  -- 色卡:历史行可能带白名单外的值,快照统一回退到默认品牌,
  -- 否则 CHECK 约束会让整条创建失败(宁可降级,不可丢失分享动作)
  v_palette := case
    when v_work.palette_id in ('coco', 'mard', 'mard291', 'perler', 'hama', 'artkal')
      then v_work.palette_id
    else 'perler'
  end;

  -- 频率限制:单用户每小时最多 20 条草稿(防刷 Storage)
  select count(*) into v_recent
  from private.work_share_owners o
  where o.owner_id = v_uid
    and o.created_at > now() - interval '1 hour';
  if v_recent >= 20 then
    raise exception 'rate_limited';
  end if;

  insert into public.work_shares (
    title, description, author_label, grid_width, grid_height,
    canvas_data, palette_id, status
  ) values (
    v_title, v_desc, v_author, v_width, v_height,
    v_work.canvas_data, v_palette, 'draft'
  )
  returning id into v_share_id;

  insert into private.work_share_owners (share_id, owner_id, source_work_id)
  values (v_share_id, v_uid, v_work.id);

  -- 返回快照本身:卡片按服务端快照渲染,而不是客户端可能已被改动的副本
  return jsonb_build_object(
    'share_id', v_share_id,
    'title', v_title,
    'description', v_desc,
    'author_label', v_author,
    'grid_width', v_width,
    'grid_height', v_height,
    'palette_id', v_palette,
    'status', 'draft',
    'canvas_data', v_work.canvas_data
  );
end;
$$;
revoke execute on function public.create_work_share(uuid, text, text, text) from public, anon;
grant execute on function public.create_work_share(uuid, text, text, text) to authenticated;

-- 8.2 发布:必须已有卡片对象,且门禁开启
create or replace function public.publish_work_share(
  p_share_id uuid,
  p_preview_image_path text
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_share public.work_shares%rowtype;
  v_path text;
  v_bucket text;
  v_metadata jsonb;
  v_mime text;
  v_size_text text;
  v_size bigint;
begin
  if v_uid is null then
    raise exception 'not_authenticated';
  end if;
  if not public.work_share_release_enabled() then
    raise exception 'release_gate_closed';
  end if;
  if not public.work_share_identity_ok(v_uid) then
    raise exception 'identity_required';
  end if;

  if not exists (
    select 1 from private.work_share_owners o
    where o.share_id = p_share_id and o.owner_id = v_uid
  ) then
    raise exception 'not_owner';
  end if;

  select * into v_share from public.work_shares s where s.id = p_share_id;
  if not found then
    raise exception 'share_not_found';
  end if;
  if v_share.status <> 'draft' then
    raise exception 'invalid_state';
  end if;

  -- 路径必须与 share id 绑定,拒绝任意 bucket 路径与路径穿越
  v_path := btrim(coalesce(p_preview_image_path, ''));
  if v_path <> p_share_id::text || '/r1.png' then
    raise exception 'invalid_preview_path';
  end if;

  select o.bucket_id, o.metadata into v_bucket, v_metadata
  from storage.objects o
  where o.bucket_id = 'work-share-cards' and o.name = v_path;
  if v_bucket is null then
    raise exception 'preview_missing';
  end if;

  -- 只接受 PNG,且大小不超过 2MB(与 bucket 限制一致)
  select lower(coalesce(v_metadata ->> 'mimetype', '')) into v_mime;
  if v_mime <> 'image/png' then
    raise exception 'invalid_preview_type';
  end if;

  select (v_metadata ->> 'size') into v_size_text;
  if v_size_text is null or v_size_text !~ '^[0-9]+$' then
    raise exception 'invalid_preview_size';
  end if;
  v_size := v_size_text::bigint;
  if v_size <= 0 or v_size > 2097152 then
    raise exception 'invalid_preview_size';
  end if;

  update public.work_shares
  set preview_image_path = v_path,
      status = 'published',
      published_at = now(),
      updated_at = now()
  where id = p_share_id;
end;
$$;
revoke execute on function public.publish_work_share(uuid, text) from public, anon;
grant execute on function public.publish_work_share(uuid, text) to authenticated;

-- 8.3 撤销(draft 或 published 均可;已撤销幂等)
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
end;
$$;
revoke execute on function public.revoke_work_share(uuid) from public, anon;
grant execute on function public.revoke_work_share(uuid) to authenticated;

-- 8.4 我的分享列表(不返回矩阵,不返回任何账号字段)
create or replace function public.list_my_work_shares()
returns table (
  share_id uuid,
  source_work_id uuid,
  title text,
  description text,
  author_label text,
  grid_width integer,
  grid_height integer,
  palette_id text,
  preview_image_path text,
  status text,
  created_at timestamptz,
  published_at timestamptz,
  revoked_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    s.id,
    o.source_work_id,
    s.title,
    s.description,
    s.author_label,
    s.grid_width,
    s.grid_height,
    s.palette_id,
    s.preview_image_path,
    s.status,
    s.created_at,
    s.published_at,
    s.revoked_at
  from private.work_share_owners o
  join public.work_shares s on s.id = o.share_id
  where o.owner_id = auth.uid()
  order by s.created_at desc
  limit 100;
$$;
revoke execute on function public.list_my_work_shares() from public, anon;
grant execute on function public.list_my_work_shares() to authenticated;

-- 8.5 举报(匿名可提交,频率受限;不写入公开字段)
create or replace function public.submit_work_share_report(
  p_share_id uuid,
  p_category text,
  p_detail text default '',
  p_contact text default ''
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_category text := btrim(coalesce(p_category, ''));
  v_detail text := left(btrim(coalesce(p_detail, '')), 1000);
  v_contact text := left(btrim(coalesce(p_contact, '')), 120);
  v_recent integer;
begin
  if v_category not in ('illegal', 'copyright', 'privacy', 'impersonation', 'other') then
    raise exception 'invalid_category';
  end if;

  if not exists (
    select 1 from public.work_shares s
    where s.id = p_share_id and s.status = 'published'
  ) then
    raise exception 'share_not_found';
  end if;

  -- 同一分享 24 小时内最多 30 条举报(防刷;不依赖客户端)
  select count(*) into v_recent
  from public.work_share_reports r
  where r.share_id = p_share_id
    and r.created_at > now() - interval '24 hours';
  if v_recent >= 30 then
    raise exception 'rate_limited';
  end if;

  insert into public.work_share_reports (share_id, category, detail, contact)
  values (p_share_id, v_category, v_detail, nullif(v_contact, ''));
end;
$$;
revoke execute on function public.submit_work_share_report(uuid, text, text, text) from public, authenticated;
grant execute on function public.submit_work_share_report(uuid, text, text, text) to anon, authenticated;

-- 8.6 管理员紧急冻结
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

  insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
  values (p_share_id, auth.uid(), 'freeze', v_reason);
end;
$$;
revoke execute on function public.admin_freeze_work_share(uuid, text) from public, anon;
grant execute on function public.admin_freeze_work_share(uuid, text) to authenticated;

-- ── 9. Storage:分享卡桶 ─────────────────────────────────────
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('work-share-cards', 'work-share-cards', true, 2097152, array['image/png'])
on conflict (id) do update
  set public = true,
      file_size_limit = 2097152,
      allowed_mime_types = array['image/png'];

-- 公开读:分享卡是刻意公开的资产
drop policy if exists "work_share_cards_public_read" on storage.objects;
create policy "work_share_cards_public_read"
  on storage.objects for select
  using (bucket_id = 'work-share-cards');

-- 写入:仅该 share 的 owner,且路径必须是 <share-id>/r1.png
drop policy if exists "work_share_cards_insert_owner" on storage.objects;
create policy "work_share_cards_insert_owner"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'work-share-cards'
    and public.is_work_share_owner_path(name, auth.uid())
  );

-- 删除:仅该 share 的 owner(撤销清理用)
drop policy if exists "work_share_cards_delete_owner" on storage.objects;
create policy "work_share_cards_delete_owner"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'work-share-cards'
    and public.is_work_share_owner_path(name, auth.uid())
  );

-- 不提供 UPDATE 策略:卡片不可原地覆盖(新分享用新 UUID / 新路径)

-- ── 10. works.source_kind 增加 shared-copy ─────────────────
-- 只**增加**一个允许值,不改变隐私语义:works 仍然只有本人可读写,
-- visibility 仍然只能是 private。
alter table public.works
  drop constraint if exists works_source_kind_check;
alter table public.works
  add constraint works_source_kind_check
  check (
    source_kind is null
    or source_kind in ('blank', 'photo-quantized', 'chart-import', 'native-file', 'gallery-copy', 'shared-copy')
  );

-- ── 11. 注释(说明语义,便于后续维护) ───────────────────────
comment on table public.work_shares is
  '用户显式发布的图纸公开快照。只含展示白名单字段;owner 映射在 private.work_share_owners。匿名仅可读 published 且门禁开启的行。';
comment on column public.work_shares.canvas_data is
  '规范化矩阵:等长二维数组,null 或 #RRGGBB;行数=grid_height,行长=grid_width,总格数 ≤40000。';
comment on column public.work_shares.preview_image_path is
  'Storage 对象路径,固定 <share-id>/r1.png;published 时必填。';
comment on table private.work_share_release_gate is
  '服务端发布门禁。默认 false;只有运营者在 M0-COMPLIANCE 通过后手工开启。';
comment on table private.work_share_owners is
  '分享归属映射(私有 schema,不暴露给 Data API)。作者列表/发布/撤销均以此表判定。';


-- ==========================================================================
-- [34/44] 0034_work_share_report_moderation.sql
-- ==========================================================================

-- ═══════════════════════════════════════════════════════════════
-- 0034 — 分享举报后台处置闭环
--
-- 背景:0033 建了 work_share_reports(举报入库 + 速率限制)与
-- work_share_moderation_log(处置留痕),但后台没有查看/处置入口,
-- 举报提交后成为无人认领的垃圾记录。本迁移补齐运营闭环:
--
--   · admin_list_work_share_reports   —— 举报列表(可按状态过滤,带分享摘要)
--   · admin_resolve_work_share_report —— 逐条处置(reviewing/actioned/dismissed)
--       actioned 附带冻结分享;dismissed 记录理由;全部写 moderation_log
--   · admin_restore_work_share        —— 恢复误冻结的分享(补 restore 动作)
--
-- 安全边界(与 0033 一致):
--   · 全部 SECURITY DEFINER + 空 search_path
--   · 入口检查 public.is_admin()(allowlist + 可选 MFA)
--   · REVOKE public/authenticated 后 GRANT authenticated;匿名不可达
--   · 不向 anon 暴露任何新对象;works RLS 不动
-- ═══════════════════════════════════════════════════════════════

-- ── 1. 举报列表 ─────────────────────────────────────────────
-- p_status: 'all' | 'received' | 'reviewing' | 'actioned' | 'dismissed'
-- 返回举报字段 + 分享当前摘要(标题/状态/作者/尺寸),运营者不必跳页核对。
create or replace function public.admin_list_work_share_reports(
  p_status text default 'all',
  p_limit integer default 100
)
returns table (
  id uuid,
  share_id uuid,
  category text,
  detail text,
  contact text,
  status text,
  created_at timestamptz,
  share_title text,
  share_status text,
  share_author text,
  share_grid_width integer,
  share_grid_height integer
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'not_authorized';
  end if;

  return query
  select
    r.id,
    r.share_id,
    r.category,
    r.detail,
    r.contact,
    r.status,
    r.created_at,
    s.title,
    s.status,
    s.author_label,
    s.grid_width,
    s.grid_height
  from public.work_share_reports r
  left join public.work_shares s on s.id = r.share_id
  where
    p_status = 'all'
    or r.status = p_status
  order by
    -- 待处理的排前面,同状态内按时间倒序
    case r.status when 'received' then 0 when 'reviewing' then 1 else 2 end,
    r.created_at desc
  limit least(greatest(coalesce(p_limit, 100), 1), 200);
end;
$$;
revoke execute on function public.admin_list_work_share_reports(text, integer) from public, anon, authenticated;
grant execute on function public.admin_list_work_share_reports(text, integer) to authenticated;

-- ── 2. 逐条处置 ─────────────────────────────────────────────
-- p_action:
--   'reviewing'  → 标记受理中(开始核对)
--   'actioned'   → 举报成立:冻结分享(可已撤销则跳过冻结)+ 留痕
--   'dismissed'  → 举报不成立:记录理由 + 留痕
-- 幂等性:重复对同一状态处置返回成功(不重复写日志);终态(actioned/dismissed)
-- 不可再改,避免两名单冲突 —— 需要反悔走 admin_restore_work_share / 重新冻结。
create or replace function public.admin_resolve_work_share_report(
  p_report_id uuid,
  p_action text,
  p_reason text default ''
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := left(btrim(coalesce(p_reason, '')), 500);
  v_report public.work_share_reports%rowtype;
  v_share_status text;
begin
  if not public.is_admin() then
    raise exception 'not_authorized';
  end if;
  if p_action not in ('reviewing', 'actioned', 'dismissed') then
    raise exception 'invalid_action';
  end if;
  if p_action = 'dismissed' and v_reason = '' then
    raise exception 'reason_required';
  end if;

  select * into v_report
  from public.work_share_reports
  where id = p_report_id
  for update;
  if not found then
    raise exception 'report_not_found';
  end if;

  -- 终态锁定:actioned/dismissed 已有结论,不允许覆盖(审计一致性)
  if v_report.status in ('actioned', 'dismissed') then
    raise exception 'report_already_resolved';
  end if;
  if v_report.status = p_action then
    return; -- 幂等:同状态重复提交视为成功
  end if;

  update public.work_share_reports
  set status = p_action,
      updated_at = now()
  where id = p_report_id;

  if p_action = 'actioned' then
    -- 冻结分享(若已被作者撤销则只记录,不再改状态)
    select status into v_share_status
    from public.work_shares
    where id = v_report.share_id;
    if v_share_status is null then
      -- 分享行已被物理删除:举报结论照常落库,留痕说明无分享可冻结
      insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
      values (v_report.share_id, auth.uid(), 'note', '举报成立,但分享已删除:' || v_reason);
    elsif v_share_status = 'published' then
      update public.work_shares
      set status = 'revoked',
          revoked_at = coalesce(revoked_at, now()),
          updated_at = now()
      where id = v_report.share_id;
      insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
      values (v_report.share_id, auth.uid(), 'freeze', v_reason);
    else
      -- draft / revoked:无需冻结,留痕说明即可
      insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
      values (v_report.share_id, auth.uid(), 'note', '举报成立,分享当前状态 ' || v_share_status || ':' || v_reason);
    end if;
  elsif p_action = 'dismissed' then
    insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
    values (v_report.share_id, auth.uid(), 'dismiss', v_reason);
  end if;
  -- 'reviewing' 只改状态,不留痕(还不是结论)
end;
$$;
revoke execute on function public.admin_resolve_work_share_report(uuid, text, text) from public, anon, authenticated;
grant execute on function public.admin_resolve_work_share_report(uuid, text, text) to authenticated;

-- ── 3. 恢复误冻结的分享 ─────────────────────────────────────
-- 与 0033 的 admin_freeze_work_share 成对;moderation_log 的 action 枚举
-- 本就包含 'restore',这里补上运营入口。
create or replace function public.admin_restore_work_share(p_share_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'not_authorized';
  end if;
  if btrim(coalesce(p_reason, '')) = '' then
    raise exception 'reason_required';
  end if;

  update public.work_shares
  set status = 'published',
      revoked_at = null,
      updated_at = now()
  where id = p_share_id;
  if not found then
    raise exception 'share_not_found';
  end if;

  insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
  values (p_share_id, auth.uid(), 'restore', left(btrim(p_reason), 500));
end;
$$;
revoke execute on function public.admin_restore_work_share(uuid, text) from public, anon, authenticated;
grant execute on function public.admin_restore_work_share(uuid, text) to authenticated;


-- ==========================================================================
-- [35/44] 0035_user_login_metadata.sql
-- ==========================================================================

-- ============================================================
-- 登录环境快照:最近一次登录的 IP 与 User-Agent(后台用户管理用)
--
-- 为什么不在客户端采集:浏览器拿不到真实公网 IP,自报 UA 也可以伪造;
--   PostgREST 会把本次请求头放进 request.headers 自定义设置,
--   服务端(security definer)从那里取 x-forwarded-for / user-agent,
--   客户端只在建立新会话后触发一次 record_login_snapshot。
--
-- 合规:表开启 RLS 且不写任何 policy —— 客户端(包括用户本人)一律
--   读不到,只有 admin_list_users(内部强制 is_admin)聚合返回最近一条;
--   存的是原始 IP/UA,不接第三方接口入库,归属地在后台界面按需查询。
--
-- 幂等,可重复执行。
-- ============================================================

create table if not exists public.user_login_metadata (
  user_id uuid primary key references auth.users(id) on delete cascade,
  ip text,
  user_agent text,
  updated_at timestamptz not null default now()
);

alter table public.user_login_metadata enable row level security;

comment on table public.user_login_metadata is
  '最近一次登录的环境快照(IP/UA)。RLS 无 policy:客户端不可读写,仅服务端安全函数访问。';

-- 登录成功后由客户端触发:服务端从请求头提取 IP/UA 并 upsert。
-- 每个用户只保留最近一条 —— 这是「最近登录」快照,不是行为日志。
create or replace function public.record_login_snapshot()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  headers jsonb;
  raw_ip text;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;

  headers := nullif(current_setting('request.headers', true), '')::jsonb;
  if headers is null then
    return; -- 非 HTTP 上下文(CLI / 定时任务)没有请求头,静默跳过
  end if;

  -- x-forwarded-for 形如「client, proxy1, proxy2」:第一段才是真实来源
  raw_ip := coalesce(
    headers->>'x-forwarded-for',
    headers->>'cf-connecting-ip',
    headers->>'x-real-ip'
  );
  if raw_ip is not null then
    raw_ip := trim(split_part(raw_ip, ',', 1));
  end if;

  insert into public.user_login_metadata (user_id, ip, user_agent, updated_at)
  values (
    auth.uid(),
    nullif(raw_ip, ''),
    nullif(left(coalesce(headers->>'user-agent', ''), 512), ''),
    now()
  )
  on conflict (user_id) do update
    set ip = excluded.ip,
        user_agent = excluded.user_agent,
        updated_at = excluded.updated_at;
end;
$$;

revoke execute on function public.record_login_snapshot() from anon;
grant execute on function public.record_login_snapshot() to authenticated;

-- ============================================================
-- 用户列表 v3:追加最近登录环境三列。
-- admin_list_users 返回列结构变更,create or replace 无法修改返回类型,
-- 先 drop 再重建(与 0008/0009 相同模式);查询体与 0009 一致,仅多
-- left join user_login_metadata 与三列输出。
-- ============================================================

drop function if exists public.admin_list_users(text, int, int);

create function public.admin_list_users(
  search text default '',
  page int default 0,
  page_size int default 20
)
returns table (
  id uuid,
  email text,
  role text,
  nickname text,
  email_confirmed boolean,
  created_at timestamptz,
  last_sign_in_at timestamptz,
  is_custom boolean,
  last_login_ip text,
  last_login_user_agent text,
  last_login_snapshot_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
begin
  if not (select public.is_admin()) then
    raise exception 'not authorized';
  end if;
  -- 分页上限保护,防止拖库
  page_size := least(greatest(page_size, 1), 100);
  page := greatest(page, 0);
  return query
    select u.id, u.email::text, p.role,
           -- 昵称回退:profiles 空则取 auth 元数据(自定义账号/历史用户)
           coalesce(nullif(p.nickname, ''), u.raw_user_meta_data->>'nickname') as nickname,
           (u.email_confirmed_at is not null) as email_confirmed,
           u.created_at,
           u.last_sign_in_at,
           -- 注册方式:自定义账号写入 username 元数据,邮箱注册没有
           (u.raw_user_meta_data->>'username' is not null) as is_custom,
           m.ip as last_login_ip,
           m.user_agent as last_login_user_agent,
           m.updated_at as last_login_snapshot_at
    from auth.users u
    left join public.profiles p on p.id = u.id
    left join public.user_login_metadata m on m.user_id = u.id
    where search = ''
       or u.email ilike '%' || search || '%'
       or coalesce(p.nickname, u.raw_user_meta_data->>'nickname', '') ilike '%' || search || '%'
    order by u.created_at desc
    limit page_size offset page * page_size;
end;
$$;

-- 授权:authenticated 可调用(函数内部再做 admin 校验)
grant execute on function public.admin_list_users(text, int, int) to authenticated;


-- ==========================================================================
-- [36/44] 0036_security_audit_fixes.sql
-- ==========================================================================

-- ============================================================
-- 0036 安全审计修复(run-2 findings F2):
--   1) reset_password_custom:失败节流 + 会话撤销
--   2) user_account_status:查询限速(审核状态 oracle)
--   3) submit_work_share_report:举报限频收紧(单 share 5/24h + 分类去重 + 全局封顶)
--   4) revoke_work_share / admin_freeze_work_share:同步删除公开卡片对象
--      (撤销语义此前只覆盖 DB 行,storage 对象永久公开)
--   5) get_contact_thread:匿名调用注册用户线程一律拒绝(读侧能力收紧)
--   6) submit_contact_message:信任窗不再被 p_verified_now 续期
--   7) record_login_snapshot:IP 取链尾/cf-connecting-ip(首段可伪造,
--      与 contact-us edge function 的结论对齐);授权卫生(revoke public)
-- 全部 drop+create 重放完整 grants(0035 的教训:drop 会连带丢失 revoke)。
-- 幂等,可重复执行。
-- ============================================================

-- ── 0. 通用限流基础设施(private schema,不暴露给 API 角色) ──
create table if not exists private.rpc_rate_window (
  bucket text not null,            -- 限流用途标识(reset_attempt / status_lookup / share_report_global)
  subject text not null,           -- 限流主体(用户名 / email / 常量)
  window_start timestamptz not null default now(),
  count integer not null default 0,
  locked_until timestamptz,                     -- reset_attempt:失败锁定截止
  primary key (bucket, subject)
);
-- 无 grants:仅 SECURITY DEFINER 函数(属主)读写,API 角色不可达

-- ============================================================
-- 1. reset_password_custom:失败节流 + 成功后撤销既有会话
--    (0030:41-46 的 admin_lock_user 已示范会话清理;用户自助重置
--     同样需要踢掉已泄露会话,否则补救闭环失效)
-- ============================================================
drop function if exists public.reset_password_custom(text, text, text);
create or replace function public.reset_password_custom(
  p_username text,
  p_security_key text,
  p_new_password text
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_user_id uuid;
  v_key_hash text;
  v_username_key text;
  v_failures integer;
  v_locked_until timestamptz;
begin
  if p_security_key is null or p_security_key = '' then
    raise exception 'invalid_security_key';
  end if;
  if p_new_password is null or length(p_new_password) < 8 then
    raise exception 'weak_password';
  end if;

  v_username_key := lower(coalesce(p_username, ''));

  -- 节流:同一用户名 8 次失败后锁定 15 分钟(在线爆破防护)。
  -- 锁定只影响重置端点,不影响密码登录;攻击者可通过换用户名绕过单桶,
  -- 但每桶独立爆破的成本已从「无限次」降为「每 15 分钟 8 次」。
  select count, locked_until into v_failures, v_locked_until
  from private.rpc_rate_window
  where bucket = 'reset_attempt' and subject = v_username_key
  for update;
  v_failures := coalesce(v_failures, 0);
  if coalesce(v_locked_until, to_timestamp(0)) > now() then
    raise exception 'temporarily_locked';
  end if;

  select id into v_user_id
  from auth.users
  where raw_user_meta_data->>'username' = p_username
  limit 1;
  if v_user_id is null then
    raise exception 'user_not_found';
  end if;

  select security_key_hash into v_key_hash
  from public.profiles where id = v_user_id;
  if v_key_hash is null or v_key_hash = '' or v_key_hash <> crypt(p_security_key, v_key_hash) then
    -- 失败计数:8 次后锁定 15 分钟
    insert into private.rpc_rate_window (bucket, subject, window_start, count)
    values ('reset_attempt', v_username_key, now(), 1)
    on conflict (bucket, subject) do update
      set count = private.rpc_rate_window.count + 1,
          locked_until = case
            when private.rpc_rate_window.count + 1 >= 8 then now() + interval '15 minutes'
            else private.rpc_rate_window.locked_until
          end;
    raise exception 'invalid_security_key';
  end if;

  -- 成功:清零失败计数
  delete from private.rpc_rate_window
  where bucket = 'reset_attempt' and subject = v_username_key;

  update auth.users
  set encrypted_password = crypt(p_new_password, gen_salt('bf', 10)),
      updated_at = now()
  where id = v_user_id;

  -- 会话撤销:重置成功即踢掉全部活跃会话(与 0030 admin_lock_user 一致)
  begin
    delete from auth.sessions where user_id = v_user_id;
  exception when undefined_table then
    null;
  end;
  begin
    delete from auth.refresh_tokens where user_id = v_user_id;
  exception when undefined_table then
    null;
  end;
end;
$$;
revoke execute on function public.reset_password_custom(text, text, text) from public;
revoke execute on function public.reset_password_custom(text, text, text) from anon;
grant execute on function public.reset_password_custom(text, text, text) to anon, authenticated;

-- ============================================================
-- 2. user_account_status:查询限速(60 秒窗口每邮箱 10 次)
--    收敛审核状态 oracle 的批量探测面;正常登录流单次 1-2 次调用不受影响
-- ============================================================
drop function if exists public.user_account_status(text, text);
create function public.user_account_status(p_email text default null, p_username text default null)
returns table (status text, frozen_days int)
language plpgsql security definer
set search_path = public
as $$
declare
  v_email text;
  v_until timestamptz;
  v_bucket text;
  v_window_start timestamptz;
  v_count integer;
begin
  if p_email is null and p_username is not null then
    select email into v_email from auth.users
      where raw_user_meta_data->>'username' = lower(p_username) limit 1;
    if v_email is null then
      if exists(select 1 from public.removed_accounts where username = lower(p_username)) then
        return query select 'deleted'::text, null::int;
        return;
      end if;
      return query select 'none'::text, null::int;
      return;
    end if;
  else
    v_email := p_email;
  end if;

  if v_email is null then
    return query select 'none'::text, null::int;
    return;
  end if;

  -- 查询限速:同一邮箱 60 秒内最多 10 次(超限按 none 返回,不泄露真实状态)
  v_bucket := 'status_lookup';
  insert into private.rpc_rate_window (bucket, subject, window_start, count)
  values (v_bucket, lower(v_email), now(), 1)
  on conflict (bucket, subject) do update
    set count = case
          when private.rpc_rate_window.window_start < now() - interval '60 seconds' then 1
          else private.rpc_rate_window.count + 1
        end,
        window_start = case
          when private.rpc_rate_window.window_start < now() - interval '60 seconds' then now()
          else private.rpc_rate_window.window_start
        end
    returning window_start, count into v_window_start, v_count;
  if v_count > 10 then
    return query select 'none'::text, null::int;
    return;
  end if;

  if exists(select 1 from public.removed_accounts where email = v_email) then
    return query select 'deleted'::text, null::int;
    return;
  end if;

  select banned_until into v_until from auth.users where email = v_email limit 1;
  if v_until is not null and v_until > now() then
    return query select 'banned'::text, greatest(1, ceil(extract(day from (v_until - now()))))::int;
    return;
  end if;

  return query select 'none'::text, null::int;
end;
$$;
revoke execute on function public.user_account_status(text, text) from public;
revoke execute on function public.user_account_status(text, text) from anon;
grant execute on function public.user_account_status(text, text) to anon, authenticated;

-- ============================================================
-- 3. submit_work_share_report:举报限频收紧
--    单 share 30→5 / 24h;同 (share,category) 24h 去重;全局每日封顶
--    (原 30 条/每个 share 使匿名者可对每个 share 各刷一桶灌满处置队列)
-- ============================================================
drop function if exists public.submit_work_share_report(uuid, text, text, text);
create or replace function public.submit_work_share_report(
  p_share_id uuid,
  p_category text,
  p_detail text default '',
  p_contact text default ''
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_category text := btrim(coalesce(p_category, ''));
  v_detail text := left(btrim(coalesce(p_detail, '')), 1000);
  v_contact text := left(btrim(coalesce(p_contact, '')), 120);
  v_recent integer;
  v_global integer;
begin
  if v_category not in ('illegal', 'copyright', 'privacy', 'impersonation', 'other') then
    raise exception 'invalid_category';
  end if;

  if not exists (
    select 1 from public.work_shares s
    where s.id = p_share_id and s.status = 'published'
  ) then
    raise exception 'share_not_found';
  end if;

  -- 单分享 24h 上限 30→5
  select count(*) into v_recent
  from public.work_share_reports r
  where r.share_id = p_share_id
    and r.created_at > now() - interval '24 hours';
  if v_recent >= 5 then
    raise exception 'rate_limited';
  end if;

  -- 同 (share, category) 24h 去重:同因举报一条足够,防稀释
  if exists (
    select 1 from public.work_share_reports r
    where r.share_id = p_share_id and r.category = v_category
      and r.created_at > now() - interval '24 hours'
  ) then
    raise exception 'rate_limited';
  end if;

  -- 全局每日封顶(所有 share 合计):阻断跨 share 灌队列
  insert into private.rpc_rate_window (bucket, subject, window_start, count)
  values ('share_report_global', 'daily', date_trunc('day', now()), 1)
  on conflict (bucket, subject) do update
    set count = case
          when private.rpc_rate_window.window_start < date_trunc('day', now()) then 1
          else private.rpc_rate_window.count + 1
        end,
        window_start = date_trunc('day', now())
    returning count into v_global;
  if v_global > 500 then
    raise exception 'rate_limited';
  end if;

  insert into public.work_share_reports (share_id, category, detail, contact)
  values (p_share_id, v_category, v_detail, nullif(v_contact, ''));
end;
$$;
revoke execute on function public.submit_work_share_report(uuid, text, text, text) from public, authenticated;
revoke execute on function public.submit_work_share_report(uuid, text, text, text) from anon;
grant execute on function public.submit_work_share_report(uuid, text, text, text) to anon, authenticated;

-- ============================================================
-- 4. 分享撤销/冻结同步删除公开卡片对象:
--    卡片桶 public 且策略无状态条件,DB 行状态拦不住公开直链;
--    撤销/冻结必须回收对象本体(revoke 语义闭环)。
--    search_path 为空:storage.objects 需全限定。
-- ============================================================
drop function if exists public.revoke_work_share(uuid);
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

  -- 回收公开卡片对象(撤销语义覆盖产物本体;对象已不存在时为空操作)
  delete from storage.objects
  where bucket_id = 'work-share-cards'
    and (name = p_share_id::text || '/r1.png' or name like p_share_id::text || '/%');
end;
$$;
revoke execute on function public.revoke_work_share(uuid) from public, anon;
grant execute on function public.revoke_work_share(uuid) to authenticated;

drop function if exists public.admin_freeze_work_share(uuid, text);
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

  -- 冻结同样回收公开卡片(与撤销同语义)
  delete from storage.objects
  where bucket_id = 'work-share-cards'
    and (name = p_share_id::text || '/r1.png' or name like p_share_id::text || '/%');

  insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
  values (p_share_id, auth.uid(), 'freeze', v_reason);
end;
$$;
revoke execute on function public.admin_freeze_work_share(uuid, text) from public, anon;
grant execute on function public.admin_freeze_work_share(uuid, text) to authenticated;

-- ============================================================
-- 5. get_contact_thread:匿名调用注册用户线程一律拒绝
--    (注册用户的 participant_id 即其 auth UUID,匿名持有它读线程是
--     纯 IDOR;注册用户本人经带 JWT 的会话调用 auth.uid() 匹配放行)
-- ============================================================
drop function if exists public.get_contact_thread(text, int);
create or replace function public.get_contact_thread(p_participant_id text, p_limit int default 60)
returns table (id bigint, author text, message text, created_at timestamptz)
language plpgsql security definer stable
set search_path = public
as $$
begin
  if p_participant_id is null or p_participant_id = '' then
    raise exception 'invalid_participant';
  end if;
  if auth.uid() is not null and p_participant_id::uuid != auth.uid() then
    raise exception 'not authorized';
  end if;
  -- 匿名 + 注册用户线程:拒绝(此前仅凭 participant_id 即可读取)
  if auth.uid() is null then
    begin
      if exists (select 1 from auth.users where id = p_participant_id::uuid) then
        raise exception 'not authorized';
      end if;
    exception when invalid_text_representation then
      null; -- 非 uuid 形态(游客 id),走下方查询
    end;
  end if;
  return query
    select c.id, c.author, c.message, c.created_at
    from public.contact_messages c
    where c.participant_id = p_participant_id
    order by c.created_at asc
    limit least(greatest(p_limit, 1), 100);
end;
$$;
revoke execute on function public.get_contact_thread(text, int) from public;
revoke execute on function public.get_contact_thread(text, int) from anon;
grant execute on function public.get_contact_thread(text, int) to anon, authenticated;

-- ============================================================
-- 6. submit_contact_message:信任窗不再被 p_verified_now 续期
--    (24h 免 captcha 窗此前被每次验证刷新,攻击者解一次 captcha 即可
--     维持对已知 participant 的免验证写入;p_verified_now 的当次提交
--     仍被 Turnstile 覆盖,窗口只保护「首次验证后的连续对话」)
-- ============================================================
drop function if exists public.submit_contact_message(text, text, text, boolean);
create or replace function public.submit_contact_message(
  p_participant_id text,
  p_email text,
  p_message text,
  p_verified_now boolean
)
returns text
language plpgsql security definer
set search_path = public
as $$
declare
  v_rec public.contact_participants%rowtype;
  v_now timestamptz := now();
  v_trust_window interval := interval '24 hours';
  v_rate_window interval := interval '1 hour';
  v_rate_max integer := 30;
  v_min_gap interval := interval '2 seconds';
  v_msg text := nullif(trim(p_message), '');
  v_is_verified boolean;
begin
  if p_participant_id is null or p_participant_id = '' then
    raise exception 'invalid_participant';
  end if;
  if v_msg is null or length(v_msg) > 2000 then
    raise exception 'invalid_message';
  end if;

  select * into v_rec from public.contact_participants
    where participant_id = p_participant_id for update;

  -- 验证判定:刚验证通过 OR 信任窗口内曾验证通过
  v_is_verified := p_verified_now
    or (v_rec.verified_at is not null and v_rec.verified_at > v_now - v_trust_window);
  if not v_is_verified then
    return 'captcha_required';
  end if;

  -- 防突发:距上条消息过近
  if v_rec.last_message_at is not null and v_rec.last_message_at > v_now - v_min_gap then
    return 'rate_limited';
  end if;

  if v_rec.participant_id is null then
    -- 新 participant:verified_at 只记录本次真实验证
    insert into public.contact_participants
      (participant_id, verified_at, window_start, window_count, last_message_at)
    values (p_participant_id,
            case when p_verified_now then v_now else null end,
            v_now, 1, v_now);
  else
    -- 限流窗口过期则重置
    if v_rec.window_start < v_now - v_rate_window then
      v_rec.window_start := v_now;
      v_rec.window_count := 0;
    end if;
    if v_rec.window_count >= v_rate_max then
      return 'rate_limited';
    end if;
    -- 变更:verified_at 不再被 p_verified_now 续期 —— 固定 24h 窗口,
    -- 过期必须重新过 Turnstile,防「一次验证长期有效」的凭据化
    update public.contact_participants
      set window_start = v_rec.window_start,
          window_count = v_rec.window_count + 1,
          last_message_at = v_now
      where participant_id = p_participant_id;
  end if;

  insert into public.contact_messages (participant_id, email, message, author)
  values (p_participant_id, p_email, v_msg, 'user');

  return 'ok';
end;
$$;

revoke execute on function public.submit_contact_message(text, text, text, boolean) from public;
revoke execute on function public.submit_contact_message(text, text, text, boolean) from anon, authenticated;
grant execute on function public.submit_contact_message(text, text, text, boolean) to service_role;

-- ============================================================
-- 7. record_login_snapshot:IP 取链尾/cf-connecting-ip
--    (XFF 首段是客户端可伪造值 —— 与 contact-us edge function 的
--     结论对齐;后台「最近登录 IP」不再可被用户单方面改写)
--    授权卫生:补 revoke from public(anon 此前可经 PUBLIC 授权触达)
-- ============================================================
drop function if exists public.record_login_snapshot();
create or replace function public.record_login_snapshot()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  headers jsonb;
  raw_ip text;
begin
  if auth.uid() is null then
    raise exception 'not authenticated';
  end if;

  headers := nullif(current_setting('request.headers', true), '')::jsonb;
  if headers is null then
    return; -- 非 HTTP 上下文(CLI / 定时任务)没有请求头,静默跳过
  end if;

  -- 与 contact-us 对齐:优先 CF 边缘注入的 cf-connecting-ip;
  -- XFF 取链尾(最后写入者是可信网关),首段是客户端可伪造值
  -- XFF 链尾:最后写入者是可信网关;首段是客户端可伪造值
  raw_ip := headers->>'x-forwarded-for';
  if raw_ip is not null then
    raw_ip := (string_to_array(raw_ip, ','))[array_length(string_to_array(raw_ip, ','), 1)];
  end if;
  raw_ip := coalesce(
    nullif(btrim(headers->>'cf-connecting-ip'), ''),
    nullif(btrim(raw_ip), ''),
    nullif(btrim(headers->>'x-real-ip'), '')
  );

  insert into public.user_login_metadata (user_id, ip, user_agent, updated_at)
  values (
    auth.uid(),
    nullif(raw_ip, ''),
    nullif(left(coalesce(headers->>'user-agent', ''), 512), ''),
    now()
  )
  on conflict (user_id) do update
    set ip = excluded.ip,
        user_agent = excluded.user_agent,
        updated_at = excluded.updated_at;
end;
$$;

revoke execute on function public.record_login_snapshot() from public;
revoke execute on function public.record_login_snapshot() from anon;
grant execute on function public.record_login_snapshot() to authenticated;

-- 授权卫生:admin_list_users 重建后恢复默认 PUBLIC EXECUTE(0035 遗留),
-- 函数体内 is_admin 兜底完整,这里补上显式 revoke 收紧授权面
revoke execute on function public.admin_list_users(text, int, int) from public;
revoke execute on function public.admin_list_users(text, int, int) from anon;


-- ==========================================================================
-- [37/44] 0037_account_deletion_cleanup.sql
-- ==========================================================================

-- ============================================================
-- 账号删除清理:公开分享、公开对象、留言线程一并回收
--
-- 0030 的 admin_delete_user 只删除 works / profiles / auth.users:
--   · work_shares 没有 owner 列,归属只在 private.work_share_owners;
--     auth.users 删除后该映射级联消失,已发布分享却仍能被匿名读取;
--   · work-share-cards 与 avatars 都是 public bucket,DB 行删除不会回收对象;
--   · contact_messages / contact_participants 的 participant_id 是 text,
--     没有指向 auth.users 的外键,删除账号后邮箱与留言仍留在后台。
--
-- 本迁移保持原有权限判定(仅管理员、拒绝删除 admin、写墓碑与审计),
-- 在删除主体前补齐上述清理。删除顺序很重要:先从 owner 映射拿到 share id,
-- 再删公开卡片、分享行,最后才让 auth.users 级联删除映射。
--
-- 幂等,可重复执行。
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

  -- 墓碑:阻止同一邮箱/用户名重新注册。与 0030 保持一致。
  if v_email is not null then
    insert into public.removed_accounts(email, username, reason)
    values (v_email, v_username, 'deleted')
    on conflict (email) do update
      set username = excluded.username,
          reason = 'deleted',
          removed_at = now();
  end if;

  -- 审计必须在删除主体前写入:actor_email 还要从 auth.users 读取。
  insert into public.admin_audit_log (actor, actor_email, action, target, target_email, detail)
  values (
    auth.uid(),
    (select email::text from auth.users where id = auth.uid()),
    'user_delete',
    p_user_id,
    v_email,
    jsonb_build_object('username', v_username)
  );

  -- 1) 公开分享卡对象:路径固定 <share-id>/r1.png。
  delete from storage.objects o
  using private.work_share_owners w
  where w.owner_id = p_user_id
    and o.bucket_id = 'work-share-cards'
    and (
      o.name = w.share_id::text || '/r1.png'
      or o.name like w.share_id::text || '/%'
    );

  -- 2) 公开分享行:report 通过 share_id 外键级联,owner 映射随分享删除级联。
  delete from public.work_shares s
  using private.work_share_owners w
  where w.owner_id = p_user_id
    and s.id = w.share_id;

  -- 3) 头像对象:路径约定 <user-id>/...。桶是 public,只删 DB 行不够。
  delete from storage.objects
  where bucket_id = 'avatars'
    and (name = p_user_id::text or name like p_user_id::text || '/%');

  -- 4) 留言线程:participant_id 没有外键,必须显式删除。
  delete from public.contact_messages
  where participant_id = p_user_id::text;

  delete from public.contact_participants
  where participant_id = p_user_id::text;

  -- 5) 原有主体删除:works -> profiles -> auth.users。
  delete from public.works where user_id = p_user_id;
  delete from public.profiles where id = p_user_id;
  delete from auth.users where id = p_user_id;
end;
$$;

revoke execute on function public.admin_delete_user(uuid) from public;
grant execute on function public.admin_delete_user(uuid) to authenticated;

comment on function public.admin_delete_user(uuid) is
  '管理员删除用户:先回收公开分享/分享卡/头像对象/留言线程,再删除 works/profiles/auth.users;拒绝删除管理员。';


-- ==========================================================================
-- [38/44] 0038_password_reset_throttle.sql
-- ==========================================================================

-- ============================================================
-- 用户名账号找回密码:失败节流改为「用户名 + 请求来源」维度
--
-- 0036 的节流按用户名计数:任意匿名者连续提交 8 次错误安全密钥,
-- 就能把受害者的找回入口锁 15 分钟,而且可以持续续锁;同时
-- user_not_found 与 invalid_security_key 分开返回,等于免费的用户名探测器。
--
-- 本次调整:
--   1. 失败计数键加入请求 IP(尽力从请求头提取);攻击者只能锁住自己的
--      IP+用户名组合,受害者在其他网络仍可正常找回。
--   2. 用户不存在与密钥错误统一返回 invalid_security_key,并同样计入失败;
--      不再提供 user_not_found 枚举信号。
--   3. 失败 8 次后只锁该组合 15 分钟;成功仍清零并撤销全部会话。
--
-- IP 头不是强身份(可被伪造),这里只用于降低「远程锁死他人」的成本;
-- 真正的凭据仍是安全密钥。幂等,可重复执行。
-- ============================================================

create or replace function public.reset_password_custom(
  p_username text,
  p_security_key text,
  p_new_password text
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_user_id uuid;
  v_key_hash text;
  v_username_key text;
  v_headers jsonb;
  v_ip text;
  v_subject text;
  v_failures integer;
  v_locked_until timestamptz;
  v_key_ok boolean := false;
begin
  if p_security_key is null or p_security_key = '' then
    raise exception 'invalid_security_key';
  end if;
  if p_new_password is null or length(p_new_password) < 8 then
    raise exception 'weak_password';
  end if;

  v_username_key := lower(coalesce(p_username, ''));

  -- 请求头只在 PostgREST 上下文存在;取 cf-connecting-ip / x-real-ip,
  -- 最后才用 x-forwarded-for 的链尾。异常一律降级为 unknown。
  begin
    v_headers := nullif(current_setting('request.headers', true), '')::jsonb;
    v_ip := btrim(coalesce(
      v_headers ->> 'cf-connecting-ip',
      v_headers ->> 'x-real-ip',
      v_headers ->> 'x-forwarded-for',
      ''
    ));
    if v_ip like '%,%' then
      v_ip := btrim((string_to_array(v_ip, ','))[array_length(string_to_array(v_ip, ','), 1)]);
    end if;
  exception when others then
    v_ip := null;
  end;

  v_subject := v_username_key || '|' || left(coalesce(nullif(v_ip, ''), 'unknown'), 64);

  select count, locked_until into v_failures, v_locked_until
  from private.rpc_rate_window
  where bucket = 'reset_attempt' and subject = v_subject
  for update;

  v_failures := coalesce(v_failures, 0);
  if coalesce(v_locked_until, to_timestamp(0)) > now() then
    raise exception 'temporarily_locked';
  end if;

  select id into v_user_id
  from auth.users
  where raw_user_meta_data ->> 'username' = p_username
  limit 1;

  if v_user_id is not null then
    select security_key_hash into v_key_hash
    from public.profiles
    where id = v_user_id;

    v_key_ok := v_key_hash is not null
      and v_key_hash <> ''
      and v_key_hash = crypt(p_security_key, v_key_hash);
  end if;

  if not v_key_ok then
    -- 不区分「用户不存在」与「密钥错误」:两者都计数,都返回同一错误。
    insert into private.rpc_rate_window (bucket, subject, window_start, count)
    values ('reset_attempt', v_subject, now(), 1)
    on conflict (bucket, subject) do update
      set count = private.rpc_rate_window.count + 1,
          locked_until = case
            when private.rpc_rate_window.count + 1 >= 8 then now() + interval '15 minutes'
            else private.rpc_rate_window.locked_until
          end;

    if v_failures + 1 >= 8 then
      raise exception 'temporarily_locked';
    end if;
    raise exception 'invalid_security_key';
  end if;

  delete from private.rpc_rate_window
  where bucket = 'reset_attempt' and subject = v_subject;

  update auth.users
  set encrypted_password = crypt(p_new_password, gen_salt('bf', 10)),
      updated_at = now()
  where id = v_user_id;

  begin
    delete from auth.sessions where user_id = v_user_id;
  exception when undefined_table then
    null;
  end;
  begin
    delete from auth.refresh_tokens where user_id = v_user_id;
  exception when undefined_table then
    null;
  end;
end;
$$;

revoke execute on function public.reset_password_custom(text, text, text) from public;
revoke execute on function public.reset_password_custom(text, text, text) from anon;
grant execute on function public.reset_password_custom(text, text, text) to anon, authenticated;

comment on function public.reset_password_custom(text, text, text) is
  '用户名+安全密钥找回密码:按用户名+请求来源节流,未知用户与错误密钥统一报错,成功后撤销既有会话。';


-- ==========================================================================
-- [39/44] 0039_template_download_dedupe.sql
-- ==========================================================================

-- ============================================================
-- 模板下载计数去重:匿名/登录均按「主体 + 模板 + 自然日」只计一次
--
-- 0005 的 increment_template_download 对 anon 开放且无任何限制,
-- 任意脚本可以对同一模板无限调用,把 download_count 刷到任意值。
--
-- 本次改成:
--   · 登录用户:主体 = auth.uid();
--   · 游客:主体 = 请求 IP(尽力从请求头提取);
--   · 同一主体、同一模板、同一天只 +1;历史记录保留 7 天用于清理。
-- 拿不到 IP 的匿名请求不计数,避免所有无头流量挤进同一个桶。
--
-- 表在 private schema,API 角色不可达;函数仍以 security definer 执行。
-- 幂等,可重复执行。
-- ============================================================

create table if not exists private.template_download_seen (
  template_id uuid not null,
  subject text not null,
  day date not null default current_date,
  primary key (template_id, subject, day)
);

-- 仅内部使用:从 PostgREST 请求头尽力取客户端 IP;失败返回 null。
create or replace function private.request_ip()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  headers jsonb;
  ip text;
begin
  begin
    headers := nullif(current_setting('request.headers', true), '')::jsonb;
    ip := btrim(coalesce(
      headers ->> 'cf-connecting-ip',
      headers ->> 'x-real-ip',
      headers ->> 'x-forwarded-for',
      ''
    ));
    if ip like '%,%' then
      ip := btrim((string_to_array(ip, ','))[array_length(string_to_array(ip, ','), 1)]);
    end if;
    return nullif(left(ip, 64), '');
  exception when others then
    return null;
  end;
end;
$$;

revoke all on function private.request_ip() from public, anon, authenticated;

create or replace function public.increment_template_download(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_subject text;
begin
  if p_id is null then
    return;
  end if;

  if not exists (select 1 from public.templates t where t.id = p_id) then
    return;
  end if;

  if auth.uid() is not null then
    v_subject := 'u:' || auth.uid()::text;
  else
    v_subject := 'ip:' || coalesce(private.request_ip(), '');
  end if;

  -- 匿名且拿不到 IP:不计数(无法去重,宁可少计也不给刷量开口)。
  if v_subject = 'ip:' then
    return;
  end if;

  insert into private.template_download_seen(template_id, subject, day)
  values (p_id, v_subject, current_date)
  on conflict do nothing;

  if not found then
    return;
  end if;

  -- 顺手清理 7 天前的去重记录,表大小有界。
  delete from private.template_download_seen where day < current_date - 7;

  update public.templates
  set download_count = coalesce(download_count, 0) + 1
  where id = p_id;
end;
$$;

revoke execute on function public.increment_template_download(uuid) from public;
grant execute on function public.increment_template_download(uuid) to anon, authenticated;

comment on function public.increment_template_download(uuid) is
  '模板下载计数:按登录用户或游客 IP + 模板 + 自然日去重,防止匿名刷量。';


-- ==========================================================================
-- [40/44] 0040_share_owner_oracle_and_avatar_limit.sql
-- ==========================================================================

-- ============================================================
-- 1) is_work_share_owner_path:只回答「当前登录用户是否拥有该路径」
--
-- 该函数原本接受任意 p_uid,又直接授予 authenticated。登录用户只要知道
-- 一个公开分享 UUID 和一个候选用户 UUID,就能逐个确认分享归属;
-- 分享页刻意使用中性署名,这等于提供了作者去匿名化 oracle。
-- Storage 策略调用时 p_uid 恒为 auth.uid(),因此函数内部改为只认当前用户,
-- 直接 RPC 传入他人 id 时返回 false。
--
-- 2) avatars 桶补 5MB 上限。客户端 imageGuard 的 5MB 只保护 UI,
--    直接调用 Storage API 可以绕过;桶级 file_size_limit 才是服务端约束。
--
-- 幂等,可重复执行。
-- ============================================================

create or replace function public.is_work_share_owner_path(p_name text, p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_name is null or p_uid is null then false
    -- 只允许查询当前会话自己的归属;不暴露 p_uid 任意查询能力
    when p_uid is distinct from auth.uid() then false
    when split_part(p_name, '/', 1)
      !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then false
    when p_name <> split_part(p_name, '/', 1) || '/r1.png' then false
    else exists (
      select 1
      from private.work_share_owners o
      where o.share_id = split_part(p_name, '/', 1)::uuid
        and o.owner_id = auth.uid()
    )
  end;
$$;
revoke execute on function public.is_work_share_owner_path(text, uuid) from public, anon;
grant execute on function public.is_work_share_owner_path(text, uuid) to authenticated;

update storage.buckets
set file_size_limit = 5242880,
    allowed_mime_types = array['image/webp', 'image/png', 'image/jpeg']
where id = 'avatars';

comment on function public.is_work_share_owner_path(text, uuid) is
  '分享卡 Storage 路径归属:只认 auth.uid(),防止登录用户查询他人分享归属。';


-- ==========================================================================
-- [41/44] 0041_profile_hash_and_admin_mfa.sql
-- ==========================================================================

-- ============================================================
-- 1) profiles 列级 SELECT:收回 security_key_hash
--
-- profiles 的行级策略允许本人/管理员读取整行,而 security_key_hash 是
-- 用户名账号找回密码的唯一因子(bcrypt)。管理员会话若拿到整表 SELECT,
-- 就可以离线爆破所有用户的安全密钥,进而调用 reset_password_custom 接管账号。
-- 应用侧只读取 role/nickname/avatar_url/id,不需要哈希;SECURITY DEFINER
-- 函数仍以属主身份读取,不受列级授权影响。
--
-- 2) 管理员 MFA:新库默认要求 aal2;已有库只在「所有管理员都已绑定
--    已验证的 TOTP 因子」时自动开启,避免把尚未绑定的管理员锁在门外。
--    未满足条件时保持原值,由运营者在绑定后手动置 true。
--
-- 幂等,可重复执行。
-- ============================================================

-- profiles 列级授权:先收回整表 SELECT,再只授业务需要的列。
-- 注意:不能用「只 revoke security_key_hash」——表级 SELECT 授权不会被子列
-- revoke 覆盖;必须收回整表后重新授予白名单列。
revoke select on public.profiles from anon, authenticated;
grant select (id, role, created_at, nickname, avatar_url)
  on public.profiles to authenticated;

-- 新安装默认要求管理员 aal2(已有行不被这条改动)。
alter table public.security_settings
  alter column admin_require_mfa set default true;

-- 已有库:仅当白名单内每个管理员都有已验证 TOTP 时才自动开启。
do $$
begin
  if to_regclass('auth.mfa_factors') is null then
    raise notice 'skip admin MFA auto-enable: auth.mfa_factors unavailable';
    return;
  end if;

  begin
    execute $sql$
      update public.security_settings s
      set admin_require_mfa = true,
          updated_at = now()
      where s.id = true
        and exists (select 1 from public.admin_allowlist)
        and not exists (
          select 1
          from public.profiles p
          join public.admin_allowlist a on a.user_id = p.id
          where p.role = 'admin'
            and not exists (
              select 1
              from auth.mfa_factors f
              where f.user_id = p.id
                and f.factor_type = 'totp'
                and f.status = 'verified'
            )
        )
    $sql$;
  exception when undefined_table or undefined_column then
    raise notice 'skip admin MFA auto-enable: %', sqlerrm;
  end;
end;
$$;

comment on column public.profiles.security_key_hash is
  '用户名账号找回密码的安全密钥 bcrypt 哈希;仅 SECURITY DEFINER 函数可读写,API 角色无列级 SELECT。';


-- ==========================================================================
-- [42/44] 0042_contact_unread.sql
-- ==========================================================================

-- ============================================================
-- 「联系我们」未读提醒
--   · contact_thread_reads:每个参与者(登录用户 id / 游客 localStorage UUID)
--     的最后已读时间,只经 SECURITY DEFINER RPC 读写(RLS 无客户端策略)
--   · contact_unread_count:管理员在该时间之后发来的回复条数(上限 99)
--   · mark_contact_thread_read:用户打开会话页并看到内容后写回已读时间
--   · 迁移前已有的回复视为已读,避免上线瞬间给历史参与者弹出一片旧未读
-- 幂等,可重复执行。
-- ============================================================

-- ── 已读游标 ────────────────────────────────────────────────
create table if not exists public.contact_thread_reads (
  participant_id text primary key,
  last_read_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.contact_thread_reads enable row level security;
-- 不设 anon/authenticated 策略:客户端只能通过下面的 RPC 触达

-- 未读计数按 (participant, author) 过滤,补一个只含管理员回复的部分索引
create index if not exists contact_messages_admin_unread_idx
  on public.contact_messages (participant_id, created_at)
  where author = 'admin';

-- 存量线程:以最后一条消息的时间作为已读基线(已发生的对话不补发未读提醒)
insert into public.contact_thread_reads (participant_id, last_read_at, updated_at)
select participant_id, max(created_at), now()
from public.contact_messages
where participant_id is not null and participant_id <> ''
group by participant_id
on conflict (participant_id) do nothing;

-- ── 未读数 ──────────────────────────────────────────────────
-- 权限口径与 get_contact_thread 一致:
--   · 登录用户只能查自己的 participant_id;
--   · 匿名访客凭 participant_id(能力即凭证),但不能借此探测注册用户线程。
create or replace function public.contact_unread_count(p_participant_id text)
returns integer
language plpgsql security definer stable
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_last timestamptz;
  v_count integer;
begin
  if p_participant_id is null or p_participant_id = '' then
    return 0;
  end if;
  if v_uid is not null and p_participant_id <> v_uid::text then
    raise exception 'not authorized';
  end if;
  if v_uid is null then
    begin
      if exists (select 1 from auth.users where id = p_participant_id::uuid) then
        raise exception 'not authorized';
      end if;
    exception when invalid_text_representation then
      null; -- 非 uuid 形态的游客 id,继续
    end;
  end if;

  select last_read_at into v_last
    from public.contact_thread_reads
    where participant_id = p_participant_id;

  select count(*) into v_count
    from public.contact_messages
    where participant_id = p_participant_id
      and author = 'admin'
      and created_at > coalesce(v_last, 'epoch'::timestamptz);

  return least(v_count, 99);
end;
$$;
revoke execute on function public.contact_unread_count(text) from public;
grant execute on function public.contact_unread_count(text) to anon, authenticated;

-- ── 标记已读 ────────────────────────────────────────────────
create or replace function public.mark_contact_thread_read(p_participant_id text)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := now();
begin
  if p_participant_id is null or p_participant_id = '' then
    raise exception 'invalid_participant';
  end if;
  if v_uid is not null and p_participant_id <> v_uid::text then
    raise exception 'not authorized';
  end if;
  if v_uid is null then
    begin
      if exists (select 1 from auth.users where id = p_participant_id::uuid) then
        raise exception 'not authorized';
      end if;
    exception when invalid_text_representation then
      null;
    end;
  end if;

  -- 没有真实线程就不写已读游标:防止匿名调用方用随机 UUID 无限插入空行
  if not exists (select 1 from public.contact_messages where participant_id = p_participant_id) then
    return;
  end if;

  insert into public.contact_thread_reads (participant_id, last_read_at, updated_at)
  values (p_participant_id, v_now, v_now)
  on conflict (participant_id) do update
    set last_read_at = excluded.last_read_at,
        updated_at = excluded.updated_at;
end;
$$;
revoke execute on function public.mark_contact_thread_read(text) from public;
grant execute on function public.mark_contact_thread_read(text) to anon, authenticated;


-- ==========================================================================
-- [43/44] 0043_access_cards.sql
-- ==========================================================================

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


-- ==========================================================================
-- [44/44] 0044_permanent_cards.sql
-- ==========================================================================

-- ============================================================
-- 永久卡密支持(Permanent Access Cards)
--   · duration_days = 0 表示永久卡:兑换后 expires_at 为 null,
--     check_access_code 视为长期有效,前端不再倒计时。
--   · 本文件为增量迁移:修改 0043 的约束(1..3650 -> 0..3650),
--     并重建 4 个受影响的函数。可重复执行,不修改任何卡密数据。
-- 用法:Supabase → SQL Editor → New query → 粘贴全文 → Run
-- ============================================================

-- ① 放宽天数约束:0 = 永久
do $$
declare
  c record;
begin
  for c in
    select conname from pg_constraint
    where conrelid = 'public.access_cards'::regclass
      and contype = 'c'
      and pg_get_constraintdef(oid) ilike '%duration_days%'
  loop
    execute format('alter table public.access_cards drop constraint %I', c.conname);
  end loop;
end $$;

alter table public.access_cards
  add constraint access_cards_duration_days_check
  check (duration_days between 0 and 3650);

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

-- ② 刷新 PostgREST schema 缓存:否则 API 端仍调用旧函数定义,
--    会把永久卡的 0 天 clamp 成 1 天(表现为「永久卡只有一天」)。
notify pgrst, 'reload schema';

-- ============================================================================
-- 0045 卡密批量删除(Bulk Delete Access Cards)
--   · 新增 admin_delete_access_cards(p_codes text[]) RPC,仅管理员可调用
--   · 传规范化后的卡密数组;库内用 normalize_access_code 匹配,兼容连字符
-- ============================================================================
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

notify pgrst, 'reload schema';

-- ==========================================================================
-- [46/46] 0046_fix_storage_direct_delete.sql
-- ==========================================================================

-- 修复 Supabase 新版 Storage 保护：禁止 SQL 直删 storage.objects。
-- 保留全部数据库行清理与状态变更，移除 SQL 直删 storage.objects。
-- 头像/分享卡对象文件如需回收，请到 Supabase Dashboard → Storage 用 API/界面删除。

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

  if v_email is not null then
    insert into public.removed_accounts(email, username, reason)
    values (v_email, v_username, 'deleted')
    on conflict (email) do update
      set username = excluded.username,
          reason = 'deleted',
          removed_at = now();
  end if;

  insert into public.admin_audit_log (actor, actor_email, action, target, target_email, detail)
  values (
    auth.uid(),
    (select email::text from auth.users where id = auth.uid()),
    'user_delete',
    p_user_id,
    v_email,
    jsonb_build_object('username', v_username)
  );

  delete from public.work_shares s
  using private.work_share_owners w
  where w.owner_id = p_user_id
    and s.id = w.share_id;

  delete from public.contact_messages
  where participant_id = p_user_id::text;

  delete from public.contact_participants
  where participant_id = p_user_id::text;

  delete from public.works where user_id = p_user_id;
  delete from public.profiles where id = p_user_id;
  delete from auth.users where id = p_user_id;
end;
$$;

revoke execute on function public.admin_delete_user(uuid) from public;
grant execute on function public.admin_delete_user(uuid) to authenticated;

comment on function public.admin_delete_user(uuid) is
  '管理员删除用户：清理分享/留言/works/profiles/auth.users；不直删 storage.objects，对象文件需走 Storage API。拒绝删除管理员。';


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
end;
$$;

revoke execute on function public.revoke_work_share(uuid) from public, anon;
grant execute on function public.revoke_work_share(uuid) to authenticated;

comment on function public.revoke_work_share(uuid) is
  '撤销分享：将分享标记为 revoked；不直删 storage.objects，公开卡片对象需走 Storage API 回收。';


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

  insert into public.work_share_moderation_log (share_id, actor_id, action, reason)
  values (p_share_id, auth.uid(), 'freeze', v_reason);
end;
$$;

revoke execute on function public.admin_freeze_work_share(uuid, text) from public, anon;
grant execute on function public.admin_freeze_work_share(uuid, text) to authenticated;

comment on function public.admin_freeze_work_share(uuid, text) is
  '管理员冻结分享：标记 revoked 并写审计；不直删 storage.objects，公开卡片对象需走 Storage API 回收。';

notify pgrst, 'reload schema';

-- ============================================================================
-- 全部迁移执行完毕。下一步：
--   1. Project Settings → API 复制 Project URL 和 anon/public key
--   2. 在 Vercel 项目 Settings → Environment Variables 配置：
--        VITE_SUPABASE_URL  = Project URL
--        VITE_SUPABASE_ANON_KEY = anon/public key
--   3. 设置管理员：SQL Editor 执行 select public.admin_grant_by_email('你的邮箱');
--   4. 重新部署站点，进入 /admin → 卡密管理 发卡
-- ============================================================================
