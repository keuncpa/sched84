-- 84부 일정표 v17: 거래처 정보 (주소 · 담당자 명함 · 사업자등록증)
--   · 주소: clients.address. 승인된 팀원 누구나 고칠 수 있음(거래처 이름·색·숨김은 전처럼 관리자만).
--   · 파일: Storage 의 비공개 버킷 client-files 에 올리고, 어느 거래처의 무엇인지는 client_files 표에 적음.
--     승인된 팀원 누구나 올리고 볼 수 있음. 지우는 것은 올린 사람과 관리자만.
--   · 파일 경로는 "<거래처 id>/<임의 이름>.<확장자>". 한 파일 5MB 까지, 사진(jpg·png·webp)과 PDF 만.

alter table public.clients add column if not exists address text not null default '';
alter table public.clients drop constraint if exists clients_address_len;
alter table public.clients add constraint clients_address_len check (char_length(address) <= 200);

create or replace function public.client_set_address(p_id uuid, p_address text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_approved() then raise exception 'not allowed' using errcode = '42501'; end if;
  update public.clients set address = btrim(coalesce(p_address, '')) where id = p_id;
  if not found then raise exception 'no client' using errcode = 'P0002'; end if;
end $$;
revoke all on function public.client_set_address(uuid, text) from public, anon;
grant execute on function public.client_set_address(uuid, text) to authenticated;

create table if not exists public.client_files (
  id         uuid primary key default gen_random_uuid(),
  client_id  uuid not null references public.clients(id) on delete cascade,
  kind       text not null check (kind in ('card', 'biz')),            -- card: 담당자 명함, biz: 사업자등록증
  path       text not null unique check (char_length(path) between 10 and 120),
  label      text not null default '' check (char_length(label) <= 40), -- 명함 주인 이름 등 (선택)
  mime       text not null default '' check (char_length(mime) <= 60),
  created_by uuid not null default auth.uid() references public.profiles(id),
  created_at timestamptz not null default now()
);
create index if not exists client_files_client_idx on public.client_files (client_id, kind, created_at);

alter table public.client_files enable row level security;
revoke all on public.client_files from anon;
grant select, insert, update, delete on public.client_files to authenticated;

drop policy if exists "client_files: 승인된 부서원이 조회" on public.client_files;
create policy "client_files: 승인된 부서원이 조회" on public.client_files for select to authenticated
  using (public.is_approved());
drop policy if exists "client_files: 승인된 부서원이 추가" on public.client_files;
create policy "client_files: 승인된 부서원이 추가" on public.client_files for insert to authenticated
  with check (public.is_approved() and created_by = (select auth.uid()) and path like client_id::text || '/%');
drop policy if exists "client_files: 올린 사람·관리자가 수정" on public.client_files;
create policy "client_files: 올린 사람·관리자가 수정" on public.client_files for update to authenticated
  using (public.is_approved() and (created_by = (select auth.uid()) or public.is_admin()))
  with check (public.is_approved() and path like client_id::text || '/%');
drop policy if exists "client_files: 올린 사람·관리자가 삭제" on public.client_files;
create policy "client_files: 올린 사람·관리자가 삭제" on public.client_files for delete to authenticated
  using (public.is_approved() and (created_by = (select auth.uid()) or public.is_admin()));

-- 파일 보관함(비공개). 주소를 알아도 로그인한 승인 팀원이 아니면 못 봄
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('client-files', 'client-files', false, 5242880, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "client-files: 승인된 부서원이 조회" on storage.objects;
create policy "client-files: 승인된 부서원이 조회" on storage.objects for select to authenticated
  using (bucket_id = 'client-files' and public.is_approved());
drop policy if exists "client-files: 승인된 부서원이 올리기" on storage.objects;
create policy "client-files: 승인된 부서원이 올리기" on storage.objects for insert to authenticated
  with check (bucket_id = 'client-files' and public.is_approved());
drop policy if exists "client-files: 올린 사람·관리자가 삭제" on storage.objects;
create policy "client-files: 올린 사람·관리자가 삭제" on storage.objects for delete to authenticated
  using (bucket_id = 'client-files' and public.is_approved() and (owner_id = (select auth.uid())::text or public.is_admin()));
