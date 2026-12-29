//! In-memory source for tests (port of Python `FakeSource`, listing + search).

use std::collections::HashMap;

use super::{ArtistListing, ArtistSearchHit, Source, SourceError};

#[derive(Debug, Default, Clone)]
pub struct FakeSource {
    listings: HashMap<String, ArtistListing>,
    /// Hits returned when the query (lowercased) matches as a substring of the key,
    /// or when the key is `*` (wildcard for any non-empty query).
    search_hits: Vec<(String, ArtistSearchHit)>,
}

impl FakeSource {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn add_listing(&mut self, artist_url: &str, listing: ArtistListing) {
        self.listings
            .insert(artist_url.trim_end_matches('/').to_string(), listing);
    }

    /// Register a search hit under a lowercase query key (`*` = any query).
    pub fn add_search_hit(&mut self, query_key: &str, hit: ArtistSearchHit) {
        self.search_hits
            .push((query_key.trim().to_ascii_lowercase(), hit));
    }
}

impl Source for FakeSource {
    fn list_uploads(&self, artist_url: &str) -> Result<ArtistListing, SourceError> {
        let key = artist_url.trim_end_matches('/');
        self.listings
            .get(key)
            .cloned()
            .ok_or_else(|| SourceError(format!("unknown artist URL: {artist_url}")))
    }

    fn search_artists(
        &self,
        query: &str,
        limit: usize,
    ) -> Result<Vec<ArtistSearchHit>, SourceError> {
        let q = query.trim().to_ascii_lowercase();
        if q.is_empty() {
            return Ok(vec![]);
        }
        let mut out = Vec::new();
        for (key, hit) in &self.search_hits {
            if key == "*" || key.contains(&q) || q.contains(key.as_str()) {
                out.push(hit.clone());
                if out.len() >= limit {
                    break;
                }
            }
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source::Platform;

    #[test]
    fn keys_ignore_trailing_slash() {
        let mut fake = FakeSource::new();
        fake.add_listing(
            "https://soundcloud.com/a/",
            ArtistListing {
                platform: Platform::SoundCloud,
                platform_id: "1".into(),
                name: "A".into(),
                url: "https://soundcloud.com/a".into(),
                image_url: None,
                uploads: vec![],
            },
        );
        assert_eq!(fake.list_uploads("https://soundcloud.com/a").unwrap().name, "A");
        assert!(fake.list_uploads("https://soundcloud.com/b").is_err());
    }

    #[test]
    fn search_hits_by_query_key() {
        let mut fake = FakeSource::new();
        fake.add_search_hit(
            "ping",
            ArtistSearchHit {
                platform: Platform::SoundCloud,
                platform_id: "1".into(),
                name: "Pingipung".into(),
                url: "https://soundcloud.com/pingipung".into(),
                image_url: None,
                description: None,
                followers: None,
                track_count: None,
            },
        );
        let hits = fake.search_artists("Pingipung", 10).unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].name, "Pingipung");
        assert!(fake.search_artists("zzz", 10).unwrap().is_empty());
    }
}
