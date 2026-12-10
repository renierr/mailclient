//! mailcore — pure-Rust backend of mailclient.
//!
//! No Qt dependency here (see AGENT.md). The Qt/QML bridge lives in `mailapp`
//! and talks to this crate.

pub mod attached;
pub mod badge;
pub mod bulk;
pub mod calendar;
pub mod combined_inbox;
pub mod compose;
mod content_line;
pub mod db;
pub mod eml;
pub mod error;
pub mod export;
pub mod feed;
pub mod html;
pub mod maintenance;
pub mod mime;
pub mod models;
pub mod outbox;
pub mod paths;
pub mod report;
pub mod search;
pub mod similar;
pub mod store;
pub mod sync;
pub mod undo;
pub mod vcard;

pub mod auth;

pub use db::{default_db_path, Db};
pub use error::{Result, StoreError};
