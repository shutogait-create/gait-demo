-- ============================================================
-- 回数券 v2（2026-12-16）
--  ① 回数券の販売：回数券＋支払い（いつ・いくら・何で）を1回の操作でまとめて記録
--  ② 回数券の消化：1回ずつ確実に減らす（同時に押しても二重に減らない）
--  ③ 残り1回になったら、オーナーのGmailに「【gait】回数券 残り1回」メール
--  ④ お客さまごとのLTV（支払いの合計・初回・最終・来店回数）を返す関数
-- Supabase → SQL Editor に全文を貼って「Run」（何度実行しても壊れません）
-- ============================================================

-- 回数券に「支払い方法・支払日・支払いの記録」をひもづける列
alter table public.tickets  add column if not exists paid_method text;
alter table public.tickets  add column if not exists paid_at     date;
alter table public.tickets  add column if not exists payment_id  bigint;
alter table public.tickets  add column if not exists note        text;
alter table public.payments add column if not exists ticket_id   bigint references public.tickets(id) on delete set null;
alter table public.payments add column if not exists memo        text;

-- オーナーかどうか（ロールだけ・2段階認証の前でも判定できる）
create or replace function public.gait_role_owner()
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles where id = auth.uid() and role = 'owner');
$$;
revoke all on function public.gait_role_owner() from public, anon;
grant execute on function public.gait_role_owner() to authenticated;

-- 2段階認証（aal2）まで済んだオーナーか
create or replace function public.gait_is_owner_aal2()
returns boolean language sql stable security definer set search_path = public as $$
  select public.gait_is_owner() and coalesce(auth.jwt()->>'aal','') = 'aal2';
$$;
revoke all on function public.gait_is_owner_aal2() from public, anon;
grant execute on function public.gait_is_owner_aal2() to authenticated;

