-- 回数券 v3（2026-12-16）
-- ・券ごとに「1回で使う数」（親子で使う券＝2）と「出張のレンタル代」を持てるように
-- ・券の中身（何円・何回券・支払った日・支払い方法）をあとから直せるように
-- ・「要確認」リスト（決済と照らし合わせて確認が必要なもの）
-- 実行：SQL Editor に貼って Run（宗田さん）

alter table public.tickets     add column if not exists per_use    int not null default 1;
alter table public.tickets     add column if not exists rental_fee int not null default 0;
alter table public.ticket_uses add column if not exists used_count int not null default 1;

-- 消化：p_count を省略すると券の per_use の数だけ使う
drop function if exists public.owner_ticket_use(bigint, bigint);
create or replace function public.owner_ticket_use(p_ticket bigint, p_booking bigint default null, p_count int default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_left int; v_n int;
begin
  if not public.gait_is_owner() then raise exception 'owner only'; end if;
  select coalesce(p_count, per_use, 1) into v_n from public.tickets where id = p_ticket;
  if v_n is null or v_n < 1 or v_n > 10 then raise exception '使う数が不正です'; end if;
  update public.tickets set left_count = left_count - v_n
    where id = p_ticket and left_count >= v_n returning left_count into v_left;
  if v_left is null then raise exception '残りが足りません'; end if;
  insert into public.ticket_uses(ticket_id, booking_id, used_count) values (p_ticket, p_booking, v_n);
  return v_left;
end $$;
revoke all on function public.owner_ticket_use(bigint,bigint,int) from public, anon;
grant execute on function public.owner_ticket_use(bigint,bigint,int) to authenticated;

-- 直前の消化を取り消す（2回分使っていたら2回分戻す）
create or replace function public.owner_ticket_undo(p_ticket bigint)
returns int language plpgsql security definer set search_path = public as $$
declare v_use bigint; v_n int; v_left int;
begin
  if not public.gait_is_owner() then raise exception 'owner only'; end if;
  select id, coalesce(used_count,1) into v_use, v_n from public.ticket_uses
    where ticket_id = p_ticket and coalesce(undone,false) = false order by id desc limit 1;
  if v_use is null then raise exception '取り消せる消化がありません'; end if;
  update public.ticket_uses set undone = true where id = v_use;
  update public.tickets set left_count = least(left_count + v_n, total) where id = p_ticket returning left_count into v_left;
  return v_left;
end $$;
revoke all on function public.owner_ticket_undo(bigint) from public, anon;
grant execute on function public.owner_ticket_undo(bigint) to authenticated;

-- 券の中身を直す（昔の値段・回数の人、移行のとき）
create or replace function public.owner_ticket_update(
  p_ticket bigint, p_kind text, p_total int, p_left int, p_price int,
  p_method text, p_paid_at date, p_expires date, p_per_use int, p_rental_fee int, p_note text)
returns int language plpgsql security definer set search_path = public as $$
declare v_left int;
begin
  if not public.gait_is_owner() then raise exception 'owner only'; end if;
  if p_total is null or p_total < 1 or p_total > 200 then raise exception '回数が不正です'; end if;
  update public.tickets set
      kind = coalesce(nullif(p_kind,''), kind), total = p_total,
      left_count = greatest(0, least(coalesce(p_left, left_count), p_total)),
      price = p_price, paid_method = nullif(p_method,''), paid_at = p_paid_at, expires_at = p_expires,
      per_use = greatest(1, least(coalesce(p_per_use,1), 10)), rental_fee = greatest(0, coalesce(p_rental_fee,0)),
      note = p_note
    where id = p_ticket returning left_count into v_left;
  if v_left is null then raise exception '券が見つかりません'; end if;
  return v_left;
end $$;
revoke all on function public.owner_ticket_update(bigint,text,int,int,int,text,date,date,int,int,text) from public, anon;
grant execute on function public.owner_ticket_update(bigint,text,int,int,int,text,date,date,int,int,text) to authenticated;

-- 残り1回のお知らせ：2回ずつ使う券でも「1回以下になった時」に届くように
create or replace function private.notify_ticket_low()
returns trigger language plpgsql security definer set search_path = public, private, net as $$
declare v_url text; v_tok text; v_name text; v_tel text;
begin
  if not (new.left_count <= greatest(coalesce(new.per_use,1),1) and coalesce(old.left_count, 99) > greatest(coalesce(new.per_use,1),1)) then return new; end if;
  select value into v_url from private.app_settings where key = 'kaikei_url';
  select value into v_tok from private.app_settings where key = 'kaikei_token';
  if coalesce(v_url,'') = '' then return new; end if;
  select coalesce(nullif(full_name,''), nullif(nickname,'')), tel into v_name, v_tel from public.profiles where id = new.member_id;
  perform net.http_post(url := v_url,
    body := jsonb_build_object('action','notify','token',v_tok,'kind','回数券 残りわずか',
      'name', coalesce(v_name,'（名前なし）'), 'tel', coalesce(v_tel,''),
      'menu', new.kind || ' ' || new.total || '回券（残り' || new.left_count || '回）',
      'note', '次回の来店で使い切ります。継続のご案内をどうぞ。'),
    headers := '{"Content-Type":"application/json"}'::jsonb);
  return new;
exception when others then return new;
end $$;

-- 要確認リスト
create table if not exists public.ticket_checks(
  id bigserial primary key,
  member_id uuid references public.profiles(id) on delete set null,
  who text,
  ticket_id bigint references public.tickets(id) on delete set null,
  happened_on date,
  amount int,
  method text,
  detail text not null,
  status text not null default 'open',
  answer text,
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);
alter table public.ticket_checks enable row level security;
drop policy if exists ticket_checks_owner on public.ticket_checks;
create policy ticket_checks_owner on public.ticket_checks for all to authenticated
  using (public.gait_is_owner()) with check (public.gait_is_owner());

-- 初期の要確認リスト（お客様の名前・金額）は本番DBに直接投入済み。個人情報のためリポジトリには載せない。

create or replace function public.owner_check_resolve(p_id bigint, p_answer text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.gait_is_owner() then raise exception 'owner only'; end if;
  update public.ticket_checks set status = 'done', answer = p_answer, resolved_at = now() where id = p_id;
end $$;
revoke all on function public.owner_check_resolve(bigint,text) from public, anon;
grant execute on function public.owner_check_resolve(bigint,text) to authenticated;
