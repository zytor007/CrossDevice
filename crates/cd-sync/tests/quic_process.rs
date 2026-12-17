use std::path::Path;
use std::process::Stdio;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader, Lines};
use tokio::process::{Child, ChildStdout, Command};
use tokio::time::timeout;

const LIMIT: Duration = Duration::from_secs(15);

struct Peer {
    child: Child,
    lines: Lines<BufReader<ChildStdout>>,
    fingerprint: String,
}

impl Peer {
    async fn start(dir: &Path, args: &[&str]) -> Self {
        Self::launch(dir, args, false).await
    }

    async fn launch(dir: &Path, args: &[&str], events: bool) -> Self {
        Self::launch_pipe(dir, args, events, false).await
    }

    async fn launch_pipe(dir: &Path, args: &[&str], events: bool, workspace: bool) -> Self {
        let mut child = Command::new(env!("CARGO_BIN_EXE_cd-peer"))
            .args(events.then_some("--events"))
            .env(
                "CROSSDEVICE_WORKSPACE_STDIN",
                if workspace { "1" } else { "0" },
            )
            .env("CROSSDEVICE_TEST_BACKGROUND", "1")
            .arg(dir)
            .arg(dir.file_name().unwrap())
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        let lines = BufReader::new(child.stdout.take().unwrap()).lines();
        let mut peer = Self {
            child,
            lines,
            fingerprint: String::new(),
        };
        peer.fingerprint = if events {
            peer.json("identity").await["fingerprint"]
                .as_str()
                .unwrap()
                .to_owned()
        } else {
            peer.field("IDENTITY ").await
        };
        peer
    }

    async fn field(&mut self, prefix: &str) -> String {
        let line = timeout(LIMIT, self.lines.next_line())
            .await
            .expect("peer output timed out")
            .unwrap();
        let Some(line) = line else {
            let mut reason = String::new();
            self.child
                .stderr
                .take()
                .unwrap()
                .read_to_string(&mut reason)
                .await
                .unwrap();
            panic!("peer exited before {prefix}: {reason}");
        };
        line.strip_prefix(prefix)
            .unwrap_or_else(|| panic!("expected {prefix}, got {line}"))
            .to_owned()
    }

    async fn json(&mut self, expected: &str) -> serde_json::Value {
        let line = self.field("").await;
        let event: serde_json::Value = serde_json::from_str(&line).unwrap();
        assert_eq!(event["event"], expected);
        if expected != "clipboard_apply" {
            assert!(!line.contains("clipboard-fixture"));
        }
        event
    }

    async fn answer(&mut self, code: &str) {
        self.child
            .stdin
            .as_mut()
            .unwrap()
            .write_all(format!("{code}\n").as_bytes())
            .await
            .unwrap();
    }

    async fn exit(self, success: bool) -> String {
        let out = timeout(LIMIT, self.child.wait_with_output())
            .await
            .expect("peer did not exit")
            .unwrap();
        let stderr = String::from_utf8(out.stderr).unwrap();
        assert_eq!(out.status.success(), success, "{stderr}");
        stderr
    }
}

async fn pair(alice: &Path, bob: &Path, approve: bool) -> (String, String) {
    let mut server = Peer::start(bob, &["pair-listen", "127.0.0.1:0"]).await;
    let addr = server.field("LISTENING ").await;
    let mut client = Peer::start(alice, &["pair", &addr]).await;
    let (server_prompt, client_prompt) =
        tokio::join!(server.field("COMPARE "), client.field("COMPARE "));
    let (server_code, server_peer) = server_prompt.split_once(' ').unwrap();
    let (client_code, client_peer) = client_prompt.split_once(' ').unwrap();
    assert_eq!(server_code, client_code);
    assert_eq!(client_code.len(), 6);
    assert!(client_code.bytes().all(|c| c.is_ascii_digit()));
    assert_eq!(server_peer, client.fingerprint);
    assert_eq!(client_peer, server.fingerprint);
    server.answer(client_code).await;
    client.answer(if approve { server_code } else { "" }).await;
    if approve {
        let (accepted, paired) = tokio::join!(server.field("PAIRED "), client.field("PAIRED "));
        assert_eq!(accepted, client.fingerprint);
        assert_eq!(paired, server.fingerprint);
    }
    let ids = (client.fingerprint.clone(), server.fingerprint.clone());
    let (server_result, client_result) = tokio::join!(server.exit(approve), client.exit(approve));
    if !approve {
        assert!(server_result.contains("denied"), "{server_result}");
        assert!(client_result.contains("denied"), "{client_result}");
    }
    ids
}

async fn reconnect(
    alice: &Path,
    bob: &Path,
    ids: &(String, String),
    expected_peer: &str,
    success: bool,
) {
    let mut listener = Peer::start(bob, &["listen", "127.0.0.1:0"]).await;
    assert_eq!(listener.fingerprint, ids.1);
    let addr = listener.field("LISTENING ").await;
    let mut client = Peer::start(alice, &["connect", &addr, expected_peer]).await;
    assert_eq!(client.fingerprint, ids.0);
    if success {
        assert_eq!(client.field("CONNECTED ").await, ids.1);
        assert_eq!(listener.field("CONNECTED ").await, ids.0);
    }
    let (server_result, client_result) = tokio::join!(listener.exit(success), client.exit(success));
    if !success {
        assert!(server_result.contains("denied"), "{server_result}");
        assert!(client_result.contains("denied"), "{client_result}");
    }
}

#[tokio::test]
async fn separate_processes_pair_restart_reconnect_and_revoke() {
    let directory = tempfile::tempdir().unwrap();
    let alice = directory.path().join("Alice");
    let bob = directory.path().join("Bob");
    let ids = pair(&alice, &bob, true).await;
    reconnect(&alice, &bob, &ids, &ids.1, true).await;
    reconnect(&alice, &bob, &ids, &ids.0, false).await;
    let mut listening = Peer::start(&bob, &["listen", "127.0.0.1:0"]).await;
    let addr = listening.field("LISTENING ").await;
    Peer::start(&bob, &["forget", &ids.0])
        .await
        .exit(true)
        .await;
    let revoked = Peer::start(&alice, &["connect", &addr, &ids.1]).await;
    let (server_error, client_error) = tokio::join!(listening.exit(false), revoked.exit(false));
    assert!(server_error.contains("denied"), "{server_error}");
    assert!(client_error.contains("denied"), "{client_error}");
    reconnect(&alice, &bob, &ids, &ids.1, false).await;
    // The initiator still remembers Bob. Fresh consent on both sides repairs the partial trust.
    assert_eq!(pair(&alice, &bob, true).await, ids);
    reconnect(&alice, &bob, &ids, &ids.1, true).await;
}

#[tokio::test]
async fn ordinary_listener_and_declined_pairing_leave_both_profiles_untrusted() {
    let directory = tempfile::tempdir().unwrap();
    let alice = directory.path().join("Alice");
    let bob = directory.path().join("Bob");
    let mut listener = Peer::start(&bob, &["listen", "127.0.0.1:0"]).await;
    let addr = listener.field("LISTENING ").await;
    let client = Peer::start(&alice, &["pair", &addr]).await;
    let (server_result, client_result) = tokio::join!(listener.exit(false), client.exit(false));
    assert!(server_result.contains("denied"), "{server_result}");
    assert!(client_result.contains("denied"), "{client_result}");
    pair(&alice, &bob, false).await;
    assert!(!alice.join("whitelist.json").exists());
    assert!(!bob.join("whitelist.json").exists());
}

