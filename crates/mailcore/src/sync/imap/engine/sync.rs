//! Bringing the local cache in line with the server, in both directions.
//!
//! Down: a newest-N window, delta-synced through CONDSTORE / QRESYNC where
//! the server offers them, with older mail backfilled on demand. Up: the
//! flag changes the UI queued locally so a click never waited on IMAP.

use super::*;
use crate::sync::headless::{sync_folder_progress_status, SyncProgress};

impl ImapSync {
    /// True when SELECT proves the mailbox is exactly what we cached: same
    /// UIDVALIDITY generation, same CONDSTORE modseq, same UIDNEXT and same
    /// message count, with no QRESYNC VANISHED ranges. Only meaningful for a
    /// folder we fully synced before (`highest_modseq > 0`); fresh folders
    /// always take the full window. Callers check VANISHED separately.
    ///
    /// The cache must also already hold the `window` this sync asks for: a
    /// quick sync leaves a folder at its short window, and an unchanged
    /// server must not stop opening the folder from filling it.
    fn folder_unchanged(
        folder: &Folder,
        mb: &SelectResult,
        cached: usize,
        window: Option<usize>,
    ) -> bool {
        let wanted = window.map_or(mb.exists as usize, |n| n.min(mb.exists as usize));
        cached >= wanted
            && folder.highest_modseq > 0
            && mb
                .highest_modseq
                .is_some_and(|m| m == folder.highest_modseq)
            && folder.uid_next.is_some()
            && mb.uid_next == folder.uid_next
            && mb
                .uid_validity
                .is_some_and(|v| Some(v) == folder.uid_validity)
            && folder
                .server_total
                .is_some_and(|t| t == u64::from(mb.exists))
    }

    /// Trash "always seen": mark locally-unread Trash rows `\Seen` on the
    /// server. Local-driven and cheap (one STORE only when needed), so the
    /// unchanged fast path below keeps it instead of skipping it.
    ///
    /// Only the read flag of clean rows moves locally (it used to clear
    /// starred and draft too, B9). When the STORE fails those rows are
    /// marked read *and* dirty, so the regular flag push retries them
    /// instead of leaving the server unread behind a clean local row (B10).
    async fn sweep_trash_seen(&mut self, db: &Db, folder_id: i64) -> Result<()> {
        let session = self.session()?;
        if let Ok(unread_uids) = messages::list_unread_uids(db, folder_id) {
            if !unread_uids.is_empty() {
                let stored = session
                    .uid_store_flags(&unread_uids, StoreType::Add, vec![Flag::Seen])
                    .await;
                let local = match stored {
                    Ok(_) => messages::set_read_clean_by_uids(db, folder_id, &unread_uids, false),
                    Err(e) => {
                        log::warn!("imap: trash seen sweep failed, queued for the flag push: {e}");
                        messages::set_read_clean_by_uids(db, folder_id, &unread_uids, true)
                    }
                };
                if let Err(e) = local {
                    log::warn!("imap: trash seen sweep not saved locally: {e}");
                }
            }
        }
        Ok(())
    }

