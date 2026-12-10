//! Standalone `.eml` rendering for the native Android reader.

use super::*;

use jni::objects::JByteArray;

/// `MailNative.renderEml(eml, allowRemote)`: sanitized standalone message
/// JSON. Returns `{ok, document}` or `{ok:false, error}`; no account,
/// folder, message id or database row is required.
#[unsafe(no_mangle)]
pub extern "system" fn Java_de_renier_mailclient_MailNative_renderEml<'caller>(
    mut unowned: EnvUnowned<'caller>,
    _class: JClass<'caller>,
    eml: JByteArray<'caller>,
    allow_remote: bool,
) -> JString<'caller> {
    unowned
        .with_env(|env| -> Result<JString<'caller>> {
            let raw = env.convert_byte_array(eml)?;
            let rendered = match mailcore::eml::render_eml_bytes(&raw, allow_remote) {
                Ok(document) => serde_json::json!({ "ok": true, "document": document }),
                Err(error) => serde_json::json!({ "ok": false, "error": error.to_string() }),
            };
            Ok(env.new_string(rendered.to_string())?)
        })
        .resolve::<ThrowRuntimeExAndDefault>()
}

/// `MailNative.emlAttachment(eml, index)`: the bytes of the listed
/// attachment at `index` (`attachments[].index` of `renderEml`). Throws when
/// there is no such attachment.
#[unsafe(no_mangle)]
pub extern "system" fn Java_de_renier_mailclient_MailNative_emlAttachment<'caller>(
    mut unowned: EnvUnowned<'caller>,
    _class: JClass<'caller>,
    eml: JByteArray<'caller>,
    index: i32,
) -> JByteArray<'caller> {
    unowned
        .with_env(|env| -> Result<JByteArray<'caller>> {
            let raw = env.convert_byte_array(eml)?;
            let index = usize::try_from(index)
                .map_err(|_| BridgeError("no such attachment".to_string()))?;
            let file = mailcore::eml::attachment_from_bytes(&raw, index)
                .map_err(|e| BridgeError(e.to_string()))?;
            Ok(env.byte_array_from_slice(&file.data)?)
        })
        .resolve::<ThrowRuntimeExAndDefault>()
}

/// `MailNative.emlMaxBytes()`: largest `.eml` the viewer accepts, so the
/// reader stops reading a stream there instead of keeping its own limit.
#[unsafe(no_mangle)]
pub extern "system" fn Java_de_renier_mailclient_MailNative_emlMaxBytes(
    _env: EnvUnowned<'_>,
    _class: JClass<'_>,
) -> i64 {
    mailcore::eml::MAX_EML_BYTES as i64
}
