-- ตามงาน TEP: สร้างตาราง สิทธิ์ และที่เก็บรูป
-- วางทั้งไฟล์นี้ใน Supabase > SQL Editor แล้วกด Run (รันซ้ำได้ ไม่พัง)

-- 1) ตาราง
create table if not exists public.tasks (
  id    text primary key,
  title text not null check (char_length(title) <= 140),
  subj  text not null default '',
  type  text not null default 'การบ้าน',
  due   text not null default '',
  imp   boolean not null default false,
  url   text not null default '',
  note  text not null default '' check (char_length(note) <= 1000),
  ts    bigint not null default 0
);

create table if not exists public.links (
  id    text primary key,
  subj  text not null default '',
  label text not null default '' check (char_length(label) <= 60),
  url   text not null check (url like 'https://%'),
  ts    bigint not null default 0
);

create table if not exists public.warps (
  id    text primary key,
  subj  text not null default '',
  task  text not null default '',
  title text not null default '' check (char_length(title) <= 80),
  note  text not null default '' check (char_length(note) <= 500),
  imgs  text[] not null default '{}',
  ts    bigint not null default 0
);

create table if not exists public.settings (
  key   text primary key,
  value jsonb not null
);

-- จำกัดวาร์ปละ 1–500 รูป
alter table public.warps drop constraint if exists warps_imgs_check;
alter table public.warps add constraint warps_imgs_check check (cardinality(imgs) between 1 and 500);

-- บัญชีที่โพสต์ได้ (บัญชีห้องที่สร้างใน Authentication)
create table if not exists public.editors (email text primary key);
insert into public.editors (email) values ('tep-class@example.com') on conflict do nothing;

create or replace function public.is_editor() returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.editors where email = coalesce(auth.jwt() ->> 'email', ''))
$$;

-- 2) สิทธิ์: ทุกคนอ่านได้ เฉพาะบัญชีห้องที่เขียน/ลบได้
alter table public.tasks    enable row level security;
alter table public.links    enable row level security;
alter table public.warps    enable row level security;
alter table public.settings enable row level security;
alter table public.editors  enable row level security;

grant select on public.tasks, public.links, public.warps, public.settings to anon, authenticated;
grant insert, update, delete on public.tasks, public.links, public.warps, public.settings to authenticated;
revoke all on public.editors from anon, authenticated;
grant execute on function public.is_editor() to anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['tasks', 'links', 'warps', 'settings'] loop
    execute format('drop policy if exists "read all" on public.%I', t);
    execute format('create policy "read all" on public.%I for select to anon, authenticated using (true)', t);
    execute format('drop policy if exists "editors write" on public.%I', t);
    execute format('create policy "editors write" on public.%I for all to authenticated using (public.is_editor()) with check (public.is_editor())', t);
  end loop;
end $$;

-- 3) ที่เก็บรูปวาร์ป (เปิดดูได้ทุกคน อัปโหลด/ลบได้เฉพาะบัญชีห้อง)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('warps', 'warps', true, 8388608, array['image/jpeg', 'image/png', 'image/webp', 'image/gif'])
on conflict (id) do update
  set public = true,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "warps read" on storage.objects;
create policy "warps read" on storage.objects for select to anon, authenticated
  using (bucket_id = 'warps');

drop policy if exists "warps editors upload" on storage.objects;
create policy "warps editors upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'warps' and public.is_editor());

drop policy if exists "warps editors delete" on storage.objects;
create policy "warps editors delete" on storage.objects for delete to authenticated
  using (bucket_id = 'warps' and public.is_editor());

-- 3.5) แอดมิน: เฉพาะบัญชีนี้ที่ลบโพสต์ได้
create table if not exists public.admins (email text primary key);
insert into public.admins (email) values ('tep-admin@example.com') on conflict do nothing;
insert into public.editors (email) values ('tep-admin@example.com') on conflict do nothing;
alter table public.admins enable row level security;
revoke all on public.admins from anon, authenticated;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.admins where email = coalesce(auth.jwt() ->> 'email', ''))
$$;
grant execute on function public.is_admin() to anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['tasks', 'links', 'warps', 'settings'] loop
    execute format('drop policy if exists "editors write" on public.%I', t);
    execute format('drop policy if exists "editors insert" on public.%I', t);
    execute format('drop policy if exists "editors update" on public.%I', t);
    execute format('drop policy if exists "admin delete" on public.%I', t);
    execute format('create policy "editors insert" on public.%I for insert to authenticated with check (public.is_editor())', t);
    execute format('create policy "editors update" on public.%I for update to authenticated using (public.is_editor()) with check (public.is_editor())', t);
    execute format('create policy "admin delete" on public.%I for delete to authenticated using (public.is_editor())', t);
  end loop;
end $$;

drop policy if exists "warps editors delete" on storage.objects;
drop policy if exists "warps admin delete" on storage.objects;
create policy "warps admin delete" on storage.objects for delete to authenticated
  using (bucket_id = 'warps' and public.is_editor());

-- 4) อัปเดตสด: เพื่อนเห็นงานและวาร์ปใหม่ทันทีโดยไม่ต้องรีโหลด
do $$
declare t text;
begin
  foreach t in array array['tasks', 'links', 'warps', 'settings'] loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception when others then null;
    end;
  end loop;
end $$;

-- 5) นับคนเข้าเว็บ (เก็บแค่รหัสสุ่มของแต่ละเบราว์เซอร์ ไม่มีข้อมูลส่วนตัว)
create table if not exists public.visits (
  device text not null,
  day    date not null default ((now() at time zone 'Asia/Bangkok')::date),
  primary key (device, day)
);
alter table public.visits enable row level security;
revoke all on public.visits from anon, authenticated;

create or replace function public.log_visit(d text) returns void
language sql security definer set search_path = public
as $$
  insert into public.visits (device) select d where d ~ '^[A-Za-z0-9_-]{8,40}$'
  on conflict do nothing
$$;

create or replace function public.visit_stats() returns json
language sql stable security definer set search_path = public
as $$
  select json_build_object(
    'total', (select count(distinct device) from public.visits),
    'today', (select count(*) from public.visits where day = (now() at time zone 'Asia/Bangkok')::date),
    'week',  (select count(distinct device) from public.visits where day > (now() at time zone 'Asia/Bangkok')::date - 7)
  )
$$;

grant execute on function public.log_visit(text) to anon, authenticated;
grant execute on function public.visit_stats() to anon, authenticated;
