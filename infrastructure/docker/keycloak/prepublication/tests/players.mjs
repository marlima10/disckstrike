const password = process.env.PLAYER_PASSWORD;
const player = (username) => ({ username, email: `${username}@players.example.test`, password });

export const RECOVERED = player('ana-teste');
export const LOCKED = player('bruno-teste');
export const UNVERIFIED = player('carla-teste');
export const UNCONFIRMED = player('dora-teste');
export const IMPLICIT_TLS = player('elis-teste');
export const NO_TLS = player('fabio-teste');
export const GAMER = player('gil-teste');
export const GAMER_UNVERIFIED = player('helena-teste');
export const UNKNOWN = player('ninguem');
export const WRONG_PASSWORD = 'senha-errada';

// The persistent staging keeps its data, so each run has its own accounts.
const stagingPlayer = (name) => player(`staging-${process.env.RUN_ID}-${name}`);
export const STAGING_PLAYERS = {
  owner: { ...stagingPlayer('a'), recoveredPassword: `${password}-nova` },
  guest: stagingPlayer('b'),
  locked: stagingPlayer('c'),
  unregistered: stagingPlayer('sem-conta'),
};
