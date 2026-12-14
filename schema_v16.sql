-- 84부 일정표 v16: 엑셀 연동으로 내 일정이 추가·변경되면 알림
--   · 한 번 반영할 때 한 사람에게 한 통("내 일정 n건이 추가·변경되었습니다"). 일정마다 따로 보내지 않는다.
--   · 받는 사람: 새로 배정된 사람, 배정된 일정의 날짜·거래처·제목이 바뀐 사람, 본인 투입 기간·역할이 바뀐 사람, 빠진 사람, 일정이 지워진 사람.
--   · 이미 지난 일정(본인 투입 기간이 오늘 이전에 끝남)은 알리지 않는다.
--   · 보내는 것은 NAS 프로그램이 Edge Function notify 를 불러서 한다(연결 키로만). 관리자가 승인해 반영한 건은 다음 5분 주기에 나간다.

alter table public.xl_log add column if not exists notify jsonb;              -- {"<user_id>": {"a": 추가, "u": 변경, "d": 삭제}}  (null = 알릴 것 없음)
alter table public.xl_log add column if not exists notified_at timestamptz;   -- 알림을 내보낸 때

create or replace function public.xl_bump(p jsonb, p_uid text, p_k text) returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_set(coalesce(p, '{}'::jsonb), array[p_uid],
    coalesce(p->p_uid, '{"a":0,"u":0,"d":0}'::jsonb) || jsonb_build_object(p_k, coalesce((p->p_uid->>p_k)::int, 0) + 1));
$$;
revoke all on function public.xl_bump(jsonb, text, text) from public, anon, authenticated;

-- 일정 하나에 지금 배정된 사람들: {"<user_id>": [시작, 끝, 역할]}  (사람별 기간이 없으면 일정 기간)
create or replace function public.xl_members(p_event uuid) returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_object_agg(m.user_id::text, jsonb_build_array(coalesce(m.start_date, e.start_date), coalesce(m.end_date, e.end_date), coalesce(m.role, ''))), '{}'::jsonb)
    from public.event_members m join public.events e on e.id = m.event_id where m.event_id = p_event;
$$;
revoke all on function public.xl_members(uuid) from public, anon, authenticated;

