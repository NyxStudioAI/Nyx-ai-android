-- NYX AI V4 · Reparación de insignias, rangos y resumen/auditoría
-- Migración ADITIVA. No borra tablas, perfiles, personajes ni datos existentes.
-- Ejecutar en Supabase > SQL Editor como propietario del proyecto.
begin;

-- Identidad de Propietaria: correo real de Auth, confirmado y perfil owner.
create or replace function public.nyx_is_owner()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1
    from auth.users u
    join public.profiles p on p.id = u.id
    where u.id = auth.uid()
      and lower(coalesce(u.email,'')) = 'uwuilulu994@gmail.com'
      and u.email_confirmed_at is not null
      and lower(coalesce(p.email,'')) = 'uwuilulu994@gmail.com'
      and p.role = 'owner'
  );
$$;
revoke all on function public.nyx_is_owner() from public, anon;
grant execute on function public.nyx_is_owner() to authenticated;

-- Repara el perfil existente de la única cuenta propietaria si ya estaba registrada
-- y su correo está confirmado en Supabase Auth. Nunca promociona otra cuenta.
update public.profiles p
set role = 'owner',
    badges = array(select distinct b from unnest(coalesce(p.badges,'{}'::text[]) || array['👑 Propietaria']::text[]) as b),
    updated_at = now()
from auth.users u
where u.id = p.id
  and lower(coalesce(u.email,'')) = 'uwuilulu994@gmail.com'
  and u.email_confirmed_at is not null;

-- Actualiza el trigger de protección conocido para permitir escrituras SOLO
-- desde RPC SECURITY DEFINER que activan la bandera transaccional y validan owner.
create or replace function public.nyx_protect_profile_fields()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  trusted_write boolean :=
    coalesce(current_setting('nyx.allow_badge_update', true),'') = 'on'
    and coalesce(current_setting('nyx.admin_write', true),'') = 'on'
    and public.nyx_is_owner();
begin
  if auth.uid() is not null then
    if new.id is distinct from old.id
       or new.email is distinct from old.email then
      raise exception 'No puedes modificar el identificador ni el correo del perfil.';
    end if;
    if (new.role is distinct from old.role or new.badges is distinct from old.badges)
       and not trusted_write then
      raise exception 'Los rangos e insignias solo pueden modificarse desde la administración autorizada.';
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$$;

-- Si la migración complementaria instaló también este segundo trigger, usa la
-- misma bandera de confianza para que no bloquee las RPC administrativas.
create or replace function public.nyx_profile_admin_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  trusted_write boolean :=
    coalesce(current_setting('nyx.admin_write', true),'') = 'on'
    and public.nyx_is_owner();
begin
  if auth.role() = 'authenticated' then
    if new.id is distinct from old.id or new.email is distinct from old.email then
      raise exception 'No puedes modificar el identificador ni el correo del perfil.';
    end if;
    if (new.role is distinct from old.role or new.badges is distinct from old.badges)
       and not trusted_write then
      raise exception 'Los rangos e insignias solo pueden modificarse desde la administración autorizada.';
    end if;
  end if;
  new.updated_at := now();
  return new;
end;
$$;

