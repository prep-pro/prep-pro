-- v11 · Preparador x projeto: vínculo confirmado pelos dois lados + vitrine pública do preparador
-- Só acrescenta tabela e funções; as funções públicas ganham campos novos sem mudar os antigos.

create table if not exists public.projeto_preparador (
  id bigint generated always as identity primary key,
  criado_em timestamptz not null default now(),
  respondido_em timestamptz,
  project_id uuid references public.projects(id) on delete cascade,
  preparador_id uuid not null references public.preparadores(user_id) on delete cascade,
  servico text check (char_length(servico) <= 120),
  carro text check (char_length(carro) <= 80),
  origem text not null check (origem in ('cliente', 'preparador')),
  status text not null default 'pendente' check (status in ('pendente', 'aprovado', 'recusado')),
  codigo text unique check (codigo is null or codigo ~ '^[a-z0-9]{8,16}$'),
  check (origem = 'preparador' or project_id is not null)
);
create unique index if not exists projeto_preparador_unico on public.projeto_preparador (project_id, preparador_id) where project_id is not null;
create index if not exists projeto_preparador_prep_idx on public.projeto_preparador (preparador_id, status);
create index if not exists projeto_preparador_proj_idx on public.projeto_preparador (project_id);
alter table public.projeto_preparador enable row level security;

-- lê: o dono do projeto, o preparador e o admin. Grava só pelas funções abaixo (que conferem tudo).
drop policy if exists "vinculo ver" on public.projeto_preparador;
create policy "vinculo ver" on public.projeto_preparador for select to authenticated
  using (preparador_id = (select auth.uid())
         or exists (select 1 from projects p where p.id = project_id and p.user_id = (select auth.uid()))
         or (select public.is_admin()));
drop policy if exists "vinculo apagar" on public.projeto_preparador;
create policy "vinculo apagar" on public.projeto_preparador for delete to authenticated
  using (preparador_id = (select auth.uid())
         or exists (select 1 from projects p where p.id = project_id and p.user_id = (select auth.uid())));
grant select, delete on public.projeto_preparador to authenticated;

-- 1) Cliente indica quem preparou o carro (fica pendente até o preparador confirmar)
create or replace function public.indicar_preparador(p_project uuid, p_preparador uuid, p_servico text)
returns text language plpgsql security definer set search_path = public as $$
declare v_dono uuid; v_st text;
begin
  select user_id into v_dono from projects where id = p_project;
  if v_dono is null or v_dono <> auth.uid() then raise exception 'Projeto não encontrado.'; end if;
  if not exists (select 1 from preparadores where user_id = p_preparador and ativo and not bloqueado) then raise exception 'Preparador não encontrado.'; end if;
  v_st := case when p_preparador = auth.uid() then 'aprovado' else 'pendente' end;
  insert into projeto_preparador (project_id, preparador_id, servico, origem, status, respondido_em)
  values (p_project, p_preparador, nullif(left(trim(p_servico), 120), ''), 'cliente', v_st, case when v_st = 'aprovado' then now() end)
  on conflict (project_id, preparador_id) where project_id is not null do update
    set servico = coalesce(excluded.servico, projeto_preparador.servico),
        status = case when projeto_preparador.status = 'aprovado' then 'aprovado' else excluded.status end,
        origem = case when projeto_preparador.status = 'aprovado' then projeto_preparador.origem else 'cliente' end,
        criado_em = case when projeto_preparador.status = 'aprovado' then projeto_preparador.criado_em else now() end;
  return v_st;
end $$;

-- 2) Preparador registra um carro que fez e recebe um código para mandar ao cliente
create or replace function public.convidar_cliente(p_carro text, p_servico text)
returns text language plpgsql security definer set search_path = public as $$
declare v_cod text;
begin
  if not exists (select 1 from preparadores where user_id = auth.uid() and ativo and not bloqueado) then raise exception 'Ative seu perfil de preparador primeiro.'; end if;
  if coalesce(trim(p_carro), '') = '' then raise exception 'Informe o carro.'; end if;
  if (select count(*) from projeto_preparador where preparador_id = auth.uid() and project_id is null and status = 'pendente') >= 50 then
    raise exception 'Você tem muitos convites em aberto. Apague alguns antes.'; end if;
  loop
    v_cod := substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
    exit when not exists (select 1 from projeto_preparador where codigo = v_cod);
  end loop;
  insert into projeto_preparador (preparador_id, carro, servico, origem, codigo)
  values (auth.uid(), left(trim(p_carro), 80), nullif(left(trim(p_servico), 120), ''), 'preparador', v_cod);
  return v_cod;
end $$;

-- 3) Ver um convite (antes de aceitar; funciona até sem login, para a pessoa ver do que se trata)
create or replace function public.ver_convite(p_codigo text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('oficina', pr.nome_oficina, 'cidade', pr.cidade, 'uf', pr.uf, 'verificado', pr.verificado,
    'preparador_id', pr.user_id, 'carro', pp.carro, 'servico', pp.servico, 'usado', pp.project_id is not null, 'status', pp.status)
  from projeto_preparador pp join preparadores pr on pr.user_id = pp.preparador_id
  where pp.codigo = p_codigo and pr.ativo and not pr.bloqueado
$$;

-- 4) Cliente aceita o convite, ligando a um projeto dele
create or replace function public.aceitar_convite(p_codigo text, p_project uuid)
returns boolean language plpgsql security definer set search_path = public as $$
declare v projeto_preparador%rowtype;
begin
  if not exists (select 1 from projects where id = p_project and user_id = auth.uid()) then raise exception 'Projeto não encontrado.'; end if;
  select * into v from projeto_preparador where codigo = p_codigo for update;
  if v.id is null or v.status <> 'pendente' or v.project_id is not null then raise exception 'Convite inválido ou já usado.'; end if;
  if exists (select 1 from projeto_preparador where project_id = p_project and preparador_id = v.preparador_id) then
    update projeto_preparador set status = 'aprovado', respondido_em = now(), servico = coalesce(servico, v.servico)
      where project_id = p_project and preparador_id = v.preparador_id;
    delete from projeto_preparador where id = v.id;
  else
    update projeto_preparador set project_id = p_project, status = 'aprovado', respondido_em = now() where id = v.id;
  end if;
  return true;
