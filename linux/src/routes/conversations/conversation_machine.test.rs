use std::sync::{Arc, Mutex};

use super::{
    Actors, ConversationHistoryMachine, ConversationMessage, ConversationRecord,
    ConversationStorage, ConversationStore, DirectoryConversationStore, Effect, Event, State,
    StorageLocation, export_handoff, import_handoff, load_storage_location,
};

fn conversation(id: &str, updated_at: i64) -> ConversationRecord {
    ConversationRecord::new(
        id.to_string(),
        "user-1".to_string(),
        Some("vertex-gemini".to_string()),
        1_000,
        updated_at,
        vec![
            ConversationMessage {
                id: "message-1".to_string(),
                role: "user".to_string(),
                text: "Plan a quiet weekend".to_string(),
                timestamp: 1_500,
            },
            ConversationMessage {
                id: "message-2".to_string(),
                role: "assistant".to_string(),
                text: "Here is a calm two-day plan.".to_string(),
                timestamp: 1_600,
            },
        ],
    )
}

fn test_actors() -> (Arc<Mutex<ConversationStorage>>, Actors) {
    let directory = tempfile::tempdir().expect("temporary directory");
    let store = Arc::new(Mutex::new(ConversationStorage::Managed(
        ConversationStore::open(directory.path()).expect("conversation store"),
    )));
    std::mem::forget(directory);
    let actors = Actors::from_store("user-1".to_string(), Arc::clone(&store));
    (store, actors)
}

#[test]
fn loading_opens_a_conversation_and_returns_to_the_list() {
    let (_, actors) = test_actors();
    let mut machine = ConversationHistoryMachine::new(actors);
    machine.send(Event::Started);
    assert_eq!(
        machine.state,
        State::Loading {
            conversations: Vec::new()
        }
    );
    machine.send(Event::ConversationsLoaded(Ok(vec![
        conversation("conversation-1", 2_000).summary(),
    ])));
    assert!(matches!(machine.state, State::Ready { .. }));
    let transition = ConversationHistoryMachine::transition(
        &machine.state,
        &Event::ConversationRequested("conversation-1".to_string()),
    );
    assert_eq!(
        transition.effects,
        vec![Effect::LoadConversation("conversation-1".to_string())]
    );
    machine.send(Event::ConversationRequested("conversation-1".to_string()));
    machine.send(Event::ConversationLoaded(Ok(Some(conversation(
        "conversation-1",
        2_000,
    )))));
    assert!(matches!(
        machine.state,
        State::Ready {
            selected: Some(_),
            ..
        }
    ));
    machine.send(Event::BackRequested);
    assert!(matches!(machine.state, State::Ready { selected: None, .. }));
}

#[test]
fn deleting_removes_the_conversation_from_the_loaded_list() {
    let (_, actors) = test_actors();
    let mut machine = ConversationHistoryMachine::new(actors);
    machine.send(Event::Started);
    machine.send(Event::ConversationsLoaded(Ok(vec![
        conversation("conversation-1", 2_000).summary(),
    ])));
    machine.send(Event::DeleteRequested("conversation-1".to_string()));
    assert!(matches!(machine.state, State::ConfirmingDelete { .. }));
    machine.send(Event::DeleteConfirmed);
    assert!(matches!(machine.state, State::Deleting { .. }));
    machine.send(Event::DeleteCompleted(Ok("conversation-1".to_string())));
    assert_eq!(
        machine.state,
        State::Ready {
            conversations: Vec::new(),
            selected: None,
            error_message: None,
        }
    );
}

#[test]
fn started_from_ready_reloads_the_conversation_list() {
    let transition = ConversationHistoryMachine::transition(
        &State::Ready {
            conversations: Vec::new(),
            selected: None,
            error_message: None,
        },
        &Event::Started,
    );
    assert_eq!(
        transition.state,
        State::Loading {
            conversations: Vec::new()
        }
    );
    assert_eq!(transition.effects, vec![Effect::LoadConversations]);
}

#[test]
fn sqlite_save_loads_the_transcript_and_commits_an_outbox_entry() {
    let (store, _) = test_actors();
    let record = conversation("conversation-1", 2_000);
    store
        .lock()
        .expect("store lock")
        .save(&record)
        .expect("save conversation");
    let store = store.lock().expect("store lock");
    assert_eq!(
        store
            .list("user-1")
            .expect("list conversations")
            .first()
            .expect("summary")
            .message_count,
        2
    );
    assert_eq!(
        store
            .load("user-1", "conversation-1")
            .expect("load conversation"),
        Some(record)
    );
    assert_eq!(store.pending_outbox_count().expect("outbox count"), 1);
}

#[test]
fn sqlite_delete_removes_the_transcript_and_records_the_mutation() {
    let (store, _) = test_actors();
    store
        .lock()
        .expect("store lock")
        .save(&conversation("conversation-1", 2_000))
        .expect("save conversation");
    store
        .lock()
        .expect("store lock")
        .delete("user-1", "conversation-1")
        .expect("delete conversation");
    let store = store.lock().expect("store lock");
    assert!(
        store
            .load("user-1", "conversation-1")
            .expect("load conversation")
            .is_none()
    );
    assert_eq!(store.pending_outbox_count().expect("outbox count"), 2);
}