-- Reemplaza la RPC de rangos con validación estricta y banderas transaccionales.
create or replace function public.nyx_v4_owner_set_user_role(
  p_target_user uuid,
  p_new_role text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_email text;
begin
  if not public.nyx_is_owner() then
    raise exception 'Acceso denegado: solo la cuenta Propietaria verificada puede cambiar rangos.';
  end if;
  if p_target_user is null or p_new_role is null
     or p_new_role not in ('user','moderator','admin') then
    raise exception 'Rango no permitido. Propietaria es exclusivo y no se puede asignar.';
  end if;
  select lower(email) into target_email from public.profiles where id = p_target_user;
  if target_email is null then raise exception 'No existe ese usuario.'; end if;
  if target_email = 'uwuilulu994@gmail.com' then
    raise exception 'La cuenta Propietaria está protegida.';
  end if;

  perform set_config('nyx.allow_badge_update','on',true);
  perform set_config('nyx.admin_write','on',true);
  update public.profiles set role = p_new_role, updated_at = now()
  where id = p_target_user;
  if not found then raise exception 'No existe ese usuario.'; end if;
  perform set_config('nyx.allow_badge_update','off',true);
  perform set_config('nyx.admin_write','off',true);
end;
$$;
revoke all on function public.nyx_v4_owner_set_user_role(uuid,text) from public, anon;
grant execute on function public.nyx_v4_owner_set_user_role(uuid,text) to authenticated;

-- RPC de insignias compatible con el HTML actual: admin_set_user_badges(uuid,text[]).
-- PostgreSQL no permite cambiar el tipo de retorno con CREATE OR REPLACE.
-- Se elimina únicamente esta función (no borra datos) antes de recrearla.
drop function if exists public.admin_set_user_badges(uuid,text[]);
create or replace function public.admin_set_user_badges(
  target_user uuid,
  new_badges text[]
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner_id uuid;
begin
  if not public.nyx_is_owner() then
    raise exception 'Acceso denegado: solo la cuenta Propietaria puede administrar insignias.';
  end if;
  if target_user is null then raise exception 'Usuario no válido.'; end if;
  if new_badges is null then new_badges := '{}'::text[]; end if;
  if cardinality(new_badges) > 10 then raise exception 'No se pueden asignar más de 10 insignias.'; end if;
  if exists (
    select 1 from unnest(new_badges) as b
    where b not in ('👑 Propietaria','🛡️ Administrador','🔨 Moderador','💎 VIP','☑️ Verificado','🌟 Especial')
  ) then raise exception 'Se incluyó una insignia no permitida.'; end if;

  select id into owner_id from public.profiles
  where lower(email) = 'uwuilulu994@gmail.com' limit 1;

  if target_user <> owner_id and '👑 Propietaria' = any(new_badges) then
    raise exception 'La insignia Propietaria es exclusiva de su cuenta.';
  end if;
  if target_user = owner_id and not ('👑 Propietaria' = any(new_badges)) then
    raise exception 'No se puede quitar la insignia Propietaria.';
  end if;
  if not exists (select 1 from public.profiles where id = target_user) then
    raise exception 'No se encontró el usuario seleccionado.';
  end if;

  perform set_config('nyx.allow_badge_update','on',true);
  perform set_config('nyx.admin_write','on',true);
  update public.profiles set badges = new_badges, updated_at = now()
  where id = target_user;
  perform set_config('nyx.allow_badge_update','off',true);
  perform set_config('nyx.admin_write','off',true);
end;
$$;
revoke all on function public.admin_set_user_badges(uuid,text[]) from public, anon;
grant execute on function public.admin_set_user_badges(uuid,text[]) to authenticated;

-- Bitácora propia y aislada para el panel V4. No depende de nombres de tablas antiguas.
create table if not exists public.nyx_v4_admin_audit (
  id bigint generated always as identity primary key,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  action text not null,
  target text,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists nyx_v4_admin_audit_created_idx
  on public.nyx_v4_admin_audit(created_at desc);
alter table public.nyx_v4_admin_audit enable row level security;
revoke all on public.nyx_v4_admin_audit from public, anon, authenticated;

create or replace function public.nyx_v4_admin_log(
  p_action text,
  p_target text default null,
  p_details jsonb default '{}'::jsonb
)
returns void
language plpgsql security definer
set search_path = ''
as $$
declare actor_role text;
begin
  select lower(role) into actor_role from public.profiles where id = auth.uid();
  if not public.nyx_is_owner() and coalesce(actor_role,'') not in ('admin','moderator') then
    raise exception 'Acceso denegado.';
  end if;
  if p_action is null or length(trim(p_action)) = 0 then raise exception 'Acción no válida.'; end if;
  insert into public.nyx_v4_admin_audit(actor_user_id,action,target,details)
  values(auth.uid(),left(trim(p_action),120),left(p_target,300),coalesce(p_details,'{}'::jsonb));
end;
$$;
revoke all on function public.nyx_v4_admin_log(text,text,jsonb) from public, anon;
grant execute on function public.nyx_v4_admin_log(text,text,jsonb) to authenticated;

create or replace function public.nyx_v4_admin_audit_list()
returns table(action text,target text,created_at timestamptz,actor_name text)
language plpgsql stable security definer
set search_path = ''
as $$
declare actor_role text;
begin
  select lower(role) into actor_role from public.profiles where id = auth.uid();
  if not public.nyx_is_owner() and coalesce(actor_role,'') not in ('admin','moderator') then
    raise exception 'Acceso denegado.';
  end if;
  return query
    select a.action,a.target,a.created_at,
           coalesce(p.display_name,split_part(u.email,'@',1),'Usuario')
    from public.nyx_v4_admin_audit a
    left join public.profiles p on p.id = a.actor_user_id
    left join auth.users u on u.id = a.actor_user_id
    order by a.created_at desc limit 50;
end;
$$;
revoke all on function public.nyx_v4_admin_audit_list() from public, anon;
grant execute on function public.nyx_v4_admin_audit_list() to authenticated;

-- Estadísticas seguras. Se cuentan tablas solo si existen en este proyecto.
create or replace function public.nyx_v4_admin_dashboard()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  actor_role text;
  users_count bigint := 0;
  posts_count bigint := 0;
  moderation_count bigint := 0;
  reports_count bigint := 0;
  worlds_count bigint := 0;
  stories_count bigint := 0;
  chapters_count bigint := 0;
  candidate text;
  table_name text;
begin
  select lower(role) into actor_role from public.profiles where id = auth.uid();
  if not public.nyx_is_owner() and coalesce(actor_role,'') not in ('admin','moderator') then
    raise exception 'Acceso denegado.';
  end if;

  select count(*) into users_count from public.profiles;

  foreach candidate in array array['nyx_community_posts','community_posts','nyx_posts'] loop
    if to_regclass('public.'||candidate) is not null then
      execute format('select count(*) from public.%I',candidate) into posts_count;
      exit;
    end if;
  end loop;
  if to_regclass('public.nyx_moderation_actions') is not null then
    execute 'select count(*) from public.nyx_moderation_actions' into moderation_count;
  end if;
  -- La consulta de denuncias usa identificador validado desde la lista anterior.
  foreach candidate in array array['nyx_community_reports','community_reports','nyx_post_reports'] loop
    if to_regclass('public.'||candidate) is not null then
      begin
        execute format('select count(*) from public.%I where status = %L',candidate,'open') into reports_count;
      exception when undefined_column then
        execute format('select count(*) from public.%I',candidate) into reports_count;
      end;
      exit;
    end if;
  end loop;
  foreach candidate in array array['nyx_worlds','worlds','nyx_ai_worlds'] loop
    if to_regclass('public.'||candidate) is not null then
      execute format('select count(*) from public.%I',candidate) into worlds_count;
      exit;
    end if;
  end loop;
  foreach candidate in array array['nyx_stories','stories','nyx_ai_stories'] loop
    if to_regclass('public.'||candidate) is not null then
      execute format('select count(*) from public.%I',candidate) into stories_count;
      exit;
    end if;
  end loop;
  foreach candidate in array array['nyx_story_chapters','story_chapters','nyx_chapters'] loop
    if to_regclass('public.'||candidate) is not null then
      execute format('select count(*) from public.%I',candidate) into chapters_count;
      exit;
    end if;
  end loop;

  return jsonb_build_object(
    'users',users_count,'community_posts',posts_count,
    'moderation_actions',moderation_count,'open_reports',reports_count,
    'worlds',worlds_count,'stories',stories_count,'chapters',chapters_count
  );
end;
$$;
revoke all on function public.nyx_v4_admin_dashboard() from public, anon;
grant execute on function public.nyx_v4_admin_dashboard() to authenticated;

commit;