-- ① 販売
create or replace function public.owner_ticket_sell(
  p_member uuid, p_kind text, p_total int, p_price int,
  p_method text, p_paid_at date, p_expires date default null, p_note text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_tid bigint; v_pid bigint; v_rate numeric; v_cat int;
begin
  if not public.gait_is_owner() then raise exception 'owner only'; end if;
  if p_total is null or p_total < 1 or p_total > 100 then raise exception '回数が不正です'; end if;
  if p_price is null or p_price < 0 then raise exception '金額が不正です'; end if;
  v_rate := case p_method when 'airpay_card' then 0.0324 when 'paypay' then 0.0198 else 0 end;
  select id into v_cat from public.categories order by id limit 1;
  insert into public.tickets(member_id, kind, total, left_count, price, issued_at, expires_at, paid_method, paid_at, note)
    values (p_member, p_kind, p_total, p_total, p_price, coalesce(p_paid_at, current_date), p_expires, p_method, coalesce(p_paid_at, current_date), p_note)
    returning id into v_tid;
  insert into public.payments(member_id, amount, method, fee_rate, fee_amount, category_id, paid_at, ticket_id, memo)
    values (p_member, p_price, p_method, v_rate, round(p_price * v_rate), v_cat, coalesce(p_paid_at, current_date), v_tid, p_kind || ' ' || p_total || '回券')
    returning id into v_pid;
  update public.tickets set payment_id = v_pid where id = v_tid;
  return v_tid;
end $$;
revoke all on function public.owner_ticket_sell(uuid,text,int,int,text,date,date,text) from public, anon;
grant execute on function public.owner_ticket_sell(uuid,text,int,int,text,date,date,text) to authenticated;

-- ② 消化（残りが0なら止める）。戻り値＝消化後の残り
create or replace function public.owner_ticket_use(p_ticket bigint, p_booking bigint default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_left int;
begin
  if not public.gait_is_owner() then raise exception 'owner only'; end if;
  update public.tickets set left_count = left_count - 1
    where id = p_ticket and left_count > 0 returning left_count into v_left;
  if v_left is null then raise exception '残りがありません'; end if;
  insert into public.ticket_uses(ticket_id, booking_id) values (p_ticket, p_booking);
  return v_left;
end $$;
revoke all on function public.owner_ticket_use(bigint,bigint) from public, anon;
grant execute on function public.owner_ticket_use(bigint,bigint) to authenticated;

-- 直前の消化を取り消す
create or replace function public.owner_ticket_undo(p_ticket bigint)
returns int language plpgsql security definer set search_path = public as $$
declare v_use bigint; v_left int;
begin
  if not public.gait_is_owner() then raise exception 'owner only'; end if;
  select id into v_use from public.ticket_uses where ticket_id = p_ticket and coalesce(undone,false) = false order by id desc limit 1;
  if v_use is null then raise exception '取り消せる消化がありません'; end if;
  update public.ticket_uses set undone = true where id = v_use;
  update public.tickets set left_count = least(left_count + 1, total) where id = p_ticket returning left_count into v_left;
  return v_left;
end $$;
revoke all on function public.owner_ticket_undo(bigint) from public, anon;
grant execute on function public.owner_ticket_undo(bigint) to authenticated;

-- 移行用：残り回数をそのまま合わせる（今のシートから取り込むとき）
create or replace function public.owner_ticket_set_left(p_ticket bigint, p_left int)
returns int language plpgsql security definer set search_path = public as $$
declare v_left int;
begin
  if not public.gait_is_owner() then raise exception 'owner only'; end if;
  update public.tickets set left_count = greatest(0, least(p_left, total)) where id = p_ticket returning left_count into v_left;
  return v_left;
end $$;
revoke all on function public.owner_ticket_set_left(bigint,int) from public, anon;
grant execute on function public.owner_ticket_set_left(bigint,int) to authenticated;

-- ③ 残り1回になったらメール（会計連携のウェブアプリ action=notify を使う）
create or replace function private.notify_ticket_low()
returns trigger language plpgsql security definer set search_path = public, private, net as $$
declare v_url text; v_tok text; v_name text; v_tel text;
begin
  if not (new.left_count = 1 and coalesce(old.left_count, 99) > 1) then return new; end if;
  select value into v_url from private.app_settings where key = 'kaikei_url';
  select value into v_tok from private.app_settings where key = 'kaikei_token';
  if coalesce(v_url,'') = '' then return new; end if;
  select coalesce(nullif(full_name,''), nullif(nickname,'')), tel into v_name, v_tel from public.profiles where id = new.member_id;
  perform net.http_post(url := v_url,
    body := jsonb_build_object('action','notify','token',v_tok,'kind','回数券 残り1回',
      'name', coalesce(v_name,'（名前なし）'), 'tel', coalesce(v_tel,''),
      'menu', new.kind || ' ' || new.total || '回券（残り1回）',
      'note', '次回の来店で使い切ります。継続のご案内をどうぞ。'),
    headers := '{"Content-Type":"application/json"}'::jsonb);
  return new;
exception when others then return new;
end $$;
drop trigger if exists trg_notify_ticket_low on public.tickets;
create trigger trg_notify_ticket_low after update of left_count on public.tickets
  for each row execute function private.notify_ticket_low();

-- ④ LTV（お客さまごと）：支払いの合計・回数・初回・最終・来店回数
create or replace function public.owner_ltv()
returns table(member_id uuid, name text, kana text, total_paid bigint, pay_count int,
              first_paid date, last_paid date, visits int, last_visit date, tickets_left int)
language sql stable security definer set search_path = public as $$
  select p.id, coalesce(nullif(p.full_name,''), p.nickname), p.kana,
         coalesce(sum(distinct_pay.amount),0)::bigint, count(distinct_pay.id)::int,
         min(distinct_pay.paid_at)::date, max(distinct_pay.paid_at)::date,
         (select count(*) from public.bookings b where b.member_id = p.id and b.status <> 'cancelled' and b.starts_at < now() and coalesce(b.source,'') <> 'block')::int,
         (select max(b.starts_at)::date from public.bookings b where b.member_id = p.id and b.status <> 'cancelled' and b.starts_at < now()),
         (select coalesce(sum(t.left_count),0) from public.tickets t where t.member_id = p.id)::int
  from public.profiles p
  left join public.payments distinct_pay on distinct_pay.member_id = p.id
  where public.gait_is_owner() and coalesce(p.role,'member') <> 'owner'
  group by p.id;
$$;
revoke all on function public.owner_ltv() from public, anon;
grant execute on function public.owner_ltv() to authenticated;
