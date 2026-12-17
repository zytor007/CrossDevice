use crate::identity::Certificate;
use crate::{tls, Endpoint};
use quinn::{Connection, RecvStream, SendStream};
use rustls::pki_types::CertificateDer;
use serde::{de::DeserializeOwned, Serialize};
use std::net::SocketAddr;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::time::timeout;

const HANDSHAKE: Duration = Duration::from_secs(10);
const MAX_FRAME: usize = 16 * 1024;

#[derive(Debug, thiserror::Error)]
pub enum TransportError {
    #[error("invalid device identity or key binding")]
    Identity,
    #[error("endpoint closed")]
    Closed,
    #[error("handshake timed out")]
    Timeout(#[from] tokio::time::error::Elapsed),
    #[error("TLS: {0}")]
    Tls(#[from] rustls::Error),
    #[error("QUIC crypto configuration: {0}")]
    Crypto(#[from] quinn::crypto::rustls::NoInitialCipherSuite),
    #[error("socket: {0}")]
    Io(#[from] std::io::Error),
    #[error("connect: {0}")]
    Connect(#[from] quinn::ConnectError),
    #[error("connection: {0}")]
    Connection(#[from] quinn::ConnectionError),
    #[error("read: {0}")]
    Read(#[from] quinn::ReadExactError),
    #[error("stream read: {0}")]
    StreamRead(#[from] quinn::ReadError),
    #[error("unexpected data after final control frame")]
    TrailingData,
    #[error("write: {0}")]
    Write(#[from] quinn::WriteError),
    #[error("control stream closed")]
    ClosedStream(#[from] quinn::ClosedStream),
    #[error("control frame too large")]
    FrameSize,
    #[error("control frame: {0}")]
    Frame(#[from] serde_json::Error),
}

pub struct QuicEndpoint {
    socket: quinn::Endpoint,
    certificate: Certificate,
}

impl Endpoint {
    pub fn bind(self, address: SocketAddr) -> Result<QuicEndpoint, TransportError> {
        self.bind_with_stream_window(address, None)
    }

    pub fn bind_with_stream_window(
        self,
        address: SocketAddr,
        window: Option<u32>,
    ) -> Result<QuicEndpoint, TransportError> {
        let (mut server, mut client) = tls::configs(&self.identity)?;
        let mut transport = quinn::TransportConfig::default();
        if let Some(window) = window {
            transport.stream_receive_window(window.into());
        }
        // The pairing dialog can outlast QUIC's default idle timeout.
        transport.keep_alive_interval(Some(Duration::from_secs(5)));
        let transport = std::sync::Arc::new(transport);
        server.transport_config(transport.clone());
        client.transport_config(transport);
        let mut socket = quinn::Endpoint::server(server, address)?;
        socket.set_default_client_config(client);
        Ok(QuicEndpoint {
            socket,
            certificate: self.identity.certificate,
        })
    }
}

impl QuicEndpoint {
    pub fn local_addr(&self) -> std::io::Result<SocketAddr> {
        self.socket.local_addr()
    }
    pub async fn wait_idle(&self) {
        self.socket.wait_idle().await;
    }

    pub async fn connect(&self, address: SocketAddr) -> Result<PeerChannel, TransportError> {
        timeout(HANDSHAKE, async {
            let connection = self.socket.connect(address, "crossdevice.invalid")?.await?;
            let streams = connection.open_bi().await?;
            self.identify(connection, streams, true).await
        })
        .await?
    }

    pub async fn accept(&self) -> Result<PeerChannel, TransportError> {
        let incoming = self.socket.accept().await.ok_or(TransportError::Closed)?;
        timeout(HANDSHAKE, async {
            let connection = incoming.await?;
            let streams = connection.accept_bi().await?;
            self.identify(connection, streams, false).await
        })
        .await?
    }

    async fn identify(
        &self,
        connection: Connection,
        (mut send, mut recv): (SendStream, RecvStream),
        initiator: bool,
    ) -> Result<PeerChannel, TransportError> {
        let chain = connection
            .peer_identity()
            .and_then(|id| id.downcast::<Vec<CertificateDer<'static>>>().ok())
            .ok_or(TransportError::Identity)?;
        let [spki] = chain.as_slice() else {
            return Err(TransportError::Identity);
        };
        let tls_key = tls::peer_key(spki.as_ref())?;
        write_frame(&mut send, &self.certificate).await?;
        let peer: Certificate = read_frame(&mut recv).await?;
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        verify_peer(&self.certificate, &peer, tls_key, now)?;
        let mut binding = [0; 32];
        connection
            .export_keying_material(&mut binding, b"EXPORTER-CrossDevice-pair-v1", b"")
            .map_err(|_| TransportError::Identity)?;
        Ok(PeerChannel {
            connection,
            send,
            recv,
            peer,
            binding,
            initiator,
        })
    }
}

fn verify_peer(
    local: &Certificate,
    peer: &Certificate,
    tls_key: [u8; 32],
    now: u64,
) -> Result<(), TransportError> {
    if !peer.valid_at(now)
        || peer.signing_public_key != Some(tls_key)
        || local.signing_public_key == Some(tls_key)
    {
        return Err(TransportError::Identity);
    }
    Ok(())
}

/// This peer has proved possession of its signing key. Authorization is handled by cd-sync.
pub struct PeerChannel {
    connection: Connection,
    send: SendStream,
    recv: RecvStream,
    peer: Certificate,
    binding: [u8; 32],
    initiator: bool,
}

impl PeerChannel {
    pub async fn closed(&self) -> quinn::ConnectionError {
        self.connection.closed().await
    }

    pub fn remote_addr(&self) -> SocketAddr {
        self.connection.remote_address()
    }

    pub fn peer(&self) -> &Certificate {
        &self.peer
    }
    pub fn pairing_binding(&self) -> [u8; 32] {
        self.binding
    }
    pub async fn send<T: Serialize>(&mut self, message: &T) -> Result<(), TransportError> {
        write_frame(&mut self.send, message).await
    }
    pub async fn receive<T: DeserializeOwned>(&mut self) -> Result<T, TransportError> {
        read_frame(&mut self.recv).await
    }
    pub async fn finish(mut self) -> Result<Connection, TransportError> {
        // Dropping a receive half before its FIN can send STOP_SENDING to a
        // peer which has already delivered the final frame. Drain both halves.
        if self.initiator {
            self.send.finish()?;
        }
        if self.recv.read(&mut [0; 1]).await?.is_some() {
            return Err(TransportError::TrailingData);
        }
        if !self.initiator {
            self.send.finish()?;
        }
        Ok(self.connection)
    }
}

/// Write one length-prefixed JSON frame, bounded to 16 KiB.
pub async fn write_frame<T: Serialize>(
    send: &mut SendStream,
    message: &T,
) -> Result<(), TransportError> {
    let bytes = serde_json::to_vec(message)?;
    if bytes.len() > MAX_FRAME {
        return Err(TransportError::FrameSize);
    }
    send.write_all(&(bytes.len() as u32).to_be_bytes()).await?;
    send.write_all(&bytes).await?;
    Ok(())
}

/// Read one bounded frame. Keep this future alive until it finishes or discard the stream.
pub async fn read_frame<T: DeserializeOwned>(recv: &mut RecvStream) -> Result<T, TransportError> {
    let mut length = [0; 4];
    recv.read_exact(&mut length).await?;
    let length = u32::from_be_bytes(length) as usize;
    if length > MAX_FRAME {
        return Err(TransportError::FrameSize);
    }
    let mut bytes = vec![0; length];
    recv.read_exact(&mut bytes).await?;
    Ok(serde_json::from_slice(&bytes)?)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Identity;

    #[test]
    fn authenticated_key_must_match_a_current_and_distinct_device_certificate() {
        let local = Identity::generate("local").certificate;
        let peer = Identity::generate("peer").certificate;
        let other = Identity::generate("other").certificate;
        let key = peer.signing_public_key.unwrap();
        assert!(verify_peer(&local, &peer, key, peer.issued_at).is_ok());
        assert!(verify_peer(&local, &other, key, other.issued_at).is_err());
        assert!(verify_peer(&peer, &peer, key, peer.issued_at).is_err());
        assert!(verify_peer(&local, &peer, key, peer.expires_at).is_err());
    }
}
