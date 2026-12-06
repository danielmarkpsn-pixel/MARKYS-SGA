-- MARKYS SGA: Laboratório multi-clínica.
-- Todas as tabelas laboratoriais são isoladas por clinic_id; o acesso externo
-- exige código individual + CPF e só retorna resultados formalmente liberados.

alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role = any (array['master','recepcao','profissional','sala','financeiro','administrador','laboratorio']::text[]));

create or replace function private.current_markys_clinic_id()
returns uuid
language sql
stable
security definer
set search_path=''
as $$
  select c.id
  from public.profiles p
  join public.markys_clinics c
    on c.id = case
      when p.role='master' then coalesce(p.clinic_id,'00000000-0000-4000-8000-000000000001'::uuid)
      else p.clinic_id
    end
   and c.active is true
  where p.id=(select auth.uid()) and p.active is true
  limit 1
$$;
revoke all on function private.current_markys_clinic_id() from public,anon;
grant execute on function private.current_markys_clinic_id() to authenticated;

create table if not exists public.markys_patient_directory (
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  source_queue_id text not null,
  cpf text,
  full_name text not null,
  birth_date text,
  insurance text,
  job_title text,
  registered_on date not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (clinic_id,source_queue_id)
);
create index if not exists markys_patient_directory_cpf_idx on public.markys_patient_directory(clinic_id,cpf);
create index if not exists markys_patient_directory_name_idx on public.markys_patient_directory(clinic_id,lower(full_name));
alter table public.markys_patient_directory enable row level security;
revoke all on public.markys_patient_directory from anon,public;
grant select on public.markys_patient_directory to authenticated;
drop policy if exists markys_patient_directory_lab_read on public.markys_patient_directory;
create policy markys_patient_directory_lab_read on public.markys_patient_directory
for select to authenticated
using (clinic_id=(select private.current_markys_clinic_id())
  and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));

create or replace function app_private.sync_markys_laboratorio_patient_directory()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public
as $function$
declare
  v_patient jsonb;
  v_source_id text;
  v_name text;
  v_cpf text;
begin
  for v_patient in
    select value from jsonb_array_elements(coalesce(new.queue,'[]'::jsonb))
  loop
    v_source_id:=nullif(btrim(v_patient->>'id'),'');
    v_name:=nullif(btrim(v_patient->>'name'),'');
    if v_source_id is null or v_name is null then continue; end if;
    v_cpf:=nullif(regexp_replace(coalesce(v_patient->>'cpf',''),'[^0-9]','','g'),'');
    if v_cpf is not null and length(v_cpf)<>11 then v_cpf:=null; end if;
    insert into public.markys_patient_directory
      (clinic_id,source_queue_id,cpf,full_name,birth_date,insurance,job_title,registered_on,updated_at)
    values
      (new.clinic_id,v_source_id,v_cpf,v_name,nullif(v_patient->>'birthDate',''),
       nullif(v_patient->>'insurance',''),nullif(v_patient->>'job',''),new.service_day,now())
    on conflict (clinic_id,source_queue_id) do update
      set cpf=excluded.cpf,full_name=excluded.full_name,birth_date=excluded.birth_date,
          insurance=excluded.insurance,job_title=excluded.job_title,
          registered_on=excluded.registered_on,updated_at=now();
  end loop;
  return new;
end;
$function$;
revoke all on function app_private.sync_markys_laboratorio_patient_directory() from public,anon,authenticated;
drop trigger if exists markys_sync_laboratorio_patient_directory on app_private.markys_sga_queue_tenants;
create trigger markys_sync_laboratorio_patient_directory
after insert or update of queue on app_private.markys_sga_queue_tenants
for each row execute function app_private.sync_markys_laboratorio_patient_directory();

insert into public.markys_patient_directory
  (clinic_id,source_queue_id,cpf,full_name,birth_date,insurance,job_title,registered_on)
select q.clinic_id,p.value->>'id',
  case when length(regexp_replace(coalesce(p.value->>'cpf',''),'[^0-9]','','g'))=11
    then regexp_replace(p.value->>'cpf','[^0-9]','','g') else null end,
  btrim(p.value->>'name'),nullif(p.value->>'birthDate',''),
  nullif(p.value->>'insurance',''),nullif(p.value->>'job',''),q.service_day
from app_private.markys_sga_queue_tenants q
cross join lateral jsonb_array_elements(coalesce(q.queue,'[]'::jsonb)) p(value)
where nullif(btrim(p.value->>'id'),'') is not null
  and nullif(btrim(p.value->>'name'),'') is not null
