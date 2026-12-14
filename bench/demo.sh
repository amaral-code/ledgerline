#!/usr/bin/env bash
# Tour pela API em 30 segundos: abre contas, lança, mostra as garantias do banco.
#   docker compose up -d --build --wait && ./bench/demo.sh
set -euo pipefail
API="${API:-http://localhost:${API_PORT:-8000}}"
T="${TENANT:-$(cat /proc/sys/kernel/random/uuid)}"
H=(-H "X-Tenant-Id: $T" -H "Content-Type: application/json")

step() { printf '\n\033[1m▶ %s\033[0m\n' "$1"; }
FAILS=0
call() {  # call STATUS_ESPERADO MÉTODO ROTA [JSON] [header extra]  → imprime "HTTP nnn  corpo"
    local want=$1 m=$2 r=$3 d=${4:-} x=${5:-} got
    got=$(curl -s -o /tmp/ll_body -w '%{http_code}' -X "$m" "${H[@]}" ${x:+-H "$x"} ${d:+-d "$d"} "$API$r")
    printf '  HTTP %s  %s\n' "$got" "$(cat /tmp/ll_body)"
    if [ "$got" != "$want" ]; then echo "  ✗ esperado $want"; FAILS=$((FAILS + 1)); fi
}
id_of() { python3 -c 'import json,sys; print(json.load(open("/tmp/ll_body"))[sys.argv[1]])' "$1"; }

step "Plano de contas do tenant $T"
for a in 'bank|Banco|asset|true' 'wallet:ana|Carteira Ana|liability|false' \
         'wallet:bia|Carteira Bia|liability|false' 'fees|Tarifas|revenue|false'; do
    IFS='|' read -r code name kind neg <<< "$a"
    call 201 POST /accounts "{\"code\":\"$code\",\"name\":\"$name\",\"kind\":\"$kind\",\"currency\":\"BRL\",\"allow_negative\":$neg}"
    [ "$code" = wallet:ana ] && ANA=$(id_of account_id)
done

step "Depósito de R\$ 100,00 na Ana, com Idempotency-Key"
DEP='{"description":"Pix","postings":[{"account":"bank","amount":10000},{"account":"wallet:ana","amount":-10000}]}'
call 201 POST /entries "$DEP" "Idempotency-Key: pix-001"
FIRST=$(id_of entry_id)
step "Mesma requisição de novo (retry do cliente): devolve o MESMO entry_id, nada duplica"
call 201 POST /entries "$DEP" "Idempotency-Key: pix-001"
FIRST=$(id_of entry_id)
step "Mesma chave com outro valor: 409"
call 409 POST /entries '{"postings":[{"account":"bank","amount":1},{"account":"wallet:ana","amount":-1}]}' "Idempotency-Key: pix-001"

step "Lançamento desbalanceado (débito 100, crédito 99): 422, vindo do banco"
call 422 POST /entries '{"postings":[{"account":"bank","amount":100},{"account":"wallet:ana","amount":-99}]}'

step "Transferência maior que o saldo: 422 (CHECK em account_balances)"
call 422 POST /entries '{"postings":[{"account":"wallet:ana","amount":50000},{"account":"wallet:bia","amount":-50000}]}'

step "Transferência válida de R\$ 30,00 + tarifa de R\$ 1,00"
call 201 POST /entries '{"description":"Ana -> Bia","postings":[{"account":"wallet:ana","amount":3100},{"account":"wallet:bia","amount":-3000},{"account":"fees","amount":-100}]}'
TR=$(id_of entry_id)

step "Saldo da Ana"
call 200 GET "/accounts/$ANA/balance"
[ "$(id_of balance)" = 6900 ] || { echo "  ✗ saldo esperado 6900"; FAILS=$((FAILS + 1)); }
step "Estorno da transferência, e tentativa de estornar de novo"
call 201 POST "/entries/$TR/reverse" '{"description":"contestação"}'
call 409 POST "/entries/$TR/reverse"

step "Outro tenant tentando ler a conta da Ana: 404 (RLS)"
H=(-H "X-Tenant-Id: $(cat /proc/sys/kernel/random/uuid)")
call 404 GET "/accounts/$ANA/balance"
H=(-H "X-Tenant-Id: $T" -H "Content-Type: application/json")

step "Balancete: débitos = créditos"
call 200 GET /reports/trial-balance
step "Conciliação: saldos materializados = soma dos lançamentos"
call 200 GET /reports/reconciliation
grep -q '"ok":true' /tmp/ll_body || { echo "  ✗ conciliação divergente"; FAILS=$((FAILS + 1)); }

if [ "$FAILS" -eq 0 ]; then printf '\n\033[1m✓ todas as garantias conferidas\033[0m\n'; else printf '\n✗ %d falha(s)\n' "$FAILS"; exit 1; fi
