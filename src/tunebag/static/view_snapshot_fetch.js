/**
 * Soft/hard refresh intake helpers for ViewSnapshotStore.
 * Internal — not a public seam. Does not fetch HTTP; adapters/later tickets wire that.
 */

/**
 * @param {(section: string, mode: 'soft'|'hard') => void} publish
 * @returns {{ requestRefresh: (section: string, mode: 'soft'|'hard') => void }}
 */
export function createRefreshIntake(publish) {
  return {
    /**
     * @param {string} section
     * @param {'soft'|'hard'} mode
     */
    requestRefresh(section, mode) {
      if (mode !== "soft" && mode !== "hard") {
        throw new TypeError(`refresh mode must be soft|hard, got ${mode}`);
      }
      publish(section, mode);
    },
  };
}
