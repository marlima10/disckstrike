// Prints only a hash, because the settings include the secret of the client.
import { createHash } from 'node:crypto';
import { otherSettings } from './admin.mjs';

const sorted = (key, value) => {
  if (Array.isArray(value)) return value.toSorted((a, b) => (JSON.stringify(a) < JSON.stringify(b) ? -1 : 1));
  if (value === null || typeof value !== 'object') return value;
  return Object.fromEntries(Object.entries(value).toSorted(([a], [b]) => (a < b ? -1 : 1)));
};

console.log(createHash('sha256').update(JSON.stringify(await otherSettings(), sorted)).digest('hex'));
