-- ==========================================================================
-- INSTALAR ATUALIZAÇÕES — tudo o que a plataforma passou a usar nas últimas
-- versões, num arquivo só. Pode rodar quantas vezes quiser: o que já existe
-- não é apagado nem duplicado. Depois rode verificar-banco.sql para conferir.
-- Inclui: acompanhamento-schema.sql, datas-schema.sql, carga-mensal.sql,
--         auditoria-fix.sql, realizados-schema.sql, ponto-tratados.sql,
--         forms-jornada.sql, estoque-valor.sql, ponto-ocorrencias.sql,
--         ponto-banco.sql, trilha-schema.sql, recepcao-pacientes.sql,
--         avisos-schema.sql, preparo-schema.sql, lancar-equipe.sql,
--         juntar-cadastros.sql
-- ==========================================================================

-- ######## acompanhamento-schema.sql ########
-- ============================================================================
-- ACOMPANHAMENTO PÓS-CONSULTA (substitui o Google Forms "ALOIMUNE |
-- ACOMPANHAMENTO PÓS-CONSULTA").
-- Rode no Supabase (SQL Editor), no mesmo projeto dos outros módulos.
-- Pode rodar de novo sem problema (idempotente).
--
-- Quem faz o quê (garantido pelo banco, RLS):
--   • gestor ................ vê, cria, edita e arquiva todos
--   • auditoria ............. vê todos (só leitura)
--   • recepcionista / medico  vê, cria e edita todos
--   • funcionario ........... cria e vê/edita só os que ele mesmo registrou
--   • toda alteração fica em clinica_acompanhamentos_historico (quem, quando, o quê)
--   • a lista de nomes da caixa "Responsável pelo contato" fica em
--     clinica_acompanhamento_responsaveis (a equipe coloca e tira nomes)
--
-- Atualização (out/2026): "próximo passo" passou a aceitar vários. Quem já tinha
-- rodado a versão anterior só precisa rodar este arquivo de novo — os dados de
-- proximo_passo são copiados para proximos_passos automaticamente.
--
-- Integração com o Google Forms: veja o fim deste arquivo e
-- google-forms-acompanhamento.gs (script para colar no formulário).
-- ============================================================================

create table if not exists public.clinica_acompanhamentos (
  id                   uuid primary key default gen_random_uuid(),
  criado_em            timestamptz not null default now(),
  criado_por           uuid default auth.uid(),
  criado_por_nome      text,
  atualizado_em        timestamptz not null default now(),
  atualizado_por       uuid,
  paciente_id          uuid,                 -- liga a clinica_pacientes quando a paciente já está cadastrada
  paciente             text not null,
  telefone             text,
  data_consulta        date,
  proximos_passos      text[] not null default '{}',   -- vários: {etapa1, usg, ...}
  proximo_passo_outro  text,
  prazo                date,                 -- prazo para acompanhamento
  responsavel          text,                 -- responsável pelo contato
  situacao             text not null default 'pendente'
                       check (situacao in ('pendente','em_andamento','concluido')),
  concluido_em         timestamptz,
  observacoes          text,
  ativo                boolean not null default true
);

-- migração da versão com um único próximo passo
alter table public.clinica_acompanhamentos add column if not exists proximos_passos text[] not null default '{}';
do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'clinica_acompanhamentos' and column_name = 'proximo_passo') then
    drop trigger if exists acomp_carimbo on public.clinica_acompanhamentos;   -- recriado abaixo; evita poluir o histórico
    update public.clinica_acompanhamentos
       set proximos_passos = array[proximo_passo]
     where proximo_passo is not null and cardinality(proximos_passos) = 0;
    alter table public.clinica_acompanhamentos drop column proximo_passo;
  end if;
end $$;

alter table public.clinica_acompanhamentos drop constraint if exists clinica_acomp_passos_check;
alter table public.clinica_acompanhamentos add constraint clinica_acomp_passos_check
  check (proximos_passos <@ array['etapa1','etapa2','etapa3','consulta','retorno','usg',
                                  'reforco_crossmatch','reforco_intralipid','vacina','exames_pre','outro']::text[]);

create index if not exists clinica_acomp_situacao_idx on public.clinica_acompanhamentos (situacao, prazo) where ativo;
create index if not exists clinica_acomp_paciente_idx on public.clinica_acompanhamentos (paciente_id);
create index if not exists clinica_acomp_criado_idx   on public.clinica_acompanhamentos (criado_por);

create table if not exists public.clinica_acompanhamentos_historico (
  id               bigserial primary key,
  acompanhamento_id uuid not null references public.clinica_acompanhamentos(id) on delete cascade,
  quando           timestamptz not null default now(),
  quem             uuid default auth.uid(),
  quem_nome        text,
  acao             text not null,     -- 'criou' | 'editou'
  campos           jsonb              -- { "situacao": ["pendente","concluido"], ... }  (antes, depois)
);
create index if not exists clinica_acomp_hist_idx on public.clinica_acompanhamentos_historico (acompanhamento_id, quando desc);

-- nomes que aparecem na caixa "Responsável pelo contato"
create table if not exists public.clinica_acompanhamento_responsaveis (
  nome      text primary key,
  criado_em timestamptz not null default now()
);
insert into public.clinica_acompanhamento_responsaveis (nome)
  select distinct trim(responsavel) from public.clinica_acompanhamentos
  where coalesce(trim(responsavel), '') <> ''
on conflict do nothing;

-- papel e nome de quem está logado (lidos de perfis sem esbarrar no RLS de perfis)
create or replace function public.acomp_papel() returns text
language sql stable security definer set search_path = public as $$
  select papel from public.perfis where id = auth.uid()
$$;

create or replace function public.acomp_nome() returns text
language sql stable security definer set search_path = public as $$
  select coalesce(nullif(p.nome,''), u.email)
  from auth.users u left join public.perfis p on p.id = u.id
  where u.id = auth.uid()
$$;

-- carimbos de autoria, data de conclusão e histórico
create or replace function public.acomp_carimbo() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  dif jsonb := '{}';
  k text;
begin
  if tg_op = 'INSERT' then
    new.criado_por      := coalesce(auth.uid(), new.criado_por);
    new.criado_por_nome := coalesce(public.acomp_nome(), new.criado_por_nome);
    new.atualizado_em   := now();
    new.atualizado_por  := auth.uid();
    new.concluido_em    := case when new.situacao = 'concluido' then now() end;
    return new;
  end if;
  -- UPDATE: autoria original não pode ser trocada
  new.criado_por      := old.criado_por;
  new.criado_por_nome := old.criado_por_nome;
  new.criado_em       := old.criado_em;
  new.atualizado_em   := now();
  new.atualizado_por  := auth.uid();
  if new.situacao = 'concluido' and old.situacao <> 'concluido' then new.concluido_em := now();
  elsif new.situacao <> 'concluido' then new.concluido_em := null;
  else new.concluido_em := old.concluido_em; end if;
  for k in select jsonb_object_keys(to_jsonb(new)) loop
    if k not in ('atualizado_em','atualizado_por','concluido_em')
       and (to_jsonb(new) -> k) is distinct from (to_jsonb(old) -> k) then
      dif := dif || jsonb_build_object(k, jsonb_build_array(to_jsonb(old) -> k, to_jsonb(new) -> k));
    end if;
  end loop;
  if dif <> '{}' then
    insert into public.clinica_acompanhamentos_historico (acompanhamento_id, quem, quem_nome, acao, campos)
    values (new.id, auth.uid(), public.acomp_nome(), 'editou', dif);
  end if;
  return new;
