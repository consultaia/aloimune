-- ==========================================================================
-- TRILHA DA PACIENTE — panorama visual da jornada (Pacientes › Panorama)
--  • clinica_trilha_etapas: as etapas do percurso da clínica, na ordem
--    (a gestora edita na própria tela: nome, ordem, prazo, palavras-chave)
--  • clinica_trilha: a situação de cada paciente em cada etapa, quando a
--    equipe marca à mão (feito / agendado / aguardando / não se aplica).
--    O resto a tela descobre sozinha pela Agenda, pelos procedimentos
--    registrados e pelo pós-consulta.
-- Pode rodar de novo sem problema. Usa clinica_papel_atual() e
-- clinica_tg_auditar() (pacientes.sql / auditoria-fix.sql).
-- ==========================================================================
create table if not exists public.clinica_trilha_etapas (
  id          uuid primary key default gen_random_uuid(),
  nome        text not null,
  ordem       int  not null default 0,
  prazo_dias  int,                 -- em quantos dias, depois da etapa anterior, esta deve acontecer
  sinonimos   text,                -- palavras que identificam a etapa na Agenda/registros, separadas por vírgula
  ativo       boolean not null default true,
  criado_em   timestamptz not null default now()
);

create table if not exists public.clinica_trilha (
  paciente_id    uuid not null references public.clinica_pacientes(id) on delete cascade,
  etapa_id       uuid not null references public.clinica_trilha_etapas(id) on delete cascade,
  status         text not null check (status in ('feito','agendado','pendente','nao_se_aplica')),
  data           date,
  obs            text,
  atualizado_por uuid default auth.uid(),
  atualizado_em  timestamptz not null default now(),
  primary key (paciente_id, etapa_id)
);

-- etapas iniciais (só se ainda não houver nenhuma) — dá para mudar tudo na tela
insert into public.clinica_trilha_etapas (nome, ordem, prazo_dias, sinonimos)
select v.nome, v.ordem, v.prazo, v.sin from (values
  ('Primeira consulta',        1, null, 'primeira consulta,consulta inicial,1ª consulta,consulta'),
  ('Exames pré-tratamento',    2, 15,   'exames pré,exames pre,exames_pre,coleta de exames,coleta'),
  ('Retorno com exames',       3, 30,   'retorno'),
  ('Crossmatch',               4, 15,   'crossmatch'),
  ('1ª etapa do tratamento',   5, 15,   '1ª etapa,etapa1,primeira etapa'),
  ('2ª etapa do tratamento',   6, 30,   '2ª etapa,etapa2,segunda etapa'),
  ('3ª etapa do tratamento',   7, 30,   '3ª etapa,etapa3,terceira etapa'),
  ('Reforço de Crossmatch',    8, 30,   'reforço de crossmatch,reforco_crossmatch'),
  ('Reforço de Intralipid',    9, 30,   'intralipid,reforco_intralipid'),
  ('Vacina',                  10, 30,   'vacina'),
  ('USG / gestação',          11, 30,   'usg,beta,gestação,gestacao')
) as v(nome, ordem, prazo, sin)
where not exists (select 1 from public.clinica_trilha_etapas);

alter table public.clinica_trilha_etapas enable row level security;
alter table public.clinica_trilha        enable row level security;
drop policy if exists trilha_etapas_ler    on public.clinica_trilha_etapas;
drop policy if exists trilha_etapas_gravar on public.clinica_trilha_etapas;
drop policy if exists trilha_ler           on public.clinica_trilha;
drop policy if exists trilha_gravar        on public.clinica_trilha;
create policy trilha_etapas_ler on public.clinica_trilha_etapas for select to authenticated
  using ( public.clinica_papel_atual() in ('gestor','auditoria','recepcionista','medico') );
create policy trilha_etapas_gravar on public.clinica_trilha_etapas for all to authenticated
  using ( public.clinica_papel_atual() = 'gestor' ) with check ( public.clinica_papel_atual() = 'gestor' );
create policy trilha_ler on public.clinica_trilha for select to authenticated
  using ( public.clinica_papel_atual() in ('gestor','auditoria','recepcionista','medico') );
create policy trilha_gravar on public.clinica_trilha for all to authenticated
  using ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') )
  with check ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') );
grant select, insert, update, delete on public.clinica_trilha_etapas to authenticated;
grant select, insert, update, delete on public.clinica_trilha        to authenticated;

-- quem marcou o quê e quando (mesma auditoria das outras tabelas de pacientes)
drop trigger if exists tg_aud_trilha on public.clinica_trilha;
create trigger tg_aud_trilha after insert or update or delete on public.clinica_trilha
  for each row execute function public.clinica_tg_auditar();

notify pgrst, 'reload schema';
