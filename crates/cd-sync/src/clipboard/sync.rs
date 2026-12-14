use super::*;
use cd_proto::collaboration::TextSyncFrame as Packet;
use tokio::sync::mpsc;
use tokio::time::{interval, timeout, Instant};

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields, untagged)]
pub enum Command {
    Change { text: String },
    Applied { serial: u64, applied: bool },
}

pub enum Notice {
    Ready,
    Apply { serial: u64, text: String },
    Receipt(bool),
    Filtered,
}

async fn send(tx: &mut quinn::SendStream, frame: Packet) -> Result<()> {
    timeout(Duration::from_secs(3), write_frame(tx, &frame))
        .await
        .map_err(|_| FAILED)?
        .map_err(|_| FAILED)
}

async fn read(mut rx: quinn::RecvStream) -> Result<(quinn::RecvStream, Packet)> {
    let packet = read_frame(&mut rx).await.map_err(|_| FAILED)?;
    Ok((rx, packet))
}

pub async fn run(
    node: &NetworkNode,
    session: &TrustedConnection,
    host: bool,
    both: bool,
    mut commands: mpsc::Receiver<String>,
    mut publish: impl FnMut(Notice),
) -> Result<()> {
    let (mut tx, mut rx) = if host {
        session.connection.accept_bi().await
    } else {
        session.connection.open_bi().await
    }
    .map_err(|_| FAILED)?;
    let hello = Packet::Hello { version: 1, both };
    // A joining stream must write first to be visible to accept_bi().
    send(&mut tx, hello).await?;
    match read_frame(&mut rx).await.map_err(|_| PROTOCOL)? {
        Packet::Hello {
            version: 1,
            both: other,
        } if both == other => {}
        _ => return Err(PROTOCOL),
    }
    trusted(node, session)?;
    publish(Notice::Ready);
    let mut sent = 0;
    let mut received = 0;
    let mut sending = false;
    let mut applying = false;
    let mut recent = std::collections::VecDeque::<(Instant, String)>::new();
    let mut last = Instant::now();
    let mut tick = interval(Duration::from_secs(1));
    // Do not cancel a partial read when a local change or timer wins.
    let next = read(rx);
    tokio::pin!(next);
    loop {
        trusted(node, session)?;
        let mut change = None;
        tokio::select! {
            _=tick.tick()=>{
                if last.elapsed()>Duration::from_secs(5){return Err(FAILED);}
                send(&mut tx,Packet::Ping).await?;
            },
            packet=&mut next=>{
                let (rx,packet)=packet?;
                next.set(read(rx));
                last=Instant::now();
                match packet {
                    Packet::Ping=>{},
                    Packet::Change{serial,text} if (host||both)&& !applying && serial==received+1=>{
                        received=serial;
                        change=Some((true,text));
                    }
                    Packet::Receipt{serial,applied} if sending && serial==sent=>{
                        sending=false;
                        publish(Notice::Receipt(applied));
                    }
                    _=>return Err(PROTOCOL),
                }
            },
            line=commands.recv()=>{
                let Some(line)=line else{return Err(DENIED)};
                let command:Command=serde_json::from_str(&line).map_err(|_|DENIED)?;
                match command {
                    Command::Change{text} if !host||both=>change=Some((false,text)),
                    Command::Applied{serial,applied} if applying && serial==received=>{
                        applying=false;
                        send(&mut tx,Packet::Receipt{serial,applied}).await?;
                    }
                    _=>return Err(DENIED),
                }
            }
        }
        if let Some((incoming, text)) = change {
            trusted(node, session)?;
            let digest = check(&text, "").ok().filter(|h| {
                !recent
                    .iter()
                    .any(|(time, old)| old == h && time.elapsed() < Duration::from_secs(10))
            });
            if let Some(hash) = digest.filter(|_| !sending && !applying) {
                recent.push_back((Instant::now(), hash));
                if recent.len() > 32 {
                    recent.pop_front();
                }
                if incoming {
                    applying = true;
                    publish(Notice::Apply {
                        serial: received,
                        text,
                    });
                } else {
                    sent += 1;
                    sending = true;
                    send(&mut tx, Packet::Change { serial: sent, text }).await?;
                }
            } else if incoming {
                send(
                    &mut tx,
                    Packet::Receipt {
                        serial: received,
                        applied: false,
                    },
                )
                .await?;
            } else {
                publish(Notice::Filtered);
            }
        }
    }
}
