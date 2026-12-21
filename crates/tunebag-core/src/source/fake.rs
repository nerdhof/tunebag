//! In-memory source for tests (port of Python `FakeSource`, listing only).

use std::collections::HashMap;

use super::{ArtistListing, Source, SourceError};

#[derive(Debug, Default, Clone)]
pub struct FakeSource {
    listings: HashMap<String, ArtistListing>,
}

impl FakeSource {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn add_listing(&mut self, artist_url: &str, listing: ArtistListing) {
        self.listings
            .insert(artist_url.trim_end_matches('/').to_string(), listing);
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
}
