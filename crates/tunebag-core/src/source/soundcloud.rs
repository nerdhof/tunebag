//! SoundCloud artist listing (port of `source/soundcloud.py::list_uploads`).

use std::env;
use std::sync::Mutex;

use serde_json::Value;

use super::models::{
    field, optional_release_year, optional_size_bytes, optional_trimmed_str, py_int, py_str, truthy,
    ArtistListing, ArtistSearchHit, Platform, Upload,
};
use super::{http_get_json, http_get_text, http_search_get_json, Source, SourceError};
use crate::origin_download::http_client::shared_agent;

const API: &str = "https://api-v2.soundcloud.com";

/// List own uploads via SoundCloud API (`client_id` from env, ctor, or web-asset scrape).
pub struct SoundCloudSource {
    client_id: Mutex<Option<String>>,
    api: String,
}

impl SoundCloudSource {
    /// `client_id` falls back to `MIXY_SOUNDCLOUD_CLIENT_ID`, then a page scrape on first use.
    pub fn new(client_id: Option<String>) -> Self {
        let client_id = client_id
            .filter(|s| !s.is_empty())
            .or_else(|| env::var("MIXY_SOUNDCLOUD_CLIENT_ID").ok().filter(|s| !s.is_empty()));
        SoundCloudSource {
            client_id: Mutex::new(client_id),
            api: API.to_string(),
        }
    }

    /// Override API base (tests / local mock).
    pub fn with_api(mut self, api: impl Into<String>) -> Self {
        self.api = api.into();
        self
    }

    fn ensure_client_id(&self) -> Result<String, SourceError> {
        if let Some(id) = self.client_id.lock().unwrap().clone() {
            return Ok(id);
        }
        // SoundCloud embeds a client_id in its web assets.
        let home = http_get_text("https://soundcloud.com", &[])?;
        let scripts = asset_script_urls(&home);
        let start = scripts.len().saturating_sub(5);
        for script_url in &scripts[start..] {
            let Ok(resp) = shared_agent().get(script_url).call() else {
                continue;
            };
            let Ok(text) = resp.into_string() else {
                continue;
            };
            if let Some(id) = find_client_id(&text) {
                *self.client_id.lock().unwrap() = Some(id.clone());
                return Ok(id);
            }
        }
        Err(SourceError(
            "SoundCloud client_id not found; set MIXY_SOUNDCLOUD_CLIENT_ID".into(),
        ))
    }
}

impl Source for SoundCloudSource {
    fn search_artists(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        let q = query.trim();
        if q.is_empty() || limit == 0 {
            return Ok(vec![]);
        }
        let client_id = self.ensure_client_id()?;
        let limit_s = limit.to_string();
        let payload = http_search_get_json(
            &format!("{}/search/users", self.api),
            &[("q", q), ("client_id", &client_id), ("limit", &limit_s)],
        )?;
        let collection: &[Value] = match payload.get("collection") {
            Some(Value::Array(a)) => a,
            _ => payload.as_array().map(Vec::as_slice).unwrap_or(&[]),
        };
        let mut hits = Vec::new();
        for user in collection.iter().take(limit) {
            if let Some(hit) = soundcloud_search_hit(user) {
                hits.push(hit);
            }
        }
        Ok(hits)
    }

