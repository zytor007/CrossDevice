//! Opt-in, workspace-scoped DNS-SD. All records are untrusted routing hints.
//! Only the existing QUIC handshake can authorize a transfer.
use super::Output;
use cd_sync::TransportLayer;
use mdns_sd::{
    instance_name_unescaped, DaemonEvent, ResolvedService, ScopedIp, ServiceDaemon, ServiceEvent,
    ServiceInfo,
};
use serde::Serialize;
use serde_json::json;
use std::{
    collections::BTreeMap,
    error::Error,
    io::{self, BufRead},
    net::SocketAddr,
    time::Duration,
};

const TYPES: [&str; 2] = ["_cd-pair._udp.local.", "_cd-files._udp.local."];
const SERVICES: [&str; 2] = ["pair", "files"];

#[derive(Serialize, PartialEq, Eq, Debug)]
struct Candidate {
    id: String,
    service: &'static str,
    name: String,
    platform: String,
    address: SocketAddr,
    addresses: Vec<SocketAddr>,
    // A local match only. Never import a fingerprint or a trust decision from TXT.
    fingerprint: String,
}

fn hint(nonce: &str, fingerprint: &str) -> String {
    blake3::hash(format!("crossdevice-discovery-v1/{nonce}/{fingerprint}").as_bytes()).to_hex()
        [..32]
        .to_string()
}

fn display(name: &str) -> String {
    name.chars()
        .filter(|c| {
            !c.is_control() && !matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
        })
        .take(48)
        .collect::<String>()
        .trim()
        .to_owned()
}

fn candidate(
    index: usize,
    info: &ResolvedService,
    local: &str,
    peers: &[String],
) -> Option<Candidate> {
    let prop = |k| info.get_property_val_str(k).unwrap_or_default();
    let nonce = prop("nonce");
    let tag = prop("hint");
    let legacy = index == 0 && prop("v").is_empty() && nonce.is_empty() && tag.is_empty();
    if !legacy
        && (prop("v") != "1"
            || nonce.len() != 24
            || tag.len() != 32
            || !nonce
                .bytes()
                .chain(tag.bytes())
                .all(|b| b.is_ascii_hexdigit())
            || hint(nonce, local) == tag)
    {
        return None;
    }
    let name = if legacy {
        display(&instance_name_unescaped(info.get_fullname()))
    } else {
        display(prop("name"))
    };
    if name.is_empty() || info.get_port() == 0 {
        return None;
    }
    let mut addresses = Vec::new();
    for ip in info.get_addresses() {
        let addr = ip.to_ip_addr();
        if addr.is_multicast()
            || addr.is_loopback()
            || addr.is_unspecified()
            || matches!(addr, std::net::IpAddr::V4(v) if v.is_broadcast())
            || matches!(addr, std::net::IpAddr::V6(v) if v.to_ipv4_mapped().is_some())
            || (prop("family") == "4" && addr.is_ipv6())
            || (prop("family") == "6" && addr.is_ipv4())
        {
            continue;
        }
        let mut endpoint = SocketAddr::new(addr, info.get_port());
        if let (SocketAddr::V6(v6), ScopedIp::V6(scoped)) = (&mut endpoint, ip) {
            if v6.ip().is_unicast_link_local() {
                let scope = scoped.scope_id().index;
                if scope == 0 {
                    continue;
                }
                v6.set_scope_id(scope);
            }
        }
        addresses.push(endpoint);
    }
    addresses.sort_unstable();
    addresses.dedup();
    addresses.truncate(16);
    let address = *addresses.first()?;
    let platform = match prop("os") {
        "macos" => "macOS",
        "windows" => "Windows",
        "linux" => "Linux",
        _ => "Bonjour",
    };
    Some(Candidate {
        id: info.get_fullname().into(),
        name,
        platform: platform.into(),
        address,
        addresses,
        service: SERVICES[index],
        fingerprint: peers
            .iter()
            .find(|p| hint(nonce, p) == tag)
            .cloned()
            .unwrap_or_default(),
    })
}

struct Publisher {
    daemon: ServiceDaemon,
    registrations: [Option<String>; 2],
    nonce: String,
    name: String,
    fingerprint: String,
}

