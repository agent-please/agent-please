use std::path::Path;

use agent_please_daemon_protocol::{
    ConversationId, DaemonEvent, EventEnvelope, TaskId, TaskSnapshot,
};
use jiff::Timestamp;
use rusqlite::{Connection, params};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JournalError {
    pub message: String,
}

impl std::fmt::Display for JournalError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for JournalError {}

impl From<rusqlite::Error> for JournalError {
    fn from(error: rusqlite::Error) -> Self {
        Self {
            message: error.to_string(),
        }
    }
}

impl From<serde_json::Error> for JournalError {
    fn from(error: serde_json::Error) -> Self {
        Self {
            message: error.to_string(),
        }
    }
}

pub struct SqliteTaskJournal {
    connection: Connection,
}

impl SqliteTaskJournal {
    pub fn open(path: impl AsRef<Path>) -> Result<Self, JournalError> {
        let journal = Self {
            connection: Connection::open(path)?,
        };
        journal.initialize()?;
        Ok(journal)
    }

    pub fn in_memory() -> Result<Self, JournalError> {
        let journal = Self {
            connection: Connection::open_in_memory()?,
        };
        journal.initialize()?;
        Ok(journal)
    }

    fn initialize(&self) -> Result<(), JournalError> {
        self.connection.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA foreign_keys = ON;
             CREATE TABLE IF NOT EXISTS events (
                 sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                 task_id TEXT,
                 conversation_id TEXT,
                 occurred_at_ms INTEGER NOT NULL,
                 event_json TEXT NOT NULL
             );
             CREATE TABLE IF NOT EXISTS task_snapshots (
                 task_id TEXT PRIMARY KEY,
                 snapshot_json TEXT NOT NULL,
                 updated_at_ms INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS commands (
                 command_id TEXT PRIMARY KEY,
                 received_at_ms INTEGER NOT NULL
             );",
        )?;
        let has_conversation_id = self
            .connection
            .prepare("PRAGMA table_info(events)")?
            .query_map([], |row| row.get::<_, String>(1))?
            .collect::<Result<Vec<_>, _>>()?
            .iter()
            .any(|column| column == "conversation_id");
        if !has_conversation_id {
            self.connection
                .execute("ALTER TABLE events ADD COLUMN conversation_id TEXT", [])?;
        }
        self.connection.execute_batch("PRAGMA user_version = 2;")?;
        Ok(())
    }

    pub fn append(
        &mut self,
        task_id: Option<TaskId>,
        event: DaemonEvent,
    ) -> Result<EventEnvelope, JournalError> {
        self.append_in_conversation(task_id, None, event)
    }

    pub fn append_in_conversation(
        &mut self,
        task_id: Option<TaskId>,
        conversation_id: Option<ConversationId>,
        event: DaemonEvent,
    ) -> Result<EventEnvelope, JournalError> {
        let transaction = self.connection.transaction()?;
        let occurred_at_ms = Timestamp::now().as_millisecond();
        let event_json = serde_json::to_string(&event)?;
        transaction.execute(
            "INSERT INTO events (task_id, conversation_id, occurred_at_ms, event_json)
             VALUES (?1, ?2, ?3, ?4)",
            params![
                task_id.map(|value| value.as_uuid().to_string()),
                conversation_id.map(|value| value.as_uuid().to_string()),
                occurred_at_ms,
                event_json
            ],
        )?;
        let sequence = transaction.last_insert_rowid() as u64;
        if let DaemonEvent::TaskSnapshot(snapshot) = &event {
            transaction.execute(
                "INSERT INTO task_snapshots (task_id, snapshot_json, updated_at_ms)
                 VALUES (?1, ?2, ?3)
                 ON CONFLICT(task_id) DO UPDATE SET
                     snapshot_json = excluded.snapshot_json,
                     updated_at_ms = excluded.updated_at_ms",
                params![
                    snapshot.task_id.as_uuid().to_string(),
                    serde_json::to_string(snapshot)?,
                    occurred_at_ms
                ],
            )?;
        }
        transaction.commit()?;
        Ok(EventEnvelope {
            version: agent_please_daemon_protocol::PROTOCOL_VERSION,
            sequence,
            task_id,
            conversation_id,
            occurred_at_ms,
            event,
        })
    }

    pub fn events_after(
        &self,
        sequence: u64,
        limit: u32,
    ) -> Result<Vec<EventEnvelope>, JournalError> {
        let mut statement = self.connection.prepare(
            "SELECT sequence, task_id, conversation_id, occurred_at_ms, event_json
             FROM events
             WHERE sequence > ?1
             ORDER BY sequence ASC
             LIMIT ?2",
        )?;
        let rows = statement.query_map(params![sequence as i64, limit as i64], |row| {
            let task_id: Option<String> = row.get(1)?;
            let task_id = task_id
                .map(|value| uuid::Uuid::parse_str(&value))
                .transpose()
                .map_err(|error| {
                    rusqlite::Error::FromSqlConversionFailure(
                        1,
                        rusqlite::types::Type::Text,
                        Box::new(error),
                    )
                })?
                .map(TaskId::from_uuid);
            let conversation_id: Option<String> = row.get(2)?;
            let conversation_id = conversation_id
                .map(|value| uuid::Uuid::parse_str(&value).map(ConversationId::from_uuid))
                .transpose()
                .map_err(|error| {
                    rusqlite::Error::FromSqlConversionFailure(
                        2,
                        rusqlite::types::Type::Text,
                        Box::new(error),
                    )
                })?;
            let event_json: String = row.get(4)?;
            let event = serde_json::from_str(&event_json).map_err(|error| {
                rusqlite::Error::FromSqlConversionFailure(
                    4,
                    rusqlite::types::Type::Text,
                    Box::new(error),
                )
            })?;
            Ok(EventEnvelope {
                version: agent_please_daemon_protocol::PROTOCOL_VERSION,
                sequence: row.get::<_, i64>(0)? as u64,
                task_id,
                conversation_id,
                occurred_at_ms: row.get(3)?,
                event,
            })
        })?;
        rows.collect::<Result<Vec<_>, _>>()
            .map_err(JournalError::from)
    }

