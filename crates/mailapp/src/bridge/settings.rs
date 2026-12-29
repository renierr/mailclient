use std::pin::Pin;

use cxx_qt_lib::QString;

use mailcore::store::account_settings;
use mailcore::store::settings;

use crate::bridge::qobject;
use crate::bridge::qstring;

impl qobject::SettingsBridge {
    pub fn account_settings_json(&self, account_id: i64) -> QString {
        let json = Self::shared_db()
            .and_then(|db| {
                account_settings::view(db, account_id)
                    .map_err(|e| log::warn!("settings: account {account_id}: {e}"))
                    .ok()
            })
            .and_then(|view| serde_json::to_string(&view).ok());
        qstring(json.as_deref().unwrap_or("{}"))
    }

    pub fn set_account_settings(&self, account_id: i64, json: &QString) -> QString {
        let Some(db) = Self::shared_db() else {
            return qstring("cannot open the database");
        };
        let values: std::collections::BTreeMap<String, String> =
            match serde_json::from_str(&json.to_string()) {
                Ok(values) => values,
                Err(e) => return qstring(&format!("account settings: {e}")),
            };
        let pairs: Vec<(String, String)> = values.into_iter().collect();
        match account_settings::set_overrides(db, account_id, &pairs) {
            Ok(()) => qstring(""),
            Err(e) => qstring(&e.to_string()),
        }
    }

    pub fn sync_interval_for(&self, account_id: i64) -> i32 {
        Self::shared_db().map_or(0, |db| {
            account_settings::sync_interval(db, account_id) as i32
        })
    }

    pub fn choices_json(&self) -> QString {
        qstring(&mailcore::store::settings::desktop_choices_json())
    }

    pub fn quiet_time_value(&self, text: &QString) -> QString {
        qstring(&account_settings::normalize_time(&text.to_string()).unwrap_or_default())
    }

    pub fn is_dark_theme(&self, mode: &QString, system_dark: bool) -> bool {
        mailcore::store::settings::is_dark_theme(&mode.to_string(), system_dark)
    }