#[tokio::test]
async fn offer_an_alternate_name_without_replacing_the_source_or_destination() {
    let root = tempfile::tempdir().unwrap();
    let alice = root.path().join("Alice");
    let bob = root.path().join("Bob");
    let inbox = root.path().join("inbox");
    let (_, b) = pair(&alice, &bob, true).await;
    let mut listener = Peer::start(&bob, &["serve", "127.0.0.1:0", inbox.to_str().unwrap()]).await;
    let addr = listener.field("LISTENING ").await;
    let source = root.path().join("稿件.txt");
    std::fs::write(&source, "新内容").unwrap();
    std::fs::write(inbox.join("稿件.txt"), "旧内容").unwrap();
    for (name, expected) in [
        ("../outside.txt", false),
        ("稿件.txt", false),
        ("稿件 2.txt", true),
    ] {
        let sender = Peer::start(
            &alice,
            &["send", &addr, &b, source.to_str().unwrap(), "--as", name],
        )
        .await;
        sender.exit(expected).await;
    }
    assert!(listener
        .field("RECEIVED ")
        .await
        .ends_with("\"稿件 2.txt\""));
    assert!(!root.path().join("outside.txt").exists());
    assert_eq!(std::fs::read_to_string(source).unwrap(), "新内容");
    assert_eq!(
        std::fs::read_to_string(inbox.join("稿件.txt")).unwrap(),
        "旧内容"
    );
    assert_eq!(
        std::fs::read_to_string(inbox.join("稿件 2.txt")).unwrap(),
        "新内容"
    );
    listener.child.kill().await.unwrap();
}

#[tokio::test]
async fn interrupted_upload_can_be_retried_after_restart_in_both_directions() {
    use cd_proto::collaboration::{FileReply, FileRequest, COLLAB_VERSION};
    use cd_sync::TransportLayer;
    use cd_transport::quic::{read_frame, write_frame};

    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("电脑 A");
    let bob = dir.path().join("电脑 B");
    let inbox = bob.with_file_name("收件箱 B");
    let (a, b) = pair(&alice, &bob, true).await;
    let name = "报告 🦀 01.bin";
    let contents = b"complete\0payload";

    // Interrupt a real CLI receiver after Ready, without racing a fast loopback copy.
    let mut receiver =
        Peer::start(&bob, &["receive", "127.0.0.1:0", inbox.to_str().unwrap()]).await;
    let addr = receiver.field("LISTENING ").await.parse().unwrap();
    timeout(LIMIT, async {
        let client = TransportLayer::open_profile(&alice, "电脑 A")
            .unwrap()
            .bind("127.0.0.1:0".parse().unwrap())
            .unwrap();
        let session = client.connect_trusted(addr, &b).await.unwrap();
        let (mut tx, mut rx) = session.connection.open_bi().await.unwrap();
        write_frame(
            &mut tx,
            &FileRequest::Offer {
                receipt_v1: None,
                resume_v1: None,
                version: COLLAB_VERSION,
                name: name.into(),
                bytes: contents.len() as u64,
            },
        )
        .await
        .unwrap();
        assert!(matches!(
            read_frame(&mut rx).await.unwrap(),
            FileReply::Ready
        ));
        tx.write_all(&contents[..3]).await.unwrap();
        session.connection.close(1u32.into(), b"interrupted");
        receiver.exit(false).await;
    })
    .await
    .expect("interrupted receiver did not exit");
    assert_eq!(std::fs::read_dir(&inbox).unwrap().count(), 0);

    let source = dir.path().join(name);
    std::fs::write(&source, contents).unwrap();
    let reply = alice.with_file_name("收件箱 A");
    for (from, to, sender_id, receiver_id, file, dest) in [
        (&alice, &bob, &a, &b, source, &inbox),
        (&bob, &alice, &b, &a, inbox.join(name), &reply),
    ] {
        let mut listener =
            Peer::start(to, &["receive", "127.0.0.1:0", dest.to_str().unwrap()]).await;
        assert_eq!(&listener.fingerprint, receiver_id);
        let addr = listener.field("LISTENING ").await;
        let mut sender =
            Peer::start(from, &["send", &addr, receiver_id, file.to_str().unwrap()]).await;
        assert_eq!(&sender.fingerprint, sender_id);
        let bytes = contents.len();
        assert_eq!(
            sender.field("SENT ").await,
            format!("{bytes} {receiver_id}")
        );
        assert_eq!(
            listener.field("RECEIVED ").await,
            format!("{bytes} {sender_id} {name:?}")
        );
        tokio::join!(sender.exit(true), listener.exit(true));
        assert_eq!(std::fs::read(dest.join(name)).unwrap(), contents);
    }
}

#[tokio::test]
async fn file_server_survives_conflicts_and_receives_multiple_files() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("Alice");
    let bob = dir.path().join("Bob");
    let inbox = dir.path().join("inbox");
    let (a, b) = pair(&alice, &bob, true).await;
    let mut peers = Peer::start(&alice, &["peers"]).await;
    assert_eq!(peers.field("PEER ").await, b);
    peers.exit(true).await;
    let mut listener = Peer::start(&bob, &["serve", "127.0.0.1:0", inbox.to_str().unwrap()]).await;
    let addr = listener.field("LISTENING ").await;
    let source = dir.path().join("跨设备 sample.bin");
    let contents: Vec<_> = (0..1_048_593).map(|n| (n % 251) as u8).collect();
    std::fs::write(&source, &contents).unwrap();
    let args = ["send", &addr, &b, source.to_str().unwrap()];
    let mut sender = Peer::start(&alice, &args).await;
    assert_eq!(
        sender.field("SENT ").await,
        format!("{} {b}", contents.len())
    );
    sender.exit(true).await;
    assert_eq!(
        listener.field("RECEIVED ").await,
        format!("{} {a} \"跨设备 sample.bin\"", contents.len())
    );
    std::fs::write(&source, b"second version").unwrap();
    assert!(Peer::start(&alice, &args)
        .await
        .exit(false)
        .await
        .contains("already exists"));
    assert_eq!(
        std::fs::read(inbox.join(source.file_name().unwrap())).unwrap(),
        contents
    );
    let empty = dir.path().join("empty.txt");
    std::fs::write(&empty, []).unwrap();
    Peer::start(&alice, &["send", &addr, &b, empty.to_str().unwrap()])
        .await
        .exit(true)
        .await;
    assert_eq!(
        listener.field("RECEIVED ").await,
        format!("0 {a} \"empty.txt\"")
    );
    assert_eq!(std::fs::read_dir(&inbox).unwrap().count(), 2);
    listener.child.kill().await.unwrap();
}

async fn input_pair(alice: &Path, bob: &Path, a: &str, b: &str, options: &[&str]) -> (Peer, Peer) {
    let mut args = vec!["control-listen", "127.0.0.1:0", a];
    args.extend(options);
    let mut receiver = Peer::start(bob, &args).await;
    let addr = receiver.field("LISTENING ").await;
    let mut controller = Peer::start(alice, &["control", &addr, b]).await;
    assert_eq!(receiver.field("STATE ").await, "local 0");
    assert_eq!(controller.field("STATE ").await, "local 0");
    (controller, receiver)
}

async fn both_state(a: &mut Peer, b: &mut Peer, state: &str) {
    let (left, right) = tokio::join!(a.field("STATE "), b.field("STATE "));
    assert_eq!(left, state);
    assert_eq!(right, state);
}

