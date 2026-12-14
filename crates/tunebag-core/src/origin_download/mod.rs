//! Origin audio download — native HTTP (hearthis, Bandcamp) plus yt-dlp fallback.

mod hosts;
mod http_client;
mod http_stream;
mod resolvers;
mod ytdlp;

pub use hosts::{
    permalink_referer, ytdlp_cookies_from_env, youtube_anonymous_blocked_error,
    youtube_auth_challenge, YtdlpCookies,
};
pub use resolvers::resolve_native_stream_url;

pub fn fetch_audio_bytes(
    source_url: &str,
    on_progress: &mut Option<&mut (dyn FnMut(u64, Option<u64>) + '_)>,
) -> Result<Vec<u8>, String> {
    let (referer, stream_url) = resolve_native_stream_url(source_url);
    if let Some(url) = stream_url {
        if let Some(cb) = on_progress.as_deref_mut() {
            return http_stream::stream_url_to_bytes(&url, &referer, Some(cb));
        }
        return http_stream::stream_url_to_bytes(&url, &referer, None);
    }
    let cookies = ytdlp_cookies_from_env()?;
    ytdlp::fetch_via_ytdlp(source_url, cookies.as_ref(), on_progress)
}