    fn list_uploads(&self, artist_url: &str) -> Result<ArtistListing, SourceError> {
        let client_id = self.ensure_client_id()?;
        let user = http_get_json(
            &format!("{}/resolve", self.api),
            &[("url", artist_url), ("client_id", &client_id)],
        )?;
        let is_user = field(&user, "kind").as_str() == Some("user") || user.get("username").is_some();
        if !is_user {
            return Err(SourceError(format!(
                "SoundCloud URL is not a user profile: {artist_url}"
            )));
        }
        let id_val = field(&user, "id");
        if id_val.is_null() {
            return Err(SourceError(format!(
                "SoundCloud profile missing id: {artist_url}"
            )));
        }
        let user_id = py_str(id_val);
        let name = ["username", "permalink"]
            .iter()
            .map(|k| field(&user, k))
            .find(|v| truthy(v))
            .map(py_str)
            .unwrap_or_else(|| user_id.clone());
        let canonical = if truthy(field(&user, "permalink_url")) {
            py_str(field(&user, "permalink_url"))
        } else {
            artist_url.to_string()
        };

        let mut uploads = Vec::new();
        let mut next_href = Some(format!(
            "{}/users/{user_id}/tracks?client_id={client_id}&limit=50&linked_partitioning=1",
            self.api
        ));
        while let Some(href) = next_href.take() {
            let payload = http_get_json(&href, &[])?;
            let collection: &[Value] = match payload.get("collection") {
                Some(Value::Array(a)) => a,
                _ => payload.as_array().map(Vec::as_slice).unwrap_or(&[]),
            };
            for item in collection {
                // Own uploads endpoint; skip repost wrappers if present.
                if field(item, "type").as_str() == Some("track-repost") {
                    continue;
                }
                let track = match item.get("track") {
                    Some(t) if t.is_object() => t,
                    _ => item,
                };
                let owner = field(track, "user_id");
                if !owner.is_null() && py_str(owner) != user_id {
                    continue;
                }
                if let Some(upload) = soundcloud_upload(track) {
                    uploads.push(upload);
                }
            }
            next_href = field(&payload, "next_href")
                .as_str()
                .filter(|s| !s.is_empty())
                .map(|href| {
                    if href.contains("client_id=") {
                        href.to_string()
                    } else {
                        let sep = if href.contains('?') { '&' } else { '?' };
                        format!("{href}{sep}client_id={client_id}")
                    }
                });
        }

        Ok(ArtistListing {
            platform: Platform::SoundCloud,
            platform_id: user_id,
            name,
            url: canonical,
            image_url: soundcloud_avatar_url(&user),
            uploads,
        })
    }
}

fn soundcloud_avatar_url(user: &Value) -> Option<String> {
    let raw = field(user, "avatar_url");
    if truthy(raw) {
        let s = py_str(raw);
        if s.starts_with("http") {
            return Some(s);
        }
    }
    None
}

fn soundcloud_search_hit(user: &Value) -> Option<ArtistSearchHit> {
    let id_val = field(user, "id");
    if id_val.is_null() {
        return None;
    }
    let platform_id = py_str(id_val);
    let name = ["username", "permalink"]
        .iter()
        .map(|k| field(user, k))
        .find(|v| truthy(v))
        .map(py_str)
        .unwrap_or_else(|| platform_id.clone());
    let url = if truthy(field(user, "permalink_url")) {
        py_str(field(user, "permalink_url"))
    } else if truthy(field(user, "permalink")) {
        format!("https://soundcloud.com/{}", py_str(field(user, "permalink")))
    } else {
        return None;
    };
    Some(ArtistSearchHit {
        platform: Platform::SoundCloud,
        platform_id,
        name,
        url,
        image_url: soundcloud_avatar_url(user),
        description: optional_trimmed_str(field(user, "description")),
        followers: py_int(field(user, "followers_count")).filter(|n| *n >= 0),
        track_count: py_int(field(user, "track_count")).filter(|n| *n >= 0),
    })
}

/// `src="(https://[^"]+/assets/[^"]+\.js)"` matches, in document order.
fn asset_script_urls(html: &str) -> Vec<String> {
    const NEEDLE: &str = "src=\"https://";
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(pos) = rest.find(NEEDLE) {
        let after = &rest[pos + "src=\"".len()..];
        let Some(end) = after.find('"') else { break };
        let url = &after[..end];
        let ok = url.ends_with(".js")
            && url
                .match_indices("/assets/")
                .any(|(i, _)| i >= "https://".len() + 1 && url.len() > i + "/assets/".len() + ".js".len());
        if ok {
            out.push(url.to_string());
        }
        rest = &after[end + 1..];
    }
    out
}

fn take_id(s: &str) -> Option<String> {
    let id: String = s.chars().take(32).collect();
    (id.len() == 32 && id.chars().all(|c| c.is_ascii_alphanumeric())).then_some(id)
}

/// `client_id\s*:\s*"([a-zA-Z0-9]{32})"`, else `client_id=([a-zA-Z0-9]{32})`.
fn find_client_id(text: &str) -> Option<String> {
    for (pos, _) in text.match_indices("client_id") {
        let rest = text[pos + "client_id".len()..].trim_start();
        let Some(rest) = rest.strip_prefix(':') else { continue };
        let Some(rest) = rest.trim_start().strip_prefix('"') else { continue };
        if let Some(id) = take_id(rest) {
            if rest[32..].starts_with('"') {
                return Some(id);
            }
        }
    }
    for (pos, _) in text.match_indices("client_id=") {
        if let Some(id) = take_id(&text[pos + "client_id=".len()..]) {
            return Some(id);
        }
    }
    None
}

