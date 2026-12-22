-- 84부 일정표 v21: 내 일정 알림함 — 내 일정이 추가·변경·삭제되면 앱 안에도 남김 (내 일정 탭의 숫자)
--   · 폰 알림을 켜지 않은 사람도 앱에서 볼 수 있음. 폰 알림(notify 함수)은 그대로.
--   · 관리자가 앱에서 저장할 때: 앱이 notice_post 를 부름 (본인이 한 것은 본인에게 남기지 않음)
--   · 엑셀 연동: 반영 기록(xl_log.notify)이 생길 때 자동으로 남김
--   · 읽으면 notices_read 로 읽음 처리. 60일 지난 것은 새 알림이 들어올 때 지움.

create table if not exists public.notices (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  event_id uuid references public.events (id) on delete set null,
  kind text not null check (kind in ('a', 'u', 'd')),          -- 추가 / 변경 / 삭제(내가 빠진 것 포함)
  label text not null check (char_length(label) between 1 and 120),   -- 거래처 + 업무
  s date, e date,                                              -- 내 투입 기간
  os date, oe date,                                            -- 기간이 바뀌었을 때 예전 기간
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index if not exists notices_user_unread on public.notices (user_id, id desc) where read_at is null;

alter table public.notices enable row level security;
drop policy if exists notices_select on public.notices;
create policy notices_select on public.notices for select to authenticated using (user_id = (select auth.uid()));
-- 넣기·고치기·지우기 정책은 두지 않음: 아래 함수로만 바뀜
revoke all on public.notices from anon, authenticated;
grant select on public.notices to authenticated;

-- 관리자가 앱에서 일정을 저장한 뒤 부름. p_kind: assign(새로 배정) / update(일정이 바뀜) / remove(배정에서 빠짐)
create or replace function public.notice_post(p_event uuid, p_users uuid[], p_kind text) returns int
language plpgsql security definer set search_path = '' as $$
declare v_lab text; v_s date; v_e date; n int;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  if p_kind not in ('assign', 'update', 'remove') then raise exception 'bad kind' using errcode = '22023'; end if;
  select coalesce(nullif(btrim(coalesce(c.name, '') || ' ' || e.title), ''), case e.type when 'leave' then '휴가' else '일정' end), e.start_date, e.end_date
    into v_lab, v_s, v_e from public.events e left join public.clients c on c.id = e.client_id where e.id = p_event;
  if v_lab is null then return 0; end if;
  delete from public.notices where created_at < now() - interval '60 days';
  if p_kind = 'remove' then      -- 지금은 배정돼 있지 않은 사람에게만
    insert into public.notices (user_id, event_id, kind, label, s, e)
    select p.id, p_event, 'd', left(v_lab, 120), v_s, v_e from public.profiles p
     where p.id = any (p_users) and p.id <> (select auth.uid()) and p.approved and p.left_at is null
       and not exists (select 1 from public.event_members m where m.event_id = p_event and m.user_id = p.id);
  else                           -- 실제로 배정된 사람에게만
    insert into public.notices (user_id, event_id, kind, label, s, e)
    select m.user_id, p_event, case p_kind when 'assign' then 'a' else 'u' end, left(v_lab, 120), coalesce(m.start_date, v_s), coalesce(m.end_date, v_e)
      from public.event_members m join public.profiles p on p.id = m.user_id and p.approved and p.left_at is null
     where m.event_id = p_event and m.user_id = any (p_users) and m.user_id <> (select auth.uid());
  end if;
  get diagnostics n = row_count;
  return n;
end; $$;
revoke all on function public.notice_post(uuid, uuid[], text) from public, anon;
grant execute on function public.notice_post(uuid, uuid[], text) to authenticated;

-- 내 알림을 모두 읽음으로
create or replace function public.notices_read() returns void
language sql security definer set search_path = '' as $$
  update public.notices set read_at = now() where user_id = (select auth.uid()) and read_at is null;
$$;
revoke all on function public.notices_read() from public, anon;
grant execute on function public.notices_read() to authenticated;

-- 엑셀 연동: 반영 기록에 알릴 내역이 생기면 알림함에도 남김. 내역 모양은 v19 의 notify 그대로
--   {"<user_id>": {"items": [["a"|"u"|"d", 이름, 시작, 끝(, 예전 시작, 예전 끝)], …]}}
create or replace function public.xl_log_notices() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.notify is null or (tg_op = 'UPDATE' and old.notify is not null) then return new; end if;
  delete from public.notices where created_at < now() - interval '60 days';
  insert into public.notices (user_id, kind, label, s, e, os, oe)
  select p.id, i.v->>0, left(coalesce(nullif(i.v->>1, ''), '일정'), 120), (i.v->>2)::date, (i.v->>3)::date, (i.v->>4)::date, (i.v->>5)::date
    from jsonb_each(new.notify) kv
    join public.profiles p on p.id::text = kv.key and p.approved and p.left_at is null
    cross join lateral jsonb_array_elements(coalesce(kv.value->'items', '[]'::jsonb)) with ordinality i(v, n)
   where i.v->>0 in ('a', 'u', 'd')
   order by kv.key, i.n;
  return new;
end; $$;
revoke all on function public.xl_log_notices() from public, anon, authenticated;
drop trigger if exists xl_log_notices on public.xl_log;
create trigger xl_log_notices after insert or update of notify on public.xl_log for each row execute function public.xl_log_notices();

-- 한 사람의 내역을 한 번에 서른 건까지 남김 (v19 는 여덟 건. 폰 알림에는 지금처럼 다섯 건까지만 나감)
create or replace function public.xl_note(p jsonb, p_uid text, p_k text, p_item jsonb) returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_set(coalesce(p, '{}'::jsonb), array[p_uid], c.cur || jsonb_build_object(p_k, coalesce((c.cur->>p_k)::int, 0) + 1,
    'items', case when jsonb_array_length(coalesce(c.cur->'items', '[]'::jsonb)) < 30 then coalesce(c.cur->'items', '[]'::jsonb) || jsonb_build_array(p_item) else c.cur->'items' end))
    from (select coalesce(p->p_uid, '{"a":0,"u":0,"d":0}'::jsonb) as cur) c;
$$;
revoke all on function public.xl_note(jsonb, text, text, jsonb) from public, anon, authenticated;
