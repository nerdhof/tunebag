import assert from "node:assert/strict";
import { test } from "node:test";
import { createViewSnapshotStore } from "../../src/tunebag/static/view_snapshot_store.js";

function pendingEntries(view) {
  return view.pending
    .map(({ entityId, verb, value }) => [entityId, verb, value])
    .sort((a, b) => `${a[0]}:${a[1]}`.localeCompare(`${b[0]}:${b[1]}`));
}

test("pending keys isolate verbs on the same entity", () => {
  const store = createViewSnapshotStore();
  store.setPending("mixes", "mix-1", "rate", 5);
  store.setPending("mixes", "mix-1", "reject", true);

  assert.deepEqual(pendingEntries(store.getView("mixes")), [
    ["mix-1", "rate", 5],
    ["mix-1", "reject", true],
  ]);
});

test("applying a confirmed section snapshot clears that section's pending", () => {
  const store = createViewSnapshotStore();
  store.setPending("mixes", "mix-1", "rate", 5);
  store.setPending("playlog", "mix-1", "rate", 4);

  store.applySection("mixes", { mixes: [{ id: "mix-1", rating: 5 }] }, {
    strength: "soft",
  });

  assert.deepEqual(store.getView("mixes").snapshot, {
    mixes: [{ id: "mix-1", rating: 5 }],
  });
  assert.deepEqual(pendingEntries(store.getView("mixes")), []);
  assert.deepEqual(pendingEntries(store.getView("playlog")), [
    ["mix-1", "rate", 4],
  ]);
});

test("write failure drops only that pending entry", () => {
  const store = createViewSnapshotStore();
  store.setPending("mixes", "mix-1", "rate", 5);
  store.setPending("mixes", "mix-1", "reject", true);

  store.dropPending("mixes", "mix-1", "rate");

  assert.deepEqual(pendingEntries(store.getView("mixes")), [
    ["mix-1", "reject", true],
  ]);
});

test("soft vs hard refresh intake signals mode to section subscribers", () => {
  const store = createViewSnapshotStore();
  /** @type {Array<{type: string, mode?: string}>} */
  const events = [];
  store.subscribe("mixes", (event) => events.push(event));
  store.subscribe("playlog", (event) => events.push(event));

  store.requestRefresh("mixes", "soft");
  store.requestRefresh("mixes", "hard");

  assert.deepEqual(events, [
    { type: "refresh", section: "mixes", mode: "soft" },
    { type: "refresh", section: "mixes", mode: "hard" },
  ]);
});

test("section patch merges into confirmed without clearing pending", () => {
  const store = createViewSnapshotStore();
  store.applySection(
    "cache",
    {
      metered: true,
      items: [{ id: "mix-1", progress: 0.1 }],
    },
    { strength: "soft" },
  );
  store.setPending("cache", "mix-1", "fill", true);

  store.patchSection("cache", {
    items: [{ id: "mix-1", progress: 0.7 }],
  });

  assert.deepEqual(store.getView("cache").snapshot, {
    metered: true,
    items: [{ id: "mix-1", progress: 0.7 }],
  });
  assert.deepEqual(pendingEntries(store.getView("cache")), [
    ["mix-1", "fill", true],
  ]);
});

test("section replace overwrites confirmed and clears pending", () => {
  const store = createViewSnapshotStore();
  store.applySection(
    "cache",
    {
      metered: true,
      items: [{ id: "mix-1", progress: 0.1 }],
    },
    { strength: "soft" },
  );
  store.setPending("cache", "mix-1", "fill", true);

  store.applySection(
    "cache",
    {
      metered: false,
      items: [{ id: "mix-1", progress: 1 }],
    },
    { strength: "hard" },
  );

  assert.deepEqual(store.getView("cache").snapshot, {
    metered: false,
    items: [{ id: "mix-1", progress: 1 }],
  });
  assert.deepEqual(pendingEntries(store.getView("cache")), []);
});

test("subscribe can filter by optional entity key", () => {
  const store = createViewSnapshotStore();
  /** @type {string[]} */
  const seen = [];
  store.subscribe("mixes", (event) => {
    if (event.type === "view") seen.push(`all:${event.entityId ?? "*"}`);
  });
  store.subscribe(
    "mixes",
    (event) => {
      if (event.type !== "view") return;
      seen.push(`one:${event.entityId ?? "*"}`);
      if (event.entityId === "mix-1") {
        assert.deepEqual(pendingEntries(event.view), [["mix-1", "rate", 5]]);
      }
    },
    { entityId: "mix-1" },
  );

  store.setPending("mixes", "mix-2", "rate", 3);
  store.setPending("mixes", "mix-1", "rate", 5);
  store.applySection("mixes", { mixes: [] }, { strength: "soft" });

  assert.deepEqual(seen, [
    "all:mix-2",
    "all:mix-1",
    "one:mix-1",
    "all:*",
    "one:*",
  ]);
});

test("applySection requires soft or hard strength with no silent default", () => {
  const store = createViewSnapshotStore();
  assert.throws(
    () => store.applySection("mixes", { mixes: [] }),
    /strength/,
  );
  assert.throws(
    () => store.applySection("mixes", { mixes: [] }, {}),
    /strength/,
  );
  assert.throws(
    () => store.applySection("mixes", { mixes: [] }, { strength: "maybe" }),
    /strength/,
  );
});

test("view events publish typed causes for pending replaceSoft replaceHard and patch", () => {
  const store = createViewSnapshotStore();
  /** @type {Array<{type: string, cause?: string, entityId?: string}>} */
  const events = [];
  store.subscribe("mixes", (event) => {
    if (event.type === "view") events.push(event);
  });
  store.subscribe("cache", (event) => {
    if (event.type === "view") events.push(event);
  });

  store.setPending("mixes", "mix-1", "rate", 5);
  store.dropPending("mixes", "mix-1", "rate");
  store.applySection("mixes", { mixes: [] }, { strength: "soft" });
  store.applySection("mixes", { mixes: [{ id: "mix-1" }] }, { strength: "hard" });
  store.applySection(
    "cache",
    { items: [{ id: "mix-1", progress: 0.1 }] },
    { strength: "soft" },
  );
  store.setPending("cache", "mix-1", "fill", true);
  store.patchSection("cache", { items: [{ id: "mix-1", progress: 0.7 }] });

  assert.equal(events[0].cause, "pending");
  assert.equal(events[0].entityId, "mix-1");
  assert.equal(events[1].cause, "pending");
  assert.equal(events[1].entityId, "mix-1");
  assert.equal(events[2].cause, "replaceSoft");
  assert.equal(events[3].cause, "replaceHard");
  assert.equal(events[4].cause, "replaceSoft");
  assert.equal(events[5].cause, "pending");
  assert.equal(events[6].cause, "patch");
  assert.deepEqual(pendingEntries(events[6].view), [["mix-1", "fill", true]]);
});
