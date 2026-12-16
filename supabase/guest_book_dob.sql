-- ============================================================
-- 予約ページで生年月日も受け取り、新規予約メールに「電話番号」「年齢」を載せる（2026-12-04）
--  ① bookings に guest_dob（予約時に入力された生年月日）列を追加
--  ② guest_book_dob：今までの guest_book を呼んで、同じ処理の中で生年月日を保存
--     （同じ電話番号の顧客で生年月日が空なら、そこにも入れる）
--  ③ booking_customer_age：メール用に年齢を返す（予約時の生年月日も見る）
--  使い方: Supabase → SQL Editor に全文を貼り、13行目の <SECRET> を合言葉に差し替えて Run
--         合言葉＝Apps Script「gait カレンダー連携」の SHARED_SECRET（22行目あたり）と同じ文字
-- ============================================================
create schema if not exists private;
create table if not exists private.app_settings (key text primary key, value text not null, note text);
insert into private.app_settings(key, value, note) values
  ('hook_secret', '<SECRET>', 'Apps Script「gait カレンダー連携」の SHARED_SECRET')
on conflict (key) do update set value = excluded.value;

alter table public.bookings add column if not exists guest_dob date;

create or replace function public.guest_book_dob(
  p_name text, p_tel text, p_menu_id integer, p_staff_id integer,
  p_starts_at timestamptz, p_policy text, p_note text, p_dob date)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare r jsonb; v_tel text := regexp_replace(coalesce(p_tel,''), '\D', '', 'g'); v_id bigint;
begin
  if p_dob is null or p_dob < date '1900-01-01' or p_dob > (now() at time zone 'Asia/Tokyo')::date then
    return jsonb_build_object('ok', false, 'reason', 'dob');
  end if;
  r := (public.guest_book(p_name => p_name, p_tel => p_tel, p_menu_id => p_menu_id, p_staff_id => p_staff_id,
                          p_starts_at => p_starts_at, p_policy => p_policy, p_note => p_note))::jsonb;
  if coalesce((r->>'ok')::boolean, false) then
    select b.id into v_id from public.bookings b
     where regexp_replace(coalesce(b.guest_tel,''), '\D', '', 'g') = v_tel
       and b.starts_at = p_starts_at
     order by b.created_at desc nulls last limit 1;
    if v_id is not null then
      update public.bookings set guest_dob = p_dob where id = v_id;
    end if;
    update public.profiles set dob = p_dob
     where regexp_replace(coalesce(tel,''), '\D', '', 'g') = v_tel and dob is null;
  end if;
  return r;
end $$;
revoke all on function public.guest_book_dob(text,text,integer,integer,timestamptz,text,text,date) from public;
grant execute on function public.guest_book_dob(text,text,integer,integer,timestamptz,text,text,date) to anon, authenticated;

create or replace function public.booking_customer_age(p_secret text, p_booking_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_secret text; v_dob date; v_member uuid; v_tel text; v_ptel text;
begin
  select value into v_secret from private.app_settings where key = 'hook_secret';
  if coalesce(v_secret,'') = '' or p_secret is distinct from v_secret then
    return jsonb_build_object('ok', false);
  end if;
  select b.member_id, regexp_replace(coalesce(b.guest_tel,''), '\D', '', 'g'), b.guest_dob
    into v_member, v_tel, v_dob
    from public.bookings b where b.id = p_booking_id;
  if v_dob is null and v_member is not null then
    begin select p.dob::date into v_dob from public.profiles p where p.id = v_member; exception when others then v_dob := null; end;
  end if;
  if v_member is not null and coalesce(v_tel,'') = '' then
    begin select regexp_replace(coalesce(p.tel,''), '\D', '', 'g') into v_ptel from public.profiles p where p.id = v_member; exception when others then v_ptel := null; end;
    v_tel := coalesce(v_ptel,'');
  end if;
  if v_dob is null and coalesce(v_tel,'') <> '' then
    begin
      select p.dob::date into v_dob from public.profiles p
       where regexp_replace(coalesce(p.tel,''), '\D', '', 'g') = v_tel and p.dob is not null
       order by p.created_at desc nulls last limit 1;
    exception when others then v_dob := null; end;
  end if;
  if v_dob is null then
    return jsonb_build_object('ok', true, 'age', null, 'dob', null, 'tel', nullif(v_tel,''));
  end if;
  return jsonb_build_object('ok', true,
    'age', extract(year from age((now() at time zone 'Asia/Tokyo')::date, v_dob))::int,
    'dob', to_char(v_dob, 'YYYY/MM/DD'),
    'tel', nullif(v_tel,''));
end $$;
revoke all on function public.booking_customer_age(text, bigint) from public;
grant execute on function public.booking_customer_age(text, bigint) to anon, authenticated;
