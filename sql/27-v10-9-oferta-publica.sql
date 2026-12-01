-- v10.9 · Oferta em destaque na página pública do projeto
-- products.destaque: o admin marca as melhores ofertas. A página pública escolhe 1 oferta por visita:
-- primeiro peça do carro do projeto, depois item que o dono ainda vai comprar, depois as marcadas como destaque; empate é sorteado.
alter table public.products add column if not exists destaque boolean not null default false;

create or replace function public.projeto_publico(p_slug text) returns jsonb
language sql volatile security definer set search_path = public as $$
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
