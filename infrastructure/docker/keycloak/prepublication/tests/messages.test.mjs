import assert from 'node:assert/strict';
import { createAccount } from './admin.mjs';
import { Browser, formAction } from './browser.mjs';
import { check } from './check.mjs';
import { DISABLED, WRONG_PASSWORD } from './players.mjs';

check('o cadastro público está fechado', async () => {
  const browser = new Browser();
  const login = await browser.openLogin();
  assert.ok(!login.html.includes('/login-actions/registration'), 'a página de login oferece o cadastro');
  const reached = await browser.openRegistration(login);
  assert.ok(!formAction(reached, 'kc-register-form'), 'o cadastro abriu pelo endereço direto');
  assert.ok(reached.html.includes('Cadastro não é permitido'), 'o cadastro não foi recusado');
});

check('uma conta desativada mostra a mensagem de senha errada', async () => {
  await createAccount(DISABLED, { emailVerified: true, enabled: false });
  const page = await new Browser().signIn(DISABLED.username, WRONG_PASSWORD);
  assert.ok(page.html.includes('Nome de usuário ou senha inválida.'), 'a mensagem de senha errada não apareceu');
  assert.ok(!/desativada/i.test(page.html), 'a página diz que a conta está desativada');
});
