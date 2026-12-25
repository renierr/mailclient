//! Outbound sending via SMTP.
//!
//! Safety rule: automated sends (harness, queue workers, tests) may ONLY go
//! to allowlisted recipients — see [`SendPolicy::from_env`] (unset/empty
//! allowlist denies everything). An interactive Send click in the composer is
//! explicit user consent and uses `SendPolicy::Unrestricted`.
//!
//! Passwords arrive as function args (from the OS keyring or test env),
//! never from SQLite.
//!
//! Layout: `policy` (send policy + format), `message` (request + MIME
//! assembly, pure), `addresses` (recipient parsing), `attachments`
//! (outgoing files), `client` ([`SmtpSender`] submission + queue), `dsn`
//! (delivery confirmations over lettre's low-level connection),
//! `scheduled` (a scheduled send's `Date:` refresh and self receipt).

mod addresses;
mod attachments;
mod client;
mod dsn;
mod inline;
mod message;
mod policy;
mod scheduled;

#[cfg(test)]
pub(crate) mod support;

pub use addresses::{
    parse_reply_to, sender_domain_is_aligned, strict_mailboxes, to_group_name, valid_mailboxes,
};
pub use attachments::{
    guess_mime, load_outgoing_attachments, load_outgoing_attachments_with_limit,
    MAX_SEND_ATTACHMENT_BYTES, MAX_SEND_ATTACHMENT_COUNT,
};
pub use client::{endpoint_for, SmtpEndpoint, SmtpSender, Submitted};
pub use inline::{
    extract_data_images, extract_data_images_with_limit, image_data_url, image_data_url_for_db,
    image_data_url_with_limit, is_inline_image_file, InlinePart,
};
pub(crate) use message::mime_body;
pub use message::{format_draft, format_draft_with_limit, resolve_bodies, SendRequest};
pub use policy::{effective_format, SendFormat, SendPolicy};
