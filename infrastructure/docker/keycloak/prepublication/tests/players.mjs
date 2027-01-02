const { PLAYER_PASSWORD: password, RUN } = process.env;
// A second run in the same environment needs other accounts.
const suffix = RUN ? `-${RUN}` : '';
const account = (username) => ({ username, email: `${username}@players.example.test`, password });
const player = (name) => account(name + suffix);

export const RECOVERED = player('ana-teste');
export const LOCKED = player('bruno-teste');
export const UNVERIFIED = player('carla-teste');
export const UNCONFIRMED = player('dora-teste');
export const IMPLICIT_TLS = player('elis-teste');
export const NO_TLS = player('fabio-teste');
export const GAMER = player('gil-teste');
export const GAMER_UNVERIFIED = player('helena-teste');
// Long enough to fail only because the password is the same.
export const LONG_NAME = player('iris-teste-nome-longo');
export const RECOVERING = player('joana-teste-nome-longo');
export const DISABLED = player('lucas-teste');
export const UNKNOWN = player('ninguem');
export const WRONG_PASSWORD = 'senha-errada';

// The persistent staging keeps its data, so each run has its own accounts.
const stagingPlayer = (name) => account(`staging-${process.env.RUN_ID}-${name}`);
export const STAGING_PLAYERS = {
  owner: { ...stagingPlayer('a'), recoveredPassword: `${password}-nova` },
  guest: stagingPlayer('b'),
  locked: stagingPlayer('c'),
  limited: stagingPlayer('d'),
  invitedTwice: stagingPlayer('e'),
  unregistered: stagingPlayer('sem-conta'),
};
