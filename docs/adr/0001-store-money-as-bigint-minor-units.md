# 0001 — Dinheiro como `bigint` em unidades mínimas

- **Status:** aceito
- **Data:** 2026-12-13

## Contexto

Um ledger soma milhões de valores e precisa fechar **exatamente** em zero.
As opções eram `float8`, `numeric` (com ou sem escala) e inteiro em unidades mínimas (centavos).

## Decisão

Todo valor é `bigint` em unidades mínimas da moeda (`R$ 12,34` → `1234`), sempre junto de `currency char(3)` (ISO-4217) na conta.

## Por quê

| Opção | Problema |
|---|---|
| `float8` | `0.1 + 0.2 <> 0.3`. Um ledger que "quase" fecha não fecha. |
| `numeric` sem escala | Aceita `12.345` (frações de centavo). Cada camada arredonda de um jeito. |
| `numeric(18,2)` | Funciona, mas fixa 2 casas: JPY tem 0 e BHD/KWD têm 3. A aritmética também é mais lenta que a de inteiro. |
| **`bigint` centavos** | Exato, rápido, 8 bytes. O limite (±9,2 × 10¹⁸) cobre ~92 quatrilhões de reais. |

## Consequências

- A conversão para exibição (casas decimais por moeda) fica na borda (API/UI), não no banco.
- Lançamentos com moedas diferentes não podem ser somados: a regra "uma moeda por lançamento" vira invariante (ADR futuro / `assert_balanced`).
- Câmbio, quando existir, é modelado como dois lançamentos ligados por uma conta de conversão, nunca como `amount * taxa` no meio do ledger.