on conflict (clinic_id,source_queue_id) do update
set cpf=excluded.cpf,full_name=excluded.full_name,birth_date=excluded.birth_date,
    insurance=excluded.insurance,job_title=excluded.job_title,
    registered_on=excluded.registered_on,updated_at=now();

create table if not exists public.lab_departments (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  name text not null check(char_length(btrim(name)) between 2 and 100),
  description text,active boolean not null default true,display_order integer not null default 0,
  created_by uuid references auth.users(id),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
  unique(clinic_id,id)
);
create unique index if not exists lab_departments_clinic_name_uq on public.lab_departments(clinic_id,lower(name));

create table if not exists public.lab_team_members (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  profile_id uuid not null references public.profiles(id) on delete restrict,
  professional_title text,registration_number text,is_technical_responsible boolean not null default false,
  active boolean not null default true,created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
  unique(clinic_id,id),unique(clinic_id,profile_id)
);
create or replace function app_private.validate_markys_lab_team_member_clinic()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
declare v_role text;v_clinic uuid;v_active boolean;
begin
 select role,clinic_id,active into v_role,v_clinic,v_active from public.profiles where id=new.profile_id;
 if v_active is distinct from true or v_role not in ('master','administrador','laboratorio') then
  raise exception 'Perfil não autorizado para a equipe do Laboratório' using errcode='42501';
 end if;
 if v_role<>'master' and v_clinic is distinct from new.clinic_id then
  raise exception 'Não é permitido vincular profissional de outra clínica' using errcode='42501';
 end if;
 return new;
end;$$;
revoke all on function app_private.validate_markys_lab_team_member_clinic() from public,anon,authenticated;
drop trigger if exists markys_lab_team_member_clinic_guard on public.lab_team_members;
create trigger markys_lab_team_member_clinic_guard before insert or update of clinic_id,profile_id on public.lab_team_members
for each row execute function app_private.validate_markys_lab_team_member_clinic();

create table if not exists public.lab_exams (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  code text,name text not null check(char_length(btrim(name)) between 2 and 180),
  department_id uuid,specimen_type text,collection_instructions text,processing_instructions text,
  estimated_hours integer not null default 24 check(estimated_hours between 1 and 8760),
  active boolean not null default true,created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
  unique(clinic_id,id),
  foreign key(clinic_id,department_id) references public.lab_departments(clinic_id,id) on delete restrict
);
create unique index if not exists lab_exams_clinic_code_uq on public.lab_exams(clinic_id,code) where code is not null;
create unique index if not exists lab_exams_clinic_name_uq on public.lab_exams(clinic_id,lower(name));
create index if not exists lab_exams_name_idx on public.lab_exams(clinic_id,lower(name));

create table if not exists public.lab_exam_parameters (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  exam_id uuid not null,name text not null check(char_length(btrim(name)) between 1 and 120),
  result_type text not null default 'text' check(result_type in ('text','numeric','boolean')),
  unit text,reference_min numeric,reference_max numeric,reference_text text,
  display_order integer not null default 0,required boolean not null default true,
  created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
  foreign key(clinic_id,exam_id) references public.lab_exams(clinic_id,id) on delete cascade,
  check(reference_min is null or reference_max is null or reference_min<=reference_max)
);

create table if not exists public.lab_orders (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  order_number bigint generated by default as identity unique,
  patient_source_id text not null,
  requested_at timestamptz not null default now(),requested_by uuid references auth.users(id),clinical_notes text,
  priority text not null default 'normal' check(priority in ('normal','urgent')),
  status text not null default 'requested' check(status in ('requested','collecting','processing','awaiting_validation','released','cancelled')),
  created_by uuid not null default auth.uid() references auth.users(id),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
  unique(clinic_id,id),
  foreign key(clinic_id,patient_source_id) references public.markys_patient_directory(clinic_id,source_queue_id) on delete restrict
);
create index if not exists lab_orders_patient_idx on public.lab_orders(clinic_id,patient_source_id,requested_at desc);
create index if not exists lab_orders_status_idx on public.lab_orders(clinic_id,status,requested_at desc);

create table if not exists public.lab_order_items (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  order_id uuid not null,exam_id uuid not null,
  status text not null default 'requested' check(status in ('requested','awaiting_collection','collected','processing','awaiting_validation','validated','released','cancelled')),
  display_order integer not null default 0,created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
  unique(clinic_id,id),unique(clinic_id,order_id,exam_id),
  foreign key(clinic_id,order_id) references public.lab_orders(clinic_id,id) on delete cascade,
  foreign key(clinic_id,exam_id) references public.lab_exams(clinic_id,id) on delete restrict
);
create index if not exists lab_order_items_status_idx on public.lab_order_items(clinic_id,status);

