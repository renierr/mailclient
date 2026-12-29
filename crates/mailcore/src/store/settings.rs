//! App settings: typed key/value preferences in the `settings` table.
//!
//! Secrets never belong here (OS keyring only). Unknown keys return `None`;
//! known keys fall back to [`defaults`] when unset.

use rusqlite::{params, OptionalExtension};

use crate::db::Db;
use crate::error::Result;
use crate::store::account_settings::{format_time, parse_time};

mod choices;

pub use choices::{choices, choices_json, desktop_choices_json, Choice};

/// Save a sent-mail copy into the Sent folder (default: on).
pub const SENT_COPY_ENABLED: &str = "sent_copy_enabled";
/// Load remote images in HTML mail (default: off — privacy).
pub const LOAD_REMOTE_IMAGES: &str = "load_remote_images";
/// Outgoing format: `auto` (default, smart) | `plain` | `multipart` | `html`.
/// Unknown/empty values fall back to `auto`.
pub const COMPOSE_SEND_FORMAT: &str = "compose_send_format";
/// Always include a plain-text twin next to HTML (`1`/`0`, default: on).
/// Applies when the effective shape would be HTML-only (Auto with formatting,
/// or explicit HTML): on sends `multipart/alternative` instead.
pub const COMPOSE_INCLUDE_PLAIN: &str = "compose_include_plain";
/// Automatically mark a message read when viewed (default: on).
pub const AUTO_MARK_READ: &str = "auto_mark_read";
/// Delay in seconds before an opened message counts as read (default: `0` =
/// immediately, Thunderbird-style; capped at 300).
pub const MARK_READ_DELAY_SECS: &str = "mark_read_delay_secs";
/// Collect recipients of successfully sent mail for address suggestions
/// (default: on).
pub const COLLECT_SENT_CONTACTS: &str = "collect_sent_contacts";
/// Offer the phone's own contact list in the recipient field (Android:
/// ContactsContract behind `READ_CONTACTS`), merged with the collected ones
/// and ranked first (default: off — the permission comes first). Desktop
/// never reads it; the Qt bridge only touches the keys it displays.
pub const SUGGEST_PHONE_CONTACTS: &str = "suggest_phone_contacts";
/// Message list sort field: `date` (default) | `from` | `subject`.
/// Unknown/empty values fall back to `date`.
pub const MESSAGE_SORT_FIELD: &str = "message_sort_field";
/// Message list sort direction (`1` = descending/newest-first, default;
/// `0` = ascending).
pub const MESSAGE_SORT_DESC: &str = "message_sort_desc";
/// Ask before moving mail to Trash, single and bulk (default: on).
/// Purge (permanent delete) always asks, independently of this.
pub const CONFIRM_DELETE: &str = "confirm_delete";
/// Message list density: `comfortable` (default) | `compact`.
/// Unknown/empty values fall back to `comfortable`.
pub const LIST_DENSITY: &str = "list_density";
/// What swiping a list row to the left does: `none` (default) | `archive` |
/// `delete` | `mark_read` | `mark_unread` | `star` | `unstar`. Unknown
/// values fall back to `none`, so a hand-edited row never deletes mail.
pub const SWIPE_LEFT_ACTION: &str = "swipe_left_action";
/// What swiping a list row to the right does; same values as
/// [`SWIPE_LEFT_ACTION`] (default `none`).
pub const SWIPE_RIGHT_ACTION: &str = "swipe_right_action";
/// Plain-text reader size: `small` | `normal` (default) | `large`.
/// Unknown/empty values fall back to `normal`.
pub const READER_FONT_SIZE: &str = "reader_font_size";
/// Display-only percentages on top of the inherited mail text size.
pub const PLAIN_ZOOM: &str = "plain_zoom";
pub const HTML_ZOOM: &str = "html_zoom";
pub const COMPOSE_ZOOM: &str = "compose_zoom";
const MAIL_ZOOM_STEPS: &[&str] = &[
    "75", "85", "90", "100", "110", "115", "125", "135", "150", "175", "200",
];
/// Clicking a link in HTML mail: `examine` (default, safety dialog first)
/// | `browser` (open directly). Unknown/empty values fall back to `examine`.
pub const LINK_CLICK_ACTION: &str = "link_click_action";
/// Where a cold start opens on a one-pane (phone-sized) layout: `folders`
/// (default, the folder list) | `inbox` (the last used account's inbox).
/// Wider layouts show both anyway; returning from the background keeps
/// whatever was open. Unknown/empty values fall back to `folders`.
pub const START_VIEW: &str = "start_view";
/// Automatic mail check, in minutes (`0` = manually only, default).
/// Clamped to 0..1440; the UI offers fixed steps.
pub const SYNC_INTERVAL_MINUTES: &str = "sync_interval_minutes";
/// Append the signature to new mail, replies and forwards (default: off).
pub const SIGNATURE_ENABLED: &str = "signature_enabled";
/// Plain-text signature body (default: empty).
pub const SIGNATURE_TEXT: &str = "signature_text";
/// Place the reply below the quote instead of above it (default: off).
pub const REPLY_BELOW_QUOTE: &str = "reply_below_quote";
/// Offer a read receipt toggle (`Disposition-Notification-To`) in the
/// composer (default: off). It is off on every new mail; recipients may
/// ignore the request anyway.
pub const REQUEST_MDN: &str = "request_mdn";
/// Offer a delivery confirmation toggle (SMTP DSN) in the composer
/// (default: off), like [`REQUEST_MDN`]. Only servers that offer DSN pass
/// the request on.
pub const REQUEST_DSN: &str = "request_dsn";
/// Pre-check the "mail me a receipt" toggle of the Send-later dialog
/// (default: off). A scheduled send then mails a delivery note to the
/// account's own address once it goes out. The dialog's own checkbox
/// overrides this for that one send.
pub const SCHEDULED_RECEIPT: &str = "scheduled_receipt";
/// Maximum size of one inline image inserted in the composer, in MiB
/// (default: `5`; `0` = no limit).
pub const MAX_INLINE_IMAGE_MB: &str = "max_inline_image_mb";
/// Maximum size of one outgoing attachment, in MiB (default: `25`;
/// `0` = no limit).
pub const MAX_ATTACHMENT_MB: &str = "max_attachment_mb";
/// Interface scale factor (`1` = 100%, default). Qt offers extra steps above 150%.
pub const UI_SCALE: &str = "ui_scale";
const DESKTOP_EXTRA_PERCENT: &[u16] = &[160, 175, 190, 200, 225, 250];
/// Interface appearance mode: `system` (default, follow the desktop/OS
/// preference) | `light` | `dark`. Unknown/empty values fall back to `system`.
pub const THEME_MODE: &str = "theme_mode";
/// Post a notification when a background check finds new mail (default:
/// on). Off still syncs; only the alert is suppressed.
pub const NOTIFICATIONS_ENABLED: &str = "notifications_enabled";
/// The third button of a single mail's Android notification, beside Reply
/// and Mark read (Android shows three): `archive` (default) | `trash`.
/// Unknown values fall back to `archive`. Qt never reads it.
pub const NOTIFICATION_ACTION: &str = "notification_action";
/// Which Android scheduler runs the background check: `workmanager`
/// (default, battery-saving, deferrable in Doze) | `alarm` (exact alarm that
/// fires in Doze, more wakeups). Unknown/empty values fall back to
/// `workmanager`. Desktop and Qt never read this — the Qt bridge only touches
/// the keys it displays, so a Flutter-Android-only key is invisible to it.
pub const BACKGROUND_SCHEDULER: &str = "background_scheduler";
/// Leave accounts alone in the background between [`QUIET_HOURS_START`] and
/// [`QUIET_HOURS_END`] (`1`/`0`, default off): no push connection and no
/// scheduled check. Foreground use is unaffected. Accounts inherit all three
/// keys unless they override them (`account_settings::quiet_hours`).
pub const QUIET_HOURS_ENABLED: &str = "quiet_hours_enabled";
/// Local time the quiet hours start, `HH:MM` (default `00:00`).
pub const QUIET_HOURS_START: &str = "quiet_hours_start";
/// Local time the quiet hours end (exclusive), `HH:MM` (default `07:00`).
pub const QUIET_HOURS_END: &str = "quiet_hours_end";
/// Lock the Android app behind the fingerprint (or the phone's screen lock)
/// on a cold start and on return after [`APP_LOCK_AFTER_SECS`] away
/// (`1`/`0`, default off). Needs a secure lock screen. Qt never reads it.
pub const APP_LOCK_ENABLED: &str = "app_lock_enabled";
/// How long the app may be away before it locks again, in seconds: `0`
/// (immediately) | `30` | `60` (default) | `300` | `900`. Other values snap
/// down to the next offered step, so a hand-edited row never locks later
/// than asked.
pub const APP_LOCK_AFTER_SECS: &str = "app_lock_after_secs";
/// Last account selected in the UI. Absent/invalid values deliberately leave
/// startup selection to the normal first-account fallback.
pub const LAST_ACTIVE_ACCOUNT_ID: &str = "last_active_account_id";
/// Whether an account's inbox joins the combined inbox (per-account only).
pub const COMBINED_INBOX: &str = "combined_inbox";
/// Prefix for per-account full-discovery timestamps (unix seconds, internal
/// bookkeeping for the discovery throttle — not a user preference, no
/// default): `last_full_discovery_{account_id}`.
pub const LAST_FULL_DISCOVERY_PREFIX: &str = "last_full_discovery_";
/// Account a `mailapp --open` click wants the GUI to show (row id). Read
/// once and cleared by the consumer — cross-process jump request from the
/// bar widget or a notification into a (possibly already running) GUI.
pub const PENDING_OPEN_ACCOUNT_ID: &str = "pending_open_account_id";
/// Folder path the pending open should land on (empty = account's inbox).
pub const PENDING_OPEN_FOLDER: &str = "pending_open_folder";
/// Absolute path of a `.eml` file a second `mailapp file.eml` launch wants
/// the running window to show. Read once and cleared by the consumer.
pub const PENDING_OPEN_EML: &str = "pending_open_eml";

