-- Run this file in the Supabase SQL Editor (or as a Supabase migration).
create extension if not exists "pgcrypto";

do $$ begin
  create type public.user_role as enum ('klien', 'admin');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.booking_status as enum ('menunggu_pembayaran', 'menunggu_verifikasi', 'terkonfirmasi', 'ditolak');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.payment_status as enum ('menunggu', 'disetujui', 'ditolak');
exception when duplicate_object then null; end $$;

create table if not exists public.users (
  id uuid primary key references auth.users(id) on delete cascade,
  name varchar(150) not null,
  email varchar(255) not null unique,
  password_hash varchar, -- password hashing is managed only by Supabase Auth
  role public.user_role not null default 'klien',
  created_at timestamptz not null default now()
);
create table if not exists public.packages (
  id uuid primary key default gen_random_uuid(), name varchar(200) not null,
  category varchar(100) not null, description text, price numeric(14,2) not null check (price >= 0),
  photo_url varchar, created_at timestamptz not null default now()
);
create table if not exists public.bookings (
  id uuid primary key default gen_random_uuid(), user_id uuid not null references public.users(id) on delete cascade,
  package_id uuid not null references public.packages(id), event_date date not null,
  event_details text, status public.booking_status not null default 'menunggu_pembayaran',
  created_at timestamptz not null default now(),
  unique (event_date)
);
create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(), booking_id uuid not null unique references public.bookings(id) on delete cascade,
  proof_url varchar not null, amount numeric(14,2) not null check (amount >= 0),
  status public.payment_status not null default 'menunggu', verified_by uuid references public.users(id), verified_at timestamptz
);
create table if not exists public.blocked_dates (
  id uuid primary key default gen_random_uuid(), date date not null unique, reason varchar(255),
  created_by uuid not null references public.users(id), created_at timestamptz not null default now()
);
create table if not exists public.portfolios (
  id uuid primary key default gen_random_uuid(), title varchar(200) not null, description text,
  photo_url varchar, event_date date
);
create table if not exists public.services (
  id uuid primary key default gen_random_uuid(), name varchar(200) not null, description text, icon_url varchar
);
create table if not exists public.team_members (
  id uuid primary key default gen_random_uuid(), name varchar(200) not null, position varchar(150) not null,
  photo_url varchar, bio text
);

create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.users (id, name, email) values (new.id, coalesce(new.raw_user_meta_data->>'name', split_part(new.email, '@', 1)), new.email);
  return new;
end; $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

create or replace function public.is_admin() returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.users where id = auth.uid() and role = 'admin');
$$;

alter table public.users enable row level security;
alter table public.packages enable row level security;
alter table public.bookings enable row level security;
alter table public.payments enable row level security;
alter table public.blocked_dates enable row level security;
alter table public.portfolios enable row level security;
alter table public.services enable row level security;
alter table public.team_members enable row level security;

create policy "profiles: read own or admin" on public.users for select using (id = auth.uid() or public.is_admin());
create policy "profiles: update own or admin" on public.users for update using (id = auth.uid() or public.is_admin()) with check (id = auth.uid() or public.is_admin());
create policy "packages: public read" on public.packages for select using (true);
create policy "packages: admin write" on public.packages for all using (public.is_admin()) with check (public.is_admin());
create policy "booking: own read" on public.bookings for select using (user_id = auth.uid() or public.is_admin());
create policy "booking: clients create own" on public.bookings for insert with check (user_id = auth.uid() and status = 'menunggu_pembayaran');
create policy "booking: admin update" on public.bookings for update using (public.is_admin()) with check (public.is_admin());
create policy "payment: read own" on public.payments for select using (public.is_admin() or exists(select 1 from public.bookings b where b.id = booking_id and b.user_id = auth.uid()));
create policy "payment: client insert own" on public.payments for insert with check (exists(select 1 from public.bookings b where b.id = booking_id and b.user_id = auth.uid() and b.status = 'menunggu_pembayaran'));
create policy "payment: admin update" on public.payments for update using (public.is_admin()) with check (public.is_admin());
create policy "blocked: public read" on public.blocked_dates for select using (true);
create policy "blocked: admin write" on public.blocked_dates for all using (public.is_admin()) with check (public.is_admin());
create policy "portfolio: public read" on public.portfolios for select using (true);
create policy "portfolio: admin write" on public.portfolios for all using (public.is_admin()) with check (public.is_admin());
create policy "services: public read" on public.services for select using (true);
create policy "services: admin write" on public.services for all using (public.is_admin()) with check (public.is_admin());
create policy "team: public read" on public.team_members for select using (true);
create policy "team: admin write" on public.team_members for all using (public.is_admin()) with check (public.is_admin());

