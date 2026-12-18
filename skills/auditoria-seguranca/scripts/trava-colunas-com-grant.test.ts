/**
 * MODELO de trava para permissão por coluna (vitest). Copie para src/test/__tests__/ e ajuste o TOPO do arquivo.
 *
 * Quando uma tabela é lida "coluna por coluna" (todas menos uma coluna de segredo, ex.: o código do link de
 * assinatura), uma COLUNA NOVA sem `grant select (coluna) ... to authenticated` na MESMA migração fica invisível
 * para a tela: a lista para de carregar com "permission denied for column", sem aviso. E um `grant select` da
 * tabela inteira (ou "on all tables in schema public") devolveria o segredo à tela sem ninguém perceber.
 *
 * Este teste lê as migrações (arquivos .sql), IGNORA comentários SQL (grant comentado não vale) e falha se:
 *   1. uma migração acrescenta coluna a uma tabela protegida sem dar o `grant select (coluna)`;
 *   2. uma migração libera a tabela protegida inteira, ou todas as tabelas do schema, para authenticated/anon/public.
 *
 * Se ele falhar, na migração indicada acrescente:   grant select (<coluna nova>) on public.<tabela> to authenticated;
 * (nunca `grant select on public.<tabela>` inteira).
 */
import { readdirSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';

import { describe, expect, it } from 'vitest';

// ===== AJUSTE AQUI ================================================================================================
/** Tabelas lidas coluna por coluna (a coluna escondida de cada uma é só para o servidor / função de entrega). */
const TABELAS_PROTEGIDAS = ['documentos', 'cancelamentos'];
/** Só olha migrações a partir da versão que criou a permissão por coluna (nome do arquivo começa pela versão). */
const DESDE = '20260101000000';
/** Pasta das migrações, em relação a este arquivo. */
const PASTA = resolve(__dirname, '../../../supabase/migrations');
// ==================================================================================================================

const nomes = TABELAS_PROTEGIDAS.join('|');

/** Tira comentários SQL (de linha e de bloco): um grant comentado não vale. */
export function semComentarios(sql: string): string {
  return sql.replace(/\/\*[\s\S]*?\*\//g, ' ').replace(/--[^\n]*/g, ' ');
}

/** Liberação da tabela inteira (sem lista de colunas) ou de todas as tabelas do schema. */
export function grantLargo(sql: string): string[] {
  const achados: string[] = [];
  const re = new RegExp(
    String.raw`grant\s+((?:select|all)(?:\s+privileges)?(?:\s*,\s*\w+)*)\s+on\s+(?:table\s+)?((?:all\s+tables\s+in\s+schema\s+public)|(?:public\.)?"?(?:${nomes})"?(?:\s*,\s*[\w."]+)*)\s+to\s+[^;]*(?:authenticated|anon|public)`,
    'gi',
  );
  for (const m of semComentarios(sql).matchAll(re)) achados.push(m[0].replace(/\s+/g, ' ').slice(0, 120));
  return achados;
}

/** Colunas acrescentadas às tabelas protegidas em um texto SQL. */
export function colunasNovas(sql: string): Array<{ tabela: string; coluna: string }> {
  const achadas: Array<{ tabela: string; coluna: string }> = [];
  const alter = new RegExp(String.raw`alter\s+table\s+(?:if\s+exists\s+)?(?:only\s+)?(?:public\.)?"?(${nomes})"?\s+([\s\S]*?);`, 'gi');
  for (const m of semComentarios(sql).matchAll(alter)) {
    for (const c of m[2].matchAll(/add\s+column\s+(?:if\s+not\s+exists\s+)?"?(\w+)"?/gi)) {
      achadas.push({ tabela: m[1].toLowerCase(), coluna: c[1].toLowerCase() });
    }
  }
  return achadas;
}

/** A migração dá leitura dessa coluna a quem está logado? */
export function temGrant(sql: string, tabela: string, coluna: string): boolean {
  const re = new RegExp(String.raw`grant\s+select\s*\(([^)]*)\)\s*on\s+(?:table\s+)?(?:public\.)?"?${tabela}"?\s+to\s+[^;]*authenticated`, 'gi');
  for (const m of semComentarios(sql).matchAll(re)) {
    if (m[1].split(',').map((s) => s.trim().replace(/"/g, '').toLowerCase()).includes(coluna)) return true;
  }
  return false;
}

function migracoes(): string[] {
  return readdirSync(PASTA).filter((n) => n.endsWith('.sql') && n >= DESDE).sort();
}

describe('permissão por coluna: coluna nova tem grant e a tabela inteira não é liberada', () => {
  it('reconhece o caso certo e o errado', () => {
    const t = TABELAS_PROTEGIDAS[0];
    const sem = `alter table public.${t} add column if not exists nova text;`;
    const com = `${sem}\ngrant select (nova) on public.${t} to authenticated;`;
    expect(colunasNovas(sem)).toEqual([{ tabela: t, coluna: 'nova' }]);
    expect(temGrant(sem, t, 'nova')).toBe(false);
    expect(temGrant(com, t, 'nova')).toBe(true);
    expect(temGrant(`${sem}\n-- grant select (nova) on public.${t} to authenticated;`, t, 'nova')).toBe(false); // comentário não vale
  });

  it('reconhece a liberação larga (devolveria o segredo à tela)', () => {
    const t = TABELAS_PROTEGIDAS[0];
    expect(grantLargo(`grant select on public.${t} to authenticated;`)).toHaveLength(1);
    expect(grantLargo(`grant all on table ${t} to anon, authenticated;`)).toHaveLength(1);
    expect(grantLargo('GRANT SELECT ON ALL TABLES IN SCHEMA public TO authenticated;')).toHaveLength(1);
    expect(grantLargo(`grant select (id, status) on public.${t} to authenticated;`)).toEqual([]);
    expect(grantLargo(`grant select on public.${t}_auditoria to authenticated;`)).toEqual([]);
    expect(grantLargo(`-- grant select on public.${t} to authenticated;`)).toEqual([]);
  });

  it(`nenhuma migração desde ${DESDE} libera tabela protegida inteira`, () => {
    const largos: string[] = [];
    for (const nome of migracoes()) for (const g of grantLargo(readFileSync(join(PASTA, nome), 'utf8'))) largos.push(`${nome}: ${g}`);
    expect(largos, 'grant sem lista de colunas devolve o segredo à tela').toEqual([]);
  });

  it(`coluna nova em tabela protegida tem "grant select (coluna)" na mesma migração (desde ${DESDE})`, () => {
    const faltando: string[] = [];
    for (const nome of migracoes()) {
      const sql = readFileSync(join(PASTA, nome), 'utf8');
      for (const { tabela, coluna } of colunasNovas(sql)) {
        if (!temGrant(sql, tabela, coluna)) faltando.push(`${nome}: ${tabela}.${coluna}`);
      }
    }
    expect(faltando, 'coluna nova sem "grant select (coluna) on public.<tabela> to authenticated"').toEqual([]);
  });
});
