//! Standalone RFC 5322 `.eml` rendering for readers.
//!
//! The input is untrusted. Bodies go through the same sanitizer, remote
//! content gate and inline-image pipeline as mail synced into a mailbox;
//! attachment bytes are used only for embedded images and are not exposed as
//! executable content. No account or stored message is required.

use serde::Serialize;

use crate::models::NewAttachment;

/// Largest standalone `.eml` accepted by this viewer.
pub const MAX_EML_BYTES: usize = 25 * 1024 * 1024;

/// Shared reader document for one standalone EML message.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct EmlDocument {
    pub subject: String,
    /// From address, without display name.
    pub from: String,
    pub from_name: String,
    /// `Name <address>`, `address`, or `Name`.
    pub from_display: String,
    /// To recipients, comma-joined.
    pub to: String,
    /// Cc recipients, comma-joined.
    pub cc: String,
    /// Bcc recipients, comma-joined, when present in the file.
    pub bcc: String,
    pub reply_to: String,
    /// Local `YYYY-MM-DD HH:MM`, raw fallback, or empty.
    pub date: String,
    pub date_raw: String,
    pub message_id: String,
    pub body_text: String,
    pub body_html: String,
    pub is_html: bool,
    pub has_remote_images: bool,
    pub html_colored: bool,
    pub missing_inline_images: usize,
    pub snippet: String,
    pub attachments: Vec<EmlAttachment>,
    pub raw_headers: String,
}

/// Metadata for a non-inline attachment inside the EML. No temporary
/// attachment id is exposed; this viewer does not pretend it can save bytes
/// through the mailbox attachment store.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct EmlAttachment {
    pub display_name: String,
    pub file_name: String,
    pub mime_type: String,
    pub size: u64,
    pub size_text: String,
    pub content_id: Option<String>,
}

/// Render one RFC 5322 message. `allow_remote=false` strips remote images;
/// inline `cid:` images and `data:` images remain available.
pub fn render_eml_bytes(raw: &[u8], allow_remote: bool) -> crate::Result<EmlDocument> {
    if raw.len() > MAX_EML_BYTES {
        return Err(crate::StoreError::InvalidInput(format!(
            "EML file is larger than {} MB",
            MAX_EML_BYTES / (1024 * 1024)
        )));
    }

    let parsed = mail_parser::MessageParser::default()
        .parse(raw)
        .ok_or_else(|| crate::StoreError::InvalidInput("cannot parse EML message".to_string()))?;

    let body_html_raw = crate::sync::imap::real_html_body(&parsed);
    let body_text_raw = parsed
        .body_text(0)
        .map(|t| t.into_owned())
        .unwrap_or_default();
    let extracted = crate::sync::imap::extract_attachments(&parsed, true, body_html_raw.as_deref());

    let (body_html, had_remote, is_html, body_text) = crate::feed::sanitized_bodies(
        body_html_raw.as_deref(),
        Some(body_text_raw.as_str()),
        allow_remote,
    );

    let inline_images = extracted
        .iter()
        .filter(|a| a.is_inline)
        .filter_map(|a| {
            let content_id = a.content_id.as_ref()?.trim().to_string();
            if content_id.is_empty() {
                return None;
            }
            let mime_type = a.mime_type.clone()?;
            let data = a.data.clone()?;
            if !crate::html::is_inline_image_mime(&mime_type) || data.is_empty() {
                return None;
            }
            Some(crate::html::InlineImage {
                content_id,
                mime_type,
                data,
            })
        })
        .collect::<Vec<_>>();

    let (body_html, missing_inline_images) =
        crate::html::inline_cid_images(&body_html, &inline_images);

    let shown = crate::html::BodyImages::of(body_html_raw.as_deref());
    let attachments = extracted
        .into_iter()
        .filter(|a| !a.is_inline && !shown.shows(a.content_id.as_deref()))
        .enumerate()
        .map(|(i, a): (usize, NewAttachment)| attachment_row(i, a))
        .collect();

    let from_addr = addresses(parsed.from())
        .into_iter()
        .next()
        .and_then(|a| a.address.as_deref().map(str::trim))
        .filter(|s| !s.is_empty())
        .unwrap_or_default()
        .to_string();
    let from_name = addresses(parsed.from())
        .into_iter()
        .next()
        .and_then(|a| a.name.as_deref().map(str::trim))
        .filter(|s| !s.is_empty())
        .unwrap_or_default()
        .to_string();
    let from_display = format_address_list(parsed.from());
    let date_raw = message_date_raw(&parsed);
    let date = if date_raw.is_empty() {
        String::new()
    } else {
        crate::feed::full_local_date(Some(date_raw.as_str()))
    };
    let html_colored = is_html && crate::html::has_own_colors(&body_html);
    let subject = parsed
        .subject()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("(no subject)")
        .to_string();
    let snippet = body_text
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(200)
        .collect();

    Ok(EmlDocument {
        subject,
        from: from_addr,
        from_name,
        from_display,
        to: format_address_list(parsed.to()),
        cc: format_address_list(parsed.cc()),
        bcc: format_address_list(parsed.bcc()),
        reply_to: format_address_list(parsed.reply_to()),
        date,
        date_raw,
        message_id: parsed.message_id().unwrap_or_default().to_string(),
        body_text,
        body_html,
        is_html,
        has_remote_images: had_remote && is_html,
        html_colored,
        missing_inline_images,
        snippet,
        attachments,
        raw_headers: raw_header_block(raw),
    })
}

/// Render a standalone `.eml` file.
pub fn render_eml_file(path: &std::path::Path, allow_remote: bool) -> crate::Result<EmlDocument> {
    if path.metadata()?.len() > MAX_EML_BYTES as u64 {
        return Err(crate::StoreError::InvalidInput(format!(
            "EML file is larger than {} MB",
            MAX_EML_BYTES / (1024 * 1024)
        )));
    }
    let raw = std::fs::read(path)?;
    render_eml_bytes(&raw, allow_remote)
}

