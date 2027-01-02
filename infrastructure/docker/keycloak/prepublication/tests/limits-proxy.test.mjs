// The gateway trusts the network of this client, which stands in for a proxy: scripts/staging-account-test.sh
import assert from 'node:assert/strict';
import { check } from './check.mjs';
import { ALLOWED_AT_ONCE, ANY_STEP, LOGIN, accountStep, untilRefused } from './limits.mjs';

const from = (...addresses) => ({ 'X-Forwarded-For': addresses.join(', ') });
const [FIRST, SECOND, THIRD] = ['203.0.113.1', '203.0.113.2', '203.0.113.3'];

check('atrás de um proxy confiável, cada cliente tem o próprio limite', async () => {
  const { accepted } = await untilRefused(LOGIN, from(FIRST));
  assert.ok(accepted === ALLOWED_AT_ONCE, `o limite aceitou ${accepted} requisições`);
  assert.ok((await accountStep(LOGIN, from(SECOND))).status !== 429, 'um cliente gastou o limite de outro');
});

check('só vale o endereço escrito pelo proxy, que é o último', async () => {
  assert.ok((await accountStep(LOGIN, from(SECOND, FIRST))).status === 429, 'um endereço inventado renovou o limite');
});

check('os outros passos da conta também têm limite', async () => {
  const { accepted } = await untilRefused(ANY_STEP, from(THIRD));
  assert.ok(accepted === ALLOWED_AT_ONCE, `o limite aceitou ${accepted} requisições`);
});
