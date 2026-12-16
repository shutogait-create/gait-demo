-- ============================================================
-- オーナー画面の2段階認証を「データベース側でも」必須にする（2026-12-16）
-- ※ 先にオーナー画面で2段階認証（認証アプリ）の登録を済ませてから Run してください。
--   登録前に Run すると、オーナー画面でデータが読めなくなります（その場合は下の「元に戻す」を Run）。
-- 仕組み：オーナーのアカウントは「パスワード＋6桁コード（aal2）」でログインした時だけ、
--         すべての表を読み書きできる。パスワードだけ盗まれても、データは1件も見えない。
--         お客さま（会員）の動きは今までどおり（影響なし）。
-- ============================================================

-- ロールだけを見る判定（RLSを通らない）
create or replace function public.gait_role_owner()
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles where id = auth.uid() and role = 'owner');
$$;
revoke all on function public.gait_role_owner() from public, anon;
grant execute on function public.gait_role_owner() to authenticated;

-- オーナー用の関数（会員一覧・回数券・LTV など）も aal2 必須に
create or replace function public.gait_is_owner()
returns boolean language sql stable security definer set search_path = public as $$
  select public.gait_role_owner() and coalesce(auth.jwt()->>'aal','') = 'aal2';
$$;

-- すべての表に「オーナーなら aal2 必須」の制限ポリシー（RESTRICTIVE）をかける
do $$
declare r record;
begin
  for r in select tablename from pg_tables where schemaname = 'public' loop
    execute format('drop policy if exists owner_requires_mfa on public.%I', r.tablename);
    execute format($p$create policy owner_requires_mfa on public.%I as restrictive for all to authenticated
                     using (not public.gait_role_owner() or coalesce(auth.jwt()->>'aal','') = 'aal2')
                     with check (not public.gait_role_owner() or coalesce(auth.jwt()->>'aal','') = 'aal2')$p$, r.tablename);
  end loop;
end $$;

-- ------------------------------------------------------------
-- 元に戻す（困ったときだけ。下の5行の先頭の -- を消して Run）
-- do $$ declare r record; begin
--   for r in select tablename from pg_tables where schemaname='public' loop
--     execute format('drop policy if exists owner_requires_mfa on public.%I', r.tablename); end loop; end $$;
-- create or replace function public.gait_is_owner() returns boolean language sql stable security definer set search_path = public as $q$
--   select exists(select 1 from public.profiles where id = auth.uid() and role = 'owner'); $q$;
