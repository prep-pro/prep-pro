-- v11.1 · Curtir projetos da Comunidade (uma curtida por pessoa, só com conta, só em projeto público)
create table if not exists public.curtidas (
  project_id uuid not null references public.projects(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  criado_em timestamptz not null default now(),
  primary key (project_id, user_id)
);
create index if not exists curtidas_user_idx on public.curtidas (user_id);
alter table public.curtidas enable row level security;
drop policy if exists "curtidas proprias" on public.curtidas;
create policy "curtidas proprias" on public.curtidas for select to authenticated using (user_id = (select auth.uid())
  or exists (select 1 from projects p where p.id = project_id and p.user_id = (select auth.uid())));
grant select on public.curtidas to authenticated;

-- curtir / descurtir pelo código do link público; devolve o total atualizado
create or replace function public.curtir(p_slug text, p_on boolean)
returns int language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if auth.uid() is null then raise exception 'Entre na sua conta para curtir.'; end if;
  select id into v_id from projects where slug = p_slug and publico;
  if v_id is null then raise exception 'Projeto não encontrado.'; end if;
  if p_on then insert into curtidas (project_id, user_id) values (v_id, auth.uid()) on conflict do nothing;
  else delete from curtidas where project_id = v_id and user_id = auth.uid(); end if;
  return (select count(*) from curtidas where project_id = v_id);
end $$;
revoke all on function public.curtir(text, boolean) from public, anon;
grant execute on function public.curtir(text, boolean) to authenticated;

create or replace function public.projeto_publico(p_slug text) returns jsonb
language sql volatile security definer set search_path = public as $$
  select jsonb_build_object(
    'nome', p.nome,
    'objetivo', p.objetivo,
    'marcha', p.marcha,
    'capa', p.capa,
    'curtidas', (select count(*) from curtidas k where k.project_id = p.id),
    'curti', exists (select 1 from curtidas k where k.project_id = p.id and k.user_id = auth.uid()),
    'preparadores', (select coalesce(jsonb_agg(jsonb_build_object('id', pp.preparador_id, 'nome', pr.nome_oficina, 'cidade', pr.cidade, 'uf', pr.uf,
                       'verificado', pr.verificado, 'servico', pp.servico) order by pp.respondido_em), '[]'::jsonb)
                     from projeto_preparador pp join preparadores pr on pr.user_id = pp.preparador_id
                     where pp.project_id = p.id and pp.status = 'aprovado' and pr.ativo and not pr.bloqueado),
    'dono', split_part(coalesce(pf.nome, 'Um entusiasta'), ' ', 1),
    'carro', case when c.id is null then null else concat_ws(' ', c.marca, c.modelo, c.versao, c.motor) end,
    'tipo', c.tipo,
    'ano', p.ficha->>'ano',
    'cv_fabrica', c.potencia_cv,
    'atualizado_em', p.atualizado_em,
    'stages', (select coalesce(jsonb_agg(jsonb_build_object(
        'nome', s.nome, 'legal', s.e_legalizacao,
        'itens', (select coalesce(jsonb_agg(jsonb_build_object('nome', coalesce(pi.nome, ti.nome), 'status', pi.status) order by ti.ordem nulls last), '[]'::jsonb)
                  from project_items pi left join template_items ti on ti.id = pi.template_item_id
                  where pi.project_id = p.id and coalesce(ti.stage_id, pi.stage_id) = s.id)
      ) order by s.ordem), '[]'::jsonb) from template_stages s where s.template_id = p.template_id),
    'pecas', (select coalesce(jsonb_agg(jsonb_build_object(
        'nome', e.descricao,
        'data', e.data,
        'valor', case when p.publico_valores then e.valor_realizado end,
        'produto', case when pl.id is null then null else jsonb_build_object('nome', pr.nome, 'imagem', pr.imagem_url, 'loja', pl.loja, 'url', pl.url_afiliado) end
      ) order by (pl.id is null), e.data desc nulls last), '[]'::jsonb)
      from project_expenses e
      left join product_links pl on pl.id = e.product_link_id
      left join products pr on pr.id = pl.product_id and pr.ativo
      where e.project_id = p.id and e.tipo = 'peca'),
    'dyno', (select coalesce(jsonb_agg(jsonb_build_object('data', d.data, 'cv', d.potencia_cv, 'kgfm', d.torque_kgfm, 'medida', d.medida) order by d.data), '[]'::jsonb)
             from project_dyno d where d.project_id = p.id),
    'investido', case when p.publico_valores then (select coalesce(sum(e.valor_realizado), 0) from project_expenses e where e.project_id = p.id) end,
    'orcamento', case when p.publico_valores then p.orcamento_total end,
    'oferta', (select jsonb_build_object('nome', pr.nome, 'imagem', pr.imagem_url, 'url', pl.url_afiliado, 'loja', pl.loja,
                 'preco', pl.preco_ref, 'item', ti.nome)
      from products pr
      join product_links pl on pl.product_id = pr.id
      left join template_items ti on ti.id = pr.template_item_id
      where pr.ativo
        and (pr.car_model_id is null or pr.car_model_id = p.car_model_id)
        and not exists (select 1 from project_expenses e where e.project_id = p.id and e.product_link_id = pl.id)
      order by (case when pr.car_model_id is not null then 2 else 0 end)
             + (case when exists (select 1 from project_items pi where pi.project_id = p.id and pi.template_item_id = pr.template_item_id and pi.status = 'lista') then 2 else 0 end)
             + (case when pr.destaque then 1 else 0 end) desc,
               random()
      limit 1)
  )
  from projects p
  left join car_models c on c.id = p.car_model_id
  left join profiles pf on pf.id = p.user_id
  where p.slug = p_slug and p.publico
$$;

create or replace function public.comunidade(p_limite int default 30, p_offset int default 0, p_objetivo text default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x.j order by x.ativo desc), '[]'::jsonb) from (
    select greatest(p.atualizado_em,
                    (select max(d.criado_em) from diary_entries d where d.project_id = p.id),
                    (select max(e.criado_em) from project_expenses e where e.project_id = p.id)) ativo,
      jsonb_build_object(
        'slug', p.slug,
        'nome', p.nome,
        'objetivo', p.objetivo,
        'marcha', p.marcha,
        'cor', p.cor,
        'capa', p.capa,
        'curtidas', (select count(*) from curtidas k where k.project_id = p.id),
        'curti', exists (select 1 from curtidas k where k.project_id = p.id and k.user_id = auth.uid()),
        'dono', split_part(coalesce(pf.nome, 'Um entusiasta'), ' ', 1),
        'uf', pf.uf,
        'preparador', (select pr.nome_oficina from projeto_preparador pp join preparadores pr on pr.user_id = pp.preparador_id
                       where pp.project_id = p.id and pp.status = 'aprovado' and pr.ativo and not pr.bloqueado order by pp.respondido_em limit 1),
        'carro', case when c.id is null then null else concat_ws(' ', c.marca, c.modelo, c.motor) end,
        'tipo', c.tipo,
        'cv_fabrica', c.potencia_cv,
        'itens', (select count(*) from project_items i where i.project_id = p.id),
        'feitos', (select count(*) from project_items i where i.project_id = p.id and i.status = 'instalado'),
        'dyno', (select jsonb_build_object('primeiro', (array_agg(d.potencia_cv order by d.data))[1], 'ultimo', (array_agg(d.potencia_cv order by d.data desc))[1], 'n', count(*))
                 from project_dyno d where d.project_id = p.id and d.potencia_cv is not null),
        'registros', (select count(*) from diary_entries d where d.project_id = p.id),
        'ativo_em', greatest(p.atualizado_em,
                    (select max(d.criado_em) from diary_entries d where d.project_id = p.id),
                    (select max(e.criado_em) from project_expenses e where e.project_id = p.id))
      ) j
    from projects p
    left join car_models c on c.id = p.car_model_id
    left join profiles pf on pf.id = p.user_id
    where p.publico and p.slug is not null
      and (p_objetivo is null or p.objetivo::text = p_objetivo)
    order by 1 desc
    limit least(greatest(coalesce(p_limite, 30), 1), 60) offset greatest(coalesce(p_offset, 0), 0)
  ) x
$$;
