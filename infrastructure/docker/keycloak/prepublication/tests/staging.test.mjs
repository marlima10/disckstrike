// Runs against the persistent staging, through its HTTPS gateway: scripts/staging-local-check.sh
import assert from 'node:assert/strict';
import { writeFile } from 'node:fs/promises';
import { setTimeout as sleep } from 'node:timers/promises';
import { Browser, assertSamePage, formAction, pageId } from './browser.mjs';
import { check } from './check.mjs';
import { Player, launch, officialRecord, startMatch } from './game.mjs';
import { RECOVERY, confirmEmail, linkSentTo } from './mailbox.mjs';
import { STAGING_PLAYERS, WRONG_PASSWORD } from './players.mjs';

const { KEYCLOAK_URL, APP_BASE_URL, RECORD_FILE } = process.env;
const FAILURE_LIMIT = Number(process.env.LOGIN_FAILURE_LIMIT);
const LOCKOUT_SECONDS = Number(process.env.LOGIN_LOCKOUT_SECONDS);
// Failures less than one second apart trigger another Keycloak rule, which would hide the configured limit.
const BETWEEN_FAILURES_MS = 1_300;
const { owner, guest, locked, unregistered } = STAGING_PLAYERS;
const ME = '/api/v1/auth/me';

async function signUp(player) {
  const browser = new Browser();
  const page = await browser.register(player);
  assert.ok(pageId(page) === 'login-login-verify-email', 'o cadastro não pediu a confirmação do e-mail');
  const reader = new Browser();
  await reader.choosePassword(await confirmEmail(reader, player), player.password);
}

check('o gateway ignora os cabeçalhos de proxy enviados pelo cliente', async () => {
  const forged = {
    Forwarded: 'host=forged.test;proto=http',
    'X-Forwarded-For': '203.0.113.9',
    'X-Forwarded-Host': 'forged.test',
    'X-Forwarded-Port': '1',
    'X-Forwarded-Prefix': '/forged',
    'X-Forwarded-Proto': 'http',
  };
  const url = `${KEYCLOAK_URL}/realms/discstrike/.well-known/openid-configuration`;
  const [normal, answer] = [await fetch(url), await fetch(url, { headers: forged })];
  assert.ok(answer.status === 200, 'o Keycloak recusou o pedido');
  const text = await answer.text();
  assert.ok(text === (await normal.text()), 'os cabeçalhos mudaram os endereços do Keycloak');
  assert.ok(JSON.parse(text).issuer === `${KEYCLOAK_URL}/realms/discstrike`, 'o emissor não é o endereço público');

  const login = await fetch(`${APP_BASE_URL}/oauth2/authorization/keycloak`, { headers: forged, redirect: 'manual' });
  const target = new URL(login.headers.get('location'));
  assert.ok(target.origin === KEYCLOAK_URL, 'o login leva a outro endereço');
  const callback = `${APP_BASE_URL}/login/oauth2/code/keycloak`;
  assert.ok(target.searchParams.get('redirect_uri') === callback, 'o retorno do login é outro endereço');
});

check('o cookie de sessão é Secure, HttpOnly e SameSite=Lax', async () => {
  const response = await fetch(`${APP_BASE_URL}/oauth2/authorization/keycloak`, { redirect: 'manual' });
  const cookie = response.headers.getSetCookie().find((value) => value.startsWith('DISCSTRIKE_SESSION='));
  assert.ok(cookie, 'o login não criou o cookie de sessão');
  for (const attribute of [/;\s*secure/i, /;\s*httponly/i, /;\s*samesite=lax/i]) {
    assert.ok(attribute.test(cookie), `falta um atributo no cookie: ${attribute.source}`);
  }
});

