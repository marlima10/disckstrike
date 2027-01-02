import assert from 'node:assert/strict';
import { setTimeout as sleep } from 'node:timers/promises';
import { invite } from './admin.mjs';
import { Browser, assertSamePage } from './browser.mjs';
import { check } from './check.mjs';
import { openInvitation } from './mailbox.mjs';
import { LOCKED, UNKNOWN, WRONG_PASSWORD } from './players.mjs';

const FAILURE_LIMIT = Number(process.env.LOGIN_FAILURE_LIMIT);
const LOCKOUT_SECONDS = Number(process.env.LOGIN_LOCKOUT_SECONDS);
// Failures less than one second apart trigger another Keycloak rule, which would hide the configured limit.
const BETWEEN_FAILURES_MS = 1_300;

async function acceptInvitation(player) {
  await invite(player);
  const browser = new Browser();
  await browser.choosePassword(await openInvitation(browser, player), player.password);
}

async function failLogins(player, times) {
  let page;
  for (let attempt = 0; attempt < times; attempt++) {
    page = await new Browser().signIn(player.username, WRONG_PASSWORD);
    assert.ok(!page.code, 'a senha errada foi aceita');
    await sleep(BETWEEN_FAILURES_MS);
  }
  return page;
}

check('o bloqueio começa no limite configurado, é temporário e não se revela', async () => {
  await acceptInvitation(LOCKED);

  await failLogins(LOCKED, FAILURE_LIMIT - 1);
  const beforeLimit = await new Browser().signIn(LOCKED.username, LOCKED.password);
  assert.ok(beforeLimit.code, 'a conta foi bloqueada antes do limite');

  const wrongPassword = await failLogins(LOCKED, FAILURE_LIMIT);
  const lockedAt = Date.now();
  const locked = await new Browser().signIn(LOCKED.username, LOCKED.password);
  assert.ok(!locked.code, 'a senha certa entrou durante o bloqueio');
  assertSamePage([locked, LOCKED.username], [wrongPassword, LOCKED.username], 'a página revelou o bloqueio');

  const unknown = await new Browser().signIn(UNKNOWN.username, WRONG_PASSWORD);
  assertSamePage([locked, LOCKED.username], [unknown, UNKNOWN.username], 'o bloqueio revelou a conta');

  await sleep(lockedAt + (LOCKOUT_SECONDS + 1) * 1_000 - Date.now());
  const afterLockout = await new Browser().signIn(LOCKED.username, LOCKED.password);
  assert.ok(afterLockout.code, 'a conta continuou bloqueada depois do prazo');
});
