create or replace function public.markys_sga_get_my_clinic_slug()
returns text
language sql
stable
security definer
set search_path = ''
as $function$
  select c.slug
  from public.profiles p
  join public.markys_clinics c
    on c.id = p.clinic_id
   and c.active is true
  where p.id = (select auth.uid())
    and p.active is true
    and p.role <> 'master'
  limit 1;
$function$;

revoke all on function public.markys_sga_get_my_clinic_slug() from public;
revoke all on function public.markys_sga_get_my_clinic_slug() from anon;
grant execute on function public.markys_sga_get_my_clinic_slug() to authenticated;
