use cd_sync::{Identity, PairingError, Store, StoreConfig, TransportLayer};
use std::path::Path;

fn config(path: &Path) -> StoreConfig {
    StoreConfig {
        persistence_path: Some(path.to_str().unwrap().to_owned()),
        auto_save: true,
    }
}

#[tokio::test]
async fn two_devices_remember_and_revoke_trust_independently() {
    let dir = tempfile::tempdir().unwrap();
    let alice_config = config(&dir.path().join("alice.json"));
    let bob_config = config(&dir.path().join("bob.json"));
    let alice = TransportLayer::new(Identity::generate("Alice"))
        .with_store(Store::with_config(alice_config.clone()));
    let bob_store = Store::with_config(bob_config.clone());
    let bob = TransportLayer::new(Identity::generate("Bob")).with_store(bob_store.clone());
    let (alice_fp, bob_fp) = (alice.cert_fp(), bob.cert_fp());
    let sender = alice.pairing_machine();
    let receiver = bob.pairing_machine();

    let begin = sender.pair_begin_initiator().await.unwrap();
    assert!(matches!(
        receiver
            .pair_begin_responder_from(&bob_fp, begin.clone())
            .await,
        Err(PairingError::CertificateMismatch { .. })
    ));
    let preview = receiver
        .pair_begin_responder_from(&alice_fp, begin.clone())
        .await
        .unwrap();
    let local_code = sender.preview_initiator(&begin, &bob_fp).unwrap();
    assert_eq!(local_code, preview.sas_code);
    let confirm = sender
        .pair_finish_initiator(&local_code, true)
        .await
        .unwrap();
    assert!(!alice.is_peer_trusted(&bob_fp));
    assert!(!bob.is_peer_trusted(&alice_fp));
    let ack = receiver
        .pair_finish_responder(&begin, &confirm, &preview.sas_code)
        .await
        .unwrap();
    // The first reply was lost. Repeating the same confirmation produces the same receipt.
    let retry = bob
        .pairing_machine()
        .pair_finish_responder(&begin, &confirm, &preview.sas_code)
        .await
        .unwrap();
    assert_eq!(retry.session_key_id, ack.session_key_id);
    assert_eq!(bob_store.get_pairing_history().len(), 1);
    assert!(bob.is_peer_trusted(&alice_fp));
    assert!(!alice.is_peer_trusted(&bob_fp));
    sender
        .pair_complete_initiator(&begin, &bob_fp, &confirm, &retry)
        .unwrap();
    assert!(alice.is_peer_trusted(&bob_fp));

    let reopened_alice = TransportLayer::new(alice.identity.clone())
        .with_store(Store::with_config(alice_config.clone()));
    let reopened_bob = TransportLayer::new(bob.identity.clone())
        .with_store(Store::with_config(bob_config.clone()));
    assert!(reopened_alice.is_peer_trusted(&bob_fp));
    assert!(reopened_bob.is_peer_trusted(&alice_fp));
    reopened_alice
        .pairing_machine()
        .forget_peer(&bob_fp)
        .unwrap();
    assert!(!reopened_alice.is_peer_trusted(&bob_fp));
    assert!(!Store::with_config(alice_config).is_whitelisted(&bob_fp));
    assert!(reopened_bob.is_peer_trusted(&alice_fp));
    receiver.clear_whitelist().unwrap();
    assert!(!Store::with_config(bob_config).is_whitelisted(&alice_fp));
    assert!(matches!(
        receiver
            .pair_finish_responder(&begin, &confirm, &preview.sas_code)
            .await,
        Err(PairingError::InactiveSession)
    ));
}

#[tokio::test]
async fn failed_save_can_be_retried_without_premature_trust() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("peers.json");
    let store = Store::with_config(config(&path));
    let bob = TransportLayer::new(Identity::generate("Bob")).with_store(store.clone());
    let alice = TransportLayer::new(Identity::generate("Alice"));
    let sender = alice.pairing_machine();
    let receiver = bob.pairing_machine();
    let begin = sender.pair_begin_initiator().await.unwrap();
    let preview = receiver.pair_begin_responder(begin.clone()).await.unwrap();
    let local_code = sender.preview_initiator(&begin, &bob.cert_fp()).unwrap();
    let confirm = sender
        .pair_finish_initiator(&local_code, true)
        .await
        .unwrap();

    // A directory cannot be replaced by the store's regular file, even when run as root.
    std::fs::create_dir(&path).unwrap();
    assert!(matches!(
        receiver
            .pair_finish_responder(&begin, &confirm, &preview.sas_code)
            .await,
        Err(PairingError::StoreError(_))
    ));
    assert!(!bob.is_peer_trusted(&alice.cert_fp()));
    assert!(store.get_pairing_history().is_empty());

    std::fs::remove_dir(&path).unwrap();
    receiver
        .pair_finish_responder(&begin, &confirm, &preview.sas_code)
        .await
        .unwrap();
    assert_eq!(store.get_pairing_history().len(), 1);
    assert!(Store::with_config(config(&path)).is_whitelisted(&alice.cert_fp()));
}