/// Built-in default for a known key, if any.
#[must_use]
pub fn defaults(key: &str) -> Option<&'static str> {
    match key {
        SENT_COPY_ENABLED => Some("1"),
        LOAD_REMOTE_IMAGES => Some("0"),
        COMPOSE_SEND_FORMAT => Some("auto"),
        COMPOSE_INCLUDE_PLAIN => Some("1"),
        AUTO_MARK_READ => Some("1"),
        MARK_READ_DELAY_SECS => Some("0"),
        COLLECT_SENT_CONTACTS => Some("1"),
        SUGGEST_PHONE_CONTACTS => Some("0"),
        MESSAGE_SORT_FIELD => Some("date"),
        MESSAGE_SORT_DESC => Some("1"),
        CONFIRM_DELETE => Some("1"),
        LIST_DENSITY => Some("comfortable"),
        SWIPE_LEFT_ACTION => Some("none"),
        SWIPE_RIGHT_ACTION => Some("none"),
        READER_FONT_SIZE => Some("normal"),
        PLAIN_ZOOM | HTML_ZOOM | COMPOSE_ZOOM => Some("100"),
        LINK_CLICK_ACTION => Some("examine"),
        START_VIEW => Some("folders"),
        SYNC_INTERVAL_MINUTES => Some("0"),
        SIGNATURE_ENABLED => Some("0"),
        SIGNATURE_TEXT => Some(""),
        REPLY_BELOW_QUOTE => Some("0"),
        REQUEST_MDN => Some("0"),
        REQUEST_DSN => Some("0"),
        SCHEDULED_RECEIPT => Some("0"),
        MAX_INLINE_IMAGE_MB => Some("5"),
        MAX_ATTACHMENT_MB => Some("25"),
        UI_SCALE => Some("1"),
        THEME_MODE => Some("system"),
        NOTIFICATIONS_ENABLED => Some("1"),
        NOTIFICATION_ACTION => Some("archive"),
        BACKGROUND_SCHEDULER => Some("workmanager"),
        QUIET_HOURS_ENABLED => Some("0"),
        QUIET_HOURS_START => Some("00:00"),
        QUIET_HOURS_END => Some("07:00"),
        APP_LOCK_ENABLED => Some("0"),
        APP_LOCK_AFTER_SECS => Some("60"),
        _ => None,
    }
}

/// Raw value, if set.
pub fn get(db: &Db, key: &str) -> Result<Option<String>> {
    Ok(db
        .conn()
        .query_row("select value from settings where key = ?1", [key], |r| {
            r.get(0)
        })
        .optional()?)
}

/// Boolean value: stored `1`/`true` (case-insensitive), else built-in default,
/// else `false` for unknown keys.
pub fn get_bool(db: &Db, key: &str) -> Result<bool> {
    match get(db, key)? {
        Some(v) => Ok(v == "1" || v.eq_ignore_ascii_case("true")),
        None => Ok(defaults(key).is_some_and(|d| d == "1")),
    }
}

/// Store a raw value (insert or overwrite).
pub fn set(db: &Db, key: &str, value: &str) -> Result<()> {
    db.conn().execute(
        "insert into settings (key, value) values (?1, ?2)
         on conflict (key) do update set value = excluded.value",
        params![key, value],
    )?;
    Ok(())
}