create table if not exists public.lab_specimens (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  order_item_id uuid not null,barcode text not null unique,specimen_type text not null,
  collected_at timestamptz,collected_by uuid references auth.users(id),received_at timestamptz,received_by uuid references auth.users(id),
  status text not null default 'awaiting_collection' check(status in ('awaiting_collection','collected','received','rejected','discarded')),
  rejection_reason text,notes text,created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
  foreign key(clinic_id,order_item_id) references public.lab_order_items(clinic_id,id) on delete cascade
);
create index if not exists lab_specimens_item_idx on public.lab_specimens(clinic_id,order_item_id);

create table if not exists public.lab_processing_events (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  order_item_id uuid not null,department_id uuid,status text not null check(status in ('received','in_progress','completed','blocked','repeated')),
  notes text,performed_by uuid references auth.users(id),performed_at timestamptz not null default now(),created_at timestamptz not null default now(),
  foreign key(clinic_id,order_item_id) references public.lab_order_items(clinic_id,id) on delete cascade,
  foreign key(clinic_id,department_id) references public.lab_departments(clinic_id,id) on delete restrict
);
create index if not exists lab_processing_item_idx on public.lab_processing_events(clinic_id,order_item_id,performed_at desc);

create table if not exists public.lab_results (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  order_item_id uuid not null,result_text text,result_numeric numeric,result_unit text,reference_min numeric,reference_max numeric,reference_text text,
  abnormal_flag text not null default 'not_evaluated' check(abnormal_flag in ('not_evaluated','normal','low','high','critical','qualitative')),
  status text not null default 'draft' check(status in ('draft','entered','validated','released','amended')),
  entered_by uuid references auth.users(id),entered_at timestamptz,validated_by uuid references auth.users(id),validated_at timestamptz,
  released_by uuid references auth.users(id),released_at timestamptz,report_path text,notes text,
  created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
  unique(clinic_id,order_item_id),unique(clinic_id,id),
  foreign key(clinic_id,order_item_id) references public.lab_order_items(clinic_id,id) on delete cascade,
  check(reference_min is null or reference_max is null or reference_min<=reference_max),
  check(status not in ('validated','released','amended') or (validated_by is not null and validated_at is not null)),
  check(status<>'released' or (released_by is not null and released_at is not null))
);
create index if not exists lab_results_status_idx on public.lab_results(clinic_id,status,updated_at desc);

create table if not exists public.lab_result_audit (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  result_id uuid not null,action text not null,previous_status text,new_status text,
  performed_by uuid references auth.users(id),performed_at timestamptz not null default now(),details jsonb not null default '{}'::jsonb,
  foreign key(clinic_id,result_id) references public.lab_results(clinic_id,id) on delete restrict
);
create index if not exists lab_result_audit_result_idx on public.lab_result_audit(clinic_id,result_id,performed_at desc);

create table if not exists public.lab_result_access (
  id uuid primary key default gen_random_uuid(),
  clinic_id uuid not null default coalesce(private.current_markys_clinic_id(),'00000000-0000-4000-8000-000000000001'::uuid) references public.markys_clinics(id) on delete cascade,
  order_id uuid not null,access_code_hash text not null unique,cpf_hash text not null,
  expires_at timestamptz,revoked_at timestamptz,created_by uuid references auth.users(id),created_at timestamptz not null default now(),
  foreign key(clinic_id,order_id) references public.lab_orders(clinic_id,id) on delete cascade
);

create or replace function private.lab_is_technical_responsible()
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
  select 1 from public.lab_team_members m join public.profiles p on p.id=m.profile_id
  where m.clinic_id=(select private.current_markys_clinic_id())
    and m.profile_id=(select auth.uid()) and m.active is true and m.is_technical_responsible is true
    and p.active is true and p.role in ('master','administrador','laboratorio')
 )
$$;
revoke all on function private.lab_is_technical_responsible() from public,anon;
grant execute on function private.lab_is_technical_responsible() to authenticated;

create or replace function public.lab_audit_result_status()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if tg_op='INSERT' then
  insert into public.lab_result_audit(clinic_id,result_id,action,new_status,performed_by,details)
  values(new.clinic_id,new.id,'created',new.status,auth.uid(),jsonb_build_object('abnormal_flag',new.abnormal_flag));
 elsif old.status is distinct from new.status then
  insert into public.lab_result_audit(clinic_id,result_id,action,previous_status,new_status,performed_by)
  values(new.clinic_id,new.id,'status_changed',old.status,new.status,auth.uid());
 end if;
 return new;
