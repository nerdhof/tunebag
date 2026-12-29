# 01: spike / lock live search endpoints

**What to build:** Hit live SoundCloud, hearthis.at, Bandcamp, and YouTube search surfaces; record request shape, response fields for `ArtistSearchHit`, and Bandcamp id strategy.

**Blocked by:** —

**Status:** resolved

- [x] SoundCloud user search path + hit fields
- [x] hearthis.at search path (or document unsupported)
- [x] Bandcamp search HTML / id strategy
- [x] YouTube channel-shaped search (InnerTube or yt-dlp)
- [x] Answer section with locked parsers for tickets 03–04

## Acceptance

Each platform has a recorded approach (URL + sample fields) or an explicit “return empty / SourceError” decision. Bandcamp `platform_id` rule written down.

## Answer

### SoundCloud

- `GET https://api-v2.soundcloud.com/search/users?q={query}&client_id={id}&limit={n}`
- Same `client_id` scrape / env as listing (`ensure_client_id`).
- Response: `{ collection: [ user… ] }` with `id`, `username`, `permalink`, `permalink_url`, `avatar_url`, `kind: "user"`.
- Hit: `platform_id=id`, `name=username|permalink`, `url=permalink_url`, `image_url=avatar_url`.

### hearthis.at

- `GET https://api-v2.hearthis.at/search/?type=user&t={query}&page=1&count={n}`
- Response: JSON array of users (`id`, `username`, `permalink`, `permalink_url`, `avatar_url_retina` / `avatar_url` / `thumb_url`).
- Note: omit `type` or wrong type returns tracks; `type=users` returns “No results found”.
- Hit: `platform_id=id|permalink`, `name=username|permalink`, `url` = permalink_url with trailing `/`, image from avatar helpers.

### Bandcamp

- HTML `/search` is bot-challenged from plain HTTP — **do not use**.
- `POST https://bandcamp.com/api/bcsearch_public_api/1/autocomplete_elastic`
  - Body: `{"search_text":"...","search_filter":"b","full_page":false,"fan_id":null}`
  - `search_filter: "b"` = bands/artists.
- Response: `{ auto: { results: [ { type, id, name, item_url_root, img, … } ] } }`.
- Hit: `platform_id=str(id)` (numeric band id is present), `name`, `url=item_url_root` (e.g. `https://pingipung.bandcamp.com`), `image_url=img`.
- Fallback if id missing: subdomain of `item_url_root`.

### YouTube Music

- `POST https://music.youtube.com/youtubei/v1/search?key={YTM_API_KEY}` (same public WEB_REMIX key as browse).
- Body: `{ context: { client: WEB_REMIX… }, query }`.
- Parse `musicResponsiveListItemRenderer` where **top-level** `navigationEndpoint.browseEndpoint` has `pageType == MUSIC_PAGE_TYPE_ARTIST` (ignore album/track rows that only mention artists in menus).
- Hit: `platform_id=browseId` (UC…), `name` from first flexColumn run, `url=https://www.youtube.com/channel/{browseId}` (accepted by `youtube_normalize_artist_url`), `image_url` largest thumb.

### Shared

- Per-platform failure → empty contribution for that platform; fan-out continues.
- Search HTTP should use a short-timeout agent (not listing’s 120s idle).
