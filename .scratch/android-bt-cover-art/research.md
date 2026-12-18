Status: ready-for-human

# Android car Bluetooth cover art (AVRCP 1.6 BIP) — research

Question: why does Tunebag's cover show on the phone notification / lock screen but not on a Kia EV6 over
classic Bluetooth, while other players on the same car do show art — and what must a Flutter
(`audio_service` 0.18.x) app do so cover art reliably reaches AVRCP BIP head units?

Research date: 2026-12-18. Every behavioural claim below is traced to source; line numbers refer to the pinned
revisions in [Sources](#sources). Where I could not verify something, it says **I don't know**.

---

## 1. Executive summary

**Classic Bluetooth (AVRCP 1.6 Cover Art / BIP)** — what the car actually receives:

1. The app never talks to the car. The phone's Bluetooth process (`com.android.bluetooth`) reads the app's
   `MediaSession` metadata through a `MediaController`, converts the artwork to an internal `Image`, rescales it
   to a **fixed 200×200** bitmap (stretched, not cropped, nearest-neighbour), hashes it, assigns a 7-digit
   **image handle**, and serves it to the car as a **baseline JPEG (quality 100)** over an OBEX/BIP server
   (1024-byte OBEX packets). The car fetches the handle via AVRCP attribute `0x08 Default Cover Art`, then pulls
   the thumbnail via BIP `GetLinkedThumbnail` / `GetImage`.
2. The Bluetooth stack takes the **bitmap keys first**: `METADATA_KEY_ART` → `ALBUM_ART` → `DISPLAY_ICON`.
   URI keys (`ART_URI`, `ALBUM_ART_URI`, `DISPLAY_ICON_URI`) are **ignored by default**. They are only read when
   the OEM enables URI images (`avrcp_target_cover_art_uri_images` resource on Android 12–15,
   `bluetooth.profile.avrcp.target.vfs_coverart.enabled` sysprop on Android 16/`main`; both default **false**).
   → For classic BT, **a `Bitmap` in the session metadata is the only thing that matters**. `content://` and
   FileProvider make no difference for the EV6 over Bluetooth.
3. The app's image **file format is irrelevant** to the car: the stack always decodes to a `Bitmap` and
   re-encodes a 200×200 JPEG itself. "Use JPEG, not PNG" is a myth for AOSP-derived stacks.
4. Cover art is only served if the **phone** runs AVRCP target **≥ 1.6**
   (`persist.bluetooth.avrcpversion=avrcp16`). Android 12–15 don't run 1.6 unless the OEM or the user
   (Developer options → *Bluetooth AVRCP Version*) sets it. Android 12–14 treat an unset property as "not 1.6";
   Android 15 defaults to `avrcp15`. Android 16 reads the default from the aconfig flag `avrcp_16_default`.
   **An app cannot change this.**
5. Handles are withheld from the car until the car's BIP client is connected. Connecting BIP later does **not**
   re-announce the current track.

**Android Auto / Android Automotive OS** is a different pipeline. The car renders the phone's projected UI
(AA) or runs the app itself (AAOS). Artwork must be a **`content://` or `android.resource://` URI** in
`ART_URI` / `ALBUM_ART_URI` / `DISPLAY_ICON_URI`; bitmaps are discouraged, and `setIconBitmap` is unsupported on
AAOS. None of that applies to the EV6's plain Bluetooth-audio screen.

**Most likely Tunebag-specific cause (source-proven difference, not yet proven on the EV6):** Tunebag publishes
**no MediaSession queue and no active queue item id**. For such players AOSP announces `EVENT_TRACK_CHANGED`
with **UID 0**, which AVRCP 1.6.2 forbids when browsing is supported (Android always advertises browsing). AOSP
also lists the same song in the NowPlaying folder as **UID 1**, and logs `No match for media ID found` on every
track change. Queue-based players (Spotify, YouTube Music, …) send matching non-zero UIDs. A head unit that
resolves cover art through the browsing channel by UID will get text via `GetElementAttributes` but never match
the cover. Recommended fix: publish a one-item queue with `queueIndex: 0`, normalize art to an opaque
320×320 square, and guarantee art is always present. See §5.

---

## 2. End-to-end pipeline

### 2.1 Components (classic BT vs Android Auto)

```mermaid
flowchart LR
  subgraph APP["Tunebag process"]
    A1["Dart: prepareMediaSessionArt<br/>(resize/crop, write PNG)"] --> A2["MediaItem.artUri = file:///…png"]
    A2 --> A3["audio_service Dart _observeMediaItem<br/>adds extras.artCacheFile = path"]
    A3 --> A4["AudioService.setMetadata (Java)<br/>BitmapFactory.decodeFile → Bitmap<br/>putBitmap ALBUM_ART + DISPLAY_ICON<br/>putString DISPLAY_ICON_URI = file:///…"]
    A4 --> A5["MediaSession.setMetadata<br/>bitmaps clamped to 320dp"]
    A4 --> A6["Notification.setLargeIcon(artBitmap)<br/>(same process — phone always shows art)"]
  end
  A5 -->|binder; bitmaps >12 KiB via ashmem| SS["system_server<br/>MediaSessionRecord"]
  SS --> SUI["SystemUI media player<br/>URI keys first (file:// allowed but unreadable cross-app)<br/>→ ART → ALBUM_ART → notification large icon"]
  SS --> BT1["com.android.bluetooth<br/>MediaPlayerWrapper.onMetadataChanged<br/>Util.toMetadata → Metadata + Image<br/>(bitmap keys; URI keys only if vfs_coverart)"]
  BT1 --> BT2["AvrcpTargetService.getCurrentSongInfo / getNowPlayingList<br/>AvrcpCoverArtService.storeImage<br/>CoverArt: createScaledBitmap 200×200 (no aspect, no filter)<br/>MD5 of PNG → 7-digit handle (max 32 stored)"]
  BT2 --> BT3["native device.cc<br/>EVENT_TRACK_CHANGED(UID)<br/>GetElementAttributes / GetItemAttributes / GetFolderItems<br/>attr 0x08 = handle (stripped if no BIP client)"]
  BT3 -->|AVRCP control + browsing (AVCTP)| CAR["Car head unit (AVRCP CT)"]
  CAR -->|"OBEX CONNECT Target=Cover Art UUID<br/>GET x-bt/img-thm (handle)"| BT4["AvrcpBipObexServer<br/>JPEG q100 200×200<br/>1024-byte OBEX packets"]
  BT4 --> CAR

  subgraph AA["Android Auto (NOT the EV6 BT path)"]
    X1["MediaBrowserService + MediaSession"] --> X2["ART_URI / ALBUM_ART_URI / DISPLAY_ICON_URI<br/>content:// or android.resource:// only"]
    X2 --> X3["Projection UI on head unit"]
  end
```

### 2.2 Over-the-air sequence (what a btsnoop capture should show)

```mermaid
sequenceDiagram
  participant App as Tunebag MediaSession
  participant BT as com.android.bluetooth (AVRCP TG)
  participant Car as EV6 (AVRCP CT + BIP Initiator)
  Car->>BT: SDP: AVRCP TG record (v1.6, Cover Art feature bit, BIP L2CAP PSM)
  Car->>BT: OBEX CONNECT (Target = 7163DD54-4A7E-11E2-B47C-0050C2490048)
  Note over BT: SetBipClientStatus(true) — no track re-announce
  Car->>BT: RegisterNotification(EVENT_TRACK_CHANGED)
  BT-->>Car: INTERIM (UID)
  App->>BT: onMetadataChanged (title/artist/album/…, ALBUM_ART bitmap)
  BT-->>Car: CHANGED (UID: no queue → 0 ; with queue → position+1)
  Car->>BT: GetElementAttributes (incl. 0x08) or GetItemAttributes(NowPlaying, UID)
  BT-->>Car: attrs + Default Cover Art handle "0000001" (only if BIP connected)
  Car->>BT: OBEX GET type x-bt/img-thm, Img-Handle 0000001
  BT-->>Car: JPEG 200×200 (chunked, 1024-byte packets)
```

---

## 3. Primary-source findings

### 3.1 AOSP Bluetooth (AVRCP target)

| Topic | Finding | Source |
|---|---|---|
| Bitmap vs URI choice | `Image(Context, MediaMetadata)` picks `ART` bitmap → `ALBUM_ART` → `DISPLAY_ICON` → then `ART_URI` → `ALBUM_ART_URI` → `DISPLAY_ICON_URI`. URI keys are read **only if** `Util.areUriImagesSupported()`. | `audio_util/helpers/Image.java:53-85` |
| URI loading | URIs are opened **inside the Bluetooth process** with `ContentResolver.openInputStream` + `BitmapFactory.decodeStream`. An app-private `file://` path is unreadable there; a `content://` URI must be readable by the Bluetooth UID. | `Image.java:176-195` |
| URI gate default | `bluetooth.profile.avrcp.target.vfs_coverart.enabled`, default `false` (main / android16). Android 12–15: resource `avrcp_target_cover_art_uri_images`, default `false`. | `helpers/Util.java:35-43`; A12 `res/values/config.xml:108-109`; A14/A15 `Util.java:58-65` |
| Metadata equality | `Metadata.equals` compares title, artist, album, trackNum, numTracks, genre, duration. For the image it compares **only presence (null vs non-null)**, not pixels: "we just look for changes between 'something' and 'nothing'". | `helpers/Metadata.java:65-85` |
| Update suppression | `onMetadataChanged` drops the update if `Util.toMetadata(new)` equals the last sent metadata ("tried to update with no new data"). So a second push that only changes the picture (same text, art already present) never reaches the car. | `MediaPlayerWrapper.java:455-495` |
| Queue sync wait | If the player has a queue and an active queue id, updates wait until queue item and metadata match (title+artist is enough), with a **2 s timeout**. | `MediaPlayerWrapper.java:255-290, 384` |
| No-queue media id | `MediaPlayerList.getCurrentMediaId()` returns `""` if the active queue id is unknown or the queue is empty. The now-playing list is then the single current song with `mediaId = ""`. `AvrcpTargetService.getCurrentMediaId()` falls back to the song's id `"currsong"`. | `MediaPlayerList.java:507-527, 573-585`; `AvrcpTargetService.java:418-427`; `Util.java:125` |
| TRACK_CHANGED UID | Native `TrackChangedNotificationResponse` rebuilds the UID map from the now-playing list and looks up `curr_song_id`. For no-queue players `"currsong"` ≠ `""` → **UID 0** + `log::error("No match for media ID found")`. UIDs are `position + 1`. | `system/profile/avrcp/device.cc:576-625`; `media_id_map.h:50-58` |
| NowPlaying folder UID | `GetNowPlayingListResponse` lists items as `i + 1`. A no-queue song appears as **UID 1** while TRACK_CHANGED said **UID 0**. | `device.cc:1466-1495` |
| Cover-art gate | `AvrcpTargetService` only creates `AvrcpCoverArtService` when `AvrcpVersion ≥ 1.6`, otherwise it logs `Please use AVRCP version 1.6 to enable cover art`. Android 12–15 also require resource `avrcp_target_enable_cover_art` (AOSP default `true`). | `AvrcpTargetService.java:140-160`; A14/A15 `AvrcpTargetService.java:223-227` |
| Version default | `persist.bluetooth.avrcpversion`. main/A16: default `avrcp16` iff aconfig flag `avrcp_16_default` (bug 374271695), else `avrcp15`. A15: default `avrcp15`. A12–A14: no default (unset → invalid → not ≥ 1.6). | `avrcp/helpers/AvrcpVersion.java:31-58`; `flags/avrcp.aconfig` |
| Handle attach | `getCurrentSongInfo()` stores `metadata.image` and sets the handle. JNI emits `Attribute::DEFAULT_COVER_ART` only when the handle is non-empty. | `AvrcpTargetService.java:402-409`; `jni/com_android_bluetooth_avrcp_target.cpp:478-485` |
| Handle stripped without BIP | Every attribute response calls `filter_cover_art()` when `!HasBipClient()`. `SetBipClientStatus` only flips a flag and **does not re-send TRACK_CHANGED**. | `device.cc:80-95, 758-770, 1269-1271, 1318-1320` |
| 200×200 rescale | `CoverArt(Image)`: `Bitmap.createScaledBitmap(img, 200, 200, /*filter*/ false)` → non-square art is **stretched**, and sampling is nearest-neighbour. | `avrcp/helpers/CoverArt.java:45, 54-59` |
| Encoding | Thumbnail and native image: `compress(JPEG, 100)`. Properties advertise native JPEG 200×200 plus a "PNG 200×200" variant, but `getImage(descriptor)` **returns JPEG bytes even for the PNG descriptor** (AOSP quirk, same for every app). | `CoverArt.java:108-160, 163-185` |
| Handle allocation | MD5 over a PNG of the 200×200 bitmap → the same pixels give the **same handle**. Handles are 7-digit zero-padded counters, max 32 images, LRU eviction, and are cleared when the service restarts. | `AvrcpCoverArtStorage.java:58-96, 118-135`; `AvrcpCoverArtService.java:42, 78-86` |
| OBEX | Max transmit packet size **1024** ("some carkits are disconnected if … packet size exceed 1024 bytes"). Only **one BIP client** at a time. | `AvrcpCoverArtService.java:45-48, 180-185` |
| Android 16 null hazard | `getNowPlayingList()` does `currentTrack.image.setImageHandle(…)` **without a null check** (A13–A15 guarded it). A queue-based player whose current queue item resolves to no image can throw an NPE in the Bluetooth process. | `AvrcpTargetService.java:435-455` (main, android16-release) vs A15 `:450-456` |

### 3.2 Android framework (MediaMetadata / MediaSession / SystemUI / Bitmap parcel)

- `METADATA_KEY_ART` / `ALBUM_ART` / `DISPLAY_ICON` are bitmaps that "should be relatively small and may be
  scaled down by the system". For higher resolution use `*_URI`, and "Uris should use the content:// style".
  (`MediaMetadata.java:187-227, 267-291`)
- `MediaSession.setMetadata` always rebuilds metadata with `setBitmapDimensionLimit(config_mediaMetadataBitmapMaxSize)`,
  i.e. **320dp** (`core/res/res/values/config.xml:4006`). Oversized bitmaps are scaled with filtering, keeping
  aspect. `getBitmapDimensionLimit()` exposes this. (`MediaSession.java:200-201, 505-515`; `MediaMetadata.java:947-987`)
  → The framework already caps per-key size. Tunebag's 256 px cap did not change what the BT stack saw in any
  meaningful way.
- Bitmap parceling: blobs **> 12 KiB go through ashmem** when the parcel allows FDs, so they are not copied into the
  1 MB binder buffer. In-place is used only when FDs are disallowed, and fails fast above 1 MiB.
  (`libs/hwui/jni/Bitmap.cpp:655-710`). The binder buffer "has a limited fixed size, currently 1MB, which is shared
  by all transactions in progress for the process" (TransactionTooLargeException docs).
- SystemUI's media player loads artwork from the **URI keys first** (`ALBUM_ART_URI`, `ART_URI`,
  `DISPLAY_ICON_URI`; schemes content/android.resource/file), then `ART`, then `ALBUM_ART`, then the
  notification large icon (`MediaDataLoader.kt:196-212, 445-485`).
  → "Phone shows art" says nothing about the BT path: the notification art comes from audio_service's in-process
  `setLargeIcon`.

