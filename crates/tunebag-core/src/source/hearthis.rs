//! hearthis.at artist listing (port of `source/hearthis.py::list_uploads`).

use serde_json::Value;

use super::artist_urls::urlparse;
use super::models::{
    field, optional_release_year, optional_size_bytes, optional_trimmed_str, py_int, py_str, truthy,
    ArtistListing, ArtistSearchHit, Platform, Upload,
};
use super::{http_get_json, http_search_get_json, Source, SourceError};

const API: &str = "https://api-v2.hearthis.at";
const PAGE_SIZE: usize = 20;

/// List own uploads via the public hearthis.at API v2.
#[derive(Debug, Default, Clone)]
pub struct HearthisSource {
    api: Option<String>,
}

impl HearthisSource {
    pub fn new() -> Self {
        Self::default()
    }

    /// Override API base (tests / local mock).
    pub fn with_api(api: impl Into<String>) -> Self {
        HearthisSource {
            api: Some(api.into()),
        }
    }

    fn api(&self) -> &str {
        self.api.as_deref().unwrap_or(API)
    }
}

impl Source for HearthisSource {
    fn search_artists(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        let q = query.trim();
        if q.is_empty() || limit == 0 {
            return Ok(vec![]);
        }
        let api = self.api();
        let count_s = limit.to_string();
        let payload = http_search_get_json(
            &format!("{api}/search/"),
            &[("type", "user"), ("t", q), ("page", "1"), ("count", &count_s)],
        )?;
        let items: &[Value] = match &payload {
            Value::Array(a) => a,
            Value::Object(o) if o.get("success") == Some(&Value::Bool(false)) => &[],
            _ => &[],
        };
        let mut hits = Vec::new();
        for user in items.iter().take(limit) {
            if let Some(hit) = hearthis_search_hit(user) {
                hits.push(hit);
            }
        }
        Ok(hits)
    }

    fn list_uploads(&self, artist_url: &str) -> Result<ArtistListing, SourceError> {
        let username = hearthis_username(artist_url)?;
        let api = self.api();
        let profile_url = format!("{api}/{username}/");
        let user_data = http_get_json(&profile_url, &[])?;
        let id = field(&user_data, "id");
        let platform_id = if truthy(id) {
            py_str(id)
        } else {
            username.clone()
        };
        let name = first_truthy_str(&user_data, &["username", "permalink"]).unwrap_or(username.clone());
        let canonical = match field(&user_data, "permalink_url") {
            v if truthy(v) => py_str(v),
            _ => format!("https://hearthis.at/{username}/"),
        };

        let mut uploads = Vec::new();
        let mut page = 1u32;
        loop {
            let page_s = page.to_string();
            let count_s = PAGE_SIZE.to_string();
            let batch = http_get_json(
                &profile_url,
                &[("type", "tracks"), ("page", &page_s), ("count", &count_s)],
            )?;
            let Some(items) = batch.as_array().filter(|a| !a.is_empty()) else {
                break;
            };
            for item in items {
                if let Some(upload) = hearthis_upload(item, &platform_id, &username) {
                    uploads.push(upload);
                }
            }
            if items.len() < PAGE_SIZE {
                break;
            }
            page += 1;
        }

        Ok(ArtistListing {
            platform: Platform::HearthisAt,
            platform_id,
            name,
            url: format!("{}/", canonical.trim_end_matches('/')),
            image_url: hearthis_avatar_url(&user_data),
            uploads,
        })
    }
}

fn hearthis_avatar_url(user_data: &serde_json::Value) -> Option<String> {
    for key in ["avatar_url_retina", "avatar_url", "thumb_url"] {
        let v = field(user_data, key);
        if truthy(v) {
            let s = py_str(v);
            if s.starts_with("http") {
                return Some(s);
            }
        }
    }
    None
}

fn hearthis_search_hit(user: &Value) -> Option<ArtistSearchHit> {
    let permalink = first_truthy_str(user, &["permalink"]).unwrap_or_default();
    let id = field(user, "id");
    let platform_id = if truthy(id) {
        py_str(id)
    } else if !permalink.is_empty() {
        permalink.clone()
    } else {
        return None;
    };
    let name = first_truthy_str(user, &["username", "permalink"]).unwrap_or_else(|| platform_id.clone());
    let url = match field(user, "permalink_url") {
        v if truthy(v) => {
            let u = py_str(v);
            format!("{}/", u.trim_end_matches('/'))
        }
        _ if !permalink.is_empty() => format!("https://hearthis.at/{permalink}/"),
        _ => return None,
    };
    Some(ArtistSearchHit {
        platform: Platform::HearthisAt,
        platform_id,
        name,
        url,
        image_url: hearthis_avatar_url(user),
        description: optional_trimmed_str(field(user, "description")),
        followers: py_int(field(user, "followers_count"))
            .or_else(|| py_int(field(user, "followers")))
            .filter(|n| *n >= 0),
        track_count: py_int(field(user, "track_count"))
            .or_else(|| py_int(field(user, "tracks_count")))
            .filter(|n| *n >= 0),
    })
}

fn first_truthy_str(obj: &Value, keys: &[&str]) -> Option<String> {
    keys.iter()
        .map(|k| field(obj, k))
        .find(|v| truthy(v))
        .map(py_str)
}

