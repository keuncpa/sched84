-- 84부 일정표 v15: NAS 일정표 엑셀 → 앱 자동 반영(엑셀 연동)
-- NAS 에서 도는 작은 프로그램(nas/)이 엑셀을 읽어 "바뀐 것"만 이 함수들로 보낸다.
--   · 프로그램은 DB 비밀 키를 갖지 않는다. 관리자가 앱에서 만든 "연결 키"(한 번만 보임, DB 에는 지문만 저장)로만 통한다.
--   · 연결 키로 할 수 있는 일은 아래 xl_ping / xl_pull / xl_push 세 가지뿐.
--   · 앱에서 직접 만든 일정은 절대 건드리지 않는다. 지우는 것은 휴지통(30일)으로만.

alter table public.events add column if not exists xl_sig jsonb;   -- 엑셀에서 마지막으로 반영한 모습 (null = 앱에서 만든 일정 또는 예전에 손으로 옮긴 일정)

create table if not exists public.xl_state (
  id          int primary key default 1 check (id = 1),
  enabled     boolean not null default false,          -- 연동 켜기
  dry_run     boolean not null default true,           -- 시범 모드: 기록만 하고 반영하지 않음
  wait_min    int not null default 5 check (wait_min between 0 and 240),     -- 저장 후 이만큼 조용하면 읽음
  max_ops     int not null default 30 check (max_ops between 1 and 2000),    -- 한 번에 이보다 많이 바뀌면 멈추고 승인 대기
  range_from  date,                                    -- 이 날 이후에 끝나는 일정만 다룸 (null = 이번 분기 시작일)
  dict        jsonb not null default '{}'::jsonb,      -- 읽기 사전 (거래처 표기·약칭, 직접 정해 준 칸 등)
  dict_ver    int not null default 1,
  force       boolean not null default false,          -- 다음 실행 때 파일이 안 바뀌었어도 다시 읽기
  token_hash  text, token_owner uuid references public.profiles(id) on delete set null, token_made timestamptz,
  last_ping   timestamptz, last_run timestamptz, last_status text, last_file text, last_file_mtime timestamptz,
  conflicts   int not null default 0                   -- 폴더에 남아 있는 Conflict 파일 수
);
insert into public.xl_state (id) values (1) on conflict do nothing;

create table if not exists public.xl_reviews (         -- 확인 필요: 프로그램이 못 읽은 칸 (글자 단위로 한 줄)
  id bigint generated always as identity primary key,
  text text not null unique, why text not null default '', sample jsonb not null default '[]'::jsonb,
  cnt int not null default 1, first_seen timestamptz not null default now(), last_seen timestamptz not null default now(),
  resolved boolean not null default false
);
create table if not exists public.xl_log (             -- 반영 기록
  id bigint generated always as identity primary key, at timestamptz not null default now(),
  file text, file_mtime timestamptz,
  status text not null check (status in ('ok','dry','held','applied','rejected','error','nochange')),
  summary jsonb not null default '{}'::jsonb, ops jsonb not null default '[]'::jsonb, note text not null default ''
);
create index if not exists xl_log_at_idx on public.xl_log (at desc);

alter table public.xl_state enable row level security;
alter table public.xl_reviews enable row level security;
alter table public.xl_log enable row level security;
revoke all on public.xl_state, public.xl_reviews, public.xl_log from anon, authenticated;
grant select on public.xl_state, public.xl_reviews, public.xl_log to authenticated;
drop policy if exists "xl_state: 관리자 조회" on public.xl_state;
drop policy if exists "xl_reviews: 관리자 조회" on public.xl_reviews;
drop policy if exists "xl_log: 관리자 조회" on public.xl_log;
create policy "xl_state: 관리자 조회" on public.xl_state for select to authenticated using (public.is_admin());
create policy "xl_reviews: 관리자 조회" on public.xl_reviews for select to authenticated using (public.is_admin());
create policy "xl_log: 관리자 조회" on public.xl_log for select to authenticated using (public.is_admin());

-- ── 관리자용 ────────────────────────────────────────────────────────────
-- 연결 키 만들기: 키는 이 한 번만 돌려주고, DB 에는 지문(sha256)만 남긴다. 다시 만들면 예전 키는 못 쓴다.
create or replace function public.xl_token_new() returns text
language plpgsql security definer set search_path = '' as $$
declare t text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  update public.xl_state set token_hash = encode(sha256(convert_to(t, 'utf8')), 'hex'), token_owner = (select auth.uid()), token_made = now() where id = 1;
  return t;
