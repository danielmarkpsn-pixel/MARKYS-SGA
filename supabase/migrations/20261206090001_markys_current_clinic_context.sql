-- MARKYS SGA: expõe com segurança a identidade da clínica da sessão atual.
-- A tabela de clínicas permanece sem leitura direta pelos usuários comuns.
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