-- ── 반영(안쪽 함수): v15 와 같고, 누구에게 알릴지(notify)를 같이 돌려준다 ─────────────
create or replace function public.xl_apply(p_ops jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  o jsonb; m jsonb; v_owner uuid; v_id uuid; v_client uuid; v_type text; v_uid uuid; v_n int;
  n_add int := 0; n_upd int := 0; n_del int := 0; n_adopt int := 0; n_newclient int := 0; miss text[] := '{}';
  nt jsonb := '{}'::jsonb; v_today date := (now() at time zone 'Asia/Seoul')::date;
  v_om jsonb; v_nm jsonb; v_oe jsonb; v_ne jsonb; k text;
begin
  select coalesce(token_owner, (select id from public.profiles where is_admin and approved and left_at is null order by created_at limit 1)) into v_owner from public.xl_state where id = 1;
  for o in select * from jsonb_array_elements(p_ops) loop
    if o->>'op' = 'del' then
      v_om := public.xl_members((o->>'id')::uuid);
      update public.events set deleted_at = now() where id = (o->>'id')::uuid and deleted_at is null and (xl_sig is not null or source like 'excel%');
      get diagnostics v_n = row_count; n_del := n_del + v_n;
      if v_n > 0 then
        for k in select jsonb_object_keys(v_om) loop
          if (v_om->k->>1)::date >= v_today then nt := public.xl_bump(nt, k, 'd'); end if;
        end loop;
      end if;
      continue;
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
      n_add := n_add + 1; v_om := null;
    else
      v_id := (o->>'id')::uuid;
      v_om := public.xl_members(v_id);
      select jsonb_build_array(type, title, start_date, end_date, client_id) into v_oe from public.events where id = v_id;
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
    -- 누구에게 알릴지
    v_nm := public.xl_members(v_id);
    if v_om is null then                                   -- 새 일정: 배정된 사람 모두
      for k in select jsonb_object_keys(v_nm) loop
        if (v_nm->k->>1)::date >= v_today then nt := public.xl_bump(nt, k, 'a'); end if;
      end loop;
    else                                                   -- 바뀐 일정: 일정 자체가 바뀌었으면 모두, 아니면 본인 것이 바뀐 사람만
      select jsonb_build_array(type, title, start_date, end_date, client_id) into v_ne from public.events where id = v_id;
      for k in select jsonb_object_keys(v_om || v_nm) loop
        if (v_oe is distinct from v_ne or (v_om->k) is distinct from (v_nm->k))
           and greatest(coalesce((v_om->k->>1)::date, '-infinity'::date), coalesce((v_nm->k->>1)::date, '-infinity'::date)) >= v_today then
          nt := public.xl_bump(nt, k, case when v_om->k is null then 'a' when v_nm->k is null then 'd' else 'u' end);
        end if;
      end loop;
    end if;
  end loop;
  return jsonb_build_object('added', n_add, 'updated', n_upd, 'trashed', n_del, 'adopted', n_adopt, 'new_clients', n_newclient, 'missing_people', to_jsonb(miss), 'notify', nt);
end; $$;
revoke all on function public.xl_apply(jsonb) from public, anon, authenticated;

-- 승인 대기(held) 기록을 관리자가 승인/거절 — v15 와 같고, 승인하면 알릴 사람을 기록에 남긴다
create or replace function public.xl_decide(p_log bigint, p_ok boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r public.xl_log; res jsonb := '{}'::jsonb; nt jsonb;
begin
  if not public.is_admin() then raise exception 'admin only' using errcode = '42501'; end if;
  select * into r from public.xl_log where id = p_log and status = 'held' for update;
  if not found then raise exception 'not waiting'; end if;
  if p_ok then
    res := public.xl_apply(r.ops);
    nt := nullif(res->'notify', '{}'::jsonb); res := res - 'notify';
    update public.xl_log set status = 'applied', notify = nt, summary = summary || jsonb_build_object('result', res, 'decided_at', now()) where id = p_log;
    update public.xl_state set force = true where id = 1;      -- 승인 사이에 엑셀이 더 바뀌었을 수 있으니 다음 번에 다시 비교
  else
    update public.xl_log set status = 'rejected', summary = summary || jsonb_build_object('decided_at', now()) where id = p_log;
    update public.xl_state set force = true where id = 1;      -- 다음 번에 다시 비교
  end if;
  update public.xl_log set status = 'rejected' where status = 'held' and id < p_log;   -- 더 오래된 대기 건은 무효
  return res;
end; $$;

-- 5분마다 — v15 와 같고, 내보낼 알림이 남아 있는지(notify)를 같이 알려 준다
create or replace function public.xl_ping(p_token text, p_info jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.xl_state;
begin
  perform public.xl_check(p_token);
  update public.xl_state set last_ping = now(), conflicts = coalesce((p_info->>'conflicts')::int, conflicts),
    last_file = coalesce(p_info->>'file', last_file), last_file_mtime = coalesce((p_info->>'file_mtime')::timestamptz, last_file_mtime) where id = 1 returning * into s;
  return jsonb_build_object('enabled', s.enabled, 'dry_run', s.dry_run, 'wait_min', s.wait_min, 'max_ops', s.max_ops, 'dict_ver', s.dict_ver, 'force', s.force,
    'range_from', coalesce(s.range_from, date_trunc('quarter', now() at time zone 'Asia/Seoul')::date), 'held', exists (select 1 from public.xl_log where status = 'held'),
    'notify', exists (select 1 from public.xl_log where notify is not null and notified_at is null));
end; $$;

-- 읽은 결과 보내기 — v15 와 같고, 바로 반영했으면 알릴 사람을 기록에 남긴다
create or replace function public.xl_push(p_token text, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.xl_state; v_status text; res jsonb := '{}'::jsonb; n int; r jsonb; v_log bigint; nt jsonb;
begin
  perform public.xl_check(p_token);
  select * into s from public.xl_state where id = 1 for update;
  n := (select count(*) from jsonb_array_elements(coalesce(p->'ops', '[]'::jsonb)) x where x->>'op' <> 'adopt');
  if p ? 'error' then v_status := 'error';
  elsif not s.enabled or s.dry_run then v_status := 'dry';
  elsif n > s.max_ops then v_status := 'held';
  elsif jsonb_array_length(coalesce(p->'ops', '[]'::jsonb)) = 0 then v_status := 'nochange';
  else v_status := 'ok'; res := public.xl_apply(p->'ops'); nt := nullif(res->'notify', '{}'::jsonb); res := res - 'notify';
  end if;
  if v_status = 'held' then update public.xl_log set status = 'rejected' where status = 'held'; end if;   -- 대기 건은 가장 최근 것 하나만
  insert into public.xl_log (file, file_mtime, status, summary, ops, note, notify)
  values (p->>'file', (p->>'file_mtime')::timestamptz, v_status, coalesce(p->'summary', '{}'::jsonb) || jsonb_build_object('result', res),
          case when v_status in ('ok', 'nochange') then (select coalesce(jsonb_agg(x - 'sig'), '[]'::jsonb) from jsonb_array_elements(coalesce(p->'ops', '[]'::jsonb)) x where x->>'op' <> 'adopt')
               else coalesce(p->'ops', '[]'::jsonb) end, coalesce(p->>'error', ''), nt) returning id into v_log;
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
  return jsonb_build_object('status', v_status, 'log', v_log, 'result', res, 'notify', nt is not null);
end; $$;

-- 알림 내보내기(Edge Function notify 가 연결 키로 부름): 아직 안 보낸 기록을 사람별로 합쳐 돌려주고, 보낸 것으로 표시한다.
--   돌려주는 것: [{"a": 추가, "u": 변경, "d": 삭제, "subs": [기기 주소…]}, …]  — 승인된 재직자이고 알림을 켠 기기가 있는 사람만
create or replace function public.xl_notify_take(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare ids bigint[]; res jsonb;
begin
  perform public.xl_check(p_token);
  select array_agg(x.id) into ids from (select id from public.xl_log where notify is not null and notified_at is null for update) x;
  if ids is null then return '[]'::jsonb; end if;
  select coalesce(jsonb_agg(jsonb_build_object('a', t.a, 'u', t.u, 'd', t.d, 'subs', t.subs)), '[]'::jsonb) into res from (
    select sum((kv.value->>'a')::int) as a, sum((kv.value->>'u')::int) as u, sum((kv.value->>'d')::int) as d,
           (select jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)) from public.push_subscriptions s where s.user_id = kv.key::uuid) as subs
      from public.xl_log l cross join lateral jsonb_each(l.notify) kv
      join public.profiles p on p.id = kv.key::uuid and p.approved and p.left_at is null
     where l.id = any (ids) group by kv.key) t
   where t.subs is not null;
  update public.xl_log set notified_at = now() where id = any (ids);
  return res;
end; $$;

-- 더 이상 유효하지 않은 기기 주소 정리 (알림을 보내 보니 404/410 이 온 것)
create or replace function public.xl_notify_prune(p_token text, p_endpoints text[]) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.xl_check(p_token);
  delete from public.push_subscriptions where endpoint = any (p_endpoints);
end; $$;

revoke all on function public.xl_ping(text, jsonb), public.xl_push(text, jsonb), public.xl_notify_take(text), public.xl_notify_prune(text, text[]) from public;
grant execute on function public.xl_ping(text, jsonb), public.xl_push(text, jsonb), public.xl_notify_take(text), public.xl_notify_prune(text, text[]) to anon, authenticated;
revoke all on function public.xl_decide(bigint, boolean) from public, anon;
grant execute on function public.xl_decide(bigint, boolean) to authenticated;