end $$;

create or replace function public.acomp_criado() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.clinica_acompanhamentos_historico (acompanhamento_id, quem, quem_nome, acao)
  values (new.id, coalesce(auth.uid(), new.criado_por), coalesce(public.acomp_nome(), new.criado_por_nome), 'criou');
  return new;
end $$;

drop trigger if exists acomp_carimbo on public.clinica_acompanhamentos;
create trigger acomp_carimbo before insert or update on public.clinica_acompanhamentos
  for each row execute function public.acomp_carimbo();

drop trigger if exists acomp_criado on public.clinica_acompanhamentos;
create trigger acomp_criado after insert on public.clinica_acompanhamentos
  for each row execute function public.acomp_criado();

-- ---------------------------------------------------------------- RLS
alter table public.clinica_acompanhamentos           enable row level security;
alter table public.clinica_acompanhamentos_historico enable row level security;
alter table public.clinica_acompanhamento_responsaveis enable row level security;

drop policy if exists acomp_ler      on public.clinica_acompanhamentos;
drop policy if exists acomp_criar    on public.clinica_acompanhamentos;
drop policy if exists acomp_editar   on public.clinica_acompanhamentos;
drop policy if exists acomp_apagar   on public.clinica_acompanhamentos;
drop policy if exists acomp_hist_ler on public.clinica_acompanhamentos_historico;
drop policy if exists acomp_resp_ler    on public.clinica_acompanhamento_responsaveis;
drop policy if exists acomp_resp_criar  on public.clinica_acompanhamento_responsaveis;
drop policy if exists acomp_resp_apagar on public.clinica_acompanhamento_responsaveis;

create policy acomp_ler on public.clinica_acompanhamentos for select to authenticated
  using ( public.acomp_papel() in ('gestor','auditoria','recepcionista','medico')
          or (public.acomp_papel() = 'funcionario' and criado_por = auth.uid()) );

create policy acomp_criar on public.clinica_acompanhamentos for insert to authenticated
  with check ( public.acomp_papel() in ('gestor','recepcionista','medico','funcionario') );

create policy acomp_editar on public.clinica_acompanhamentos for update to authenticated
  using ( public.acomp_papel() in ('gestor','recepcionista','medico')
          or (public.acomp_papel() = 'funcionario' and criado_por = auth.uid()) )
  with check ( public.acomp_papel() in ('gestor','recepcionista','medico')
          or (public.acomp_papel() = 'funcionario' and criado_por = auth.uid()) );

create policy acomp_apagar on public.clinica_acompanhamentos for delete to authenticated
  using ( public.acomp_papel() = 'gestor' );

create policy acomp_hist_ler on public.clinica_acompanhamentos_historico for select to authenticated
  using ( exists (select 1 from public.clinica_acompanhamentos a
                  where a.id = clinica_acompanhamentos_historico.acompanhamento_id) );  -- herda o RLS do acompanhamento

create policy acomp_resp_ler on public.clinica_acompanhamento_responsaveis for select to authenticated
  using ( public.acomp_papel() in ('gestor','auditoria','recepcionista','medico','funcionario') );
create policy acomp_resp_criar on public.clinica_acompanhamento_responsaveis for insert to authenticated
  with check ( public.acomp_papel() in ('gestor','recepcionista','medico','funcionario') );
create policy acomp_resp_apagar on public.clinica_acompanhamento_responsaveis for delete to authenticated
  using ( public.acomp_papel() in ('gestor','recepcionista','medico','funcionario') );

grant select, insert, update, delete on public.clinica_acompanhamentos to authenticated;
grant select, insert, delete on public.clinica_acompanhamento_responsaveis to authenticated;
grant select on public.clinica_acompanhamentos_historico to authenticated;

-- ============================================================================
-- INTEGRAÇÃO COM O GOOGLE FORMS
-- Cada resposta enviada no Forms vira um acompanhamento aqui (situação vinda do
-- formulário, ou "Pendente"). O script do Forms chama acomp_receber_forms() com
-- uma senha secreta; sem a senha certa nada é gravado.
-- Para ver a senha (cole no script do Forms):
--   select valor from public.clinica_integracoes where chave = 'acomp_forms_segredo';
-- Para trocar a senha:
--   update public.clinica_integracoes set valor = replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
--   where chave = 'acomp_forms_segredo';
-- ============================================================================

alter table public.clinica_acompanhamentos add column if not exists forms_resposta_id text;  -- evita duplicar a mesma resposta
create unique index if not exists clinica_acomp_forms_idx on public.clinica_acompanhamentos (forms_resposta_id);

