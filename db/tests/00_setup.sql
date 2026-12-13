-- Executado primeiro (ordem alfabética do pg_prove): garante a extensão pgTAP.
-- Fica fora do schema ledger; não faz parte do produto.
CREATE EXTENSION IF NOT EXISTS pgtap;
SELECT plan(1);
SELECT has_extension('pgtap');
SELECT * FROM finish();