    fn shared_db() -> Option<&'static mailcore::Db> {
        crate::bridge::shared_db()
            .map_err(|e| {
                log::warn!("settings: cannot open db: {e}");
            })
            .ok()
    }

    /// Reload properties from the settings store.
    pub fn load(mut self: Pin<&mut Self>) {
        if let Some(db) = Self::shared_db() {
            self.as_mut().set_sent_copy_enabled(
                mailcore::store::settings::get_bool(
                    db,
                    mailcore::store::settings::SENT_COPY_ENABLED,
                )
                .unwrap_or(true),
            );
            self.as_mut().set_load_remote_images(
                mailcore::store::settings::get_bool(
                    db,
                    mailcore::store::settings::LOAD_REMOTE_IMAGES,
                )
                .unwrap_or(false),
            );
            self.as_mut()
                .set_compose_send_format(qstring(&mailcore::store::settings::get_send_format(db)));
            self.as_mut().set_compose_include_plain(
                mailcore::store::settings::get_bool(
                    db,
                    mailcore::store::settings::COMPOSE_INCLUDE_PLAIN,
                )
                .unwrap_or(true),
            );
            self.as_mut().set_auto_mark_read(
                mailcore::store::settings::get_bool(db, mailcore::store::settings::AUTO_MARK_READ)
                    .unwrap_or(true),
            );
            self.as_mut()
                .set_mark_read_delay_secs(mailcore::store::settings::get_delay_secs(
                    db,
                    mailcore::store::settings::MARK_READ_DELAY_SECS,
                ) as i32);
            self.as_mut().set_collect_sent_contacts(
                mailcore::store::settings::get_bool(
                    db,
                    mailcore::store::settings::COLLECT_SENT_CONTACTS,
                )
                .unwrap_or(true),
            );
            self.as_mut().set_confirm_delete(
                mailcore::store::settings::get_bool(db, mailcore::store::settings::CONFIRM_DELETE)
                    .unwrap_or(true),
            );
            self.as_mut()
                .set_list_density(qstring(&mailcore::store::settings::get_density(db)));
            self.as_mut().set_swipe_left_action(qstring(
                &mailcore::store::settings::get_swipe_action(
                    db,
                    mailcore::store::settings::SWIPE_LEFT_ACTION,
                ),
            ));
            self.as_mut().set_swipe_right_action(qstring(
                &mailcore::store::settings::get_swipe_action(
                    db,
                    mailcore::store::settings::SWIPE_RIGHT_ACTION,
                ),
            ));
            self.as_mut()
                .set_reader_font_size(qstring(&mailcore::store::settings::get_reader_font(db)));
            self.as_mut()
                .set_plain_zoom(settings::get_mail_zoom(db, settings::PLAIN_ZOOM));
            self.as_mut()
                .set_html_zoom(settings::get_mail_zoom(db, settings::HTML_ZOOM));
            self.as_mut()
                .set_compose_zoom(settings::get_mail_zoom(db, settings::COMPOSE_ZOOM));
            self.as_mut()
                .set_link_click_action(qstring(&mailcore::store::settings::get_link_click(db)));
            self.as_mut()
                .set_start_view(qstring(&mailcore::store::settings::get_start_view(db)));
            self.as_mut()
                .set_sync_interval_minutes(mailcore::store::settings::get_sync_interval(db) as i32);
            self.as_mut().set_quiet_hours_enabled(
                mailcore::store::settings::get_bool(
                    db,
                    mailcore::store::settings::QUIET_HOURS_ENABLED,
                )
                .unwrap_or(false),
            );
            self.as_mut().set_quiet_hours_start(qstring(
                &mailcore::store::settings::get_quiet_time(
                    db,
                    mailcore::store::settings::QUIET_HOURS_START,
                ),
            ));
            self.as_mut()
                .set_quiet_hours_end(qstring(&mailcore::store::settings::get_quiet_time(
                    db,
                    mailcore::store::settings::QUIET_HOURS_END,
                )));
            self.as_mut().set_signature_enabled(
                mailcore::store::settings::get_bool(
                    db,
                    mailcore::store::settings::SIGNATURE_ENABLED,
                )
                .unwrap_or(false),
            );
            self.as_mut()
                .set_signature_text(qstring(&mailcore::store::settings::get_signature_text(db)));
            self.as_mut().set_reply_below_quote(
                mailcore::store::settings::get_bool(
                    db,
                    mailcore::store::settings::REPLY_BELOW_QUOTE,
                )
                .unwrap_or(false),
            );
            self.as_mut().set_request_mdn(
                mailcore::store::settings::get_bool(db, mailcore::store::settings::REQUEST_MDN)
                    .unwrap_or(false),
            );
            self.as_mut().set_request_dsn(
                mailcore::store::settings::get_bool(db, mailcore::store::settings::REQUEST_DSN)
                    .unwrap_or(false),
            );
            self.as_mut().set_scheduled_receipt(
                mailcore::store::settings::get_bool(
                    db,
                    mailcore::store::settings::SCHEDULED_RECEIPT,
                )
                .unwrap_or(false),
            );
            self.as_mut().set_max_inline_image_mb(
                mailcore::store::settings::get_max_inline_image_mb(db).min(i32::MAX as i64) as i32,
            );
            self.as_mut().set_max_attachment_mb(
                mailcore::store::settings::get_max_attachment_mb(db).min(i32::MAX as i64) as i32,
            );
            self.as_mut()
                .set_ui_scale(mailcore::store::settings::get_desktop_ui_scale(db));
            self.as_mut()
                .set_theme_mode(qstring(&mailcore::store::settings::get_theme_mode(db)));
        }
    }

    /// Persist current properties to the settings store. Returns `""` when
    /// everything was written, else which settings failed -- the dialog must
    /// not report "Settings saved" for values that are lost on restart.
    pub fn save(self: Pin<&mut Self>) -> QString {
        let Some(db) = Self::shared_db() else {
            return qstring("settings not saved: the database is unavailable");
        };
        let mut failed: Vec<&str> = Vec::new();
        let mut note = |label: &'static str, result: mailcore::error::Result<()>| {
            if let Err(e) = result {
                log::warn!("settings: cannot save {label}: {e}");
                failed.push(label);
            }
        };
        let sent = *self.sent_copy_enabled();
        let remote = *self.load_remote_images();
        let format = mailcore::store::settings::normalize_send_format(
            &self.compose_send_format().to_string(),
        )
        .to_string();
        let include_plain = *self.compose_include_plain();
        let auto_read = *self.auto_mark_read();
        let delay = *self.mark_read_delay_secs() as i64;
        let collect_contacts = *self.collect_sent_contacts();
        let confirm_delete = *self.confirm_delete();
        let density =
            mailcore::store::settings::normalize_density(&self.list_density().to_string())
                .to_string();
        let swipe_left = mailcore::store::settings::normalize_swipe_action(
            &self.swipe_left_action().to_string(),
        )
        .to_string();
        let swipe_right = mailcore::store::settings::normalize_swipe_action(
            &self.swipe_right_action().to_string(),
        )
        .to_string();
        let reader_font =
            mailcore::store::settings::normalize_reader_font(&self.reader_font_size().to_string())
                .to_string();
        let link_click =
            mailcore::store::settings::normalize_link_click(&self.link_click_action().to_string())
                .to_string();
        let start_view =
            mailcore::store::settings::normalize_start_view(&self.start_view().to_string())
                .to_string();
        let sync_interval = *self.sync_interval_minutes() as i64;
        let quiet_enabled = *self.quiet_hours_enabled();
        let quiet_start = self.quiet_hours_start().to_string();
        let quiet_end = self.quiet_hours_end().to_string();
        let signature_enabled = *self.signature_enabled();
        let signature_text = self.signature_text().to_string();
        let reply_below_quote = *self.reply_below_quote();
        let request_mdn = *self.request_mdn();
        let request_dsn = *self.request_dsn();
        let max_inline_image_mb = *self.max_inline_image_mb() as i64;
        let max_attachment_mb = *self.max_attachment_mb() as i64;
        let ui_scale = *self.ui_scale();
        let theme_mode =
            mailcore::store::settings::normalize_theme_mode(&self.theme_mode().to_string())
                .to_string();
        note(
            "sent-copy",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::SENT_COPY_ENABLED,
                sent,
            ),
        );
        note(
            "remote-images",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::LOAD_REMOTE_IMAGES,
                remote,
            ),
        );
        note(
            "send-format",
            mailcore::store::settings::set(
                db,
                mailcore::store::settings::COMPOSE_SEND_FORMAT,
                &format,
            ),
        );
        note(
            "include-plain",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::COMPOSE_INCLUDE_PLAIN,
                include_plain,
            ),
        );
        note(
            "auto-mark-read",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::AUTO_MARK_READ,
                auto_read,
            ),
        );
        note(
            "mark-read delay",
            mailcore::store::settings::set_delay_secs(
                db,
                mailcore::store::settings::MARK_READ_DELAY_SECS,
                delay,
            ),
        );
        note(
            "sent-contact collection",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::COLLECT_SENT_CONTACTS,
                collect_contacts,
            ),
        );
        note(
            "confirm-delete",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::CONFIRM_DELETE,
                confirm_delete,
            ),
        );
        note(
            "list density",
            mailcore::store::settings::set(db, mailcore::store::settings::LIST_DENSITY, &density),
        );
        note(
            "swipe left action",
            mailcore::store::settings::set(
                db,
                mailcore::store::settings::SWIPE_LEFT_ACTION,
                &swipe_left,
            ),
        );
        note(
            "swipe right action",
            mailcore::store::settings::set(
                db,
                mailcore::store::settings::SWIPE_RIGHT_ACTION,
                &swipe_right,
            ),
        );
        note(
            "reader font size",
            mailcore::store::settings::set(
                db,
                mailcore::store::settings::READER_FONT_SIZE,
                &reader_font,
            ),
        );
        note(
            "mail body zoom",
            settings::set_mail_zooms(
                db,
                *self.plain_zoom(),
                *self.html_zoom(),
                *self.compose_zoom(),
            ),
        );
        note(
            "link click action",
            mailcore::store::settings::set(
                db,
                mailcore::store::settings::LINK_CLICK_ACTION,
                &link_click,
            ),
        );
        note(
            "start view",
            mailcore::store::settings::set(db, mailcore::store::settings::START_VIEW, &start_view),
        );
        note(
            "sync interval",
            mailcore::store::settings::set_sync_interval(db, sync_interval),
        );
        note(
            "quiet hours",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::QUIET_HOURS_ENABLED,
                quiet_enabled,
            ),
        );
        note(
            "quiet hours start",
            mailcore::store::settings::set_quiet_time(
                db,
                mailcore::store::settings::QUIET_HOURS_START,
                &quiet_start,
            ),
        );
        note(
            "quiet hours end",
            mailcore::store::settings::set_quiet_time(
                db,
                mailcore::store::settings::QUIET_HOURS_END,
                &quiet_end,
            ),
        );
        note(
            "signature toggle",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::SIGNATURE_ENABLED,
                signature_enabled,
            ),
        );
        note(
            "signature text",
            mailcore::store::settings::set(
                db,
                mailcore::store::settings::SIGNATURE_TEXT,
                &signature_text,
            ),
        );
        note(
            "reply position",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::REPLY_BELOW_QUOTE,
                reply_below_quote,
            ),
        );
        note(
            "receipt request",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::REQUEST_MDN,
                request_mdn,
            ),
        );
        note(
            "delivery confirmation request",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::REQUEST_DSN,
                request_dsn,
            ),
        );
        note(
            "scheduled send receipt",
            mailcore::store::settings::set_bool(
                db,
                mailcore::store::settings::SCHEDULED_RECEIPT,
                *self.scheduled_receipt(),
            ),
        );
        note(
            "max inline image size",
            mailcore::store::settings::set_max_inline_image_mb(db, max_inline_image_mb),
        );
        note(
            "max attachment size",
            mailcore::store::settings::set_max_attachment_mb(db, max_attachment_mb),
        );
        note(
            "interface scale",
            mailcore::store::settings::set_desktop_ui_scale(db, ui_scale),
        );
        note(
            "theme",
            mailcore::store::settings::set(db, mailcore::store::settings::THEME_MODE, &theme_mode),
        );
        if failed.is_empty() {
            qstring("")
        } else {
            qstring(&format!("settings not saved: {}", failed.join(", ")))
        }
    }
}