-- Storage bucket and policies for payment proof. Create the bucket first in Storage, named `bukti-bayar`.
insert into storage.buckets (id, name, public) values ('bukti-bayar', 'bukti-bayar', true) on conflict (id) do update set public = true;
create policy "proof: client upload own folder" on storage.objects for insert to authenticated with check (bucket_id = 'bukti-bayar' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "proof: client read own or admin" on storage.objects for select to authenticated using (bucket_id = 'bukti-bayar' and ((storage.foldername(name))[1] = auth.uid()::text or public.is_admin()));

-- Make booking status advance automatically after a valid proof is uploaded.
create or replace function public.mark_booking_pending_verification() returns trigger language plpgsql security definer set search_path = public as $$
begin update public.bookings set status = 'menunggu_verifikasi' where id = new.booking_id; return new; end; $$;
drop trigger if exists payment_marks_booking_pending on public.payments;
create trigger payment_marks_booking_pending after insert on public.payments for each row execute function public.mark_booking_pending_verification();
create or replace function public.sync_booking_after_payment_review() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'disetujui' then update public.bookings set status = 'terkonfirmasi' where id = new.booking_id;
  elsif new.status = 'ditolak' then update public.bookings set status = 'ditolak' where id = new.booking_id;
  end if;
  return new;
end; $$;
drop trigger if exists payment_syncs_booking_status on public.payments;
create trigger payment_syncs_booking_status after update of status on public.payments for each row execute function public.sync_booking_after_payment_review();
create or replace function public.submit_payment(p_booking_id uuid, p_proof_url text, p_amount numeric)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists(select 1 from public.bookings where id=p_booking_id and user_id=auth.uid() and status in ('menunggu_pembayaran','ditolak')) then raise exception 'Booking tidak dapat menerima bukti pembayaran'; end if;
  insert into public.payments (booking_id,proof_url,amount,status,verified_by,verified_at) values (p_booking_id,p_proof_url,p_amount,'menunggu',null,null)
  on conflict (booking_id) do update set proof_url=excluded.proof_url,amount=excluded.amount,status='menunggu',verified_by=null,verified_at=null;
  update public.bookings set status='menunggu_verifikasi' where id=p_booking_id;
end; $$;
grant execute on function public.submit_payment(uuid,text,numeric) to authenticated;

-- Admin should run this once after registering their account:
-- update public.users set role = 'admin' where email = 'admin@contoh.com';

insert into public.portfolios (title, description) values
('Wedding Yustika & Habi', 'Momen sakral dengan sentuhan adat Jawa yang hangat.'), ('Wedding Vida & Miftah', 'Perayaan penuh kebahagiaan bersama keluarga.'),
('Wedding AMRI & Nabila', 'Rangkaian pernikahan elegan dan berkesan.'), ('Wedding Aldi & Thalita', 'Hari istimewa yang dirancang dengan detail.'),
('On Duty', 'Tim CNM bertugas menghadirkan acara terbaik.'), ('Wedding Dhita & Aris', 'Pernikahan intim dengan nuansa tradisi.') on conflict do nothing;
insert into public.services (name, description) values
('MC Performance','Pemandu acara profesional dan komunikatif.'), ('Traditional Wedding','Pendampingan rangkaian pernikahan adat Jawa.'), ('Tedak Sinten','Persiapan upacara tedak sinten yang bermakna.'), ('Langkahan','Pelaksanaan tradisi langkahan dengan khidmat.'), ('WO Performance','Koordinasi menyeluruh pada hari acara.'), ('Event Organizer','Perencanaan acara personal maupun korporat.'), ('Entertainment','Pilihan hiburan untuk menghidupkan acara.'), ('Bundling Package Cakra Ningrat Management','Paket terintegrasi sesuai kebutuhan acara.'), ('Tingkeban/Mitoni','Pendampingan acara tujuh bulanan.'), ('Siraman','Pelaksanaan prosesi siraman yang sakral.'), ('International Wedding','Layanan pernikahan bergaya internasional.'), ('Midodareni','Rangkaian malam midodareni penuh makna.') on conflict do nothing;
insert into public.team_members (name, position, bio) values ('Nanang Ferianto, S.Pd','CEO','Pendiri dan pengarah Cakra Ningrat Management.') on conflict do nothing;

-- Paket awal untuk memastikan katalog dan halaman booking siap digunakan.
insert into public.packages (name, category, description, price, photo_url)
select v.name, v.category, v.description, v.price, v.photo_url
from (values
  ('Paket Akad Intimate', 'Wedding', 'Pendampingan akad yang hangat, rapi, dan penuh makna untuk perayaan keluarga terdekat.', 8500000, 'assets/img/hero-wedding.jpg'),
  ('Paket Resepsi Jawa', 'Wedding', 'Rangkaian resepsi adat Jawa elegan dengan koordinasi menyeluruh dari awal hingga akhir acara.', 18500000, 'assets/img/portfolio-ceremony.jpg'),
  ('Paket Wedding Celebration', 'Wedding', 'Paket pernikahan lengkap dengan tata acara, koordinasi vendor, dan pengalaman tamu yang berkesan.', 27500000, 'assets/img/portfolio-reception.jpg'),
  ('Paket Special Event', 'Event', 'Perencanaan dan pelaksanaan event profesional untuk momen personal maupun korporat.', 12000000, 'assets/img/portfolio-event.jpg')
) as v(name, category, description, price, photo_url)
where not exists (select 1 from public.packages);
