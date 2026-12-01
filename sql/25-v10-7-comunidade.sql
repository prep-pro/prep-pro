-- v10.7 · Comunidade: vitrine dos projetos que os donos deixaram públicos
-- Só acrescenta (nada é removido nem renomeado): o app antigo continua funcionando durante a troca.

-- 1) Lista pública. Mesmo critério do link público: só projetos com "publico" ligado,
--    sem e-mail, celular, cidade, valores ou fornecedores. Do dono vai só o primeiro nome e a UF.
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
revoke all on function public.comunidade(int, int, text) from public;
grant execute on function public.comunidade(int, int, text) to anon, authenticated;

-- 2) Foto de capa: liberada para leitura só quando o projeto está público
create or replace function public.capa_publica(p_nome text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from projects p where p.publico and p.capa = p_nome)
$$;
revoke all on function public.capa_publica(text) from public;
grant execute on function public.capa_publica(text) to anon, authenticated;
drop policy if exists "diario: capa de projeto publico" on storage.objects;
create policy "diario: capa de projeto publico" on storage.objects for select to anon, authenticated
  using (bucket_id = 'diario' and public.capa_publica(name));

-- 3) Página pública passa a mandar a capa também (mesma assinatura, só um campo a mais)
create or replace function public.projeto_publico(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'nome', p.nome,
    'objetivo', p.objetivo,
    'marcha', p.marcha,
    'capa', p.capa,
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
    'orcamento', case when p.publico_valores then p.orcamento_total end
  )
  from projects p
  left join car_models c on c.id = p.car_model_id
  left join profiles pf on pf.id = p.user_id
  where p.slug = p_slug and p.publico
$$;

-- 4) Métrica de visitas à Comunidade
alter table public.eventos drop constraint if exists eventos_tipo_check;
alter table public.eventos add constraint eventos_tipo_check
  check (tipo in ('visita', 'publico_visita', 'oferta_clique', 'compartilhar', 'instalar', 'comunidade_visita'));
