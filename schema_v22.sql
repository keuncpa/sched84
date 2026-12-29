-- 84부 일정표 v22 — 작성자도 참여자 지정 + 거래처 없는 개인 일정은 작성자만 조회
-- schema_v21.sql 까지 실행한 프로젝트에 "추가로" 한 번 실행합니다. 여러 번 실행해도 됩니다.
-- 규칙 요약
--   1) 참여자(팀원 배정)를 넣고 빼고 고치는 것: 관리자, 그리고 그 일정을 만든 사람(거래처가 지정된 일정일 때)
--      배정 알림(폰 알림·앱 안 알림함)도 같은 사람이 보낼 수 있음
--   2) 일정 조회: 승인된 부서원 가운데
--        · 내가 만든 일정은 언제나 보임
--        · 남이 만든 일정은 다음 중 하나일 때만 보임
--            거래처가 지정됨 / 유형이 휴가·교육(leave) / 부서 공통 유형 / 엑셀에서 온 일정 / 참여자가 한 명이라도 배정됨
--      → 거래처도 참여자도 없이 앱에서 직접 넣은 개인 일정은 만든 사람만 봄 (관리자도 못 봄. 이미 등록된 일정에도 똑같이 적용)

-- 1) 이 일정의 참여자를 바꿀 수 있는 사람인지 ---------------------------------------
create or replace function public.event_can_assign(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.is_admin() or (public.is_approved() and exists (
    select 1 from public.events e
     where e.id = p_event and e.owner_id = (select auth.uid()) and e.client_id is not null and e.deleted_at is null));
$$;
revoke all on function public.event_can_assign(uuid) from public, anon;
grant execute on function public.event_can_assign(uuid) to authenticated;

drop policy if exists "event_members: 관리자만 배정" on public.event_members;
drop policy if exists "event_members: 관리자만 배정 해제" on public.event_members;
drop policy if exists "event_members: 관리자만 역할 수정" on public.event_members;
drop policy if exists "event_members: 관리자·작성자가 배정" on public.event_members;
drop policy if exists "event_members: 관리자·작성자가 배정 해제" on public.event_members;
drop policy if exists "event_members: 관리자·작성자가 역할 수정" on public.event_members;

create policy "event_members: 관리자·작성자가 배정"
  on public.event_members for insert to authenticated
  with check (
    public.event_can_assign(event_id)
    and exists (select 1 from public.profiles p where p.id = user_id and p.approved)
  );

create policy "event_members: 관리자·작성자가 배정 해제"
  on public.event_members for delete to authenticated
  using (public.event_can_assign(event_id));

create policy "event_members: 관리자·작성자가 역할 수정"
  on public.event_members for update to authenticated
  using (public.event_can_assign(event_id)) with check (public.event_can_assign(event_id));

-- 2) 배정 알림: 관리자 전용 → 참여자를 바꿀 수 있는 사람 (나머지 내용은 그대로) -------------
create or replace function public.push_targets(p_event uuid, p_users uuid[]) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  ev   jsonb;
  subs jsonb;
begin
  if not public.event_can_assign(p_event) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  select jsonb_build_object('title', btrim(coalesce((select c.name from public.clients c where c.id = e.client_id) || ' ', '') || e.title),
                            'type', e.type, 'start_date', e.start_date, 'end_date', e.end_date)
    into ev from public.events e where e.id = p_event;
  if ev is null then
    return jsonb_build_object('event', null, 'subs', '[]'::jsonb);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]'::jsonb)
    into subs
  from public.push_subscriptions s
  join public.event_members m on m.user_id = s.user_id and m.event_id = p_event
  where s.user_id = any (p_users)
    and s.user_id <> (select auth.uid());       -- 배정한 본인에게는 보내지 않음
  return jsonb_build_object('event', ev, 'subs', subs);
end;
$$;

create or replace function public.notice_post(p_event uuid, p_users uuid[], p_kind text) returns int
language plpgsql security definer set search_path = '' as $$
declare v_lab text; v_s date; v_e date; n int;
begin
  if not public.event_can_assign(p_event) then raise exception 'not allowed' using errcode = '42501'; end if;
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

-- 3) 일정 조회 규칙 -------------------------------------------------------------
drop policy if exists "events: 승인된 부서원만 조회" on public.events;
drop policy if exists "events: 승인된 부서원이 조회, 개인 일정은 작성자만" on public.events;

create policy "events: 승인된 부서원이 조회, 개인 일정은 작성자만"
  on public.events for select to authenticated
  using (
    public.is_approved() and (
      owner_id = (select auth.uid())
      or client_id is not null
      or type = 'leave'
      or source is not null or xl_sig is not null
      or exists (select 1 from public.categories c where c.id = events.type and c.shared)
      or exists (select 1 from public.event_members m where m.event_id = events.id)
    )
  );