    /// Synchronize a folder window using CONDSTORE / QRESYNC delta sync when supported.
    pub async fn sync_folder_window(
        &mut self,
        db: &Db,
        folder_id: i64,
        window: Option<usize>,
        progress: Option<SyncProgress<'_>>,
    ) -> Result<SyncReport> {
        let folder = folders::get(db, folder_id)?;
        let account = accounts::get(db, folder.account_id)?;
        let session = self.session()?;

        let qresync_param = folder.uid_validity.map(|v| (v, folder.highest_modseq));
        let mb = session.select(&folder.path, qresync_param).await?;
        log::debug!(
            "imap: SELECT {} ({} mails, uid_next {:?}, modseq {:?}, vanished: {})",
            folder.path,
            mb.exists,
            mb.uid_next,
            mb.highest_modseq,
            mb.vanished.len()
        );

        // UIDVALIDITY change => server-side rebuild. Defer dropping the
        // local copies until the new window has been fetched and stored, so a
        // failed/aborted sync leaves the old (stale but non-empty) cache in
        // place instead of an empty folder with a lost badge/notification
        // baseline. Old rows whose UID survives on the server are kept (they
        // were re-fetched/updated); the rest are purged below.
        let validity_changed = mb
            .uid_validity
            .is_some_and(|v| folder.uid_validity.is_some_and(|old| old != v));
        let old_uids: std::collections::HashSet<u32> = if validity_changed {
            log::warn!("imap: UIDVALIDITY changed for {} — resyncing", folder.path);
            messages::list_uids(db, folder_id)?.into_iter().collect()
        } else {
            std::collections::HashSet::new()
        };

        let mut expunged = 0u64;

        // 1. QRESYNC VANISHED. Servers may name UIDs they still hold (some
        // report everything from UID 1 up), so a range is only a hint: the
        // cached rows inside it are asked about once more, and only those a
        // UID SEARCH no longer finds are dropped. Ranges are never expanded,
        // so a `VANISHED 1:100000` costs one pass over the cache.
        if !mb.vanished.is_empty() {
            let vanished_count: u64 = mb
                .vanished
                .iter()
                .map(|(lo, hi)| u64::from(hi.saturating_sub(*lo).saturating_add(1)))
                .sum();
            log::info!(
                "imap: QRESYNC reported {} vanished range(s) ({} uids) in {}",
                mb.vanished.len(),
                vanished_count,
                folder.path
            );
            let named: Vec<u32> = messages::list_uids(db, folder_id)?
                .into_iter()
                .filter(|u| mb.vanished.iter().any(|(lo, hi)| (*lo..=*hi).contains(u)))
                .collect();
            let mut still_there: HashSet<u32> = HashSet::new();
            for chunk in named.chunks(FETCH_CHUNK) {
                let seq = uids_to_sequence_set(chunk)?;
                still_there.extend(session.uid_search(vec1![SearchKey::Uid(seq)]).await?);
            }
            let gone: Vec<u32> = named
                .into_iter()
                .filter(|u| !still_there.contains(u))
                .collect();
            if !still_there.is_empty() {
                log::warn!(
                    "imap: {} VANISHED named {} mail(s) still on the server, kept",
                    folder.path,
                    still_there.len()
                );
            }
            for chunk in gone.chunks(FETCH_CHUNK) {
                expunged += messages::delete_many_by_uids(db, folder_id, chunk)?;
            }
        }

        let local_uids: HashSet<u32> = messages::list_uids(db, folder_id)?
            .into_iter()
            .filter(|u| !validity_changed || !old_uids.contains(u))
            .collect();

        // Fast path: the server reports exactly the state we cached, so UID
        // SEARCH + flag refresh + body FETCH would all be no-ops — one
        // SELECT instead of a dozen round-trips per unchanged folder. This
        // is what keeps a big-but-quiet folder (e.g. Gmail Sent with 3k+
        // mails) cheap: only folders with real changes pay the window.
        if !validity_changed
            && mb.vanished.is_empty()
            && Self::folder_unchanged(&folder, &mb, local_uids.len(), window)
        {
            log::debug!("imap: {} unchanged, skipping window sync", folder.path);
            if folder.role == FolderRole::Trash {
                self.sweep_trash_seen(db, folder_id).await?;
            }
            folders::set_sync_state(
                db,
                folder_id,
                mb.uid_validity.unwrap_or(folder.uid_validity.unwrap_or(0)),
                mb.uid_next.unwrap_or(folder.uid_next.unwrap_or(0)),
                u64::from(mb.exists),
                mb.highest_modseq.unwrap_or(folder.highest_modseq),
            )?;
            return Ok(SyncReport {
                fetched: 0,
                expunged: 0,
                folders: 0,
            });
        }

        let (server_uids, search_lo) = search_recent_uids(session, window, mb.uid_next).await?;

        // Newest-N relevance window: UIDs grow monotonically, so the largest
        // N are the newest. Everything outside costs no network.
        let relevant: Option<HashSet<u32>> = window.map(|n| {
            let mut sorted: Vec<u32> = server_uids.iter().copied().collect();
            sorted.sort_unstable();
            let skip = sorted.len().saturating_sub(n);
            sorted.into_iter().skip(skip).collect()
        });
        let relevant_len = relevant.as_ref().map(|r| r.len()).unwrap_or(0);
        let in_window = |uid: &u32| relevant.as_ref().is_none_or(|r| r.contains(uid));
        let is_trash = folder.role == FolderRole::Trash;

        // 2. Flag refresh for messages we already have within the window.
        // This guarantees that whatever messages are currently in view have 100%
        // accurate flags and unread counts matching the server. With CONDSTORE
        // and the modseq of the last window sync, only messages changed since
        // then can differ, so the server sends just those instead of the flags
        // of the whole window on every sync that is not a no-op.
        let flags_since = if session.condstore_enabled && !validity_changed {
            folder.highest_modseq
        } else {
            0
        };
        let existing: Vec<u32> = server_uids
            .intersection(&local_uids)
            .copied()
            .filter(in_window)
            .collect();
        for chunk in existing.chunks(FETCH_CHUNK) {
            let changed = session
                .uid_fetch_flags_changesince(chunk, flags_since)
                .await?;
            for (uid, flags, _) in changed {
                let (read, starred, draft) = flag_state(&flags);
                let read = read || is_trash;
                messages::set_flags_by_uid(
                    db,
                    account.id,
                    folder_id,
                    uid,
                    read || draft,
                    starred,
                    draft,
                )?;
            }
        }

        // 3. If CONDSTORE is enabled, also check for flag changes on older local messages
        // that fall outside the active window using CHANGEDSINCE.
        if session.condstore_enabled && folder.highest_modseq > 0 {
            let older_existing: Vec<u32> = local_uids
                .iter()
                .copied()
                .filter(|u| !in_window(u))
                .collect();
            for chunk in older_existing.chunks(FETCH_CHUNK) {
                let changed = session
                    .uid_fetch_flags_changesince(chunk, folder.highest_modseq)
                    .await?;
                for (uid, flags, _) in changed {
                    let (read, starred, draft) = flag_state(&flags);
                    let read = read || is_trash;
                    messages::set_flags_by_uid(
                        db,
                        account.id,
                        folder_id,
                        uid,
                        read || draft,
                        starred,
                        draft,
                    )?;
                }
            }
        }

        // 4. Full fetch of new messages (windowed). BODY.PEEK[] is mandatory here.
        let mut fetched = 0u64;
        let mut missing: Vec<u32> = server_uids
            .difference(&local_uids)
            .copied()
            .filter(in_window)
            .collect();
        missing.sort_unstable();
        let total = missing.len();
        if total > 0 {
            if let Some(report) = progress {
                report(sync_folder_progress_status(0, total, &folder.path));
            }
        }

        let max_att = crate::store::settings::reader_attachment_limit(db);
        let (max_inline, _) = crate::store::settings::reader_inline_limits(db);
        for chunk in missing.chunks(FETCH_CHUNK) {
            let messages_data = session.uid_fetch_messages(chunk).await?;
            for (uid, flags, raw) in messages_data {
                let (mut parsed, files) = parse_to_new_with_limits(
                    account.id, folder_id, uid, &flags, &raw, false, max_att, max_inline,
                )?;
                if is_trash {
                    parsed.is_read = true;
                }
                let id = messages::upsert(db, &parsed)?;
                collect_contacts_from_headers(
                    db,
                    parsed.account_id,
                    folder.role,
                    parsed.raw_headers.as_deref(),
                );
                store_attachment_meta(db, id, files);
                fetched += 1;
            }
            if let Some(report) = progress {
                report(sync_folder_progress_status(
                    fetched as usize,
                    total,
                    &folder.path,
                ));
            }
        }

        if let Some(n) = window {
            let skipped = (mb.exists as usize).saturating_sub(relevant_len);
            if skipped > 0 {
                log::info!(
                    "imap: {} skipped {} old mails outside window {n}",
                    folder.path,
                    skipped
                );
            }
        }

        // 4b. On a UIDVALIDITY change, purge the now-stale old rows now that
        // the new window is in place. Only UIDs that did not survive on the
        // server are removed; a UID that collided with a new server row was
        // already upserted above and is kept.
        if validity_changed {
            let stale: Vec<u32> = old_uids
                .iter()
                .copied()
                .filter(|u| !server_uids.contains(u))
                .collect();
            for chunk in stale.chunks(FETCH_CHUNK) {
                messages::delete_many_by_uids(db, folder_id, chunk)?;
            }
        }

        // 5. Expunge locally what the searched UID range no longer has.
        // UIDs below `search_lo` were never asked about, so they stay cached.
        // This diffing runs locally at 0 network cost to catch server deletions.
        for uid in &local_uids {
            if *uid >= search_lo && !server_uids.contains(uid) {
                messages::delete_by_uid(db, folder_id, *uid)?;
                expunged += 1;
            }
        }

        // 6. If this is Trash, ensure any unread messages in local DB are marked \Seen on server.
        if is_trash {
            self.sweep_trash_seen(db, folder_id).await?;
        }

        let validity = mb.uid_validity.unwrap_or(folder.uid_validity.unwrap_or(0));
        let uid_next = mb.uid_next.unwrap_or(folder.uid_next.unwrap_or(0));
        // Modseqs belong to a mailbox incarnation. Carrying the old one into
        // a rebuilt mailbox that reports none of its own would make the next
        // sync ask `CHANGEDSINCE <stale>` and QRESYNC-select against it —
        // both silently skipping everything older than a number from a
        // mailbox that no longer exists. Starting over is the only safe read.
        let new_modseq = if validity_changed {
            mb.highest_modseq.unwrap_or(0)
        } else {
            mb.highest_modseq.unwrap_or(folder.highest_modseq)
        };
        folders::set_sync_state(
            db,
            folder_id,
            validity,
            uid_next,
            u64::from(mb.exists),
            new_modseq,
        )?;

        Ok(SyncReport {
            fetched,
            expunged,
            folders: 0,
        })
    }

