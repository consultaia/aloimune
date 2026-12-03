-- ==========================================================================
-- PONTO — ocorrências do dia lançadas na mão no Espelho (falta, atestado,
-- folga, férias, abono, feriado). Aparecem na folha para assinatura.
-- Pode rodar de novo sem problema.
-- ==========================================================================
create or replace function public.acomp_papel() returns text
language sql stable security definer set search_path = public as $$
  select papel from public.perfis where id = auth.uid()
$$;

create table if not exists public.ponto_ocorrencias (
  colaborador_id text not null,
  dia            date not null,
  tipo           text not null check (tipo in ('falta','falta_justificada','folga','ferias','abono','feriado','outro')),
  obs            text,
  criado_por     uuid default auth.uid(),
  criado_em      timestamptz not null default now(),
  primary key (colaborador_id, dia)
);

alter table public.ponto_ocorrencias enable row level security;
drop policy if exists ponto_oco_ler    on public.ponto_ocorrencias;
drop policy if exists ponto_oco_gravar on public.ponto_ocorrencias;
create policy ponto_oco_ler on public.ponto_ocorrencias for select to authenticated
  using ( public.acomp_papel() in ('gestor','auditoria') );
create policy ponto_oco_gravar on public.ponto_ocorrencias for all to authenticated
  using ( public.acomp_papel() = 'gestor' ) with check ( public.acomp_papel() = 'gestor' );
grant select, insert, update, delete on public.ponto_ocorrencias to authenticated;
