#![cfg_attr(windows, windows_subsystem = "windows")]
//! mailapp — Qt/QML shell over `mailcore`.
//!
//! Boots a `QGuiApplication` + `QQmlApplicationEngine`, opens (and migrates)
//! the SQLite DB, then loads `Main.qml`:
//!
//! 1. `$MAILCLIENT_QML_DIR/Main.qml` (explicit override, designer iteration)
//! 2. `<exe>/../share/mailclient/qml/Main.qml` (installed: `~/.local/...`)
//! 3. `<exe>/../qml/Main.qml` (dist bundle: `dist/mailclient/...`)
//! 4. Embedded `Mailclient` QML module
//!    (`qrc:/qt/qml/Mailclient/qml/Main.qml`, always available)
//!
//! Rust QObjects (`Mailclient` module) are registered in the binary, so
//! `import Mailclient` resolves no matter where `Main.qml` loads from.
//!
//! Windows gives a console-subsystem binary a terminal window of its own, so
//! launching the exe from Explorer or a shortcut flashed one up beside the
//! GUI. Hence the `windows_subsystem` attribute above. It also cuts the
//! headless CLI off from the shell that started it, which
//! [`platform::attach_parent_console`] undoes when there is a console to
//! reconnect to. Neither concept exists on the other platforms.

pub mod bridge;
pub mod platform;
pub mod reader_scheme;
pub mod relay;

use std::path::{Path, PathBuf};

use cxx_qt_lib::{QGuiApplication, QQmlApplicationEngine, QQuickStyle, QString, QUrl};
use mailcore::{default_db_path, Db};

/// Filesystem candidates for `Main.qml` (see module docs).
fn find_main_qml() -> Option<PathBuf> {
    if let Ok(dir) = std::env::var("MAILCLIENT_QML_DIR") {
        let p = PathBuf::from(dir).join("Main.qml");
        if p.is_file() {
            return Some(p);
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            for candidate in [
                dir.join("../share/mailclient/qml/Main.qml"),
                dir.join("../qml/Main.qml"),
            ] {
                if candidate.is_file() {
                    return Some(candidate);
                }
            }
        }
    }
    None
}

fn main() {
    // Before anything prints: on Windows this is what gives `--status`,
    // `--sync-once` and the log a console to write to (see the module docs).
    platform::attach_parent_console();
    env_logger::init();

    // Headless mode for the Omarchy bar widget / systemd timer. Same binary,
    // no Qt: sync all accounts (or one) and report unread counts as JSON.
    // Unknown `--` flags fail fast instead of booting the GUI by accident
    // (a typo in a bar script must not pop a window).
    let cli: Vec<String> = std::env::args().skip(1).collect();
    if cli
        .iter()
        .any(|a| a == "--sync-once" || a == "--status" || a == "--help")
    {
        std::process::exit(run_headless(&cli));
    }
    // Jump request from the bar widget / a notification: queue the target
    // (account + folder) for the GUI and nudge it (`relay`). A live GUI
    // takes it at once; otherwise this same process boots it below.
    let open_pos = cli.iter().position(|a| a == "--open");
    // `mailapp file.eml` (the desktop file's `%f`): queue it for the
    // viewer the same way, so a running window shows it instead of a
    // second instance booting on the same database.
    if let Some(path) = initial_eml_path(&cli, open_pos) {
        let queued = queue_eml(&path);
        if queued && open_pos.is_none() && relay::nudge(&default_db_path()) {
            std::process::exit(0);
        }
    }
    if let Some(pos) = open_pos {
        let code = run_open(&cli, pos);
        // 3 = queued but no live window: fall through and boot the GUI,
        // which consumes the queued request on startup.
        if code != 3 {
            std::process::exit(code);
        }
    }
    // `--open` operands are known args, never unknown flags — including on
    // the fall-through above, where `--open` itself would trip this check.
    if let Some(bad) = cli
        .iter()
        .enumerate()
        .filter(|(i, _)| !is_open_operand(&cli, open_pos, *i))
        .map(|(_, a)| a)
        .find(|a| a.starts_with("--"))
    {
        eprintln!("unknown option '{bad}': usage: mailapp [file.eml] [--status | --sync-once [--account <id|email>] | --open <id|email> [folder]] [--json]");
        std::process::exit(2);
    }

    // Open (creating + migrating) the local cache DB before UI startup so
    // first paint already knows the DB path; models attach in M1.
    let db_path = default_db_path();
    match Db::open(&db_path) {
        Ok(_) => log::info!("opened database at {}", db_path.display()),
        Err(e) => log::error!("cannot open database at {}: {e}", db_path.display()),
    }
    let url = match find_main_qml() {
        Some(qml) => {
            log::info!("loading QML from {}", qml.display());
            let abs = std::path::absolute(&qml).unwrap_or(qml);
            // `format!("file://{abs}")` breaks on Windows: the drive letter
            // parses as the URL scheme and backslashes are not separators, so
            // Qt treats it as a remote host. QUrl::fromLocalFile does the
            // platform-correct encoding.
            QUrl::from_local_file(&QString::from(abs.display().to_string().as_str()))
        }
        None => {
            log::info!("loading embedded QML module");
            QUrl::from("qrc:/qt/qml/Mailclient/qml/Main.qml")
        }
    };

    // Pin the Controls style before any QML loads. Without this Qt picks the
    // platform default -- the native Windows style, which ignores most
    // customisation and looks nothing like the Linux build. Basic applies no
    // styling of its own, so qml/Theme.qml is fully in charge and both
    // platforms render identically.
    QQuickStyle::set_style(&QString::from("Basic"));
    // Custom URL scheme for reader HTML documents must be registered before
    // QGuiApplication / Chromium initializes.
    reader_scheme::register();

    let mut app = QGuiApplication::new();
    reader_scheme::install();
    let mut engine = QQmlApplicationEngine::new();
    if let Some(engine) = engine.as_mut() {
        engine.load(&url);
    }
    if let Some(app) = app.as_mut() {
        app.exec();
    }
    // Window gone: later `--open` clicks boot a fresh one instead of
    // nudging a port nobody listens on. The window starts listening itself
    // (`Bridge::listen_for_open`), once QML can take the nudge.
    relay::forget(&db_path);
}

