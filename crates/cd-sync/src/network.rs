use crate::{Identity, PairOutcome, PairingError, Store, StoreConfig, TransportLayer};
use cd_proto::SessionControl as Frame;
use cd_transport::identity::IdentityFileError;
use cd_transport::quic::{PeerChannel, QuicEndpoint, TransportError};
use std::future::Future;
use std::net::SocketAddr;
use std::path::Path;
use std::time::Duration;
use tokio::time::timeout;

const PAIR_WINDOW: Duration = Duration::from_secs(crate::DEFAULT_PAIRING_TIMEOUT_SECS);
const CONTROL_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Debug, thiserror::Error)]
pub enum NetworkError {
    #[error(transparent)]
    Transport(#[from] TransportError),
    #[error(transparent)]
    Identity(#[from] IdentityFileError),
    #[error(transparent)]
    Store(#[from] cd_store::store::StoreError),
    #[error(transparent)]
    Pairing(#[from] PairingError),
    #[error("profile path cannot be represented by the device store")]
    ProfilePath,
    #[error("peer or pairing request was denied")]
    Denied,
    #[error("unexpected control frame")]
    Protocol,
    #[error("device request timed out")]
    Timeout(#[from] tokio::time::error::Elapsed),
}

pub struct PairingPrompt {
    pub peer_fingerprint: String,
    pub device_name: String,
    pub code: String,
    pub remote_address: SocketAddr,
}

/// A fully authorized connection. Consumers can open application streams here.
#[derive(Clone)]
pub struct TrustedConnection {
    pub peer_fingerprint: String,
    pub connection: quinn::Connection,
}

pub struct NetworkNode {
    local: TransportLayer,
    socket: QuicEndpoint,
}

impl TransportLayer {
    pub fn open_profile(directory: &Path, name: &str) -> Result<Self, NetworkError> {
        let identity = Identity::load_or_create(directory.join("identity.json"), name)?;
        let file = directory.join("whitelist.json");
        let store = Store::with_config(StoreConfig {
            persistence_path: Some(file.to_str().ok_or(NetworkError::ProfilePath)?.to_owned()),
            auto_save: true,
        });
        store.load_whitelisted_peers()?;
        let mut local = Self::new(identity).with_store(store);
        local.profile = Some(directory.to_owned());
        Ok(local)
    }

    pub fn bind(self, address: SocketAddr) -> Result<NetworkNode, NetworkError> {
        self.bind_with_stream_window(address, None)
    }
    /// Use only when the listener accepts attachments alongside app input.
    pub fn bind_for_control(self, address: SocketAddr) -> Result<NetworkNode, NetworkError> {
        // Unoptimized QUIC can spend hundreds of milliseconds draining a
        // backlog on loopback. Bound the burst in debug builds only. In
        // release, 32 KiB would cap a 50 ms path at about 0.6 MiB/s.
        self.bind_with_stream_window(address, cfg!(debug_assertions).then_some(32 * 1024))
    }

    fn bind_with_stream_window(
        self,
        address: SocketAddr,
        window: Option<u32>,
    ) -> Result<NetworkNode, NetworkError> {
        let socket = cd_transport::Endpoint::new(self.identity.clone())
            .bind_with_stream_window(address, window)?;
        Ok(NetworkNode {
            local: self,
            socket,
        })
    }
}

async fn receive(channel: &mut PeerChannel) -> Result<Frame, NetworkError> {
    match channel.receive::<Frame>().await? {
        Frame::Denied => Err(NetworkError::Denied),
        frame => Ok(frame),
    }
}

async fn deny(mut channel: PeerChannel) -> NetworkError {
    if channel.send(&Frame::Denied).await.is_ok() {
        // A departing peer may close before acknowledging the stream FIN.
        let _ = timeout(Duration::from_secs(1), channel.finish()).await;
    }
    NetworkError::Denied
}

async fn consent(
    channel: &PeerChannel,
    decision: impl Future<Output = bool>,
) -> Result<bool, NetworkError> {
    // A user may still be reading the code when the other screen closes.
    tokio::select! {
        allow = decision => Ok(allow),
        error = channel.closed() => match error {
            quinn::ConnectionError::ApplicationClosed(_) => Err(NetworkError::Denied),
            other => Err(TransportError::Connection(other).into()),
        }
    }
}

impl NetworkNode {
    pub(crate) fn profile(&self) -> Option<&Path> {
        self.local.profile.as_deref()
    }

    pub fn is_peer_trusted(&self, fingerprint: &str) -> bool {
        self.local.is_peer_trusted(fingerprint)
    }

    pub fn fingerprint(&self) -> String {
        self.local.cert_fp()
    }

    pub fn local_addr(&self) -> std::io::Result<SocketAddr> {
        self.socket.local_addr()
    }
    pub async fn wait_idle(&self) {
        self.socket.wait_idle().await
    }

    /// Display this connection's code locally. Grant consent only after comparing both screens.
    pub async fn pair<F, A>(
        &self,
        address: SocketAddr,
        approve: F,
    ) -> Result<PairOutcome, NetworkError>
    where
        F: FnOnce(PairingPrompt) -> A,
        A: Future<Output = bool>,
    {
        timeout(PAIR_WINDOW, async {
            let mut channel = self.socket.connect(address).await?;
            channel.send(&Frame::Pair).await?;
            if !matches!(receive(&mut channel).await?, Frame::Ready) {
                return Err(NetworkError::Protocol);
            }
            let (begin, prompt) = self.prompt(&channel, true)?;
            let peer = prompt.peer_fingerprint.clone();
            let code = prompt.code.clone();
            if !consent(&channel, approve(prompt)).await? {
                return Err(deny(channel).await);
            }
            let machine = self.local.pairing_machine();
            let confirm = machine.pair_finish_initiator(&code, true).await?;
            channel.send(&Frame::Confirm(confirm.clone())).await?;
            let Frame::Paired(ack) = receive(&mut channel).await? else {
                return Err(NetworkError::Protocol);
            };
            let result = machine.pair_complete_initiator(&begin, &peer, &confirm, &ack)?;
            channel.send(&Frame::Complete).await?;
            channel.finish().await?.close(0u32.into(), b"paired");
            Ok(result)
        })
        .await?
    }

    /// Open one pairing window. Ordinary incoming sessions use accept_trusted instead.
    pub async fn accept_pair<F, A>(&self, approve: F) -> Result<PairOutcome, NetworkError>
    where
        F: FnOnce(PairingPrompt) -> A,
        A: Future<Output = bool>,
    {
        timeout(PAIR_WINDOW, async {
            let mut channel = self.socket.accept().await?;
            if !matches!(receive(&mut channel).await?, Frame::Pair) {
                return Err(deny(channel).await);
            }
            let (begin, prompt) = self.prompt(&channel, false)?;
            let code = prompt.code.clone();
            channel.send(&Frame::Ready).await?;
            if !consent(&channel, approve(prompt)).await? {
                return Err(deny(channel).await);
            }
            let Frame::Confirm(confirm) = receive(&mut channel).await? else {
                return Err(NetworkError::Protocol);
            };
            let result = self
                .local
                .pairing_machine()
                .pair_finish_responder(&begin, &confirm, &code)
                .await?;
            channel.send(&Frame::Paired(result.clone())).await?;
            if !matches!(receive(&mut channel).await?, Frame::Complete) {
                return Err(NetworkError::Protocol);
            }
            // The initiator closes after receiving our FIN. Keep the connection
            // alive so a short-lived listener cannot discard its final packet.
            match channel.finish().await?.closed().await {
                quinn::ConnectionError::ApplicationClosed(close)
                    if close.error_code == 0u32.into() => {}
                error => return Err(TransportError::Connection(error).into()),
            }
            Ok(result)
        })
        .await?
    }

    fn prompt(
        &self,
        channel: &PeerChannel,
        initiator: bool,
    ) -> Result<(crate::PairBegin, PairingPrompt), NetworkError> {
        let peer_fingerprint = channel.peer().fingerprint_b58();
        let (begin, code) = self.local.pairing_machine().begin_on_channel(
            &peer_fingerprint,
            channel.pairing_binding(),
            initiator,
        )?;
        Ok((
            begin,
            PairingPrompt {
                peer_fingerprint,
                device_name: channel.peer().device_name.clone(),
                code,
                remote_address: channel.remote_addr(),
            },
        ))
    }

    pub async fn connect_trusted(
        &self,
        address: SocketAddr,
        expected_peer: &str,
    ) -> Result<TrustedConnection, NetworkError> {
        timeout(CONTROL_TIMEOUT, async {
            let mut channel = self.socket.connect(address).await?;
            let peer_fingerprint = channel.peer().fingerprint_b58();
            if expected_peer != peer_fingerprint || !self.local.is_peer_trusted(&peer_fingerprint) {
                return Err(deny(channel).await);
            }
            channel.send(&Frame::Reconnect).await?;
            if !matches!(receive(&mut channel).await?, Frame::Authorized) {
                return Err(NetworkError::Protocol);
            }
            channel.send(&Frame::Complete).await?;
            Ok(TrustedConnection {
                peer_fingerprint,
                connection: channel.finish().await?,
            })
        })
        .await?
    }

    pub async fn accept_trusted(&self) -> Result<TrustedConnection, NetworkError> {
        let mut channel = self.socket.accept().await?;
        timeout(CONTROL_TIMEOUT, async {
            let peer_fingerprint = channel.peer().fingerprint_b58();
            if !matches!(receive(&mut channel).await?, Frame::Reconnect)
                || !self.local.is_peer_trusted(&peer_fingerprint)
            {
                return Err(deny(channel).await);
            }
            channel.send(&Frame::Authorized).await?;
            if !matches!(receive(&mut channel).await?, Frame::Complete) {
                return Err(NetworkError::Protocol);
            }
            Ok(TrustedConnection {
                peer_fingerprint,
                connection: channel.finish().await?,
            })
        })
        .await?
    }
}
