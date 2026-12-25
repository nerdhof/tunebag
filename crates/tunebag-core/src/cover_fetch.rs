//! Origin cover URL fallbacks (Python `cover_cache.py`).
//!
//! Pure URL rewrite + HTTP fetch with injectable GET for tests. Peer pull and
//! catalog extras live in `cover_hydrate`, the only caller.

use std::io::Read;

use regex::Regex;
use std::sync::OnceLock;

use crate::origin_download::http_client::shared_agent;

/// OLAK / video thumbs often advertise maxresdefault that 404s; try smaller sizes.
const YOUTUBE_THUMB_VARIANTS: &[&str] = &[
    "maxresdefault",
    "sddefault",
    "hqdefault",
    "mqdefault",
    "default",
];

const HEARTHIS_SIZE_VARIANTS: &[&str] = &[
    "w800_h800",
    "w500_h500",
    "w400_h400",
    "w200_h200",
    "w160_h160",
];
const HEARTHIS_TINY_SIZE_VARIANTS: &[&str] = &["w80_h80", "w40_h40"];
const HEARTHIS_SLUG_SIZE_VARIANTS: &[&str] = &[
    "w880_h880",
    "w640_h640",
    "w440_h440",
    "w320_h320",
    "w160_h160",
];

fn hearthis_size_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"w\d+_h\d+").expect("hearthis size re"))
}

fn hearthis_size_q_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(w\d+_h\d+_)(?:c[0-9a-f]+_)?(q\d+_ptrue_v2_)").expect("hearthis size_q re")
    })
}

fn hearthis_embedded_slug_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(/image_track/\d+/)(w\d+_h\d+_)(q\d+_ptrue_v2_(?:m\d+)?----cropped_)([a-f0-9]{32})([a-zA-Z][\w-]*)(\.jpg(?:\?.*)?)$",
        )
        .expect("hearthis embedded slug re")
    })
}

fn hearthis_img_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r#"https://img\.hearthis\.at/[^\s"'<>\\]+"#).expect("hearthis img re")
    })
}

fn hearthis_track_id_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"/image_track/(\d+)/").expect("hearthis track id re"))
}

fn hearthis_uploads_id_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"/uploads/(\d+)/").expect("hearthis uploads id re"))
}

fn hearthis_dim_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"w(\d+)(?:_h(\d+))?").expect("hearthis dim re"))
}

fn hearthis_overlay_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"_btrue_|_o\d+_").expect("hearthis overlay re"))
}

fn youtube_video_id_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^[A-Za-z0-9_-]{11}$").expect("youtube video id re"))
}

/// Alternate YouTube thumb filenames when the primary URL 404s.
pub(crate) fn youtube_cover_fallback_urls(url: &str) -> Vec<String> {
    let found = YOUTUBE_THUMB_VARIANTS.iter().find(|name| url.contains(*name));
    let Some(found) = found else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for alt in YOUTUBE_THUMB_VARIANTS {
        if alt == found {
            continue;
        }
        let candidate = url.replacen(found, alt, 1);
        if candidate != url && !out.iter().any(|u| u == &candidate) {
            out.push(candidate);
        }
    }
    out
}

/// `i.ytimg.com/vi/{id}/…` thumbs when OLAK `s_p` playlist art is dead.
pub(crate) fn youtube_vi_cover_urls(video_id: &str) -> Vec<String> {
    if !youtube_video_id_re().is_match(video_id) {
        return Vec::new();
    }
    YOUTUBE_THUMB_VARIANTS
        .iter()
        .map(|name| format!("https://i.ytimg.com/vi/{video_id}/{name}.jpg"))
        .collect()
}

fn hearthis_rewrite_size(url: &str, size: &str, start: usize, end: usize, matched: &str) -> Option<String> {
    if size == matched {
        return None;
    }
    let mut candidate = String::with_capacity(url.len() - matched.len() + size.len());
    candidate.push_str(&url[..start]);
    candidate.push_str(size);
    candidate.push_str(&url[end..]);
    if candidate == url {
        None
    } else {
        Some(candidate)
    }
}

