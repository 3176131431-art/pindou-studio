-- ============================================================================
-- 拼豆 Studio · 永久卡诊断脚本
-- 用途：排查「永久卡仍显示 1 天」的问题。
-- 操作：Supabase → SQL Editor → New query → 粘贴全文 → Run
-- 把运行结果（这几条查询的输出）截图或复制发回即可定位。
-- 说明：本脚本只读，不修改任何数据。
-- ============================================================================

-- 【1】看浏览器地址栏确认项目：必须是
--     https://supabase.com/dashboard/project/cpzfwvcwylxfdzdbdifx/...
--     中间那串 ref 不对，就是进错项目了（这是最常见原因）。

-- 【2】确认这个库里有多少张卡。把这个数字和你后台看到的卡总数对比：
--     数量对不上 = 你在错误的库里执行了脚本。
select count(*) as total_cards from public.access_cards;

-- 【3】关键：看生成函数里 v_days 那一行
--     新版(支持永久)应显示： least(greatest(coalesce(p_duration_days, 0), 0), 3650)
--     旧版(不支持)会显示：  least(greatest(coalesce(p_duration_days, 1), 1), 3650)
select p.proname,
       (regexp_match(p.prosrc, 'v_days integer := [^;]+;'))[1] as v_days_line
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname = 'admin_create_access_cards';

-- 【4】看 duration_days 的约束
--     新版应显示：CHECK ((duration_days >= 0) AND (duration_days <= 3650))
--     旧版会显示：CHECK ((duration_days >= 1) AND (duration_days <= 3650))
select pg_get_constraintdef(oid) as constraint_def
from pg_constraint
where conrelid = 'public.access_cards'::regclass
  and contype = 'c'
  and pg_get_constraintdef(oid) like '%duration_days%';

-- 【5】最近生成的 5 张卡：看 duration_days 实际存了几天
--     如果新生成的永久卡这里 duration_days = 1，说明函数没更新
select code, duration_days, note, created_at
from public.access_cards
order by created_at desc
limit 5;

-- 【6】是否在正确的项目里执行过修复：看 check 函数是否返回 permanent
--     (只需知道函数体里有没有 permanent 关键字)
select p.proname,
       (p.prosrc like '%permanent%') as has_permanent_support
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('check_access_code', 'redeem_access_code');
