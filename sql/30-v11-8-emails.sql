-- v11.8 · E-mails automáticos (boas-vindas, lembrete de 2 dias, aviso ao preparador)
-- A função de borda "emails" roda 1x por hora via pg_cron, pede a lista abaixo e registra cada envio em email_log.
alter table public.profiles add column if not exists email_off boolean not null default false;

create table if not exists public.email_log (
  id bigint generated always as identity primary key,
  enviado_em timestamptz not null default now(),
  user_id uuid not null references auth.users(id) on delete cascade,
  tipo text not null check (tipo in ('boas_vindas', 'lembrete_2d', 'preparador_pedido')),
  ref text not null default '',
  resend_id text,
  unique (user_id, tipo, ref)
);
alter table public.email_log enable row level security;
-- sem políticas: só o service role (função de borda) lê e grava

-- segredo do cron e da assinatura do link de descadastro, guardado no Vault
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'emails_cron') then
    perform vault.create_secret(encode(gen_random_bytes(24), 'hex'), 'emails_cron', 'Segredo do cron de e-mails do prep-pro');
  end if;
end $$;

create or replace function public.emails_segredo() returns text
language sql stable security definer set search_path = public, vault as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'emails_cron'
$$;
revoke all on function public.emails_segredo() from public, anon, authenticated;
grant execute on function public.emails_segredo() to service_role;

-- quem deve receber o quê agora
create or replace function public.emails_pendentes() returns jsonb
language sql stable security definer set search_path = public, auth as $$
  select coalesce(jsonb_agg(x), '[]'::jsonb) from (
    -- boas-vindas: quem se cadastrou a partir de hoje
    select 'boas_vindas' tipo, u.id user_id, u.email, split_part(coalesce(pf.nome, ''), ' ', 1) nome, '' ref, null::jsonb extra
    from auth.users u left join profiles pf on pf.id = u.id
    where u.created_at > greatest(now() - interval '3 days', timestamptz '2026-12-07 12:00-04')
      and u.email is not null and not coalesce(pf.email_off, false)
      and not exists (select 1 from email_log l where l.user_id = u.id and l.tipo = 'boas_vindas')
    union all
    -- lembrete: 2 a 7 dias de cadastro, nenhum gasto lançado e não voltou depois do 1º dia
    select 'lembrete_2d', u.id, u.email, split_part(coalesce(pf.nome, ''), ' ', 1), '',
      (select jsonb_build_object('projeto', p.nome) from projects p where p.user_id = u.id order by p.criado_em limit 1)
    from auth.users u left join profiles pf on pf.id = u.id
    where u.created_at between now() - interval '7 days' and now() - interval '2 days'
      and u.email is not null and not coalesce(pf.email_off, false) and not coalesce(pf.is_admin, false)
      and coalesce(u.last_sign_in_at, u.created_at) < u.created_at + interval '1 day'
      and not exists (select 1 from project_expenses e join projects p on p.id = e.project_id where p.user_id = u.id)
      and not exists (select 1 from email_log l where l.user_id = u.id and l.tipo = 'lembrete_2d')
    union all
    -- preparador: cliente pediu para ele confirmar o projeto
    select 'preparador_pedido', u.id, u.email, split_part(coalesce(pr.nome_oficina, pf.nome, ''), ' ', 1), v.id::text,
      jsonb_build_object('cliente', split_part(coalesce(cpf.nome, 'Um cliente'), ' ', 1), 'projeto', p.nome, 'oficina', pr.nome_oficina)
    from projeto_preparador v
    join auth.users u on u.id = v.preparador_id
    left join preparadores pr on pr.user_id = v.preparador_id
    left join profiles pf on pf.id = u.id
    left join projects p on p.id = v.project_id
    left join profiles cpf on cpf.id = p.user_id
    where v.status = 'pendente' and v.origem = 'cliente' and v.criado_em < now() - interval '10 minutes'
      and u.email is not null and not coalesce(pf.email_off, false)
      and not exists (select 1 from email_log l where l.user_id = u.id and l.tipo = 'preparador_pedido' and l.ref = v.id::text)
  ) x
$$;
revoke all on function public.emails_pendentes() from public, anon, authenticated;
grant execute on function public.emails_pendentes() to service_role;
