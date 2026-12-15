-- Nyx AI V4 · Migración segura para rangos
-- Ejecutar una sola vez en Supabase > SQL Editor.
-- Solo la cuenta verificada uwuilulu994@gmail.com con role=owner puede cambiar rangos.
-- Propietaria nunca es una opción asignable a otros usuarios.

-- Ampliar los rangos permitidos sin incluir owner en los roles asignables.
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role in ('user','moderator','admin','owner'));

-- Permitir que la función SECURITY DEFINER haga el cambio protegido,
-- manteniendo bloqueadas las modificaciones directas desde el cliente.
create or replace function public.nyx_protect_profile_fields()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if auth.uid() is not null and current_user <> 'postgres'
     and (new.id <> old.id or new.email <> old.email or new.role <> old.role or new.badges <> old.badges) then
    raise exception 'Los campos protegidos no se pueden modificar desde el perfil.';
  end if;
  new.updated_at := now();
  return new;
end;
$$;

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
  v_actor_email text;
  v_target_email text;
begin
  select lower(u.email) into v_actor_email
  from auth.users u
  where u.id = auth.uid() and u.email_confirmed_at is not null;

  if v_actor_email is distinct from 'uwuilulu994@gmail.com'
     or not exists (
       select 1 from public.profiles p
       where p.id = auth.uid() and p.role = 'owner'
         and lower(p.email) = 'uwuilulu994@gmail.com'
     ) then
    raise exception 'Acceso denegado: solo la cuenta Propietaria verificada puede cambiar rangos.';
  end if;

  if p_new_role not in ('user','moderator','admin') then
    raise exception 'Rango no permitido. Propietaria no se puede asignar.';
  end if;

  select lower(email) into v_target_email
  from public.profiles where id = p_target_user;
  if v_target_email is null then
    raise exception 'No existe ese usuario.';
  end if;
  if v_target_email = 'uwuilulu994@gmail.com' then
    raise exception 'La cuenta Propietaria está protegida.';
  end if;

  update public.profiles
  set role = p_new_role, updated_at = now()
  where id = p_target_user;
end;
$$;

revoke all on function public.nyx_v4_owner_set_user_role(uuid,text) from public, anon;
grant execute on function public.nyx_v4_owner_set_user_role(uuid,text) to authenticated;