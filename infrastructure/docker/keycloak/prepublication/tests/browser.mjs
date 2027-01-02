import { createHash, randomBytes } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import { CheckError } from './check.mjs';

const PUBLIC_URL = process.env.KEYCLOAK_URL;
const GAME_URL = process.env.APP_BASE_URL;
// In an environment with a real HTTPS proxy, the public addresses are used as they are.
const HAS_PROXY = process.env.PUBLIC_HTTPS === 'true';
const INTERNAL_URLS = { [PUBLIC_URL]: 'http://keycloak:8080', [GAME_URL]: 'http://server:8080' };
const REALM_URL = `${PUBLIC_URL}/realms/discstrike`;
const CALLBACK = `${GAME_URL}/login/oauth2/code/keycloak`;
const CLIENT_ID = 'discstrike-server';
const MAX_REDIRECTS = 10;

const unescapeHtml = (text) => text.replaceAll('&amp;', '&');

/** Reaches the services through the HTTPS proxy, or as it would when there is none. */
function throughProxy(url, options = {}) {
  const { origin } = new URL(url);
  const internal = INTERNAL_URLS[origin];
  if (!internal) throw new CheckError('O teste foi levado a um endereço desconhecido.');
  return fetch(HAS_PROXY ? url : url.replace(origin, internal), {
    ...options,
    redirect: 'manual',
    headers: HAS_PROXY ? options.headers : { ...options.headers, 'X-Forwarded-Proto': 'https' },
    signal: AbortSignal.timeout(20_000),
  });
}

/** One isolated browser: own cookies, and redirects followed until a page or the application callback. */
export class Browser {
  #cookies = { [PUBLIC_URL]: new Map(), [GAME_URL]: new Map() };
  #insideGame = false;
  #verifier = randomBytes(32).toString('base64url');

  async openLogin() {
    const query = new URLSearchParams({
      client_id: CLIENT_ID,
      response_type: 'code',
      scope: 'openid email',
      redirect_uri: CALLBACK,
      state: randomBytes(16).toString('hex'),
      code_challenge: createHash('sha256').update(this.#verifier).digest('base64url'),
      code_challenge_method: 'S256',
    });
    return this.open(`${REALM_URL}/protocol/openid-connect/auth?${query}`);
  }

  async open(url, options = {}) {
    const statuses = [];
    let next = { url, options };
    while (statuses.length < MAX_REDIRECTS) {
      const response = await this.#request(next.url, next.options);
      statuses.push(response.status);
      const location = response.headers.get('location');
      if (!location) return { statuses, html: await response.text() };
      const target = new URL(location, next.url);
      if (!this.#insideGame && target.href.startsWith(CALLBACK)) {
        return { statuses, html: '', code: target.searchParams.get('code') };
      }
      next = { url: target.href, options: {} };
    }
    throw new CheckError('Redirecionamentos demais.');
  }

  follow(page, action) {
    const link = [...page.html.matchAll(/href="([^"]+)"/g)]
      .map(([, href]) => unescapeHtml(href))
      .find((href) => href.includes(`/login-actions/${action}?`));
    if (!link) throw new CheckError(`A página não tem o link ${action}.`);
    return this.open(new URL(link, PUBLIC_URL).href);
  }

  submit(page, formId, fields) {
    const url = formAction(page, formId);
    if (!url) throw new CheckError(`A página não tem o formulário ${formId}: ${pageId(page)}`);
    return this.open(url, { method: 'POST', body: new URLSearchParams(fields) });
  }

  async signIn(username, password) {
    return this.submit(await this.openLogin(), 'kc-form-login', { username, password });
  }

  /** The game starts the login and receives the code, instead of the test. */
  async openGameLogin() {
    this.#insideGame = true;
    return this.open(`${GAME_URL}/oauth2/authorization/keycloak`);
  }

  async signInToGame(username, password) {
    return this.submit(await this.openGameLogin(), 'kc-form-login', { username, password });
  }

  callGame(path, options) {
    return this.#request(`${GAME_URL}${path}`, options);
  }

  /** What the WebSocket handshake sends. */
  gameCookies() {
    return this.#cookieHeader(GAME_URL);
  }

  /** The form has no password: Keycloak asks for it after the e-mail is confirmed. */
  async register({ username, email }) {
    const page = await this.follow(await this.openLogin(), 'registration');
    return this.submit(page, 'kc-register-form', {
      username,
      email,
      firstName: 'Pessoa',
      lastName: 'Sintética',
    });
  }

  choosePassword(page, password) {
    return this.submit(page, 'kc-passwd-update-form', { 'password-new': password, 'password-confirm': password });
  }

  async requestRecovery(username) {
    const page = await this.follow(await this.openLogin(), 'reset-credentials');
    return this.submit(page, 'kc-reset-password-form', { username });
  }

  /** Redeems the code as the server would and returns the identity claims. */
  async claims(code) {
    const response = await throughProxy(`${REALM_URL}/protocol/openid-connect/token`, {
      method: 'POST',
      body: new URLSearchParams({
        grant_type: 'authorization_code',
        client_id: CLIENT_ID,
        client_secret: process.env.OIDC_CLIENT_SECRET,
        redirect_uri: CALLBACK,
        code_verifier: this.#verifier,
        code,
      }),
    });
    if (!response.ok) throw new CheckError(`O código de login foi recusado: ${response.status}`);
    const { id_token: token } = await response.json();
    return JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString());
  }

  async #request(url, options = {}) {
    const cookies = this.#cookies[new URL(url).origin];
    const Cookie = this.#cookieHeader(new URL(url).origin);
    const response = await throughProxy(url, { ...options, headers: { ...options.headers, Cookie } });
    this.#keepCookies(cookies, response);
    return response;
  }

  #cookieHeader(origin) {
    return [...(this.#cookies[origin] ?? [])].map(([name, value]) => `${name}=${value}`).join('; ');
  }

  #keepCookies(cookies, response) {
    for (const cookie of response.headers.getSetCookie()) {
      const [, name, value] = /^([^=]+)=([^;]*)/.exec(cookie);
      if (/;\s*max-age=0/i.test(cookie)) cookies.delete(name);
      else cookies.set(name, value);
    }
  }
}

export function formAction(page, formId) {
  const form = [...page.html.matchAll(/<form[^>]*>/g)].map(([tag]) => tag).find((tag) => tag.includes(`id="${formId}"`));
  return form && unescapeHtml(/action="([^"]+)"/.exec(form)[1]);
}

/** What a person can tell apart: statuses and page, without session identifiers or the text they typed. */
function observable(page, typed) {
  const html = page.html
    .replaceAll(typed, '<typed>')
    .replace(/((?:session_code|execution|tab_id|client_data|state|code_challenge|nonce)=)[^&"'\s]+/g, '$1*')
    .replace(/(checkAuthSession\(\s*)"[^"]*"/g, '$1"*"');
  return { statuses: page.statuses, code: page.code, html };
}

/** Each side is a page and the text typed to reach it. */
export function assertSamePage(actual, expected, message) {
  if (!isDeepStrictEqual(observable(...actual), observable(...expected))) throw new CheckError(message);
}

/** Keycloak's own name for the page, which does not depend on the language. */
export function pageId(page) {
  return /data-page-id="([^"]+)"/.exec(page.html)?.[1];
}