fn hearthis_username(artist_url: &str) -> Result<String, SourceError> {
    let path = urlparse(artist_url).path;
    let trimmed = path.trim_matches('/');
    if trimmed.is_empty() {
        return Err(SourceError(format!(
            "hearthis URL missing username: {artist_url}"
        )));
    }
    Ok(trimmed.split('/').next().unwrap_or(trimmed).to_string())
}

pub(crate) fn hearthis_upload(item: &Value, owner_id: &str, owner_permalink: &str) -> Option<Upload> {
    let user = field(item, "user");
    let user_id = if truthy(field(user, "id")) {
        py_str(field(user, "id"))
    } else {
        String::new()
    };
    let user_permalink = first_truthy_str(user, &["permalink", "username"]).unwrap_or_default();
    if !user_id.is_empty() && user_id != owner_id {
        return None;
    }
    if !user_permalink.is_empty() && user_permalink.to_lowercase() != owner_permalink.to_lowercase() {
        return None;
    }
    let track_id = field(item, "id");
    let title = field(item, "title");
    let permalink = first_truthy_str(item, &["permalink_url", "uri"]);
    if track_id.is_null() || !truthy(title) {
        return None;
    }
    let permalink = permalink?;
    let raw_duration = field(item, "duration");
    if raw_duration.is_null() {
        return None;
    }
    let mut duration_seconds = py_int(raw_duration)?;
    // API usually returns seconds; values that huge are milliseconds.
    if duration_seconds >= 100_000 {
        duration_seconds = duration_seconds.div_euclid(1000);
    }
    Some(Upload {
        platform: Platform::HearthisAt,
        platform_id: py_str(track_id),
        title: py_str(title),
        url: permalink,
        duration_seconds,
        size_bytes: optional_size_bytes(item),
        cover_url: hearthis_cover_url(item),
        release_year: optional_release_year(&[
            field(item, "release_date"),
            field(item, "created"),
            field(item, "created_at"),
            field(item, "date"),
        ]),
        tracks: Vec::new(),
    })
}

fn http_str(v: &Value) -> Option<String> {
    v.as_str().filter(|s| s.starts_with("http")).map(str::to_string)
}

fn hearthis_cover_url(item: &Value) -> Option<String> {
    // Prefer larger art; CoverCache retries sibling wNNN_hNNN sizes on 403.
    for key in ["artwork_url_retina", "artwork_url", "thumb_hires", "thumb"] {
        if let Some(raw) = http_str(field(item, key)) {
            return Some(raw);
        }
    }
    let user = field(item, "user");
    if user.is_object() {
        let avatar = if truthy(field(user, "avatar_url")) {
            field(user, "avatar_url")
        } else {
            field(user, "thumb")
        };
        return http_str(avatar);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn search_hit_mapping() {
        let u = json!({
            "id": "27631",
            "permalink": "mrux",
            "username": "M.RUX",
            "permalink_url": "https://hearthis.at/mrux",
            "avatar_url": "https://img.hearthis.at/a.jpg",
            "description": "DJ / producer",
            "followers_count": 500,
            "track_count": 12,
        });
        let hit = hearthis_search_hit(&u).unwrap();
        assert_eq!(hit.platform_id, "27631");
        assert_eq!(hit.name, "M.RUX");
        assert_eq!(hit.url, "https://hearthis.at/mrux/");
        assert_eq!(hit.image_url.as_deref(), Some("https://img.hearthis.at/a.jpg"));
        assert_eq!(hit.description.as_deref(), Some("DJ / producer"));
        assert_eq!(hit.followers, Some(500));
        assert_eq!(hit.track_count, Some(12));
    }

    #[test]
    fn username_from_url() {
        assert_eq!(hearthis_username("https://hearthis.at/dj/").unwrap(), "dj");
        assert_eq!(hearthis_username("https://hearthis.at/dj/set-1").unwrap(), "dj");
        assert!(hearthis_username("https://hearthis.at/").is_err());
    }

    #[test]
    fn upload_mapping_and_owner_filter() {
        let item = json!({
            "id": 7, "title": "Set", "permalink_url": "https://hearthis.at/dj/set/",
            "duration": 3_600_000, "created_at": "2019-05-01",
            "artwork_url": "https://img/a.jpg",
            "user": {"id": 1, "permalink": "DJ"},
        });
        let u = hearthis_upload(&item, "1", "dj").unwrap();
        assert_eq!(u.platform_id, "7");
        assert_eq!(u.duration_seconds, 3600); // ms → s
        assert_eq!(u.release_year, Some(2019));
        assert_eq!(u.cover_url.as_deref(), Some("https://img/a.jpg"));
        assert!(hearthis_upload(&item, "2", "dj").is_none());
        assert!(hearthis_upload(&item, "1", "other").is_none());
    }

    #[test]
    fn upload_requires_fields() {
        let base = json!({"id": 1, "title": "t", "uri": "https://h/x", "duration": 100});
        assert!(hearthis_upload(&base, "1", "dj").is_some());
        for key in ["id", "title", "uri", "duration"] {
            let mut v = base.clone();
            v.as_object_mut().unwrap().remove(key);
            assert!(hearthis_upload(&v, "1", "dj").is_none(), "{key}");
        }
    }
}