/// Write several preferences at once: all or none. Only known keys are
/// accepted, so a typo fails the whole batch instead of half-applying it.
pub fn set_many(db: &Db, pairs: &[(String, String)]) -> Result<()> {
    if let Some((k, _)) = pairs.iter().find(|(k, _)| defaults(k).is_none()) {
        return Err(crate::error::StoreError::InvalidInput(format!(
            "unknown setting: {k}"
        )));
    }
    let mut values = Vec::with_capacity(pairs.len());
    for (k, v) in pairs {
        let value = if is_quiet_time(k) {
            parse_time(v).map(format_time).ok_or_else(|| {
                crate::error::StoreError::InvalidInput(format!("{k}: not a time (HH:MM): {v}"))
            })?
        } else {
            v.clone()
        };
        values.push((k, value));
    }
    let tx = db.conn().unchecked_transaction()?;
    for (k, v) in values {
        tx.execute(
            "insert into settings (key, value) values (?1, ?2)
             on conflict (key) do update set value = excluded.value",
            params![k, v],
        )?;
    }
    tx.commit()?;
    Ok(())
}

fn is_quiet_time(key: &str) -> bool {
    key == QUIET_HOURS_START || key == QUIET_HOURS_END
}

/// App-wide quiet-hours start or end as stored (`HH:MM`); its default for a
/// missing or unreadable value.
pub fn get_quiet_time(db: &Db, key: &str) -> String {
    get(db, key)
        .ok()
        .flatten()
        .and_then(|v| parse_time(&v))
        .map_or_else(
            || defaults(key).unwrap_or_default().to_string(),
            format_time,
        )
}

/// Store an app-wide quiet-hours start or end; rejects anything but a time.
pub fn set_quiet_time(db: &Db, key: &str, value: &str) -> Result<()> {
    set_many(db, &[(key.to_string(), value.to_string())])
}

/// Store a boolean value (`1`/`0`).
pub fn set_bool(db: &Db, key: &str, value: bool) -> Result<()> {
    set(db, key, if value { "1" } else { "0" })
}

/// Last selected account ID, if it is a valid positive SQLite row ID.
pub fn get_last_active_account_id(db: &Db) -> Option<i64> {
    get(db, LAST_ACTIVE_ACCOUNT_ID)
        .ok()
        .flatten()
        .and_then(|value| value.trim().parse::<i64>().ok())
        .filter(|id| *id > 0)
}

/// Persist the account the user is actively viewing.
pub fn set_last_active_account_id(db: &Db, account_id: i64) -> Result<()> {
    set(db, LAST_ACTIVE_ACCOUNT_ID, &account_id.max(0).to_string())
}

/// Last full folder discovery (unix seconds) for one account, if any.
pub fn get_last_full_discovery(db: &Db, account_id: i64) -> Option<i64> {
    get(db, &format!("{LAST_FULL_DISCOVERY_PREFIX}{account_id}"))
        .ok()
        .flatten()
        .and_then(|value| value.trim().parse::<i64>().ok())
        .filter(|secs| *secs > 0)
}

/// Stamp a full folder discovery (unix seconds) for one account.
pub fn set_last_full_discovery(db: &Db, account_id: i64, unix_secs: i64) -> Result<()> {
    set(
        db,
        &format!("{LAST_FULL_DISCOVERY_PREFIX}{account_id}"),
        &unix_secs.max(0).to_string(),
    )
}

/// Queue a GUI jump request (`mailapp --open`): account id plus optional
/// folder path (empty = that account's inbox).
pub fn set_pending_open(db: &Db, account_id: i64, folder: &str) -> Result<()> {
    // Together or not at all: a half-written request would jump to the new
    // account's id with the previous request's folder.
    crate::store::atomic(db, || {
        set(db, PENDING_OPEN_ACCOUNT_ID, &account_id.max(0).to_string())?;
        set(db, PENDING_OPEN_FOLDER, folder.trim())
    })
}

/// Take a queued jump request, clearing it so each click jumps exactly
/// once. Returns `None` when nothing is queued or the id is invalid.
pub fn take_pending_open(db: &Db) -> Option<(i64, String)> {
    let id = get(db, PENDING_OPEN_ACCOUNT_ID)
        .ok()
        .flatten()
        .and_then(|value| value.trim().parse::<i64>().ok())
        .filter(|id| *id > 0)?;
    let folder = get(db, PENDING_OPEN_FOLDER)
        .ok()
        .flatten()
        .unwrap_or_default();
    let _ = set(db, PENDING_OPEN_ACCOUNT_ID, "0");
    let _ = set(db, PENDING_OPEN_FOLDER, "");
    Some((id, folder))
}

/// Queue a `.eml` file for the GUI's standalone viewer (`mailapp file.eml`).
pub fn set_pending_eml(db: &Db, path: &str) -> Result<()> {
    set(db, PENDING_OPEN_EML, path.trim())
}

/// Take a queued `.eml` path, clearing it so each launch opens it once.
pub fn take_pending_eml(db: &Db) -> Option<String> {
    let path = get(db, PENDING_OPEN_EML).ok().flatten()?;
    let _ = set(db, PENDING_OPEN_EML, "");
    Some(path).filter(|p| !p.trim().is_empty())
}

/// Outgoing send format, resilient: unknown values become `auto`.
#[must_use]
pub fn normalize_send_format(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "plain" => "plain",
        "multipart" => "multipart",
        "html" => "html",
        _ => "auto",
    }
}

/// Validated outgoing format for the settings store.
pub fn get_send_format(db: &Db) -> String {
    match get(db, COMPOSE_SEND_FORMAT) {
        Ok(Some(v)) => normalize_send_format(&v).to_string(),
        _ => defaults(COMPOSE_SEND_FORMAT).unwrap_or("auto").to_string(),
    }
}

/// Clamp a mark-as-read delay into the sane range (seconds).
#[must_use]
pub fn normalize_delay_secs(raw: i64) -> i64 {
    raw.clamp(0, 300)
}

/// Delay in seconds before an opened message counts as read.
/// Unset/unparseable values fall back to the built-in default.
pub fn get_delay_secs(db: &Db, key: &str) -> i64 {
    get_number(db, key, normalize_delay_secs)
}

/// A stored number passed through `normalize`; an unset or unparseable
/// value gives the key's built-in default (not normalized: the defaults
/// table is already in range).
fn get_number(db: &Db, key: &str, normalize: fn(i64) -> i64) -> i64 {
    let default = || {
        defaults(key)
            .and_then(|d| d.parse::<i64>().ok())
            .unwrap_or(0)
    };
    match get(db, key) {
        Ok(Some(v)) => v
            .trim()
            .parse::<i64>()
            .map_or_else(|_| default(), normalize),
        _ => default(),
    }
}

/// Store a mark-as-read delay (normalized first).
pub fn set_delay_secs(db: &Db, key: &str, value: i64) -> Result<()> {
    set(db, key, &normalize_delay_secs(value).to_string())
}

/// What opening a message does to its read flag: one decision both viewers
/// follow, so an already-read row never issues a no-op flag write on one
/// client while the other skips it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MarkReadPlan {
    /// Stay unread: auto-mark is off, or the row is already read.
    Off,
    /// Mark read now.
    Now,
    /// Mark read once the message is still open after `0` seconds
    /// (Thunderbird-style: moving on early keeps it unread).
    AfterDelay(u64),
}

