import { randomUUID } from 'node:crypto';
import { setTimeout as sleep } from 'node:timers/promises';
import { Browser } from './browser.mjs';
import { CheckError } from './check.mjs';

const GAME_URL = process.env.APP_BASE_URL;
const SOCKET_URL = `${GAME_URL.replace(/^http/, 'ws')}/ws`;
const TIME_LIMIT_MS = 20_000;
const MAX_SIMULATION_SECONDS = 35;
// 125 mm from each player's own edge of the 2540 mm table.
const LAUNCH_X_MM = { LEFT: 125, RIGHT: 2415 };
const OTHER_SIDE = { LEFT: 'RIGHT', RIGHT: 'LEFT' };

/** One signed in player, using the API and the WebSocket as the interface does. */
export class Player {
  browser = new Browser();

  async signIn({ username, password }) {
    await this.browser.signInToGame(username, password);
    const me = await this.browser.callGame('/api/v1/auth/me');
    if (me.status !== 200) throw new CheckError('O jogo não abriu a sessão.');
    this.csrf = await this.read('/auth/csrf');
    return this;
  }

  async read(path) {
    const response = await this.browser.callGame(`/api/v1${path}`);
    if (!response.ok) throw new CheckError(`O jogo respondeu ${response.status} a uma leitura.`);
    return response.json();
  }

  async send(method, path, body = {}) {
    const response = await this.browser.callGame(`/api/v1${path}`, {
      method,
      headers: { [this.csrf.headerName]: this.csrf.token, 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    const text = await response.text();
    if (!response.ok) throw new CheckError(`O jogo recusou um comando: ${response.status}`);
    return text && JSON.parse(text);
  }

  /** Resolves with the first event of the match, after telling that the subscription was sent. */
  async listen(matchId, subscribed) {
    const socket = openSocket(this.browser.gameCookies(), GAME_URL);
    try {
      return await withLimit((resolve, reject) => {
        const send = (command, headers) => {
          const lines = Object.entries(headers).map(([name, value]) => `${name}:${value}`);
          socket.send(`${command}\n${lines.join('\n')}\n\n\0`);
        };
        socket.onerror = () => reject(new CheckError('O WebSocket não abriu.'));
        socket.onopen = () =>
          send('CONNECT', { 'accept-version': '1.2', host: 'play', [this.csrf.headerName]: this.csrf.token });
        socket.onmessage = ({ data }) => {
          if (data.startsWith('CONNECTED')) {
            send('SUBSCRIBE', { id: '0', destination: `/topic/matches/${matchId}/events` });
            subscribed();
          } else if (data.startsWith('MESSAGE')) {
            resolve(JSON.parse(data.slice(data.indexOf('\n\n') + 2, data.lastIndexOf('\0'))));
          } else if (data.startsWith('ERROR')) {
            reject(new CheckError('O servidor recusou a assinatura da partida.'));
          }
        };
      });
    } finally {
      socket.close();
    }
  }

  /** Whether the WebSocket accepts this session from a page of another origin. */
  async connectsFrom(origin) {
    const socket = openSocket(this.browser.gameCookies(), origin);
    try {
      return await withLimit((resolve) => {
        socket.onopen = () => resolve(true);
        socket.onerror = () => resolve(false);
      });
    } finally {
      socket.close();
    }
  }
}

function openSocket(cookies, origin) {
  return new WebSocket(SOCKET_URL, { protocols: ['v12.stomp'], headers: { Cookie: cookies, Origin: origin } });
}

function withLimit(run) {
  return new Promise((resolve, reject) => {
    const limit = setTimeout(() => reject(new CheckError('O WebSocket não respondeu a tempo.')), TIME_LIMIT_MS);
    limit.unref();
    run(resolve, reject);
  });
}

export async function startMatch(owner, guest) {
  const room = await owner.send('POST', '/rooms', { name: 'Sala sintetica', visibility: 'PUBLIC', mode: 'SINGLE' });
  await guest.send('POST', `/rooms/${room.id}/join`);
  for (const player of [owner, guest]) await player.send('PUT', `/rooms/${room.id}/ready`, { ready: true });
  return (await owner.send('POST', `/rooms/${room.id}/start`)).matchId;
}

/** The player with the turn launches; returns after the discs stop. */
export async function launch(matchId, owner, guest) {
  const { turnTeam, redSide, stateVersion } = await owner.read(`/matches/${matchId}`);
  // The owner of the room has the first seat, which plays red.
  const [player, side] = turnTeam === 'RED' ? [owner, redSide] : [guest, OTHER_SIDE[redSide]];
  const { shotId } = await player.send('POST', `/matches/${matchId}/shots`, {
    commandId: randomUUID(),
    expectedStateVersion: stateVersion,
    position: { xMm: LAUNCH_X_MM[side], yMm: 635 },
    angleDeg: 0,
    powerPct: 68.5,
    spinDegPerSec: 0,
  });
  for (let second = 0; second < MAX_SIMULATION_SECONDS; second++) {
    if ((await player.read(`/matches/${matchId}/shots/${shotId}`)).status === 'SETTLED') return;
    await sleep(1_000);
  }
  throw new CheckError('O lançamento não terminou.');
}

/** The official state and the events, without the clock of the server. */
export async function officialRecord(player, matchId) {
  const { serverTime, ...state } = await player.read(`/matches/${matchId}`);
  return { state, events: await player.read(`/matches/${matchId}/events?limit=100`) };
}
