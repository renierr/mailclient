//! Standalone RFC 5322 `.eml` rendering for readers.
//!
//! The input is untrusted. Bodies go through the same sanitizer, remote
//! content gate and inline-image pipeline as mail synced into a mailbox.
//! No account or stored message is required. Listed attachments are
//! addressed by their position in [`EmlDocument::attachments`], so a reader
//! can save one without a mailbox attachment row.

use std::io::Read;
use std::path::Path;

use serde::Serialize;

use crate::models::NewAttachment;
use crate::StoreError;

/// Largest standalone `.eml` accepted by this viewer.
pub const MAX_EML_BYTES: usize = 25 * 1024 * 1024;

/// Shared reader document for one standalone EML message.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct EmlDocument {
    /// Trimmed subject, or `(no subject)`.
    pub subject: String,
    /// `Name <address>`, `address`, or `Name`.
    pub from_display: String,
    /// To recipients, comma-joined.
    pub to: String,
    /// Cc recipients, comma-joined.
    pub cc: String,
    /// Bcc recipients, comma-joined, when present in the file.
    pub bcc: String,
    pub reply_to: String,
    /// Local `YYYY-MM-DD HH:MM`, or empty.
    pub date: String,
    pub message_id: String,
    pub body_text: String,
    pub body_html: String,
    pub is_html: bool,
    pub has_remote_images: bool,
    pub html_colored: bool,
    pub attachments: Vec<EmlAttachment>,
    /// The header block as it stands in the file.
    pub raw_headers: String,
}

/// A listed (non-inline) attachment inside the EML.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct EmlAttachment {
    /// Position for [`attachment_from_bytes`] / [`save_attachment_from_file`].
    pub index: usize,
    pub display_name: String,
    /// Safe file name to suggest when saving.
    pub file_name: String,
    pub mime_type: String,
    pub size: u64,
    pub size_text: String,
}

/// One listed attachment's bytes, ready to write.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EmlAttachmentFile {
    pub file_name: String,
    pub mime_type: String,
    pub data: Vec<u8>,
}

/// Render one RFC 5322 message. `allow_remote=false` strips remote images;
/// inline `cid:` images and `data:` images remain available.
pub fn render_eml_bytes(raw: &[u8], allow_remote: bool) -> crate::Result<EmlDocument> {
    let parsed = parse(raw)?;
    let body_html_raw = crate::sync::imap::real_html_body(&parsed);
    let body_text_raw = parsed
        .body_text(0)
        .map(|t| t.into_owned())
        .unwrap_or_default();
    let (inline, listed) = split_attachments(&parsed, body_html_raw.as_deref());

    let (body_html, had_remote, is_html, body_text) = crate::feed::sanitized_bodies(
        body_html_raw.as_deref(),
        Some(body_text_raw.as_str()),
        allow_remote,
    );

    let inline_images = inline
        .into_iter()
        .filter_map(|a| {
            let content_id = a.content_id?.trim().to_string();
            let mime_type = a.mime_type?;
            let data = a.data?;
            (!content_id.is_empty()
                && !data.is_empty()
                && crate::html::is_inline_image_mime(&mime_type))
            .then_some(crate::html::InlineImage {
                content_id,
                mime_type,
                data,
            })
        })
        .collect::<Vec<_>>();
    let (body_html, _missing) = crate::html::inline_cid_images(&body_html, &inline_images);

    let attachments = listed
        .into_iter()
        .enumerate()
        .map(|(i, a)| attachment_row(i, a))
        .collect();

    let date = message_date(&parsed);
    let html_colored = is_html && crate::html::has_own_colors(&body_html);
    let subject = parsed
        .subject()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("(no subject)")
        .to_string();

    Ok(EmlDocument {
        subject,
        from_display: format_address_list(parsed.from()),
        to: format_address_list(parsed.to()),
        cc: format_address_list(parsed.cc()),
        bcc: format_address_list(parsed.bcc()),
        reply_to: format_address_list(parsed.reply_to()),
        date,
        message_id: parsed.message_id().unwrap_or_default().to_string(),
        body_text,
        body_html,
        is_html,
        has_remote_images: had_remote && is_html,
        html_colored,
        attachments,
        raw_headers: raw_header_block(raw),
    })
}

/// Render a standalone `.eml` file.
pub fn render_eml_file(path: &Path, allow_remote: bool) -> crate::Result<EmlDocument> {
    render_eml_bytes(&read_eml_file(path)?, allow_remote)
}

