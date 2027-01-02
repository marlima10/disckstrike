import { CheckError } from './check.mjs';

const KEYCLOAK = 'http://keycloak:8080';
const REALM = '/admin/realms/discstrike';
const HTTPS = { 'X-Forwarded-Proto': 'https' };

async function signIn() {
  const response = await fetch(`${KEYCLOAK}/realms/master/protocol/openid-connect/token`, {
    method: 'POST',
    headers: HTTPS,
    body: new URLSearchParams({
      grant_type: 'password',
      client_id: 'admin-cli',
      username: 'admin',
      password: process.env.KEYCLOAK_ADMIN_PASSWORD,
    }),
  });
  if (!response.ok) throw new CheckError(`O administrador de teste não entrou: ${response.status}`);
  return (await response.json()).access_token;
}

async function request(method, path, body) {
  const response = await fetch(`${KEYCLOAK}${path}`, {
    method,
    headers: { ...HTTPS, Authorization: `Bearer ${await signIn()}`, 'Content-Type': 'application/json' },
    body: body && JSON.stringify(body),
  });
  if (!response.ok) throw new CheckError(`O Keycloak recusou a preparação do teste: ${response.status}`);
  return response;
}

/** The public pages never create an account with a password and an unconfirmed e-mail. */
export async function createAccount({ username, email, password }, { emailVerified, enabled = true }) {
  await request('POST', `${REALM}/users`, {
    username,
    email,
    emailVerified,
    enabled,
    firstName: 'Pessoa',
    lastName: 'Sintética',
    credentials: [{ type: 'password', value: password, temporary: false }],
  });
}

/** Does what scripts/keycloak-invite.sh does; the staging tests use the script. */
export async function invite({ username, email }) {
  const created = await request('POST', `${REALM}/users`, {
    username,
    email,
    emailVerified: false,
    enabled: true,
    firstName: 'Pessoa',
    lastName: 'Sintética',
  });
  const id = created.headers.get('location').split('/').at(-1);
  await request('PUT', `${REALM}/users/${id}/execute-actions-email?client_id=discstrike-server`, [
    'VERIFY_EMAIL',
    'UPDATE_PASSWORD',
  ]);
}

/** Takes the realm back to how it was imported before it had these rules. */
export async function removeAccountRules() {
  await request('PUT', REALM, { passwordPolicy: '', registrationAllowed: true });
  await request('PUT', `${REALM}/clients/${(await gameClient()).id}`, { baseUrl: '' });
}

/** Everything in the realm and in the client of the game that the update must leave alone, SMTP included. */
export async function otherSettings() {
  const { passwordPolicy, registrationAllowed, ...realm } = await (await request('GET', REALM)).json();
  const { baseUrl, ...client } = await gameClient();
  return { realm, client };
}

async function gameClient() {
  const [client] = await (await request('GET', `${REALM}/clients?clientId=discstrike-server`)).json();
  return client;
}

/** Changes only the receiver, as the operator can; everything else stays as imported. */
export async function useMailServer(host, { implicitTls }) {
  const { smtpServer } = await (await request('GET', REALM)).json();
  await request('PUT', REALM, {
    eventsEnabled: true,
    smtpServer: { ...smtpServer, host, ssl: String(implicitTls), password: process.env.SMTP_PASSWORD },
  });
}

export async function failedRecoveryMails() {
  const events = await (await request('GET', `${REALM}/events?type=SEND_RESET_PASSWORD_ERROR`)).json();
  return events.filter(({ error }) => error === 'email_send_failed').length;
}
