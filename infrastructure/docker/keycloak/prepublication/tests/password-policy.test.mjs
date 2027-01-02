import assert from 'node:assert/strict';
import { createAccount, invite } from './admin.mjs';
import { Browser, pageId } from './browser.mjs';
import { check } from './check.mjs';
import { RECOVERY, linkSentTo, openInvitation } from './mailbox.mjs';
import { LONG_NAME, RECOVERING } from './players.mjs';

const CHOOSE_PASSWORD_PAGE = 'login-login-update-password';
const SHORTEST_ACCEPTED = 'caneca-verde-07';

/** Each one is refused with its reason, and the same form asks for another password. */
async function assertRefusals(browser, page, { username, email }) {
  const refusals = [
    [SHORTEST_ACCEPTED.slice(0, -1), /tamanho mínimo 15/],
    ['a1'.repeat(65), /tamanho máximo 128/],
    [username, /igual ao nome de usuário/],
    [email, /igual ao email/],
    ['senhasenhasenha', /não é permitida/],
    ['LoopArenaLoopArena', /não é permitida/],
  ];
  let current = page;
  for (const [password, reason] of refusals) {
    current = await browser.choosePassword(current, password);
    assert.ok(pageId(current) === CHOOSE_PASSWORD_PAGE, `a senha proibida foi aceita: ${reason}`);
    assert.ok(reason.test(current.html), `a página não explica a recusa: ${reason}`);
  }
  return current;
}

async function assertSignsIn({ username }, password) {
  const { code } = await new Browser().signIn(username, password);
  assert.ok(code, 'a senha aceita não entrou');
}

check('o convite só aceita uma senha que segue a política', async () => {
  await invite(LONG_NAME);
  const browser = new Browser();
  const page = await assertRefusals(browser, await openInvitation(browser, LONG_NAME), LONG_NAME);
  await browser.choosePassword(page, SHORTEST_ACCEPTED);
  await assertSignsIn(LONG_NAME, SHORTEST_ACCEPTED);
});

check('a recuperação aplica a mesma política, sem exigir tipos de caractere', async () => {
  await createAccount(RECOVERING, { emailVerified: true });
  await new Browser().requestRecovery(RECOVERING.email);
  const browser = new Browser();
  const page = await assertRefusals(browser, await browser.open(await linkSentTo(RECOVERING.email, RECOVERY)), RECOVERING);
  const phrase = 'três canecas não são iguais';
  await browser.choosePassword(page, phrase);
  await assertSignsIn(RECOVERING, phrase);
});
