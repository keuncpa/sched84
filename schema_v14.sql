-- 84부 일정표 v14: 가입 신청 알림을 관리자 전원에게
-- (v13 에서는 notify_signup 을 켠 관리자만 받았음. 이제 관리자로 지정된 사람은 모두 받음 — 관리자 지정/해제만 하면 따라감)

create or replace function public.signup_targets() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid  uuid := (select auth.uid());
  v_name text;
  v_new  integer;
  subs   jsonb;
begin
  if v_uid is null then
    raise exception 'login required' using errcode = '42501';
  end if;
  select name into v_name from public.profiles
   where id = v_uid and not approved and not pending and left_at is null;
  if not found then
    return jsonb_build_object('name', null, 'subs', '[]'::jsonb);
  end if;
  insert into public.signup_notices (user_id) values (v_uid) on conflict do nothing;
  get diagnostics v_new = row_count;
  if v_new = 0 then                                   -- 이미 알림을 보낸 사람
    return jsonb_build_object('name', null, 'subs', '[]'::jsonb);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]'::jsonb)
    into subs
  from public.push_subscriptions s
  join public.profiles p on p.id = s.user_id
  where p.is_admin and p.approved and p.left_at is null;
  return jsonb_build_object('name', v_name, 'subs', subs);
end;
$$;
