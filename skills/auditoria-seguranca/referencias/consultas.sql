-- =====================================================================================================
-- Consultas de diagnóstico de segurança (Supabase / Postgres) — SÓ LEITURA
-- Rode no SQL Editor do Supabase ou com:  supabase db query --linked "<consulta>"
-- Cada seção diz o que procura e como ler o resultado. Numeração citada no GUIA_COMPLETO.md.
-- =====================================================================================================


-- §1. Tabelas SEM RLS (deveria voltar vazio) ------------------------------------------------------------
select c.relname as tabela
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p') and not c.relrowsecurity
order by 1;

-- §1b. Visão geral: toda tabela, se tem RLS e quantas policies
select c.relname as tabela, c.relrowsecurity as rls,
       (select count(*) from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname) as policies
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p')
order by rls, policies, tabela;


-- §2. Policies para visitante/público SEM nenhuma condição real ---------------------------------------
--     Pega USING(true), IS NOT NULL e tudo que não depende de login, header ou permissão.
--     Ajuste a lista de funções "de permissão" do seu projeto na expressão regular.
select tablename, policyname, cmd, roles, qual, with_check
from pg_policies
where schemaname = 'public'
  and ('anon' = any(roles) or 'public' = any(roles))
  and coalesce(qual, '')       !~ '(auth\.|request\.headers|user_has_permission|is_admin|is_equipe)'
  and coalesce(with_check, '') !~ '(auth\.|request\.headers|user_has_permission|is_admin|is_equipe)'
order by tablename, cmd;

-- §2a. Policies de ESCRITA abertas (INSERT/UPDATE/DELETE/ALL) para visitante
select tablename, policyname, cmd, roles, qual, with_check
from pg_policies
where schemaname in ('public','storage')
  and ('anon' = any(roles) or 'public' = any(roles))
  and cmd in ('INSERT','UPDATE','DELETE','ALL')
  and (coalesce(with_check,'true') in ('true','') or coalesce(qual,'true') in ('true',''))
order by schemaname, tablename;

-- §2b. Policies que só olham "tem login" (inclui bloqueado, sem permissão e conta criada por estranho)
select schemaname, tablename, policyname, cmd, roles, qual, with_check
from pg_policies
where schemaname in ('public','storage')
  and (coalesce(qual,'') || ' ' || coalesce(with_check,'')) ~*
      '(auth\.role\(\)\s*=\s*''authenticated''|auth\.uid\(\)\s+is\s+not\s+null|^\s*true\s*$)'
order by schemaname, tablename;

-- §2c. Policies "disfarçadas": comparam se o token EXISTE, não se é o do chamador
select tablename, policyname, cmd, qual
from pg_policies
where schemaname = 'public' and qual ~* 'token[a-z_]*\s+is\s+not\s+null';

-- §2d. Policies de UPDATE sem WITH CHECK (permite reatribuir a linha a outro dono)
select tablename, policyname, roles, qual
from pg_policies
where schemaname = 'public' and cmd in ('UPDATE','ALL') and with_check is null;


-- §3. Funções SECURITY DEFINER executáveis por visitante ou por qualquer logado ------------------------
select p.oid::regprocedure as funcao,
       has_function_privilege('anon', p.oid, 'execute')          as anon_executa,
       has_function_privilege('authenticated', p.oid, 'execute') as logado_executa,
       p.prorettype::regtype                                       as retorna
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosecdef
  and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))
order by anon_executa desc, 1;

-- §3b. Das acima, as que NÃO conferem quem chama no corpo (suspeitas principais)
--      Ajuste os nomes das suas funções de permissão na expressão regular.
select p.oid::regprocedure as funcao,
       has_function_privilege('anon', p.oid, 'execute') as anon_executa
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosecdef
  and p.prorettype <> 'trigger'::regtype
  and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))
  and p.prosrc !~* '(auth\.uid\(\)|auth\.role\(\)|is_equipe|user_has_permission|tem_alguma_permissao|is_admin)'
order by 2 desc, 1;

-- §3c. Funções que leem segredos (Vault) — NINGUÉM de fora pode executar
select p.oid::regprocedure as funcao,
       has_function_privilege('anon', p.oid, 'execute') as anon,
       has_function_privilege('authenticated', p.oid, 'execute') as logado
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosrc ~* '(vault\.|decrypted_secrets|secret|service_role)';

