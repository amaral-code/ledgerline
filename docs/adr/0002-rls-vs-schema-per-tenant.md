# 0002 — Multi-tenant com RLS (tabelas compartilhadas), não schema por tenant

- **Status:** aceito
- **Data:** 2026-12-13

## Contexto

Vários clientes (tenants) usam o mesmo ledger. Um tenant nunca pode ler nem gravar dados de outro, e um bug na aplicação (um `WHERE tenant_id` esquecido) não pode virar vazamento.

## Opções

| Opção | Prós | Contras |
|---|---|---|
| Banco por tenant | Isolamento físico total | Custo e operação lineares no nº de tenants; migração N vezes |
| Schema por tenant | Isolamento lógico forte | Milhares de schemas pesam no catálogo e no planner; migrações N vezes; relatórios cross-tenant viram `UNION` dinâmico |
| **Tabelas compartilhadas + RLS** | Um schema, uma migração; o banco filtra sozinho | Exige disciplina com papéis (superusuário e `BYPASSRLS` ignoram RLS) |

## Decisão

Tabelas compartilhadas com `tenant_id` e **Row-Level Security** em todas elas, com:

1. **`FORCE ROW LEVEL SECURITY`**: a política vale também para o dono das tabelas (`ledger_owner`), que é quem executa as funções `SECURITY DEFINER`.
2. **Tenant por transação**: a API faz `SET LOCAL app.tenant_id = ...`. `LOCAL` morre no fim da transação, então uma conexão reaproveitada do pool não carrega o tenant anterior.
3. **Sem tenant → nada:** `nullif(current_setting('app.tenant_id', true), '')::uuid` dá `NULL`, e nenhuma linha passa.
4. **FKs compostas `(tenant_id, id)`**: mesmo um superusuário não consegue ligar o posting de um tenant à conta de outro.
5. **Papel da aplicação sem privilégio de escrita** (`app_rw`): ele só lê (filtrado) e executa funções.

## Consequências

- Testado em `db/tests/03_tenancy_idempotency.test.sql`, que roda com `SET ROLE app_rw`.
- As partições de `postings` não têm política própria: o acesso é só pelo pai, e `app_rw` não tem privilégio nas partições.
- Migrações e jobs de manutenção rodam com papel privilegiado, que ignora RLS. Isso é intencional e fica fora do caminho da aplicação.
- Um tenant "barulhento" divide os mesmos índices com os outros. Se for preciso, dá para separar depois por particionamento em `tenant_id`, sem mudar o modelo.
