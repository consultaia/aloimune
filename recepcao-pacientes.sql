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