#[tokio::test]
async fn input_requires_a_current_grant_and_returns_on_takeover_and_revocation() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("Alice");
    let bob = dir.path().join("Bob");
    let (a, b) = pair(&alice, &bob, true).await;
    let (mut ctl, mut dst) = input_pair(&alice, &bob, &a, &b, &[]).await;
    ctl.answer("text premature").await;
    ctl.field("IGNORED ").await;
    ctl.answer("edge").await;
    both_state(&mut ctl, &mut dst, "pending 1").await;
    dst.answer("reject 1").await;
    both_state(&mut ctl, &mut dst, "local 1").await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 2").await;
    dst.answer("accept 1").await;
    dst.field("IGNORED ").await;
    dst.answer("accept 2").await;
    both_state(&mut ctl, &mut dst, "remote 2").await;
    ctl.answer("text 你好 🖱").await;
    assert_eq!(dst.field("INPUT ").await, "Text(\"你好 🖱\")");
    ctl.answer("move 60000 30").await;
    assert_eq!(dst.field("INPUT ").await, "Move { x: 60000, y: 30 }");
    dst.answer("take").await;
    both_state(&mut ctl, &mut dst, "local 2").await;
    ctl.answer("text stale").await;
    ctl.field("IGNORED ").await;
    ctl.answer("edge").await;
    both_state(&mut ctl, &mut dst, "pending 3").await;
    dst.answer("accept 3").await;
    both_state(&mut ctl, &mut dst, "remote 3").await;
    ctl.answer("return").await;
    assert_eq!(ctl.field("STATE ").await, "returning 3");
    both_state(&mut ctl, &mut dst, "local 3").await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 4").await;
    dst.answer("accept 4").await;
    both_state(&mut ctl, &mut dst, "remote 4").await;
    Peer::start(&bob, &["forget", &a]).await.exit(true).await;
    both_state(&mut ctl, &mut dst, "local 4").await;
    let (_, receiver_error) = tokio::join!(ctl.exit(false), dst.exit(false));
    assert!(receiver_error.contains("revoked"), "{receiver_error}");
}

#[tokio::test]
async fn rapid_consent_cycles_reject_stale_decisions_and_simultaneous_take() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("Alice");
    let bob = dir.path().join("Bob");
    let (a, b) = pair(&alice, &bob, true).await;
    let (mut ctl, mut dst) = input_pair(&alice, &bob, &a, &b, &[]).await;

    async fn verify_local(peer: &mut Peer, serial: u64) {
        // The other side's release can be handled before our own take.
        // In that case the local no-op take acknowledges the same serial
        // once more. Use a rejected input as a barrier on each stdin.
        peer.answer("text stale").await;
        let line = peer.field("").await;
        if line == format!("STATE local {serial}") {
            peer.field("IGNORED ").await;
        } else {
            assert!(line.starts_with("IGNORED "), "unexpected response: {line}");
        }
    }

    for serial in 1..=30 {
        ctl.answer("handoff").await;
        both_state(&mut ctl, &mut dst, &format!("pending {serial}")).await;

        match serial % 3 {
            0 => {
                // Withdraw immediately, then ensure an approval arriving
                // after the withdrawal cannot restore remote ownership.
                ctl.answer("take").await;
                both_state(&mut ctl, &mut dst, &format!("local {serial}")).await;
                dst.answer(&format!("accept {serial}")).await;
                dst.field("IGNORED ").await;
            }
            1 => {
                dst.answer(&format!("reject {serial}")).await;
                both_state(&mut ctl, &mut dst, &format!("local {serial}")).await;
            }
            _ => {
                dst.answer(&format!("accept {serial}")).await;
                both_state(&mut ctl, &mut dst, &format!("remote {serial}")).await;

                // Both devices may request control back from the same
                // authorized session. Deliver both commands without waiting
                // between them, then verify that local control is restored.
                tokio::join!(ctl.answer("take"), dst.answer("take"));
                both_state(&mut ctl, &mut dst, &format!("local {serial}")).await;
                tokio::join!(
                    verify_local(&mut ctl, serial),
                    verify_local(&mut dst, serial)
                );
            }
        }

        if serial > 1 {
            dst.answer(&format!("accept {}", serial - 1)).await;
            dst.field("IGNORED ").await;
        }
    }

    // A stale decision from the prior session must not affect the next one.
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 31").await;
    dst.answer("accept 30").await;
    dst.field("IGNORED ").await;
    dst.answer("accept 31").await;
    both_state(&mut ctl, &mut dst, "remote 31").await;
    dst.answer("take").await;
    both_state(&mut ctl, &mut dst, "local 31").await;

    tokio::join!(ctl.exit(true), dst.exit(true));
}

#[tokio::test]
async fn input_session_file_receipt_and_abrupt_disconnect_return_control() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("A");
    let bob = dir.path().join("B");
    let folder = dir.path().join("inbox");
    let source = dir.path().join("会话附件.txt");
    std::fs::write(&source, "来自会话").unwrap();
    let (a, b) = pair(&alice, &bob, true).await;
    let (mut ctl, mut dst) =
        input_pair(&alice, &bob, &a, &b, &["--inbox", folder.to_str().unwrap()]).await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 1").await;
    dst.answer("accept 1").await;
    both_state(&mut ctl, &mut dst, "remote 1").await;
    ctl.answer(&format!("file {}", source.display())).await;
    assert_eq!(ctl.field("SENT ").await, "12 \"会话附件.txt\"");
    assert_eq!(dst.field("RECEIVED ").await, "12 \"会话附件.txt\"");
    assert_eq!(
        std::fs::read_to_string(folder.join("会话附件.txt")).unwrap(),
        "来自会话"
    );
    ctl.answer("text 仍可输入").await;
    assert_eq!(dst.field("INPUT ").await, "Text(\"仍可输入\")");
    ctl.child.kill().await.unwrap();
    assert_eq!(dst.field("STATE ").await, "local 1");
    assert!(dst.exit(false).await.contains("timed out"));
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires a graphical login session for offscreen AppKit views"]
fn macos_pad_emits_unicode_pointer_and_handoff_commands() {
    let temp = tempfile::tempdir().unwrap();
    let executable = temp.path().join("pad-test");
    let compiled = std::process::Command::new("xcrun")
        .current_dir(env!("CARGO_MANIFEST_DIR"))
        .args([
            "clang",
            "-fobjc-arc",
            "-Inative",
            "tests/native_pad.m",
            "-framework",
            "AppKit",
            "-framework",
            "Foundation",
            "-o",
        ])
        .arg(&executable)
        .status()
        .unwrap();
    assert!(compiled.success());
    let note = temp.path().join("note.txt");
    std::fs::write(&note, "").unwrap();
    assert!(std::process::Command::new(executable)
        .arg(note)
        .status()
        .unwrap()
        .success());
}

#[cfg(target_os = "macos")]
#[tokio::test]
#[ignore = "requires a graphical login session for offscreen AppKit views"]
async fn macos_editor_saves_remote_unicode_and_navigation() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("Alice");
    let bob = dir.path().join("Bob");
    let note = dir.path().join("note.txt");
    std::fs::write(&note, "已有便笺\n").unwrap();
    let (a, b) = pair(&alice, &bob, true).await;
    let (mut ctl, mut dst) =
        input_pair(&alice, &bob, &a, &b, &["--editor", note.to_str().unwrap()]).await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 1").await;
    dst.answer("accept 1").await;
    both_state(&mut ctl, &mut dst, "remote 1").await;
    for command in [
        "text 一起编写",
        "key enter",
        "text A🦀B",
        "key left",
        "key backspace",
        "text 好",
        "return",
    ] {
        ctl.answer(command).await;
    }
    assert_eq!(ctl.field("STATE ").await, "returning 1");
    both_state(&mut ctl, &mut dst, "local 1").await;
    ctl.answer("quit").await;
    tokio::join!(ctl.exit(true), dst.exit(true));
    assert_eq!(
        std::fs::read_to_string(note).unwrap(),
        "已有便笺\n一起编写\nA好B"
    );
}