end;$$;
revoke all on function public.lab_audit_result_status() from public,anon,authenticated;
drop trigger if exists lab_result_status_audit on public.lab_results;
create trigger lab_result_status_audit after insert or update of status on public.lab_results
for each row execute function public.lab_audit_result_status();

do $$
declare t text;
begin
 foreach t in array array['lab_departments','lab_team_members','lab_exams','lab_exam_parameters','lab_orders','lab_order_items','lab_specimens','lab_processing_events','lab_results','lab_result_audit','lab_result_access'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon,public',t);
  execute format('grant select,insert,update,delete on public.%I to authenticated',t);
  execute format('drop policy if exists lab_staff_select on public.%I',t);
  execute format('create policy lab_staff_select on public.%I for select to authenticated using (clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array[''master'',''administrador'',''laboratorio'']::text[]))',t);
 end loop;
end $$;
grant usage,select on sequence public.lab_orders_order_number_seq to authenticated;

drop policy if exists lab_admin_manage_team on public.lab_team_members;
create policy lab_admin_manage_team on public.lab_team_members for all to authenticated
using(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador']::text[]));
drop policy if exists lab_admin_manage_catalog on public.lab_departments;
create policy lab_admin_manage_catalog on public.lab_departments for all to authenticated
using(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador']::text[]));
drop policy if exists lab_admin_manage_exams on public.lab_exams;
create policy lab_admin_manage_exams on public.lab_exams for all to authenticated
using(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador']::text[]));
drop policy if exists lab_admin_manage_parameters on public.lab_exam_parameters;
create policy lab_admin_manage_parameters on public.lab_exam_parameters for all to authenticated
using(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador']::text[]));

drop policy if exists lab_operator_insert_orders on public.lab_orders;
create policy lab_operator_insert_orders on public.lab_orders for insert to authenticated
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));
drop policy if exists lab_operator_update_orders on public.lab_orders;
create policy lab_operator_update_orders on public.lab_orders for update to authenticated
using(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));
drop policy if exists lab_operator_insert_items on public.lab_order_items;
create policy lab_operator_insert_items on public.lab_order_items for insert to authenticated
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));
drop policy if exists lab_operator_update_items on public.lab_order_items;
create policy lab_operator_update_items on public.lab_order_items for update to authenticated
using(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));
drop policy if exists lab_operator_write_specimens on public.lab_specimens;
create policy lab_operator_write_specimens on public.lab_specimens for all to authenticated
using(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));
drop policy if exists lab_operator_write_processing on public.lab_processing_events;
create policy lab_operator_write_processing on public.lab_processing_events for all to authenticated
using(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id()) and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));
drop policy if exists lab_operator_insert_results on public.lab_results;
create policy lab_operator_insert_results on public.lab_results for insert to authenticated
with check(clinic_id=(select private.current_markys_clinic_id())
 and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[])
 and status in ('draft','entered'));
drop policy if exists lab_operator_update_results on public.lab_results;
create policy lab_operator_update_results on public.lab_results for update to authenticated
using(clinic_id=(select private.current_markys_clinic_id())
 and ((select private.current_active_role())=any(array['master','administrador']::text[])
  or ((select private.current_active_role())='laboratorio' and (status in ('draft','entered') or (select private.lab_is_technical_responsible())))))
with check(clinic_id=(select private.current_markys_clinic_id())
 and (((select private.current_active_role())='laboratorio' and status in ('draft','entered'))
  or ((select private.lab_is_technical_responsible()) and status in ('validated','released','amended'))
  or ((select private.current_active_role())=any(array['master','administrador']::text[]) and status in ('draft','entered'))));
drop policy if exists lab_audit_read on public.lab_result_audit;
create policy lab_audit_read on public.lab_result_audit for select to authenticated
using(clinic_id=(select private.current_markys_clinic_id())
 and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));
drop policy if exists lab_access_manage on public.lab_result_access;
create policy lab_access_manage on public.lab_result_access for all to authenticated
using(clinic_id=(select private.current_markys_clinic_id())
 and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]))
with check(clinic_id=(select private.current_markys_clinic_id())
 and (select private.current_active_role())=any(array['master','administrador','laboratorio']::text[]));