/// Headless entry point: `--status` (cached unread, no network) or
/// `--sync-once` (sync, then report). Prints JSON with `--json`, otherwise a
/// one-line human summary. Exit 0 on success (per-account errors ride along
/// in the payload), 1 on fatal failure, 2 on usage error.
///
/// Jump request for the GUI: `mailapp --open <id|email> [folder]`. Queues
/// the target account (+ folder, defaulting to that account's inbox) for
/// the GUI and exits 0 when a live window answered the nudge; otherwise
/// returns 3 so the caller falls through to booting the GUI itself.
fn run_open(cli: &[String], pos: usize) -> i32 {
    use mailcore::store::{accounts, folders, settings};

    let usage = "usage: mailapp --open <id|email> [folder]";
    let Some(value) = cli.get(pos + 1).filter(|v| !v.starts_with("--")) else {
        eprintln!("{usage}");
        return 2;
    };
    let folder_arg = cli
        .get(pos + 2)
        .filter(|v| !v.starts_with("--"))
        .map(|s| s.as_str());

    let db_path = default_db_path();
    let db = match Db::open(&db_path) {
        Ok(d) => d,
        Err(e) => {
            eprintln!("cannot open database at {}: {e}", db_path.display());
            return 1;
        }
    };
    let Some(acc) = accounts::list(&db)
        .unwrap_or_default()
        .into_iter()
        .find(|a| a.id.to_string() == *value || a.email_address == *value)
    else {
        eprintln!("no account matching '{value}'");
        return 2;
    };
    let account_folders = folders::list_by_account(&db, acc.id).unwrap_or_default();
    let folder = match folder_arg {
        Some(f)
            if account_folders.iter().any(|known| {
                known.path == f
                    || known.path.eq_ignore_ascii_case("INBOX") && f.eq_ignore_ascii_case("inbox")
            }) =>
        {
            // Exact path wins; a bare "inbox"/"INBOX" resolves to the real
            // inbox path even when the server spells it differently.
            account_folders
                .iter()
                .find(|known| known.path == f)
                .map(|known| known.path.clone())
                .unwrap_or_else(|| {
                    account_folders
                        .iter()
                        .find(|known| known.role == mailcore::models::FolderRole::Inbox)
                        .map(|known| known.path.clone())
                        .unwrap_or_else(|| "INBOX".to_string())
                })
        }
        _ => account_folders
            .iter()
            .find(|known| known.role == mailcore::models::FolderRole::Inbox)
            .map(|known| known.path.clone())
            .unwrap_or_else(|| "INBOX".to_string()),
    };
    if let Err(e) = settings::set_pending_open(&db, acc.id, &folder) {
        eprintln!("cannot queue open request: {e}");
        return 1;
    }
    println!("mail: opening {} ({})", acc.email_address, folder);
    if relay::nudge(&db_path) {
        0
    } else {
        3
    }
}