#[tokio::test]
async fn workspace_quit_releases_listener_and_ends_an_active_grant_cleanly() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("alice");
    let bob = dir.path().join("bob");
    let (a, b) = pair(&alice, &bob, true).await;
    for mode in ["eof", "quit", "controller", "host", "both"] {
        let mut host =
            Peer::launch_pipe(&bob, &["control-listen", "127.0.0.1:0", &a], true, true).await;
        let listen = host.json("listening").await;
        let addr = listen["address"].as_str().unwrap();
        if mode == "eof" || mode == "quit" {
            if mode == "quit" {
                host.answer("quit").await;
            }
            host.exit(mode == "quit").await;
        } else {
            let mut controller =
                Peer::launch_pipe(&alice, &["control", addr, &b], true, true).await;
            for state in ["local", "pending", "remote"] {
                if state == "pending" {
                    controller.answer("handoff").await;
                }
                if state == "remote" {
                    host.answer("accept 1").await;
                }
                for p in [&mut host, &mut controller] {
                    assert_eq!(p.json("state").await["phase"], state);
                }
            }
            if mode != "host" {
                controller.answer("quit").await;
            }
            if mode != "controller" {
                host.answer("quit").await;
            }
            for p in [&mut host, &mut controller] {
                assert_eq!(p.json("state").await["phase"], "local");
            }
            tokio::join!(host.exit(true), controller.exit(true));
        }
        std::net::UdpSocket::bind(addr).unwrap();
    }
}

#[tokio::test]
async fn closing_the_workspace_pipe_releases_both_listeners() {
    let dir = tempfile::tempdir().unwrap();
    for operation in ["pair-listen", "serve"] {
        let mut command = Command::new(env!("CARGO_BIN_EXE_cd-peer"));
        command
            .env("CROSSDEVICE_WORKSPACE_STDIN", "1")
            .arg("--events")
            .arg(dir.path().join("workspace"))
            .args(["Desktop", operation, "127.0.0.1:0"]);
        if operation == "serve" {
            command.arg(dir.path().join("inbox"));
        }
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        let mut lines = BufReader::new(child.stdout.take().unwrap()).lines();
        let address = timeout(LIMIT, async {
            while let Some(line) = lines.next_line().await.unwrap() {
                let event: serde_json::Value = serde_json::from_str(&line).unwrap();
                if event["event"] == "listening" {
                    return event["address"].as_str().unwrap().to_owned();
                }
            }
            panic!("no listener");
        })
        .await
        .unwrap();
        drop(child.stdin.take());
        assert!(!timeout(LIMIT, child.wait())
            .await
            .unwrap()
            .unwrap()
            .success());
        std::net::UdpSocket::bind(address).unwrap();
    }
}

#[tokio::test]
async fn clipboard_requires_two_one_time_grants_and_a_successful_os_write() {
    use serde_json::json;
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("A");
    let bob = dir.path().join("B");
    let (a, b) = pair(&alice, &bob, true).await;
    let text = "clipboard-fixture 🦀\n你好";
    let mut tag = String::new();
    for attempt in ["reject", "apply", "duplicate", "sensitive", "wrong-grant"] {
        let mut receiver = Peer::launch(&bob, &["clipboard-listen", "127.0.0.1:0", &a], true).await;
        let addr = receiver.json("listening").await["address"]
            .as_str()
            .unwrap()
            .to_string();
        let previous = if attempt == "duplicate" { &tag } else { "" };
        if attempt == "wrong-grant" {
            receiver.answer(&json!({"allow_once":b}).to_string()).await;
            receiver.json("error").await;
            receiver.exit(false).await;
            break;
        }
        receiver
            .answer(&json!({"allow_once":a,"previous":previous}).to_string())
            .await;
        let mut sender = Peer::launch(&alice, &["clipboard-send", &addr, &b], true).await;
        let value = if attempt == "sensitive" {
            "password=clipboard-fixture"
        } else {
            text
        };
        sender
            .answer(&json!({"allow_once":b,"text":value}).to_string())
            .await;
        if matches!(attempt, "apply" | "reject") {
            let apply = receiver.json("clipboard_apply").await;
            assert!(apply["text"] == text && apply["fingerprint"] == a);
            receiver
                .answer(if attempt == "apply" {
                    "applied"
                } else {
                    "declined"
                })
                .await;
        }
        let success = attempt == "apply";
        let expected = if success { "clipboard_done" } else { "error" };
        let result = sender.json(expected).await;
        let received = receiver.json(expected).await;
        if success {
            tag = result["digest"].as_str().unwrap().to_string();
            assert_eq!(tag.len(), 64);
            assert_eq!(tag, received["digest"]);
        }
        assert!(sender.exit(success).await.is_empty());
        assert!(receiver.exit(success).await.is_empty());
    }

    Peer::start(&bob, &["forget", &a]).await.exit(true).await;
    let mut revoked = Peer::launch(&bob, &["clipboard-listen", "127.0.0.1:0", &a], true).await;
    revoked.json("error").await;
    revoked.exit(false).await;
}

#[tokio::test]
async fn unlocking_cannot_restore_a_grant_or_override_permission_loss() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("A");
    let bob = dir.path().join("B");
    let (a, b) = pair(&alice, &bob, true).await;
    let (mut ctl, mut dst) = input_pair(&alice, &bob, &a, &b, &[]).await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 1").await;
    dst.answer("accept 1").await;
    both_state(&mut ctl, &mut dst, "remote 1").await;
    dst.answer("lock").await;
    assert_eq!(dst.field("STATE ").await, "suspended 1");
    assert_eq!(ctl.field("STATE ").await, "local 1");
    dst.answer("permission off").await;
    dst.answer("unlock").await;
    ctl.answer("edge").await;
    assert_eq!(ctl.field("STATE ").await, "pending 2");
    assert_eq!(ctl.field("STATE ").await, "local 2");
    assert_eq!(dst.field("STATE ").await, "suspended 2");
    dst.answer("permission on").await;
    assert_eq!(dst.field("STATE ").await, "local 2");
    ctl.answer("text stale").await;
    ctl.field("IGNORED ").await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 3").await;
    dst.answer("reject 3").await;
    both_state(&mut ctl, &mut dst, "local 3").await;
}

