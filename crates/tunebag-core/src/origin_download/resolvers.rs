use serde_json::Value;

use super::hosts::{is_bandcamp_track, is_hearthis, permalink_referer};

const HTTP_TIMEOUT_SECS: u64 = 120;

/// Return `(referer, direct_stream_url)` when a native resolver applies.
pub fn resolve_native_stream_url(source_url: &str) -> (String, Option<String>) {
    let referer = permalink_referer(source_url);
    if is_hearthis(source_url) {
        if let Some(stream) = resolve_hearthis_stream(source_url) {
            return (referer, Some(stream));
        }
    }
    if is_bandcamp_track(source_url) {
        if let Some(stream) = resolve_bandcamp_track_stream(source_url) {
            return (referer, Some(stream));
        }
    }
    (referer, None)
}

fn resolve_hearthis_stream(source_url: &str) -> Option<String> {
    let api_url = hearthis_api_url(source_url)?;
    let body = http_get_text(&api_url).ok()?;
    parse_hearthis_stream_json(&body)
}

fn resolve_bandcamp_track_stream(source_url: &str) -> Option<String> {
    let html = http_get_text(source_url).ok()?;
    parse_bandcamp_stream_from_html(&html)
}

pub(crate) fn hearthis_api_url(source_url: &str) -> Option<String> {
    let parsed = super::hosts::url::parse(source_url).ok()?;
    let path = parsed.path().trim_matches('/');
    let mut parts = path.split('/');
    let username = parts.next()?.trim();
    let slug = parts.next()?.trim();
    if username.is_empty() || slug.is_empty() {
        return None;
    }
    Some(format!(
        "https://api-v2.hearthis.at/{username}/{slug}/"
    ))
}

pub(crate) fn parse_hearthis_stream_json(body: &str) -> Option<String> {
    let data: Value = serde_json::from_str(body).ok()?;
    let stream_url = data.get("stream_url")?.as_str()?;
    if stream_url.starts_with("http") {
        Some(stream_url.to_string())
    } else {
        None
    }
}

pub(crate) fn parse_data_attr(html: &str, attr: &str) -> Option<Value> {
    let pattern = format!(r#"{attr}=""#);
    let start = html.find(&pattern)?;
    let rest = &html[start + pattern.len()..];
    let end = rest.find('"')?;
    let raw = &rest[..end];
    let unescaped = html_unescape(raw);
    serde_json::from_str(&unescaped).ok()
}

fn html_unescape(s: &str) -> String {
    s.replace("&quot;", "\"")
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&#39;", "'")
}

pub(crate) fn parse_bandcamp_stream_from_html(html: &str) -> Option<String> {
    let tralbum = parse_data_attr(html, "data-tralbum")?;
    let trackinfo = tralbum.get("trackinfo")?.as_array()?;
    let first = trackinfo.first()?;
    let file_info = first.get("file")?.as_object()?;
    if file_info.is_empty() {
        return None;
    }
    let mut keys: Vec<&String> = file_info.keys().collect();
    keys.sort_by(|a, b| b.cmp(a));
    for key in keys {
        if let Some(url) = file_info.get(key).and_then(|v| v.as_str()) {
            if url.starts_with("http") {
                return Some(url.to_string());
            }
        }
    }
    None
}

fn http_get_text(url: &str) -> Result<String, String> {
    let response = ureq::get(url)
        .timeout(std::time::Duration::from_secs(HTTP_TIMEOUT_SECS))
        .call()
        .map_err(|e| e.to_string())?;
    let status = response.status();
    if status != 200 {
        return Err(format!("HTTP {status}"));
    }
    response.into_string().map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    const BC_HTML: &str = r#"<html><body><div data-tralbum="{&quot;trackinfo&quot;:[{&quot;file&quot;:{&quot;mp3-128&quot;:&quot;https://cdn.example/a.mp3&quot;,&quot;mp3-v0&quot;:&quot;https://cdn.example/b.mp3&quot;}}]}"></div></body></html>"#;

    #[test]
    fn hearthis_api_url_from_permalink() {
        assert_eq!(
            hearthis_api_url("https://hearthis.at/user/track-slug/"),
            Some("https://api-v2.hearthis.at/user/track-slug/".into())
        );
    }

    #[test]
    fn hearthis_json_stream_url() {
        let json = r#"{"stream_url":"https://cdn.hearthis.at/s.mp3"}"#;
        assert_eq!(
            parse_hearthis_stream_json(json).as_deref(),
            Some("https://cdn.hearthis.at/s.mp3")
        );
    }

    #[test]
    fn bandcamp_picks_highest_quality_key() {
        let url = parse_bandcamp_stream_from_html(BC_HTML).unwrap();
        assert_eq!(url, "https://cdn.example/b.mp3");
    }

    #[test]
    fn parse_data_attr_decodes_entities() {
        let v = parse_data_attr(BC_HTML, "data-tralbum").unwrap();
        assert!(v.get("trackinfo").is_some());
    }
}