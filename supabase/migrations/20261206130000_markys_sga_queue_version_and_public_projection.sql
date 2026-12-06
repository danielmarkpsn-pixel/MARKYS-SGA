-- MARKYS SGA: versão leve da fila e projeção pública por clínica.
-- Mantém o isolamento clinic_id e não expõe documentos, CPF, empresa ou convênio na sala pública.
-- Esta migração deve ser aplicada ao Supabase somente após autorização explícita.

create or replace function public.markys_sga_queue_get_tenant_version(p_clinic_id uuid default null)
returns bigint
language plpgsql
stable
security definer
set search_path = pg_catalog
as $function$
declare
  v_clinic uuid;
  v_version bigint;
  v_day date := app_private.markys_sga_local_day();
begin
  v_clinic := app_private.markys_sga_queue_clinic_for_user(p_clinic_id);
  select q.version into v_version
  from app_private.markys_sga_queue_tenants q
  where q.clinic_id = v_clinic and q.service_day = v_day;
  return coalesce(v_version, 0);
end;
$function$;

revoke all on function public.markys_sga_queue_get_tenant_version(uuid) from public, anon;
grant execute on function public.markys_sga_queue_get_tenant_version(uuid) to authenticated;

create table if not exists app_private.markys_sga_public_queue_tenants (
  clinic_id uuid not null references public.markys_clinics(id) on delete cascade,
  service_day date not null,
  queue jsonb not null default '[]'::jsonb,
  version bigint not null default 0,
  updated_at timestamptz not null default now(),
  primary key (clinic_id, service_day),
  constraint markys_sga_public_queue_tenants_queue_is_array check (jsonb_typeof(queue) = 'array')
);

alter table app_private.markys_sga_public_queue_tenants enable row level security;
drop policy if exists markys_sga_public_queue_tenants_deny_direct_access
  on app_private.markys_sga_public_queue_tenants;
create policy markys_sga_public_queue_tenants_deny_direct_access
  on app_private.markys_sga_public_queue_tenants
  for all to public using (false) with check (false);
revoke all on table app_private.markys_sga_public_queue_tenants from public, anon, authenticated;

create or replace function app_private.markys_sga_build_public_queue(p_day date, p_queue jsonb)
returns jsonb
language sql
stable
set search_path = pg_catalog
as $function$
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', p.value->'id',
      'name', coalesce(nullif(btrim(p.value->>'name'), ''), 'Paciente'),
      'room', p.value->'room',
      'rooms', p.value->'rooms',
      'services', p.value->'services',
      'service', p.value->'service',
      'serviceStates', (
        select coalesce(jsonb_object_agg(st.key, jsonb_build_object(
          'status', st.value->'status',
          'updatedAt', st.value->'updatedAt',
          'callLabel', st.value->'callLabel'
        )), '{}'::jsonb)
        from jsonb_each(
          case when jsonb_typeof(p.value->'serviceStates') = 'object'
            then p.value->'serviceStates' else '{}'::jsonb end
        ) st
      ),
      'status', p.value->'status',
      'priority', p.value->'priority',
      'created', p.value->'created',
      'time', p.value->'time',
      'day', p.value->'day',
      'receptionCall', case
        when jsonb_typeof(p.value->'receptionCall') = 'object' then jsonb_build_object(
          'status', p.value->'receptionCall'->'status',
          'service', p.value->'receptionCall'->'service',
          'callLabel', p.value->'receptionCall'->'callLabel',
          'updatedAt', p.value->'receptionCall'->'updatedAt'
        )
        else null
      end
    ) order by p.ordinality
  ), '[]'::jsonb)
  from jsonb_array_elements(coalesce(p_queue, '[]'::jsonb))
    with ordinality as p(value, ordinality)
  where p.value->>'day' = p_day::text
    and (
      p.value->>'status' in ('Chamado', 'Atendendo')
      or p.value->'receptionCall'->>'status' = 'Chamado'
      or exists (
        select 1
        from jsonb_each(
          case when jsonb_typeof(p.value->'serviceStates') = 'object'
            then p.value->'serviceStates' else '{}'::jsonb end
        ) st
        where st.value->>'status' in ('Chamado', 'Atendendo')
      )
    );
