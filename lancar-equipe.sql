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
