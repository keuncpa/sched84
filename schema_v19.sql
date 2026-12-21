-- 84부 일정표 v19: 엑셀 연동 알림에 무엇이 바뀌었는지 같이 보냄
--   · 내 일정 알림: 일정 이름(거래처 + 업무)과 내 투입 기간을 다섯 건까지. 내 기간이 바뀐 것은 예전 기간도.
--   · 승인 대기 알림(관리자): 어느 거래처가 몇 건인지 많은 순으로 세 곳.
--   · 건수·받는 사람·보내는 때는 v16·v18 그대로. NAS 프로그램도 그대로. 먼저 Edge Function notify 를 새 server/notify.ts 로 바꾼 뒤 실행한다.

-- 기록의 notify: {"<user_id>": {"a": 추가, "u": 변경, "d": 삭제, "items": [["a"|"u"|"d", 이름, 시작, 끝(, 예전 시작, 예전 끝)], …]}}  — items 는 한 번에 여덟 건까지만 남김
create or replace function public.xl_note(p jsonb, p_uid text, p_k text, p_item jsonb) returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_set(coalesce(p, '{}'::jsonb), array[p_uid], c.cur || jsonb_build_object(p_k, coalesce((c.cur->>p_k)::int, 0) + 1,
    'items', case when jsonb_array_length(coalesce(c.cur->'items', '[]'::jsonb)) < 8 then coalesce(c.cur->'items', '[]'::jsonb) || jsonb_build_array(p_item) else c.cur->'items' end))
    from (select coalesce(p->p_uid, '{"a":0,"u":0,"d":0}'::jsonb) as cur) c;
$$;
revoke all on function public.xl_note(jsonb, text, text, jsonb) from public, anon, authenticated;

