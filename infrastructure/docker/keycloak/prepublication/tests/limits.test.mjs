// The gateway has low limits here, so a few requests are enough: scripts/staging-account-test.sh
import assert from 'node:assert/strict';
import { Browser } from './browser.mjs';
import { check } from './check.mjs';
import { Player } from './game.mjs';
import { ALLOWED_AT_ONCE, LOGIN, RECOVERY_REQUEST, accountStep, untilRefused } from './limits.mjs';
import { openInvitation } from './mailbox.mjs';
import { STAGING_PLAYERS } from './players.mjs';

const { KEYCLOAK_URL, APP_BASE_URL } = process.env;
const REALM_URL = `${KEYCLOAK_URL}/realms/discstrike`;
const { limited } = STAGING_PLAYERS;
let player;

check('aceitar o convite e entrar cabem no limite', async () => {
  const reader = new Browser();
  await reader.choosePassword(await openInvitation(reader, limited), limited.password);
  player = await new Player().signIn(limited);
});

check('o login e os pedidos de e-mail têm limites separados, com uma resposta que não fala de contas', async () => {
  // The login above already used one request.
  for (const [step, used] of [[LOGIN, 1], [RECOVERY_REQUEST, 0]]) {
    const { accepted, response } = await untilRefused(step);
    assert.ok(accepted === ALLOWED_AT_ONCE - used, `o limite aceitou ${accepted} requisições`);
    assert.ok(response.headers.get('retry-after') === '60', 'a resposta não diz quando tentar de novo');
    assert.ok(response.headers.get('cache-control') === 'no-store', 'a resposta pode ficar em cache');
    const text = await response.text();
    assert.ok(text.includes('Muitas tentativas'), 'a página não explica o limite');
    assert.ok(!/conta|usuário|senha|e-?mail/i.test(text), 'a página fala da conta');
  }
});

check('um endereço inventado pelo cliente não renova o limite', async () => {
  for (const name of ['X-Forwarded-For', 'X-Real-IP', 'Forwarded']) {
    const value = name === 'Forwarded' ? 'for=203.0.113.9' : '203.0.113.9';
    assert.ok((await accountStep(LOGIN, { [name]: value })).status === 429, `${name} renovou o limite`);
  }
});

check('quem está no limite continua jogando e o login continua de pé', async () => {
  assert.ok((await player.browser.callGame('/api/v1/auth/me')).status === 200, 'a API parou');
  assert.ok(await player.connectsFrom(APP_BASE_URL), 'o WebSocket parou');

  const token = { method: 'POST', body: new URLSearchParams({ grant_type: 'client_credentials' }) };
  const paths = { '.well-known/openid-configuration': {}, 'protocol/openid-connect/certs': {}, 'protocol/openid-connect/token': token };
  for (const [path, options] of Object.entries(paths)) {
    for (let request = 0; request <= ALLOWED_AT_ONCE; request++) {
      assert.ok((await fetch(`${REALM_URL}/${path}`, options)).status !== 429, `o gateway limitou ${path}`);
    }
  }
  for (let request = 0; request <= ALLOWED_AT_ONCE; request++) {
    const callback = await fetch(`${APP_BASE_URL}/login/oauth2/code/keycloak?code=x&state=x`, { redirect: 'manual' });
    assert.ok(callback.status === 302, 'o retorno do login foi limitado');
  }
  const { csrf, browser } = player;
  const logout = await browser.callGame('/api/v1/auth/logout', { method: 'POST', headers: { [csrf.headerName]: csrf.token } });
  assert.ok(logout.status === 204, 'o logout foi recusado');
});
