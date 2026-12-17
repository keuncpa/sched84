-- 84부 일정표 v18: 엑셀 연동이 승인 대기(한 번에 30건 초과)로 멈추면 관리자에게만 알림
--   · 관리자 한 사람에게 한 통. 같은 내용으로 다시 멈추면 또 보내지 않고, 내용이 달라졌으면 다시 보낸다.
--   · 승인·거절을 안 하고 두면 4시간마다 다시 보낸다. 다시 보내는 것은 평일 9시~20시(한국 시간)에만. 처음 한 번은 바로 보낸다.
--   · 보내기 전에 승인·거절이 끝난 건은 알리지 않는다.
--   · NAS 프로그램은 그대로. xl_ping·xl_push 의 notify 값과 xl_notify_take 만 바뀐다. 먼저 Edge Function notify 를 새 server/notify.ts 로 바꾼 뒤 실행한다.

alter table public.xl_log add column if not exists held_notified_at timestamptz;   -- 승인 대기를 관리자에게 (마지막으로) 알린 때

-- 승인 대기 건을 지금 알려야 하나: 아직 안 알렸으면 바로, 알렸으면 4시간 뒤부터 평일 9~20시에. 간격·시간대를 바꾸려면 여기만 고친다
create or replace function public.xl_held_due(p_last timestamptz, p_now timestamptz default now()) returns boolean
language sql stable set search_path = '' as $$
  select p_last is null or (p_last <= p_now - interval '4 hours'
    and extract(hour from p_now at time zone 'Asia/Seoul') between 9 and 19
    and extract(isodow from p_now at time zone 'Asia/Seoul') <= 5);
$$;
revoke all on function public.xl_held_due(timestamptz, timestamptz) from public, anon, authenticated;

create or replace function public.xl_ping(p_token text, p_info jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.xl_state;
begin
  perform public.xl_check(p_token);
  update public.xl_state set last_ping = now(), conflicts = coalesce((p_info->>'conflicts')::int, conflicts),
    last_file = coalesce(p_info->>'file', last_file), last_file_mtime = coalesce((p_info->>'file_mtime')::timestamptz, last_file_mtime) where id = 1 returning * into s;
  return jsonb_build_object('enabled', s.enabled, 'dry_run', s.dry_run, 'wait_min', s.wait_min, 'max_ops', s.max_ops, 'dict_ver', s.dict_ver, 'force', s.force,
    'range_from', coalesce(s.range_from, date_trunc('quarter', now() at time zone 'Asia/Seoul')::date), 'held', exists (select 1 from public.xl_log where status = 'held'),
    'notify', exists (select 1 from public.xl_log where (notify is not null and notified_at is null) or (status = 'held' and public.xl_held_due(held_notified_at))));
end; $$;

create or replace function public.xl_push(p_token text, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.xl_state; v_status text; res jsonb := '{}'::jsonb; n int; r jsonb; v_log bigint; nt jsonb; h_at timestamptz;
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
  -- 이미 알린 대기 건과 내용이 똑같으면 알린 때를 이어받음(새 건으로 치지 않음)
  if v_status = 'held' then select held_notified_at into h_at from public.xl_log where status = 'held' and ops = p->'ops' order by id desc limit 1; end if;
  if v_status = 'held' then update public.xl_log set status = 'rejected' where status = 'held'; end if;   -- 대기 건은 가장 최근 것 하나만
  insert into public.xl_log (file, file_mtime, status, summary, ops, note, notify, held_notified_at)
  values (p->>'file', (p->>'file_mtime')::timestamptz, v_status, coalesce(p->'summary', '{}'::jsonb) || jsonb_build_object('result', res),
          case when v_status in ('ok', 'nochange') then (select coalesce(jsonb_agg(x - 'sig'), '[]'::jsonb) from jsonb_array_elements(coalesce(p->'ops', '[]'::jsonb)) x where x->>'op' <> 'adopt')
               else coalesce(p->'ops', '[]'::jsonb) end, coalesce(p->>'error', ''), nt, h_at) returning id into v_log;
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
  return jsonb_build_object('status', v_status, 'log', v_log, 'result', res, 'notify', nt is not null or (v_status = 'held' and public.xl_held_due(h_at)));
end; $$;

-- 돌려주는 것에 승인 대기 건이 더해짐: {"held": true, "again": 다시 알리는 것인지, "a": 추가, "u": 수정, "d": 삭제, "subs": [관리자 기기…]}
create or replace function public.xl_notify_take(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare ids bigint[]; res jsonb := '[]'::jsonb; h record;
begin
  perform public.xl_check(p_token);
  select array_agg(x.id) into ids from (select id from public.xl_log where notify is not null and notified_at is null for update) x;
  if ids is not null then
  select coalesce(jsonb_agg(jsonb_build_object('a', t.a, 'u', t.u, 'd', t.d, 'subs', t.subs)), '[]'::jsonb) into res from (
    select sum((kv.value->>'a')::int) as a, sum((kv.value->>'u')::int) as u, sum((kv.value->>'d')::int) as d,
           (select jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)) from public.push_subscriptions s where s.user_id = kv.key::uuid) as subs
      from public.xl_log l cross join lateral jsonb_each(l.notify) kv
      join public.profiles p on p.id = kv.key::uuid and p.approved and p.left_at is null
     where l.id = any (ids) group by kv.key) t
   where t.subs is not null;
  update public.xl_log set notified_at = now() where id = any (ids);
  end if;
  -- 승인 대기: 승인된 재직 관리자에게만
  select id, ops, held_notified_at is not null as again into h from public.xl_log where status = 'held' and public.xl_held_due(held_notified_at) order by id desc limit 1 for update;
  if found then
    res := res || (select coalesce(jsonb_agg(jsonb_build_object('held', true, 'again', h.again, 'a', c.a, 'u', c.u, 'd', c.d, 'subs', t.subs)), '[]'::jsonb)
      from (select (select jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)) from public.push_subscriptions s where s.user_id = p.id) as subs
              from public.profiles p where p.is_admin and p.approved and p.left_at is null) t
      cross join (select count(*) filter (where x->>'op' = 'add') as a, count(*) filter (where x->>'op' = 'upd') as u, count(*) filter (where x->>'op' = 'del') as d from jsonb_array_elements(h.ops) x) c
      where t.subs is not null);
    update public.xl_log set held_notified_at = now() where id = h.id;
  end if;
  return res;
end; $$;
