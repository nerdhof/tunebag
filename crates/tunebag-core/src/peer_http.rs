//! Minimal blocking HTTP/1.1 over (optional) TLS for the Peer wire.
//!
//! * Client: `http://` or `https://`. HTTPS **does not verify the server cert** — this is
//!   Python's `tofu_httpx_client` (`verify=False`) for the pairing window, where trust comes
//!   from the PIN + signed transcript and the cert is pinned afterwards. Never use it for
//!   Peer meet (mTLS with a pinned cert, ticket 05).
//! * Server: HTTPS with this Device's own TLS cert, thread per connection, one request per
//!   connection (`Connection: close`). No client-certificate auth yet (pairing routes are
//!   open on the Python listener too); ticket 05 adds the pinned-client gate for Event pull.
//!
//! Deliberately tiny: JSON bodies, `Content-Length` (and chunked on read), no keep-alive.

use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, OnceLock};
use std::thread::JoinHandle;
use std::time::Duration;

use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{verify_tls12_signature, verify_tls13_signature, CryptoProvider};
use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, ServerName, UnixTime};
use rustls::{
    ClientConfig, ClientConnection, DigitallySignedStruct, ServerConfig, ServerConnection,
    SignatureScheme, StreamOwned,
};
use serde_json::Value;

const IO_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_HEADER_BYTES: usize = 64 * 1024;
const MAX_BODY_BYTES: usize = 1024 * 1024;

fn provider() -> Arc<CryptoProvider> {
    // `ring` has no post-quantum key exchange, which is what the deprecation note is about;
    // Peer links are LAN TLS 1.2/1.3 with ECDSA P-256 Device certs.
    #[allow(deprecated)]
    fn ring_provider() -> CryptoProvider {
        rustls::crypto::ring::default_provider()
    }
    static PROVIDER: OnceLock<Arc<CryptoProvider>> = OnceLock::new();
    PROVIDER
        .get_or_init(|| Arc::new(ring_provider()))
        .clone()
}

trait Duplex: Read + Write + Send {}
impl<T: Read + Write + Send> Duplex for T {}

// --- message framing (shared) -------------------------------------------------------------

struct Message {
    start: String,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl Message {
    fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(k, _)| k == name)
            .map(|(_, v)| v.as_str())
    }
}

fn invalid(msg: impl Into<String>) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, msg.into())
}

fn read_line_limited<R: BufRead>(r: &mut R, budget: &mut usize) -> io::Result<String> {
    let mut line = String::new();
    let n = r.read_line(&mut line)?;
    if n == 0 {
        return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "connection closed"));
    }
    *budget = budget
        .checked_sub(n)
        .ok_or_else(|| invalid("HTTP header block too large"))?;
    Ok(line.trim_end_matches(['\r', '\n']).to_string())
}

/// `eof_body`: a response without `Content-Length` / chunking ends at connection close.
fn read_message<R: BufRead>(r: &mut R, eof_body: bool) -> io::Result<Message> {
    let mut budget = MAX_HEADER_BYTES;
    let start = read_line_limited(r, &mut budget)?;
    let mut headers = Vec::new();
    loop {
        let line = read_line_limited(r, &mut budget)?;
        if line.is_empty() {
            break;
        }
        let (name, value) = line
            .split_once(':')
            .ok_or_else(|| invalid("malformed HTTP header"))?;
        headers.push((name.trim().to_ascii_lowercase(), value.trim().to_string()));
    }
    let mut msg = Message {
        start,
        headers,
        body: Vec::new(),
    };
    if msg
        .header("transfer-encoding")
        .is_some_and(|v| v.eq_ignore_ascii_case("chunked"))
    {
        msg.body = read_chunked(r)?;
    } else if let Some(len) = msg.header("content-length") {
        let len: usize = len.parse().map_err(|_| invalid("bad Content-Length"))?;
        if len > MAX_BODY_BYTES {
            return Err(invalid("HTTP body too large"));
        }
        msg.body = vec![0; len];
        r.read_exact(&mut msg.body)?;
    } else if eof_body {
        let mut body = Vec::new();
        match r.take(MAX_BODY_BYTES as u64 + 1).read_to_end(&mut body) {
            Ok(_) => {}
            // TLS peers that just drop the socket: take what arrived.
            Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => {}
            Err(e) => return Err(e),
        }
        if body.len() > MAX_BODY_BYTES {
            return Err(invalid("HTTP body too large"));
        }
        msg.body = body;
    }
    Ok(msg)
}