check('uma conta nova só entra no jogo depois de confirmar o e-mail', async () => {
  const unconfirmed = new Browser();
  const page = await unconfirmed.follow(await unconfirmed.openGameLogin(), 'registration');
  const registered = await unconfirmed.submit(page, 'kc-register-form', {
    username: owner.username,
    email: owner.email,
    firstName: 'Pessoa',
    lastName: 'Sintética',
  });
  assert.ok(pageId(registered) === 'login-login-verify-email', 'o cadastro não pediu a confirmação do e-mail');
  assert.ok((await unconfirmed.callGame(ME)).status === 401, 'o jogo abriu a sessão sem a confirmação');

  const reader = new Browser();
  await reader.choosePassword(await confirmEmail(reader, owner), owner.password);
  const player = await new Player().signIn(owner);
  assert.ok((await player.read('/auth/me')).displayName === owner.username, 'o jogo abriu a sessão de outro jogador');
});

check('sair do jogo encerra também a sessão do provedor de identidade', async () => {
  const { browser, csrf } = await new Player().signIn(owner);
  const logout = await browser.callGame('/api/v1/auth/logout', {
    method: 'POST',
    headers: { [csrf.headerName]: csrf.token },
  });
  assert.ok(logout.status === 204, 'o logout foi recusado');
  assert.ok((await browser.callGame(ME)).status === 401, 'a sessão do jogo continuou aberta');
  assert.ok(pageId(await browser.openGameLogin()) === 'login-login', 'a sessão do Keycloak continuou aberta');
});

check('a recuperação troca a senha uma única vez, com a mesma mensagem para um endereço sem conta', async () => {
  const answer = await new Browser().requestRecovery(owner.email);
  const withoutAccount = await new Browser().requestRecovery(unregistered.email);
  assertSamePage([answer, owner.email], [withoutAccount, unregistered.email], 'a mensagem da recuperação é diferente');

  const link = await linkSentTo(owner.email, RECOVERY);
  const browser = new Browser();
  await browser.choosePassword(await browser.open(link), owner.recoveredPassword);
  assert.ok(!formAction(await new Browser().open(link), 'kc-passwd-update-form'), 'o link funcionou duas vezes');

  const withOld = new Browser();
  await withOld.signInToGame(owner.username, owner.password);
  assert.ok((await withOld.callGame(ME)).status === 401, 'a senha antiga continuou valendo');
  await new Player().signIn({ ...owner, password: owner.recoveredPassword });
});

check('o bloqueio por tentativas é temporário e mostra a mensagem de senha errada', async () => {
  await signUp(locked);
  let wrongPassword;
  for (let attempt = 0; attempt < FAILURE_LIMIT; attempt++) {
    wrongPassword = await new Browser().signInToGame(locked.username, WRONG_PASSWORD);
    await sleep(BETWEEN_FAILURES_MS);
  }
  const lockedAt = Date.now();
  const browser = new Browser();
  const refused = await browser.signInToGame(locked.username, locked.password);
  assert.ok((await browser.callGame(ME)).status === 401, 'a senha certa entrou durante o bloqueio');
  assertSamePage([refused, locked.username], [wrongPassword, locked.username], 'a página revelou o bloqueio');

  await sleep(lockedAt + (LOCKOUT_SECONDS + 1) * 1_000 - Date.now());
  await new Player().signIn(locked);
});

check('duas contas jogam uma partida e recebem os eventos por WebSocket seguro', async () => {
  await signUp(guest);
  const first = await new Player().signIn({ ...owner, password: owner.recoveredPassword });
  const second = await new Player().signIn(guest);
  const matchId = await startMatch(first, second);

  assert.ok(!(await second.connectsFrom('https://forged.test')), 'o WebSocket aceitou outra origem');
  let received;
  await new Promise((subscribed, failed) => {
    received = second.listen(matchId, subscribed);
    received.catch(failed);
  });
  await launch(matchId, first, second);
  assert.ok((await received).type, 'o evento recebido não tem tipo');
  await second.send('POST', `/matches/${matchId}/resign`);

  const record = await officialRecord(first, matchId);
  assert.ok(record.events.items.length > 0, 'a partida não guardou eventos');
  await writeFile(RECORD_FILE, JSON.stringify({ matchId, ...record }));
});