fn attachment_row(i: usize, a: NewAttachment) -> EmlAttachment {
    let id = i as i64 + 1;
    let mime_type = a
        .mime_type
        .clone()
        .unwrap_or_else(|| "application/octet-stream".to_string());
    let display_name = a
        .filename
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .unwrap_or_else(|| "attachment".to_string());
    let file_name = crate::paths::safe_attachment_name_for_mime(
        a.filename.as_deref(),
        Some(mime_type.as_str()),
        id,
    );
    EmlAttachment {
        display_name,
        file_name,
        mime_type,
        size: a.size,
        size_text: crate::maintenance::format_bytes(a.size),
        content_id: a.content_id,
    }
}

fn message_date_raw(parsed: &mail_parser::Message<'_>) -> String {
    parsed
        .date()
        .map(|d| d.to_timestamp())
        .and_then(|ts| chrono::DateTime::from_timestamp(ts, 0))
        .map(|d| d.to_rfc3339_opts(chrono::SecondsFormat::Secs, true))
        .unwrap_or_default()
}

fn raw_header_block(raw: &[u8]) -> String {
    let end = raw
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .or_else(|| raw.windows(2).position(|w| w == b"\n\n"))
        .unwrap_or(raw.len());
    String::from_utf8_lossy(&raw[..end]).to_string()
}

fn addresses<'a, 'b>(list: Option<&'a mail_parser::Address<'b>>) -> Vec<&'a mail_parser::Addr<'b>> {
    let Some(list) = list else {
        return Vec::new();
    };
    match list {
        mail_parser::Address::List(addrs) => addrs.iter().collect(),
        mail_parser::Address::Group(groups) => {
            groups.iter().flat_map(|g| g.addresses.iter()).collect()
        }
    }
}

fn format_address_list(list: Option<&mail_parser::Address<'_>>) -> String {
    addresses(list)
        .into_iter()
        .filter_map(format_one_address)
        .collect::<Vec<_>>()
        .join(", ")
}

fn format_one_address(addr: &mail_parser::Addr<'_>) -> Option<String> {
    let name = addr
        .name
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let address = addr
        .address
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty());
    match (name, address) {
        (Some(n), Some(a)) if n != a => Some(format!("{n} <{a}>")),
        (_, Some(a)) => Some(a.to_string()),
        (Some(n), None) => Some(n.to_string()),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renders_plain_eml_headers_body_and_attachments() {
        let raw = b"From: Jane Doe <jane@example.com>\r\n\
To: bob@example.org, carol@example.org\r\n\
Cc: cc@example.org\r\n\
Subject: Quarterly numbers\r\n\
Date: Tue, 6 Oct 2026 14:00:00 +0000\r\n\
Message-ID: <msg@example.com>\r\n\
MIME-Version: 1.0\r\n\
Content-Type: multipart/mixed; boundary=\"X\"\r\n\r\n\
--X\r\nContent-Type: text/plain\r\n\r\nHello Bob.\r\n\
--X\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"q3.pdf\"\r\n\r\n%PDF-1.4\r\n\
--X--\r\n";
        let m = render_eml_bytes(raw, false).unwrap();
        assert_eq!(m.subject, "Quarterly numbers");
        assert_eq!(m.from, "jane@example.com");
        assert_eq!(m.from_name, "Jane Doe");
        assert_eq!(m.from_display, "Jane Doe <jane@example.com>");
        assert_eq!(m.to, "bob@example.org, carol@example.org");
        assert_eq!(m.cc, "cc@example.org");
        assert_eq!(m.message_id, "msg@example.com");
        assert!(m.body_text.contains("Hello Bob."));
        assert!(!m.is_html);
        assert_eq!(m.attachments.len(), 1);
        assert_eq!(m.attachments[0].display_name, "q3.pdf");
        assert_eq!(m.attachments[0].mime_type, "application/pdf");
        assert!(m.raw_headers.contains("Subject: Quarterly numbers"));
    }

    #[test]
    fn sanitizes_html_blocks_remote_and_resolves_inline_cid() {
        // A tiny valid PNG payload is not required: inline_cid_images checks
        // the stored type, not image decoding. Use one of its supported
        // raster types with harmless bytes.
        let raw = b"From: a@example.com\r\nSubject: HTML\r\nMIME-Version: 1.0\r\nContent-Type: multipart/related; boundary=\"X\"\r\n\r\n\
--X\r\nContent-Type: text/html\r\n\r\n<p onclick=\"x\">Hello</p><script>x()</script><img src=\"cid:logo\"><img src=\"https://example.net/x.png\">\r\n\
--X\r\nContent-Type: image/png\r\nContent-ID: <logo>\r\nContent-Disposition: inline\r\nContent-Transfer-Encoding: base64\r\n\r\naGk=\r\n\
--X--\r\n";
        let m = render_eml_bytes(raw, false).unwrap();
        assert!(m.is_html);
        assert!(m.has_remote_images);
        assert!(!m.body_html.contains("script"));
        assert!(!m.body_html.contains("onclick"));
        assert!(m.body_html.contains("data:image/png;base64,aGk="));
        assert!(!m.body_html.contains("https://example.net"));
        assert!(!m
            .attachments
            .iter()
            .any(|a| a.content_id.as_deref() == Some("<logo>")));
    }

    #[test]
    fn rejects_oversized_eml() {
        let raw = vec![b'x'; MAX_EML_BYTES + 1];
        let err = render_eml_bytes(&raw, false).unwrap_err();
        assert!(err.to_string().contains("larger"));
    }
}