/// Alternate hearthis artwork sizes / slug forms when the primary URL 403s.
pub(crate) fn hearthis_cover_fallback_urls(url: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut add = |candidate: Option<String>| {
        if let Some(c) = candidate {
            if !out.iter().any(|u| u == &c) {
                out.push(c);
            }
        }
    };

    let size_match = hearthis_size_re().find(url);
    if let Some(m) = size_match {
        for alt in HEARTHIS_SIZE_VARIANTS {
            add(hearthis_rewrite_size(url, alt, m.start(), m.end(), m.as_str()));
        }
    }

    if let Some(caps) = hearthis_size_q_re().captures(url) {
        let g1 = caps.get(1).unwrap();
        let g2 = caps.get(2).unwrap();
        for size in HEARTHIS_SLUG_SIZE_VARIANTS {
            let mut candidate = String::new();
            candidate.push_str(&url[..g1.start()]);
            candidate.push_str(&format!("{size}_c3a3a3a_"));
            candidate.push_str(g2.as_str());
            candidate.push_str(&url[g2.end()..]);
            add(if candidate != url {
                Some(candidate)
            } else {
                None
            });
        }
    }

    if let Some(caps) = hearthis_embedded_slug_re().captures(url) {
        // groups: 1=prefix, 2=size_, 3=q…cropped_, 4=hash, 5=slug, 6=.jpg…
        let g2 = caps.get(2).unwrap();
        let g3 = caps.get(3).unwrap().as_str();
        let g4 = caps.get(4).unwrap().as_str();
        let g5 = caps.get(5).unwrap().as_str();
        let g6 = caps.get(6).unwrap().as_str();
        for size in HEARTHIS_SLUG_SIZE_VARIANTS {
            let mut candidate = String::new();
            candidate.push_str(&url[..g2.start()]);
            candidate.push_str(&format!("{g5}----{size}_c3a3a3a_"));
            candidate.push_str(g3);
            candidate.push_str(g4);
            candidate.push_str(g5);
            candidate.push_str(g6);
            add(Some(candidate));
        }
    }

    if let Some(m) = size_match {
        for alt in HEARTHIS_TINY_SIZE_VARIANTS {
            add(hearthis_rewrite_size(url, alt, m.start(), m.end(), m.as_str()));
        }
    }
    out
}

pub(crate) fn hearthis_track_id_from_cover_url(url: &str) -> Option<String> {
    hearthis_track_id_re()
        .captures(url)
        .and_then(|c| c.get(1).map(|m| m.as_str().to_string()))
}

pub(crate) fn is_hearthis_page_url(url: &str) -> bool {
    let host = url
        .split("://")
        .nth(1)
        .unwrap_or(url)
        .split('/')
        .next()
        .unwrap_or("")
        .split('@')
        .next_back()
        .unwrap_or("")
        .to_ascii_lowercase();
    // strip optional userinfo already handled; drop port
    let host = host.split(':').next().unwrap_or(&host);
    host == "hearthis.at" || host.ends_with(".hearthis.at")
}

fn hearthis_page_url_score(url: &str) -> (i32, i32, i32) {
    let overlay = if hearthis_overlay_re().is_match(url) { -2 } else { 0 };
    let Some(caps) = hearthis_dim_re().captures(url) else {
        return (overlay, 0, 0);
    };
    let width: i32 = caps
        .get(1)
        .and_then(|m| m.as_str().parse().ok())
        .unwrap_or(0);
    let height: i32 = caps
        .get(2)
        .and_then(|m| m.as_str().parse().ok())
        .unwrap_or(width);
    let ratio = if height != 0 {
        width as f64 / height as f64
    } else {
        0.0
    };
    let square = if (0.7..=1.3).contains(&ratio) { 1 } else { 0 };
    (overlay + square, width * height, width)
}

/// Ranked `img.hearthis.at` artwork URLs scraped from a track page.
pub(crate) fn hearthis_cover_urls_from_html(
    html: &str,
    track_id: Option<&str>,
    cover_url: Option<&str>,
) -> Vec<String> {
    let uploads_id = cover_url.and_then(|u| {
        hearthis_uploads_id_re()
            .captures(u)
            .and_then(|c| c.get(1).map(|m| m.as_str().to_string()))
    });

    let mut track_scored: Vec<((i32, i32, i32), String)> = Vec::new();
    let mut user_scored: Vec<((i32, i32, i32), String)> = Vec::new();
    let mut seen = std::collections::HashSet::new();

    for raw in hearthis_img_re().find_iter(html) {
        let candidate = raw
            .as_str()
            .trim_end_matches(|c| matches!(c, ')' | '.' | ',' | ';' | '"' | '\''));
        if !seen.insert(candidate.to_string()) {
            continue;
        }
        if candidate.contains("/image_track/") {
            if let Some(tid) = track_id {
                if !candidate.contains(&format!("/image_track/{tid}/")) {
                    continue;
                }
            }
            track_scored.push((hearthis_page_url_score(candidate), candidate.to_string()));
            continue;
        }
        if !candidate.contains("/image_user/") {
            continue;
        }
        if let Some(ref uid) = uploads_id {
            if !candidate.contains(&format!("/uploads/{uid}/")) {
                continue;
            }
        }
        user_scored.push((hearthis_page_url_score(candidate), candidate.to_string()));
    }

    track_scored.sort_by(|a, b| b.0.cmp(&a.0));
    user_scored.sort_by(|a, b| b.0.cmp(&a.0));
    let scored = if track_scored.is_empty() {
        user_scored
    } else {
        track_scored.extend(user_scored);
        track_scored
    };
    scored.into_iter().map(|(_, u)| u).collect()
}