fn read_chunked<R: BufRead>(r: &mut R) -> io::Result<Vec<u8>> {
    let mut body = Vec::new();
    loop {
        let mut budget = MAX_HEADER_BYTES;
        let size_line = read_line_limited(r, &mut budget)?;
        let size_hex = size_line.split(';').next().unwrap_or("").trim();
        let size = usize::from_str_radix(size_hex, 16).map_err(|_| invalid("bad chunk size"))?;
        if size == 0 {
            // Trailers until the blank line.
            while !read_line_limited(r, &mut budget)?.is_empty() {}
            return Ok(body);
        }
        if body.len() + size > MAX_BODY_BYTES {
            return Err(invalid("HTTP body too large"));
        }
        let at = body.len();
        body.resize(at + size, 0);
        r.read_exact(&mut body[at..])?;
        let mut crlf = [0u8; 2];
        r.read_exact(&mut crlf)?;
    }
}

// --- client -------------------------------------------------------------------------------

pub struct HttpResponse {
    pub status: u16,
    pub body: Vec<u8>,
}

impl HttpResponse {
    pub fn json(&self) -> Option<Value> {
        serde_json::from_slice(&self.body).ok()
    }
}

struct ParsedUrl {
    https: bool,
    host: String,
    port: u16,
    path: String,
}

fn parse_url(url: &str) -> io::Result<ParsedUrl> {
    let (https, rest) = if let Some(rest) = url.strip_prefix("https://") {
        (true, rest)
    } else if let Some(rest) = url.strip_prefix("http://") {
        (false, rest)
    } else {
        return Err(invalid(format!("unsupported Peer URL scheme: {url}")));
    };
    let (authority, path) = match rest.find('/') {
        Some(i) => (&rest[..i], &rest[i..]),
        None => (rest, "/"),
    };
    let default_port = if https { 443 } else { 80 };
    let (host, port) = if let Some(v6) = authority.strip_prefix('[') {
        let (host, tail) = v6.split_once(']').ok_or_else(|| invalid("bad IPv6 host"))?;
        let port = tail
            .strip_prefix(':')
            .map(|p| p.parse::<u16>())
            .transpose()
            .map_err(|_| invalid("bad port"))?;
        (host.to_string(), port.unwrap_or(default_port))
    } else if let Some((host, port)) = authority.rsplit_once(':') {
        (
            host.to_string(),
            port.parse::<u16>().map_err(|_| invalid("bad port"))?,
        )
    } else {
        (authority.to_string(), default_port)
    };
    if host.is_empty() {
        return Err(invalid("Peer URL has no host"));
    }
    Ok(ParsedUrl {
        https,
        host,
        port,
        path: path.to_string(),
    })
}

/// Accepts any server cert but still checks the handshake signature (TOFU window only).
#[derive(Debug)]
struct TofuVerifier(Arc<CryptoProvider>);