/// Whether and when opening a message marks it read, from the two settings
/// (`auto_mark_read`, `mark_read_delay_secs`) and whether the opened row is
/// still unread.
#[must_use]
pub fn mark_read_plan(auto_mark_read: bool, delay_secs: i64, unread: bool) -> MarkReadPlan {
    if !auto_mark_read || !unread {
        MarkReadPlan::Off
    } else if delay_secs <= 0 {
        MarkReadPlan::Now
    } else {
        MarkReadPlan::AfterDelay(delay_secs as u64)
    }
}

/// Validated message-list sort field: `date` | `from` | `subject`.
/// Unknown/empty values fall back to `date` (Roundcube offers the same three
/// primary orderings).
#[must_use]
pub fn normalize_sort_field(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "from" | "from_addr" | "sender" => "from",
        "subject" => "subject",
        _ => "date",
    }
}

/// Current message-list sort field, resilient to unknown stored values.
pub fn get_sort_field(db: &Db) -> String {
    match get(db, MESSAGE_SORT_FIELD) {
        Ok(Some(v)) => normalize_sort_field(&v).to_string(),
        _ => defaults(MESSAGE_SORT_FIELD).unwrap_or("date").to_string(),
    }
}

/// Current message-list sort direction: `true` = descending (newest/Z-A first).
pub fn get_sort_descending(db: &Db) -> bool {
    match get(db, MESSAGE_SORT_DESC) {
        Ok(Some(v)) => !(v == "0" || v.eq_ignore_ascii_case("false")),
        _ => true,
    }
}

/// Persist the message-list sort (`field` is normalized first).
pub fn set_sort(db: &Db, field: &str, descending: bool) -> Result<()> {
    crate::store::atomic(db, || {
        set(db, MESSAGE_SORT_FIELD, normalize_sort_field(field))?;
        set_bool(db, MESSAGE_SORT_DESC, descending)
    })
}

/// Validated list density: `comfortable` | `compact`.
#[must_use]
pub fn normalize_density(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "compact" => "compact",
        _ => "comfortable",
    }
}

/// Current list density, resilient to unknown stored values.
pub fn get_density(db: &Db) -> String {
    match get(db, LIST_DENSITY) {
        Ok(Some(v)) => normalize_density(&v).to_string(),
        _ => defaults(LIST_DENSITY).unwrap_or("comfortable").to_string(),
    }
}

/// Validated swipe action: `none` | `archive` | `delete` | `mark_read` |
/// `mark_unread` | `star` | `unstar`. Unknown/empty values fall back to
/// `none`; aliases are accepted so a hand-edited row still reads.
#[must_use]
pub fn normalize_swipe_action(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "archive" => "archive",
        "delete" | "trash" => "delete",
        "mark_read" | "read" => "mark_read",
        "mark_unread" | "unread" => "mark_unread",
        "star" => "star",
        "unstar" | "remove_star" => "unstar",
        _ => "none",
    }
}

/// Current action for one swipe direction (see [`SWIPE_LEFT_ACTION`] and
/// [`SWIPE_RIGHT_ACTION`]), resilient to unknown stored values.
pub fn get_swipe_action(db: &Db, key: &str) -> String {
    match get(db, key) {
        Ok(Some(v)) => normalize_swipe_action(&v).to_string(),
        _ => defaults(key).unwrap_or("none").to_string(),
    }
}

/// Validated reader size: `small` | `normal` | `large`.
#[must_use]
pub fn normalize_reader_font(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "small" => "small",
        "large" => "large",
        _ => "normal",
    }
}

/// How much the reader's `reader_font_size` enlarges mail text over the
/// interface scale: the factor on the HTML document's base size (Qt) and
/// the WebView text zoom (native). 14px is the normal size.
#[must_use]
pub fn reader_text_scale(size: &str) -> f32 {
    match normalize_reader_font(size) {
        "small" => 12.0 / 14.0,
        "large" => 18.0 / 14.0,
        _ => 1.0,
    }
}

/// Current reader size, resilient to unknown stored values.
pub fn get_reader_font(db: &Db) -> String {
    match get(db, READER_FONT_SIZE) {
        Ok(Some(v)) => normalize_reader_font(&v).to_string(),
        _ => defaults(READER_FONT_SIZE).unwrap_or("normal").to_string(),
    }
}

fn normalize_mail_zoom(raw: i64) -> i64 {
    if MAIL_ZOOM_STEPS.contains(&raw.to_string().as_str()) {
        raw
    } else {
        100
    }
}

pub fn get_mail_zoom(db: &Db, key: &str) -> i32 {
    get_number(db, key, normalize_mail_zoom) as i32
}

pub fn set_mail_zooms(db: &Db, plain: i32, html: i32, compose: i32) -> Result<()> {
    let values = [
        (PLAIN_ZOOM, plain),
        (HTML_ZOOM, html),
        (COMPOSE_ZOOM, compose),
    ]
    .map(|(key, value)| {
        (
            key.to_string(),
            normalize_mail_zoom(value.into()).to_string(),
        )
    });
    set_many(db, &values)
}

/// Validated link-click action: `examine` | `browser`.
#[must_use]
pub fn normalize_link_click(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "browser" | "direct" | "open" => "browser",
        _ => "examine",
    }
}

/// Current link-click action, resilient to unknown stored values.
pub fn get_link_click(db: &Db) -> String {
    match get(db, LINK_CLICK_ACTION) {
        Ok(Some(v)) => normalize_link_click(&v).to_string(),
        _ => defaults(LINK_CLICK_ACTION).unwrap_or("examine").to_string(),
    }
}

/// Validated start view: `folders` | `inbox`.
#[must_use]
pub fn normalize_start_view(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "inbox" | "list" => "inbox",
        _ => "folders",
    }
}

/// Current start view, resilient to unknown stored values.
pub fn get_start_view(db: &Db) -> String {
    match get(db, START_VIEW) {
        Ok(Some(v)) => normalize_start_view(&v).to_string(),
        _ => defaults(START_VIEW).unwrap_or("folders").to_string(),
    }
}

/// Clamp an auto-check interval into the sane range (minutes, 0 = manual).
#[must_use]
pub fn normalize_sync_interval(raw: i64) -> i64 {
    raw.clamp(0, 1440)
}

/// Automatic mail-check interval in minutes (`0` = manually only).
/// Unset/unparseable values fall back to the built-in default.
pub fn get_sync_interval(db: &Db) -> i64 {
    get_number(db, SYNC_INTERVAL_MINUTES, normalize_sync_interval)
}

/// Store an auto-check interval (normalized first).
pub fn set_sync_interval(db: &Db, value: i64) -> Result<()> {
    set(
        db,
        SYNC_INTERVAL_MINUTES,
        &normalize_sync_interval(value).to_string(),
    )
}

/// Validated background scheduler: `push` (IMAP IDLE) | `alarm` |
/// `workmanager` (default). Unknown/empty values fall back to
/// `workmanager`, so a hand-edited row or a frontend that never heard of a
/// newer mode keeps the safe default.
#[must_use]
pub fn normalize_background_scheduler(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "push" | "idle" => "push",
        "alarm" | "exact" | "alarmmanager" => "alarm",
        _ => "workmanager",
    }
}