-- guarda segredos de integração; RLS ligado e sem nenhuma policy = ninguém lê pela API
create table if not exists public.clinica_integracoes (
  chave     text primary key,
  valor     text not null,
  criado_em timestamptz not null default now()
);
alter table public.clinica_integracoes enable row level security;
revoke all on public.clinica_integracoes from anon, authenticated;
insert into public.clinica_integracoes (chave, valor)
  values ('acomp_forms_segredo', replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
on conflict (chave) do nothing;

create or replace function public.acomp_receber_forms(segredo text, dados jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id     uuid;
  v_pid    uuid;
  v_uid    uuid;
  v_nome   text;
  v_email  text := lower(nullif(trim(dados->>'email'), ''));
  v_pac    text := nullif(trim(regexp_replace(coalesce(dados->>'paciente', ''), '\s+', ' ', 'g')), '');
  v_resp   text := nullif(trim(regexp_replace(coalesce(dados->>'responsavel', ''), '\s+', ' ', 'g')), '');
  v_sit    text := coalesce(nullif(dados->>'situacao', ''), 'pendente');
  v_passos text[];
  v_rid    text := nullif(dados->>'resposta_id', '');
begin
  if segredo is null or not exists (select 1 from public.clinica_integracoes
                                    where chave = 'acomp_forms_segredo' and valor = segredo) then
    raise exception 'senha da integração inválida' using errcode = '28000';
  end if;
  if v_pac is null then raise exception 'resposta sem o nome da paciente'; end if;

  -- a mesma resposta reenviada não duplica
  if v_rid is not null then
    select id into v_id from public.clinica_acompanhamentos where forms_resposta_id = v_rid;
    if v_id is not null then return jsonb_build_object('ok', true, 'id', v_id, 'repetida', true); end if;
  end if;

  select coalesce(array_agg(distinct p), '{}') into v_passos
    from jsonb_array_elements_text(case when jsonb_typeof(dados->'passos') = 'array' then dados->'passos' else '[]'::jsonb end) p
   where p = any (array['etapa1','etapa2','etapa3','consulta','retorno','usg',
                        'reforco_crossmatch','reforco_intralipid','vacina','exames_pre','outro']);
  if v_sit not in ('pendente','em_andamento','concluido') then v_sit := 'pendente'; end if;

  -- quem respondeu (se o Forms coleta e-mail e a pessoa tem login na plataforma)
  if v_email is not null then
    select u.id, coalesce(nullif(pf.nome, ''), u.email) into v_uid, v_nome
      from auth.users u left join public.perfis pf on pf.id = u.id
     where lower(u.email) = v_email limit 1;
  end if;
  -- liga ao cadastro de pacientes pelo nome, se o módulo Pacientes existir
  if to_regclass('public.clinica_pacientes') is not null then
    execute 'select id from public.clinica_pacientes where lower(trim(nome)) = lower($1) limit 1' into v_pid using v_pac;
  end if;

  insert into public.clinica_acompanhamentos
    (paciente, paciente_id, telefone, data_consulta, proximos_passos, proximo_passo_outro, prazo, responsavel,
     situacao, observacoes, criado_por, criado_por_nome, criado_em, forms_resposta_id)
  values
    (v_pac, v_pid, nullif(trim(dados->>'telefone'), ''),
     case when dados->>'data_consulta' ~ '^\d{4}-\d{2}-\d{2}$' then (dados->>'data_consulta')::date end,
     v_passos,
     case when 'outro' = any (v_passos) then nullif(trim(dados->>'outro'), '') end,
     case when dados->>'prazo' ~ '^\d{4}-\d{2}-\d{2}$' then (dados->>'prazo')::date end,
     v_resp, v_sit, nullif(trim(dados->>'observacoes'), ''),
     v_uid, coalesce(v_nome, v_email, 'Equipe') || ' · via Forms',
     coalesce(case when dados->>'enviado_em' ~ '^\d{4}-\d{2}-\d{2}T' then (dados->>'enviado_em')::timestamptz end, now()),
     v_rid)
  returning id into v_id;

  if v_resp is not null then
    insert into public.clinica_acompanhamento_responsaveis (nome) values (v_resp) on conflict do nothing;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

revoke all on function public.acomp_receber_forms(text, jsonb) from public;
grant execute on function public.acomp_receber_forms(text, jsonb) to anon, authenticated;

-- ######## datas-schema.sql ########
-- ==========================================================================
-- DATAS E EVENTOS — calendário de datas importantes da clínica (datas.html)
-- As datas padrão (Dia do Médico, perda gestacional, campanhas...) ficam no
-- arquivo datas-comemorativas.js; aqui ficam só:
--   • clinica_datas          datas/eventos cadastrados pela clínica
--   • clinica_datas_ajustes  data padrão ocultada ou com outro aviso
--   • clinica_datas_plano    plano de cada data em cada ano (situação + ideias)
-- Pode rodar de novo sem problema. Usa acomp_papel() (acompanhamento-schema.sql).
-- ==========================================================================

create or replace function public.acomp_papel() returns text
language sql stable security definer set search_path = public as $$
  select papel from public.perfis where id = auth.uid()
$$;

create table if not exists public.clinica_datas (
  id           uuid primary key default gen_random_uuid(),
  titulo       text not null,
  data         date not null,
  anual        boolean not null default true,     -- repete todo ano no mesmo dia
  categoria    text not null default 'clinica',
  antecedencia int,                               -- avisar quantos dias antes (vazio = padrão da categoria)
  descricao    text,
  criado_por   uuid default auth.uid(),
  criado_em    timestamptz not null default now()
);

create table if not exists public.clinica_datas_ajustes (
  chave        text primary key,                  -- 'p:medico'
  oculta       boolean not null default false,
  antecedencia int,
  atualizado_em timestamptz not null default now()
);

create table if not exists public.clinica_datas_plano (
  chave        text not null,                     -- 'p:medico' ou 'c:<id da clinica_datas>'
  ano          int  not null,
  status       text not null default 'planejar' check (status in ('planejar','producao','pronto','publicado','nao_vamos')),
  notas        text,
  atualizado_em timestamptz not null default now(),
  atualizado_por uuid default auth.uid(),
  primary key (chave, ano)
);

alter table public.clinica_datas         enable row level security;
alter table public.clinica_datas_ajustes enable row level security;
alter table public.clinica_datas_plano   enable row level security;

do $$
declare t text;
begin
  foreach t in array array['clinica_datas','clinica_datas_ajustes','clinica_datas_plano'] loop
    execute format('drop policy if exists datas_ler on public.%I', t);
    execute format('drop policy if exists datas_gravar on public.%I', t);
    -- toda a equipe logada vê; quem não é quiosque pode cadastrar e planejar
    execute format($p$create policy datas_ler on public.%I for select to authenticated
      using ( public.acomp_papel() in ('gestor','auditoria','recepcionista','medico','funcionario') )$p$, t);
    execute format($p$create policy datas_gravar on public.%I for all to authenticated
      using ( public.acomp_papel() in ('gestor','recepcionista','medico','funcionario') )
      with check ( public.acomp_papel() in ('gestor','recepcionista','medico','funcionario') )$p$, t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

-- ######## carga-mensal.sql ########
-- Carga horária mensal no cadastro do RH (colaboradores.carga_mensal).
-- Vazio = a pessoa usa a carga semanal (carga_horaria). Pode rodar de novo sem problema.
alter table public.colaboradores add column if not exists carga_mensal numeric;

-- traz o que já tinha sido marcado como h/mês na Escala (escala_estado.dados.cargaMensal)
update public.colaboradores c
   set carga_mensal = (e.dados->'cargaMensal'->>c.id::text)::numeric
  from public.escala_estado e
 where e.id = 1
   and c.carga_mensal is null
   and e.dados->'cargaMensal' ? c.id::text;

-- ######## auditoria-fix.sql ########
-- Auditoria de pacientes: a mesma função serve pacientes, evoluções e procedimentos realizados.
-- Lê o registro como JSON para não quebrar em tabelas sem a coluna paciente_id
-- (antes dava "record old has no field paciente_id" ao salvar paciente).
create or replace function public.clinica_tg_auditar()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  reg jsonb;
  rid text;
begin
  reg := case when TG_OP = 'DELETE' then to_jsonb(OLD) else to_jsonb(NEW) end;
  rid := coalesce(reg->>'id', '');
  insert into public.clinica_auditoria (usuario_id, papel, acao, tabela, registro_id, detalhe)
  values (auth.uid(), public.clinica_papel_atual(), lower(TG_OP), TG_TABLE_NAME, rid,
          case when TG_TABLE_NAME = 'clinica_evolucoes'
               then 'paciente=' || coalesce(reg->>'paciente_id', '') end);
  if TG_OP = 'DELETE' then return OLD; end if;
  return NEW;
end $function$;

-- ######## realizados-schema.sql ########
-- ==========================================================================
-- O QUE A PACIENTE REALIZOU — registros manuais do Histórico da paciente
-- (procedimentos, exames, etapas do tratamento). Fica separado de
-- "atendimentos" para não gerar valor a faturar no Financeiro.
-- Pode rodar de novo sem problema.
-- ==========================================================================
create table if not exists public.clinica_realizados (
  id           uuid primary key default gen_random_uuid(),
  paciente_id  uuid not null references public.clinica_pacientes(id) on delete cascade,
  data         date not null default current_date,
  procedimento text not null,            -- ex.: "USG", "Reforço de Intralipid", "1ª etapa do tratamento"
  profissional text,
  obs          text,                     -- observação administrativa (nada clínico)
  criado_por   uuid default auth.uid(),
  criado_em    timestamptz not null default now()
);
create index if not exists clinica_realizados_pac_idx on public.clinica_realizados (paciente_id, data);

alter table public.clinica_realizados enable row level security;
drop policy if exists realizados_ler    on public.clinica_realizados;
drop policy if exists realizados_gravar on public.clinica_realizados;
create policy realizados_ler on public.clinica_realizados for select to authenticated
  using ( public.clinica_papel_atual() in ('gestor','auditoria','recepcionista','medico') );
create policy realizados_gravar on public.clinica_realizados for all to authenticated
  using ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') )
  with check ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') );
grant select, insert, update, delete on public.clinica_realizados to authenticated;

-- mesma auditoria das outras tabelas de pacientes (quem incluiu/apagou e quando)
drop trigger if exists tg_aud_realizados on public.clinica_realizados;
create trigger tg_aud_realizados after insert or update or delete on public.clinica_realizados
  for each row execute function public.clinica_tg_auditar();

-- ######## ponto-tratados.sql ########
-- ==========================================================================
-- PONTO — dias já tratados (conferidos) no Espelho.
-- Um dia de um funcionário marcado como tratado sai de "A tratar" e vai para
-- "Tratados". Pode rodar de novo sem problema.
-- ==========================================================================
create or replace function public.acomp_papel() returns text
language sql stable security definer set search_path = public as $$
  select papel from public.perfis where id = auth.uid()
$$;

create table if not exists public.ponto_tratados (
  colaborador_id text not null,
  dia            date not null,
  tratado_por    uuid default auth.uid(),
  tratado_em     timestamptz not null default now(),
  primary key (colaborador_id, dia)
);

alter table public.ponto_tratados enable row level security;
drop policy if exists ponto_tratados_ler    on public.ponto_tratados;
drop policy if exists ponto_tratados_gravar on public.ponto_tratados;
create policy ponto_tratados_ler on public.ponto_tratados for select to authenticated
  using ( public.acomp_papel() in ('gestor','auditoria') );
create policy ponto_tratados_gravar on public.ponto_tratados for all to authenticated
  using ( public.acomp_papel() = 'gestor' ) with check ( public.acomp_papel() = 'gestor' );
grant select, insert, delete on public.ponto_tratados to authenticated;

-- ######## forms-jornada.sql ########
-- ==========================================================================
-- FORMS → JORNADA DA PACIENTE
-- Cada acompanhamento pós-consulta (do Google Forms ou digitado na plataforma):
--   1. é ligado à paciente certa: primeiro pelo telefone, depois pelo nome sem
--      acento/maiúsculas/espaços; se não achar e houver telefone ou nome
--      completo, cria o cadastro da paciente ("veio do Forms");
--   2. cada próximo passo vira uma pendência da paciente, com o prazo do Forms;
--      concluir o acompanhamento conclui as pendências, e concluir todas as
--      pendências conclui o acompanhamento.
-- Também liga e gera as pendências dos acompanhamentos que já existem.
-- Pode rodar de novo sem problema. Precisa de acompanhamento-schema.sql antes.
-- ==========================================================================

alter table public.clinica_pendencias add column if not exists acompanhamento_id uuid;
create index if not exists clinica_pend_acomp_idx on public.clinica_pendencias (acompanhamento_id);

-- nome sem acento, minúsculo, espaços simples
create or replace function public.acomp_norm(t text) returns text
language sql immutable as $$
  select trim(regexp_replace(translate(lower(coalesce(t,'')),
    'áàâãäéèêëíìîïóòôõöúùûüçñ', 'aaaaaeeeeiiiiooooouuuucn'), '\s+', ' ', 'g'))
$$;
-- últimos 8 dígitos do telefone (ignora 55, DDD, 9 extra e pontuação)
create or replace function public.acomp_tel(t text) returns text
language sql immutable as $$
  select nullif(right(regexp_replace(coalesce(t,''), '\D', '', 'g'), 8), '')
$$;

-- etapa da jornada que o próximo passo sugere
create or replace function public.acomp_etapa_sugerida(passos text[]) returns text
language sql immutable as $$
  select case
    when passos && array['etapa1','etapa2','etapa3','reforco_crossmatch','reforco_intralipid','vacina'] then 'tratamento'
    when passos && array['exames_pre','usg'] then 'aguardando_resultados'
    when passos && array['retorno'] then 'retorno'
    when passos && array['consulta'] then 'investigacao'
    else null end
$$;

-- acha (ou cria) a paciente do acompanhamento
create or replace function public.acomp_vincular_paciente(p_nome text, p_tel text, p_passos text[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid; v_n int; v_tel text := public.acomp_tel(p_tel); v_nome text := public.acomp_norm(p_nome);
begin
  if v_nome = '' and v_tel is null then return null; end if;
  -- 1) telefone (se mais de uma paciente no mesmo telefone, desempata pelo nome)
  if v_tel is not null and length(v_tel) = 8 then
    select count(*) into v_n from clinica_pacientes where coalesce(ativo,true) and public.acomp_tel(telefone) = v_tel;
    if v_n = 1 then
      select id into v_id from clinica_pacientes where coalesce(ativo,true) and public.acomp_tel(telefone) = v_tel;
      return v_id;
    elsif v_n > 1 then
      select id into v_id from clinica_pacientes
       where coalesce(ativo,true) and public.acomp_tel(telefone) = v_tel
         and (public.acomp_norm(nome) = v_nome or split_part(public.acomp_norm(nome),' ',1) = split_part(v_nome,' ',1))
       order by (public.acomp_norm(nome) = v_nome) desc limit 1;
      if v_id is not null then return v_id; end if;
    end if;
  end if;
  -- 2) nome igual (sem acento/maiúsculas/espaços), se for único
  if v_nome <> '' then
    select count(*) into v_n from clinica_pacientes where coalesce(ativo,true) and public.acomp_norm(nome) = v_nome;
    if v_n = 1 then
      select id into v_id from clinica_pacientes where coalesce(ativo,true) and public.acomp_norm(nome) = v_nome;
      return v_id;
    elsif v_n > 1 then
      return null;   -- duas pacientes com o mesmo nome: a equipe vincula na mão
    end if;
  end if;
  -- 3) não achou: cria o cadastro, se houver telefone ou nome completo (evita duplicar por "Ana")
  if v_tel is null and position(' ' in v_nome) = 0 then return null; end if;
  insert into clinica_pacientes (nome, telefone, etapa, obs_adm)
  values (trim(regexp_replace(p_nome, '\s+', ' ', 'g')), nullif(trim(p_tel), ''),
          coalesce(public.acomp_etapa_sugerida(p_passos), 'investigacao'),
          'Cadastro criado automaticamente pelo acompanhamento pós-consulta (Forms). Confira os dados.')
  returning id into v_id;
  return v_id;
end $$;

-- antes de gravar: liga à paciente
create or replace function public.acomp_tg_vincular() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.paciente_id is null and coalesce(new.ativo, true) then
    new.paciente_id := public.acomp_vincular_paciente(new.paciente, new.telefone, new.proximos_passos);
  end if;
  return new;
end $$;
drop trigger if exists acomp_vincular on public.clinica_acompanhamentos;
create trigger acomp_vincular before insert or update of paciente, telefone, paciente_id on public.clinica_acompanhamentos
  for each row execute function public.acomp_tg_vincular();

-- depois de gravar: próximos passos ↔ pendências da paciente
create or replace function public.acomp_sync_pendencias(a public.clinica_acompanhamentos) returns void
language plpgsql security definer set search_path = public as $$
declare
  p text;
  nomes jsonb := '{"etapa1":"1ª etapa do tratamento","etapa2":"2ª etapa do tratamento","etapa3":"3ª etapa do tratamento",
    "consulta":"Consulta","retorno":"Retorno","usg":"USG","reforco_crossmatch":"Reforço de Crossmatch",
    "reforco_intralipid":"Reforço de Intralipid","vacina":"Vacina","exames_pre":"Exames pré-tratamento","outro":"Outro"}';
  desc_ text; tipo_ text;
begin
  if a.paciente_id is null then return; end if;
  -- acompanhamento apagado/inativo: cancela o que estava aberto
  if not coalesce(a.ativo, true) then
    update clinica_pendencias set status = 'cancelada', concluida_em = now()
     where acompanhamento_id = a.id and status = 'aberta';
    return;
  end if;
  -- concluído: conclui as pendências abertas
  if a.situacao = 'concluido' then
    update clinica_pendencias set status = 'concluida', concluida_em = coalesce(a.concluido_em, now())
     where acompanhamento_id = a.id and status = 'aberta';
    return;
  end if;
  -- aberto: uma pendência por próximo passo (mesma paciente e prazo do acompanhamento)
  foreach p in array coalesce(a.proximos_passos, '{}') loop
    desc_ := 'Pós-consulta: ' || case when p = 'outro' and a.proximo_passo_outro is not null then a.proximo_passo_outro else coalesce(nomes->>p, p) end;
    tipo_ := case when p in ('retorno','consulta') then 'retorno' when p in ('exames_pre','usg') then 'exame_solicitado' else 'outro' end;
    if exists (select 1 from clinica_pendencias where acompanhamento_id = a.id and descricao = desc_) then
      update clinica_pendencias set paciente_id = a.paciente_id, vencimento = a.prazo,
             status = case when status = 'concluida' and a.situacao <> 'concluido' then 'aberta' else status end,
             concluida_em = case when status = 'concluida' and a.situacao <> 'concluido' then null else concluida_em end
       where acompanhamento_id = a.id and descricao = desc_;
    else
      insert into clinica_pendencias (paciente_id, tipo, descricao, vencimento, status, acompanhamento_id)
      values (a.paciente_id, tipo_, desc_, a.prazo, 'aberta', a.id);
    end if;
  end loop;
  -- passos que saíram do acompanhamento: cancela a pendência aberta
  update clinica_pendencias set status = 'cancelada', concluida_em = now()
   where acompanhamento_id = a.id and status = 'aberta'
     and descricao not in (select 'Pós-consulta: ' || case when x = 'outro' and a.proximo_passo_outro is not null then a.proximo_passo_outro else coalesce(nomes->>x, x) end
                             from unnest(coalesce(a.proximos_passos, '{}')) x);
end $$;

create or replace function public.acomp_tg_pendencias() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if pg_trigger_depth() > 2 then return new; end if;   -- evita laço com a sincronização de volta
  perform public.acomp_sync_pendencias(new);
  return new;
end $$;
drop trigger if exists acomp_pendencias on public.clinica_acompanhamentos;
create trigger acomp_pendencias after insert or update on public.clinica_acompanhamentos
  for each row execute function public.acomp_tg_pendencias();

-- pendência concluída na tela de Pacientes: se todas daquele acompanhamento fecharam, conclui o acompanhamento
create or replace function public.acomp_tg_pend_volta() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if pg_trigger_depth() > 1 or new.acompanhamento_id is null or new.status = 'aberta' then return new; end if;
  if not exists (select 1 from clinica_pendencias where acompanhamento_id = new.acompanhamento_id and status = 'aberta') then
    update clinica_acompanhamentos set situacao = 'concluido'
     where id = new.acompanhamento_id and situacao <> 'concluido'
       and exists (select 1 from clinica_pendencias where acompanhamento_id = new.acompanhamento_id and status = 'concluida');
  end if;
  return new;
end $$;
drop trigger if exists acomp_pend_volta on public.clinica_pendencias;
create trigger acomp_pend_volta after update of status on public.clinica_pendencias
  for each row execute function public.acomp_tg_pend_volta();

-- acompanhamentos que já existem: liga à paciente e gera as pendências dos que estão em aberto
update public.clinica_acompanhamentos set paciente_id = null
 where paciente_id is null and coalesce(ativo, true);   -- dispara a ligação (gatilho "before update of paciente_id")
do $$
declare a public.clinica_acompanhamentos;
begin
  for a in select * from public.clinica_acompanhamentos where paciente_id is not null and coalesce(ativo,true) and situacao <> 'concluido' loop
    perform public.acomp_sync_pendencias(a);
  end loop;
end $$;

-- ######## estoque-valor.sql ########
-- Estoque: valor e fornecedor de cada produto (insumos). Pode rodar de novo sem problema.
alter table public.insumos add column if not exists valor_unitario    numeric;  -- R$ por unidade
alter table public.insumos add column if not exists fornecedor        text;
alter table public.insumos add column if not exists fornecedor_contato text;    -- telefone, e-mail ou site

-- ######## ponto-ocorrencias.sql ########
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

-- ######## ponto-banco.sql ########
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

notify pgrst, 'reload schema';

-- ######## trilha-schema.sql ########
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

-- ######## recepcao-pacientes.sql ########
-- ==========================================================================
-- SECRETÁRIAS (perfil "recepcionista") em Pacientes: ver, cadastrar e editar
-- o cadastro, mudar a etapa e cuidar das pendências — e ver o Panorama.
-- Só ACRESCENTA permissões (não apaga nenhuma regra que já exista).
-- Evolução / prontuário continua fechado para a recepção.
-- Pode rodar de novo sem problema. Usa clinica_papel_atual().
-- ==========================================================================
do $$
declare t text;
begin
  foreach t in array array['clinica_pacientes','clinica_pendencias'] loop
    if to_regclass('public.'||t) is null then continue; end if;
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists recepcao_ler on public.%I', t);
    execute format('drop policy if exists recepcao_incluir on public.%I', t);
    execute format('drop policy if exists recepcao_alterar on public.%I', t);
    execute format($p$create policy recepcao_ler on public.%I for select to authenticated
      using ( public.clinica_papel_atual() = 'recepcionista' )$p$, t);
    execute format($p$create policy recepcao_incluir on public.%I for insert to authenticated
      with check ( public.clinica_papel_atual() = 'recepcionista' )$p$, t);
    execute format($p$create policy recepcao_alterar on public.%I for update to authenticated
      using ( public.clinica_papel_atual() = 'recepcionista' )
      with check ( public.clinica_papel_atual() = 'recepcionista' )$p$, t);
    execute format('grant select, insert, update on public.%I to authenticated', t);
  end loop;
  -- a tela registra na auditoria quem abriu/alterou o cadastro
  if to_regclass('public.clinica_auditoria') is not null then
    drop policy if exists recepcao_auditar on public.clinica_auditoria;
    create policy recepcao_auditar on public.clinica_auditoria for insert to authenticated
      with check ( public.clinica_papel_atual() = 'recepcionista' );
    grant insert on public.clinica_auditoria to authenticated;
  end if;
end $$;

notify pgrst, 'reload schema';

-- ######## avisos-schema.sql ########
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

-- ######## preparo-schema.sql ########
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

-- ######## lancar-equipe.sql ########
-- ==========================================================================
-- LANÇAMENTOS DA EQUIPE (lancar.html)
-- Página simples onde a equipe busca a paciente e lança o que está acontecendo:
-- uma nota ("ligou, vem dia 10", "trouxe o termo"…), o que falta / o que já foi
-- feito para a próxima vinda e exames com resultado. A coordenadora vê tudo no
-- panorama (última nota de cada paciente) e na ficha. Funciona para todos os perfis da equipe
-- (inclusive "funcionário", que não enxerga o cadastro completo): a página só
-- usa as funções abaixo, que devolvem o mínimo (nome, telefone, cidade, próxima
-- vinda e o checklist) e só gravam no checklist e na cidade / "de fora".
-- Também: resultado de exame no checklist (ex.: "Espermograma com resultado"
-- → "normal", 10/12), lançado à mão na plataforma ou pelo link.
-- Pode rodar de novo sem problema. Precisa de preparo-schema.sql antes.
-- ==========================================================================

alter table public.clinica_preparo add column if not exists resultado      text;
alter table public.clinica_preparo add column if not exists resultado_data date;

-- notas da equipe sobre a paciente
create table if not exists public.clinica_notas (
  id          uuid primary key default gen_random_uuid(),
  paciente_id uuid not null references public.clinica_pacientes(id) on delete cascade,
  texto       text not null check (length(trim(texto)) between 1 and 1000),
  autor       text,                       -- nome de quem lançou
  criado_por  uuid default auth.uid(),
  criado_em   timestamptz not null default now()
);
create index if not exists clinica_notas_pac_idx on public.clinica_notas (paciente_id, criado_em desc);
alter table public.clinica_notas enable row level security;
drop policy if exists notas_ler     on public.clinica_notas;
drop policy if exists notas_incluir on public.clinica_notas;
drop policy if exists notas_apagar  on public.clinica_notas;
create policy notas_ler on public.clinica_notas for select to authenticated
  using ( public.clinica_papel_atual() in ('gestor','auditoria','recepcionista','medico') );
create policy notas_incluir on public.clinica_notas for insert to authenticated
  with check ( public.clinica_papel_atual() in ('gestor','recepcionista','medico') );
create policy notas_apagar on public.clinica_notas for delete to authenticated
  using ( public.clinica_papel_atual() = 'gestor' or criado_por = auth.uid() );
grant select, insert, delete on public.clinica_notas to authenticated;

create or replace function public.preparo_pode() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.clinica_papel_atual() in ('gestor','recepcionista','medico','funcionario'), false)
$$;