/// Read a `.eml` file, refusing anything that is not a regular file (a FIFO
/// or device reports no length) and never reading past [`MAX_EML_BYTES`].
pub fn read_eml_file(path: &Path) -> crate::Result<Vec<u8>> {
    let file = std::fs::File::open(path)?;
    if !file.metadata()?.is_file() {
        return Err(StoreError::InvalidInput("not a regular file".to_string()));
    }
    let mut raw = Vec::new();
    file.take(MAX_EML_BYTES as u64 + 1).read_to_end(&mut raw)?;
    if raw.len() > MAX_EML_BYTES {
        return Err(too_large());
    }
    Ok(raw)
}

/// The listed attachment at `index` (see [`EmlAttachment::index`]).
pub fn attachment_from_bytes(raw: &[u8], index: usize) -> crate::Result<EmlAttachmentFile> {
    let parsed = parse(raw)?;
    let body_html_raw = crate::sync::imap::real_html_body(&parsed);
    let (_, listed) = split_attachments(&parsed, body_html_raw.as_deref());
    let mut a = listed
        .into_iter()
        .nth(index)
        .ok_or_else(|| StoreError::NotFound(format!("attachment {index}")))?;
    let data = a.data.take().unwrap_or_default();
    let row = attachment_row(index, a);
    Ok(EmlAttachmentFile {
        file_name: row.file_name,
        mime_type: row.mime_type,
        data,
    })
}

/// Write the listed attachment at `index` of the `.eml` at `eml_path` to
/// `dest`.
pub fn save_attachment_from_file(eml_path: &Path, index: usize, dest: &Path) -> crate::Result<()> {
    let file = attachment_from_bytes(&read_eml_file(eml_path)?, index)?;
    std::fs::write(dest, file.data)?;
    Ok(())
}

fn too_large() -> StoreError {
    StoreError::InvalidInput(format!(
        "EML file is larger than {} MB",
        MAX_EML_BYTES / (1024 * 1024)
    ))
}

fn parse(raw: &[u8]) -> crate::Result<mail_parser::Message<'_>> {
    if raw.len() > MAX_EML_BYTES {
        return Err(too_large());
    }
    mail_parser::MessageParser::default()
        .parse(raw)
        .ok_or_else(|| StoreError::InvalidInput("cannot parse EML message".to_string()))
}

/// Every attachment with its bytes, split into (inline, listed). Listed is
/// what the reader shows as files; its order is the attachment index.
fn split_attachments(
    parsed: &mail_parser::Message<'_>,
    body_html: Option<&str>,
) -> (Vec<NewAttachment>, Vec<NewAttachment>) {
    let shown = crate::html::BodyImages::of(body_html);
    crate::sync::imap::extract_attachments(parsed, true, body_html)
        .into_iter()
        .partition(|a| a.is_inline || shown.shows(a.content_id.as_deref()))
}

fn attachment_row(i: usize, a: NewAttachment) -> EmlAttachment {
    let mime_type = a
        .mime_type
        .unwrap_or_else(|| "application/octet-stream".to_string());
    let display_name = a
        .filename
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("attachment")
        .to_string();
    let file_name = crate::paths::safe_attachment_name_for_mime(
        a.filename.as_deref(),
        Some(mime_type.as_str()),
        i as i64 + 1,
    );
    EmlAttachment {
        index: i,
        display_name,
        file_name,
        mime_type,
        size: a.size,
        size_text: crate::maintenance::format_bytes(a.size),
    }
}

fn message_date(parsed: &mail_parser::Message<'_>) -> String {
    parsed
        .date()
        .and_then(|d| chrono::DateTime::from_timestamp(d.to_timestamp(), 0))
        .map(|d| {
            let rfc3339 = d.to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
            crate::feed::full_local_date(Some(rfc3339.as_str()))
        })
        .unwrap_or_default()
}

/// Everything before the first blank line, whichever line ending it uses.
fn raw_header_block(raw: &[u8]) -> String {
    let crlf = raw.windows(4).position(|w| w == b"\r\n\r\n");
    let lf = raw.windows(2).position(|w| w == b"\n\n");
    let end = match (crlf, lf) {
        (Some(a), Some(b)) => a.min(b),
        (a, b) => a.or(b).unwrap_or(raw.len()),
    };
    String::from_utf8_lossy(&raw[..end]).into_owned()
}