    pub async fn sync_older(
        &mut self,
        db: &Db,
        folder_id: i64,
        batch: usize,
    ) -> Result<SyncReport> {
        let folder = folders::get(db, folder_id)?;
        let account = accounts::get(db, folder.account_id)?;
        let session = self.session()?;

        let mb = session.select(&folder.path, None).await?;
        if let Some(validity) = mb.uid_validity {
            if folder.uid_validity.is_some_and(|v| v != validity) {
                return self
                    .sync_folder_window(db, folder_id, Some(FULL_SYNC_WINDOW), None)
                    .await;
            }
        }

        // Fill every gap below the newest cached UID, not only below the
        // oldest: server search tops results up with old hits, and deletes
        // or trims punch holes, so the oldest cached row says nothing about
        // what is missing above it. Anchoring on it made "Load older"
        // report "caught up" while thousands of server mails were unloaded.
        let hi = match messages::max_uid(db, folder_id)? {
            Some(u) => u,
            None => {
                return self
                    .sync_folder_window(db, folder_id, Some(FULL_SYNC_WINDOW), None)
                    .await;
            }
        };

        let seq = SequenceSet::try_from(format!("1:{hi}").as_str())
            .map_err(|e| StoreError::InvalidInput(format!("seq: {e}")))?;
        let mut server_uids = session.uid_search(vec1![SearchKey::Uid(seq)]).await?;
        server_uids.sort_unstable();

        let local_uids: HashSet<u32> = messages::list_uids(db, folder_id)?.into_iter().collect();
        let missing: Vec<u32> = server_uids
            .into_iter()
            .rev()
            .filter(|u| !local_uids.contains(u))
            .take(batch)
            .collect();

        let mut fetched = 0u64;
        let mut missing_sorted = missing;
        missing_sorted.sort_unstable();

        let max_att = crate::store::settings::reader_attachment_limit(db);
        let (max_inline, _) = crate::store::settings::reader_inline_limits(db);
        for chunk in missing_sorted.chunks(FETCH_CHUNK) {
            let messages_data = session.uid_fetch_messages(chunk).await?;
            for (uid, flags, raw) in messages_data {
                let (parsed, files) = parse_to_new_with_limits(
                    account.id, folder_id, uid, &flags, &raw, false, max_att, max_inline,
                )?;
                let id = messages::upsert(db, &parsed)?;
                collect_contacts_from_headers(
                    db,
                    parsed.account_id,
                    folder.role,
                    parsed.raw_headers.as_deref(),
                );
                store_attachment_meta(db, id, files);
                fetched += 1;
            }
        }

        // Only the count is refreshed. UIDNEXT and the modseq mark how far the
        // window sync has seen: this backfill looked at neither new mail nor
        // flag changes nor expunges, and recording the server's current values
        // would make the next window sync take its unchanged fast path (or
        // ask QRESYNC for changes since *now*) and silently skip them.
        let validity = mb.uid_validity.unwrap_or(folder.uid_validity.unwrap_or(0));
        let uid_next = folder.uid_next.or(mb.uid_next).unwrap_or(0);
        folders::set_sync_state(
            db,
            folder_id,
            validity,
            uid_next,
            u64::from(mb.exists),
            folder.highest_modseq,
        )?;

        Ok(SyncReport {
            fetched,
            expunged: 0,
            folders: 0,
        })
    }