/// The file to open in the viewer: the first argument that is not an
/// option or an `--open` operand and is either named `.eml` or an existing
/// file (the desktop entry registers `message/rfc822`, which need not end
/// in `.eml`). Made absolute, so a running window resolves it the same way.
fn initial_eml_path(cli: &[String], open_pos: Option<usize>) -> Option<PathBuf> {
    cli.iter().enumerate().find_map(|(i, arg)| {
        if arg.starts_with("--") || is_open_operand(cli, open_pos, i) {
            return None;
        }
        let path = mailcore::paths::file_url_to_path(arg);
        let is_eml = path
            .extension()
            .is_some_and(|ext| ext.to_string_lossy().eq_ignore_ascii_case("eml"));
        (is_eml || path.is_file()).then(|| std::path::absolute(&path).unwrap_or(path))
    })
}

/// Queue `path` for the viewer (`settings::set_pending_eml`).
fn queue_eml(path: &Path) -> bool {
    let db_path = default_db_path();
    match Db::open(&db_path) {
        Ok(db) => mailcore::store::settings::set_pending_eml(&db, &path.to_string_lossy())
            .map_err(|e| log::warn!("cannot queue .eml: {e}"))
            .is_ok(),
        Err(e) => {
            log::warn!("cannot open database at {}: {e}", db_path.display());
            false
        }
    }
}

/// Whether `cli[idx]` belongs to the `--open` group at `open_pos` (the
/// flag itself plus its account value and optional folder), mirroring the
/// parsing in [`run_open`]. Keeps the unknown-flag check from tripping on
/// the boot fall-through, where `--open` is a known arg.
fn is_open_operand(cli: &[String], open_pos: Option<usize>, idx: usize) -> bool {
    let Some(pos) = open_pos else {
        return false;
    };
    if idx == pos {
        return true;
    }
    if idx == pos + 1 && cli.get(idx).is_some_and(|v| !v.starts_with("--")) {
        return true;
    }
    idx == pos + 2
        && cli.get(pos + 1).is_some_and(|v| !v.starts_with("--"))
        && cli.get(idx).is_some_and(|v| !v.starts_with("--"))
}