impl Publisher {
    fn set(&mut self, index: usize, value: &str) -> Result<(), Box<dyn Error>> {
        if let Some(key) = self.registrations[index].take() {
            self.daemon.unregister(&key)?;
        }
        if value == "off" {
            return Ok(());
        }
        let bind: SocketAddr = value.parse()?;
        // Never expose a test/loopback or interface-specific listener on other networks.
        if !bind.ip().is_unspecified() || bind.port() == 0 {
            return Ok(());
        }
        let tag = hint(&self.nonce, &self.fingerprint);
        let txt = [
            ("v", "1"),
            ("os", std::env::consts::OS),
            ("name", self.name.as_str()),
            ("nonce", &self.nonce),
            ("hint", &tag),
            ("family", if bind.is_ipv4() { "4" } else { "6" }),
        ];
        let mut info = ServiceInfo::new(
            TYPES[index],
            &format!(
                "{}-{}",
                self.name.chars().take(12).collect::<String>(),
                &self.nonce[..6]
            ),
            &format!("cd-{}.local.", self.nonce),
            "",
            bind.port(),
            &txt[..],
        )?
        .enable_addr_auto();
        info.set_host_ttl(20)?;
        info.set_other_ttl(20)?;
        let key = info.get_fullname().to_string();
        self.daemon.register(info)?;
        self.registrations[index] = Some(key);
        Ok(())
    }
}
impl Drop for Publisher {
    fn drop(&mut self) {
        for key in self.registrations.iter().flatten() {
            if let Ok(ack) = self.daemon.unregister(key) {
                let _ = ack.recv_timeout(Duration::from_millis(250));
            }
        }
        if let Ok(ack) = self.daemon.shutdown() {
            let _ = ack.recv_timeout(Duration::from_millis(300));
        }
    }
}

pub(super) async fn run(local: TransportLayer, out: Output) -> Result<(), Box<dyn Error>> {
    let mut publisher = Publisher {
        daemon: ServiceDaemon::new()?,
        registrations: [None, None],
        nonce: hex::encode(rand::random::<[u8; 12]>()),
        name: display(&local.identity.certificate.device_name),
        fingerprint: local.cert_fp(),
    };
    let daemon = &publisher.daemon;
    daemon.set_ip_check_interval(3)?;
    let mut streams = [daemon.browse(TYPES[0])?, daemon.browse(TYPES[1])?];
    let changes = daemon.monitor()?;
    let mut refresh = false;
    let (tx, mut rx) = tokio::sync::mpsc::channel(16);
    std::thread::spawn(move || {
        for line in io::stdin().lock().lines().map_while(Result::ok) {
            if tx.blocking_send(line).is_err() {
                break;
            }
        }
    });
    let mut records = BTreeMap::<String, _>::new();
    let mut previous = None;
    let mut tick = tokio::time::interval(Duration::from_millis(300));
    let mut trust_check = tokio::time::interval(Duration::from_secs(2));
    let mut trusted = local.trusted_peers()?;
    let closed = super::workspace_closed(out);
    tokio::pin!(closed);
    loop {
        tokio::select! {
            _=tokio::signal::ctrl_c()=>break,
            _= &mut closed =>break,
            line=rx.recv()=>{
                let Some(line)=line else {break};
                if line=="refresh" {
                    refresh=true;
                }else if let Some((kind,value))=line.split_once(' '){
                    if let Some(i)=SERVICES.iter().position(|x|*x==kind){publisher.set(i,value)?;}
                }
            },
            _=trust_check.tick()=>trusted=local.trusted_peers().unwrap_or_default(),
            _=tick.tick()=>{
                for event in changes.try_iter().take(64) {
                    if matches!(event,DaemonEvent::IpAdd(_)|DaemonEvent::IpDel(_)) {refresh=true;}
                }
                if refresh {
                    refresh=false;
                    // Forget prior interface hints immediately. Verify cached instances
                    // so lost goodbye packets do not keep stale routes indefinitely.
                    for name in records.keys().take(128) {
                        let _=publisher.daemon.verify(name.clone(), Duration::from_secs(4));
                    }
                    for (i,stream) in streams.iter_mut().enumerate(){
                        publisher.daemon.stop_browse(TYPES[i])?;
                        *stream=publisher.daemon.browse(TYPES[i])?;
                    }
                    records.clear();
                    previous=Some(vec![]);
                    out.event(json!({"event":"nearby","devices":[]}));
                    continue;
                }
                for (i,stream) in streams.iter().enumerate(){
                    for event in stream.try_iter().take(128){
                        match event {
                            ServiceEvent::ServiceResolved(info)=>{
                                let key=info.get_fullname().to_string();
                                if records.len()<128 || records.contains_key(&key){records.insert(key,(i,info));}
                            }
                            ServiceEvent::ServiceRemoved(_,key)=>{records.remove(&key);}
                            _=>{}
                        }
                    }
                }
                let devices:Vec<_>=records.values().filter_map(|(i,r)|candidate(*i,r,&publisher.fingerprint,&trusted)).collect();
                if previous.as_ref()!=Some(&devices) {
                    out.event(json!({"event":"nearby","devices":devices}));
                    previous=Some(devices);
                }
            }
        }
    }
    Ok(())
}