impl ServerCertVerifier for TofuVerifier {
    fn verify_server_cert(
        &self,
        _end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls12_signature(message, cert, dss, &self.0.signature_verification_algorithms)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls13_signature(message, cert, dss, &self.0.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.0.signature_verification_algorithms.supported_schemes()
    }
}

fn tofu_client_config() -> Arc<ClientConfig> {
    static CONFIG: OnceLock<Arc<ClientConfig>> = OnceLock::new();
    CONFIG
        .get_or_init(|| {
            let provider = provider();
            let config = ClientConfig::builder_with_provider(provider.clone())
                .with_safe_default_protocol_versions()
                .expect("ring provider supports the default TLS versions")
                .dangerous()
                .with_custom_certificate_verifier(Arc::new(TofuVerifier(provider)))
                .with_no_client_auth();
            Arc::new(config)
        })
        .clone()
}

fn connect(parsed: &ParsedUrl) -> io::Result<Box<dyn Duplex>> {
    let addr = (parsed.host.as_str(), parsed.port)
        .to_socket_addrs()?
        .next()
        .ok_or_else(|| invalid("Peer host did not resolve"))?;
    let tcp = TcpStream::connect_timeout(&addr, IO_TIMEOUT)?;
    tcp.set_read_timeout(Some(IO_TIMEOUT))?;
    tcp.set_write_timeout(Some(IO_TIMEOUT))?;
    if !parsed.https {
        return Ok(Box::new(tcp));
    }
    let name = ServerName::try_from(parsed.host.clone())
        .map_err(|_| invalid("Peer host is not a valid TLS server name"))?;
    let conn = ClientConnection::new(tofu_client_config(), name)
        .map_err(|e| io::Error::other(e.to_string()))?;
    Ok(Box::new(StreamOwned::new(conn, tcp)))
}

/// One request. `body` is sent as `application/json`.
pub fn request(method: &str, url: &str, body: Option<&Value>) -> io::Result<HttpResponse> {
    let parsed = parse_url(url)?;
    let mut stream = connect(&parsed)?;
    let payload = body.map(|b| b.to_string());
    let mut head = format!(
        "{method} {} HTTP/1.1\r\nHost: {}:{}\r\nAccept: application/json\r\nConnection: close\r\n",
        parsed.path, parsed.host, parsed.port
    );
    if let Some(p) = &payload {
        head.push_str(&format!(
            "Content-Type: application/json\r\nContent-Length: {}\r\n",
            p.len()
        ));
    }
    head.push_str("\r\n");
    stream.write_all(head.as_bytes())?;
    if let Some(p) = &payload {
        stream.write_all(p.as_bytes())?;
    }
    stream.flush()?;

    let mut reader = BufReader::new(stream);
    let msg = read_message(&mut reader, true)?;
    let status = msg
        .start
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| invalid(format!("bad HTTP status line: {}", msg.start)))?;
    Ok(HttpResponse {
        status,
        body: msg.body,
    })
}

// --- server -------------------------------------------------------------------------------

pub struct Request {
    pub method: String,
    pub path: String,
    pub body: Vec<u8>,
}

pub struct Response {
    pub status: u16,
    pub body: Vec<u8>,
}

impl Response {
    pub fn json(status: u16, value: &Value) -> Self {
        Self {
            status,
            body: value.to_string().into_bytes(),
        }
    }

    /// FastAPI error shape (`{"detail": "..."}`), which Python's `_http_error_detail` reads.
    pub fn detail(status: u16, detail: &str) -> Self {
        Self::json(status, &serde_json::json!({ "detail": detail }))
    }
}

pub type Handler = dyn Fn(&Request) -> Response + Send + Sync;

/// This Device's TLS identity as a server (`device_tls` cert + PKCS#8 key PEM).
pub fn server_config(cert_pem: &str, key_pem: &str) -> Result<Arc<ServerConfig>, String> {
    let certs = CertificateDer::pem_slice_iter(cert_pem.as_bytes())
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| format!("Device TLS cert: {e}"))?;
    let key = PrivateKeyDer::from_pem_slice(key_pem.as_bytes())
        .map_err(|e| format!("Device TLS key: {e}"))?;
    let config = ServerConfig::builder_with_provider(provider())
        .with_safe_default_protocol_versions()
        .map_err(|e| e.to_string())?
        .with_no_client_auth()
        .with_single_cert(certs, key)
        .map_err(|e| e.to_string())?;
    Ok(Arc::new(config))
}

pub struct PeerServer {
    addr: SocketAddr,
    stop: Arc<AtomicBool>,
    active: Arc<AtomicUsize>,
    accept: Option<JoinHandle<()>>,
}