fn cover_needs_origin_header(url: &str) -> bool {
    let host = url
        .split("://")
        .nth(1)
        .unwrap_or("")
        .split('/')
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    let host = host.split(':').next().unwrap_or(&host);
    host == "img.hearthis.at" || host.ends_with(".hearthis.at")
}

fn read_body(resp: ureq::Response) -> Result<Vec<u8>, String> {
    let mut bytes = Vec::new();
    resp.into_reader()
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    Ok(bytes)
}

/// Default HTTP GET for cover bytes (403 → Origin retry for hearthis CDN).
pub(crate) fn default_cover_fetcher(url: &str) -> Result<Vec<u8>, String> {
    let agent = shared_agent();
    match agent.get(url).call() {
        Ok(resp) => read_body(resp),
        Err(ureq::Error::Status(403, _)) if cover_needs_origin_header(url) => {
            let resp = agent
                .get(url)
                .set("Origin", "https://hearthis.at")
                .call()
                .map_err(|e| e.to_string())?;
            read_body(resp)
        }
        Err(e) => Err(e.to_string()),
    }
}

/// Try primary URL (+ YouTube/hearthis rewrites) then `extra_urls`, then hearthis page scrape.
pub(crate) fn fetch_with_fallbacks(
    url: Option<&str>,
    page_url: Option<&str>,
    extra_urls: &[String],
    fetch: &dyn Fn(&str) -> Result<Vec<u8>, String>,
) -> Option<Vec<u8>> {
    let mut candidates: Vec<String> = Vec::new();
    if let Some(u) = url.filter(|u| !u.is_empty()) {
        candidates.push(u.to_string());
        for candidate in youtube_cover_fallback_urls(u)
            .into_iter()
            .chain(hearthis_cover_fallback_urls(u))
        {
            if !candidates.iter().any(|c| c == &candidate) {
                candidates.push(candidate);
            }
        }
    }
    for candidate in extra_urls {
        if !candidate.is_empty() && !candidates.iter().any(|c| c == candidate) {
            candidates.push(candidate.clone());
        }
    }
    if candidates.is_empty() {
        return None;
    }

    if let Some(data) = try_candidates(&candidates, fetch) {
        return Some(data);
    }

    if let Some(primary) = url.filter(|u| !u.is_empty()) {
        let page_candidates = hearthis_page_candidates(primary, page_url, &candidates, fetch);
        if let Some(data) = try_candidates(&page_candidates, fetch) {
            return Some(data);
        }
    }
    None
}

fn try_candidates(
    candidates: &[String],
    fetch: &dyn Fn(&str) -> Result<Vec<u8>, String>,
) -> Option<Vec<u8>> {
    for candidate in candidates {
        match fetch(candidate) {
            Ok(data) if !data.is_empty() => return Some(data),
            _ => continue,
        }
    }
    None
}

fn hearthis_page_candidates(
    cover_url: &str,
    page_url: Option<&str>,
    tried: &[String],
    fetch: &dyn Fn(&str) -> Result<Vec<u8>, String>,
) -> Vec<String> {
    let Some(page_url) = page_url.filter(|u| is_hearthis_page_url(u)) else {
        return Vec::new();
    };
    let Ok(html_bytes) = fetch(page_url) else {
        return Vec::new();
    };
    let html = String::from_utf8_lossy(&html_bytes);
    let track_id = hearthis_track_id_from_cover_url(cover_url);
    let scraped = hearthis_cover_urls_from_html(html.as_ref(), track_id.as_deref(), Some(cover_url));
    scraped
        .into_iter()
        .filter(|c| !tried.iter().any(|t| t == c))
        .collect()
}