#[tokio::test]
#[ignore = "requires a multicast-capable interface and publishes temporary test services"]
async fn discover_pair_refresh_revoke_and_withdraw() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("Discovery-A");
    let bob = dir
        .path()
        .join(format!("Discovery-{}", rand::random::<u32>()));
    let mut browser = Peer::launch(&alice, &["discover"], true).await;
    let mut publisher = Peer::launch(&bob, &["discover"], true).await;
    let name = bob.file_name().unwrap().to_str().unwrap();
    let wait = async |peer: &mut Peer, service: &'static str, fp: String| {
        timeout(LIMIT, async {
            loop {
                let event = peer.json("nearby").await;
                let items = event["devices"].as_array().unwrap();
                let rows = items
                    .iter()
                    .filter(|r| r["name"] == name)
                    .collect::<Vec<_>>();
                if service.is_empty() && rows.is_empty() {
                    return;
                }
                if rows.iter().any(|r| {
                    r["service"] == service
                        && r["fingerprint"] == fp
                        && r["address"].as_str().unwrap().ends_with(":49180")
                }) {
                    return;
                }
            }
        })
        .await
        .expect("multicast service change not observed");
    };
    publisher.answer("pair 0.0.0.0:49180").await;
    wait(&mut browser, "pair", String::new()).await;
    let mut list = Peer::start(&alice, &["peers"]).await;
    assert!(list.lines.next_line().await.unwrap().is_none());
    list.exit(true).await;
    let (_, fp) = pair(&alice, &bob, true).await;
    browser.answer("refresh").await;
    wait(&mut browser, "pair", fp.clone()).await;
    publisher.answer("files 0.0.0.0:49180").await;
    wait(&mut browser, "files", fp.clone()).await;
    Peer::start(&alice, &["forget", &fp]).await.exit(true).await;
    wait(&mut browser, "files", String::new()).await;
    publisher.answer("pair off").await;
    publisher.answer("files off").await;
    wait(&mut browser, "", String::new()).await;
    for mut p in [publisher, browser] {
        drop(p.child.stdin.take());
        p.exit(true).await;
    }
}