/// Headless entry point: `--status` (cached unread, no network) or
/// `--sync-once` (sync, then report). Prints JSON with `--json`, otherwise a
/// one-line human summary. Exit 0 on success (per-account errors ride along
/// in the payload), 1 on fatal failure, 2 on usage error.
fn run_headless(args: &[String]) -> i32 {
    use mailcore::sync::headless;
    use mailcore::{default_db_path, Db};

    let sync = args.iter().any(|a| a == "--sync-once");
    let json = args.iter().any(|a| a == "--json");
    let filter = args
        .windows(2)
        .find(|w| w[0] == "--account")
        .map(|w| w[1].clone());
    if args.iter().any(|a| {
        a.starts_with('-')
            && a != "--sync-once"
            && a != "--status"
            && a != "--json"
            && a != "--account"
    }) {
        eprintln!("usage: mailapp [file.eml] [--status | --sync-once [--account <id|email>] | --open <id|email> [folder]] [--json]");
        return 2;
    }

    let db_path = default_db_path();
    let db = match Db::open(&db_path) {
        Ok(d) => d,
        Err(e) => {
            eprintln!("cannot open database at {}: {e}", db_path.display());
            return 1;
        }
    };

    // Sync mode takes the cross-process lock; a live holder (another
    // `--sync-once` still running) means the cache is fresh anyway, so report
    // it as locked. The GUI never holds it — outbox rows are claimed
    // atomically, so overlapping with an open GUI cannot double-send.
    let mut locked = false;
    let _guard = if sync {
        match headless::acquire_sync_lock(&db_path) {
            Ok(g) => g,
            Err(e) => {
                eprintln!("sync lock: {e}");
                return 1;
            }
        }
    } else {
        None
    };
    if sync && _guard.is_none() {
        locked = true;
    }

    // Resolve --account once, up front: an unknown value is a usage error
    // (exit 2) before any network or DB writes, and the id scopes both the
    // sync and the recent list so badge and popup agree with each other.
    let filter_account: Option<mailcore::models::Account> = match &filter {
        Some(f) => {
            let found = mailcore::store::accounts::list(&db)
                .unwrap_or_default()
                .into_iter()
                .find(|a| a.id.to_string() == *f || a.email_address == *f);
            match found {
                Some(a) => Some(a),
                None => {
                    eprintln!("no account matching '{f}'");
                    return 2;
                }
            }
        }
        None => None,
    };
    let filter_id = filter_account.as_ref().map(|a| a.id);

    let mut report = if sync && !locked {
        match filter_account {
            Some(a) => {
                let mut imap = mailcore::sync::imap::ImapSync::new(&a);
                let mut r = headless::SyncAllReport::default();
                let rt_res = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                    .map_err(|e| e.to_string());
                match rt_res.and_then(|rt| {
                    let s = rt
                        .block_on(mailcore::auth::load_account_secrets_retry(
                            &a.auth_vault_key,
                        ))
                        .map_err(|e| e.to_string())?;
                    rt.block_on(async {
                        imap.connect(&s.imap_password)
                            .await
                            .map_err(|e| e.to_string())?;
                        let ar = headless::sync_account(
                            &db,
                            &a,
                            &mut imap,
                            headless::SyncScope::All,
                            None,
                        )
                        .await;
                        imap.logout().await;
                        Ok((s, ar))
                    })
                }) {
                    Ok((_, ar)) => {
                        r.total_unread = ar.unread;
                        r.errors.extend(
                            ar.errors
                                .iter()
                                .map(|e| format!("{}: {e}", a.email_address)),
                        );
                        r.accounts.push(ar);
                    }
                    Err(e) => {
                        let mut ar = headless::AccountSyncResult {
                            account_id: a.id,
                            email: a.email_address.clone(),
                            ..Default::default()
                        };
                        ar.errors.push(e);
                        ar.unread = headless::unread_for_account(&db, a.id);
                        r.total_unread = ar.unread;
                        r.errors.extend(
                            ar.errors
                                .iter()
                                .map(|e| format!("{}: {e}", a.email_address)),
                        );
                        r.accounts.push(ar);
                    }
                }
                r
            }
            None => headless::sync_all_accounts_blocking(&db),
        }
    } else {
        let accounts = headless::unread_summary(&db);
        let total_unread = accounts.iter().map(|a| a.unread).sum();
        headless::SyncAllReport {
            accounts,
            total_unread,
            ..Default::default()
        }
    };

    // Keep totals consistent for the single-account path.
    report.total_fetched = report.accounts.iter().map(|a| a.fetched).sum();
    report.total_expunged = report.accounts.iter().map(|a| a.expunged).sum();
    if report.total_unread == 0 {
        report.total_unread = report.accounts.iter().map(|a| a.unread).sum();
    }
    let recent = headless::recent_unread(&db, 10, filter_id);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);

    if json {
        let payload = serde_json::json!({
            "ok": true,
            "mode": if sync && !locked { "sync" } else { "status" },
            "locked": locked,
            "synced_at": now,
            "unread": report.total_unread,
            "accounts": report.accounts,
            "recent": recent,
            "errors": report.errors,
        });
        println!("{}", payload);
    } else if report.total_unread == 0 {
        println!(
            "mail: no unread mail{}",
            if locked { " (sync locked)" } else { "" }
        );
    } else {
        println!(
            "mail: {} unread across {} account(s){}",
            report.total_unread,
            report.accounts.len(),
            if locked { " (sync locked)" } else { "" }
        );
        for m in &recent {
            println!("  [{}] {} — {}", m.account_email, m.from, m.subject);
        }
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn an_eml_argument_is_found_and_made_absolute() {
        let cli = args(&["mail.EML"]);
        let path = initial_eml_path(&cli, None).unwrap();
        assert!(path.is_absolute());
        assert!(path.ends_with("mail.EML"));
    }

    #[test]
    fn open_operands_and_options_are_never_the_eml() {
        let cli = args(&["--open", "x.eml", "folder.eml"]);
        assert_eq!(initial_eml_path(&cli, Some(0)), None);
        let cli = args(&["--json", "--open", "1", "INBOX", "m.eml"]);
        assert!(initial_eml_path(&cli, Some(1)).unwrap().ends_with("m.eml"));
        assert_eq!(initial_eml_path(&args(&["--status.eml"]), None), None);
    }

    #[test]
    fn an_existing_file_counts_without_the_extension() {
        let dir = std::env::temp_dir().join(format!("mailapp-eml-arg-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("message");
        std::fs::write(&file, b"Subject: x\r\n\r\nbody").unwrap();
        let cli = vec![file.to_string_lossy().into_owned()];
        assert_eq!(initial_eml_path(&cli, None), Some(file));
        let missing = dir.join("other");
        assert_eq!(
            initial_eml_path(&[missing.to_string_lossy().into_owned()], None),
            None
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_file_url_is_accepted() {
        let path = initial_eml_path(&args(&["file:///tmp/a%20b.eml"]), None).unwrap();
        assert!(path.ends_with("a b.eml"));
    }
}
