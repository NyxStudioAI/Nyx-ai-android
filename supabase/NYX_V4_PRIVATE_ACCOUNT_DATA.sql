-- Nyx AI V4: almacenamiento privado por cuenta
-- Ejecutar una sola vez en Supabase SQL Editor.

create table if not exists public.nyx_v4_account_data (
  user_id uuid primary key references auth.users(id) on delete cascade,
  data jsonb not null default '{"characters":[],"messages":[],"memory":"","settings":{},"clubChats":{},"worlds":[],"stories":[],"ai":{}}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.nyx_v4_account_data enable row level security;

revoke all on table public.nyx_v4_account_data from anon;
grant select, insert, update on table public.nyx_v4_account_data to authenticated;

drop policy if exists "Users can read own Nyx account data" on public.nyx_v4_account_data;
create policy "Users can read own Nyx account data"
  on public.nyx_v4_account_data for select to authenticated
  using (auth.uid() = user_id);

drop policy if exists "Users can insert own Nyx account data" on public.nyx_v4_account_data;
create policy "Users can insert own Nyx account data"
  on public.nyx_v4_account_data for insert to authenticated
  with check (auth.uid() = user_id);

drop policy if exists "Users can update own Nyx account data" on public.nyx_v4_account_data;
create policy "Users can update own Nyx account data"
  on public.nyx_v4_account_data for update to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

create index if not exists nyx_v4_account_data_updated_at_idx
  on public.nyx_v4_account_data (updated_at desc);
