use std::path::{Path, PathBuf};
use std::sync::mpsc::{Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::routes::home::home_machine::{BLOBS_DIRECTORY_NAME, DATABASE_FILE_NAME};

fn new_message_id() -> String {
    Uuid::new_v4().to_string()
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationMessage {
    #[serde(default = "new_message_id")]
    pub id: String,
    pub role: String,
    pub text: String,
    #[serde(default)]
    pub timestamp: i64,
}

impl ConversationMessage {
    pub fn new(role: String, text: String) -> Self {
        Self {
            id: new_message_id(),
            role,
            text,
            timestamp: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as i64,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationRecord {
    pub id: String,
    #[serde(rename = "userId")]
    pub user_id: String,
    pub title: String,
    pub provider: Option<String>,
    #[serde(rename = "createdAt")]
    pub created_at: i64,
    #[serde(rename = "updatedAt")]
    pub updated_at: i64,
    pub messages: Vec<ConversationMessage>,
    #[serde(rename = "messageCount", default)]
    pub message_count: usize,
}

impl ConversationRecord {
    pub fn new(
        id: String,
        user_id: String,
        provider: Option<String>,
        created_at: i64,
        updated_at: i64,
        messages: Vec<ConversationMessage>,
    ) -> Self {
        let title_source = messages
            .iter()
            .find(|message| message.role == "user")
            .or_else(|| messages.iter().find(|message| message.role != "tool"))
            .map(|message| message.text.as_str())
            .unwrap_or("Conversation");
        let title: String = title_source.chars().take(60).collect();
        let message_count = messages.len();
        Self {
            id,
            user_id,
            title,
            provider,
            created_at,
            updated_at,
            messages,
            message_count,
        }
    }

    pub fn summary(&self) -> ConversationSummary {
        ConversationSummary {
            id: self.id.clone(),
            user_id: self.user_id.clone(),
            title: self.title.clone(),
            provider: self.provider.clone(),
            created_at: self.created_at,
            updated_at: self.updated_at,
            message_count: self.message_count,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConversationSummary {
    pub id: String,
    #[serde(rename = "userId")]
    pub user_id: String,
    pub title: String,
    pub provider: Option<String>,
    #[serde(rename = "createdAt")]
    pub created_at: i64,
    #[serde(rename = "updatedAt")]
    pub updated_at: i64,
    #[serde(rename = "messageCount")]
    pub message_count: usize,
}

#[derive(Serialize)]
struct ConversationOutboxPayload<'a> {
    conversation: &'a ConversationRecord,
}

pub struct ConversationStore {
    connection: Connection,
}

impl ConversationStore {
    pub fn open(data_directory: &Path) -> Result<Self, String> {
        std::fs::create_dir_all(data_directory).map_err(|error| {
            format!(
                "Couldn't create the local data directory {}: {error}",
                data_directory.display()
            )
        })?;
        std::fs::create_dir_all(data_directory.join(BLOBS_DIRECTORY_NAME)).map_err(|error| {
            format!(
                "Couldn't create the local blobs directory in {}: {error}",
                data_directory.display()
            )
        })?;
        let database_path = data_directory.join(DATABASE_FILE_NAME);
        let connection = Connection::open(&database_path).map_err(|error| {
            format!(
                "Couldn't open the local database {}: {error}",
                database_path.display()
            )
        })?;
        connection
            .execute_batch(
                "PRAGMA journal_mode = WAL;
                 PRAGMA synchronous = FULL;
                 PRAGMA foreign_keys = ON;
                 PRAGMA busy_timeout = 5000;
                 CREATE TABLE IF NOT EXISTS conversations (
                     user_id TEXT NOT NULL,
                     id TEXT NOT NULL,
                     title TEXT NOT NULL,
                     provider TEXT,
                     created_at_milliseconds INTEGER NOT NULL,
                     updated_at_milliseconds INTEGER NOT NULL,
                     PRIMARY KEY (user_id, id)
                 ) STRICT;
                 CREATE TABLE IF NOT EXISTS conversation_messages (
                     user_id TEXT NOT NULL,
                     conversation_id TEXT NOT NULL,
                     position INTEGER NOT NULL,
                     role TEXT NOT NULL,
                     text TEXT NOT NULL,
                     id TEXT NOT NULL DEFAULT '',
                     timestamp_milliseconds INTEGER NOT NULL DEFAULT 0,
                     PRIMARY KEY (user_id, conversation_id, position),
                     FOREIGN KEY (user_id, conversation_id)
                         REFERENCES conversations(user_id, id)
                         ON DELETE CASCADE
                 ) STRICT;
                 CREATE TABLE IF NOT EXISTS conversation_outbox (
                     command_id TEXT PRIMARY KEY NOT NULL,
                     user_id TEXT NOT NULL,
                     conversation_id TEXT NOT NULL,
                     operation TEXT NOT NULL,
                     payload_json TEXT NOT NULL,
                     created_at_milliseconds INTEGER NOT NULL,
                     attempts INTEGER NOT NULL DEFAULT 0,
                     last_error TEXT
                 ) STRICT;
                 CREATE INDEX IF NOT EXISTS conversation_outbox_created_at
                     ON conversation_outbox(created_at_milliseconds);
                 CREATE INDEX IF NOT EXISTS conversations_updated_at
                     ON conversations(user_id, updated_at_milliseconds DESC, id DESC);",
            )
            .map_err(|error| format!("Couldn't initialize conversation storage: {error}"))?;
        let has_message_id = connection
            .query_row(
                "SELECT COUNT(*) FROM pragma_table_info('conversation_messages') WHERE name = 'id'",
                [],
                |row| row.get::<_, i64>(0),
            )
            .map_err(|error| format!("Couldn't inspect the transcript schema: {error}"))?;
        if has_message_id == 0 {
            connection
                .execute_batch(
                    "ALTER TABLE conversation_messages ADD COLUMN id TEXT NOT NULL DEFAULT '';",
                )
                .map_err(|error| format!("Couldn't migrate the transcript schema: {error}"))?;
        }
        let has_message_timestamp = connection
            .query_row(
                "SELECT COUNT(*) FROM pragma_table_info('conversation_messages') WHERE name = 'timestamp_milliseconds'",
                [],
                |row| row.get::<_, i64>(0),
            )
            .map_err(|error| format!("Couldn't inspect the transcript schema: {error}"))?;
        if has_message_timestamp == 0 {
            connection
                .execute_batch(
                    "ALTER TABLE conversation_messages ADD COLUMN timestamp_milliseconds INTEGER NOT NULL DEFAULT 0;",
                )
                .map_err(|error| format!("Couldn't migrate the transcript schema: {error}"))?;
        }
        Ok(Self { connection })
    }

    pub fn list(&self, user_id: &str) -> Result<Vec<ConversationSummary>, String> {
        let mut statement = self
            .connection
            .prepare(
                "SELECT conversations.id,
                        conversations.user_id,
                        conversations.title,
                        conversations.provider,
                        conversations.created_at_milliseconds,
                        conversations.updated_at_milliseconds,
                        COUNT(conversation_messages.position)
                 FROM conversations
                 LEFT JOIN conversation_messages
                   ON conversation_messages.user_id = conversations.user_id
                  AND conversation_messages.conversation_id = conversations.id
                 WHERE conversations.user_id = ?1
                 GROUP BY conversations.user_id, conversations.id
                 ORDER BY conversations.updated_at_milliseconds DESC,
                          conversations.id DESC",
            )
            .map_err(|error| format!("Couldn't read conversations: {error}"))?;
        let conversations = statement
            .query_map([user_id], |row| {
                Ok(ConversationSummary {
                    id: row.get(0)?,
                    user_id: row.get(1)?,
                    title: row.get(2)?,
                    provider: row.get(3)?,
                    created_at: row.get(4)?,
                    updated_at: row.get(5)?,
                    message_count: row.get::<_, i64>(6)? as usize,
                })
            })
            .map_err(|error| format!("Couldn't read conversations: {error}"))?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|error| format!("Couldn't read conversations: {error}"))?;
        Ok(conversations)
    }

    pub fn load(
        &self,
        user_id: &str,
        conversation_id: &str,
    ) -> Result<Option<ConversationRecord>, String> {
        let mut conversation_statement = self
            .connection
            .prepare(
                "SELECT id, user_id, title, provider,
                        created_at_milliseconds, updated_at_milliseconds
                 FROM conversations
                 WHERE user_id = ?1 AND id = ?2",
            )
            .map_err(|error| format!("Couldn't read the conversation: {error}"))?;
        let mut conversations = conversation_statement
            .query_map(params![user_id, conversation_id], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, Option<String>>(3)?,
                    row.get::<_, i64>(4)?,
                    row.get::<_, i64>(5)?,
                ))
            })
            .map_err(|error| format!("Couldn't read the conversation: {error}"))?;
        let Some(conversation) = conversations
            .next()
            .transpose()
            .map_err(|error| format!("Couldn't read the conversation: {error}"))?
        else {
            return Ok(None);
        };
        let mut message_statement = self
            .connection
            .prepare(
                "SELECT role, text, id, timestamp_milliseconds
                 FROM conversation_messages
                 WHERE user_id = ?1 AND conversation_id = ?2
                 ORDER BY position ASC",
            )
            .map_err(|error| format!("Couldn't read the transcript: {error}"))?;
        let messages = message_statement
            .query_map(params![user_id, conversation_id], |row| {
                Ok(ConversationMessage {
                    role: row.get(0)?,
                    text: row.get(1)?,
                    id: row.get(2)?,
                    timestamp: row.get(3)?,
                })
            })
            .map_err(|error| format!("Couldn't read the transcript: {error}"))?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|error| format!("Couldn't read the transcript: {error}"))?;
        let message_count = messages.len();
        Ok(Some(ConversationRecord {
            id: conversation.0,
            user_id: conversation.1,
            title: conversation.2,
            provider: conversation.3,
            created_at: conversation.4,
            updated_at: conversation.5,
            messages,
            message_count,
        }))
    }

    pub fn save(&mut self, conversation: &ConversationRecord) -> Result<(), String> {
        let transaction = self
            .connection
            .transaction()
            .map_err(|error| format!("Couldn't start the conversation save: {error}"))?;
        let existing_updated_at = transaction
            .query_row(
                "SELECT updated_at_milliseconds
                 FROM conversations
                 WHERE user_id = ?1 AND id = ?2",
                params![conversation.user_id, conversation.id],
                |row| row.get::<_, i64>(0),
            )
            .optional()
            .map_err(|error| format!("Couldn't inspect the saved conversation: {error}"))?;
        if existing_updated_at.is_some_and(|updated_at| updated_at > conversation.updated_at) {
            return Ok(());
        }
        transaction
            .execute(
                "INSERT INTO conversations (
                     user_id, id, title, provider,
                     created_at_milliseconds, updated_at_milliseconds
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT(user_id, id) DO UPDATE SET
                     title = excluded.title,
                     provider = excluded.provider,
                     created_at_milliseconds = excluded.created_at_milliseconds,
                     updated_at_milliseconds = excluded.updated_at_milliseconds",
                params![
                    conversation.user_id,
                    conversation.id,
                    conversation.title,
                    conversation.provider,
                    conversation.created_at,
                    conversation.updated_at,
                ],
            )
            .map_err(|error| format!("Couldn't save the conversation: {error}"))?;
        transaction
            .execute(
                "DELETE FROM conversation_messages
                 WHERE user_id = ?1 AND conversation_id = ?2",
                params![conversation.user_id, conversation.id],
            )
            .map_err(|error| format!("Couldn't replace the transcript: {error}"))?;
        for (position, message) in conversation.messages.iter().enumerate() {
            transaction
                .execute(
                    "INSERT INTO conversation_messages (
                             user_id, conversation_id, position, role, text,
                             id, timestamp_milliseconds
                         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                    params![
                        conversation.user_id,
                        conversation.id,
                        position as i64,
                        message.role,
                        message.text,
                        message.id,
                        message.timestamp,
                    ],
                )
                .map_err(|error| format!("Couldn't save the transcript: {error}"))?;
        }
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        let payload_json = serde_json::to_string(&ConversationOutboxPayload { conversation })
            .map_err(|error| format!("Couldn't encode the conversation outbox entry: {error}"))?;
        transaction
            .execute(
                "INSERT INTO conversation_outbox (
                     command_id, user_id, conversation_id, operation,
                     payload_json, created_at_milliseconds
                 ) VALUES (?1, ?2, ?3, 'conversation.saved', ?4, ?5)",
                params![
                    Uuid::new_v4().to_string(),
                    conversation.user_id,
                    conversation.id,
                    payload_json,
                    now,
                ],
            )
            .map_err(|error| format!("Couldn't save the conversation outbox entry: {error}"))?;
        transaction
            .commit()
            .map_err(|error| format!("Couldn't commit the conversation save: {error}"))
    }

    pub fn delete(&mut self, user_id: &str, conversation_id: &str) -> Result<(), String> {
        let transaction = self
            .connection
            .transaction()
            .map_err(|error| format!("Couldn't start the conversation deletion: {error}"))?;
        transaction
            .execute(
                "DELETE FROM conversations
                 WHERE user_id = ?1 AND id = ?2",
                params![user_id, conversation_id],
            )
            .map_err(|error| format!("Couldn't delete the conversation: {error}"))?;
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        let payload_json = serde_json::json!({
            "userId": user_id,
            "conversationId": conversation_id,
        })
        .to_string();
        transaction
            .execute(
                "INSERT INTO conversation_outbox (
                     command_id, user_id, conversation_id, operation,
                     payload_json, created_at_milliseconds
                 ) VALUES (?1, ?2, ?3, 'conversation.deleted', ?4, ?5)",
                params![
                    Uuid::new_v4().to_string(),
                    user_id,
                    conversation_id,
                    payload_json,
                    now,
                ],
            )
            .map_err(|error| format!("Couldn't save the conversation outbox entry: {error}"))?;
        transaction
            .commit()
            .map_err(|error| format!("Couldn't commit the conversation deletion: {error}"))
    }

    pub fn delete_all_for_user(&mut self, user_id: &str) -> Result<(), String> {
        let transaction = self
            .connection
            .transaction()
            .map_err(|error| format!("Couldn't start local conversation deletion: {error}"))?;
        transaction
            .execute(
                "DELETE FROM conversations WHERE user_id = ?1",
                params![user_id],
            )
            .map_err(|error| format!("Couldn't delete local conversations: {error}"))?;
        transaction
            .execute(
                "DELETE FROM conversation_outbox WHERE user_id = ?1",
                params![user_id],
            )
            .map_err(|error| format!("Couldn't delete local conversation changes: {error}"))?;
        transaction
            .commit()
            .map_err(|error| format!("Couldn't commit local conversation deletion: {error}"))
    }

    pub fn export_all(&self) -> Result<Vec<ConversationRecord>, String> {
        let mut statement = self
            .connection
            .prepare("SELECT DISTINCT user_id FROM conversations")
            .map_err(|error| format!("Couldn't read conversations: {error}"))?;
        let user_ids = statement
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|error| format!("Couldn't read conversations: {error}"))?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|error| format!("Couldn't read conversations: {error}"))?;
        let mut records = Vec::new();
        for user_id in user_ids {
            for summary in self.list(&user_id)? {
                if let Some(record) = self.load(&user_id, &summary.id)? {
                    records.push(record);
                }
            }
        }
        Ok(records)
    }

    pub fn replace_all(&mut self, records: &[ConversationRecord]) -> Result<(), String> {
        for record in records {
            self.save(record)?;
        }
        Ok(())
    }

    pub fn pending_outbox_count(&self) -> Result<usize, String> {
        let count = self
            .connection
            .query_row("SELECT COUNT(*) FROM conversation_outbox", [], |row| {
                row.get::<_, i64>(0)
            })
            .map_err(|error| format!("Couldn't count local conversation changes: {error}"))?;
        Ok(count as usize)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum StorageLocation {
    Managed,
    WorkingDirectory { path: PathBuf },
}

pub struct DirectoryConversationStore {
    root: PathBuf,
}

#[derive(Serialize, Deserialize)]
struct StoredConversationMetadata {
    #[serde(rename = "schemaVersion")]
    schema_version: u32,
    id: String,
    #[serde(rename = "userId")]
    user_id: String,
    title: String,
    provider: Option<String>,
    #[serde(rename = "createdAt")]
    created_at: i64,
    #[serde(rename = "updatedAt")]
    updated_at: i64,
    #[serde(rename = "messageCount")]
    message_count: usize,
}

impl DirectoryConversationStore {
    pub fn open(root: PathBuf) -> Result<Self, String> {
        if !root.is_dir() {
            return Err(format!(
                "The working folder {} is unavailable.",
                root.display()
            ));
        }
        Ok(Self { root })
    }

    fn conversations_directory(&self) -> PathBuf {
        self.root.join("AgentPlease").join("conversations")
    }

    fn read_all(&self) -> Result<Vec<ConversationRecord>, String> {
        let directory = self.conversations_directory();
        if !directory.exists() {
            return Ok(Vec::new());
        }
        let mut records = Vec::new();
        for entry in std::fs::read_dir(&directory)
            .map_err(|error| format!("Couldn't read the working folder: {error}"))?
        {
            let entry =
                entry.map_err(|error| format!("Couldn't read a conversation folder: {error}"))?;
            if !entry.file_type().map(|kind| kind.is_dir()).unwrap_or(false) {
                continue;
            }
            let metadata_path = entry.path().join(".agent-please").join("metadata.json");
            let Ok(metadata_text) = std::fs::read_to_string(&metadata_path) else {
                continue;
            };
            let Ok(metadata) = serde_json::from_str::<StoredConversationMetadata>(&metadata_text)
            else {
                continue;
            };
            let messages_path = entry
                .path()
                .join(".agent-please")
                .join("conversation.jsonl");
            let messages = std::fs::read_to_string(&messages_path)
                .unwrap_or_default()
                .lines()
                .filter(|line| !line.trim().is_empty())
                .filter_map(|line| serde_json::from_str::<ConversationMessage>(line).ok())
                .collect::<Vec<_>>();
            if messages.len() != metadata.message_count {
                return Err(format!(
                    "The transcript for '{}' is incomplete.",
                    metadata.title
                ));
            }
            records.push(ConversationRecord {
                id: metadata.id,
                user_id: metadata.user_id,
                title: metadata.title,
                provider: metadata.provider,
                created_at: metadata.created_at,
                updated_at: metadata.updated_at,
                messages,
                message_count: metadata.message_count,
            });
        }
        Ok(records)
    }

    fn write_record(&self, record: &ConversationRecord) -> Result<(), String> {
        let directory = self.conversations_directory();
        std::fs::create_dir_all(&directory)
            .map_err(|error| format!("Couldn't create the working folder: {error}"))?;
        let timestamp = chrono::DateTime::from_timestamp_millis(record.created_at)
            .map(|date| date.format("%Y%m%d%H%M%S").to_string())
            .unwrap_or_else(|| "conversation".to_string());
        let slug = record
            .title
            .to_lowercase()
            .chars()
            .map(|character| {
                if character.is_ascii_alphanumeric() {
                    character
                } else {
                    '-'
                }
            })
            .collect::<String>()
            .trim_matches('-')
            .chars()
            .take(60)
            .collect::<String>();
        let base_name = format!(
            "{timestamp}-{}",
            if slug.is_empty() {
                "conversation"
            } else {
                &slug
            }
        );
        let mut target = None;
        if directory.exists() {
            for entry in std::fs::read_dir(&directory)
                .map_err(|error| format!("Couldn't read the working folder: {error}"))?
            {
                let entry = entry
                    .map_err(|error| format!("Couldn't read a conversation folder: {error}"))?;
                let metadata_path = entry.path().join(".agent-please").join("metadata.json");
                let Ok(metadata_text) = std::fs::read_to_string(&metadata_path) else {
                    continue;
                };
                let Ok(metadata) =
                    serde_json::from_str::<StoredConversationMetadata>(&metadata_text)
                else {
                    continue;
                };
                if metadata.id == record.id && metadata.user_id == record.user_id {
                    target = Some(entry.path());
                    break;
                }
            }
        }
        let mut suffix = 2;
        let target = loop {
            if let Some(target) = target {
                break target;
            }
            let candidate = directory.join(if suffix == 2 {
                base_name.clone()
            } else {
                format!("{base_name}-{suffix}")
            });
            if !candidate.exists() {
                break candidate;
            }
            suffix += 1;
        };
        let metadata_directory = target.join(".agent-please");
        std::fs::create_dir_all(&metadata_directory)
            .map_err(|error| format!("Couldn't create the conversation folder: {error}"))?;
        let metadata = StoredConversationMetadata {
            schema_version: 1,
            id: record.id.clone(),
            user_id: record.user_id.clone(),
            title: record.title.clone(),
            provider: record.provider.clone(),
            created_at: record.created_at,
            updated_at: record.updated_at,
            message_count: record.messages.len(),
        };
        std::fs::write(
            metadata_directory.join("metadata.json"),
            serde_json::to_vec_pretty(&metadata)
                .map_err(|error| format!("Couldn't encode conversation metadata: {error}"))?,
        )
        .map_err(|error| format!("Couldn't write conversation metadata: {error}"))?;
        let transcript = record
            .messages
            .iter()
            .map(serde_json::to_string)
            .collect::<Result<Vec<_>, _>>()
            .map_err(|error| format!("Couldn't encode the transcript: {error}"))?
            .join("\n");
        std::fs::write(
            metadata_directory.join("conversation.jsonl"),
            if transcript.is_empty() {
                String::new()
            } else {
                format!("{transcript}\n")
            },
        )
        .map_err(|error| format!("Couldn't write the transcript: {error}"))?;
        Ok(())
    }

    pub fn list(&self, user_id: &str) -> Result<Vec<ConversationSummary>, String> {
        let mut records = self
            .read_all()?
            .into_iter()
            .filter(|record| record.user_id == user_id)
            .map(|record| record.summary())
            .collect::<Vec<_>>();
        records.sort_by(|left, right| {
            right
                .updated_at
                .cmp(&left.updated_at)
                .then_with(|| right.id.cmp(&left.id))
        });
        Ok(records)
    }

    pub fn load(
        &self,
        user_id: &str,
        conversation_id: &str,
    ) -> Result<Option<ConversationRecord>, String> {
        Ok(self
            .read_all()?
            .into_iter()
            .find(|record| record.user_id == user_id && record.id == conversation_id))
    }

    pub fn save(&mut self, record: &ConversationRecord) -> Result<(), String> {
        if let Some(existing) = self.load(&record.user_id, &record.id)?
            && existing.updated_at > record.updated_at
        {
            return Ok(());
        }
        self.write_record(record)
    }

    pub fn delete(&mut self, user_id: &str, conversation_id: &str) -> Result<(), String> {
        let directory = self.conversations_directory();
        if !directory.exists() {
            return Ok(());
        }
        for entry in std::fs::read_dir(&directory)
            .map_err(|error| format!("Couldn't read the working folder: {error}"))?
        {
            let entry =
                entry.map_err(|error| format!("Couldn't read a conversation folder: {error}"))?;
            let metadata_path = entry.path().join(".agent-please").join("metadata.json");
            let Ok(metadata_text) = std::fs::read_to_string(&metadata_path) else {
                continue;
            };
            let Ok(metadata) = serde_json::from_str::<StoredConversationMetadata>(&metadata_text)
            else {
                continue;
            };
            if metadata.id == conversation_id && metadata.user_id == user_id {
                std::fs::remove_dir_all(entry.path())
                    .map_err(|error| format!("Couldn't delete the conversation: {error}"))?;
            }
        }
        Ok(())
    }

    pub fn delete_all_for_user(&mut self, user_id: &str) -> Result<(), String> {
        let directory = self.conversations_directory();
        if !directory.exists() {
            return Ok(());
        }
        for entry in std::fs::read_dir(&directory)
            .map_err(|error| format!("Couldn't read the working folder: {error}"))?
        {
            let entry =
                entry.map_err(|error| format!("Couldn't read a conversation folder: {error}"))?;
            let metadata_path = entry.path().join(".agent-please").join("metadata.json");
            let Ok(metadata_text) = std::fs::read_to_string(&metadata_path) else {
                continue;
            };
            let Ok(metadata) = serde_json::from_str::<StoredConversationMetadata>(&metadata_text)
            else {
                continue;
            };
            if metadata.user_id == user_id {
                std::fs::remove_dir_all(entry.path())
                    .map_err(|error| format!("Couldn't delete the conversation: {error}"))?;
            }
        }
        Ok(())
    }

    pub fn export_all(&self) -> Result<Vec<ConversationRecord>, String> {
        self.read_all()
    }

    pub fn replace_all(&mut self, records: &[ConversationRecord]) -> Result<(), String> {
        let directory = self.conversations_directory();
        if directory.exists() {
            std::fs::remove_dir_all(&directory)
                .map_err(|error| format!("Couldn't clear the working folder: {error}"))?;
        }
        for record in records {
            self.write_record(record)?;
        }
        Ok(())
    }
}

pub enum ConversationStorage {
    Managed(ConversationStore),
    Directory(DirectoryConversationStore),
}

impl ConversationStorage {
    pub fn open(data_directory: &Path) -> Result<Self, String> {
        Self::open_at(data_directory, &load_storage_location(data_directory)?)
    }

    fn open_at(data_directory: &Path, location: &StorageLocation) -> Result<Self, String> {
        match location {
            StorageLocation::Managed => Ok(Self::Managed(ConversationStore::open(data_directory)?)),
            StorageLocation::WorkingDirectory { path } => Ok(Self::Directory(
                DirectoryConversationStore::open(path.clone())?,
            )),
        }
    }

    pub fn location(&self) -> StorageLocation {
        match self {
            Self::Managed(_) => StorageLocation::Managed,
            Self::Directory(store) => StorageLocation::WorkingDirectory {
                path: store.root.clone(),
            },
        }
    }

    pub fn list(&self, user_id: &str) -> Result<Vec<ConversationSummary>, String> {
        match self {
            Self::Managed(store) => store.list(user_id),
            Self::Directory(store) => store.list(user_id),
        }
    }

    pub fn load(
        &self,
        user_id: &str,
        conversation_id: &str,
    ) -> Result<Option<ConversationRecord>, String> {
        match self {
            Self::Managed(store) => store.load(user_id, conversation_id),
            Self::Directory(store) => store.load(user_id, conversation_id),
        }
    }

    pub fn save(&mut self, record: &ConversationRecord) -> Result<(), String> {
        match self {
            Self::Managed(store) => store.save(record),
            Self::Directory(store) => store.save(record),
        }
    }

    pub fn delete(&mut self, user_id: &str, conversation_id: &str) -> Result<(), String> {
        match self {
            Self::Managed(store) => store.delete(user_id, conversation_id),
            Self::Directory(store) => store.delete(user_id, conversation_id),
        }
    }

    pub fn delete_all_for_user(&mut self, user_id: &str) -> Result<(), String> {
        match self {
            Self::Managed(store) => store.delete_all_for_user(user_id),
            Self::Directory(store) => store.delete_all_for_user(user_id),
        }
    }

    pub fn export_all(&self) -> Result<Vec<ConversationRecord>, String> {
        match self {
            Self::Managed(store) => store.export_all(),
            Self::Directory(store) => store.export_all(),
        }
    }

    pub fn replace_all(&mut self, records: &[ConversationRecord]) -> Result<(), String> {
        match self {
            Self::Managed(store) => store.replace_all(records),
            Self::Directory(store) => store.replace_all(records),
        }
    }

    pub fn pending_outbox_count(&self) -> Result<usize, String> {
        match self {
            Self::Managed(store) => store.pending_outbox_count(),
            Self::Directory(_) => Ok(0),
        }
    }

    pub fn migrate_to(
        &mut self,
        data_directory: &Path,
        location: StorageLocation,
    ) -> Result<usize, String> {
        let records = self.export_all()?;
        let mut target = match &location {
            StorageLocation::Managed => Self::Managed(ConversationStore::open(data_directory)?),
            StorageLocation::WorkingDirectory { path } => {
                Self::Directory(DirectoryConversationStore::open(path.clone())?)
            }
        };
        let existing = target.export_all()?;
        let mut merged = existing;
        merged.retain(|record| {
            !records
                .iter()
                .any(|source| source.user_id == record.user_id && source.id == record.id)
        });
        merged.extend(records.iter().cloned());
        target.replace_all(&merged)?;
        save_storage_location(data_directory, &location)?;
        let count = records.len();
        *self = target;
        Ok(count)
    }

    pub fn switch_to(
        &mut self,
        data_directory: &Path,
        location: StorageLocation,
        import_existing: bool,
    ) -> Result<usize, String> {
        if import_existing {
            return self.migrate_to(data_directory, location);
        }
        let target = Self::open_at(data_directory, &location)?;
        save_storage_location(data_directory, &location)?;
        let count = target.export_all()?.len();
        *self = target;
        Ok(count)
    }
}

pub fn load_storage_location(data_directory: &Path) -> Result<StorageLocation, String> {
    let path = data_directory.join("storage-location.json");
    match std::fs::read_to_string(&path) {
        Ok(contents) => serde_json::from_str(&contents)
            .map_err(|error| format!("The storage location is invalid: {error}")),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(StorageLocation::Managed),
        Err(error) => Err(format!("Couldn't read the storage location: {error}")),
    }
}

pub fn save_storage_location(
    data_directory: &Path,
    location: &StorageLocation,
) -> Result<(), String> {
    std::fs::create_dir_all(data_directory)
        .map_err(|error| format!("Couldn't create the data directory: {error}"))?;
    let contents = serde_json::to_vec_pretty(location)
        .map_err(|error| format!("Couldn't encode the storage location: {error}"))?;
    std::fs::write(data_directory.join("storage-location.json"), contents)
        .map_err(|error| format!("Couldn't save the storage location: {error}"))
}

#[derive(Serialize, Deserialize)]
struct HandoffManifest {
    #[serde(rename = "schemaVersion")]
    schema_version: u32,
    #[serde(rename = "exportedAt")]
    exported_at: i64,
    source: String,
    conversations: Vec<ConversationRecord>,
    grants: Vec<serde_json::Value>,
}

#[derive(Serialize, Deserialize)]
struct HandoffPackage {
    manifest: HandoffManifest,
}

pub fn export_handoff(storage: &ConversationStorage, source: &str) -> Result<String, String> {
    let package = HandoffPackage {
        manifest: HandoffManifest {
            schema_version: 1,
            exported_at: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as i64,
            source: source.to_string(),
            conversations: storage.export_all()?,
            grants: Vec::new(),
        },
    };
    serde_json::to_string_pretty(&package)
        .map_err(|error| format!("Couldn't encode the handoff file: {error}"))
}

pub fn import_handoff(storage: &mut ConversationStorage, json: &str) -> Result<usize, String> {
    let mut package: HandoffPackage = serde_json::from_str(json)
        .map_err(|error| format!("The handoff file is invalid: {error}"))?;
    if package.manifest.schema_version != 1 {
        return Err("The handoff file is invalid.".to_string());
    }
    for conversation in &package.manifest.conversations {
        if conversation.id.is_empty()
            || conversation.user_id.is_empty()
            || conversation.title.is_empty()
            || conversation.created_at < 0
            || conversation.updated_at < 0
        {
            return Err("The handoff file contains invalid conversations.".to_string());
        }
    }
    for conversation in &mut package.manifest.conversations {
        conversation.message_count = conversation.messages.len();
    }
    let count = package.manifest.conversations.len();
    let mut merged = storage.export_all()?;
    merged.retain(|existing| {
        !package
            .manifest
            .conversations
            .iter()
            .any(|incoming| incoming.user_id == existing.user_id && incoming.id == existing.id)
    });
    merged.extend(package.manifest.conversations.iter().cloned());
    storage.replace_all(&merged)?;
    Ok(count)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum State {
    Loading {
        conversations: Vec<ConversationSummary>,
    },
    Ready {
        conversations: Vec<ConversationSummary>,
        selected: Option<ConversationRecord>,
        error_message: Option<String>,
    },
    LoadingConversation {
        conversations: Vec<ConversationSummary>,
        conversation_id: String,
    },
    ConfirmingDelete {
        conversations: Vec<ConversationSummary>,
        conversation_id: String,
    },
    Deleting {
        conversations: Vec<ConversationSummary>,
        conversation_id: String,
    },
    Failed {
        conversations: Vec<ConversationSummary>,
        message: String,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    Started,
    ConversationsLoaded(Result<Vec<ConversationSummary>, String>),
    ConversationRequested(String),
    ConversationLoaded(Result<Option<ConversationRecord>, String>),
    BackRequested,
    DeleteRequested(String),
    DeleteConfirmed,
    DeleteCancelled,
    DeleteCompleted(Result<String, String>),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect {
    LoadConversations,
    LoadConversation(String),
    DeleteConversation(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Transition {
    pub state: State,
    pub effects: Vec<Effect>,
}

pub struct Actors {
    pub list: Arc<dyn Fn() -> Result<Vec<ConversationSummary>, String> + Send + Sync>,
    pub load: Arc<dyn Fn(String) -> Result<Option<ConversationRecord>, String> + Send + Sync>,
    pub delete: Arc<dyn Fn(String) -> Result<(), String> + Send + Sync>,
}

impl Actors {
    pub fn from_store(user_id: String, store: Arc<Mutex<ConversationStorage>>) -> Self {
        let list_store = Arc::clone(&store);
        let load_store = Arc::clone(&store);
        let delete_store = store;
        let list_user_id = user_id.clone();
        let load_user_id = user_id.clone();
        Self {
            list: Arc::new(move || {
                list_store
                    .lock()
                    .map_err(|_| "The local conversation store is unavailable.".to_string())?
                    .list(&list_user_id)
            }),
            load: Arc::new(move |conversation_id| {
                load_store
                    .lock()
                    .map_err(|_| "The local conversation store is unavailable.".to_string())?
                    .load(&load_user_id, &conversation_id)
            }),
            delete: Arc::new(move |conversation_id| {
                delete_store
                    .lock()
                    .map_err(|_| "The local conversation store is unavailable.".to_string())?
                    .delete(&user_id, &conversation_id)
            }),
        }
    }
}

pub struct ConversationHistoryMachine {
    pub state: State,
    actors: Actors,
    sender: Sender<Event>,
    receiver: Receiver<Event>,
}

impl ConversationHistoryMachine {
    pub fn new(actors: Actors) -> Self {
        let (sender, receiver) = std::sync::mpsc::channel();
        Self {
            state: State::Loading {
                conversations: Vec::new(),
            },
            actors,
            sender,
            receiver,
        }
    }

    pub fn transition(state: &State, event: &Event) -> Transition {
        match (state, event) {
            (
                State::Loading { .. } | State::Failed { .. } | State::Ready { .. },
                Event::Started,
            ) => Transition {
                state: State::Loading {
                    conversations: Vec::new(),
                },
                effects: vec![Effect::LoadConversations],
            },
            (State::Loading { .. }, Event::ConversationsLoaded(Ok(conversations))) => Transition {
                state: State::Ready {
                    conversations: conversations.clone(),
                    selected: None,
                    error_message: None,
                },
                effects: Vec::new(),
            },
            (State::Loading { conversations }, Event::ConversationsLoaded(Err(message))) => {
                Transition {
                    state: State::Failed {
                        conversations: conversations.clone(),
                        message: message.clone(),
                    },
                    effects: Vec::new(),
                }
            }
            (State::Ready { conversations, .. }, Event::ConversationRequested(conversation_id)) => {
                Transition {
                    state: State::LoadingConversation {
                        conversations: conversations.clone(),
                        conversation_id: conversation_id.clone(),
                    },
                    effects: vec![Effect::LoadConversation(conversation_id.clone())],
                }
            }
            (
                State::LoadingConversation { conversations, .. },
                Event::ConversationLoaded(Ok(Some(conversation))),
            ) => Transition {
                state: State::Ready {
                    conversations: conversations.clone(),
                    selected: Some(conversation.clone()),
                    error_message: None,
                },
                effects: Vec::new(),
            },
            (
                State::LoadingConversation { conversations, .. },
                Event::ConversationLoaded(Ok(None)),
            ) => Transition {
                state: State::Ready {
                    conversations: conversations.clone(),
                    selected: None,
                    error_message: Some("The conversation could not be found.".to_string()),
                },
                effects: Vec::new(),
            },
            (
                State::LoadingConversation { conversations, .. },
                Event::ConversationLoaded(Err(message)),
            ) => Transition {
                state: State::Ready {
                    conversations: conversations.clone(),
                    selected: None,
                    error_message: Some(message.clone()),
                },
                effects: Vec::new(),
            },
            (
                State::Ready {
                    conversations,
                    selected: Some(_),
                    ..
                },
                Event::BackRequested,
            ) => Transition {
                state: State::Ready {
                    conversations: conversations.clone(),
                    selected: None,
                    error_message: None,
                },
                effects: Vec::new(),
            },
            (State::Ready { conversations, .. }, Event::DeleteRequested(conversation_id)) => {
                Transition {
                    state: State::ConfirmingDelete {
                        conversations: conversations.clone(),
                        conversation_id: conversation_id.clone(),
                    },
                    effects: Vec::new(),
                }
            }
            (
                State::ConfirmingDelete {
                    conversations,
                    conversation_id,
                },
                Event::DeleteConfirmed,
            ) => Transition {
                state: State::Deleting {
                    conversations: conversations.clone(),
                    conversation_id: conversation_id.clone(),
                },
                effects: vec![Effect::DeleteConversation(conversation_id.clone())],
            },
            (State::ConfirmingDelete { conversations, .. }, Event::DeleteCancelled) => Transition {
                state: State::Ready {
                    conversations: conversations.clone(),
                    selected: None,
                    error_message: None,
                },
                effects: Vec::new(),
            },
            (State::Deleting { conversations, .. }, Event::DeleteCompleted(Ok(deleted_id))) => {
                Transition {
                    state: State::Ready {
                        conversations: conversations
                            .iter()
                            .filter(|conversation| conversation.id != *deleted_id)
                            .cloned()
                            .collect(),
                        selected: None,
                        error_message: None,
                    },
                    effects: Vec::new(),
                }
            }
            (State::Deleting { conversations, .. }, Event::DeleteCompleted(Err(message))) => {
                Transition {
                    state: State::Ready {
                        conversations: conversations.clone(),
                        selected: None,
                        error_message: Some(message.clone()),
                    },
                    effects: Vec::new(),
                }
            }
            _ => Transition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }

    pub fn apply(&mut self, event: Event) -> Vec<Effect> {
        let transition = Self::transition(&self.state, &event);
        self.state = transition.state;
        transition.effects
    }

    pub fn actors(&self) -> &Actors {
        &self.actors
    }

    pub fn send(&mut self, event: Event) {
        for effect in self.apply(event) {
            self.run_effect(effect);
        }
    }

    pub fn drain_events(&mut self) {
        while let Ok(event) = self.receiver.try_recv() {
            self.send(event);
        }
    }

    fn run_effect(&self, effect: Effect) {
        let sender = self.sender.clone();
        match effect {
            Effect::LoadConversations => {
                let list = Arc::clone(&self.actors.list);
                thread::spawn(move || {
                    let _ = sender.send(Event::ConversationsLoaded(list()));
                });
            }
            Effect::LoadConversation(conversation_id) => {
                let load = Arc::clone(&self.actors.load);
                thread::spawn(move || {
                    let _ = sender.send(Event::ConversationLoaded(load(conversation_id)));
                });
            }
            Effect::DeleteConversation(conversation_id) => {
                let delete = Arc::clone(&self.actors.delete);
                let deleted_id = conversation_id.clone();
                thread::spawn(move || {
                    let result = delete(conversation_id).map(|()| deleted_id);
                    let _ = sender.send(Event::DeleteCompleted(result));
                });
            }
        }
    }
}

#[cfg(test)]
#[path = "conversation_machine.test.rs"]
mod tests;
