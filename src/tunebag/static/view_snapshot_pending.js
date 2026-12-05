/**
 * Pending action overlay keyed by (section, entityId, verb).
 * Internal to ViewSnapshotStore — not a public seam.
 */

/**
 * @returns {{
 *   set: (section: string, entityId: string, verb: string, value: unknown) => void,
 *   drop: (section: string, entityId: string, verb: string) => void,
 *   clearSection: (section: string) => void,
 *   list: (section: string, entityId?: string) => Array<{entityId: string, verb: string, value: unknown}>,
 * }}
 */
export function createPendingOverlay() {
  /** @type {Map<string, unknown>} */
  const entries = new Map();

  function key(section, entityId, verb) {
    return `${section}\0${entityId}\0${verb}`;
  }

  function parseKey(k) {
    const [section, entityId, verb] = k.split("\0");
    return { section, entityId, verb };
  }

  return {
    set(section, entityId, verb, value) {
      entries.set(key(section, entityId, verb), value);
    },

    drop(section, entityId, verb) {
      entries.delete(key(section, entityId, verb));
    },

    clearSection(section) {
      for (const k of [...entries.keys()]) {
        if (parseKey(k).section === section) entries.delete(k);
      }
    },

    list(section, entityId) {
      /** @type {Array<{entityId: string, verb: string, value: unknown}>} */
      const out = [];
      for (const [k, value] of entries) {
        const parsed = parseKey(k);
        if (parsed.section !== section) continue;
        if (entityId != null && parsed.entityId !== entityId) continue;
        out.push({ entityId: parsed.entityId, verb: parsed.verb, value });
      }
      return out;
    },
  };
}
