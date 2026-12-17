-- 片脚立位時間の記録（2026-12-17）
-- お客様ごとに、日付・左右・床（柔らかい/硬い）の秒数をためる。オーナーだけが読み書きできる。
create table if not exists public.balance_tests(
  id bigserial primary key,
  member_id uuid not null references public.profiles(id) on delete cascade,
  test_date date not null,
  left_soft numeric(6,2), right_soft numeric(6,2),
  left_hard numeric(6,2), right_hard numeric(6,2),
  note text,
  created_at timestamptz not null default now(),
  unique (member_id, test_date)
);
alter table public.balance_tests enable row level security;
drop policy if exists balance_tests_owner on public.balance_tests;
create policy balance_tests_owner on public.balance_tests for all to authenticated
  using (public.gait_is_owner()) with check (public.gait_is_owner());
drop policy if exists owner_requires_mfa on public.balance_tests;
create policy owner_requires_mfa on public.balance_tests as restrictive for all to authenticated
  using (not public.gait_role_owner() or coalesce(auth.jwt()->>'aal','') = 'aal2')
  with check (not public.gait_role_owner() or coalesce(auth.jwt()->>'aal','') = 'aal2');
