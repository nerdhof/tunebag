//! Origin audio download — native HTTP (hearthis, Bandcamp) plus yt-dlp fallback.

mod cookies_sync;
mod hosts;
pub(crate) mod http_client;
mod http_stream;
mod resolvers;
mod ytdlp;

pub use cookies_sync::{
    extract_netscape_from_env, hash_netscape, maybe_emit_origin_cookies, netscape_has_youtube_host,
    normalize_netscape, pooled_cookies_from_state, probe_netscape_normalized,
    probe_youtube_cookies, youtube_cookie_attempt_order, CookieAttemptKind,
    YOUTUBE_COOKIE_PROBE_URL,
};
pub use hosts::{
    permalink_referer, set_ytdlp_cookies_override, ytdlp_cookies_from_env,
    ytdlp_cookies_from_process_env, ytdlp_cookies_override, youtube_anonymous_blocked_error,
    youtube_auth_challenge, YtdlpCookies,
};
pub use http_stream::CANCELLED;
pub use resolvers::resolve_native_stream_url;
pub(crate) use ytdlp::extract_flat_info;

#[derive(Clone, Debug)]
pub struct PooledCookie {
    pub hash: String,
    pub netscape: String,
    pub browser: Option<String>,
    pub user_agent: Option<String>,
}

#[derive(Debug)]
pub struct FetchOutcome {
    pub bytes: Vec<u8>,
    /// Set when a YouTube yt-dlp download used env or pool Netscape cookies.
    pub cookies_netscape: Option<String>,
}

pub fn fetch_audio_bytes(
    source_url: &str,
    on_progress: &mut Option<&mut (dyn FnMut(u64, Option<u64>) -> bool + '_)>,
    pool: &[PooledCookie],
) -> Result<FetchOutcome, String> {
    let (referer, stream_url) = resolve_native_stream_url(source_url);
    if let Some(url) = stream_url {
        let bytes = if let Some(cb) = on_progress.as_deref_mut() {
            http_stream::stream_url_to_bytes(&url, &referer, Some(cb))?
        } else {
            http_stream::stream_url_to_bytes(&url, &referer, None)?
        };
        return Ok(FetchOutcome {
            bytes,
            cookies_netscape: None,
        });
    }

    let env_cookies = ytdlp_cookies_from_env()?;
    if hosts::is_youtube(source_url) {
        return fetch_youtube_via_ytdlp(source_url, env_cookies.as_ref(), pool, on_progress);
    }
    let bytes = ytdlp::fetch_via_ytdlp(source_url, env_cookies.as_ref(), on_progress)?;
    Ok(FetchOutcome {
        bytes,
        cookies_netscape: None,
    })
}

fn fetch_youtube_via_ytdlp(
    source_url: &str,
    env_cookies: Option<&YtdlpCookies>,
    pool: &[PooledCookie],
    on_progress: &mut Option<&mut (dyn FnMut(u64, Option<u64>) -> bool + '_)>,
) -> Result<FetchOutcome, String> {
    let mut last_error = match env_cookies.filter(|c| c.configured()) {
        Some(env) => match ytdlp::fetch_via_ytdlp(source_url, Some(env), on_progress) {
            Ok(bytes) => {
                let cookies_netscape =
                    cookies_sync::netscape_after_env_success(env, !pool.is_empty());
                return Ok(FetchOutcome {
                    bytes,
                    cookies_netscape,
                });
            }
            Err(err) => {
                if !youtube_auth_challenge(&err) {
                    return Err(err);
                }
                err
            }
        },
        None => match ytdlp::fetch_via_ytdlp(source_url, None, on_progress) {
            Ok(bytes) => {
                return Ok(FetchOutcome {
                    bytes,
                    cookies_netscape: None,
                });
            }
            Err(err) => {
                if !youtube_auth_challenge(&err) {
                    return Err(err);
                }
                err
            }
        },
    };

    for entry in pool {
        let normalized = cookies_sync::normalize_netscape(&entry.netscape);
        if normalized.is_empty() {
            continue;
        }
        let tmp = cookies_sync::write_temp_cookiefile(&normalized)?;
        let mut cookies = cookies_sync::ytdlp_cookies_from_netscape_file(tmp.path());
        // Apply mesh UA only when the Event carried an explicit one (no family guess).
        cookies.user_agent = entry
            .user_agent
            .clone()
            .filter(|s| !s.trim().is_empty());
        match ytdlp::fetch_via_ytdlp(source_url, Some(&cookies), on_progress) {
            Ok(bytes) => {
                return Ok(FetchOutcome {
                    bytes,
                    cookies_netscape: Some(normalized),
                });
            }
            Err(err) => {
                if youtube_auth_challenge(&err) {
                    last_error = err;
                    continue;
                }
                return Err(err);
            }
        }
    }

    Err(youtube_anonymous_blocked_error(
        source_url,
        &last_error,
        env_cookies,
    ))
}