### 3.3 audio_service 0.18.19 (local pub cache)

- Dart `_observeMediaItem` (`lib/audio_service.dart:1029-1097`):
  - `artUri == null` or `scheme == 'content'` → sends the item as-is.
  - `scheme == 'file'` → sends **once**, with `extras['artCacheFile'] = artUri.toFilePath()`. No null-first push.
  - http(s) → sends without art first, then again after download. **This is the null-first double push** that
    community fixes target; Tunebag does not use it.
- Java `AudioService.setMetadata` (`AudioService.java:786-807`):
  - `artCacheFile` present → `loadArtBitmap(path)` then `putArtToMetadata`.
  - else `DISPLAY_ICON_URI` starting with `content:` → `loadArtBitmap(uri, loadThumbnailUri)` then `putArtToMetadata`.
  - else `artBitmap = null`.
  - Decoding is **synchronous** on the plugin's executor thread, before `mediaSession.setMetadata` → the first
    metadata for a track already carries the bitmap.
- `putArtToMetadata` (`:809-814`) puts the **same** bitmap under `ALBUM_ART` and `DISPLAY_ICON`. **It never sets
  `METADATA_KEY_ART`.** That is fine for BT, because `Image` falls through to `ALBUM_ART`.
- `createMediaMetadata` (`:123-169`) sets `DISPLAY_ICON_URI = artUri` (never `ART_URI`/`ALBUM_ART_URI`). Extras
  with `String`/`int` values become metadata keys, including the string `artCacheFile` (harmless).
