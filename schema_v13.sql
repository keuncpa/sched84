-- 84부 일정표 v13: 가입 신청 알림 (지정한 관리자에게만)
-- 새로 가입한 사람이 "승인 대기" 화면에 들어오면, notify_signup 이 켜진 관리자 기기로 알림 1번.
-- 누가 받을지는 앱 화면에서 바꿀 수 없고, 이 SQL 편집기에서만 정함:
--   update public.profiles set notify_signup = true where id = '<받을 사람의 id>';

alter table public.profiles add column if not exists notify_signup boolean not null default false;

-- 한 사람당 알림은 한 번만 (보냈다는 표시)
create table if not exists public.signup_notices (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  notified_at timestamptz not null default now()
);
alter table public.signup_notices enable row level security;   -- 정책 없음 = 직접 조회·수정 불가
revoke all on public.signup_notices from anon, authenticated;

-- notify_signup 은 앱에서는 누구도(관리자도) 바꿀 수 없음
create or replace function public.protect_profile_flags() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is not null and not public.is_admin() then
    new.approved := old.approved;
    new.is_admin := old.is_admin;
    new.sort     := old.sort;
    new.left_at  := old.left_at;
    new.pending  := old.pending;
    new.hidden   := old.hidden;
  end if;
  if (select auth.uid()) is not null then
    new.notify_signup := old.notify_signup;
  end if;
  new.id := old.id;
  new.created_at := old.created_at;
  return new;
end;
$$;

-- 가입 신청자 본인이 호출: 아직 승인 전이고 처음일 때만, 알림 받을 관리자의 기기 주소를 돌려줌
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
  where p.notify_signup and p.is_admin and p.approved and p.left_at is null;
  return jsonb_build_object('name', v_name, 'subs', subs);
end;
$$;
revoke all on function public.signup_targets() from public, anon;
grant execute on function public.signup_targets() to authenticated;
