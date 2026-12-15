-- ==========================================================================
-- PREPARO DA PACIENTE (checklist do que falta para o próximo passo)
-- As atendentes lançam pelo Forms do pós-consulta, em perguntas novas:
--   "O que ainda falta"          (caixas de seleção)  -> itens que faltam
--   "O que já foi feito/entregue" (mesmas opções)      -> itens resolvidos
--   "Data já agendada"           (data)               -> próximo passo agendado
--   "Cidade onde mora"           (texto)              -> paciente de outra cidade
-- O script do Forms manda essas respostas nas observações ("Falta: …",
-- "Já feito: …", "Data agendada: …", "Cidade: …"); o banco lê, guarda no
-- acompanhamento e atualiza o checklist da paciente (clinica_preparo).
-- Na plataforma a equipe também marca os itens à mão.
-- Também: cidade / "de fora" e arquivamento no cadastro da paciente.
-- Pode rodar de novo sem problema. Precisa de forms-jornada.sql antes.
-- ==========================================================================
alter table public.clinica_acompanhamentos add column if not exists itens_faltando text[] not null default '{}';
alter table public.clinica_acompanhamentos add column if not exists itens_feitos   text[] not null default '{}';
alter table public.clinica_acompanhamentos add column if not exists data_agendada  date;
alter table public.clinica_acompanhamentos add column if not exists cidade         text;

alter table public.clinica_pacientes add column if not exists cidade           text;
alter table public.clinica_pacientes add column if not exists de_fora          boolean not null default false;
alter table public.clinica_pacientes add column if not exists arquivada        boolean not null default false;
alter table public.clinica_pacientes add column if not exists arquivada_em     timestamptz;
alter table public.clinica_pacientes add column if not exists arquivada_motivo text;

create table if not exists public.clinica_preparo (
  paciente_id    uuid not null references public.clinica_pacientes(id) on delete cascade,
  chave          text not null,           -- item normalizado (sem acento, minúsculo)
  item           text not null,           -- como aparece na tela
  status         text not null check (status in ('falta','ok','nao_se_aplica')),
  origem         text,                    -- "Forms 12/12 · Joana" ou "Plataforma"
  atualizado_por uuid default auth.uid(),
  atualizado_em  timestamptz not null default now(),
  primary key (paciente_id, chave)
);

alter table public.clinica_preparo enable row level security;
drop policy if exists preparo_ler    on public.clinica_preparo;
drop policy if exists preparo_gravar on public.clinica_preparo;
create policy preparo_ler on public.clinica_preparo for select to authenticated
  using ( public.clinica_papel_atual() in ('gestor','auditoria','recepcionista','medico') );
create policy preparo_gravar on public.clinica_preparo for all to authenticated
  using ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') )
  with check ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') );
grant select, insert, update, delete on public.clinica_preparo to authenticated;

-- "Termo assinado, Sorologia do parceiro; Pagamento" -> {Termo assinado, Sorologia do parceiro, Pagamento}
create or replace function public.acomp_lista(t text) returns text[]
language sql immutable as $$
  select coalesce(array_agg(x), '{}') from (
    select trim(s) as x from regexp_split_to_table(coalesce(t,''), '\s*[,;\n]\s*') s
     where trim(s) <> '' and public.acomp_norm(s) not in ('nada','nenhum','nenhuma','-','nao','tudo ok','ok')
  ) q
$$;
-- "2026-12-18" ou "18/12/2026"
create or replace function public.acomp_data(t text) returns date
language plpgsql immutable as $$
declare m text[];
begin
  m := regexp_match(coalesce(t,''), '(\d{4})-(\d{2})-(\d{2})');
  if m is not null then return make_date(m[1]::int, m[2]::int, m[3]::int); end if;
  m := regexp_match(coalesce(t,''), '(\d{1,2})/(\d{1,2})/(\d{2,4})');
  if m is not null then return make_date(case when length(m[3])=2 then 2000+m[3]::int else m[3]::int end, m[2]::int, m[1]::int); end if;
  return null;