end $$;

-- 5) Preparador confirma ou recusa a indicação feita pelo cliente
create or replace function public.responder_vinculo(p_id bigint, p_aceita boolean)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  update projeto_preparador set status = case when p_aceita then 'aprovado' else 'recusado' end, respondido_em = now()
   where id = p_id and preparador_id = auth.uid() and origem = 'cliente' and status = 'pendente';
  if not found then raise exception 'Pedido não encontrado.'; end if;
  return true;
end $$;

-- 6) Painel do preparador: pedidos, convites e projetos confirmados
create or replace function public.meus_vinculos_preparador()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', pp.id, 'status', pp.status, 'origem', pp.origem, 'servico', pp.servico,
      'carro', coalesce(pp.carro, concat_ws(' ', c.marca, c.modelo, c.motor)), 'codigo', case when pp.project_id is null then pp.codigo end,
      'projeto', p.nome, 'cliente', split_part(coalesce(pf.nome, ''), ' ', 1), 'cidade', pf.cidade, 'uf', pf.uf,
      'slug', case when p.publico then p.slug end, 'criado_em', pp.criado_em) order by pp.criado_em desc), '[]'::jsonb)
  from projeto_preparador pp
  left join projects p on p.id = pp.project_id
  left join car_models c on c.id = p.car_model_id
  left join profiles pf on pf.id = p.user_id
  where pp.preparador_id = auth.uid()
$$;

-- 7) Vitrine pública do preparador (dados que ele já escolheu mostrar + projetos confirmados e públicos)
create or replace function public.preparador_publico(p_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', pr.user_id, 'nome', pr.nome_oficina, 'cidade', pr.cidade, 'uf', pr.uf, 'descricao', pr.descricao,
    'especialidades', pr.especialidades, 'verificado', pr.verificado, 'whatsapp', pr.whatsapp, 'instagram', pr.instagram,
    'projetos', (select coalesce(jsonb_agg(jsonb_build_object('slug', p.slug, 'nome', p.nome, 'capa', p.capa, 'tipo', c.tipo, 'objetivo', p.objetivo,
        'marcha', p.marcha, 'servico', pp.servico, 'dono', split_part(coalesce(pf.nome, ''), ' ', 1),
        'carro', case when c.id is null then null else concat_ws(' ', c.marca, c.modelo, c.motor) end,
        'dyno', (select jsonb_build_object('primeiro', (array_agg(d.potencia_cv order by d.data))[1], 'ultimo', (array_agg(d.potencia_cv order by d.data desc))[1], 'n', count(*))
                 from project_dyno d where d.project_id = p.id and d.potencia_cv is not null)
      ) order by pp.respondido_em desc), '[]'::jsonb)
      from projeto_preparador pp join projects p on p.id = pp.project_id
      left join car_models c on c.id = p.car_model_id left join profiles pf on pf.id = p.user_id
      where pp.preparador_id = pr.user_id and pp.status = 'aprovado' and p.publico and p.slug is not null),
    'privados', (select count(*) from projeto_preparador pp join projects p on p.id = pp.project_id
      where pp.preparador_id = pr.user_id and pp.status = 'aprovado' and not p.publico))
  from preparadores pr where pr.user_id = p_id and pr.ativo and not pr.bloqueado
$$;

-- 8) Quantos projetos confirmados cada preparador tem (para mostrar na busca)
create or replace function public.preparadores_contagem()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(preparador_id, n), '{}'::jsonb) from (
    select preparador_id, count(*) n from projeto_preparador where status = 'aprovado' and project_id is not null group by 1) x
$$;

revoke all on function public.indicar_preparador(uuid, uuid, text), public.convidar_cliente(text, text), public.aceitar_convite(text, uuid),
  public.responder_vinculo(bigint, boolean), public.meus_vinculos_preparador(), public.preparadores_contagem() from public, anon;
grant execute on function public.indicar_preparador(uuid, uuid, text), public.convidar_cliente(text, text), public.aceitar_convite(text, uuid),
  public.responder_vinculo(bigint, boolean), public.meus_vinculos_preparador(), public.preparadores_contagem() to authenticated;
revoke all on function public.ver_convite(text), public.preparador_publico(uuid) from public;
grant execute on function public.ver_convite(text), public.preparador_publico(uuid) to anon, authenticated;

-- 9) Página pública do projeto e Comunidade passam a mostrar o preparador confirmado
create or replace function public.projeto_publico(p_slug text) returns jsonb
language sql volatile security definer set search_path = public as $$
  select jsonb_build_object(
    'nome', p.nome,
    'objetivo', p.objetivo,
    'marcha', p.marcha,
    'capa', p.capa,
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

-- 10) Métrica de visitas à vitrine
alter table public.eventos drop constraint if exists eventos_tipo_check;
alter table public.eventos add constraint eventos_tipo_check
  check (tipo in ('visita', 'publico_visita', 'oferta_clique', 'compartilhar', 'instalar', 'comunidade_visita', 'vitrine_visita'));