fn addresses<'a, 'b>(list: Option<&'a mail_parser::Address<'b>>) -> Vec<&'a mail_parser::Addr<'b>> {
    match list {
        None => Vec::new(),
        Some(mail_parser::Address::List(addrs)) => addrs.iter().collect(),
        Some(mail_parser::Address::Group(groups)) => {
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

    const PLAIN: &[u8] = b"From: Jane Doe <jane@example.com>\r\n\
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

    #[test]
    fn renders_plain_eml_headers_body_and_attachments() {
        let m = render_eml_bytes(PLAIN, false).unwrap();
        assert_eq!(m.subject, "Quarterly numbers");
        assert_eq!(m.from_display, "Jane Doe <jane@example.com>");
        assert_eq!(m.to, "bob@example.org, carol@example.org");
        assert_eq!(m.cc, "cc@example.org");
        assert_eq!(m.message_id, "msg@example.com");
        assert!(!m.date.is_empty());
        assert!(m.body_text.contains("Hello Bob."));
        assert!(!m.is_html);
        assert_eq!(m.attachments.len(), 1);
        assert_eq!(m.attachments[0].index, 0);
        assert_eq!(m.attachments[0].display_name, "q3.pdf");
        assert_eq!(m.attachments[0].mime_type, "application/pdf");
        assert!(m.raw_headers.contains("Subject: Quarterly numbers"));
        assert!(!m.raw_headers.contains("Hello Bob."));
    }

    #[test]
    fn a_listed_attachment_can_be_taken_by_index() {
        let file = attachment_from_bytes(PLAIN, 0).unwrap();
        assert_eq!(file.file_name, "q3.pdf");
        assert_eq!(file.mime_type, "application/pdf");
        assert!(file.data.starts_with(b"%PDF-1.4"));
        assert!(matches!(
            attachment_from_bytes(PLAIN, 1),
            Err(StoreError::NotFound(_))
        ));
    }

    #[test]
    fn saves_an_attachment_from_a_file() {
        let dir = tempfile::tempdir().unwrap();
        let eml = dir.path().join("m.eml");
        std::fs::write(&eml, PLAIN).unwrap();
        let out = dir.path().join("out.pdf");
        save_attachment_from_file(&eml, 0, &out).unwrap();
        assert!(std::fs::read(&out).unwrap().starts_with(b"%PDF-1.4"));
        assert_eq!(
            render_eml_file(&eml, false).unwrap().subject,
            "Quarterly numbers"
        );
    }

    #[test]
    fn reading_refuses_what_is_not_a_regular_file() {
        let dir = tempfile::tempdir().unwrap();
        assert!(matches!(
            read_eml_file(dir.path()),
            Err(StoreError::InvalidInput(_))
        ));
        assert!(read_eml_file(&dir.path().join("missing.eml")).is_err());
    }

    #[test]
    fn missing_subject_reads_as_no_subject() {
        let m = render_eml_bytes(b"From: a@example.com\r\n\r\nbody\r\n", false).unwrap();
        assert_eq!(m.subject, "(no subject)");
    }

    #[test]
    fn header_block_ends_at_the_first_blank_line_of_either_kind() {
        let raw = b"Subject: lf\nFrom: a@example.com\n\nbody line\r\n\r\nmore";
        assert_eq!(raw_header_block(raw), "Subject: lf\nFrom: a@example.com");
        let raw = b"Subject: crlf\r\n\r\nbody\n\nmore";
        assert_eq!(raw_header_block(raw), "Subject: crlf");
        assert_eq!(raw_header_block(b"Subject: only"), "Subject: only");
    }

    #[test]
    fn group_addresses_are_flattened() {
        let raw = b"From: a@example.com\r\n\
To: Team: x@example.org, Y <y@example.org>;, z@example.net\r\n\
Bcc: hidden@example.org\r\n\
Subject: g\r\n\r\nbody\r\n";
        let m = render_eml_bytes(raw, false).unwrap();
        assert!(m.to.contains("x@example.org"));
        assert!(m.to.contains("Y <y@example.org>"));
        assert!(m.to.contains("z@example.net"));
        assert_eq!(m.bcc, "hidden@example.org");
    }

    #[test]
    fn sanitizes_html_blocks_remote_and_resolves_inline_cid() {
        // inline_cid_images checks the stored type, not image decoding, so
        // harmless bytes under a supported raster type are enough.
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
        assert!(m.attachments.is_empty());
    }

    #[test]
    fn rejects_oversized_eml() {
        let raw = vec![b'x'; MAX_EML_BYTES + 1];
        let err = render_eml_bytes(&raw, false).unwrap_err();
        assert!(err.to_string().contains("larger"));
    }
}
