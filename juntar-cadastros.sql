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