exception when others then return null;
end $$;

-- antes de gravar: lê as linhas "Título: resposta" das observações
create or replace function public.acomp_tg_preparo_ler() returns trigger
language plpgsql security definer set search_path = public as $$
declare l text; tit text; val text;
begin
  for l in select regexp_split_to_table(coalesce(new.observacoes,''), '\n') loop
    if position(':' in l) = 0 then continue; end if;
    tit := public.acomp_norm(split_part(l, ':', 1));
    val := trim(substr(l, position(':' in l) + 1));
    if val = '' then continue; end if;
    if tit ~ 'falta' then
      if cardinality(new.itens_faltando) = 0 then new.itens_faltando := public.acomp_lista(val); end if;
    elsif tit ~ '(ja feito|ja foi feito|entregue|resolvid|ja tem)' then
      if cardinality(new.itens_feitos) = 0 then new.itens_feitos := public.acomp_lista(val); end if;
    elsif tit ~ '(agendad|data marcada)' then
      if new.data_agendada is null then new.data_agendada := public.acomp_data(val); end if;
    elsif tit ~ '(cidade|mora|de fora)' then
      if new.cidade is null then new.cidade := val; end if;
    end if;
  end loop;
  return new;
end $$;
drop trigger if exists acomp_preparo_ler on public.clinica_acompanhamentos;
create trigger acomp_preparo_ler before insert or update of observacoes on public.clinica_acompanhamentos
  for each row execute function public.acomp_tg_preparo_ler();

-- depois de gravar: atualiza o checklist e a cidade da paciente (a informação mais nova vence)
create or replace function public.acomp_tg_preparo_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare it text; quando timestamptz := coalesce(new.criado_em, now());
        orig text := 'Forms ' || to_char(coalesce(new.criado_em, now()), 'DD/MM') || coalesce(' · ' || nullif(new.responsavel,''), '');
begin
  if new.paciente_id is null or not coalesce(new.ativo, true) then return new; end if;
  foreach it in array new.itens_faltando loop
    insert into clinica_preparo (paciente_id, chave, item, status, origem, atualizado_por, atualizado_em)
    values (new.paciente_id, acomp_norm(it), it, 'falta', orig, null, quando)
    on conflict (paciente_id, chave) do update set status = 'falta', item = excluded.item, origem = excluded.origem, atualizado_em = excluded.atualizado_em
      where clinica_preparo.atualizado_em <= excluded.atualizado_em;
  end loop;
  foreach it in array new.itens_feitos loop
    insert into clinica_preparo (paciente_id, chave, item, status, origem, atualizado_por, atualizado_em)
    values (new.paciente_id, acomp_norm(it), it, 'ok', orig, null, quando)
    on conflict (paciente_id, chave) do update set status = 'ok', origem = excluded.origem, atualizado_em = excluded.atualizado_em
      where clinica_preparo.atualizado_em <= excluded.atualizado_em;
  end loop;
  -- cidade: "não"/"Salvador" = mora aqui; qualquer outra = paciente de outra cidade
  if nullif(trim(new.cidade), '') is not null then
    update clinica_pacientes set
      cidade  = case when acomp_norm(new.cidade) in ('nao','n','sim','salvador') then cidade else new.cidade end,
      de_fora = acomp_norm(new.cidade) not in ('nao','n','salvador')
    where id = new.paciente_id;
  end if;
  return new;
end $$;
drop trigger if exists acomp_preparo_sync on public.clinica_acompanhamentos;
create trigger acomp_preparo_sync after insert or update of itens_faltando, itens_feitos, cidade, paciente_id on public.clinica_acompanhamentos
  for each row execute function public.acomp_tg_preparo_sync();

-- quem marcou o quê no checklist (mesma auditoria das outras tabelas de pacientes)
drop trigger if exists tg_aud_preparo on public.clinica_preparo;
create trigger tg_aud_preparo after insert or update or delete on public.clinica_preparo
  for each row execute function public.clinica_tg_auditar();

notify pgrst, 'reload schema';
