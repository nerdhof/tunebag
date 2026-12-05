/**
 * ViewSnapshotStore — companion subscribe/reconcile hub (CONTEXT glossary).
 * Public facade only; pending/fetch helpers are module internals.
 */

import { createRefreshIntake } from "./view_snapshot_fetch.js";
import { createPendingOverlay } from "./view_snapshot_pending.js";

/**
 * @typedef {'pending' | 'replaceSoft' | 'replaceHard' | 'patch'} ViewCause
 * @typedef {'soft' | 'hard'} ApplyStrength
 *
 * @returns {{
 *   requestRefresh: (section: string, mode: 'soft'|'hard') => void,
 *   subscribe: (section: string, listener: (event: unknown) => void, opts?: { entityId?: string }) => () => void,
 *   setPending: (section: string, entityId: string, verb: string, value: unknown) => void,
 *   dropPending: (section: string, entityId: string, verb: string) => void,
 *   applySection: (section: string, snapshot: unknown, opts: { strength: ApplyStrength }) => void,
 *   patchSection: (section: string, patch: Record<string, unknown>) => void,
 *   getView: (section: string, opts?: { entityId?: string }) => { snapshot: unknown, pending: Array<{entityId: string, verb: string, value: unknown}> },
 * }}
 */
export function createViewSnapshotStore() {
  const pending = createPendingOverlay();
  /** @type {Map<string, unknown>} */
  const confirmed = new Map();
  /** @type {Map<string, Set<(event: unknown) => void>>} */
  const listeners = new Map();

  /**
   * @param {string} section
   * @param {{ entityId?: string }} [opts]
   */
  function getView(section, opts = {}) {
    return {
      snapshot: confirmed.has(section) ? confirmed.get(section) : null,
      pending: pending.list(section, opts.entityId),
    };
  }

  /**
   * @param {string} section
   * @param {unknown} event
   */
  function publish(section, event) {
    const set = listeners.get(section);
    if (!set) return;
    for (const listener of set) listener(event);
  }

  /**
   * @param {string} section
   * @param {{ cause: ViewCause, entityId?: string }} opts
   */
  function publishView(section, opts) {
    /** @type {{ type: string, cause: ViewCause, section: string, view: ReturnType<typeof getView>, entityId?: string }} */
    const event = {
      type: "view",
      cause: opts.cause,
      section,
      view: getView(section, opts),
    };
    if (opts.entityId != null) event.entityId = opts.entityId;
    publish(section, event);
  }

  /**
   * @param {unknown} strength
   * @returns {asserts strength is ApplyStrength}
   */
  function requireApplyStrength(strength) {
    if (strength !== "soft" && strength !== "hard") {
      throw new Error(
        'applySection requires { strength: "soft" | "hard" } (no silent default)',
      );
    }
  }

  const refresh = createRefreshIntake((section, mode) => {
    publish(section, { type: "refresh", section, mode });
  });

  return {
    /**
     * @param {string} section
     * @param {'soft'|'hard'} mode
     */
    requestRefresh(section, mode) {
      refresh.requestRefresh(section, mode);
    },

    /**
     * @param {string} section
     * @param {(event: unknown) => void} listener
     * @param {{ entityId?: string }} [opts]
     * @returns {() => void} unsubscribe
     */
    subscribe(section, listener, opts = {}) {
      if (!listeners.has(section)) listeners.set(section, new Set());
      /** @type {(event: unknown) => void} */
      const wrapped =
        opts.entityId == null
          ? listener
          : (event) => {
              if (!event || typeof event !== "object" || !("type" in event)) {
                return;
              }
              if (event.type === "refresh") {
                listener(event);
                return;
              }
              if (event.type !== "view") return;
              // Section-wide view events (no entityId) reach every entity subscriber.
              if (!("entityId" in event) || event.entityId == null) {
                listener(event);
                return;
              }
              if (event.entityId === opts.entityId) listener(event);
            };
      listeners.get(section).add(wrapped);
      return () => {
        listeners.get(section)?.delete(wrapped);
      };
    },

    /**
     * @param {string} section
     * @param {string} entityId
     * @param {string} verb
     * @param {unknown} value
     */
    setPending(section, entityId, verb, value) {
      pending.set(section, entityId, verb, value);
      publishView(section, { cause: "pending", entityId });
    },

    /**
     * Drop one pending entry after a write failure.
     * @param {string} section
     * @param {string} entityId
     * @param {string} verb
     */
    dropPending(section, entityId, verb) {
      pending.drop(section, entityId, verb);
      publishView(section, { cause: "pending", entityId });
    },

    /**
     * Replace confirmed snapshot for a section and clear that section's pending.
     * Strength is required: soft → replaceSoft, hard → replaceHard (no silent default).
     * @param {string} section
     * @param {unknown} snapshot
     * @param {{ strength: ApplyStrength }} opts
     */
    applySection(section, snapshot, opts) {
      requireApplyStrength(opts?.strength);
      confirmed.set(section, snapshot);
      pending.clearSection(section);
      publishView(section, {
        cause: opts.strength === "hard" ? "replaceHard" : "replaceSoft",
      });
    },

    /**
     * Merge a patch into the confirmed section snapshot. Does not clear pending.
     * Top-level keys of the section DTO are shallow-merged; nested values in the
     * patch replace the corresponding top-level field (callers pass the merged field).
     * @param {string} section
     * @param {Record<string, unknown>} patch
     */
    patchSection(section, patch) {
      const current = confirmed.get(section);
      const base =
        current && typeof current === "object" && !Array.isArray(current)
          ? /** @type {Record<string, unknown>} */ (current)
          : {};
      confirmed.set(section, { ...base, ...patch });
      publishView(section, { cause: "patch" });
    },

    getView,
  };
}
