// Runs against a copy restored from the backups, after staging.test.mjs: scripts/staging-local-check.sh
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { isDeepStrictEqual } from 'node:util';
import { check } from './check.mjs';
import { Player, officialRecord } from './game.mjs';
import { STAGING_PLAYERS } from './players.mjs';

const { owner, guest } = STAGING_PLAYERS;

check('as contas restauradas entram e encontram a mesma partida', async () => {
  const { matchId, ...before } = JSON.parse(await readFile(process.env.RECORD_FILE, 'utf8'));
  for (const account of [{ ...owner, password: owner.recoveredPassword }, guest]) {
    const player = await new Player().signIn(account);
    assert.ok(isDeepStrictEqual(await officialRecord(player, matchId), before), 'a partida restaurada é diferente');
  }
});
