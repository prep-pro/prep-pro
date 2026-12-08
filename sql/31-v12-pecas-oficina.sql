-- v12 · Peças na oficina: o dono marca o que entregou ao preparador; o preparador confirma "Recebi" e "Instalei".
-- Só acrescenta colunas (nulas) e funções; nada muda para quem não usa.

alter table public.project_items add column if not exists oficina_id uuid references public.preparadores(user_id) on delete set null;
alter table public.project_items add column if not exists entregue_em timestamptz;
alter table public.project_items add column if not exists recebido_em timestamptz;
create index if not exists project_items_oficina_idx on public.project_items (oficina_id) where oficina_id is not null;

-- 1) Dono entrega (ou desfaz a entrega de) peças a um preparador ligado ao projeto
create or replace function public.entregar_pecas(p_project uuid, p_preparador uuid, p_itens uuid[])
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not exists (select 1 from projects where id = p_project and user_id = auth.uid()) then raise exception 'Projeto não encontrado.'; end if;
  if not exists (select 1 from projeto_preparador where project_id = p_project and preparador_id = p_preparador and status <> 'recusado') then
    raise exception 'Marque esse preparador no projeto primeiro.'; end if;
  update project_items set oficina_id = p_preparador, entregue_em = now(), recebido_em = null
   where project_id = p_project and id = any(p_itens) and status <> 'instalado';
  get diagnostics n = row_count; return n;
end $$;

create or replace function public.desfazer_entrega(p_item uuid)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  update project_items i set oficina_id = null, entregue_em = null, recebido_em = null
   where i.id = p_item and exists (select 1 from projects p where p.id = i.project_id and p.user_id = auth.uid());
  if not found then raise exception 'Peça não encontrada.'; end if;
  return true;
end $$;

-- 2) Preparador vê as peças dos projetos que ele confirmou (as que estão com ele e as que ainda faltam chegar)
create or replace function public.pecas_oficina()
returns jsonb language sql stable security definer set search_path = public as $$
  with proj as (
    select p.id, p.nome, split_part(coalesce(pf.nome, ''), ' ', 1) cliente, concat_ws(' ', c.marca, c.modelo, c.motor) carro
      from projeto_preparador pp join projects p on p.id = pp.project_id
      left join profiles pf on pf.id = p.user_id left join car_models c on c.id = p.car_model_id
     where pp.preparador_id = auth.uid() and pp.status = 'aprovado'),
  it as (
    select i.project_id, i.id, coalesce(i.nome, t.nome, 'Peça') nome, i.status::text status, i.oficina_id, i.entregue_em, i.recebido_em, i.instalado_em
      from project_items i left join template_items t on t.id = i.template_item_id
     where i.project_id in (select id from proj))
  select coalesce(jsonb_agg(x order by x->>'ultimo' desc nulls last), '[]'::jsonb) from (
    select jsonb_build_object('id', pr.id, 'projeto', pr.nome, 'cliente', pr.cliente, 'carro', pr.carro,
      'ultimo', (select max(entregue_em) from it where it.project_id = pr.id and it.oficina_id = auth.uid()),
      'comigo', coalesce((select jsonb_agg(jsonb_build_object('id', it.id, 'nome', it.nome, 'status', it.status, 'entregue_em', it.entregue_em,
                    'recebido_em', it.recebido_em, 'instalado_em', it.instalado_em) order by it.entregue_em desc)
                  from it where it.project_id = pr.id and it.oficina_id = auth.uid()), '[]'::jsonb),
      'faltam', coalesce((select jsonb_agg(it.nome order by it.nome) from it where it.project_id = pr.id and it.oficina_id is null and it.status = 'comprado'), '[]'::jsonb)) x
    from proj pr) q
  where jsonb_array_length(x->'comigo') > 0 or jsonb_array_length(x->'faltam') > 0
$$;

-- 3) Preparador marca "recebi" ou "instalei" (instalar atualiza o progresso do projeto do dono)
create or replace function public.peca_oficina_marcar(p_item uuid, p_acao text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if p_acao not in ('recebi', 'instalei', 'desfazer') then raise exception 'Ação inválida.'; end if;
  if not exists (select 1 from project_items i join projeto_preparador pp on pp.project_id = i.project_id and pp.preparador_id = auth.uid() and pp.status = 'aprovado'
                  where i.id = p_item and i.oficina_id = auth.uid()) then raise exception 'Peça não encontrada.'; end if;
  if p_acao = 'recebi' then
    update project_items set recebido_em = coalesce(recebido_em, now()) where id = p_item;
  elsif p_acao = 'instalei' then
    update project_items set recebido_em = coalesce(recebido_em, now()), status = 'instalado', instalado_em = now(), comprado_em = coalesce(comprado_em, now()) where id = p_item;
  else
    update project_items set status = case when status = 'instalado' then 'comprado'::status_item else status end,
      instalado_em = case when status = 'instalado' then null else instalado_em end,
      recebido_em = case when status = 'instalado' then recebido_em else null end where id = p_item;
  end if;
  return true;
end $$;

revoke all on function public.entregar_pecas(uuid, uuid, uuid[]), public.desfazer_entrega(uuid), public.pecas_oficina(), public.peca_oficina_marcar(uuid, text) from public, anon;
grant execute on function public.entregar_pecas(uuid, uuid, uuid[]), public.desfazer_entrega(uuid), public.pecas_oficina(), public.peca_oficina_marcar(uuid, text) to authenticated;
