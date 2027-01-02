import assert from 'node:assert/strict';
import { createAccount, invite } from './admin.mjs';
import { Browser, assertSamePage, formAction, pageId } from './browser.mjs';
import { check } from './check.mjs';
import { INVITATION, RECOVERY, confirmEmail, linkSentTo, messagesTo, openInvitation } from './mailbox.mjs';
import { RECOVERED, UNCONFIRMED, UNKNOWN, UNVERIFIED } from './players.mjs';

const VERIFY_EMAIL_PAGE = 'login-login-verify-email';

check('o convite confirma o e-mail e cria a senha, uma única vez', async () => {
  await invite(RECOVERED);
  const early = await new Browser().signIn(RECOVERED.username, RECOVERED.password);
  assert.ok(!early.code, 'a conta entrou antes de aceitar o convite');

  const owner = new Browser();
  const accepted = await owner.choosePassword(await openInvitation(owner, RECOVERED), RECOVERED.password);
  assert.ok(accepted.html.includes(process.env.APP_BASE_URL), 'a página final não leva ao jogo');
  const reused = await new Browser().open(await linkSentTo(RECOVERED.email, INVITATION));
  assert.ok(!formAction(reused, 'kc-passwd-update-form'), 'o convite funcionou duas vezes');

  const browser = new Browser();
  const { code } = await browser.signIn(RECOVERED.username, RECOVERED.password);
  assert.ok(code, 'a conta confirmada não entrou');
  const claims = await browser.claims(code);
  assert.ok(claims.email === RECOVERED.email, 'o e-mail informado ao jogo é outro');
  assert.ok(claims.email_verified === true, 'o e-mail não foi informado como confirmado');
});

check('a senha certa não basta se o e-mail não foi confirmado', async () => {
  await createAccount(UNVERIFIED, { emailVerified: false });
  const signedIn = await new Browser().signIn(UNVERIFIED.username, UNVERIFIED.password);
  assert.ok(!signedIn.code, 'a conta sem e-mail confirmado entrou');
  assert.ok(pageId(signedIn) === VERIFY_EMAIL_PAGE, 'o login não pediu a confirmação do e-mail');

  await confirmEmail(new Browser(), UNVERIFIED);
  const confirmed = await new Browser().signIn(UNVERIFIED.username, UNVERIFIED.password);
  assert.ok(confirmed.code, 'a conta confirmada não entrou');
});

check('a recuperação responde igual para qualquer conta, existente ou não', async () => {
  await invite(UNCONFIRMED);
  const unknown = await new Browser().requestRecovery(UNKNOWN.email);
  assert.ok(unknown.statuses.at(-1) === 200, 'a página de recuperação não respondeu');

  const requests = {
    'usuário inexistente': UNKNOWN.username,
    'e-mail cadastrado': RECOVERED.email,
    'pedido repetido': RECOVERED.email,
    'usuário cadastrado': UNVERIFIED.username,
    'convite ainda não aceito': UNCONFIRMED.username,
  };
  for (const [situation, typed] of Object.entries(requests)) {
    const page = await new Browser().requestRecovery(typed);
    assertSamePage([page, typed], [unknown, UNKNOWN.email], `resposta diferente: ${situation}`);
  }
  assert.ok(await linkSentTo(RECOVERED.email, RECOVERY), 'a mensagem não chegou');
  assert.ok(await linkSentTo(UNVERIFIED.email, RECOVERY), 'a mensagem não chegou');
  assert.ok((await messagesTo(UNKNOWN.email)).length === 0, 'uma conta inexistente recebeu mensagem');
});

check('o link recebido troca a senha uma única vez', async () => {
  const link = await linkSentTo(RECOVERED.email, RECOVERY);
  const newPassword = `${RECOVERED.password}-nova`;
  const browser = new Browser();
  await browser.choosePassword(await browser.open(link), newPassword);

  const reused = await new Browser().open(link);
  assert.ok(!formAction(reused, 'kc-passwd-update-form'), 'o link funcionou duas vezes');

  const withNew = await new Browser().signIn(RECOVERED.username, newPassword);
  assert.ok(withNew.code, 'a senha nova não funcionou');
  const withOld = await new Browser().signIn(RECOVERED.username, RECOVERED.password);
  assert.ok(!withOld.code, 'a senha antiga continuou valendo');
});
