import { CheckError } from './check.mjs';

const { KEYCLOAK_URL, LIMIT_BURST } = process.env;
export const ALLOWED_AT_ONCE = Number(LIMIT_BURST) + 1;

/** Steps without a login in progress: Keycloak refuses them, but the gateway already counted them. */
export const LOGIN = { method: 'POST', path: 'authenticate' };
export const RECOVERY_REQUEST = { method: 'POST', path: 'reset-credentials' };
export const ANY_STEP = { method: 'GET', path: 'authenticate' };

export function accountStep({ method, path }, headers = {}) {
  return fetch(`${KEYCLOAK_URL}/realms/discstrike/login-actions/${path}`, {
    method,
    headers,
    body: method === 'POST' ? new URLSearchParams({ username: 'ninguem' }) : undefined,
    redirect: 'manual',
  });
}

/** How many requests pass before the first refusal, which is returned too. Stops at a small fixed number. */
export async function untilRefused(step, headers) {
  for (let accepted = 0; accepted <= ALLOWED_AT_ONCE; accepted++) {
    const response = await accountStep(step, headers);
    if (response.status === 429) return { accepted, response };
  }
  throw new CheckError('O gateway não limitou as requisições.');
}
