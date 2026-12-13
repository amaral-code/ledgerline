# 0003 — Concorrência: `SELECT … FOR UPDATE` ordenado em vez de `SERIALIZABLE`

- **Status:** aceito
- **Data:** 2026-12-13

## Contexto

Duas transferências simultâneas saindo da mesma carteira podem, cada uma, ler saldo suficiente e juntas deixar a conta negativa (*write skew* / lost update). O ledger precisa impedir isso sem derrubar o throughput.

## Opções

**A. `SERIALIZABLE` (SSI) + retry.** O Postgres detecta o conflito e aborta uma das transações com `40001`, e a aplicação repete.
- (+) Nenhum lock explícito; protege até invariantes que ninguém lembrou de travar.
- (−) Em contas "quentes" (muitas escritas na mesma linha) a taxa de abort cresce rápido: cada abort desperdiça o trabalho feito, e o retry vira tempestade.
- (−) Todo o caminho de escrita precisa estar em `SERIALIZABLE` para a garantia valer.

**B. `READ COMMITTED` + `SELECT … FOR UPDATE` nas linhas de saldo, sempre em ordem de `account_id`.**
- (+) Quem chega depois **espera** em vez de abortar: nenhum trabalho jogado fora.
- (+) A ordem fixa de lock elimina o deadlock A→B × B→A.
- (+) A invariante final ("saldo ≥ 0") não depende do lock: é um `CHECK` em `account_balances`. O lock só serializa; quem garante é o `CHECK`.
- (−) Uma conta muito quente vira fila (latência p99 sobe), e o lock precisa ser lembrado em toda função que escreve.

## Decisão

**B.** `post_entry` e `reverse_entry` travam `account_balances` com `FOR UPDATE ORDER BY account_id` antes de inserir. Mesmo assim, o wrapper `run_in_tx` (`bench/db.py`) repete em `40001` e `40P01`, então uma mudança futura para `SERIALIZABLE` (opção A) não exige mudar os clientes.

## Evidência

- `bench/concurrency_test.py`: 50 workers transferindo entre **as mesmas 10 contas** por 30 s. Zero erros, todas as invariantes conferidas no fim (soma global 0, nenhum saldo restrito negativo, `account_balances` = soma dos postings).
- Esse é o pior caso de contenção: a mediana fica em ~13 ms, mas o p99 vai a centenas de ms, porque os workers fazem fila nas mesmas 10 linhas. Com 1.000 contas (pgbench) a latência média cai para ~9 ms.

## Consequências

- Contas de altíssimo volume (ex.: a conta "banco" da plataforma) são o gargalo natural. O caminho para escalar é ter **sub-contas** (shards da conta) somadas na leitura, não trocar o isolamento.