struct ActiveGuard(Arc<AtomicUsize>);

impl Drop for ActiveGuard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

impl PeerServer {
    pub fn start(
        bind: SocketAddr,
        tls: Arc<ServerConfig>,
        handler: Arc<Handler>,
    ) -> io::Result<Self> {
        let listener = TcpListener::bind(bind)?;
        let addr = listener.local_addr()?;
        let stop = Arc::new(AtomicBool::new(false));
        let active = Arc::new(AtomicUsize::new(0));
        let accept = {
            let (stop, active) = (stop.clone(), active.clone());
            std::thread::Builder::new()
                .name("tunebag-peer-listener".into())
                .spawn(move || {
                    for conn in listener.incoming() {
                        if stop.load(Ordering::SeqCst) {
                            break;
                        }
                        let Ok(tcp) = conn else { continue };
                        active.fetch_add(1, Ordering::SeqCst);
                        let guard = ActiveGuard(active.clone());
                        let (tls, handler) = (tls.clone(), handler.clone());
                        let spawned = std::thread::Builder::new()
                            .name("tunebag-peer-conn".into())
                            .spawn(move || {
                                let _guard = guard;
                                let _ = serve_connection(tcp, tls, &*handler);
                                // Host callbacks run here, never under a lock of ours.
                                crate::notice::flush();
                            });
                        // A failed spawn drops the closure (and its guard) with the socket.
                        let _ = spawned;
                    }
                })?
        };
        Ok(Self {
            addr,
            stop,
            active,
            accept: Some(accept),
        })
    }

    pub fn local_addr(&self) -> SocketAddr {
        self.addr
    }
}

impl Drop for PeerServer {
    /// Stop accepting, then give in-flight requests a moment to finish so the bag is quiet
    /// when the session ends. Never blocks on a stuck connection.
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        // Wake the blocking `accept`.
        let wake = if self.addr.ip().is_unspecified() {
            SocketAddr::from((Ipv4Addr::LOCALHOST, self.addr.port()))
        } else {
            self.addr
        };
        let _ = TcpStream::connect_timeout(&wake, Duration::from_millis(500));
        if let Some(handle) = self.accept.take() {
            let _ = handle.join();
        }
        let deadline = std::time::Instant::now() + Duration::from_secs(2);
        while self.active.load(Ordering::SeqCst) > 0 && std::time::Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

fn status_text(status: u16) -> &'static str {
    match status {
        200 => "OK",
        400 => "Bad Request",
        404 => "Not Found",
        405 => "Method Not Allowed",
        _ => "Error",
    }
}

fn serve_connection(tcp: TcpStream, tls: Arc<ServerConfig>, handler: &Handler) -> io::Result<()> {
    tcp.set_read_timeout(Some(IO_TIMEOUT))?;
    tcp.set_write_timeout(Some(IO_TIMEOUT))?;
    let conn = ServerConnection::new(tls).map_err(|e| io::Error::other(e.to_string()))?;
    let mut reader = BufReader::new(StreamOwned::new(conn, tcp));

    let response = match read_message(&mut reader, false) {
        Ok(msg) => {
            let mut parts = msg.start.split_whitespace();
            match (parts.next(), parts.next()) {
                (Some(method), Some(target)) => {
                    let path = target.split_once('?').map_or(target, |(path, _query)| path);
                    handler(&Request {
                        method: method.to_string(),
                        path: path.to_string(),
                        body: msg.body,
                    })
                }
                _ => Response::detail(400, "malformed request line"),
            }
        }
        Err(e) if e.kind() == io::ErrorKind::InvalidData => Response::detail(400, &e.to_string()),
        Err(e) => return Err(e),
    };

    let stream = reader.get_mut();
    let head = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        response.status,
        status_text(response.status),
        response.body.len()
    );
    stream.write_all(head.as_bytes())?;
    stream.write_all(&response.body)?;
    stream.conn.send_close_notify();
    stream.flush()?;
    let _ = stream.sock.shutdown(std::net::Shutdown::Write);
    Ok(())
}