    /// Download attachments for one message (attachment-download click).
    /// Re-fetches the full body with PEEK (never implicitly marks `\Seen`),
    /// stores every part with bytes, and refreshes only the
    /// `has_attachments` flag — read/star state is never touched. Returns
    /// the number of stored files.
    pub async fn fetch_attachments(&mut self, db: &Db, message_id: i64) -> Result<u64> {
        let msg = messages::get(db, message_id)?;
        let folder = folders::get(db, msg.folder_id)?;
        let session = self.session()?;
        session.select(&folder.path, None).await?;

        let fetched = session.uid_fetch_messages(&[msg.uid]).await?;
        let raw = match fetched.into_iter().next() {
            Some((_, _, r)) => r,
            None => {
                return Err(StoreError::InvalidInput(format!(
                    "message uid {} no longer on server",
                    msg.uid
                )));
            }
        };

        let parsed = mail_parser::MessageParser::default()
            .parse(&raw)
            .ok_or_else(|| StoreError::InvalidInput("parse failed".to_string()))?;
        let max_att = crate::store::settings::reader_attachment_limit(db);
        let (max_inline, _) = crate::store::settings::reader_inline_limits(db);
        let files = extract_attachments_with_limits(
            &parsed,
            true,
            real_html_body(&parsed).as_deref(),
            max_att,
            max_inline,
        );
        let stored = files.len() as u64;
        store_attachments(db, message_id, files)?;
        // Body images never raise the flag: a mail of only `cid:`-shown
        // parts downloads bytes but lists no files.
        let has_files = messages::list_attachments(db, message_id)
            .map(|rows| rows.iter().any(|a| !a.is_inline))
            .unwrap_or(stored > 0);
        messages::set_has_attachments(db, message_id, has_files)?;
        log::info!("imap: downloaded {stored} attachment(s) for message {message_id}");
        Ok(stored)
    }