pub(crate) fn soundcloud_upload(track: &Value) -> Option<Upload> {
    let track_id = field(track, "id");
    let title = field(track, "title");
    let permalink = field(track, "permalink_url");
    let duration_ms = field(track, "duration");
    if track_id.is_null() || !truthy(title) || !truthy(permalink) || duration_ms.is_null() {
        return None;
    }
    Some(Upload {
        platform: Platform::SoundCloud,
        platform_id: py_str(track_id),
        title: py_str(title),
        url: py_str(permalink),
        duration_seconds: py_int(duration_ms)?.div_euclid(1000),
        size_bytes: optional_size_bytes(track),
        cover_url: soundcloud_cover_url(track),
        release_year: optional_release_year(&[
            field(track, "release_date"),
            field(track, "display_date"),
            field(track, "created_at"),
        ]),
        tracks: Vec::new(),
    })
}

fn soundcloud_cover_url(track: &Value) -> Option<String> {
    // Prefer track art; fall back to uploader avatar when artwork_url is null.
    let http = |v: &Value| v.as_str().filter(|s| s.starts_with("http")).map(str::to_string);
    let raw = http(field(track, "artwork_url"))
        .or_else(|| http(field(track, "avatar_url")))
        .or_else(|| http(field(field(track, "user"), "avatar_url")))?;
    // API often returns "-large"; prefer a sharper square for UI.
    if raw.contains("-large.") {
        return Some(raw.replace("-large.", "-t500x500."));
    }
    Some(raw)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn upload_mapping() {
        let t = json!({
            "id": 5, "title": "Mix", "permalink_url": "https://soundcloud.com/a/mix",
            "duration": 3_601_999, "created_at": "2020-01-01T00:00:00Z",
            "artwork_url": "https://i1.sndcdn.com/x-large.jpg",
        });
        let u = soundcloud_upload(&t).unwrap();
        assert_eq!(u.duration_seconds, 3601);
        assert_eq!(u.release_year, Some(2020));
        assert_eq!(u.cover_url.as_deref(), Some("https://i1.sndcdn.com/x-t500x500.jpg"));
        assert!(soundcloud_upload(&json!({"id": 1, "title": "t"})).is_none());
    }

    #[test]
    fn cover_falls_back_to_user_avatar() {
        let t = json!({"artwork_url": null, "user": {"avatar_url": "https://a/u.jpg"}});
        assert_eq!(soundcloud_cover_url(&t).as_deref(), Some("https://a/u.jpg"));
        assert_eq!(soundcloud_cover_url(&json!({})), None);
    }

    #[test]
    fn search_hit_mapping() {
        let u = json!({
            "id": 189103,
            "username": "Pingipung",
            "permalink": "pingipung",
            "permalink_url": "https://soundcloud.com/pingipung",
            "avatar_url": "https://i1.sndcdn.com/avatars-x-large.jpg",
            "description": "  Berlin label  ",
            "followers_count": 1200,
            "track_count": 40,
            "kind": "user",
        });
        let hit = soundcloud_search_hit(&u).unwrap();
        assert_eq!(hit.platform_id, "189103");
        assert_eq!(hit.name, "Pingipung");
        assert_eq!(hit.url, "https://soundcloud.com/pingipung");
        assert!(hit.image_url.unwrap().contains("sndcdn"));
        assert_eq!(hit.description.as_deref(), Some("Berlin label"));
        assert_eq!(hit.followers, Some(1200));
        assert_eq!(hit.track_count, Some(40));
        assert!(soundcloud_search_hit(&json!({"username": "x"})).is_none());
    }

    #[test]
    fn client_id_scrape() {
        let id = "a".repeat(32);
        assert_eq!(find_client_id(&format!(r#"x={{client_id : "{id}"}}"#)), Some(id.clone()));
        assert_eq!(find_client_id(&format!("?client_id={id}&x=1")), Some(id.clone()));
        assert_eq!(find_client_id("client_id:\"short\""), None);
    }

    #[test]
    fn asset_scripts() {
        let html = r#"<script src="https://a-v2.sndcdn.com/assets/0-abc.js"></script>
            <script src="https://a-v2.sndcdn.com/other/x.js"></script>
            <script src="https://a-v2.sndcdn.com/assets/1-def.js"></script>"#;
        assert_eq!(
            asset_script_urls(html),
            vec![
                "https://a-v2.sndcdn.com/assets/0-abc.js",
                "https://a-v2.sndcdn.com/assets/1-def.js"
            ]
        );
    }
}
