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
    net::{IpAddr, SocketAddr},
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

// A DNS-SD record can include VPN and virtual adapters from the other
// machine. Prefer a directly attached subnet, without attempting a connection.
#[derive(Clone, Debug, Eq, Ord, PartialEq, PartialOrd)]
struct Network {
    ip: IpAddr,
    prefix: u8,
    index: Option<u32>,
}

fn networks() -> io::Result<Vec<Network>> {
    let mut list = Vec::new();
    for interface in if_addrs::get_if_addrs()? {
        if interface.is_loopback() || !interface.is_oper_up() || interface.is_p2p() {
            continue;
        }
        let prefix = match &interface.addr {
            if_addrs::IfAddr::V4(v) => v.prefixlen,
            if_addrs::IfAddr::V6(v) => v.prefixlen,
        };
        list.push(Network {
            ip: interface.ip(),
            prefix,
            index: interface.index,
        });
    }
    list.sort_unstable();
    Ok(list)
}

fn order_addresses(addresses: &mut Vec<SocketAddr>, nets: &[Network]) {
    addresses.sort_unstable_by_key(|&addr| {
        let mut direct = 0;
        for net in nets {
            let bits = match (addr, net.ip) {
                (SocketAddr::V4(a), IpAddr::V4(b)) => {
                    (u32::from(*a.ip()) ^ u32::from(b)).leading_zeros()
                }
                (SocketAddr::V6(a), IpAddr::V6(b))
                    if a.scope_id() == 0 || Some(a.scope_id()) == net.index =>
                {
                    (u128::from(*a.ip()) ^ u128::from(b)).leading_zeros()
                }
                _ => continue,
            };
            if bits >= u32::from(net.prefix) {
                direct = direct.max(net.prefix);
            }
        }
        let link = match addr.ip() {
            IpAddr::V4(ip) => ip.is_link_local(),
            IpAddr::V6(ip) => ip.is_unicast_link_local(),
        };
        (
            direct == 0,
            link,
            addr.is_ipv6(),
            std::cmp::Reverse(direct),
            addr,
        )
    });
    addresses.dedup();
    addresses.truncate(16);
}

// The same local IP can reappear on a different adapter. A cached mDNS
// answer only belongs to the interfaces on which it was observed. Keep
// fallback addresses when the OS or the record has no usable index.
fn current_interface(ip: &ScopedIp, nets: &[Network]) -> bool {
    let live = |index: u32| index == 0 || nets.iter().any(|n| n.index == Some(index));
    if !nets.iter().any(|n| n.index.is_some_and(|i| i != 0)) {
        return true;
    }
    match ip {
        ScopedIp::V4(v) => {
            v.interface_ids().is_empty() || v.interface_ids().iter().any(|i| live(i.index))
        }
        ScopedIp::V6(v) => live(v.scope_id().index),
        _ => true,
    }
}

fn candidate(
    index: usize,
    info: &ResolvedService,
    local: &str,
    peers: &[String],
    nets: &[Network],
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
        if !current_interface(ip, nets)
            || addr.is_multicast()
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
    order_addresses(&mut addresses, nets);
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
    let mut nets = networks().unwrap_or_default();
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
            _=trust_check.tick()=>{
                trusted=local.trusted_peers().unwrap_or_default();
                // A subnet or interface can change without an IP add/delete event.
                if let Ok(now) = networks() {
                    if nets != now { nets = now; refresh = true; }
                }
            },
            _=tick.tick()=>{
                for event in changes.try_iter().take(64) {
                    if matches!(event,DaemonEvent::IpAdd(_)|DaemonEvent::IpDel(_)) {refresh=true;}
                }
                if refresh {
                    refresh=false;
                    if let Ok(now) = networks() { nets = now; }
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
                let devices:Vec<_>=records.values().filter_map(|(i,r)|candidate(*i,r,&publisher.fingerprint,&trusted,&nets)).collect();
                if previous.as_ref()!=Some(&devices) {
                    out.event(json!({"event":"nearby","devices":devices}));
                    previous=Some(devices);
                }
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_address_on_a_new_interface_does_not_reuse_old_discovery() {
        use mdns_sd::{InterfaceId, ScopedIpV4};
        let ip = |index| {
            ScopedIp::V4(ScopedIpV4::new(
                "192.0.2.20".parse().unwrap(),
                InterfaceId {
                    index,
                    name: format!("lan{index}"),
                },
            ))
        };
        let mut host = Network {
            ip: "192.0.2.10".parse().unwrap(),
            prefix: 24,
            index: Some(3),
        };
        assert!(current_interface(&ip(3), std::slice::from_ref(&host)));
        host.index = Some(7);
        assert!(!current_interface(&ip(3), std::slice::from_ref(&host)));
        assert!(current_interface(&ip(7), std::slice::from_ref(&host)));
        assert!(current_interface(&ip(0), std::slice::from_ref(&host)));
        assert!(current_interface(&ip(3), &[]));
        host.index = None;
        assert!(current_interface(&ip(3), &[host]));
    }

    #[test]
    fn prefer_attached_subnets_rerank_after_switch_and_preserve_ipv6_scope() {
        let net = |ip: &str, prefix, index| Network {
            ip: ip.parse().unwrap(),
            prefix,
            index: Some(index),
        };
        let lan: SocketAddr = "192.168.7.14:49181".parse().unwrap();
        let guest: SocketAddr = "10.0.0.7:49181".parse().unwrap();
        let mut routes = vec![guest, lan, lan, "169.254.1.3:49181".parse().unwrap()];
        order_addresses(&mut routes, &[net("192.168.7.11", 24, 1)]);
        assert_eq!(routes[0], lan);
        assert_eq!(routes.len(), 3);
        order_addresses(&mut routes, &[net("10.0.0.1", 24, 2)]);
        assert_eq!(routes[0], guest);
        let mut scoped = vec![
            "[fe80::3%2]:49181".parse().unwrap(),
            "[fe80::3%9]:49181".parse().unwrap(),
        ];
        order_addresses(&mut scoped, &[net("fe80::1", 64, 9)]);
        assert_eq!(scoped[0].to_string(), "[fe80::3%9]:49181");
        assert_eq!(scoped.len(), 2);
        let mut many = (1..32)
            .map(|i| format!("10.1.0.{i}:49181").parse().unwrap())
            .collect::<Vec<_>>();
        many.push(lan);
        order_addresses(&mut many, &[net("192.168.7.1", 24, 1)]);
        assert_eq!(many[0], lan);
        assert_eq!(many.len(), 16);
    }
}
