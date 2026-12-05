/**
 * ViewSnapshotStore — companion subscribe/reconcile hub (CONTEXT glossary).
 * Public facade only; pending/fetch helpers are module internals.
 */

import { createRefreshIntake } from "./view_snapshot_fetch.js";
import { createPendingOverlay } from "./view_snapshot_pending.js";

/**
 * @returns {{
 *   requestRefresh: (section: string, mode: 'soft'|'hard') => void,
 *   subscribe: (section: string, listener: (event: unknown) => void, opts?: { entityId?: string }) => () => void,
 *   setPending: (section: string, entityId: string, verb: string, value: unknown) => void,
 *   dropPending: (section: string, entityId: string, verb: string) => void,
 *   applySection: (section: string, snapshot: unknown) => void,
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
   * @param {{ entityId?: string }} [opts]
   */
  function publishView(section, opts = {}) {
    /** @type {{ type: string, section: string, view: ReturnType<typeof getView>, entityId?: string }} */
    const event = {
      type: "view",
      section,
      view: getView(section, opts),
    };
    if (opts.entityId != null) event.entityId = opts.entityId;
    publish(section, event);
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
      publishView(section, { entityId });
    },

    /**
     * Drop one pending entry after a write failure.
     * @param {string} section
     * @param {string} entityId
     * @param {string} verb
     */
    dropPending(section, entityId, verb) {
      pending.drop(section, entityId, verb);
      publishView(section, { entityId });
    },

    /**
     * Replace confirmed snapshot for a section and clear that section's pending.
     * @param {string} section
     * @param {unknown} snapshot
     */
    applySection(section, snapshot) {
      confirmed.set(section, snapshot);
      pending.clearSection(section);
      publishView(section);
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
      publishView(section);
    },

    getView,
  };
}