/// YouTube `vi/{id}` extras from catalog Mix tracks / platform_id (Python `_youtube_vi_cover_urls`).
pub(crate) fn youtube_vi_extras_for_mix(platform: &str, platform_id: &str, track_ids: &[String]) -> Vec<String> {
    if platform != "youtube" {
        return Vec::new();
    }
    let mut video_ids: Vec<&str> = Vec::new();
    for id in track_ids {
        if !id.is_empty() && !video_ids.contains(&id.as_str()) {
            video_ids.push(id.as_str());
        }
    }
    if !platform_id.is_empty() && !video_ids.contains(&platform_id) {
        video_ids.push(platform_id);
    }
    let mut out = Vec::new();
    for video_id in video_ids {
        let urls = youtube_vi_cover_urls(video_id);
        if urls.is_empty() {
            continue;
        }
        for u in urls {
            if !out.iter().any(|x| x == &u) {
                out.push(u);
            }
        }
        break;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::collections::HashMap;

    #[test]
    fn youtube_cover_fallback_rewrites_sizes() {
        let primary = "https://i9.ytimg.com/s_p/OLAK/maxresdefault.jpg";
        let alts = youtube_cover_fallback_urls(primary);
        assert!(alts.iter().any(|u| u.contains("sddefault")));
        assert!(alts.iter().any(|u| u.contains("hqdefault")));
        assert!(!alts.iter().any(|u| u.contains("maxresdefault")));
    }

    #[test]
    fn youtube_vi_cover_urls_rejects_olak() {
        assert!(youtube_vi_cover_urls("OLAKxxxxxxxx").is_empty());
        let urls = youtube_vi_cover_urls("abcdefghijk");
        assert_eq!(urls.len(), YOUTUBE_THUMB_VARIANTS.len());
        assert!(urls[0].starts_with("https://i.ytimg.com/vi/abcdefghijk/"));
    }

    #[test]
    fn hearthis_cover_fallback_urls_rewrites_sizes() {
        let primary = concat!(
            "https://img.hearthis.at/0/2/7/_/uploads/8338/image_track/14724007/",
            "w200_h200_q70_ptrue_v2_m1792104379----cropped_1792104376720.jpg",
            "?m=1792104379"
        );
        let alts = hearthis_cover_fallback_urls(primary);
        assert!(alts[0].starts_with(
            "https://img.hearthis.at/0/2/7/_/uploads/8338/image_track/14724007/w800_h800_"
        ));
        assert!(alts.iter().any(|u| u.contains("w500_h500")));
        assert!(alts.iter().any(|u| u.contains("w80_h80")));
        let i500 = alts.iter().position(|u| u.contains("w500_h500")).unwrap();
        let i80 = alts.iter().position(|u| u.contains("w80_h80")).unwrap();
        assert!(i80 > i500);
        assert!(alts.iter().all(|u| !u.contains("w200_h200")));
        assert!(alts.iter().all(|u| u.ends_with("?m=1792104379")));
        assert!(hearthis_cover_fallback_urls("https://hearthis.at/thumb/7.jpg").is_empty());
    }

    #[test]
    fn hearthis_cover_fallback_urls_slug_prefixed() {
        let primary = concat!(
            "https://img.hearthis.at/3/t/s/_/uploads/8338/image_track/41425/",
            "w800_h800_q70_ptrue_v2_----cropped_",
            "4b659f1bc4eac1f057fec60b35cfac70naughtylist3.jpg"
        );
        let alts = hearthis_cover_fallback_urls(primary);
        let slug = concat!(
            "https://img.hearthis.at/3/t/s/_/uploads/8338/image_track/41425/",
            "naughtylist3----w640_h640_c3a3a3a_q70_ptrue_v2_----cropped_",
            "4b659f1bc4eac1f057fec60b35cfac70naughtylist3.jpg"
        );
        assert!(alts.iter().any(|u| u == slug));
        let i_slug = alts.iter().position(|u| u == slug).unwrap();
        let i80 = alts.iter().position(|u| u.contains("w80_h80")).unwrap();
        assert!(i_slug < i80);
    }

    #[test]
    fn fetch_with_fallbacks_uses_youtube_alt_after_primary_404() {
        let primary = "https://i.ytimg.com/vi/x/maxresdefault.jpg";
        let alt = "https://i.ytimg.com/vi/x/sddefault.jpg";
        let hits = RefCell::new(Vec::new());
        let mut map = HashMap::new();
        map.insert(alt.to_string(), b"jpeg".to_vec());
        let fetch = |url: &str| -> Result<Vec<u8>, String> {
            hits.borrow_mut().push(url.to_string());
            map.get(url)
                .cloned()
                .ok_or_else(|| format!("HTTP 404"))
        };
        let data = fetch_with_fallbacks(Some(primary), None, &[], &fetch).unwrap();
        assert_eq!(data, b"jpeg");
        assert_eq!(hits.borrow()[0], primary);
        assert!(hits.borrow().iter().any(|u| u == alt));
    }

    #[test]
    fn is_hearthis_page_url_host() {
        assert!(is_hearthis_page_url("https://hearthis.at/user/track/"));
        assert!(is_hearthis_page_url("https://www.hearthis.at/x"));
        // Same predicate as Python (any *.hearthis.at); callers pass track permalinks.
        assert!(is_hearthis_page_url("https://img.hearthis.at/x.jpg"));
        assert!(!is_hearthis_page_url("https://example.com/hearthis.at"));
    }
}