#[test]
fn directory_store_round_trips_message_identity_and_timestamps() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let mut store =
        DirectoryConversationStore::open(directory.path().to_path_buf()).expect("directory store");
    let record = conversation("conversation-1", 2_000);
    store.save(&record).expect("save conversation");

    assert_eq!(
        store
            .load("user-1", "conversation-1")
            .expect("load conversation"),
        Some(record.clone())
    );
    assert_eq!(
        store
            .list("user-1")
            .expect("list conversations")
            .first()
            .expect("summary")
            .message_count,
        2
    );

    let conversations = directory.path().join("AgentPlease").join("conversations");
    let entry = std::fs::read_dir(conversations)
        .expect("conversation directory")
        .next()
        .expect("conversation folder")
        .expect("conversation folder entry");
    assert!(
        entry
            .file_name()
            .to_string_lossy()
            .starts_with("19700101000001-plan-a-quiet-weekend")
    );

    store
        .delete("user-1", "conversation-1")
        .expect("delete conversation");
    assert!(
        store
            .load("user-1", "conversation-1")
            .expect("load deleted conversation")
            .is_none()
    );
}

#[test]
fn storage_migrates_between_managed_and_working_directory_locations() {
    let data_directory = tempfile::tempdir().expect("data directory");
    let working_directory = tempfile::tempdir().expect("working directory");
    let record = conversation("conversation-1", 2_000);
    let mut storage = ConversationStorage::Managed(
        ConversationStore::open(data_directory.path()).expect("conversation store"),
    );
    storage.save(&record).expect("save conversation");

    let migrated = storage
        .migrate_to(
            data_directory.path(),
            StorageLocation::WorkingDirectory {
                path: working_directory.path().to_path_buf(),
            },
        )
        .expect("migrate to working directory");
    assert_eq!(migrated, 1);
    assert_eq!(
        storage
            .load("user-1", "conversation-1")
            .expect("load migrated conversation"),
        Some(record.clone())
    );
    assert_eq!(
        load_storage_location(data_directory.path()).expect("storage location"),
        StorageLocation::WorkingDirectory {
            path: working_directory.path().to_path_buf()
        }
    );

    let migrated_back = storage
        .migrate_to(data_directory.path(), StorageLocation::Managed)
        .expect("migrate back to managed storage");
    assert_eq!(migrated_back, 1);
    assert_eq!(
        storage
            .load("user-1", "conversation-1")
            .expect("load managed conversation"),
        Some(record)
    );
    assert_eq!(storage.location(), StorageLocation::Managed);
}

#[test]
fn handoff_round_trips_the_full_conversation_contract() {
    let data_directory = tempfile::tempdir().expect("data directory");
    let working_directory = tempfile::tempdir().expect("working directory");
    let record = conversation("conversation-1", 2_000);
    let mut source = ConversationStorage::Managed(
        ConversationStore::open(data_directory.path()).expect("conversation store"),
    );
    source.save(&record).expect("save conversation");

    let json = export_handoff(&source, "linux").expect("export handoff");
    assert!(json.contains("\"messageCount\": 2"));
    assert!(json.contains("\"id\": \"message-1\""));
    assert!(json.contains("\"timestamp\": 1500"));

    let mut target = ConversationStorage::Directory(
        DirectoryConversationStore::open(working_directory.path().to_path_buf())
            .expect("directory store"),
    );
    target
        .save(&conversation("existing", 3_000))
        .expect("save existing conversation");
    assert_eq!(
        import_handoff(&mut target, &json).expect("import handoff"),
        1
    );
    assert!(
        target
            .load("user-1", "existing")
            .expect("load existing conversation")
            .is_some()
    );
    assert_eq!(
        target
            .load("user-1", "conversation-1")
            .expect("load imported conversation"),
        Some(record)
    );
    assert!(import_handoff(&mut target, "{\"manifest\":{\"schemaVersion\":2}}").is_err());
}

#[test]
fn handoff_imports_legacy_messages_without_identity_fields() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let mut storage = ConversationStorage::Directory(
        DirectoryConversationStore::open(directory.path().to_path_buf()).expect("directory store"),
    );
    let json = r#"{
        "manifest": {
            "schemaVersion": 1,
            "exportedAt": 1,
            "source": "linux",
            "grants": [],
            "conversations": [{
                "id": "legacy",
                "userId": "user-1",
                "title": "Legacy",
                "provider": null,
                "createdAt": 1,
                "updatedAt": 2,
                "messages": [{"role": "user", "text": "Old desktop message"}]
            }]
        }
    }"#;

    assert_eq!(
        import_handoff(&mut storage, json).expect("import legacy handoff"),
        1
    );
    let imported = storage
        .load("user-1", "legacy")
        .expect("load legacy conversation")
        .expect("legacy conversation");
    assert_eq!(imported.message_count, 1);
    assert!(!imported.messages[0].id.is_empty());
    assert_eq!(imported.messages[0].timestamp, 0);
}
