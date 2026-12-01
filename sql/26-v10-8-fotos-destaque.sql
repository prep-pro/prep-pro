-- v10.8 · Fotos para destaque no Instagram
-- O usuário manda a foto do carro e autoriza o uso. Só acrescenta tabela, função e políticas novas.
create table if not exists public.destaques (
  id bigint generated always as identity primary key,
  criado_em timestamptz not null default now(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  project_id uuid references public.projects(id) on delete set null,
  foto text not null check (char_length(foto) <= 300),
  instagram text check (char_length(instagram) <= 40),
  autoriza boolean not null check (autoriza),
  status text not null default 'nova' check (status in ('nova', 'postado', 'descartado')),
  obs text check (char_length(obs) <= 500)
);
create index if not exists destaques_user_idx on public.destaques (user_id);
create index if not exists destaques_project_idx on public.destaques (project_id);
alter table public.destaques enable row level security;

-- o usuário só envia em nome próprio, com foto da própria pasta e status inicial
drop policy if exists "destaque enviar" on public.destaques;
create policy "destaque enviar" on public.destaques for insert to authenticated
  with check (user_id = (select auth.uid()) and status = 'nova' and obs is null
              and foto like (select auth.uid())::text || '/%');
drop policy if exists "destaque ver" on public.destaques;
create policy "destaque ver" on public.destaques for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));
drop policy if exists "destaque admin altera" on public.destaques;
create policy "destaque admin altera" on public.destaques for update to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));
grant select, insert on public.destaques to authenticated;
grant update (status, obs) on public.destaques to authenticated;

-- o admin consegue abrir/baixar só as fotos enviadas para destaque
create or replace function public.foto_destaque(p_nome text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() and exists (select 1 from destaques d where d.foto = p_nome)
$$;
revoke all on function public.foto_destaque(text) from public, anon;
grant execute on function public.foto_destaque(text) to authenticated;
drop policy if exists "diario: admin ve fotos de destaque" on storage.objects;
create policy "diario: admin ve fotos de destaque" on storage.objects for select to authenticated
  using (bucket_id = 'diario' and public.foto_destaque(name));

-- painel do admin: foto + números do projeto + contato
create or replace function public.admin_destaques() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Só o administrador.'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'id', d.id, 'criado_em', d.criado_em, 'foto', d.foto, 'instagram', d.instagram, 'status', d.status, 'obs', d.obs,
      'nome', pf.nome, 'celular', pf.celular, 'cidade', pf.cidade, 'uf', pf.uf,
      'projeto', p.nome, 'slug', case when p.publico then p.slug end, 'objetivo', p.objetivo, 'marcha', p.marcha,
      'carro', case when c.id is null then null else concat_ws(' ', c.marca, c.modelo, c.motor) end, 'cv_fabrica', c.potencia_cv,
      'itens', (select count(*) from project_items i where i.project_id = p.id),
      'feitos', (select count(*) from project_items i where i.project_id = p.id and i.status = 'instalado'),
      'cv', (select d2.potencia_cv from project_dyno d2 where d2.project_id = p.id order by d2.data desc limit 1)
    ) order by d.criado_em desc), '[]'::jsonb)
    from destaques d
    left join profiles pf on pf.id = d.user_id
    left join projects p on p.id = d.project_id
    left join car_models c on c.id = p.car_model_id);
end $$;
revoke all on function public.admin_destaques() from public, anon;
grant execute on function public.admin_destaques() to authenticated;