    pub fn snapshots(&self) -> Result<Vec<TaskSnapshot>, JournalError> {
        let mut statement = self
            .connection
            .prepare("SELECT snapshot_json FROM task_snapshots ORDER BY updated_at_ms DESC")?;
        let rows = statement.query_map([], |row| {
            let snapshot_json: String = row.get(0)?;
            serde_json::from_str(&snapshot_json).map_err(|error| {
                rusqlite::Error::FromSqlConversionFailure(
                    0,
                    rusqlite::types::Type::Text,
                    Box::new(error),
                )
            })
        })?;
        rows.collect::<Result<Vec<_>, _>>()
            .map_err(JournalError::from)
    }

    pub fn last_sequence(&self) -> Result<u64, JournalError> {
        let sequence = self.connection.query_row(
            "SELECT COALESCE(MAX(sequence), 0) FROM events",
            [],
            |row| row.get::<_, i64>(0),
        )?;
        Ok(sequence as u64)
    }

    pub fn record_command_once(
        &mut self,
        command_id: agent_please_daemon_protocol::CommandId,
    ) -> Result<bool, JournalError> {
        let inserted = self.connection.execute(
            "INSERT OR IGNORE INTO commands (command_id, received_at_ms)
             VALUES (?1, ?2)",
            params![
                command_id.as_uuid().to_string(),
                Timestamp::now().as_millisecond()
            ],
        )?;
        Ok(inserted == 1)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use agent_please_daemon_protocol::TaskState;

    #[test]
    fn journal_assigns_sequences_and_persists_snapshots() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("journal.sqlite3");
        let task_id = TaskId::new();
        let mut journal = SqliteTaskJournal::open(&path).unwrap();
        let mut snapshot = TaskSnapshot::queued(task_id, "Clean the inbox".to_string());

        let first = journal
            .append(Some(task_id), DaemonEvent::TaskSnapshot(snapshot.clone()))
            .unwrap();
        assert_eq!(first.sequence, 1);

        snapshot.state = TaskState::Running;
        let second = journal
            .append(Some(task_id), DaemonEvent::TaskSnapshot(snapshot.clone()))
            .unwrap();
        assert_eq!(second.sequence, 2);
        drop(journal);

        let reopened = SqliteTaskJournal::open(&path).unwrap();
        assert_eq!(reopened.last_sequence().unwrap(), 2);
        assert_eq!(reopened.snapshots().unwrap(), vec![snapshot]);
        let replay = reopened.events_after(1, 10).unwrap();
        assert_eq!(replay.len(), 1);
        assert_eq!(replay[0].sequence, 2);
    }

    #[test]
    fn journal_migrates_the_conversation_column_and_preserves_old_events() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("daemon.sqlite3");
        let task_id = TaskId::new();
        let conversation_id = ConversationId::new();
        {
            let connection = rusqlite::Connection::open(&path).unwrap();
            connection
                .execute_batch(
                    "CREATE TABLE events (
                         sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                         task_id TEXT,
                         occurred_at_ms INTEGER NOT NULL,
                         event_json TEXT NOT NULL
                     );
                     CREATE TABLE task_snapshots (
                         task_id TEXT PRIMARY KEY,
                         snapshot_json TEXT NOT NULL,
                         updated_at_ms INTEGER NOT NULL
                     );
                     CREATE TABLE commands (
                         command_id TEXT PRIMARY KEY,
                         received_at_ms INTEGER NOT NULL
                     );",
                )
                .unwrap();
            let snapshot = TaskSnapshot::queued(task_id, "legacy task".to_string());
            connection
                .execute(
                    "INSERT INTO events (task_id, occurred_at_ms, event_json)
                     VALUES (?1, 1, ?2)",
                    params![
                        task_id.as_uuid().to_string(),
                        serde_json::to_string(&DaemonEvent::TaskSnapshot(snapshot)).unwrap()
                    ],
                )
                .unwrap();
        }

        let mut journal = SqliteTaskJournal::open(&path).unwrap();
        let appended = journal
            .append_in_conversation(
                Some(task_id),
                Some(conversation_id),
                DaemonEvent::ConversationDeleted { conversation_id },
            )
            .unwrap();
        assert_eq!(appended.conversation_id, Some(conversation_id));
        let events = journal.events_after(0, 10).unwrap();
        assert_eq!(events.len(), 2);
        assert_eq!(events[0].conversation_id, None);
        assert_eq!(events[1].conversation_id, Some(conversation_id));
    }

    #[test]
    fn journal_replays_only_events_after_cursor() {
        let mut journal = SqliteTaskJournal::in_memory().unwrap();
        for _ in 0..3 {
            journal.append(None, DaemonEvent::Pong).unwrap();
        }
        let replay = journal.events_after(1, 1).unwrap();
        assert_eq!(replay.len(), 1);
        assert_eq!(replay[0].sequence, 2);
    }
}
