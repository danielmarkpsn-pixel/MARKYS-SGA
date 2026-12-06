-- MARKYS SGA: restaura o merge por campo e a proteção de transições na RPC tenant-aware.
-- Mantém a assinatura da RPC e o isolamento clinic_id. Não executar sem autorização do usuário.

create or replace function app_private.markys_sga_merge_queue_patient_patch(
  p_expected jsonb, p_current jsonb, p_patient jsonb, p_patient_id text
)
returns jsonb
language plpgsql
set search_path to 'pg_catalog'
as $function$
declare
  v_merged jsonb;
  v_key text;
  v_service_key text;
  v_expected_has boolean;
  v_patient_has boolean;
  v_current_has boolean;
  v_expected_states jsonb;
  v_patient_states jsonb;
  v_current_states jsonb;
  v_merged_states jsonb;
  v_base_service_has boolean;
  v_client_service_has boolean;
  v_remote_service_has boolean;
  v_total_services integer;
  v_released_services integer;
  v_has_active_service boolean;
  v_derived_status text;
begin
  if p_expected is not null and jsonb_typeof(p_expected) <> 'object' then
    raise exception 'Estado anterior do paciente inválido' using errcode = '22023';
  end if;
  if p_current is not null and jsonb_typeof(p_current) <> 'object' then
    raise exception 'Estado atual do paciente inválido' using errcode = '22023';
  end if;
  if p_patient is not null and jsonb_typeof(p_patient) <> 'object' then
    raise exception 'Novo estado do paciente inválido' using errcode = '22023';
  end if;

  if p_expected is null then
    if p_current is not null then
      raise exception 'QUEUE_CONFLICT: este paciente já foi cadastrado em outro dispositivo. Atualize e tente novamente.' using errcode = '40001';
    end if;
    if p_patient is null then
      raise exception 'Paciente não encontrado para remoção' using errcode = 'P0002';
    end if;
    return p_patient;
  end if;

  if p_patient is null then
    if p_current is distinct from p_expected then
      raise exception 'QUEUE_CONFLICT: este paciente foi alterado em outro dispositivo. Atualize e tente novamente.' using errcode = '40001';
    end if;
    return null;
  end if;

  if p_current is null then
    raise exception 'QUEUE_CONFLICT: este paciente foi removido em outro dispositivo. Atualize e tente novamente.' using errcode = '40001';
  end if;

  if p_expected->>'id' is distinct from p_patient_id
     or p_patient->>'id' is distinct from p_patient_id
     or p_expected->>'day' is distinct from p_patient->>'day' then
    raise exception 'Identificador ou data do paciente não podem ser alterados' using errcode = '22023';
  end if;

  v_merged := p_current;

  for v_key in
    select keys.key_name
      from (
        select jsonb_object_keys(p_expected) as key_name
        union
        select jsonb_object_keys(p_patient) as key_name
      ) keys
  loop
    v_expected_has := p_expected ? v_key;
    v_patient_has := p_patient ? v_key;

    if v_expected_has = v_patient_has
       and (not v_expected_has or p_expected->v_key is not distinct from p_patient->v_key) then
      continue;
    end if;

    -- Top-level status is a summary, not the source of truth for multi-service patients.
    -- Independent room updates are merged by serviceStates and the summary is recalculated.
    if v_key = 'status'
       and jsonb_typeof(v_merged->'serviceStates') = 'object'
       and (select count(*) from jsonb_each(v_merged->'serviceStates')) > 0 then
      continue;
    end if;

    if v_key = 'serviceStates'
       and (not v_expected_has or jsonb_typeof(p_expected->v_key) = 'object')
       and (not v_patient_has or jsonb_typeof(p_patient->v_key) = 'object')
       and (not (p_current ? v_key) or jsonb_typeof(p_current->v_key) = 'object') then
      v_expected_states := case when v_expected_has then p_expected->v_key else '{}'::jsonb end;
      v_patient_states := case when v_patient_has then p_patient->v_key else '{}'::jsonb end;
      v_current_states := case when p_current ? v_key then p_current->v_key else '{}'::jsonb end;
      v_merged_states := v_current_states;

      for v_service_key in
        select service_keys.key_name
          from (
            select jsonb_object_keys(v_expected_states) as key_name
            union
            select jsonb_object_keys(v_patient_states) as key_name
          ) service_keys
      loop
        v_base_service_has := v_expected_states ? v_service_key;
        v_client_service_has := v_patient_states ? v_service_key;
        v_remote_service_has := v_current_states ? v_service_key;

        if v_base_service_has = v_client_service_has
           and (not v_base_service_has or v_expected_states->v_service_key is not distinct from v_patient_states->v_service_key) then
          continue;
        end if;

        if (v_remote_service_has is distinct from v_base_service_has
            or (v_base_service_has and v_current_states->v_service_key is distinct from v_expected_states->v_service_key))
           and (v_remote_service_has is distinct from v_client_service_has
            or (v_client_service_has and v_current_states->v_service_key is distinct from v_patient_states->v_service_key)) then
          raise exception 'QUEUE_CONFLICT: o mesmo atendimento foi alterado em outro dispositivo. Atualize e tente novamente.' using errcode = '40001';
        end if;

        if v_client_service_has then
          v_merged_states := jsonb_set(v_merged_states, array[v_service_key], v_patient_states->v_service_key, true);
        else
          v_merged_states := v_merged_states - v_service_key;
        end if;
      end loop;

      if v_merged_states = '{}'::jsonb and not v_patient_has and not (p_current ? v_key) then
        v_merged := v_merged - v_key;
      else
        v_merged := jsonb_set(v_merged, array[v_key], v_merged_states, true);
      end if;
      continue;
    end if;

    v_current_has := p_current ? v_key;
    if (v_current_has is distinct from v_expected_has
        or (v_expected_has and p_current->v_key is distinct from p_expected->v_key))
       and (v_current_has is distinct from v_patient_has
        or (v_patient_has and p_current->v_key is distinct from p_patient->v_key)) then
      raise exception 'QUEUE_CONFLICT: o campo "%" deste paciente foi alterado em outro dispositivo. Atualize e tente novamente.', v_key using errcode = '40001';
    end if;

    if v_patient_has then
      v_merged := jsonb_set(v_merged, array[v_key], p_patient->v_key, true);
    else
      v_merged := v_merged - v_key;
    end if;
  end loop;

  if jsonb_typeof(v_merged->'serviceStates') = 'object'
     and (select count(*) from jsonb_each(v_merged->'serviceStates')) > 0 then
    select count(*),
           count(*) filter (where lower(coalesce(value->>'status', '')) = 'liberado'),
           coalesce(bool_or(lower(coalesce(value->>'status', '')) in ('chamado', 'atendendo')), false)
      into v_total_services, v_released_services, v_has_active_service
      from jsonb_each(v_merged->'serviceStates');

    if v_total_services > 0 and v_released_services = v_total_services then
      v_derived_status := 'Atendido';
    elsif v_has_active_service then
      v_derived_status := 'Chamado';
    else
      v_derived_status := 'Aguardando';
    end if;

    v_merged := jsonb_set(v_merged, '{status}', to_jsonb(v_derived_status), true);
  end if;

  return v_merged;
