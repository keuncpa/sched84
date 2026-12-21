-- 84부 일정표 v20: 거래처 담당자 (이름 · 직함 · 부서 · 휴대폰 · 회사 전화 · 이메일)
--   · 거래처 정보 화면의 주소 밑에 글자로 보여 줌. 명함 사진(client_files)과는 따로.
--   · 승인된 팀원 누구나 보고 추가하고 고칠 수 있음. 지우는 것은 넣은 사람과 관리자만.
--   · created_by 는 비어 있을 수 있음(관리자가 SQL 편집기에서 한꺼번에 넣은 것). 그런 줄은 관리자만 지움.

create table if not exists public.client_contacts (
  id         uuid primary key default gen_random_uuid(),
  client_id  uuid not null references public.clients(id) on delete cascade,
  name       text not null check (char_length(btrim(name)) between 1 and 30),
  title      text not null default '' check (char_length(title) <= 30),
  dept       text not null default '' check (char_length(dept) <= 40),
  mobile     text not null default '' check (char_length(mobile) <= 30),
  phone      text not null default '' check (char_length(phone) <= 30),
  email      text not null default '' check (char_length(email) <= 80),
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists client_contacts_client_idx on public.client_contacts (client_id, created_at);

alter table public.client_contacts enable row level security;
revoke all on public.client_contacts from anon;
grant select, insert, update, delete on public.client_contacts to authenticated;

drop policy if exists "client_contacts: 승인된 부서원이 조회" on public.client_contacts;
create policy "client_contacts: 승인된 부서원이 조회" on public.client_contacts for select to authenticated
  using (public.is_approved());
drop policy if exists "client_contacts: 승인된 부서원이 추가" on public.client_contacts;
create policy "client_contacts: 승인된 부서원이 추가" on public.client_contacts for insert to authenticated
  with check (public.is_approved() and created_by = (select auth.uid()));
drop policy if exists "client_contacts: 승인된 부서원이 수정" on public.client_contacts;
create policy "client_contacts: 승인된 부서원이 수정" on public.client_contacts for update to authenticated
  using (public.is_approved()) with check (public.is_approved());
drop policy if exists "client_contacts: 넣은 사람·관리자가 삭제" on public.client_contacts;
create policy "client_contacts: 넣은 사람·관리자가 삭제" on public.client_contacts for delete to authenticated
  using (public.is_approved() and (created_by = (select auth.uid()) or public.is_admin()));

-- 고칠 때 넣은 사람·거래처는 못 바꾸게 함
create or replace function public.client_contacts_keep() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.client_id := old.client_id; new.created_by := old.created_by; new.created_at := old.created_at;
  return new;
end $$;
drop trigger if exists client_contacts_keep on public.client_contacts;
create trigger client_contacts_keep before update on public.client_contacts
  for each row execute function public.client_contacts_keep();
