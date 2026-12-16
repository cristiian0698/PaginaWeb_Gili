-- Ejecutar una sola vez en SQL Editor de un proyecto Supabase propio.
-- La sala funciona con un UUID secreto; no hay autenticación individual.
create table if not exists public.gilipollometro_rooms (
  room uuid primary key,
  data jsonb not null,
  updated_at timestamptz not null default now()
);
alter table public.gilipollometro_rooms enable row level security;
revoke all on public.gilipollometro_rooms from public, anon, authenticated;

create or replace function public.sync_gilipollometro(p_room uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  previous jsonb;
  merged jsonb;
  section text;
  rec record;
  old_record jsonb;
begin
  if p_room is null or p_data is null or pg_column_size(p_data) > 4000000
    or jsonb_typeof(p_data->'members') is distinct from 'object'
    or jsonb_typeof(p_data->'entries') is distinct from 'object' then
    raise exception 'Datos no válidos';
  end if;
  insert into public.gilipollometro_rooms(room,data) values (p_room, '{"members":{},"entries":{}}'::jsonb) on conflict (room) do nothing;
  select data into previous from public.gilipollometro_rooms where room=p_room for update;
  merged := previous;
  if jsonb_typeof(p_data->'meta') = 'object'
    and jsonb_typeof(p_data->'meta'->'updated') = 'number'
    and jsonb_typeof(p_data->'meta'->'name') = 'string'
    and length(trim(p_data->'meta'->>'name')) between 1 and 48
    and (p_data->'meta'->>'updated')::numeric > coalesce((previous->'meta'->>'updated')::numeric,-1) then
    merged := jsonb_set(merged, '{meta}', p_data->'meta');
  end if;
  foreach section in array array['members','entries'] loop
    for rec in select key, value from jsonb_each(p_data->section) loop
      if jsonb_typeof(rec.value) is distinct from 'object' or jsonb_typeof(rec.value->'updated') is distinct from 'number' then
        raise exception 'Registro no válido';
      end if;
      if section='members' and (rec.key !~ '^p[0-9a-f-]{1,36}$' or rec.value->>'id' is distinct from rec.key) then raise exception 'Participante no válido'; end if;
      if section='entries' and (rec.key !~ '^[a-zA-Z0-9_-]{1,80}$' or rec.value->>'id' is distinct from rec.key) then raise exception 'Identificador no válido'; end if;
      old_record := merged->section->rec.key;
      if old_record is null or (rec.value->>'updated')::numeric > (old_record->>'updated')::numeric then
        merged := jsonb_set(merged, array[section,rec.key], rec.value, true);
      end if;
    end loop;
  end loop;
  if pg_column_size(merged)>4000000 then raise exception 'Sala demasiado grande'; end if;
  if merged is distinct from previous then
    update public.gilipollometro_rooms set data=merged, updated_at=now() where room=p_room;
  end if;
  return merged;
end;
$$;
revoke all on function public.sync_gilipollometro(uuid,jsonb) from public;
grant execute on function public.sync_gilipollometro(uuid,jsonb) to anon, authenticated;

-- Códigos de acceso temporales. No exponer la tabla a la API pública.
create table if not exists public.gilipollometro_codes (
  room uuid primary key references public.gilipollometro_rooms(room) on delete cascade,
  code text unique not null check (code ~ '^[0-9]{12}$'),
  expires_at timestamptz not null
);
alter table public.gilipollometro_codes enable row level security;
revoke all on public.gilipollometro_codes from public, anon, authenticated;

create or replace function public.gili_share_code(p_room uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  invitation public.gilipollometro_codes%rowtype;
  candidate text;
begin
  perform 1 from public.gilipollometro_rooms
    where room = p_room and data->'members' <> '{}'::jsonb for update;
  if not found then raise exception 'Sala no disponible'; end if;
  select * into invitation from public.gilipollometro_codes where room=p_room;
  if not found or invitation.expires_at <= now() then
    loop
      candidate := lpad(((('x'||left(replace(gen_random_uuid()::text,'-',''),12))::bit(48)::bigint) % 1000000000000)::text,12,'0');
      begin
        insert into public.gilipollometro_codes(room, code, expires_at)
        values (p_room, candidate, now()+interval '24 hours')
        on conflict(room) do update set code=excluded.code, expires_at=excluded.expires_at
        returning * into invitation;
        exit;
      exception when unique_violation then
        continue;
      end;
    end loop;
  end if;
  return jsonb_build_object('code',invitation.code,'expires_at',invitation.expires_at);
end;
$$;

create or replace function public.gili_join_code(p_code text)
returns uuid language sql stable security definer set search_path = '' as $$
  select room from public.gilipollometro_codes
    where p_code ~ '^[0-9]{12}$' and code=p_code and expires_at > now()
$$;
revoke all on function public.gili_share_code(uuid), public.gili_join_code(text) from public;
grant execute on function public.gili_share_code(uuid), public.gili_join_code(text) to anon, authenticated;