end;
$function$;


revoke all on function app_private.markys_sga_merge_queue_patient_patch(jsonb,jsonb,jsonb,text) from public,anon,authenticated;



-- A função tenant-aware reaplica o merge por campo, sem remover clinic_id.
create or replace function public.markys_sga_queue_write_tenant(p_changes jsonb,p_clinic_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog
as $function$
declare
  v_clinic uuid;
  v_role text;
  v_day date := app_private.markys_sga_local_day();
  v_queue jsonb;
  v_next jsonb;
  v_change jsonb;
  v_id text;
  v_expected jsonb;
  v_patient jsonb;
  v_current jsonb;
  v_merged jsonb;
  v_found boolean;
  v_total integer := 0;
  v_version bigint;
  v_old_states jsonb;
  v_new_states jsonb;
  v_service text;
  v_old_status text;
  v_new_status text;
  v_changed_states integer;
  v_service_valid boolean;
begin
  v_clinic := app_private.markys_sga_queue_clinic_for_user(p_clinic_id);
  select p.role into v_role from public.profiles p
  where p.id=(select auth.uid()) and p.active=true;

  if coalesce(v_role,'') not in ('master','recepcao','profissional','financeiro','administrador') then
    raise exception 'Perfil sem permissão para alterar a fila' using errcode='42501';
  end if;
  if p_changes is null or jsonb_typeof(p_changes)<>'array'
     or jsonb_array_length(p_changes)<1 or jsonb_array_length(p_changes)>500 then
    raise exception 'Lista de alterações inválida' using errcode='22023';
  end if;
  if pg_column_size(p_changes)>8388608 then
    raise exception 'O lote de alterações excede o limite de 8 MB' using errcode='22023';
  end if;
  if exists(
    select 1 from jsonb_array_elements(p_changes) c(value)
    group by c.value->>'id' having count(*)>1
  ) then
    raise exception 'A lista contém identificadores repetidos' using errcode='22023';
  end if;

  perform pg_advisory_xact_lock(hashtext('markys_sga_queue_tenant'),hashtext(v_clinic::text));
  select q.queue,q.version into v_queue,v_version
  from app_private.markys_sga_queue_tenants q
  where q.clinic_id=v_clinic and q.service_day=v_day
  for update;
  v_queue:=coalesce(v_queue,'[]'::jsonb);
  v_version:=coalesce(v_version,0);

  for v_change in select value from jsonb_array_elements(p_changes) loop
    v_id:=nullif(v_change->>'id','');
    v_expected:=nullif(v_change->'expected','null'::jsonb);
    v_patient:=nullif(v_change->'patient','null'::jsonb);
    if v_id is null or jsonb_typeof(v_change)<>'object'
       or not(v_change?'expected') or not(v_change?'patient') then
      raise exception 'Alteração da fila inválida' using errcode='22023';
    end if;
    if v_patient is not null and (
      jsonb_typeof(v_patient)<>'object'
      or v_patient->>'id' is distinct from v_id
      or v_patient->>'day' is distinct from v_day::text
    ) then
      raise exception 'Registro de paciente inválido ou data fora do dia corrente' using errcode='22023';
    end if;

    select value into v_current
    from jsonb_array_elements(v_queue)
    where value->>'id'=v_id
    limit 1;
    v_found:=found;

    v_merged:=app_private.markys_sga_merge_queue_patient_patch(
      v_expected,
      case when v_found then v_current else null end,
      v_patient,
      v_id
    );

    if v_role='profissional' then
      if not v_found or v_patient is null or
        (v_expected-array['status','serviceStates','activeService','calledAt','calledService','calledLabel','callDisplayMode','attendingAt','attendedAt','exitTime','releasedAt']::text[])
        is distinct from
        (v_patient-array['status','serviceStates','activeService','calledAt','calledService','calledLabel','callDisplayMode','attendingAt','attendedAt','exitTime','releasedAt']::text[]) then
        raise exception 'Profissional só pode alterar andamento dos atendimentos existentes' using errcode='42501';
      end if;

      if jsonb_typeof(v_patient->'serviceStates')<>'object' then
        raise exception 'Estados do atendimento inválidos' using errcode='22023';
      end if;
      v_old_states:=case when jsonb_typeof(v_expected->'serviceStates')='object' then v_expected->'serviceStates' else '{}'::jsonb end;
      v_new_states:=v_patient->'serviceStates';
      v_changed_states:=0;

      for v_service in
        select keys.key from (
          select key from jsonb_object_keys(v_old_states)
          union
          select key from jsonb_object_keys(v_new_states)
        ) as keys
      loop
        if (v_old_states->v_service) is distinct from (v_new_states->v_service) then
          v_changed_states:=v_changed_states+1;
          v_old_status:=coalesce(v_old_states->v_service->>'status','Aguardando');
          v_new_status:=v_new_states->v_service->>'status';
          if v_new_status is null or v_new_status not in ('Aguardando','Chamado','Atendendo','Liberado') then
            raise exception 'Estado de atendimento inválido' using errcode='22023';
          end if;
          if jsonb_typeof(v_current->'services')='array' then
            v_service_valid:=(v_current->'services') ? v_service;
          elsif coalesce(v_current->>'service','')<>'' then
            v_service_valid:=v_service=any(array(
              select trim(item) from unnest(string_to_array(v_current->>'service',',')) as split(item)
            ));
          else
            v_service_valid:=v_current->>'room'=v_service;
          end if;
          if not coalesce(v_service_valid,false) then
            raise exception 'Profissional não pode alterar serviço não vinculado ao paciente' using errcode='42501';
          end if;
          if not (
            (v_old_status='Aguardando' and v_new_status='Chamado') or
            (v_old_status='Chamado' and v_new_status in ('Atendendo','Aguardando','Chamado')) or
            (v_old_status='Atendendo' and v_new_status='Liberado')
          ) then
            raise exception 'Transição inválida: % -> %',v_old_status,v_new_status using errcode='42501';
          end if;
        end if;
      end loop;
      if v_changed_states<>1 then
        raise exception 'Profissional deve alterar o andamento de apenas um serviço por ação' using errcode='42501';
      end if;
    end if;

    select coalesce(jsonb_agg(
      case when value->>'id'=v_id then v_merged else value end order by ord
    ),'[]'::jsonb)
    into v_next
    from jsonb_array_elements(v_queue) with ordinality as x(value,ord)
    where not(value->>'id'=v_id and v_merged is null);
    if not v_found and v_merged is not null then
      v_next:=v_next||jsonb_build_array(v_merged);
    end if;
    v_queue:=v_next;
    v_total:=v_total+1;
  end loop;

  if v_total>0 then
    insert into app_private.markys_sga_queue_tenants(clinic_id,service_day,queue,version,updated_by,updated_at)
    values(v_clinic,v_day,v_queue,v_version+1,(select auth.uid()),now())
    on conflict(clinic_id,service_day) do update
      set queue=excluded.queue,version=excluded.version,updated_by=excluded.updated_by,updated_at=excluded.updated_at;
    v_version:=v_version+1;
  end if;

  return jsonb_build_object('version',v_version,'clinic_id',v_clinic,'updated_at',now());
end;
$function$;

revoke all on function public.markys_sga_queue_write_tenant(jsonb,uuid) from public,anon;
grant execute on function public.markys_sga_queue_write_tenant(jsonb,uuid) to authenticated;

comment on function public.markys_sga_queue_write_tenant(jsonb,uuid) is
  'Atualização atômica da fila por clinic_id, com merge por campo e proteção de transições do Profissional.';
