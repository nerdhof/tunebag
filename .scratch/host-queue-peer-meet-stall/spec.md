Status: resolved

# Host-queue peer-meet stall (Android no-peer / cellular)

## Problem Statement

On Android with no live Peer (cellular / unreachable LAN Locators), cached current/next mixes fail to play and the Activity tab stays empty. Cause: mTLS `meet` ran inline on the serialized host invoke queue (`peersSnapshot` every 2s) and held the Journal across meet in `live_peers`, so `playablePath` / `eventsPage` never returned.

## Solution

- `peersSnapshot` reads cached live peer ids from the last fill/probe (no inline meet).
- `live_peers` drops the Journal before meet; fill skips meet when nothing is missing.
- `cacheSupplyHeadline` matches Python order (empty/ready before meet).
- Online coordinator single-flights peers/fill polls.

## Out of Scope

Origin fetch / yt-dlp; splitting hostExecutor; global IO_TIMEOUT change.

## Answer

Peer meet stall fix landed; issue 01 resolved.
