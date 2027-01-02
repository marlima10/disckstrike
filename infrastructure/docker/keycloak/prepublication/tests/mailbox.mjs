import { setTimeout as sleep } from 'node:timers/promises';
import { CheckError } from './check.mjs';

export const RECOVERY = /senha/i;
const VERIFICATION = /verifi/i;
const DEFAULT_SERVER = 'mailpit';
// Only the persistent staging has a mailbox with an address and a password.
const { MAILBOX_URL, MAILBOX_LOGIN } = process.env;
const HEADERS = MAILBOX_LOGIN ? { Authorization: `Basic ${Buffer.from(MAILBOX_LOGIN).toString('base64')}` } : {};

async function get(server, path) {
  const response = await fetch(`${MAILBOX_URL ?? `http://${server}:8025`}/api/v1${path}`, {
    headers: HEADERS,
    signal: AbortSignal.timeout(5_000),
  });
  if (!response.ok) throw new CheckError(`O receptor de e-mail respondeu ${response.status}.`);
  return response.json();
}

export async function messagesTo(address, server = DEFAULT_SERVER) {
  const { messages } = await get(server, `/search?query=${encodeURIComponent(`to:"${address}"`)}`);
  return messages;
}

/** The link in the only message sent to this address whose subject matches. */
export async function linkSentTo(address, subject, server = DEFAULT_SERVER) {
  for (let attempt = 0; attempt < 20; attempt++) {
    const matching = (await messagesTo(address, server)).filter((message) => subject.test(message.Subject));
    if (matching.length > 1) throw new CheckError(`Mais de uma mensagem para ${address}.`);
    if (matching.length === 1) {
      const { Text } = await get(server, `/message/${matching[0].ID}`);
      return /https:\/\/\S+/.exec(Text)[0];
    }
    await sleep(250);
  }
  throw new CheckError(`Nenhuma mensagem esperada para ${address}.`);
}

/** Opens the confirmation link and accepts it, as Keycloak asks when the browser is another one. */
export async function confirmEmail(browser, { email }) {
  const page = await browser.open(await linkSentTo(email, VERIFICATION));
  const [, accept] = /href="([^"]*\/login-actions\/action-token[^"]*)"/.exec(page.html) ?? [];
  return accept ? browser.open(accept.replaceAll('&amp;', '&')) : page;
}