#[tokio::test]
#[ignore = "requires local multicast"]
async fn discovery_refresh_does_not_replay_a_crashed_publishers_cached_address() {
    let root = tempfile::tempdir().unwrap();
    let name = format!("Refresh-{}", rand::random::<u32>());
    let mut watcher = Peer::launch(&root.path().join("Browser"), &["discover"], true).await;
    let mut publisher = Peer::launch(&root.path().join(&name), &["discover"], true).await;
    let seen = |ev: &serde_json::Value| {
        ev["devices"]
            .as_array()
            .unwrap()
            .iter()
            .any(|r| r["name"] == name)
    };
    publisher.answer("files 0.0.0.0:49181").await;
    timeout(LIMIT, async {
        while !seen(&watcher.json("nearby").await) {}
    })
    .await
    .unwrap();
    publisher.child.kill().await.unwrap();
    watcher.answer("refresh").await;
    while seen(&watcher.json("nearby").await) {}
    // A fresh browse must not immediately restore the old record from cache.
    assert!(
        timeout(Duration::from_secs(5), async {
            while !seen(&watcher.json("nearby").await) {}
        })
        .await
        .is_err(),
        "stale address returned after refresh"
    );
    let mut restarted = Peer::launch(&root.path().join(&name), &["discover"], true).await;
    restarted.answer("files 0.0.0.0:49182").await;
    timeout(LIMIT, async {
        loop {
            let event = watcher.json("nearby").await;
            if seen(&event) {
                assert!(event["devices"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .filter(|r| r["name"] == name)
                    .all(|r| r["address"].as_str().unwrap().ends_with(":49182")));
                break;
            }
        }
    })
    .await
    .unwrap();
    for mut p in [restarted, watcher] {
        drop(p.child.stdin.take());
        p.exit(true).await;
    }
}

#[tokio::test]
#[ignore = "requires multicast and waits for a crashed publisher's DNS-SD TTL"]
async fn discovery_expires_a_crashed_publisher_without_goodbye() {
    let root = tempfile::tempdir().unwrap();
    let name = format!("Offline-{}", rand::random::<u32>());
    let mut watcher = Peer::launch(&root.path().join("Browser"), &["discover"], true).await;
    let mut publisher = Peer::launch(&root.path().join(&name), &["discover"], true).await;
    publisher.answer("files 0.0.0.0:49181").await;
    let observe = async |watcher: &mut Peer, present, wait| {
        timeout(wait, async {
            while let Ok(Some(line)) = watcher.lines.next_line().await {
                let ev: serde_json::Value = serde_json::from_str(&line).unwrap();
                assert_eq!(ev["event"], "nearby");
                let found = ev["devices"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|r| r["name"] == name);
                if found == present {
                    return;
                }
            }
            panic!("browser exited early");
        })
        .await
        .expect("discovery did not reflect liveness");
    };
    observe(&mut watcher, true, LIMIT).await;
    publisher.child.kill().await.unwrap();
    observe(&mut watcher, false, Duration::from_secs(36)).await;
    drop(watcher.child.stdin.take());
    watcher.exit(true).await;
}

#[tokio::test]
async fn restart_checks_source_prefix_grants_and_corrupt_blocks() {
    use cd_proto::collaboration::{FileReply, FileRequest, COLLAB_VERSION};
    use cd_sync::transfer::resume::{self, Source, BLOCK};
    use cd_transport::quic::{read_frame, write_frame};
    use std::fs;
    let temp = tempfile::tempdir().unwrap();
    let alice = temp.path().join("alice");
    let bob = temp.path().join("bob");
    let inbox = temp.path().join("inbox");
    let name = "分块.bin";
    let source = temp.path().join(name);
    let payload = vec![31; BLOCK as usize * 2 + 137];
    fs::write(&source, &payload).unwrap();
    let (a, b) = pair(&alice, &bob, true).await;
    let prepared = Source::prepare(&alice, &b, &source, name)
        .await
        .unwrap()
        .unwrap();
    let offer = prepared.offer().clone();
    assert!(resume::discard(&alice, prepared.id()).is_err());
    drop(prepared);
    let start = async || {
        let mut server =
            Peer::start(&bob, &["receive", "127.0.0.1:0", inbox.to_str().unwrap()]).await;
        let addr = server.field("LISTENING ").await;
        (server, addr)
    };
    for bad in [true, false] {
        let (server, addr) = start().await;
        let client = cd_sync::TransportLayer::open_profile(&alice, "alice")
            .unwrap()
            .bind("127.0.0.1:0".parse().unwrap())
            .unwrap();
        let session = client
            .connect_trusted(addr.parse().unwrap(), &b)
            .await
            .unwrap();
        let (mut tx, mut rx) = session.connection.open_bi().await.unwrap();
        write_frame(
            &mut tx,
            &FileRequest::Offer {
                version: COLLAB_VERSION,
                name: name.into(),
                bytes: payload.len() as u64,
                receipt_v1: None,
                resume_v1: Some(offer.clone()),
            },
        )
        .await
        .unwrap();
        assert!(matches!(
            read_frame(&mut rx).await.unwrap(),
            FileReply::ResumeV1 { offset: 0, .. }
        ));
        let block = &payload[..BLOCK as usize];
        let checksum = *blake3::hash(block).as_bytes();
        tx.write_all(if bad { &[0; 32] } else { &checksum })
            .await
            .unwrap();
        tx.write_all(block).await.unwrap();
        let reply = read_frame(&mut rx).await.unwrap();
        if bad {
            assert!(
                matches!(reply,FileReply::Rejected(reason) if reason.contains("block checksum"))
            );
        } else {
            assert!(matches!(reply, FileReply::FirstBlockStored));
            tx.write_all(&checksum).await.unwrap();
            tx.write_all(b"torn").await.unwrap();
        }
        session.connection.close(1u32.into(), b"test interruption");
        server.exit(false).await;
        assert_eq!(fs::read_dir(&inbox).unwrap().count(), 0);
        assert_eq!(
            resume::pending(&bob).unwrap()[0].bytes,
            if bad { 0 } else { BLOCK }
        );
    }
    let args = |addr: String| {
        vec![
            "send".to_owned(),
            addr,
            b.clone(),
            source.to_str().unwrap().to_owned(),
        ]
    };
    let send = async |addr: String, ok: bool| {
        let argv = args(addr);
        Peer::start(&alice, &argv.iter().map(String::as_str).collect::<Vec<_>>())
            .await
            .exit(ok)
            .await
    };
    let mut changed = payload.clone();
    changed[0] ^= 1;
    fs::write(&source, &changed).unwrap();
    assert!(send("127.0.0.1:1".into(), false)
        .await
        .contains("source changed"));
    fs::write(&source, &payload).unwrap();
    let path = bob
        .join("resume-v1")
        .join(&resume::pending(&bob).unwrap()[0].id);
    fs::write(&path, &changed[..BLOCK as usize]).unwrap();
    let (server, addr) = start().await;
    assert!(send(addr, false).await.contains("checkpoint checksum"));
    server.exit(false).await;
    assert!(!inbox.join(name).exists());
    fs::write(&path, &payload[..BLOCK as usize]).unwrap();
    Peer::start(&bob, &["forget", &a]).await.exit(true).await;
    let (server, addr) = start().await;
    assert!(send(addr, false).await.contains("denied"));
    server.exit(false).await;
    assert!(!inbox.join(name).exists());
    pair(&alice, &bob, true).await;
    let (server, addr) = start().await;
    let mut sender =
        Peer::launch(&alice, &["send", &addr, &b, source.to_str().unwrap()], true).await;
    for (phase, total) in [
        ("scanning", 0),
        ("hashing", payload.len() as u64),
        ("connecting", 0),
        ("negotiating", 0),
        ("verifying", BLOCK),
    ] {
        let mut event = sender.json("preparing").await;
        assert_eq!(event["bytes"], 0);
        loop {
            assert_eq!(event["phase"], phase);
            assert_eq!(event["total"], total);
            if event["bytes"] == total {
                break;
            }
            let previous = event["bytes"].as_u64().unwrap();
            event = sender.json("preparing").await;
            assert!(event["bytes"].as_u64().unwrap() > previous);
        }
    }
    let progress = sender.json("progress").await;
    assert_eq!(progress["bytes"], BLOCK);
    assert_eq!(progress["rate"], 0);
    assert!(progress["eta"].is_null());
    sender.exit(true).await;
    server.exit(true).await;
    assert_eq!(fs::read(inbox.join(name)).unwrap(), payload);
    for profile in [&alice, &bob] {
        assert!(resume::pending(profile).unwrap().is_empty());
        assert!(resume::discard(profile, "../identity.json").is_err());
    }
}

#[tokio::test]
async fn temporary_text_sync_requires_matching_grants_filters_echo_and_stops_on_revoke() {
    let temp = tempfile::tempdir().unwrap();
    let alice = temp.path().join("Alice");
    let bob = temp.path().join("Bob");
    let (a, b) = pair(&alice, &bob, true).await;
    for (host, join) in [(true, false), (false, false), (true, true)] {
        let mut server =
            Peer::launch(&bob, &["clipboard-sync-listen", "127.0.0.1:0", &a], true).await;
        let listening = server.json("listening").await;
        let addr = listening["address"].as_str().unwrap();
        let mut client = Peer::launch(&alice, &["clipboard-sync", addr, &b], true).await;
        server
            .answer(&serde_json::json!({"allow_sync":a,"both":host}).to_string())
            .await;
        client
            .answer(&serde_json::json!({"allow_sync":b,"both":join}).to_string())
            .await;
        if host != join {
            server.json("error").await;
            client.json("error").await;
            continue;
        }
        client.json("sync_ready").await;
        server.json("sync_ready").await;
        client.answer(r#"{"text":"password=synthetic"}"#).await;
        client.json("sync_skipped").await;
        client.answer(r#"{"text":"自动同步测试"}"#).await;
        let event = server.json("sync_apply").await;
        assert_eq!(event["text"], "自动同步测试");
        assert_eq!(event["fingerprint"], a);
        server.answer(r#"{"serial":1,"applied":true}"#).await;
        assert_eq!(client.json("sync_receipt").await["applied"], true);
        server.answer(r#"{"text":"自动同步测试"}"#).await;
        if !host {
            server.json("error").await;
            continue;
        }
        server.json("sync_skipped").await;
        server.answer(r#"{"text":"reverse"}"#).await;
        assert_eq!(client.json("sync_apply").await["text"], "reverse");
        client.answer(r#"{"serial":1,"applied":false}"#).await;
        assert_eq!(server.json("sync_receipt").await["applied"], false);
        Peer::start(&bob, &["forget", &a]).await.exit(true).await;
        server.json("error").await;
        client.json("error").await;
    }
}

#[tokio::test]
async fn screen_consent_revision_edge_landing_and_revocation() {
    use serde_json::json;
    let root = tempfile::tempdir().unwrap();
    let alice = root.path().join("Alice");
    let bob = root.path().join("Bob");
    let (a, b) = pair(&alice, &bob, true).await;
    let source = json!({"x":0,"y":0,"width":1440,"height":900,"pixels_w":2880,"pixels_h":1800,"scale":2.0,"mm_w":320,"mm_h":200,"rotation":0});
    let local = json!([source]).to_string();
    let mut old = String::new();
    for mode in 0..3 {
        let mut remote = json!([source,{"x":-1080,"y":-200,"width":1080,"height":1920,"pixels_w":1350,"pixels_h":2400,"scale":1.25,"rotation":90,"mm_w":180,"mm_h":320}]);
        if mode == 2 {
            remote[1]["x"] = json!(-960);
        }
        let data = remote.to_string();
        let mut args = vec!["control-listen", "127.0.0.1:0", &a];
        if mode != 0 {
            args.extend(["--screens", &data]);
        }
        let mut dst = Peer::launch(&bob, &args, true).await;
        let addr = dst.json("listening").await;
        let mut ctl = Peer::launch(
            &alice,
            &[
                "control",
                addr["address"].as_str().unwrap(),
                &b,
                "--screens",
                &local,
            ],
            true,
        )
        .await;
        for p in [&mut ctl, &mut dst] {
            assert_eq!(p.json("state").await["phase"], "local");
        }
        let screens = ctl.json("screens").await;
        if mode == 0 {
            assert_eq!(screens["screens"], json!([]));
            ctl.answer("handoff").await;
            assert_eq!(dst.json("state").await["phase"], "pending");
            ctl.answer("quit").await;
            tokio::join!(ctl.exit(true), dst.exit(true));
            continue;
        }
        assert_eq!(screens["screens"][1]["rotation"], 90);
        assert_eq!(screens["screens"][1]["pixels_h"], 2400);
        assert_eq!(dst.json("screens").await["screens"][0]["scale"], 2.0);
        let route = format!(
            "map {}",
            json!({"revision":screens["revision"],"source":0,"target":1,"offset":20,"dead":10,"position":50,"side":"left"})
        );
        if mode == 2 {
            ctl.answer(&old).await;
            assert_eq!(ctl.json("mapped").await["valid"], false);
            ctl.answer("border left 50").await;
            ctl.json("ignored").await;
        }
        old = route.clone();
        ctl.answer(&route).await;
        let preview = ctl.json("mapped").await;
        assert_eq!(preview["entry"][1], 720);
        assert_eq!(preview["request"], 0); // Unnumbered legacy client.
        let mut numbered: serde_json::Value = serde_json::from_str(&route[4..]).unwrap();
        for (offset, enabled) in [(76, false), (75, true), (-76, false), (-75, true)] {
            let mut narrow = numbered.clone();
            narrow["target"] = json!(0);
            narrow["offset"] = json!(offset);
            ctl.answer(&format!("map {narrow}")).await;
            let result = ctl.json("mapped").await;
            assert_eq!(result["side"] == "left", enabled, "offset {offset}");
            assert!(result["entry"].is_null()); // 50% is outside either overlap.
            assert_eq!(
                result["usable"],
                match offset {
                    75 => json!([77.5, 97.5]),
                    -75 => json!([2.5, 22.5]),
                    _ => json!(null),
                }
            );
        }
        numbered["request"] = json!(3);
        ctl.answer("unmap 2").await;
        ctl.answer(&format!("map {numbered}")).await;
        let cleared = ctl.json("mapped").await;
        assert_eq!(cleared["request"], 2);
        assert_eq!(cleared["valid"], false);
        let saved = ctl.json("mapped").await;
        assert_eq!(saved["request"], 3);
        assert_eq!(saved["side"], "left");
        ctl.answer("suspend").await;
        let revoked = ctl.json("mapped").await;
        assert_eq!(revoked["request"], 0);
        assert_eq!(revoked["valid"], false);
        assert_eq!(ctl.json("state").await["phase"], "suspended");
        ctl.answer("resume").await;
        assert_eq!(ctl.json("state").await["phase"], "local");
        ctl.answer("border left 50").await;
        ctl.json("ignored").await;
        ctl.answer(&route).await;
        assert_eq!(ctl.json("mapped").await["valid"], true);
        for cmd in [
            "border right 50",
            "border left 0",
            "fullscreen on",
            "border left 50",
            "fullscreen off",
            "drag on",
            "border left 50",
            "drag off",
        ] {
            ctl.answer(cmd).await;
            if cmd.starts_with("border") {
                ctl.json("ignored").await;
            }
        }
        ctl.answer("border left 50").await;
        for p in [&mut ctl, &mut dst] {
            assert_eq!(p.json("state").await["phase"], "pending");
        }
        ctl.answer("text premature").await;
        ctl.json("ignored").await;
        // The requester can continue moving while consent is pending. The
        // eventual first point must use this current position, not the edge
        // crossing position that opened the request.
        ctl.answer("preview 1 0 50000").await;
        dst.answer("accept 1").await;
        for p in [&mut ctl, &mut dst] {
            assert_eq!(p.json("state").await["phase"], "remote");
        }
        let mut entry = dst.json("input").await["input"]["Move"].clone();
        if entry["y"] == json!(24576) {
            // A grant and the last pending-position update can cross at the
            // process boundary. The controller must correct the first point
            // with the same serial even when that happens.
            entry = dst.json("input").await["input"]["Move"].clone();
        }
        // The rightmost drawable point is 1079 on the 1080-wide panel. The
        // vertical value is derived from the negotiated physical layout.
        assert_eq!(entry["x"], json!(65474));
        assert_ne!(entry["y"], json!(24576));
        ctl.answer("move 0 50000").await;
        assert_eq!(dst.json("input").await["input"]["Move"], entry);
        ctl.answer("move 320 50000").await;
        assert_eq!(
            dst.json("input").await["input"]["Move"],
            json!({"x":65154,"y":entry["y"]})
        );
        if mode == 1 {
            ctl.child.kill().await.unwrap();
            assert_eq!(dst.json("state").await["phase"], "local");
            dst.exit(false).await;
        } else {
            Peer::start(&bob, &["forget", &a]).await.exit(true).await;
            for p in [&mut ctl, &mut dst] {
                assert_eq!(p.json("state").await["phase"], "local");
            }
            tokio::join!(ctl.exit(false), dst.exit(false));
        }
    }
}

#[tokio::test]
async fn pending_withdraw_suspend_reconnect_and_require_fresh_consent() {
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("Alice");
    let bob = dir.path().join("Bob");
    let (a, b) = pair(&alice, &bob, true).await;
    let (mut ctl, mut dst) = input_pair(&alice, &bob, &a, &b, &[]).await;
    ctl.answer("handoff").await;
    ctl.answer("take").await;
    both_state(&mut ctl, &mut dst, "pending 1").await;
    both_state(&mut ctl, &mut dst, "local 1").await;
    dst.answer("accept 1").await;
    dst.field("IGNORED ").await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 2").await;
    dst.answer("permission off").await;
    assert_eq!(dst.field("STATE ").await, "suspended 2");
    assert_eq!(ctl.field("STATE ").await, "local 2");
    dst.answer("suspend").await;
    dst.answer("lock").await;
    dst.answer("permission on").await;
    dst.answer("resume").await;
    dst.answer("accept 2").await;
    dst.field("IGNORED ").await;
    dst.answer("unlock").await;
    assert_eq!(dst.field("STATE ").await, "local 2");
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 3").await;
    dst.answer("accept 2").await;
    dst.field("IGNORED ").await;
    dst.answer("accept 3").await;
    both_state(&mut ctl, &mut dst, "remote 3").await;
    ctl.child.kill().await.unwrap();
    assert_eq!(dst.field("STATE ").await, "local 3");
    dst.exit(false).await;

    let (mut ctl, mut dst) = input_pair(&alice, &bob, &a, &b, &[]).await;
    dst.answer("accept 3").await;
    dst.field("IGNORED ").await;
    ctl.answer("move 12 34").await;
    ctl.field("IGNORED ").await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 1").await;
    dst.answer("accept 1").await;
    both_state(&mut ctl, &mut dst, "remote 1").await;
    ctl.answer("move 12 34").await;
    assert_eq!(dst.field("INPUT ").await, "Move { x: 12, y: 34 }");
    ctl.answer("quit").await;
    tokio::join!(ctl.exit(true), dst.exit(true));
}

#[cfg(unix)]
#[tokio::test]
async fn stalled_input_process_discards_queued_approval_after_liveness_deadline() {
    // Only pause our test child. A queued local decision and a timer can
    // both be ready when the session task is allowed to run again.
    let dir = tempfile::tempdir().unwrap();
    let alice = dir.path().join("Alice");
    let bob = dir.path().join("Bob");
    let (a, b) = pair(&alice, &bob, true).await;
    let (mut ctl, mut dst) = input_pair(&alice, &bob, &a, &b, &[]).await;
    ctl.answer("handoff").await;
    both_state(&mut ctl, &mut dst, "pending 1").await;
    let pid = dst.child.id().unwrap().to_string();
    let signal = |name: &str| {
        assert!(std::process::Command::new("/bin/kill")
            .args([name, &pid])
            .status()
            .unwrap()
            .success());
    };
    signal("-STOP");
    dst.answer("accept 1").await;
    tokio::time::sleep(Duration::from_millis(1100)).await;
    signal("-CONT");
    both_state(&mut ctl, &mut dst, "local 1").await;
    tokio::join!(ctl.exit(false), dst.exit(false));
}

#[tokio::test]
async fn lost_save_receipt_requires_inbox_check_and_retry_preserves_file() {
    use cd_proto::collaboration::{FileReply, FileRequest};
    use cd_sync::TransportLayer;
    use cd_transport::quic::{read_frame, write_frame};

    let root = tempfile::tempdir().unwrap();
    let alice = root.path().join("Alice");
    let bob = root.path().join("Bob");
    let inbox = root.path().join("inbox");
    std::fs::create_dir(&inbox).unwrap();
    let (_, b) = pair(&alice, &bob, true).await;
    let name = "已落盘.bin";
    let source = root.path().join(name);
    let saved = inbox.join(name);
    let data = b"synthetic-file";
    std::fs::write(&source, data).unwrap();
    // A test receiver writes the verified payload but closes its reply stream
    // without Saved. Exercise the real sender and then the real retry receiver.
    timeout(LIMIT, async {
        let server = TransportLayer::open_profile(&bob, "Bob")
            .unwrap()
            .bind("127.0.0.1:0".parse().unwrap())
            .unwrap();
        let address = server.local_addr().unwrap().to_string();
        let mut sender = Peer::launch(
            &alice,
            &["send", &address, &b, source.to_str().unwrap()],
            true,
        )
        .await;
        let session = server.accept_trusted().await.unwrap();
        let (mut tx, mut rx) = session.connection.accept_bi().await.unwrap();
        let FileRequest::Offer {
            bytes,
            name: offered,
            ..
        } = read_frame(&mut rx).await.unwrap();
        assert_eq!(offered, name);
        assert_eq!(bytes, data.len() as u64);
        write_frame(&mut tx, &FileReply::Ready).await.unwrap();
        let packet = rx.read_to_end(data.len() + 32).await.unwrap();
        assert_eq!(&packet[..data.len()], data);
        assert_eq!(&packet[data.len()..], blake3::hash(data).as_bytes());
        let mut file = std::fs::File::create(&saved).unwrap();
        std::io::Write::write_all(&mut file, data).unwrap();
        file.sync_all().unwrap();
        drop(file);
        tx.finish().unwrap();
        for phase in ["scanning", "connecting", "negotiating"] {
            assert_eq!(sender.json("preparing").await["phase"], phase);
        }
        assert_eq!(sender.json("progress").await["bytes"], 0);
        assert_eq!(sender.json("progress").await["bytes"], data.len());
        let error = sender.json("error").await;
        assert!(error["message"]
            .as_str()
            .unwrap()
            .contains("missing saved receipt"));
        sender.exit(false).await;
    })
    .await
    .unwrap();
    std::fs::write(&source, b"second payload").unwrap();
    let changed = Peer::start(
        &alice,
        &["send", "127.0.0.1:1", &b, source.to_str().unwrap()],
    )
    .await;
    assert!(changed.exit(false).await.contains("source changed"));
    std::fs::write(&source, data).unwrap();
    // Same content but no receiver-side evidence from this older peer.
    let mut receiver =
        Peer::start(&bob, &["receive", "127.0.0.1:0", inbox.to_str().unwrap()]).await;
    let addr = receiver.field("LISTENING ").await;
    let sender = Peer::start(&alice, &["send", &addr, &b, source.to_str().unwrap()]).await;
    assert!(sender.exit(false).await.contains("already exists"));
    receiver.exit(false).await;
    assert_eq!(std::fs::read(saved).unwrap(), data);
}

#[test]
fn exchanged_layout_invalidates_picks_on_either_display_change() {
    use cd_sync::input::preview::{Exchange, Selection};
    use serde_json::json;
    let primary = json!({"x":0,"y":0,"width":1440,"height":900,"pixels_w":2880,"pixels_h":1800,"scale":2.0,"rotation":0});
    let above = json!({"x":-180,"y":-1920,"width":1080,"height":1920,"pixels_w":1350,"pixels_h":2400,"scale":1.25, "rotation":90});
    let original = json!([primary, above]);
    let snapshot = |data: &serde_json::Value| serde_json::from_value(data.clone()).unwrap();
    let baseline = Exchange::new(snapshot(&original), snapshot(&original)).unwrap();
    let pick: Selection = serde_json::from_value(json!({"revision":baseline.revision,"source":0,"target":0,"side":"bottom","position":50,"dead":10,"offset":0})).unwrap();
    assert!(baseline.select(&pick).is_some());
    let mut changes = vec![json!([primary]), json!([above, primary])];
    for (key, value) in [
        ("scale", json!(1.5)),
        ("rotation", json!(270)),
        ("rotation", json!(null)),
        ("pixels_h", json!(2160)),
        ("height", json!(1536)),
        ("x", json!(-120)),
    ] {
        let mut changed = original.clone();
        changed[1][key] = value;
        changes.push(changed);
    }
    let mut switched = original.clone();
    switched[1]["x"] = json!(0);
    switched[1]["y"] = json!(0);
    switched[0]["x"] = json!(180);
    switched[0]["y"] = json!(1920);
    changes.push(switched);
    for next in &changes {
        for (local, remote) in [(&original, next), (next, &original)] {
            let exchange = Exchange::new(snapshot(local), snapshot(remote)).unwrap();
            assert!(exchange.select(&pick).is_none());
        }
    }
}

#[tokio::test]
async fn saved_task_survives_sender_crash_before_ack_cleanup() {
    use cd_sync::transfer::resume::{self, Source, BLOCK};
    use std::fs;
    let root = tempfile::tempdir().unwrap();
    let alice = root.path().join("Alice");
    let bob = root.path().join("Bob");
    let inbox = root.path().join("inbox");
    let (_, b) = pair(&alice, &bob, true).await;
    for size in [BLOCK + 37, 12, 0] {
        let name = format!("确认-{size}.bin");
        let path = root.path().join(&name);
        let saved = inbox.join(&name);
        let data = vec![42; size as usize];
        fs::write(&path, &data).unwrap();
        let pending = Source::prepare(&alice, &b, &path, &name)
            .await
            .unwrap()
            .unwrap();
        let state = alice.join("resume-v1").join(pending.id());
        let task = fs::read(&state).unwrap();
        let perms = state.metadata().unwrap().permissions();
        drop(pending);
        if !state.exists() {
            fs::write(&state, &task).unwrap();
            fs::set_permissions(&state, perms.clone()).unwrap();
        }
        let send = async |success| {
            let mut server = Peer::launch(
                &bob,
                &["receive", "127.0.0.1:0", inbox.to_str().unwrap()],
                true,
            )
            .await;
            let addr = server.json("listening").await;
            let client = Peer::start(
                &alice,
                &[
                    "send",
                    addr["address"].as_str().unwrap(),
                    &b,
                    path.to_str().unwrap(),
                ],
            )
            .await;
            let error = client.exit(success).await;
            if success && saved.exists() {
                let event: serde_json::Value =
                    serde_json::from_str(&server.field("").await).unwrap();
                server.exit(true).await;
                event["event"].as_str().unwrap().to_owned()
            } else {
                server.exit(false).await;
                error
            }
        };
        assert_eq!(send(true).await, "receiving");
        let time = saved.metadata().unwrap().modified().unwrap();
        // A crash before processing Saved leaves precisely the original task.
        fs::write(&state, &task).unwrap();
        fs::set_permissions(&state, perms.clone()).unwrap();
        assert_eq!(send(true).await, "reconfirmed");
        assert_eq!(saved.metadata().unwrap().modified().unwrap(), time);
        assert!(!state.exists());
        assert!(resume::pending(&alice)
            .unwrap()
            .iter()
            .all(|item| !state.ends_with(&item.id)));
        assert!(
            send(false).await.contains("already exists"),
            "new tasks must still conflict"
        );
        fs::write(&state, &task).unwrap();
        fs::set_permissions(&state, perms.clone()).unwrap();
        fs::rename(&saved, root.path().join(format!("original-{size}"))).unwrap();
        assert!(send(false).await.contains("moved or removed"));
        assert!(!saved.exists());
        fs::write(&saved, &data).unwrap();
        assert!(
            send(false).await.contains("already exists"),
            "replacement with identical bytes"
        );
        assert_eq!(fs::read(&saved).unwrap(), data);
    }
}
