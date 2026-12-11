-- ==========================================================================
-- PONTO — BANCO DE HORAS
-- Cada linha é um lançamento no banco de horas de um funcionário:
--   fechamento        saldo do mês gravado ao "Fechar mês" (referencia = 1º dia do mês)
--   saldo_inicial     horas de antes da plataforma (positivas ou negativas)
--   compensacao_folga folga para compensar horas (negativo; o dia vira "Folga" no ponto)
--   pagamento         horas extras pagas (negativo)
--   ajuste            correção manual (positivo ou negativo)
-- Saldo acumulado = soma das horas. Pode rodar de novo sem problema.
-- ==========================================================================
create or replace function public.acomp_papel() returns text
language sql stable security definer set search_path = public as $$
  select papel from public.perfis where id = auth.uid()
$$;

create table if not exists public.ponto_banco (
  id             uuid primary key default gen_random_uuid(),
  colaborador_id text not null,
  tipo           text not null check (tipo in ('fechamento','saldo_inicial','compensacao_folga','pagamento','ajuste')),
  referencia     date not null,
  horas          numeric not null,          -- positivo = crédito para o funcionário; negativo = débito
  detalhe        jsonb,                     -- no fechamento: horas trabalhadas, carga prevista, faltas...
  obs            text,
  criado_por     uuid default auth.uid(),
  criado_em      timestamptz not null default now()
);
create index if not exists ponto_banco_colab_idx on public.ponto_banco (colaborador_id, referencia);
-- um fechamento por funcionário por mês
create unique index if not exists ponto_banco_fechamento_uq on public.ponto_banco (colaborador_id, referencia) where tipo = 'fechamento';

alter table public.ponto_banco enable row level security;
drop policy if exists ponto_banco_ler    on public.ponto_banco;
drop policy if exists ponto_banco_gravar on public.ponto_banco;
create policy ponto_banco_ler on public.ponto_banco for select to authenticated
  using ( public.acomp_papel() in ('gestor','auditoria') );
create policy ponto_banco_gravar on public.ponto_banco for all to authenticated
  using ( public.acomp_papel() = 'gestor' ) with check ( public.acomp_papel() = 'gestor' );
grant select, insert, update, delete on public.ponto_banco to authenticated;