-- §3d. Funções perigosas conhecidas (SQL livre, gatilhos, cron)
select p.oid::regprocedure, has_function_privilege('anon', p.oid, 'execute') anon,
       has_function_privilege('authenticated', p.oid, 'execute') logado
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname ~* '(exec|query|sql|disable_trigger|enable_trigger|cron|delete_|drop_|truncate)';


-- §4. Grants de TABELA por papel (o padrão do Supabase dá ALL para anon e authenticated) ----------------
select grantee, privilege_type, count(*) as tabelas
from information_schema.role_table_grants
where table_schema = 'public' and grantee in ('anon','authenticated')
group by 1, 2 order by 1, 2;

-- §4b. Tabelas onde o visitante pode GRAVAR (privilégio, antes da RLS)
select table_name, string_agg(privilege_type, ', ' order by privilege_type) as privilegios
from information_schema.role_table_grants
where table_schema = 'public' and grantee = 'anon'
  and privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE')
group by 1 order by 1;


-- §5. Privilégios PADRÃO (o que toda tabela/função nova recebe) ---------------------------------------
select defaclrole::regrole as dono, defaclnamespace::regnamespace as schema, defaclobjtype as tipo, defaclacl
from pg_default_acl;


-- §6. Storage: buckets públicos e policies --------------------------------------------------------------
select id, public, file_size_limit, allowed_mime_types from storage.buckets order by public desc, id;

select policyname, cmd, roles, qual, with_check
from pg_policies
where schemaname = 'storage' and tablename = 'objects'
order by cmd, policyname;

-- §6b. Quantos arquivos e de que tipo em cada bucket público (sem mostrar nomes)
select bucket_id, count(*) as arquivos, string_agg(distinct coalesce(metadata->>'mimetype','?'), ', ') as tipos
from storage.objects
where bucket_id in (select id from storage.buckets where public)
group by 1 order by 2 desc;


-- §7. Views que o visitante/logado consultam SEM security_invoker (rodam como dono e furam a RLS) -----
select c.relname as view, c.relkind as tipo,
       has_table_privilege('anon', c.oid, 'select') as anon_le,
       coalesce(array_to_string(c.reloptions, ','), '-') as opcoes
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('v','m')
  and (has_table_privilege('anon', c.oid, 'select') or has_table_privilege('authenticated', c.oid, 'select'))
  and not coalesce(c.reloptions::text[] @> array['security_invoker=true'], false)
order by 3 desc, 1;


-- §8. Funções SECURITY DEFINER sem search_path fixo -----------------------------------------------------
select p.oid::regprocedure as funcao
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosecdef
  and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%')
order by 1;

-- §8b. Gerar os comandos de correção (revise antes de rodar; funções com extensões precisam de 'extensions')
select format('alter function %s set search_path = public, pg_temp;', p.oid::regprocedure)
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosecdef
  and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%');


-- §9. Crons com chave escrita no comando (a chave fica legível no banco) -------------------------------
select jobname, schedule, left(command, 120) as inicio_do_comando
from cron.job
where command ~* '(bearer\s+ey|service_role|apikey)';


-- §10. SQL dinâmico (possível injeção) -----------------------------------------------------------------
select p.oid::regprocedure as funcao
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosrc ~* 'execute\s' ;
-- Leia cada uma: identificador com format('%I'), valor com USING; nunca concatenar texto do usuário.


-- §11. Token/segredo gravado em log (ajuste tabela e coluna) ------------------------------------------
-- select count(*) from public.<tabela_de_log> where <coluna_url> ~ '[?#](token|t|key|code)=';


-- §12. Policies que leem a tabela de papéis/permissões SEM conferir se o usuário está ativo ------------
--      Ajuste o nome da tabela de permissões e da coluna "ativo".
select schemaname, tablename, policyname
from pg_policies
where schemaname in ('public','storage')
  and (coalesce(qual,'') || coalesce(with_check,'')) like '%usuarios_permissoes%'
  and (coalesce(qual,'') || coalesce(with_check,'')) not like '%ativo%';