- `loadArtBitmap` (`:175-248`) caches by **URI/path string** (LruCache, 1/8 heap). If the same path is
  rewritten with new pixels, the cached old bitmap is reused for the life of the service.
- `calculateInSampleSize` (`:250-265`) only halves by powers of two while **both** halves stay ≥ the requested
  size. Example: a 400×400 source with request 256 → `inSampleSize = 1` (no downscale). That is why
  `artDownscaleWidth/Height` were ineffective.
- Queue: `PlaybackState.queueIndex` → `setActiveQueueItemId(queueIndex)` (`AudioService.java:539-540`). Queue
  items get `queueId = list index` (`AudioServicePlugin.raw2queue`). `BaseAudioHandler.skipToQueueItem` is a no-op
  (`lib/audio_service.dart:3154`).

### 3.4 AVRCP 1.6.2 specification (Bluetooth SIG, 2019-01-21)

- §5.14 / 5.14.1: cover art is exposed as the **Default Cover Art** attribute (a BIP image handle), retrievable
  via GetItemAttributes, GetFolderItems or GetElementAttributes. "The BIP Image Handle has the same lifetime as the
  UID of the item that it is associated with or until the BIP connection is released."
- §4.1.7: "an OBEX level connection shall exist before the BIP image handle can be successfully retrieved".
- §5.14.2.2.1 Imaging Thumbnail (what every CT can rely on): **200×200, JPEG baseline, sRGB, YCC422, DCF
  thumbnail file format**. "If the aspect ratio of the original image differs from 1:1, it is left to the TG
  implementer to decide" (AOSP stretches).
