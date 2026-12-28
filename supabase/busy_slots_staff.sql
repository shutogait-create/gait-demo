-- 2026-12-28 飯田さんだけが担当の日（日曜の出勤日）に、宗田のGoogleカレンダー由来の予定で枠が閉じないようにする
-- busy_slots と同じ「埋まり」を、担当（staff_id）と出どころ（src）つきで返す。予約画面は飯田のみの日だけこれを使う
create or replace function public.busy_slots_staff(p_from timestamptz, p_to timestamptz)
returns table(starts_at timestamptz, duration_min int, staff_id int, src text)
language sql stable security definer set search_path = public as $$
  select b.starts_at, coalesce(b.duration_min, 60), b.staff_id, coalesce(b.source, 'app')
    from bookings b
   where b.starts_at < p_to
     and b.starts_at + make_interval(mins => coalesce(b.duration_min, 60)) > p_from
     and b.cancelled_at is null
     and coalesce(b.status, '') not in ('cancelled', 'canceled')
     and b.moved_to_id is null
  union all
  select i.starts_at, greatest(1, (extract(epoch from (i.ends_at - i.starts_at)) / 60)::int), null::int, 'inbox'
    from gcal_inbox i
   where i.status = 'pending' and i.starts_at < p_to and i.ends_at > p_from;
$$;
grant execute on function public.busy_slots_staff(timestamptz, timestamptz) to anon, authenticated;