/// Current background scheduler, resilient to unknown stored values.
pub fn get_background_scheduler(db: &Db) -> String {
    match get(db, BACKGROUND_SCHEDULER) {
        Ok(Some(v)) => normalize_background_scheduler(&v).to_string(),
        _ => defaults(BACKGROUND_SCHEDULER)
            .unwrap_or("workmanager")
            .to_string(),
    }
}

#[must_use]
pub fn normalize_notification_action(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "trash" | "delete" => "trash",
        _ => "archive",
    }
}

/// The notification's Archive-or-Delete button, resilient to unknown values.
pub fn get_notification_action(db: &Db) -> String {
    match get(db, NOTIFICATION_ACTION) {
        Ok(Some(v)) => normalize_notification_action(&v).to_string(),
        _ => defaults(NOTIFICATION_ACTION)
            .unwrap_or("archive")
            .to_string(),
    }
}

/// The app-lock delays offered, in seconds, shortest first.
pub const APP_LOCK_AFTER_STEPS: [i64; 5] = [0, 30, 60, 300, 900];

/// Snap an app-lock delay down to an offered step: never later than asked.
#[must_use]
pub fn normalize_app_lock_after(raw: i64) -> i64 {
    APP_LOCK_AFTER_STEPS
        .iter()
        .copied()
        .rev()
        .find(|&step| step <= raw)
        .unwrap_or(0)
}

/// Seconds away before the app locks again (see [`APP_LOCK_AFTER_SECS`]).
pub fn get_app_lock_after(db: &Db) -> i64 {
    get_number(db, APP_LOCK_AFTER_SECS, normalize_app_lock_after)
}

/// Non-negative MiB limit (`0` = no limit, no upper cap).
#[must_use]
pub fn normalize_size_limit_mb(raw: i64) -> i64 {
    raw.max(0)
}

/// Configured maximum size for one inline image in MiB (`0` = no limit).
pub fn get_max_inline_image_mb(db: &Db) -> i64 {
    get_number(db, MAX_INLINE_IMAGE_MB, normalize_size_limit_mb)
}

/// Store the maximum inline image size in MiB (`0` = no limit).
pub fn set_max_inline_image_mb(db: &Db, value: i64) -> Result<()> {
    set(
        db,
        MAX_INLINE_IMAGE_MB,
        &normalize_size_limit_mb(value).to_string(),
    )
}

/// Configured maximum size for one outgoing attachment in MiB (`0` = no limit).
pub fn get_max_attachment_mb(db: &Db) -> i64 {
    get_number(db, MAX_ATTACHMENT_MB, normalize_size_limit_mb)
}

/// Store the maximum outgoing attachment size in MiB (`0` = no limit).
pub fn set_max_attachment_mb(db: &Db, value: i64) -> Result<()> {
    set(
        db,
        MAX_ATTACHMENT_MB,
        &normalize_size_limit_mb(value).to_string(),
    )
}

/// Maximum bytes for one outgoing inline image (`None` when unlimited).
pub fn max_inline_image_bytes(db: &Db) -> Option<usize> {
    let mb = get_max_inline_image_mb(db);
    if mb == 0 {
        None
    } else {
        Some(usize::try_from(mb).map_or(usize::MAX, |m| m.saturating_mul(1024 * 1024)))
    }
}

/// Maximum bytes for one outgoing attachment (`None` when unlimited).
pub fn max_attachment_bytes(db: &Db) -> Option<u64> {
    let mb = get_max_attachment_mb(db);
    if mb == 0 {
        None
    } else {
        Some((mb as u64).saturating_mul(1024 * 1024))
    }
}

/// Attachment byte cap used when parsing received mail or downloading
/// attachments. Never shrinks below the built-in default (lowering the
/// outgoing limit must not drop attachments in mail that already arrived),
/// while raising or disabling it (`0`) lets larger attachments through.
pub fn reader_attachment_limit(db: &Db) -> usize {
    match max_attachment_bytes(db) {
        None => usize::MAX,
        Some(limit) => {
            let configured = usize::try_from(limit).unwrap_or(usize::MAX);
            crate::sync::imap::MAX_ATTACHMENT_BYTES.max(configured)
        }
    }
}

/// Inline image limits `(single_image_bytes, per_message_total_bytes)` used
/// when reading received mail or reopening drafts. Never shrinks below the
/// built-in defaults (lowering outgoing limits must not hide images in mail
/// that already arrived), while raising or disabling the limit lets large
/// drafts round-trip cleanly.
pub fn reader_inline_limits(db: &Db) -> (usize, usize) {
    match max_inline_image_bytes(db) {
        None => (usize::MAX, usize::MAX),
        Some(limit) if limit <= crate::html::MAX_INLINE_IMAGE_BYTES => (
            crate::html::MAX_INLINE_IMAGE_BYTES,
            crate::html::MAX_INLINE_BYTES_PER_MESSAGE,
        ),
        Some(limit) => (
            limit,
            crate::html::MAX_INLINE_BYTES_PER_MESSAGE.max(limit.saturating_mul(3)),
        ),
    }
}

/// Plain-text signature body (`""` when unset).
pub fn get_signature_text(db: &Db) -> String {
    match get(db, SIGNATURE_TEXT) {
        Ok(Some(v)) => v,
        _ => String::new(),
    }
}

/// Shared steps for the mobile clients, capped at 150%.
#[must_use]
pub fn normalize_ui_scale(raw: f32) -> f32 {
    if !raw.is_finite() {
        return 1.0;
    }
    if raw < 1.05 {
        1.0
    } else if raw < 1.175 {
        1.1
    } else if raw < 1.375 {
        1.25
    } else {
        1.5
    }
}

fn stored_ui_scale(db: &Db) -> f32 {
    match get(db, UI_SCALE) {
        Ok(Some(v)) => v.trim().parse::<f32>().unwrap_or(1.0),
        _ => 1.0,
    }
}

/// Current interface scale, resilient to unknown stored values.
pub fn get_ui_scale(db: &Db) -> f32 {
    normalize_ui_scale(stored_ui_scale(db))
}

/// Store an interface scale (snapped first).
pub fn set_ui_scale(db: &Db, value: f32) -> Result<()> {
    set(db, UI_SCALE, &normalize_ui_scale(value).to_string())
}

fn desktop_ui_scale(raw: f32) -> f32 {
    if !raw.is_finite() || raw <= 1.5 {
        return normalize_ui_scale(raw);
    }
    let mut lower = 150;
    for &upper in DESKTOP_EXTRA_PERCENT {
        if raw < f32::from(lower + upper) / 200.0 {
            break;
        }
        lower = upper;
    }
    f32::from(lower) / 100.0
}

/// Qt scales its own controls rather than the entire mobile density.
pub fn get_desktop_ui_scale(db: &Db) -> f32 {
    desktop_ui_scale(stored_ui_scale(db))
}