-- próxima vinda na Agenda (se a tabela de agendamentos existir)
create or replace function public.preparo_proxima(p_id uuid, p_nome text,
  out data date, out oque text)
language plpgsql stable security definer set search_path = public as $$
begin
  if to_regclass('public.agendamentos') is null then return; end if;
  execute $q$
    select a.data, coalesce(a.tipo, 'Atendimento')
      from public.agendamentos a
     where (a.paciente_id = $1 or (a.paciente_id is null and public.acomp_norm(a.paciente) = public.acomp_norm($2)))
       and a.data >= current_date
       and coalesce(a.status, 'agendado') not in ('cancelado', 'faltou', 'realizado')
     order by a.data, a.hora nulls last
     limit 1 $q$
    into data, oque using p_id, p_nome;
end $$;

drop function if exists public.preparo_buscar(text);
-- busca por nome (qualquer parte) ou telefone (4+ dígitos)
create or replace function public.preparo_buscar(q text)
returns table (id uuid, nome text, telefone text, cidade text, de_fora boolean,
               proxima date, proxima_oque text, faltam int, ultima_nota text, ultima_nota_em timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare v_q text := public.acomp_norm(q); v_d text := regexp_replace(coalesce(q,''), '\D', '', 'g');
begin
  if not public.preparo_pode() then raise exception 'Sem permissão para o checklist de preparo.'; end if;
  if length(v_q) < 2 and length(v_d) < 4 then return; end if;
  return query
    select p.id, p.nome, p.telefone, p.cidade, coalesce(p.de_fora, false),
           x.data, x.oque,
           (select count(*)::int from public.clinica_preparo r where r.paciente_id = p.id and r.status = 'falta'),
           n.texto, n.criado_em
      from public.clinica_pacientes p
      left join lateral (select texto, criado_em from public.clinica_notas c where c.paciente_id = p.id order by criado_em desc limit 1) n on true
      left join lateral public.preparo_proxima(p.id, p.nome) x on true
     where coalesce(p.ativo, true) and not coalesce(p.arquivada, false)
       and ( (length(v_q) >= 2 and public.acomp_norm(p.nome) like '%' || v_q || '%')
          or (length(v_d) >= 4 and regexp_replace(coalesce(p.telefone,''), '\D', '', 'g') like '%' || v_d || '%') )
     order by public.acomp_norm(p.nome)
     limit 25;
end $$;

-- checklist de uma paciente
drop function if exists public.preparo_itens(uuid);
create or replace function public.preparo_itens(p_paciente uuid)
returns table (chave text, item text, status text, origem text, atualizado_em timestamptz, resultado text, resultado_data date)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.preparo_pode() then raise exception 'Sem permissão para o checklist de preparo.'; end if;
  return query select r.chave, r.item, r.status, r.origem, r.atualizado_em, r.resultado, r.resultado_data
                 from public.clinica_preparo r where r.paciente_id = p_paciente
                order by case r.status when 'falta' then 0 when 'ok' then 1 else 2 end, r.item;
end $$;

-- marca um item: 'falta' | 'ok' | 'nao_se_aplica' | 'remover'
create or replace function public.preparo_marcar(p_paciente uuid, p_item text, p_status text)
returns void
language plpgsql volatile security definer set search_path = public as $$
declare v_item text := left(trim(regexp_replace(coalesce(p_item,''), '\s+', ' ', 'g')), 80);
        v_chave text := public.acomp_norm(v_item);
begin
  if not public.preparo_pode() then raise exception 'Sem permissão para o checklist de preparo.'; end if;
  if v_chave = '' then raise exception 'Escreva o item.'; end if;
  if not exists (select 1 from public.clinica_pacientes where id = p_paciente) then raise exception 'Paciente não encontrada.'; end if;
  if p_status = 'remover' then
    delete from public.clinica_preparo where paciente_id = p_paciente and chave = v_chave;
    return;
  end if;
  if p_status not in ('falta','ok','nao_se_aplica') then raise exception 'Situação inválida.'; end if;
  insert into public.clinica_preparo (paciente_id, chave, item, status, origem, atualizado_por, atualizado_em)
  values (p_paciente, v_chave, v_item, p_status, 'Link da equipe', auth.uid(), now())
  on conflict (paciente_id, chave) do update
     set item = excluded.item, status = excluded.status, origem = excluded.origem,
         atualizado_por = excluded.atualizado_por, atualizado_em = excluded.atualizado_em;
end $$;

-- resultado de um exame: grava o texto e a data; com resultado, o item conta como feito
create or replace function public.preparo_resultado(p_paciente uuid, p_item text, p_resultado text, p_data date)
returns void
language plpgsql volatile security definer set search_path = public as $$
declare v_item text := left(trim(regexp_replace(coalesce(p_item,''), '\s+', ' ', 'g')), 80);
        v_chave text := public.acomp_norm(v_item);
        v_res text := nullif(left(trim(coalesce(p_resultado,'')), 300), '');
begin
  if not public.preparo_pode() then raise exception 'Sem permissão para o checklist de preparo.'; end if;
  if v_chave = '' then raise exception 'Escreva o exame.'; end if;
  if not exists (select 1 from public.clinica_pacientes where id = p_paciente) then raise exception 'Paciente não encontrada.'; end if;
  insert into public.clinica_preparo (paciente_id, chave, item, status, origem, atualizado_por, atualizado_em, resultado, resultado_data)
  values (p_paciente, v_chave, v_item, case when v_res is null then 'falta' else 'ok' end, 'Link da equipe', auth.uid(), now(), v_res, p_data)
  on conflict (paciente_id, chave) do update
     set resultado = excluded.resultado, resultado_data = excluded.resultado_data,
         status = case when excluded.resultado is null then clinica_preparo.status else 'ok' end,
         origem = excluded.origem, atualizado_por = excluded.atualizado_por, atualizado_em = excluded.atualizado_em;
end $$;

-- notas: lançar e ler as últimas
create or replace function public.equipe_nota(p_paciente uuid, p_texto text, p_autor text)
returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not public.preparo_pode() then raise exception 'Sem permissão para lançar.'; end if;
  if length(trim(coalesce(p_texto,''))) = 0 then raise exception 'Escreva o que aconteceu.'; end if;
  if not exists (select 1 from public.clinica_pacientes where id = p_paciente) then raise exception 'Paciente não encontrada.'; end if;
  insert into public.clinica_notas (paciente_id, texto, autor, criado_por)
  values (p_paciente, left(trim(p_texto), 1000), nullif(left(trim(coalesce(p_autor,'')), 60), ''), auth.uid());
end $$;
create or replace function public.equipe_notas(p_paciente uuid)
returns table (id uuid, texto text, autor text, criado_em timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.preparo_pode() then raise exception 'Sem permissão.'; end if;
  return query select c.id, c.texto, c.autor, c.criado_em from public.clinica_notas c
                where c.paciente_id = p_paciente order by c.criado_em desc limit 15;
end $$;

-- cidade / vem de outra cidade
create or replace function public.preparo_cidade(p_paciente uuid, p_cidade text, p_de_fora boolean)
returns void
language plpgsql volatile security definer set search_path = public as $$
begin
  if not public.preparo_pode() then raise exception 'Sem permissão para o checklist de preparo.'; end if;
  update public.clinica_pacientes
     set cidade = nullif(left(trim(coalesce(p_cidade,'')), 80), ''), de_fora = coalesce(p_de_fora, false)
   where id = p_paciente;
end $$;

revoke all on function public.preparo_pode()                       from public, anon;
revoke all on function public.preparo_proxima(uuid, text)          from public, anon;
revoke all on function public.preparo_buscar(text)                 from public, anon;
revoke all on function public.preparo_itens(uuid)                  from public, anon;
revoke all on function public.preparo_marcar(uuid, text, text)     from public, anon;
revoke all on function public.preparo_cidade(uuid, text, boolean)  from public, anon;
revoke all on function public.preparo_resultado(uuid, text, text, date) from public, anon;
revoke all on function public.equipe_nota(uuid, text, text) from public, anon;
revoke all on function public.equipe_notas(uuid)            from public, anon;
grant execute on function public.equipe_nota(uuid, text, text) to authenticated;
grant execute on function public.equipe_notas(uuid)            to authenticated;
grant execute on function public.preparo_resultado(uuid, text, text, date) to authenticated;
grant execute on function public.preparo_pode()                      to authenticated;
grant execute on function public.preparo_buscar(text)                to authenticated;
grant execute on function public.preparo_itens(uuid)                 to authenticated;
grant execute on function public.preparo_marcar(uuid, text, text)    to authenticated;
grant execute on function public.preparo_cidade(uuid, text, boolean) to authenticated;

-- ######## juntar-cadastros.sql ########
-- ============================================================================
-- JUNTAR CADASTROS DUPLICADOS
-- Quando a mesma paciente foi cadastrada duas vezes, junta tudo num cadastro só:
-- agenda, pós-consulta, pendências, trilha, preparo, lançamentos, evoluções,
-- procedimentos, avisos tratados, mensagens... passam para o cadastro que fica.
-- Dados do cadastro que fica que estiverem vazios (telefone, e-mail, médico,
-- nascimento, LGPD...) são completados com os do outro. Depois o cadastro
-- repetido é apagado (fica registrado na auditoria) e uma nota é lançada.
--
-- Só junta se os dois tiverem a MESMA data de nascimento (nome igual não basta:
-- homônimos). Quem pode: gestor e recepcionista.
-- Pode rodar de novo sem problema (idempotente).
-- ============================================================================

create or replace function public.clinica_juntar_pacientes(p_manter uuid, p_juntar uuid, p_autor text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  k public.clinica_pacientes%rowtype;
  d public.clinica_pacientes%rowtype;
  r record; u record;
  v_cols text[]; v_on text; v_n int; v_res jsonb := '{}'::jsonb;
  v_tem_atual boolean; v_tem_nome boolean;
begin
  if coalesce(public.clinica_papel_atual(), '') not in ('gestor', 'recepcionista') then
    raise exception 'Sem permissão para juntar cadastros.';
  end if;
  if p_manter is null or p_juntar is null or p_manter = p_juntar then
    raise exception 'Escolha dois cadastros diferentes.';
  end if;
  select * into k from public.clinica_pacientes where id = p_manter for update;
  if not found then raise exception 'Cadastro que fica não encontrado.'; end if;
  select * into d from public.clinica_pacientes where id = p_juntar for update;
  if not found then raise exception 'Cadastro repetido não encontrado (talvez já tenha sido juntado).'; end if;
  -- nome igual não basta (homônimos): a data de nascimento tem que estar nos dois e ser a mesma
  if k.nascimento is null or d.nascimento is null then
    raise exception 'Para juntar, os dois cadastros precisam ter a data de nascimento preenchida (e igual). Preencha em Editar cadastro.';
  end if;
  if k.nascimento <> d.nascimento then
    raise exception 'As datas de nascimento são diferentes (% e %): não é a mesma pessoa.', to_char(k.nascimento, 'DD/MM/YYYY'), to_char(d.nascimento, 'DD/MM/YYYY');
  end if;

  -- Todas as colunas que apontam para a paciente: chaves estrangeiras para
  -- clinica_pacientes(id) e colunas uuid chamadas paciente_id (algumas tabelas,
  -- como o pós-consulta, não têm chave estrangeira). O pós-consulta vai primeiro,
  -- porque os gatilhos dele mexem no preparo e nas pendências.
  for r in
    select distinct c.oid::regclass as tab, c.relname, a.attname as col,
           (c.relname = 'clinica_acompanhamentos') as primeiro
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace and n.nspname = 'public'
      join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
     where c.relkind in ('r', 'p') and c.relname <> 'clinica_pacientes'
       and ( (a.attname = 'paciente_id' and a.atttypid = 'uuid'::regtype)
          or exists (select 1 from pg_constraint f
                      where f.contype = 'f' and f.conrelid = c.oid
                        and f.confrelid = 'public.clinica_pacientes'::regclass
                        and f.conkey = array[a.attnum]) )
     order by primeiro desc, c.relname
  loop
    -- Chaves únicas que incluem a coluna (ex.: preparo = paciente + item,
    -- trilha = paciente + etapa): quando os dois cadastros têm a mesma linha,
    -- fica a mais recente (atualizado_em) ou, sem data, a do cadastro que fica.
    select exists (select 1 from pg_attribute where attrelid = r.tab and attname = 'atualizado_em' and not attisdropped)
      into v_tem_atual;
    for u in
      select array_agg(a2.attname order by a2.attname) filter (where a2.attname <> r.col) as outras
        from pg_constraint x
        join pg_attribute a2 on a2.attrelid = x.conrelid and a2.attnum = any(x.conkey)
       where x.conrelid = r.tab and x.contype in ('p', 'u')
       group by x.oid
      having bool_or(a2.attname = r.col)
    loop
      if u.outras is null then
        -- a paciente só pode ter uma linha nessa tabela: fica a do cadastro que fica
        execute format('delete from %s where %I = $2 and exists (select 1 from %s z where z.%I = $1)', r.tab, r.col, r.tab, r.col)
          using p_manter, p_juntar;
        continue;
      end if;
      select string_agg(format('z.%1$I is not distinct from y.%1$I', c), ' and ') into v_on from unnest(u.outras) c;
      if v_tem_atual then
        execute format('delete from %s y using %s z where y.%I = $1 and z.%I = $2 and %s and z.atualizado_em > y.atualizado_em',
                       r.tab, r.tab, r.col, r.col, v_on) using p_manter, p_juntar;
      end if;
      execute format('delete from %s z using %s y where z.%I = $2 and y.%I = $1 and %s',
                     r.tab, r.tab, r.col, r.col, v_on) using p_manter, p_juntar;
    end loop;

    execute format('update %s set %I = $1 where %I = $2', r.tab, r.col, r.col) using p_manter, p_juntar;
    get diagnostics v_n = row_count;

    -- linhas ligadas só pelo nome (agenda / pós-consulta antigos, sem paciente_id)
    if r.col = 'paciente_id' then
      select exists (select 1 from pg_attribute where attrelid = r.tab and attname = 'paciente' and not attisdropped
                       and atttypid in ('text'::regtype, 'varchar'::regtype)) into v_tem_nome;
      if v_tem_nome and public.acomp_norm(d.nome) <> public.acomp_norm(k.nome) then
        execute format('update %s set paciente_id = $1 where paciente_id is null and public.acomp_norm(paciente) = public.acomp_norm($2)', r.tab)
          using p_manter, d.nome;
      end if;
    end if;
    if v_n > 0 then v_res := v_res || jsonb_build_object(r.relname, coalesce((v_res->>r.relname)::int, 0) + v_n); end if;
  end loop;

  -- Completa o que estiver vazio no cadastro que fica com o que tem no repetido.
  for r in
    select a.attname as col
      from pg_attribute a
     where a.attrelid = 'public.clinica_pacientes'::regclass and a.attnum > 0 and not a.attisdropped
       and a.attname not in ('id', 'nome', 'criado_em', 'criado_por', 'arquivada', 'arquivada_em',
                             'arquivada_motivo', 'de_fora', 'obs_adm', 'ativo', 'etapa')
  loop
    execute format('update public.clinica_pacientes k set %1$I = d.%1$I from public.clinica_pacientes d
                     where k.id = $1 and d.id = $2 and (k.%1$I is null or k.%1$I::text = '''') and d.%1$I is not null', r.col)
      using p_manter, p_juntar;
  end loop;
  update public.clinica_pacientes
     set de_fora = coalesce(k.de_fora, false) or coalesce(d.de_fora, false),
         obs_adm = case when coalesce(trim(d.obs_adm), '') = '' or coalesce(k.obs_adm, '') like '%' || d.obs_adm || '%' then k.obs_adm
                        when coalesce(trim(k.obs_adm), '') = '' then d.obs_adm
                        else k.obs_adm || E'\n' || d.obs_adm end,
         ativo = coalesce(k.ativo, true) or coalesce(d.ativo, true),
         etapa = case when k.etapa = 'primeira_consulta' and d.etapa is not null then d.etapa else coalesce(k.etapa, d.etapa) end
   where id = p_manter;
  -- se um dos dois estava em uso (não arquivado), o cadastro que fica volta a valer
  if not (coalesce(k.arquivada, false) and coalesce(d.arquivada, false)) then
    update public.clinica_pacientes set arquivada = false, arquivada_em = null, arquivada_motivo = null where id = p_manter;
  end if;

  if to_regclass('public.clinica_notas') is not null then
    insert into public.clinica_notas (paciente_id, texto, autor, criado_por)
    values (p_manter,
            left(format('Cadastro repetido juntado a este: %s%s%s. Agenda, pós-consulta, trilha, preparo e lançamentos passaram para cá.',
                        d.nome, coalesce(' · ' || nullif(d.telefone, ''), ''),
                        coalesce(' · cadastrado em ' || to_char((to_jsonb(d)->>'criado_em')::timestamptz, 'DD/MM/YYYY'), '')), 1000),
            coalesce(nullif(trim(p_autor), ''), 'Sistema'), auth.uid());
  end if;

  delete from public.clinica_pacientes where id = p_juntar;   -- fica registrado na auditoria
  return jsonb_build_object('ok', true, 'manteve', p_manter, 'juntou', d.nome, 'movidos', v_res);
end $$;

revoke all on function public.clinica_juntar_pacientes(uuid, uuid, text) from public, anon;
grant execute on function public.clinica_juntar_pacientes(uuid, uuid, text) to authenticated;