- §6.7.2 Table 6.32, EVENT_TRACK_CHANGED Identifier: "If no track is currently selected, then return
  0xFFFFFFFFFFFFFFFF … If Browsing is not supported and a track is selected, then return 0x0 … **If Browsing is
  supported, then 0x0 is not allowed.** If Browsing is supported and a track is selected, the identifier shall
  correspond to the currently played media element as listed in the NowPlaying folder."

### 3.5 Android for Cars (Auto / AAOS) — separate path

"Artwork for media items must be passed as a local URI using either `ContentResolver.SCHEME_CONTENT` or
`ContentResolver.SCHEME_ANDROID_RESOURCE`." For the playing item use `DISPLAY_ICON_URI` / `ART_URI` /
`ALBUM_ART_URI`. `setIconBitmap` "isn't supported on Android Automotive OS", and many bitmaps risk the 1 MB binder
limit. The UAMP sample exposes art through a `ContentProvider.openFile`. This is **not** the classic Bluetooth
path and does not help the EV6's Bluetooth-audio screen.

### 3.6 Community claims, graded against source

| Claim | Verdict for classic BT on AOSP-derived stacks |
|---|---|
| Use FileProvider / `content://` art URI | **Needed for Android Auto/AAOS** ([audio_service #1117](https://github.com/ryanheise/audio_service/issues/1117)). **Irrelevant for BT** unless the OEM enabled URI images (default off). |
| Attach the bitmap on the first `setMetadata` (no null-first push) | **Valid.** Media3's async `BitmapLoader` pushes null then bitmap, and same-album tracks then lose art on Tesla ([tempus #719](https://github.com/eddyizm/tempus/pull/719)). [Navis #151](https://github.com/Porthorion/Navis/issues/151) fixed a `content://`-before-cached variant. Tunebag's `file:` path already satisfies this. Keep it that way. |
| JPEG instead of PNG | **Myth for AOSP**: the stack re-encodes. OEM-forked stacks: **I don't know.** |
| Square crop | **Valid (cosmetic)**: AOSP stretches non-square art to 200×200. |
| Developer options → AVRCP 1.6 | **Valid precondition** (source-proven). The app cannot set it. Confirmed by field reports ([BlueKitchen](https://bluekitchen-gmbh.com/avrcp-cover-art-in-ios-android/): Pixel 7a on Android 13 still defaulted to 1.5). |
| Keep bitmap tiny because of the 1 MB binder limit | **Mostly moot**: framework clamps to 320dp and large bitmaps go via ashmem. Keep ≤ 320 px anyway (see §4). |
| `artDownscaleWidth/Height` | **Ineffective** for moderate oversizes (power-of-two `inSampleSize`). |

---

## 4. Format normalization checklist (classic BT, maximum compatibility)

| Property | Default for Tunebag | Why |
|---|---|---|
| Carrier | **`Bitmap` in session metadata** (via audio_service `file:` `artUri` → `ALBUM_ART` + `DISPLAY_ICON`) | BT reads bitmaps; URI keys ignored by default (§3.1). |
| When to attach a URI instead | Never, for BT. Only Android Auto/AAOS needs `content://` in `*_URI` (future, separate work). | §3.5 |
| Aspect | **1:1, centre-crop** in the app | AOSP stretches to 200×200; the spec lets the TG choose. |
| Dimensions | **320×320 px** | Equals the framework's 320dp clamp at mdpi (never rescaled by the framework on any real phone). Worst-case in-place parcel for the two keys audio_service sets is 2 × 320 × 320 × 4 = **819,200 B** < 1 MiB. Still large enough to look acceptable in the phone's media player. 200×200 would be pixel-exact for BIP but visibly soft on the phone. |
| Max decoded ARGB bytes | **409,600 B per bitmap** (320² × 4, ARGB_8888); ≤ 819,200 B across `ALBUM_ART` + `DISPLAY_ICON` | Budget under the 1 MB binder buffer even if FDs were disallowed. |
| Colour / alpha | **Opaque** (composite onto solid `#000000`), sRGB, 8-bit | JPEG has no alpha. Transparent pixels would turn into undefined colours in the BT JPEG. |
| Bitmap config | Software `ARGB_8888` (what `BitmapFactory` yields by default) | Do not hand audio_service or the framework hardware bitmaps. |
| File format on disk | **PNG** (Flutter `ui.ImageByteFormat.png`, no new dependency) | The car never sees the app's file. JPEG would need an extra encoder package and brings no BT benefit. |
| Cache key / path | **Per cover identity + pipeline version**: `<mixId>_v2_320.png`; regenerate when the source mtime is newer | audio_service caches bitmaps by path string, so a rewritten file at the same path would show stale art. |
| Timing | Art **present in the very first** `MediaItem` for a track; never publish "no art" then "art" for the same text | `Metadata.equals` checks image presence only, and the car may cache the null state (tempus #719). |
| Always some art | **Placeholder** (solid 320×320) when a mix has no cover | Keeps the "image present" invariant stable across tracks, and avoids the Android 16 `currentTrack.image` NPE once a queue is published. |
| Queue | **One-item queue** `[current]`, `PlaybackState.queueIndex = 0` | Spec-valid non-zero UID that matches the NowPlaying folder (§3.1, §3.4). |
| Description alignment | `displayTitle/displaySubtitle/displayDescription = title/artist/album` | Makes queue-item `Metadata` equal the session `Metadata`, so `isMetadataSynced` passes without the 2 s timeout and `replaceDefaults` copies the image onto the queue entry. |

---

## 5. Why Tunebag's current path may still fail — ranked hypotheses

Observed: phone notification/lock screen shows the cover, the EV6 shows none, other players on the same car do.
Current Tunebag path: Dart downsizes to ≤ 256 px PNG (non-square kept; sources already ≤ 256 px are passed
through untouched), `MediaItem.artUri = file://…`, `id = mixId` or `mixId#track`, ALBUM + TRACK_NUMBER/NUM_TRACKS
extras, **no queue**, `artDownscale 256`.

**Precondition to confirm first (P0).** The "other players work" comparison must be the **same phone**, over
**classic Bluetooth** (not Android Auto, which the EV6 also supports), in the **same pairing/session**. If the
comparison was Android Auto, none of the BT reasoning applies. If it was a different phone, H4 below becomes the
front-runner.

| # | Hypothesis | Evidence | Confidence | Discriminating test |
|---|---|---|---|---|
| H1 | **No queue → TRACK_CHANGED UID 0 (spec-invalid with browsing) and UID mismatch with the NowPlaying folder (UID 1).** A CT that resolves the current item / cover through browsing by UID (GetItemAttributes, GetFolderItems NowPlaying) matches nothing. Text still arrives via GetElementAttributes, so the symptom is "text OK, no art". Queue-based players like Spotify send matching UIDs. | AOSP `MediaPlayerList.getCurrentMediaId`, `device.cc:576-625, 1466-1495`; AVRCP 1.6.2 Table 6.32. Whether the EV6 actually uses the UID path: **I don't know**. | Medium–high (only structural difference found between Tunebag and queue-based players) | logcat during Tunebag track change shows `No match for media ID found`. btsnoop: TRACK_CHANGED identifier `0x0` for Tunebag vs non-zero for Spotify, plus what the EV6 sends next. |
| H2 | **Handle stripped because the car's BIP OBEX was not connected when it fetched attributes**, and BIP connect never re-announces. Tunebag mixes can be long, so the next TRACK_CHANGED can be far away. A typical Spotify track recovers within minutes. | `device.cc:80-95, 758-770` | Medium | Connect, wait 30 s, then **skip to the next mix**. If art appears only after the skip, H2 is real. |
| H3 | **Same-pixels → same handle for consecutive album tracks** (`mixId#track` share one cover), and the head unit doesn't redraw an identical handle (Tesla pattern). | `AvrcpCoverArtStorage.storeImage` hash reuse; tempus #719 | Low for "never shows", medium for "first track only" | Does art show for the first track of an album and vanish on track 2? |
| H4 | **Phone not running AVRCP TG 1.6** (or OEM disabled `avrcp_target_enable_cover_art`), or the version was changed without a BT restart / re-pair. | `AvrcpTargetService.java:140-160` | Low **if** P0 holds (Spotify art on the same phone proves the service is up) | `dumpsys bluetooth_manager` shows `AVRCP version: 1.6` and an `AvrcpCoverArtService:` block with `clients = [<car MAC>]`. |
| H5 | **No bitmap in session metadata** (decode failure). | audio_service uses one `artBitmap` for both notification and metadata, so notification art implies the metadata bitmap exists. | Very low | `dumpsys bluetooth_manager` → Tunebag `Song: { … image=<Image source=2> }`. |
| H6 | Bitmap too large for binder | Framework clamps to 320dp; large bitmaps travel via ashmem; the phone already shows art; BT rescales to 200 anyway. | Refuted as primary cause | — |
| H7 | PNG vs JPEG | Stack re-encodes (`CoverArt.getThumbnail`). | Refuted (AOSP). OEM forks: I don't know | — |
| H8 | Non-square art | Stretched, but still displayed. | Cosmetic only | — |

Secondary facts that matter for the fix:

- Re-pushing metadata with the same text never reaches the car (`MediaPlayerWrapper:484-490`). Changing
  `MediaItem.id` (`mixId#track`) does **not** matter: the Bluetooth side overwrites it with `"currsong"`, and
  `Metadata.equals` ignores `mediaId`.
- Adding a queue introduces the Android 16 `currentTrack.image` null hazard. Mitigation: the art-always-present
  invariant, plus queue item text identical to the session metadata.

---

## 6. Recommended implementation for Tunebag (ordered; defaults chosen)

Scope: Android classic BT only. No custom BIP server, no native Kotlin, no new pub dependencies. Darwin behaviour
stays the same except for square art.

### Step 1 — Normalize art: `apps/shell/lib/playback/media_session_art.dart`

- Replace `kMediaSessionArtMaxEdge = 256` with `kMediaSessionArtEdge = 320` and a `kMediaSessionArtVersion = 'v2'`.
- Change the signature to `prepareMediaSessionArt({required String sourcePath, required String artKey, int edge = kMediaSessionArtEdge, Directory? cacheDir})`.
  `artKey` is the mix id (cover identity), not the per-track media id.
- Output path: `<cache>/tunebag_media_session_art/<safe(artKey)>_v2_320.png`. Reuse it if it exists and
  `source.lastModified() <= out.lastModified()`.
- **Always** re-encode (delete the "already ≤ maxEdge → return sourcePath" branch):
  1. Read the dimensions with `ui.ImageDescriptor.encoded(await ui.ImmutableBuffer.fromUint8List(bytes))`.
  2. Decode with `targetWidth/targetHeight` so the **shorter** side is ≈ `2 × edge` (never upscale in the decode),
     which avoids decoding 3000 px covers at full size.
  3. Centre-crop the square: `side = min(w, h)`, `src = Rect.fromLTWH((w-side)/2, (h-side)/2, side, side)`.
  4. Draw with `PictureRecorder`: fill `Rect(0,0,edge,edge)` with `Color(0xFF000000)`, then
     `drawImageRect(img, src, dst, Paint()..filterQuality = FilterQuality.high)`, `toImage(edge, edge)`,
     `toByteData(format: png)`.
- On any failure return `null` (not the raw source). The caller falls back to the placeholder.
- Add `Future<String> mediaSessionPlaceholderArt({Directory? cacheDir})`, which writes
  `placeholder_v2_320.png` once: a solid opaque `Color(0xFF202020)` 320×320.
- Tests (`apps/shell/test/media_session_art_test.dart`):
  - 1200×800 → 320×320, opaque corner pixels.
  - 128×128 → re-encoded to 320×320 (no passthrough).
  - Second call with an unchanged source returns the same path without rewriting (mtime unchanged).
  - A newer source regenerates the file.
  - Missing file → `null`.
  - The placeholder is 320×320 and opaque.

### Step 2 — Publish a spec-valid now-playing item: `apps/shell/lib/playback/audio_service_media_session_port.dart`

- Remove `artDownscaleWidth/artDownscaleHeight` from `AudioServiceConfig` (ineffective; the input is already 320).
- In `updateMetadata`:
  1. `artKey = metadata.id.split('#').first`.
  2. `artPath = (artworkPath != null ? await prepareMediaSessionArt(sourcePath: artworkPath, artKey: artKey) : null) ?? await mediaSessionPlaceholderArt()`.
  3. Build **one** `MediaItem` with `id, title, artist, album, duration, extras` (unchanged). Add
     `displayTitle: title, displaySubtitle: artist, displayDescription: album`, and `artUri: Uri.file(artPath)`.
  4. If `Platform.isAndroid`: `_handler.queue.add([item])`, then
     `_handler.playbackState.add(_handler.playbackState.value.copyWith(queueIndex: 0))`.
  5. `_handler.mediaItem.add(item)` (unchanged position: after art is ready, so the first push carries the bitmap).
- `setPlaybackState` already uses `copyWith`, so `queueIndex` persists. Leave `TunebagAudioHandler.skipToQueueItem`
  as the inherited no-op (index 0 is the current item).
- Extract a pure helper `MediaItem buildSessionMediaItem(NowPlayingMetadata m, String artPath)` and test it:
  display fields mirror title/artist/album, and `artUri` is a `file:` URI.
- Test `TunebagAudioHandler` directly (no `AudioService.init`): after publishing, `queue.value == [item]`,
  `playbackState.value.queueIndex == 0`, and `mediaItem.value == item`.
- `apps/shell/lib/playback/shell_playback_controller.dart`: **no change** (it already awaits `coverPath` before
  `updateMetadata`).

### Step 3 — Correct the docs

- `apps/shell/android/README.md` (Album art / smoke section):
  - Replace the "binder copy ~1MB / 256px" rationale with: BT reads the **bitmap** keys, rescales to 200×200
    JPEG, and Tunebag normalizes to a square opaque 320 px and publishes a one-item queue.
  - Replace "`dumpsys media_session` shows `ALBUM_ART`" with the `dumpsys bluetooth_manager` checks in §7.
    `media_session` only prints `metadata: size=N, description=…` (`MediaSessionRecord.java:707`).
- `.scratch/native-client/issues/07-android-full-sku.md`: point the "Car Bluetooth cover art" note at this file.

### Step 4 — Human smoke on the EV6 (acceptance)

1. Record the preconditions (§7.1). The phone must show AVRCP 1.6 and a cover-art service with the car as client.
2. Play a Tunebag mix with a cover. The car shows art within one track change. Skip twice (mix → mix, and
   album track → track); art stays.
3. During Tunebag playback, logcat has **no** `No match for media ID found`, no
   `Timeout while waiting for metadata to sync`, and `adb logcat -b crash` has no `com.android.bluetooth` NPE.
4. Repeat once with a mix that has no cover: the car shows the placeholder, with no crash.

### Step 5 — BT-connect re-announce (default: **not shipped**)

Ship this only if Step 4 shows "blank on the first track after connecting, art after a skip" (H2):

- Listen to `AudioSession.devicesChangedEventStream` (audio_session 0.2.4).
- On a `bluetoothA2dp` device added while a track is loaded, wait **4 s**, re-add the current item **without**
  `artUri`, then 1 s later re-add it with art.
- This is the only app-side way to force a TRACK_CHANGED (image null → non-null). It briefly blanks the phone
  notification art, which is why it is not the default.

Out of scope here (separate ticket if wanted): Android Auto support (`content://` provider + browse tree),
forking audio_service to also set `METADATA_KEY_ART`, and any in-app BIP/OBEX server.

---

## 7. Device diagnostics

### 7.1 Phone preconditions (the app cannot change these)

```bash
adb shell getprop ro.build.version.release
adb shell getprop persist.bluetooth.avrcpversion        # want: avrcp16 (empty on A12–14 = not 1.6)
adb shell getprop bluetooth.profile.avrcp.target.vfs_coverart.enabled   # usually empty/false → URIs ignored
```

- Developer options → **Bluetooth AVRCP Version → 1.6** writes `persist.bluetooth.avrcpversion`
  (Settings `BluetoothAvrcpVersionPreferenceController`).
- The value is read once when `AvrcpTargetService` is constructed, so **toggle Bluetooth off/on (or reboot)**
  afterwards.
- Then **forget and re-pair the car**. The car has to re-read the SDP record that advertises Cover Art and the BIP
  PSM. That head units cache SDP is a pragmatic assumption; it cannot be proven from AOSP.
- Android 12–15 OEM builds can also disable `avrcp_target_enable_cover_art` (overlay). I don't know the value on
  any specific OEM build; `dumpsys` (below) shows whether the service is running.

### 7.2 dumpsys

```bash
adb shell dumpsys bluetooth_manager | sed -n '/Profile: AvrcpTargetService/,/^Profile:/p'
```

Look for:

- `AVRCP version: 1.6`. Anything else means no cover art for any app.
- The Tunebag player entry: `Song: { … image=<Image source=2> }` (2 = bitmap; `null` = no art reached BT). Also
  check that `Queue: size=1` after Step 2.
- An `AvrcpCoverArtService:` block: a non-null `psm`, an `images (n / 32)` list with handles such as `0000001`,
  and **`clients = [<car MAC>]`**. An empty client list means the EV6 never opened BIP.
- `adb shell dumpsys media_session` only confirms that the session is active/addressed and shows
  `metadata: size=N, description=title, artist, album`. It does **not** list bitmap keys.

### 7.3 logcat

```bash
adb logcat -v time | grep -E "AvrcpTargetService|AvrcpCoverArt|AvrcpBipObexServer|CoverArt|MediaPlayerWrapper|MediaPlayerList|audio_util|No match for media ID|GetImageThumbnail|GetImageProperties|storeImage|out of sync|Timeout while waiting"
adb logcat -b crash
```

Key lines:

- `Please use AVRCP version 1.6 to enable cover art`: phone is not on 1.6.
- `No match for media ID found` (native, tag `bluetooth`): no-queue UID 0 path (H1).
- `onMetadataChanged(): … tried to update with no new data`: the push was suppressed by `Metadata.equals`.
- `Metadata currently out of sync` / `Timeout while waiting for metadata to sync`: queue/metadata mismatch
  (after Step 2 this must not repeat).
- `Received GetImageThumbnail(handle='0000001')`, `Sending image`: the car did pull the art. If so, the failure is
  on the car side.
- `SetBipClientStatus … connected = true/false`: BIP connect timing (H2).

Some debug lines may be filtered on user builds. In that case rely on btsnoop.

### 7.4 btsnoop (definitive)

1. Developer options → **Enable Bluetooth HCI snoop log → Enabled** (full), then toggle Bluetooth.
2. Reproduce: Spotify 2 tracks, then Tunebag 2 tracks/mixes, with the same car session.
3. `adb bugreport bt.zip`, then open `FS/data/misc/bluetooth/logs/btsnoop_hci.log` in Wireshark with
   filter `btavrcp || obex`.
4. Compare the two apps for:
   - RegisterNotification `TRACK_CHANGED` CHANGED identifier (Tunebag `0x0` today).
   - Which of GetElementAttributes / GetItemAttributes / GetFolderItems(NowPlaying) the EV6 sends after each change.
   - Whether attribute `0x08` (Default Cover Art) is in the response.
   - The OBEX CONNECT with Target `7163DD54-4A7E-11E2-B47C-0050C2490048` and its timing relative to the first
     attribute fetch.
   - OBEX GET `x-bt/img-thm` / `x-bt/img-img` requests and response codes.

---

## 8. Open questions / unknowns

- Which AVRCP commands the EV6 (ccNC / Gen5W firmware) uses to fetch cover art, and whether it keys on UID:
  **I don't know**. The btsnoop comparison in §7.4 answers this.
- Whether the test phone's OEM Bluetooth stack deviates from AOSP (for example Samsung): **I don't know**. Record
  the phone model and build alongside the smoke test.
- Whether `avrcp_16_default` ships enabled on the test phone's Android 16 build: check `getprop` / `dumpsys`.

---

## Sources

AOSP `platform/packages/modules/Bluetooth`. Line numbers are from `main` @ `745ee92b87ed62b5a8a1bac47d5df8cad623bf59`
(public mirror, 2025-03-17). Behaviour was re-checked on `android16-release` @ `4b73ee6039271ffbf71ebdc8c109fc98eac8e137`,
and on android12–15-release where noted.

- [audio_util/helpers/Image.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/audio_util/helpers/Image.java)
- [audio_util/helpers/Metadata.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/audio_util/helpers/Metadata.java)
- [audio_util/helpers/Util.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/audio_util/helpers/Util.java)
- [audio_util/MediaPlayerWrapper.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/audio_util/MediaPlayerWrapper.java)
- [audio_util/MediaPlayerList.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/audio_util/MediaPlayerList.java)
- [avrcp/AvrcpTargetService.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/avrcp/AvrcpTargetService.java)
- [avrcp/AvrcpCoverArtService.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/avrcp/AvrcpCoverArtService.java)
- [avrcp/AvrcpCoverArtStorage.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/avrcp/AvrcpCoverArtStorage.java)
- [avrcp/AvrcpBipObexServer.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/avrcp/AvrcpBipObexServer.java)
- [avrcp/helpers/CoverArt.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/avrcp/helpers/CoverArt.java)
- [avrcp/helpers/AvrcpVersion.java](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/src/com/android/bluetooth/avrcp/helpers/AvrcpVersion.java)
- [flags/avrcp.aconfig](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/flags/avrcp.aconfig) (`avrcp_16_default`)
- [jni/com_android_bluetooth_avrcp_target.cpp](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/android/app/jni/com_android_bluetooth_avrcp_target.cpp)
- [system/profile/avrcp/device.cc](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/system/profile/avrcp/device.cc)
- [system/profile/avrcp/media_id_map.h](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/system/profile/avrcp/media_id_map.h)
- Android 12 resources: [packages/apps/Bluetooth res/values/config.xml (android12-release)](https://android.googlesource.com/platform/packages/apps/Bluetooth/+/refs/heads/android12-release/res/values/config.xml)
- Android 15 gate: [AvrcpTargetService.java (android15-release)](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/android15-release/android/app/src/com/android/bluetooth/avrcp/AvrcpTargetService.java)
- Android 16 null hazard: [AvrcpTargetService.java (android16-release)](https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/android16-release/android/app/src/com/android/bluetooth/avrcp/AvrcpTargetService.java)
- Settings dev option: [BluetoothAvrcpVersionPreferenceController.java](https://android.googlesource.com/platform/packages/apps/Settings/+/refs/heads/main/src/com/android/settings/development/BluetoothAvrcpVersionPreferenceController.java)

AOSP `platform/frameworks/base` @ `1cdfff555f4a21f71ccc978290e2e212e2f8b168` (2025-03-26):

- [media/java/android/media/MediaMetadata.java](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/media/java/android/media/MediaMetadata.java)
- [media/java/android/media/session/MediaSession.java](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/media/java/android/media/session/MediaSession.java)
- [core/res/res/values/config.xml](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/core/res/res/values/config.xml) (`config_mediaMetadataBitmapMaxSize` = 320dp)
- [libs/hwui/jni/Bitmap.cpp](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/libs/hwui/jni/Bitmap.cpp) (ashmem blob > 12 KiB)
- [services/core/java/com/android/server/media/MediaSessionRecord.java](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/services/core/java/com/android/server/media/MediaSessionRecord.java) (dump format)
- [SystemUI MediaDataLoader.kt](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/packages/SystemUI/src/com/android/systemui/media/controls/domain/pipeline/MediaDataLoader.kt)

Android developer docs:

- [MediaMetadata](https://developer.android.com/reference/android/media/MediaMetadata) · [MediaMetadata.Builder#setBitmapDimensionLimit](https://developer.android.com/reference/android/media/MediaMetadata.Builder#setBitmapDimensionLimit(int))
- [TransactionTooLargeException](https://developer.android.com/reference/android/os/TransactionTooLargeException) (1 MB shared binder buffer)
- [Android for Cars — Display media artwork](https://developer.android.com/training/cars/media/create-media-browser/media-artwork) (last updated 2026-03-05)

Bluetooth SIG:

- [A/V Remote Control Profile 1.6.2](https://www.bluetooth.com/specifications/specs/a-v-remote-control-profile-1-6-2/) (PDF doc_id 457082, rev. 2019-01-21): §4.1.7, §5.14, §5.14.2.2.1, §6.7.2 Table 6.32

audio_service 0.18.19 (local: `~/.pub-cache/hosted/pub.dev/audio_service-0.18.19/`):

- `lib/audio_service.dart` — `_observeMediaItem` (1029-1097), `MediaItem.artUri` docs (600-611), `BaseAudioHandler.skipToQueueItem` (3154)
- `android/src/main/java/com/ryanheise/audioservice/AudioService.java` — `createMediaMetadata` (123-169), `loadArtBitmap` (175-248), `calculateInSampleSize` (250-265), `setState` queueIndex (539-540), `setMetadata` (786-807), `putArtToMetadata` (809-814)
- `AudioServicePlugin.java` — `setMediaItem` (837-850), `createMediaMetadata` (1131-1147), `raw2queue`

Community (claims graded in §3.6):

- [ryanheise/audio_service #1117 — file URI art not shown in Android Auto](https://github.com/ryanheise/audio_service/issues/1117)
- [ryanheise/audio_service #908 — MediaItem not updating on car display via BT](https://github.com/ryanheise/audio_service/issues/908)
- [eddyizm/tempus #719 — same-album art missing over BT on Tesla (null-first push)](https://github.com/eddyizm/tempus/pull/719)
- [Porthorion/Navis #151 — no AVRCP art after switching to content:// before cached](https://github.com/Porthorion/Navis/issues/151)
- [BlueKitchen — AVRCP Cover Art in iOS / Android (2023)](https://bluekitchen-gmbh.com/avrcp-cover-art-in-ios-android/)

Tunebag code reviewed: `apps/shell/lib/playback/media_session_art.dart`,
`apps/shell/lib/playback/audio_service_media_session_port.dart`,
`apps/shell/lib/playback/shell_playback_controller.dart` (`_nowPlayingMediaId` / `updateMetadata` call at ~516-528),
`apps/shell/android/README.md`.
