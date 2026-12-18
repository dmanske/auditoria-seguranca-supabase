#!/usr/bin/env python3
"""Monta a prova de uma migração (o bloco sempre se desfaz sozinho, por exceção no fim).

Uso:  montar_prova.py <prova.sql> <migracao.sql> <saida.sql> nova|viva

  viva = só as conferências, no banco COMO ESTÁ (rode ANTES de aplicar a migração: tem de dar PROVA_FALHOU,
         listando o que a correção vai consertar. É o "teste que falha antes". Se der PROVA_OK, a prova não
         pega o problema: reescreva).
  nova = roda a migração DENTRO do bloco e depois as conferências (tem de dar PROVA_OK; é o "passa depois").

A prova (modelo: modelo-prova.sql) precisa ter, sozinha numa linha, a marca:   /*MIGRACAO*/
O script troca essa marca pelo texto da migração (modo nova) ou por nada (modo viva).
Depois rode a saída num banco de TESTE (nunca em produção), por exemplo:
  supabase db query --linked -f saida.sql      ou      psql "$URL_DO_BANCO_DE_TESTE" -f saida.sql
O resultado vem como mensagem de erro: PROVA_FALHOU (...) ou PROVA_OK (...). Nada fica gravado.
"""
import sys

if len(sys.argv) != 5 or sys.argv[4] not in ('nova', 'viva'):
    sys.exit(__doc__)

prova, migracao, saida, modo = sys.argv[1:]
texto = open(prova, encoding='utf-8').read()
marca = '  /*MIGRACAO*/\n'
assert texto.count(marca) == 1, 'a prova precisa ter UMA linha com "  /*MIGRACAO*/" (dois espaços na frente)'

troca = ''
if modo == 'nova':
    mig = open(migracao, encoding='utf-8').read()
    # a migração vai dentro de um texto entre $mig$...$mig$: não pode conter essa marca
    assert '$mig$' not in mig, 'a migração contém $mig$; troque a marca no script'
    troca = '  execute $mig$' + mig + '$mig$;\n'

open(saida, 'w', encoding='utf-8').write(texto.replace(marca, troca))
print(f'prova montada em {saida} (modo {modo})')
