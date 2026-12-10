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
                Ok(document) => serde_json::json!({
                    "ok": true,
                    "document": document,
                }),
                Err(error) => serde_json::json!({
                    "ok": false,
                    "error": error.to_string(),
                }),
            };
            Ok(env.new_string(rendered.to_string())?)
        })
        .resolve::<ThrowRuntimeExAndDefault>()
}