-- §13. Colunas sensíveis por nome (para saber onde olhar com cuidado) ----------------------------------
select table_name, column_name
from information_schema.columns
where table_schema = 'public'
  and column_name ~* '(cpf|rg|cnpj|telefone|celular|whats|email|nascimento|endereco|cep|senha|password|hash|token|secret|chave|pix|cartao|card)'
order by 1, 2;


-- §14. Quem usa uma função (antes de restringi-la): policies e outras funções -------------------------
-- select schemaname, tablename, policyname from pg_policies where qual ~ 'nome_da_funcao' or with_check ~ 'nome_da_funcao';
-- select p.oid::regprocedure from pg_proc p where p.prosrc ~ 'nome_da_funcao';


-- §15. Conferências pontuais ---------------------------------------------------------------------------
-- select has_function_privilege('authenticated', 'public.minha_funcao(uuid)', 'execute');
-- select has_table_privilege('anon', 'public.minha_tabela', 'select');
-- select pg_get_functiondef('public.minha_funcao(uuid)'::regprocedure);
-- select conname, pg_get_constraintdef(oid) from pg_constraint where conrelid = 'public.minha_tabela'::regclass;


-- =====================================================================================================
-- Acrescentadas na rodada de 18/12/2026 (GUIA_COMPLETO.md, grupo G). Todas só leitura.
-- =====================================================================================================

-- §16. Colunas de credencial que quem está logado LÊ (código de link, chave, senha, token) -----------
--      Ajuste a lista de papéis e o padrão de nome. Esperado: só o que a tela precisa de verdade. (G1, G3)
select c.table_name, c.column_name,
       has_column_privilege('anon', format('public.%I', c.table_name), c.column_name, 'SELECT')          as anon_le,
       has_column_privilege('authenticated', format('public.%I', c.table_name), c.column_name, 'SELECT') as logado_le,
       has_column_privilege('authenticated', format('public.%I', c.table_name), c.column_name, 'UPDATE') as logado_grava
from information_schema.columns c
join pg_class k on k.relname = c.table_name and k.relnamespace = 'public'::regnamespace and k.relkind = 'r'
where c.table_schema = 'public'
  and c.column_name ~* '(token|codigo_link|link|secret|senha|password|chave|api_key|webhook)'
  and has_column_privilege('authenticated', format('public.%I', c.table_name), c.column_name, 'SELECT')
order by 1, 2;

-- §16b. Tabelas que ainda dão SELECT da tabela INTEIRA a quem está logado (a permissão por coluna não vale) ---
select table_name from information_schema.role_table_grants
where table_schema = 'public' and grantee in ('authenticated', 'anon') and privilege_type = 'SELECT'
group by 1 order by 1;


-- §17. Nomes das chaves guardadas dentro de colunas jsonb (NUNCA os valores) -----------------------
--      Troque tabela e coluna. Procure nomes como token, key, secret, url, password, webhook. (G3)
-- select k, count(*) from public.minha_tabela, jsonb_object_keys(configuracoes) as k group by 1 order by 2 desc;
--      Colunas jsonb que a equipe consegue ler ou gravar (candidatas a esconder segredo):
select c.table_name, c.column_name,
       has_column_privilege('authenticated', format('public.%I', c.table_name), c.column_name, 'SELECT') as logado_le,
       has_column_privilege('authenticated', format('public.%I', c.table_name), c.column_name, 'UPDATE') as logado_grava
from information_schema.columns c
join pg_class k on k.relname = c.table_name and k.relnamespace = 'public'::regnamespace and k.relkind = 'r'
where c.table_schema = 'public' and c.data_type in ('jsonb', 'json')
order by 1, 2;


-- §18. Políticas de UPDATE largas (G4) --------------------------------------------------------------
--      Sem WITH CHECK (permite reatribuir/virar qualquer estado) ou com with_check "true".
select schemaname, tablename, policyname, roles, qual, with_check
from pg_policies
where schemaname = 'public' and cmd in ('UPDATE', 'ALL')
  and (with_check is null or with_check in ('true', '(true)'))
order by 2, 3;
--      Tabelas em que quem está logado ATUALIZA qualquer coluna (privilégio de tabela inteira):
select table_name from information_schema.role_table_grants
where table_schema = 'public' and grantee = 'authenticated' and privilege_type = 'UPDATE'
order by 1;
--      Colunas de situação/estado que quem está logado consegue alterar (status, aceito, assinado...):
select c.table_name, c.column_name
from information_schema.columns c
where c.table_schema = 'public' and c.column_name ~* '^(status|situacao|aceito|aceito_em|assinatura|assinado)'
  and has_column_privilege('authenticated', format('public.%I', c.table_name), c.column_name, 'UPDATE')
