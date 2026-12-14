-- ==========================================================================
-- AVISOS DA JORNADA (Pacientes › Avisos) — trabalho da coordenação
--  • clinica_avisos_tratados: cada contato/decisão da coordenação sobre um
--    aviso (não atendeu, agendou, vai retornar, resolvido, não vai seguir…).
--    O aviso sai da lista e só volta na data combinada ou se a situação mudar.
--    Fica como histórico das tentativas de contato.
-- Pode rodar de novo sem problema. Usa clinica_papel_atual().
-- ==========================================================================
create table if not exists public.clinica_avisos_tratados (
  id           uuid primary key default gen_random_uuid(),
  paciente_id  uuid not null references public.clinica_pacientes(id) on delete cascade,
  chave        text not null,          -- tipo do aviso + etapa + data (gerado pela tela)
  acao         text not null,          -- agendou | nao_atendeu | retorna | resolvido | nao_segue | adiado
  ate          date,                   -- dia em que o aviso volta (vazio = só se a situação mudar)
  obs          text,
  criado_por   uuid default auth.uid(),
  criado_em    timestamptz not null default now()
);
create index if not exists clinica_avisos_tratados_pac_idx on public.clinica_avisos_tratados (paciente_id, chave);

alter table public.clinica_avisos_tratados enable row level security;
drop policy if exists avisos_ler    on public.clinica_avisos_tratados;
drop policy if exists avisos_gravar on public.clinica_avisos_tratados;
create policy avisos_ler on public.clinica_avisos_tratados for select to authenticated
  using ( public.clinica_papel_atual() in ('gestor','auditoria','recepcionista','medico') );
create policy avisos_gravar on public.clinica_avisos_tratados for all to authenticated
  using ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') )
  with check ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') );
grant select, insert, update, delete on public.clinica_avisos_tratados to authenticated;

notify pgrst, 'reload schema';
