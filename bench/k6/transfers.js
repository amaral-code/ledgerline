// Carga mista na API: 80% transferências entre carteiras, 20% consultas de saldo.
// Thresholds = SLO do projeto; k6 sai com código != 0 se forem violados.
//
//   k6 run -e BASE_URL=http://localhost:8000 bench/k6/transfers.js
import http from 'k6/http';
import { check } from 'k6';

// uuid v4 local (sem dependência remota; Math.random basta para chaves de teste)
const uuidv4 = () => 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
  const r = (Math.random() * 16) | 0;
  return (c === 'x' ? r : (r & 0x3) | 0x8).toString(16);
});

const BASE = __ENV.BASE_URL || 'http://localhost:8000';
const WALLETS = Number(__ENV.WALLETS || 200);

export const options = {
  scenarios: {
    mixed: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE || 300), timeUnit: '1s',
      duration: __ENV.DURATION || '60s',
      preAllocatedVUs: 50, maxVUs: 200,
    },
  },
  summaryTrendStats: ['avg', 'med', 'p(95)', 'p(99)', 'max'],
  thresholds: {
    'http_req_failed{kind:transfer}': ['rate<0.01'],
    'http_req_duration{kind:transfer}': ['p(99)<150'],
    'http_req_duration{kind:balance}': ['p(99)<50'],
  },
};

const json = (tenant, extra = {}) => ({
  headers: { 'Content-Type': 'application/json', 'X-Tenant-Id': tenant, ...extra },
});

export function setup() {
  const tenant = uuidv4();
  const open = (code, kind, neg) => {
    const r = http.post(`${BASE}/accounts`, JSON.stringify({
      code, name: code, kind, currency: 'BRL', allow_negative: neg,
    }), json(tenant));
    if (r.status !== 201) throw new Error(`open ${code}: ${r.status} ${r.body}`);
    return r.json('account_id');
  };
  open('bank', 'asset', true);
  const ids = [];
  for (let i = 0; i < WALLETS; i++) {
    ids.push(open(`w:${i}`, 'liability', false));
    http.post(`${BASE}/entries`, JSON.stringify({
      description: 'funding',
      postings: [{ account: 'bank', amount: 1e9 }, { account: `w:${i}`, amount: -1e9 }],
    }), json(tenant));
  }
  return { tenant, ids };
}

export default function ({ tenant, ids }) {
  if (Math.random() < 0.8) {
    const a = Math.floor(Math.random() * WALLETS);
    let b = Math.floor(Math.random() * (WALLETS - 1));
    if (b >= a) b++;
    const amount = 1 + Math.floor(Math.random() * 10000);
    const r = http.post(`${BASE}/entries`, JSON.stringify({
      description: 'transfer',
      postings: [{ account: `w:${a}`, amount }, { account: `w:${b}`, amount: -amount }],
    }), Object.assign(json(tenant, { 'Idempotency-Key': uuidv4() }), { tags: { kind: 'transfer' } }));
    check(r, { 'transfer 201': (x) => x.status === 201 });
  } else {
    const id = ids[Math.floor(Math.random() * ids.length)];
    const r = http.get(`${BASE}/accounts/${id}/balance`, Object.assign(json(tenant), { tags: { kind: 'balance' } }));
    check(r, { 'balance 200': (x) => x.status === 200 });
  }
}