order by 1, 2;


-- §19. Visões: quem roda como dono, quem escreve nelas e quais tabelas elas leem (G5) -----------------
--      a) visões SEM security_invoker (rodam com o poder do dono) e se aceitam gravação
select c.relname as visao,
       coalesce(array_to_string(c.reloptions, ','), '-') as opcoes,
       has_table_privilege('authenticated', c.oid, 'insert') as logado_insere,
       has_table_privilege('authenticated', c.oid, 'update') as logado_atualiza,
       has_table_privilege('authenticated', c.oid, 'delete') as logado_apaga,
       (select v.is_updatable from information_schema.views v
         where v.table_schema = 'public' and v.table_name = c.relname) as is_updatable
from pg_class c
where c.relnamespace = 'public'::regnamespace and c.relkind = 'v'
  and not coalesce(c.reloptions::text[] @> array['security_invoker=true'], false)
  and (has_table_privilege('authenticated', c.oid, 'insert') or has_table_privilege('authenticated', c.oid, 'update')
       or has_table_privilege('authenticated', c.oid, 'delete'))
order by 1;
--      b) visões security_invoker e as tabelas que leem (se restringir a tabela, o total da visão muda para quem perdeu a leitura)
select v.table_name as visao, v.view_schema, v.table_schema || '.' || v.table_name as le_tabela
from information_schema.view_table_usage v
where v.view_schema = 'public'
  and exists (select 1 from pg_class c where c.relnamespace = 'public'::regnamespace and c.relname = v.view_name
              and coalesce(c.reloptions::text[] @> array['security_invoker=true'], false))
order by 1, 3;


-- §20. Funções SECURITY INVOKER que leem tabelas sensíveis (resultado muda conforme quem chama) (G13) ---
--      Troque a lista de nomes de tabelas restritas no regex. Inclui as usadas por gatilhos.
select p.oid::regprocedure as funcao,
       exists (select 1 from pg_trigger t where t.tgfoid = p.oid and not t.tgisinternal) as usada_em_gatilho
from pg_proc p
where p.pronamespace = 'public'::regnamespace and not p.prosecdef
  and pg_get_functiondef(p.oid) ~* '\m(tabela_restrita_1|tabela_restrita_2|tabela_de_custos)\M'
order by 2 desc, 1;


-- §21. Funções executáveis por PUBLIC (a função nasce com EXECUTE para PUBLIC: "revoke from authenticated" NÃO fecha) (G6) ---
--      Esperado: vazio para função sensível. A coluna "logado" usa a herança real (has_function_privilege).
select p.oid::regprocedure as funcao, p.prosecdef as definer,
       has_function_privilege('anon', p.oid, 'execute')          as anon_executa,
       has_function_privilege('authenticated', p.oid, 'execute') as logado_executa
from pg_proc p
where p.pronamespace = 'public'::regnamespace
  and exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
              where a.grantee = 0 and a.privilege_type = 'EXECUTE')   -- grantee 0 = PUBLIC
order by p.prosecdef desc, 1;
-- Conferência pontual (deve dar false para função de dinheiro que só o servidor chama):
-- select has_function_privilege('authenticated', 'public.minha_funcao_de_dinheiro(uuid)', 'execute');


-- §22. Documentos que entram sozinhos na fila de envio (G12) -------------------------------------------
--      Funções e gatilhos que gravam em tabela de fila/envio: veja em que SITUAÇÃO do documento isso acontece.
select p.oid::regprocedure as funcao
from pg_proc p
where p.pronamespace = 'public'::regnamespace
  and pg_get_functiondef(p.oid) ~* 'insert\s+into\s+public\.\w*(fila|envio|queue|agendad)\w*'
order by 1;
select tgrelid::regclass as tabela, tgname as gatilho, tgfoid::regproc as funcao
from pg_trigger where not tgisinternal and tgrelid::regclass::text ~* '(contrato|distrato|documento|termo)'
order by 1, 2;