-- ── 반영(안쪽 함수): v16 과 같고, 알릴 사람마다 무슨 일정인지도 남긴다 ─────────────
create or replace function public.xl_apply(p_ops jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  o jsonb; m jsonb; v_owner uuid; v_id uuid; v_client uuid; v_type text; v_uid uuid; v_n int;
  n_add int := 0; n_upd int := 0; n_del int := 0; n_adopt int := 0; n_newclient int := 0; miss text[] := '{}';
  nt jsonb := '{}'::jsonb; v_today date := (now() at time zone 'Asia/Seoul')::date;
  v_om jsonb; v_nm jsonb; v_oe jsonb; v_ne jsonb; k text; v_lab text;
begin
  select coalesce(token_owner, (select id from public.profiles where is_admin and approved and left_at is null order by created_at limit 1)) into v_owner from public.xl_state where id = 1;
  for o in select * from jsonb_array_elements(p_ops) loop
    if o->>'op' = 'del' then
      v_om := public.xl_members((o->>'id')::uuid);
      select coalesce(nullif(trim(coalesce(c.name, '') || ' ' || e.title), ''), case e.type when 'leave' then '휴가' else '일정' end) into v_lab
        from public.events e left join public.clients c on c.id = e.client_id where e.id = (o->>'id')::uuid;
      update public.events set deleted_at = now() where id = (o->>'id')::uuid and deleted_at is null and (xl_sig is not null or source like 'excel%');
      get diagnostics v_n = row_count; n_del := n_del + v_n;
      if v_n > 0 then
        for k in select jsonb_object_keys(v_om) loop
          if (v_om->k->>1)::date >= v_today then nt := public.xl_note(nt, k, 'd', jsonb_build_array('d', v_lab, v_om->k->>0, v_om->k->>1)); end if;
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
    v_lab := coalesce(nullif(trim(coalesce(o->>'client', '') || ' ' || left(coalesce(o->>'title', ''), 60)), ''), nullif(o->>'type', ''), '일정');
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
        if (v_nm->k->>1)::date >= v_today then nt := public.xl_note(nt, k, 'a', jsonb_build_array('a', v_lab, v_nm->k->>0, v_nm->k->>1)); end if;
      end loop;
    else                                                   -- 바뀐 일정: 일정 자체가 바뀌었으면 모두, 아니면 본인 것이 바뀐 사람만
      select jsonb_build_array(type, title, start_date, end_date, client_id) into v_ne from public.events where id = v_id;
      for k in select jsonb_object_keys(v_om || v_nm) loop
        if (v_oe is distinct from v_ne or (v_om->k) is distinct from (v_nm->k))
           and greatest(coalesce((v_om->k->>1)::date, '-infinity'::date), coalesce((v_nm->k->>1)::date, '-infinity'::date)) >= v_today then
          nt := case when v_om->k is null then public.xl_note(nt, k, 'a', jsonb_build_array('a', v_lab, v_nm->k->>0, v_nm->k->>1))
                     when v_nm->k is null then public.xl_note(nt, k, 'd', jsonb_build_array('d', v_lab, v_om->k->>0, v_om->k->>1))
                     when (v_om->k->>0) = (v_nm->k->>0) and (v_om->k->>1) = (v_nm->k->>1) then public.xl_note(nt, k, 'u', jsonb_build_array('u', v_lab, v_nm->k->>0, v_nm->k->>1))
                     else public.xl_note(nt, k, 'u', jsonb_build_array('u', v_lab, v_nm->k->>0, v_nm->k->>1, v_om->k->>0, v_om->k->>1)) end;   -- 내 투입 기간이 바뀌었으면 예전 기간도
        end if;
      end loop;
    end if;
  end loop;
  return jsonb_build_object('added', n_add, 'updated', n_upd, 'trashed', n_del, 'adopted', n_adopt, 'new_clients', n_newclient, 'missing_people', to_jsonb(miss), 'notify', nt);
end; $$;
revoke all on function public.xl_apply(jsonb) from public, anon, authenticated;

-- 돌려주는 것에 내역이 더해짐
--   내 일정:   {"a", "u", "d", "items": [위와 같은 모양, 다섯 건까지], "subs"}
--   승인 대기: {"held": true, "again", "a", "u", "d", "groups": [[거래처, 건수] 세 곳까지], "gn": 거래처 수, "subs"}
create or replace function public.xl_notify_take(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare ids bigint[]; res jsonb := '[]'::jsonb; h record; g jsonb; gn int;
begin
  perform public.xl_check(p_token);
  select array_agg(x.id) into ids from (select id from public.xl_log where notify is not null and notified_at is null for update) x;
  if ids is not null then
  select coalesce(jsonb_agg(jsonb_build_object('a', t.a, 'u', t.u, 'd', t.d, 'items', t.items, 'subs', t.subs)), '[]'::jsonb) into res from (
    select sum((kv.value->>'a')::int) as a, sum((kv.value->>'u')::int) as u, sum((kv.value->>'d')::int) as d,
           (select coalesce(jsonb_agg(z.v), '[]'::jsonb) from (select i.v from public.xl_log l2 cross join lateral jsonb_array_elements(coalesce(l2.notify->kv.key->'items', '[]'::jsonb)) with ordinality i(v, n)
                                                              where l2.id = any (ids) order by l2.id, i.n limit 5) z) as items,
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
    -- 어느 거래처가 몇 건인지 (거래처 없는 일정은 유형으로 묶음. 지우는 건은 NAS 가 같이 보낸 예전 내용에서 읽음)
    with grp as (select coalesce(nullif(case when x->>'op' = 'del' then x->'was'->>'client' else x->>'client' end, ''), nullif(x->>'type', ''), '기타') as nm, count(*) as n
                   from jsonb_array_elements(h.ops) x where x->>'op' <> 'adopt' group by 1)
    select coalesce((select jsonb_agg(jsonb_build_array(q.nm, q.n)) from (select nm, n from grp order by n desc, nm limit 3) q), '[]'::jsonb), (select count(*) from grp) into g, gn;
    res := res || (select coalesce(jsonb_agg(jsonb_build_object('held', true, 'again', h.again, 'a', c.a, 'u', c.u, 'd', c.d, 'groups', g, 'gn', gn, 'subs', t.subs)), '[]'::jsonb)
      from (select (select jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)) from public.push_subscriptions s where s.user_id = p.id) as subs
              from public.profiles p where p.is_admin and p.approved and p.left_at is null) t
      cross join (select count(*) filter (where x->>'op' = 'add') as a, count(*) filter (where x->>'op' = 'upd') as u, count(*) filter (where x->>'op' = 'del') as d from jsonb_array_elements(h.ops) x) c
      where t.subs is not null);
    update public.xl_log set held_notified_at = now() where id = h.id;
  end if;
  return res;
end; $$;

revoke all on function public.xl_notify_take(text) from public;
grant execute on function public.xl_notify_take(text) to anon, authenticated;
