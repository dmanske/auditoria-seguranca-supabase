-- =====================================================================================================================
-- MODELO de prova de uma correção de segurança no banco (rode só em banco de TESTE, nunca em produção).
--
-- Como usar:
--   1. Copie este arquivo para  provas/prova_<assunto>.sql  e troque os nomes de tabela, função e permissão.
--   2. Antes de aplicar a migração:  python3 montar_prova.py provas/prova_<assunto>.sql <migracao.sql> saida.sql viva
--      e rode saida.sql no banco de teste. TEM DE DAR "PROVA_FALHOU" (o teste que falha antes).
--   3. Depois:                       python3 montar_prova.py ... saida.sql nova
--      TEM DE DAR "PROVA_OK" (a migração dentro do bloco; o teste que passa depois).
--   4. Aplique de verdade. Em produção a prova NÃO roda: confira por LEITURA (has_column_privilege,
--      has_function_privilege, a função existe, a política mudou).
--
-- Tudo se desfaz: o bloco termina SEMPRE em exceção (PROVA_FALHOU ou PROVA_OK), então nada fica gravado, nem os
-- usuários de mentira. O resultado aparece como mensagem de erro.
-- =====================================================================================================================
do $prova$
declare
  -- Usuários de mentira (ids fixos, e-mail .local). Um por perfil que você quer testar.
  v_sem_caixa uuid := '00000000-0000-4000-a000-000000000001';   -- funcionário SEM a permissão (ex.: só "Ler QR Code")
  v_com_caixa uuid := '00000000-0000-4000-a000-000000000002';   -- funcionário COM a permissão certa
  v_admin     uuid := '00000000-0000-4000-a000-000000000003';   -- administrador
  v_doc record;                       -- um registro que já existe no banco de teste (a prova não cria o que não precisa)
  v_n bigint; v_valor text;
  v_falhas text := ''; v_total int := 0; v_err text;
begin
  /*MIGRACAO*/
  -- ^ a linha acima é trocada pelo texto da migração (modo "nova") ou por nada (modo "viva"). NÃO mexa nela.

  -- Dados que já existem no banco de teste. Se faltar, pare com um aviso claro (não é "falha da correção").
  select id, token into v_doc from public.documentos where status in ('pendente', 'enviado') limit 1;
  if v_doc.id is null then raise exception 'PROVA_SEM_DADOS: falta um documento pendente no banco de teste'; end if;

  -- Usuários de mentira e as permissões deles (ajuste ao seu modelo de permissões).
  insert into auth.users (id, instance_id, aud, role, email) values
    (v_sem_caixa,  '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'prova-sem-caixa@teste.local'),
    (v_com_caixa,  '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'prova-com-caixa@teste.local'),
    (v_admin,      '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'prova-admin@teste.local');
  insert into public.usuarios_permissoes (user_id, role, ativo, permissoes) values
    (v_sem_caixa, 'funcionario', true, '{"qrcode_ler": true}'::jsonb),
    (v_com_caixa, 'funcionario', true, '{"documentos_ver_link": true}'::jsonb),
    (v_admin,     'admin',       true, '{}'::jsonb);

  -- ---------------------------------------------------------------------------------------------------------------
  -- 1. ATAQUE: o funcionário sem a caixa NÃO lê o código do link.
  --    Para agir como o usuário: claims (quem sou) + set local role (com que poder). Sempre "reset role" depois.
  perform set_config('request.jwt.claims', json_build_object('sub', v_sem_caixa, 'role', 'authenticated')::text, true);
  v_total := v_total + 1;
  begin
    set local role authenticated;
    select token::text into v_valor from public.documentos where id = v_doc.id;
    reset role;
    if v_valor is not null then
      v_falhas := v_falhas || E'\n  - o funcionário sem a caixa lê o código do link';
    end if;
  exception when insufficient_privilege then   -- 42501 = protegido (é o resultado esperado)
    reset role;
  end;

  -- 2. CAMINHO LEGÍTIMO: a equipe continua vendo a lista (se a trava quebrar a tela, a prova tem de acusar).
  v_total := v_total + 1;
  begin
    set local role authenticated;
    select count(*) into v_n from public.documentos where id = v_doc.id and status is not null;
    reset role;
    if v_n <> 1 then v_falhas := v_falhas || E'\n  - a equipe deixou de ver a lista de documentos'; end if;
  exception when others then
    reset role; get stacked diagnostics v_err = message_text;
    v_falhas := v_falhas || E'\n  - a lista deu erro: ' || left(v_err, 120);
  end;

  -- 3. A função de entrega recusa quem não tem a caixa e entrega a quem tem (e a trilha registra quem pegou).
  v_total := v_total + 1;
  begin
    set local role authenticated;
    perform * from public.documento_links(array[v_doc.id], 'copiar');
    reset role;
    v_falhas := v_falhas || E'\n  - o funcionário sem a caixa recebe o link pela função';
  exception
    when insufficient_privilege then reset role;
    when undefined_function then reset role; v_falhas := v_falhas || E'\n  - não existe a função que entrega o link';
  end;

  perform set_config('request.jwt.claims', json_build_object('sub', v_com_caixa, 'role', 'authenticated')::text, true);
  v_total := v_total + 1;
  begin
    set local role authenticated;
    select token::text into v_valor from public.documento_links(array[v_doc.id], 'copiar') where id = v_doc.id;
    reset role;
    select count(*) into v_n from public.documentos_auditoria
     where documento_id = v_doc.id and evento = 'link_entregue_equipe' and dados->>'usuario_id' = v_com_caixa::text;
    if v_valor is distinct from v_doc.token::text or v_n <> 1 then
      v_falhas := v_falhas || E'\n  - quem tem a caixa não recebe o link certo, ou a trilha não registra quem pediu';
    end if;
  exception when undefined_function then
    reset role; v_falhas := v_falhas || E'\n  - (3b) sem a função que entrega o link';
  end;

  -- 4. FUNÇÃO fechada para o cliente: has_function_privilege enxerga a herança de PUBLIC (revoke só de authenticated não basta).
  v_total := v_total + 1;
  if has_function_privilege('authenticated', 'public.pedaco_so_do_servidor(uuid)', 'execute') then
    v_falhas := v_falhas || E'\n  - o pedaço de dinheiro ainda é executável por quem está logado';
  end if;

  -- ---------------------------------------------------------------------------------------------------------------
  -- Resultado: SEMPRE termina em exceção, para desfazer tudo.
  if v_falhas <> '' then
    raise exception E'PROVA_FALHOU (de % conferências):%', v_total, v_falhas;
  end if;
  raise exception 'PROVA_OK: % conferências passaram; tudo desfeito.', v_total;
end
$prova$;
