import { ApiError } from './validation.js';

/** Compteur en mémoire par clé et par fenêtre de temps (une seule réplique du serveur). */
export class RateLimiter {
  constructor(limit = 120, windowMs = 60000, maxEntries = 10000) {
    this.limit = limit;
    this.windowMs = windowMs;
    this.maxEntries = maxEntries;
    this.entries = new Map();
  }

  take(key, now = Date.now()) {
    let entry = this.entries.get(key);
    if (!entry || entry.until <= now) {
      if (this.entries.size >= this.maxEntries) {
        for (const [id, value] of this.entries) if (value.until <= now) this.entries.delete(id);
        if (this.entries.size >= this.maxEntries) throw new ApiError(429, 'Serveur occupé, réessayez plus tard.');
      }
      entry = { count: 0, until: now + this.windowMs };
      this.entries.set(key, entry);
    }
    if (++entry.count > this.limit) throw new ApiError(429, 'Trop de requêtes, réessayez dans une minute.');
  }

  /** Vrai quand la clé a épuisé sa fenêtre, sans rien compter. */
  blocked(key, now = Date.now()) {
    const entry = this.entries.get(key);
    return Boolean(entry) && entry.until > now && entry.count >= this.limit;
  }
}