create or replace function public.lab_public_result_lookup(p_access_code text,p_cpf text)
returns table(order_number bigint,patient_name text,exam_name text,result_text text,result_numeric numeric,result_unit text,reference_text text,abnormal_flag text,released_at timestamptz)
language sql stable security definer set search_path=pg_catalog,public,extensions
as $$
 select o.order_number,d.full_name,e.name,r.result_text,r.result_numeric,r.result_unit,r.reference_text,r.abnormal_flag,r.released_at
 from public.lab_result_access a
 join public.lab_orders o on o.id=a.order_id and o.clinic_id=a.clinic_id
 join public.markys_patient_directory d on d.source_queue_id=o.patient_source_id and d.clinic_id=o.clinic_id
 join public.lab_order_items i on i.order_id=o.id and i.clinic_id=o.clinic_id
 join public.lab_exams e on e.id=i.exam_id and e.clinic_id=i.clinic_id
 join public.lab_results r on r.order_item_id=i.id and r.clinic_id=i.clinic_id
 where a.access_code_hash=encode(extensions.digest(lower(btrim(coalesce(p_access_code,''))),'sha256'),'hex')
  and a.cpf_hash=encode(extensions.digest(regexp_replace(coalesce(p_cpf,''),'[^0-9]','','g')||':'||lower(btrim(coalesce(p_access_code,''))),'sha256'),'hex')
  and length(regexp_replace(coalesce(p_cpf,''),'[^0-9]','','g'))=11
  and a.revoked_at is null and (a.expires_at is null or a.expires_at>now())
  and r.status='released' and i.status='released' and o.status='released'
 order by e.name;
$$;
revoke all on function public.lab_public_result_lookup(text,text) from public;
grant execute on function public.lab_public_result_lookup(text,text) to anon,authenticated;

comment on table public.markys_patient_directory is 'Índice de leitura do cadastro da Recepção por clínica; sincronizado pela fila tenant do MARKYS SGA.';
comment on table public.lab_orders is 'Solicitações laboratoriais isoladas por clínica (clinic_id).';
comment on table public.lab_results is 'Resultados laboratoriais com validação técnica e liberação auditada por clínica.';

-- O perfil Laboratório pode consultar a fila da sua clínica ao usar
-- explicitamente "Voltar à Recepção"; o RPC de escrita continua bloqueado.
create or replace function public.markys_sga_queue_get_tenant(p_clinic_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog as $$
declare v_clinic uuid;v_role text;v_day date:=app_private.markys_sga_local_day();v_queue jsonb;v_version bigint;
begin
 select p.role into v_role from public.profiles p where p.id=(select auth.uid()) and p.active=true;
 if v_role not in ('master','recepcao','profissional','financeiro','administrador','laboratorio') then
  raise exception 'Perfil sem permissão para fila' using errcode='42501';
 end if;
 v_clinic:=app_private.markys_sga_queue_clinic_for_user(p_clinic_id);
 select q.queue,q.version into v_queue,v_version from app_private.markys_sga_queue_tenants q
 where q.clinic_id=v_clinic and q.service_day=v_day;
 return jsonb_build_object('queue',coalesce(v_queue,'[]'::jsonb),'version',coalesce(v_version,0),'clinic_id',v_clinic);
end; $$;
revoke all on function public.markys_sga_queue_get_tenant(uuid) from public,anon;
grant execute on function public.markys_sga_queue_get_tenant(uuid) to authenticated;

drop policy if exists markys_sga_staff_tenant_queue_broadcast_read on realtime.messages;
create policy markys_sga_staff_tenant_queue_broadcast_read on realtime.messages for select to authenticated
using ((select realtime.topic()) like 'markys-sga-queue-clinic-%' and exists(
 select 1 from public.profiles p where p.id=(select auth.uid()) and p.active=true
 and (p.role='master' or p.clinic_id::text=split_part((select realtime.topic()),'markys-sga-queue-clinic-',2))
 and p.role=any(array['master','recepcao','profissional','financeiro','administrador','laboratorio']::text[])
));

-- Expõe somente o contexto da clínica vinculada à sessão atual.
-- A tabela markys_clinics continua inacessível diretamente aos usuários comuns.
create or replace function public.markys_current_clinic_context()
returns table(id uuid,name text,slug text)
language sql
stable
security definer
set search_path=''
as $$
 select c.id,c.name,c.slug
 from public.markys_clinics c
 where c.id=(select private.current_markys_clinic_id()) and c.active is true
   and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.active is true)
$$;
revoke all on function public.markys_current_clinic_context() from public,anon;
grant execute on function public.markys_current_clinic_context() to authenticated;
