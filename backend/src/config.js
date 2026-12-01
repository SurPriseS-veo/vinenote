import { join, resolve } from 'node:path';

export function positiveInteger(env, name, fallback, max) {
  const value = Number(env[name] || fallback);
  if (!Number.isSafeInteger(value) || value < 1 || value > max) throw new Error(`${name} invalide.`);
  return value;
}

/** Tout ce que l'instance conserve vit dans DATA_DIR ; en Docker, c'est le volume monté. */
export const dataDirectory = (env = process.env) => resolve(env.DATA_DIR || 'data');
export const databaseFile = (env = process.env) => join(dataDirectory(env), 'vinenote.db');
export const photosDirectory = (env = process.env) => join(dataDirectory(env), 'photos');