end; $$;

create or replace function public.xl_settings(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  update public.xl_state set
    enabled    = coalesce((p->>'enabled')::boolean, enabled),
    dry_run    = coalesce((p->>'dry_run')::boolean, dry_run),
    wait_min   = coalesce((p->>'wait_min')::int, wait_min),
    max_ops    = coalesce((p->>'max_ops')::int, max_ops),
    range_from = case when p ? 'range_from' then nullif(p->>'range_from', '')::date else range_from end,
    force      = coalesce((p->>'force')::boolean, force) or (p ?| array['enabled', 'dry_run', 'range_from', 'max_ops'])   -- 설정이 바뀌면 다음 번에 다시 비교
  where id = 1;
end; $$;

-- 확인 필요 칸을 관리자가 정해 줌: 그 글자는 앞으로 항상 이렇게 읽는다.
--   p_kind: 'client'(거래처 일정) | 'leave'(휴가) | 'etc'(기타) | 'skip'(무시).  p_items: [{"client":"이름","work":"업무"}, …]
create or replace function public.xl_resolve(p_text text, p_kind text, p_items jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  if p_kind not in ('client', 'leave', 'etc', 'skip') then raise exception 'bad kind'; end if;
  update public.xl_state set
    dict = jsonb_set(dict, array['exact'], coalesce(dict->'exact', '{}'::jsonb) || jsonb_build_object(p_text, jsonb_build_object('kind', p_kind, 'items', coalesce(p_items, '[]'::jsonb)))),
    dict_ver = dict_ver + 1, force = true where id = 1;
  update public.xl_reviews set resolved = true where text = p_text;
end; $$;

create or replace function public.xl_unresolve(p_text text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  update public.xl_state set dict = jsonb_set(dict, array['exact'], coalesce(dict->'exact', '{}'::jsonb) - p_text), dict_ver = dict_ver + 1, force = true where id = 1;
  delete from public.xl_reviews where text = p_text;
end; $$;

-- ── 반영(안쪽 함수: 직접 부를 수 없음) ─────────────────────────────────────
create or replace function public.xl_apply(p_ops jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  o jsonb; m jsonb; v_owner uuid; v_id uuid; v_client uuid; v_type text; v_uid uuid; v_n int;
  n_add int := 0; n_upd int := 0; n_del int := 0; n_adopt int := 0; n_newclient int := 0; miss text[] := '{}';
begin
  select coalesce(token_owner, (select id from public.profiles where is_admin and approved and left_at is null order by created_at limit 1)) into v_owner from public.xl_state where id = 1;
  for o in select * from jsonb_array_elements(p_ops) loop
    if o->>'op' = 'del' then
      update public.events set deleted_at = now() where id = (o->>'id')::uuid and deleted_at is null and (xl_sig is not null or source like 'excel%');
      get diagnostics v_n = row_count; n_del := n_del + v_n; continue;
    elsif o->>'op' = 'adopt' then
      update public.events set xl_sig = o->'sig' where id = (o->>'id')::uuid and deleted_at is null;
      n_adopt := n_adopt + 1; continue;
    end if;
    v_client := null;
    if coalesce(o->>'client', '') <> '' then
      select id into v_client from public.clients where lower(name) = lower(o->>'client');
      if v_client is null then
        select count(*) into v_n from public.clients;
        insert into public.clients (name, color, active) values (o->>'client', 'h' || ((v_n * 140) % 360 / 20 * 20), true) returning id into v_client;
        n_newclient := n_newclient + 1;
      end if;
    end if;
    v_type := case o->>'type' when '휴가' then 'leave' when '기타' then 'deadline' else 'field' end;
    if o->>'op' = 'add' then
      insert into public.events (owner_id, type, title, start_date, end_date, memo, client_id, source, xl_sig)
      values (v_owner, v_type, left(coalesce(o->>'title', ''), 60), (o->>'start')::date, (o->>'end')::date, '', v_client, 'excel-nas', o->'sig') returning id into v_id;
      n_add := n_add + 1;
    else
      v_id := (o->>'id')::uuid;
      update public.events set type = v_type, title = left(coalesce(o->>'title', ''), 60), start_date = (o->>'start')::date, end_date = (o->>'end')::date, client_id = v_client, xl_sig = o->'sig'
       where id = v_id and deleted_at is null and (xl_sig is not null or source like 'excel%');
      get diagnostics v_n = row_count; if v_n = 0 then continue; end if;
      delete from public.event_members where event_id = v_id;
      n_upd := n_upd + 1;
    end if;
    for m in select * from jsonb_array_elements(o->'members') loop
      select id into v_uid from public.profiles where name = m->>'name' order by (left_at is null) desc, (not pending) desc, created_at limit 1;
      if v_uid is null then miss := miss || (m->>'name'); continue; end if;
      insert into public.event_members (event_id, user_id, role, start_date, end_date)
      values (v_id, v_uid, nullif(m->>'role', ''),
              case when (m->>'start')::date > (o->>'start')::date or (m->>'end')::date < (o->>'end')::date then greatest((m->>'start')::date, (o->>'start')::date) end,
              case when (m->>'start')::date > (o->>'start')::date or (m->>'end')::date < (o->>'end')::date then least((m->>'end')::date, (o->>'end')::date) end)
      on conflict (event_id, user_id) do nothing;
    end loop;
  end loop;
  return jsonb_build_object('added', n_add, 'updated', n_upd, 'trashed', n_del, 'adopted', n_adopt, 'new_clients', n_newclient, 'missing_people', to_jsonb(miss));
end; $$;
revoke all on function public.xl_apply(jsonb) from public, anon, authenticated;

-- 승인 대기(held) 기록을 관리자가 승인/거절
create or replace function public.xl_decide(p_log bigint, p_ok boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r public.xl_log; res jsonb := '{}'::jsonb;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  select * into r from public.xl_log where id = p_log and status = 'held' for update;
  if not found then raise exception 'not waiting'; end if;
  if p_ok then
    res := public.xl_apply(r.ops);
    update public.xl_log set status = 'applied', summary = summary || jsonb_build_object('result', res, 'decided_at', now()) where id = p_log;
    update public.xl_state set force = true where id = 1;      -- 승인 사이에 엑셀이 더 바뀌었을 수 있으니 다음 번에 다시 비교
  else
    update public.xl_log set status = 'rejected', summary = summary || jsonb_build_object('decided_at', now()) where id = p_log;
    update public.xl_state set force = true where id = 1;      -- 다음 번에 다시 비교
  end if;
  update public.xl_log set status = 'rejected' where status = 'held' and id < p_log;   -- 더 오래된 대기 건은 무효
  return res;
end; $$;

-- ── NAS 프로그램용 (연결 키로만) ─────────────────────────────────────────
create or replace function public.xl_check(p_token text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_token is null or char_length(p_token) < 32 or not exists (select 1 from public.xl_state where id = 1 and token_hash = encode(sha256(convert_to(p_token, 'utf8')), 'hex')) then
    perform pg_sleep(1); raise exception 'bad token' using errcode = '42501';
  end if;
end; $$;
revoke all on function public.xl_check(text) from public, anon, authenticated;

-- 5분마다: 살아 있다는 표시 + 설정 받아 가기 (엑셀이 안 바뀌었으면 이것만 부르고 끝)
create or replace function public.xl_ping(p_token text, p_info jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.xl_state;
begin
  perform public.xl_check(p_token);
  update public.xl_state set last_ping = now(), conflicts = coalesce((p_info->>'conflicts')::int, conflicts),
    last_file = coalesce(p_info->>'file', last_file), last_file_mtime = coalesce((p_info->>'file_mtime')::timestamptz, last_file_mtime) where id = 1 returning * into s;
  return jsonb_build_object('enabled', s.enabled, 'dry_run', s.dry_run, 'wait_min', s.wait_min, 'max_ops', s.max_ops, 'dict_ver', s.dict_ver, 'force', s.force,
    'range_from', coalesce(s.range_from, date_trunc('quarter', now() at time zone 'Asia/Seoul')::date), 'held', exists (select 1 from public.xl_log where status = 'held'));
end; $$;

-- 엑셀을 읽기 직전: 사전 + 지금 앱에 있는 "엑셀에서 온 일정"들
create or replace function public.xl_pull(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.xl_state; d date; ev jsonb;
begin
  perform public.xl_check(p_token);
  select * into s from public.xl_state where id = 1;
  d := coalesce(s.range_from, date_trunc('quarter', now() at time zone 'Asia/Seoul')::date);
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'type', case e.type when 'leave' then '휴가' when 'field' then '필드' else '기타' end,
      'client', coalesce((select c.name from public.clients c where c.id = e.client_id), ''), 'title', e.title, 'start', e.start_date, 'end', e.end_date, 'sig', e.xl_sig,
      'members', (select coalesce(jsonb_agg(jsonb_build_object('name', p.name, 'start', coalesce(m.start_date, e.start_date), 'end', coalesce(m.end_date, e.end_date), 'role', coalesce(m.role, '')) order by p.name), '[]'::jsonb)
                    from public.event_members m join public.profiles p on p.id = m.user_id where m.event_id = e.id))), '[]'::jsonb)
    into ev from public.events e
   where e.deleted_at is null and (e.xl_sig is not null or e.source like 'excel%') and e.end_date >= d and e.type in ('field', 'leave', 'deadline');
  return jsonb_build_object('dict', s.dict, 'dict_ver', s.dict_ver, 'range_from', d, 'events', ev,
    'people', (select coalesce(jsonb_agg(distinct name), '[]'::jsonb) from public.profiles));
end; $$;

-- 읽은 결과 보내기: 기록을 남기고, 켜져 있고 시범 모드가 아니고 변경이 많지 않으면 바로 반영
create or replace function public.xl_push(p_token text, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.xl_state; v_status text; res jsonb := '{}'::jsonb; n int; r jsonb; v_log bigint;
begin
  perform public.xl_check(p_token);
  select * into s from public.xl_state where id = 1 for update;
  n := (select count(*) from jsonb_array_elements(coalesce(p->'ops', '[]'::jsonb)) x where x->>'op' <> 'adopt');
  if p ? 'error' then v_status := 'error';
  elsif not s.enabled or s.dry_run then v_status := 'dry';
  elsif n > s.max_ops then v_status := 'held';
  elsif jsonb_array_length(coalesce(p->'ops', '[]'::jsonb)) = 0 then v_status := 'nochange';
  else v_status := 'ok'; res := public.xl_apply(p->'ops');
  end if;
  if v_status = 'held' then update public.xl_log set status = 'rejected' where status = 'held'; end if;   -- 대기 건은 가장 최근 것 하나만
  insert into public.xl_log (file, file_mtime, status, summary, ops, note)
  values (p->>'file', (p->>'file_mtime')::timestamptz, v_status, coalesce(p->'summary', '{}'::jsonb) || jsonb_build_object('result', res),
          case when v_status in ('ok', 'nochange') then (select coalesce(jsonb_agg(x - 'sig'), '[]'::jsonb) from jsonb_array_elements(coalesce(p->'ops', '[]'::jsonb)) x where x->>'op' <> 'adopt')
               else coalesce(p->'ops', '[]'::jsonb) end, coalesce(p->>'error', '')) returning id into v_log;
  if not (p ? 'error') then
    -- 확인 필요: 이번에 나온 것으로 갈아 끼움 (이미 정해 준 것은 남김)
    delete from public.xl_reviews where not resolved and text not in (select x->>'text' from jsonb_array_elements(coalesce(p->'reviews', '[]'::jsonb)) x);
    for r in select * from jsonb_array_elements(coalesce(p->'reviews', '[]'::jsonb)) loop
      insert into public.xl_reviews (text, why, sample, cnt) values (r->>'text', coalesce(r->>'why', ''), coalesce(r->'sample', '[]'::jsonb), coalesce((r->>'cnt')::int, 1))
      on conflict (text) do update set why = excluded.why, sample = excluded.sample, cnt = excluded.cnt, last_seen = now(), resolved = false;
    end loop;
    update public.xl_state set force = false where id = 1;
  end if;
  update public.xl_state set last_run = now(), last_status = v_status, last_file = coalesce(p->>'file', last_file), last_file_mtime = coalesce((p->>'file_mtime')::timestamptz, last_file_mtime) where id = 1;
  delete from public.xl_log where id < v_log - 300;      -- 기록은 최근 300건만
  return jsonb_build_object('status', v_status, 'log', v_log, 'result', res);
end; $$;

revoke all on function public.xl_ping(text, jsonb), public.xl_pull(text), public.xl_push(text, jsonb) from public;
grant execute on function public.xl_ping(text, jsonb), public.xl_pull(text), public.xl_push(text, jsonb) to anon, authenticated;
revoke all on function public.xl_token_new(), public.xl_settings(jsonb), public.xl_resolve(text, text, jsonb), public.xl_unresolve(text), public.xl_decide(bigint, boolean) from public, anon;
grant execute on function public.xl_token_new(), public.xl_settings(jsonb), public.xl_resolve(text, text, jsonb), public.xl_unresolve(text), public.xl_decide(bigint, boolean) to authenticated;