pub fn set_desktop_ui_scale(db: &Db, value: f32) -> Result<()> {
    set(db, UI_SCALE, &desktop_ui_scale(value).to_string())
}

/// Validated appearance mode: `system` | `light` | `dark`.
#[must_use]
pub fn normalize_theme_mode(raw: &str) -> &'static str {
    match raw.trim().to_ascii_lowercase().as_str() {
        "light" => "light",
        "dark" => "dark",
        _ => "system",
    }
}

/// Current appearance mode, resilient to unknown stored values.
pub fn get_theme_mode(db: &Db) -> String {
    match get(db, THEME_MODE) {
        Ok(Some(v)) => normalize_theme_mode(&v).to_string(),
        _ => defaults(THEME_MODE).unwrap_or("system").to_string(),
    }
}

/// Whether the UI renders dark, given the preference (`system` | `light` |
/// `dark`) and the platform's own dark preference.
#[must_use]
pub fn is_dark_theme(mode: &str, system_dark: bool) -> bool {
    match normalize_theme_mode(mode) {
        "dark" => true,
        "light" => false,
        _ => system_dark,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn size_limits_default_allow_unlimited_and_never_shrink_reader_limits() {
        let db = Db::open_in_memory().unwrap();
        assert_eq!(get_max_inline_image_mb(&db), 5);
        assert_eq!(get_max_attachment_mb(&db), 25);
        assert_eq!(max_inline_image_bytes(&db), Some(5 * 1024 * 1024));
        assert_eq!(max_attachment_bytes(&db), Some(25 * 1024 * 1024));

        // Lowering outgoing limits does not shrink reader inline limits below defaults.
        set_max_inline_image_mb(&db, 1).unwrap();
        assert_eq!(max_inline_image_bytes(&db), Some(1024 * 1024));
        assert_eq!(
            reader_inline_limits(&db),
            (
                crate::html::MAX_INLINE_IMAGE_BYTES,
                crate::html::MAX_INLINE_BYTES_PER_MESSAGE
            )
        );

        // Raising past default scales both single and total reader limits.
        set_max_inline_image_mb(&db, 20).unwrap();
        assert_eq!(
            reader_inline_limits(&db),
            (20 * 1024 * 1024, 60 * 1024 * 1024)
        );

        // 0 means unlimited; negative values clamp to 0; large values have no cap.
        set_max_inline_image_mb(&db, 0).unwrap();
        set_max_attachment_mb(&db, -5).unwrap();
        assert_eq!(max_inline_image_bytes(&db), None);
        assert_eq!(max_attachment_bytes(&db), None);
        assert_eq!(reader_inline_limits(&db), (usize::MAX, usize::MAX));

        set_max_attachment_mb(&db, 500).unwrap();
        assert_eq!(get_max_attachment_mb(&db), 500);
        assert_eq!(max_attachment_bytes(&db), Some(500 * 1024 * 1024));
    }

    #[test]
    fn theme_mode_defaults_to_system_and_resolves_dark_flag() {
        assert_eq!(normalize_theme_mode(" DARK "), "dark");
        assert_eq!(normalize_theme_mode("Light"), "light");
        assert_eq!(normalize_theme_mode("system"), "system");
        assert_eq!(normalize_theme_mode("bogus"), "system");
        assert_eq!(normalize_theme_mode(""), "system");

        assert!(is_dark_theme("system", true));
        assert!(!is_dark_theme("system", false));
        assert!(is_dark_theme("dark", false));
        assert!(is_dark_theme("dark", true));
        assert!(!is_dark_theme("light", true));
        assert!(!is_dark_theme("light", false));
        assert!(is_dark_theme("unknown", true));

        let db = Db::open_in_memory().unwrap();
        assert_eq!(get_theme_mode(&db), "system");
        set(&db, THEME_MODE, "dark").unwrap();
        assert_eq!(get_theme_mode(&db), "dark");
        set(&db, THEME_MODE, "weird").unwrap();
        assert_eq!(get_theme_mode(&db), "system");
    }

    #[test]
    fn body_zooms_are_independent_of_each_other_and_interface_size() {
        let db = Db::open_in_memory().unwrap();
        set_desktop_ui_scale(&db, 1.9).unwrap();
        let read = || [PLAIN_ZOOM, HTML_ZOOM, COMPOSE_ZOOM].map(|key| get_mail_zoom(&db, key));
        assert_eq!(read(), [100; 3]);
        set_mail_zooms(&db, 110, 135, 90).unwrap();
        assert_eq!(read(), [110, 135, 90]);
        set(&db, HTML_ZOOM, "999").unwrap();
        assert_eq!(read(), [110, 100, 90]);
        assert_eq!(get_desktop_ui_scale(&db), 1.9);
    }

    #[test]
    fn reader_text_scale_follows_the_size() {
        assert!((reader_text_scale("normal") - 1.0).abs() < f32::EPSILON);
        assert!(reader_text_scale("small") < 1.0);
        assert!(reader_text_scale(" LARGE ") > 1.0);
        assert!((reader_text_scale("bogus") - 1.0).abs() < f32::EPSILON);
    }

    #[test]
    fn swipe_actions_default_off_and_reject_unknown_values() {
        assert_eq!(normalize_swipe_action(" archive "), "archive");
        assert_eq!(normalize_swipe_action("trash"), "delete");
        assert_eq!(normalize_swipe_action("READ"), "mark_read");
        assert_eq!(normalize_swipe_action("mark_unread"), "mark_unread");
        assert_eq!(normalize_swipe_action("remove_star"), "unstar");
        assert_eq!(normalize_swipe_action("nonsense"), "none");
        assert_eq!(normalize_swipe_action(""), "none");
        let db = Db::open_in_memory().unwrap();
        assert_eq!(get_swipe_action(&db, SWIPE_LEFT_ACTION), "none");
        assert_eq!(get_swipe_action(&db, SWIPE_RIGHT_ACTION), "none");
        set(&db, SWIPE_LEFT_ACTION, "archive").unwrap();
        assert_eq!(get_swipe_action(&db, SWIPE_LEFT_ACTION), "archive");
        set(&db, SWIPE_RIGHT_ACTION, "weird").unwrap();
        assert_eq!(get_swipe_action(&db, SWIPE_RIGHT_ACTION), "none");
    }

    #[test]
    fn send_format_resilient() {
        assert_eq!(normalize_send_format("plain"), "plain");
        assert_eq!(normalize_send_format("multipart"), "multipart");
        assert_eq!(normalize_send_format(" HTML "), "html");
        assert_eq!(normalize_send_format("auto"), "auto");
        assert_eq!(normalize_send_format("weird"), "auto");
        assert_eq!(normalize_send_format(""), "auto");
        let db = Db::open_in_memory().unwrap();
        assert_eq!(get_send_format(&db), "auto");
        assert!(get_bool(&db, COMPOSE_INCLUDE_PLAIN).unwrap());
        set(&db, COMPOSE_SEND_FORMAT, "plain").unwrap();
        assert_eq!(get_send_format(&db), "plain");
        set(&db, COMPOSE_SEND_FORMAT, "nonsense").unwrap();
        assert_eq!(get_send_format(&db), "auto");
    }

    #[test]
    fn mark_read_defaults_and_delay_bounds() {
        assert_eq!(normalize_delay_secs(-5), 0);
        assert_eq!(normalize_delay_secs(5), 5);
        assert_eq!(normalize_delay_secs(9999), 300);
        let db = Db::open_in_memory().unwrap();
        assert!(get_bool(&db, AUTO_MARK_READ).unwrap());
        assert!(get_bool(&db, COLLECT_SENT_CONTACTS).unwrap());
        assert_eq!(get_delay_secs(&db, MARK_READ_DELAY_SECS), 0);
        set_delay_secs(&db, MARK_READ_DELAY_SECS, 10).unwrap();
        assert_eq!(get_delay_secs(&db, MARK_READ_DELAY_SECS), 10);
        set(&db, MARK_READ_DELAY_SECS, "nonsense").unwrap();
        assert_eq!(get_delay_secs(&db, MARK_READ_DELAY_SECS), 0);
        set_bool(&db, AUTO_MARK_READ, false).unwrap();
        assert!(!get_bool(&db, AUTO_MARK_READ).unwrap());
    }

    #[test]
    fn set_many_is_all_or_nothing() {
        let db = Db::open_in_memory().unwrap();
        let pair = |k: &str, v: &str| (k.to_string(), v.to_string());
        let bad = [pair(SIGNATURE_TEXT, "x"), pair("nope", "1")];
        assert!(set_many(&db, &bad).is_err());
        assert_eq!(get(&db, SIGNATURE_TEXT).unwrap(), None);
        set_many(&db, &[pair(SIGNATURE_TEXT, "x"), pair(UI_SCALE, "1.25")]).unwrap();
        assert_eq!(get(&db, SIGNATURE_TEXT).unwrap().as_deref(), Some("x"));
    }

    #[test]
    fn defaults_apply_and_overrides_win() {
        let db = Db::open_in_memory().unwrap();
        // Built-in defaults, nothing stored yet.
        assert!(get_bool(&db, SENT_COPY_ENABLED).unwrap());
        assert!(!get_bool(&db, LOAD_REMOTE_IMAGES).unwrap());
        assert!(!get_bool(&db, "nope.unknown").unwrap());
        // Known key, so the Flutter settings dialog can write it at all.
        assert!(get_bool(&db, NOTIFICATIONS_ENABLED).unwrap());

        set_bool(&db, SENT_COPY_ENABLED, false).unwrap();
        assert!(!get_bool(&db, SENT_COPY_ENABLED).unwrap());
        set(&db, SENT_COPY_ENABLED, "true").unwrap();
        assert!(get_bool(&db, SENT_COPY_ENABLED).unwrap());
        assert_eq!(
            get(&db, SENT_COPY_ENABLED).unwrap().as_deref(),
            Some("true")
        );
        assert_eq!(get(&db, "missing").unwrap(), None);
    }

    #[test]
    fn last_active_account_id_is_resilient_and_persisted() {
        let db = Db::open_in_memory().unwrap();
        assert_eq!(get_last_active_account_id(&db), None);
        set_last_active_account_id(&db, 42).unwrap();
        assert_eq!(get_last_active_account_id(&db), Some(42));
        set(&db, LAST_ACTIVE_ACCOUNT_ID, "nonsense").unwrap();
        assert_eq!(get_last_active_account_id(&db), None);
        set(&db, LAST_ACTIVE_ACCOUNT_ID, "-1").unwrap();
        assert_eq!(get_last_active_account_id(&db), None);
    }

    #[test]
    fn mark_read_plan_needs_auto_unread_and_delay() {
        use MarkReadPlan::{AfterDelay, Now, Off};
        assert_eq!(mark_read_plan(false, 0, true), Off);
        assert_eq!(mark_read_plan(true, 0, false), Off);
        assert_eq!(mark_read_plan(true, 0, true), Now);
        assert_eq!(mark_read_plan(true, -3, true), Now);
        assert_eq!(mark_read_plan(true, 5, true), AfterDelay(5));
    }

    #[test]
    fn full_discovery_stamp_round_trips_per_account() {
        let db = Db::open_in_memory().unwrap();
        assert_eq!(get_last_full_discovery(&db, 1), None);
        set_last_full_discovery(&db, 1, 1700000000).unwrap();
        assert_eq!(get_last_full_discovery(&db, 1), Some(1700000000));
        assert_eq!(get_last_full_discovery(&db, 2), None);
        set(&db, "last_full_discovery_1", "nonsense").unwrap();
        assert_eq!(get_last_full_discovery(&db, 1), None);
    }

    #[test]
    fn pending_open_is_take_once() {
        let db = Db::open_in_memory().unwrap();
        assert_eq!(take_pending_open(&db), None);
        set_pending_open(&db, 7, "INBOX").unwrap();
        assert_eq!(take_pending_open(&db), Some((7, "INBOX".to_string())));
        // Consumed: second take finds nothing.
        assert_eq!(take_pending_open(&db), None);
        // Invalid ids never surface.
        set_pending_open(&db, -3, "").unwrap();
        assert_eq!(take_pending_open(&db), None);
    }

    #[test]
    fn pending_eml_is_take_once() {
        let db = Db::open_in_memory().unwrap();
        assert_eq!(take_pending_eml(&db), None);
        set_pending_eml(&db, "/tmp/m.eml").unwrap();
        assert_eq!(take_pending_eml(&db), Some("/tmp/m.eml".to_string()));
        assert_eq!(take_pending_eml(&db), None);
    }

    #[test]
    fn message_sort_resilient_and_persisted() {
        assert_eq!(normalize_sort_field("date"), "date");
        assert_eq!(normalize_sort_field(" From "), "from");
        assert_eq!(normalize_sort_field("sender"), "from");
        assert_eq!(normalize_sort_field("SUBJECT"), "subject");
        assert_eq!(normalize_sort_field("size"), "date");
        assert_eq!(normalize_sort_field(""), "date");
        let db = Db::open_in_memory().unwrap();
        assert_eq!(get_sort_field(&db), "date");
        assert!(get_sort_descending(&db));
        set_sort(&db, "subject", false).unwrap();
        assert_eq!(get_sort_field(&db), "subject");
        assert!(!get_sort_descending(&db));
        set(&db, MESSAGE_SORT_FIELD, "nonsense").unwrap();
        assert_eq!(get_sort_field(&db), "date");
    }

    #[test]
    fn mailbox_and_compose_prefs_resilient() {
        assert_eq!(normalize_density("compact"), "compact");
        assert_eq!(normalize_density(" COMFORTABLE "), "comfortable");
        assert_eq!(normalize_density("cozy"), "comfortable");
        assert_eq!(normalize_reader_font("small"), "small");
        assert_eq!(normalize_reader_font("LARGE"), "large");
        assert_eq!(normalize_reader_font("huge"), "normal");
        assert_eq!(normalize_link_click("browser"), "browser");
        assert_eq!(normalize_link_click(" BROWSER "), "browser");
        assert_eq!(normalize_link_click("examine"), "examine");
        assert_eq!(normalize_link_click(""), "examine");
        assert_eq!(normalize_link_click("weird"), "examine");
        assert_eq!(normalize_sync_interval(-5), 0);
        assert_eq!(normalize_sync_interval(15), 15);
        assert_eq!(normalize_sync_interval(99999), 1440);
        let db = Db::open_in_memory().unwrap();
        assert!(get_bool(&db, CONFIRM_DELETE).unwrap());
        assert_eq!(get_density(&db), "comfortable");
        assert_eq!(get_reader_font(&db), "normal");
        assert_eq!(get_link_click(&db), "examine");
        set(&db, LINK_CLICK_ACTION, "browser").unwrap();
        assert_eq!(get_link_click(&db), "browser");
        set(&db, LINK_CLICK_ACTION, "nonsense").unwrap();
        assert_eq!(get_link_click(&db), "examine");
        assert_eq!(normalize_start_view(" INBOX "), "inbox");
        assert_eq!(normalize_start_view("sidebar"), "folders");
        assert_eq!(get_start_view(&db), "folders");
        set(&db, START_VIEW, "inbox").unwrap();
        assert_eq!(get_start_view(&db), "inbox");
        set(&db, START_VIEW, "nonsense").unwrap();
        assert_eq!(get_start_view(&db), "folders");
        assert_eq!(get_sync_interval(&db), 0);
        assert_eq!(get_signature_text(&db), "");
        assert_eq!(get_background_scheduler(&db), "workmanager");
        assert_eq!(normalize_background_scheduler("alarm"), "alarm");
        assert_eq!(normalize_background_scheduler(" ALARM "), "alarm");
        assert_eq!(normalize_background_scheduler("Push"), "push");
        assert_eq!(normalize_background_scheduler("workmanager"), "workmanager");
        assert_eq!(normalize_background_scheduler(""), "workmanager");
        assert_eq!(normalize_background_scheduler("nonsense"), "workmanager");
        set(&db, BACKGROUND_SCHEDULER, "alarm").unwrap();
        assert_eq!(get_background_scheduler(&db), "alarm");
        set(&db, BACKGROUND_SCHEDULER, "nonsense").unwrap();
        assert_eq!(get_background_scheduler(&db), "workmanager");
        assert_eq!(get_notification_action(&db), "archive");
        assert_eq!(normalize_notification_action(" Delete "), "trash");
        set(&db, NOTIFICATION_ACTION, "trash").unwrap();
        assert_eq!(get_notification_action(&db), "trash");
        set(&db, NOTIFICATION_ACTION, "nonsense").unwrap();
        assert_eq!(get_notification_action(&db), "archive");
        assert!(!get_bool(&db, SIGNATURE_ENABLED).unwrap());
        assert!(!get_bool(&db, REPLY_BELOW_QUOTE).unwrap());
        assert!(!get_bool(&db, REQUEST_MDN).unwrap());
        assert!(!get_bool(&db, REQUEST_DSN).unwrap());
        set(&db, LIST_DENSITY, "weird").unwrap();
        assert_eq!(get_density(&db), "comfortable");
        set_sync_interval(&db, 15).unwrap();
        assert_eq!(get_sync_interval(&db), 15);
        set(&db, SYNC_INTERVAL_MINUTES, "nonsense").unwrap();
        assert_eq!(get_sync_interval(&db), 0);
        set(&db, SIGNATURE_TEXT, "Kind regards").unwrap();
        assert_eq!(get_signature_text(&db), "Kind regards");
    }

    #[test]
    fn app_lock_is_off_and_delays_snap_down_to_a_step() {
        let db = Db::open_in_memory().unwrap();
        assert!(!get_bool(&db, APP_LOCK_ENABLED).unwrap());
        assert_eq!(get_app_lock_after(&db), 60);
        for (raw, kept) in [
            (-5, 0),
            (0, 0),
            (29, 0),
            (30, 30),
            (299, 60),
            (300, 300),
            (99999, 900),
        ] {
            assert_eq!(normalize_app_lock_after(raw), kept, "{raw}");
        }
        set(&db, APP_LOCK_AFTER_SECS, "120").unwrap();
        assert_eq!(get_app_lock_after(&db), 60);
        set(&db, APP_LOCK_AFTER_SECS, "nonsense").unwrap();
        assert_eq!(get_app_lock_after(&db), 60);
        set_many(&db, &[(APP_LOCK_ENABLED.into(), "1".into())]).unwrap();
        assert!(get_bool(&db, APP_LOCK_ENABLED).unwrap());
    }

    #[test]
    fn qt_scales_round_trip_without_enlarging_mobile_choices() {
        let db = Db::open_in_memory().unwrap();
        let desktop: serde_json::Value = serde_json::from_str(&desktop_choices_json()).unwrap();
        assert_eq!(choices()[UI_SCALE].values.len(), 4);
        let scales = desktop[UI_SCALE]["values"].as_array().unwrap();
        assert_eq!(scales.len(), 4 + DESKTOP_EXTRA_PERCENT.len());
        for scale in scales {
            let value = scale.as_f64().unwrap() as f32;
            set_desktop_ui_scale(&db, value).unwrap();
            assert_eq!(get_desktop_ui_scale(&db), value);
            assert_eq!(get_ui_scale(&db), value.min(1.5));
        }
        assert_eq!(desktop_ui_scale(1.875), 1.9);
        assert_eq!(desktop_ui_scale(3.0), 2.5);
        assert_eq!(desktop_ui_scale(f32::NAN), 1.0);
    }

    #[test]
    fn ui_scale_snaps_to_supported_steps() {
        assert_eq!(normalize_ui_scale(1.0), 1.0);
        assert_eq!(normalize_ui_scale(1.1), 1.1);
        assert_eq!(normalize_ui_scale(1.25), 1.25);
        assert_eq!(normalize_ui_scale(1.5), 1.5);
        assert_eq!(normalize_ui_scale(0.5), 1.0);
        assert_eq!(normalize_ui_scale(2.0), 1.5);
        assert_eq!(normalize_ui_scale(f32::NAN), 1.0);
        let db = Db::open_in_memory().unwrap();
        assert_eq!(get_ui_scale(&db), 1.0);
        set_ui_scale(&db, 1.5).unwrap();
        assert_eq!(get_ui_scale(&db), 1.5);
        set_ui_scale(&db, 2.0).unwrap();
        assert_eq!(get_ui_scale(&db), 1.5);
        set(&db, UI_SCALE, "nonsense").unwrap();
        assert_eq!(get_ui_scale(&db), 1.0);
    }
}