    /// Push every locally-dirtied flag change, clearing each row on success.
    /// Rows that fail stay dirty for the next run, so this never loses a
    /// toggle (offline, quit mid-push, server error). Returns pushed count.
    /// Used both by full syncs and by the quiet post-toggle push job.
    ///
    /// A row the user toggled again mid-push also stays dirty — the clear
    /// only matches the flags this run actually sent (see
    /// [`messages::clear_flags_dirty`]).
    pub async fn push_dirty_flags(&mut self, db: &Db, account_id: i64) -> u64 {
        let mut pushed = 0u64;
        for m in messages::list_flags_dirty(db, account_id).unwrap_or_default() {
            if self.push_flags(db, &m).await.is_ok() {
                match messages::clear_flags_dirty(db, m.id, m.is_read, m.is_starred) {
                    Ok(false) => log::info!(
                        "imap: message {} was toggled again mid-push, staying dirty",
                        m.id
                    ),
                    Ok(true) => {}
                    Err(e) => log::warn!("imap: cannot clear dirty flag on {}: {e}", m.id),
                }
                pushed += 1;
            }
        }
        pushed
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn synced_folder() -> Folder {
        Folder {
            id: 1,
            account_id: 1,
            path: "INBOX".to_string(),
            delimiter: "/".to_string(),
            role: FolderRole::Inbox,
            uid_validity: Some(42),
            uid_next: Some(100),
            server_total: Some(50),
            highest_modseq: 9000,
            subscribed: true,
            last_sync_at: None,
        }
    }

    fn same_select() -> SelectResult {
        SelectResult {
            exists: 50,
            uid_validity: Some(42),
            uid_next: Some(100),
            highest_modseq: Some(9000),
            vanished: Vec::new(),
        }
    }

    #[test]
    fn unchanged_folder_is_detected() {
        assert!(ImapSync::folder_unchanged(
            &synced_folder(),
            &same_select(),
            50,
            Some(200)
        ));
    }

    #[test]
    fn a_cache_short_of_the_window_is_not_unchanged() {
        // A quick sync left 20 of 50 cached; opening the folder wants 200.
        assert!(!ImapSync::folder_unchanged(
            &synced_folder(),
            &same_select(),
            20,
            Some(200)
        ));
        assert!(ImapSync::folder_unchanged(
            &synced_folder(),
            &same_select(),
            20,
            Some(20)
        ));
        assert!(!ImapSync::folder_unchanged(
            &synced_folder(),
            &same_select(),
            49,
            None
        ));
    }

    #[test]
    fn any_server_change_disables_the_fast_path() {
        let folder = synced_folder();
        let mut changed = same_select();
        changed.highest_modseq = Some(9001);
        assert!(!ImapSync::folder_unchanged(
            &folder,
            &changed,
            50,
            Some(200)
        ));
        let mut changed = same_select();
        changed.uid_next = Some(101);
        assert!(!ImapSync::folder_unchanged(
            &folder,
            &changed,
            50,
            Some(200)
        ));
        let mut changed = same_select();
        changed.exists = 49;
        assert!(!ImapSync::folder_unchanged(
            &folder,
            &changed,
            50,
            Some(200)
        ));
        let mut changed = same_select();
        changed.uid_validity = Some(43);
        assert!(!ImapSync::folder_unchanged(
            &folder,
            &changed,
            50,
            Some(200)
        ));
    }

    #[test]
    fn fresh_or_condstore_less_folders_never_skip() {
        let mut folder = synced_folder();
        folder.highest_modseq = 0;
        assert!(!ImapSync::folder_unchanged(
            &folder,
            &same_select(),
            50,
            Some(200)
        ));
        let folder = synced_folder();
        let mut no_modseq = same_select();
        no_modseq.highest_modseq = None;
        assert!(!ImapSync::folder_unchanged(
            &folder,
            &no_modseq,
            50,
            Some(200)
        ));
    }
}