$function$;

revoke all on function app_private.markys_sga_build_public_queue(date, jsonb) from public, anon, authenticated;

create or replace function app_private.markys_sga_refresh_public_queue_projection()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $function$
declare
  v_queue jsonb;
begin
  if tg_op = 'DELETE' then
    delete from app_private.markys_sga_public_queue_tenants
    where clinic_id = old.clinic_id and service_day = old.service_day;
    return null;
  end if;

  if tg_op = 'UPDATE'
     and (old.clinic_id is distinct from new.clinic_id
       or old.service_day is distinct from new.service_day) then
    delete from app_private.markys_sga_public_queue_tenants
    where clinic_id = old.clinic_id and service_day = old.service_day;
  end if;

  v_queue := app_private.markys_sga_build_public_queue(new.service_day, coalesce(new.queue, '[]'::jsonb));
  insert into app_private.markys_sga_public_queue_tenants(clinic_id, service_day, queue, version, updated_at)
  values (new.clinic_id, new.service_day, v_queue, coalesce(new.version, 0), now())
  on conflict (clinic_id, service_day) do update
    set queue = excluded.queue,
        version = excluded.version,
        updated_at = excluded.updated_at;
  return null;
end;
$function$;

revoke all on function app_private.markys_sga_refresh_public_queue_projection() from public, anon, authenticated;

drop trigger if exists markys_sga_refresh_public_queue_projection
  on app_private.markys_sga_queue_tenants;
create trigger markys_sga_refresh_public_queue_projection
after insert or update or delete on app_private.markys_sga_queue_tenants
for each row execute function app_private.markys_sga_refresh_public_queue_projection();

-- Backfill only the intentionally public fields for each existing clinic/day.
insert into app_private.markys_sga_public_queue_tenants(clinic_id, service_day, queue, version, updated_at)
select q.clinic_id, q.service_day,
       app_private.markys_sga_build_public_queue(q.service_day, q.queue),
       q.version, coalesce(q.updated_at, now())
from app_private.markys_sga_queue_tenants q
on conflict (clinic_id, service_day) do update
  set queue = excluded.queue,
      version = excluded.version,
      updated_at = excluded.updated_at;

create or replace function public.markys_sga_public_queue_tenant(p_day text, p_clinic_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog
as $function$
declare
  v_day date := app_private.markys_sga_local_day();
  v_clinic uuid;
  v_queue jsonb;
  v_version bigint;
begin
  if p_day is null
     or p_day !~ '^\\d{4}-\\d{2}-\\d{2}$'
     or p_day <> v_day::text then
    raise exception 'A tela pública só consulta o dia atual' using errcode = '22023';
  end if;

  select c.id into v_clinic
  from public.markys_clinics c
  where c.slug = p_clinic_slug and c.active = true;

  if v_clinic is null then
    raise exception 'Clínica não encontrada ou inativa' using errcode = '42501';
  end if;

  select q.queue, q.version into v_queue, v_version
  from app_private.markys_sga_public_queue_tenants q
  where q.clinic_id = v_clinic and q.service_day = v_day;

  return jsonb_build_object(
    'queue', coalesce(v_queue, '[]'::jsonb),
    'version', coalesce(v_version, 0),
    'clinic_slug', p_clinic_slug,
    'clinic_id', v_clinic
  );
end;
$function$;

revoke all on function public.markys_sga_public_queue_tenant(text, text) from public, authenticated;
grant execute on function public.markys_sga_public_queue_tenant(text, text) to anon;

comment on table app_private.markys_sga_public_queue_tenants is
  'Projeção pública mínima da fila por clinic_id e dia; não contém CPF, empresa, convênio ou documentos.';
