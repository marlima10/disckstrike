import { setTimeout as sleep } from 'node:timers/promises';
import { CheckError } from './check.mjs';

export const RECOVERY = /senha/i;
const VERIFICATION = /verifi/i;
export const INVITATION = /atualize sua conta/i;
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

/** The links in the messages that already arrived, from the newest to the oldest. */
export async function linksSentTo(address, subject, server = DEFAULT_SERVER) {
  const matching = (await messagesTo(address, server)).filter((message) => subject.test(message.Subject));
  const messages = await Promise.all(matching.map(({ ID }) => get(server, `/message/${ID}`)));
  return messages.map(({ Text }) => /https:\/\/\S+/.exec(Text)[0]);
}

/** The link in the only message sent to this address whose subject matches. */
export async function linkSentTo(address, subject, server = DEFAULT_SERVER) {
  for (let attempt = 0; attempt < 20; attempt++) {
    const links = await linksSentTo(address, subject, server);
    if (links.length > 1) throw new CheckError(`Mais de uma mensagem para ${address}.`);
    if (links.length === 1) return links[0];
    await sleep(250);
  }
  throw new CheckError(`Nenhuma mensagem esperada para ${address}.`);
}

/** Opens the confirmation link and accepts it. */
export function confirmEmail(browser, { email }) {
  return openLink(browser, email, VERIFICATION);
}

/** Opens the invitation and accepts it, up to the page that asks for the first password. */
export function openInvitation(browser, { email }) {
  return openLink(browser, email, INVITATION);
}

async function openLink(browser, email, subject) {
  return acceptLink(browser, await linkSentTo(email, subject));
}

/** Keycloak asks before going on, because the browser is another one. */
export async function acceptLink(browser, link) {
  const page = await browser.open(link);
  const [, accept] = /href="([^"]*\/login-actions\/action-token[^"]*)"/.exec(page.html) ?? [];
  return accept ? browser.open(accept.replaceAll('&amp;', '&')) : page;
}
