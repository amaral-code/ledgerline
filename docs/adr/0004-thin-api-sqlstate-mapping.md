# 0004 — API fina: regras no banco, erros traduzidos por SQLSTATE

- **Status:** aceito
- **Data:** 2026-12-13

## Contexto

A v1.0 expõe o ledger por HTTP. Toda invariante (balanceamento, saldo ≥ 0,
append-only, isolamento por tenant, idempotência) já está garantida no
Postgres. A pergunta é quanto de regra repetir na camada Python.

## Decisão

- A API **não** reimplementa regra de negócio. Cada rota é uma chamada a uma
  função `ledger.*` numa transação com `set_config('app.tenant_id', …, true)`.
- A API conecta como `ledger_api` (membro de `app_rw`): só `EXECUTE` nas
  funções, sem `INSERT/UPDATE/DELETE` em tabela, sem `BYPASSRLS`. Um bug na API
  não consegue gravar lançamento desbalanceado nem ler outro tenant.
- Erros saem do banco com SQLSTATE estável e a API só traduz:

| SQLSTATE | Significado | HTTP |
|---|---|---|
| `23514` | lançamento desbalanceado / saldo insuficiente | 422 |
| `LG409` | `Idempotency-Key` reutilizada com payload diferente | 409 |
| `23505` | estorno duplicado / conta já existe com outros atributos | 409 |
| `P0002` | conta ou lançamento inexistente (ou de outro tenant) | 404 |
| `22023`, `22P02` | payload ou parâmetro inválido | 400 |
| `42501` | tenant não definido | 403 |
| outros | — | 500 (mensagem genérica) |

- Validação no Pydantic é só de **forma** (tipos, campos obrigatórios), para
  devolver 422 cedo e com mensagem boa. Ela pode ser mais frouxa que o banco,
  nunca mais rígida.

## Consequências

- (+) Uma fonte de verdade: outro cliente (job batch, psql, outro serviço)
  herda as mesmas garantias sem passar pela API.
- (+) Recurso inexistente e recurso de outro tenant respondem igual (404): a
  API não vaza a existência de dados alheios.
- (−) Mensagens de erro nascem em PL/pgSQL; mudar texto exige migração/função.
- (−) Lógica em PL/pgSQL exige pgTAP e revisão de SQL no time — aceito, é o
  foco do projeto.
