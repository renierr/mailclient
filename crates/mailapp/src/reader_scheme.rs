//! Rust bindings to the in-memory `mcview://` QtWebEngine URL scheme handler
//! (`reader_scheme.cpp`).
//!
//! Serving reader HTML documents over a custom scheme instead of
//! `WebEngineView.loadHtml()` avoids Chromium's 2 MiB `data:` URL limit, so
//! messages with large inline images render cleanly without writing mail
//! content to disk.

extern "C" {
    fn mc_register_reader_scheme();
    fn mc_install_reader_scheme();
    fn mc_store_reader_doc(slot: u32, utf8: *const u8, len: usize) -> u64;
    fn mc_clear_reader_doc(slot: u32);
}

/// Register the `mcview` URL scheme with QtWebEngine. Must be called before
/// `QGuiApplication` is constructed.
pub fn register() {
    // SAFETY: Qt C++ helper with no borrowed pointers; called once on startup.
    unsafe { mc_register_reader_scheme() };
}

/// Install the scheme handler on `QQuickWebEngineProfile::defaultProfile()`.
/// Must be called on the GUI thread after `QGuiApplication` is constructed.
pub fn install() {
    // SAFETY: Qt C++ helper called on the GUI thread.
    unsafe { mc_install_reader_scheme() };
}

/// Store `html` (UTF-8) in `slot` (replacing any previous document in that
/// slot) and return the `mcview://doc/<slot>/<gen>` URL for `WebEngineView`.
pub fn store_html(slot: u32, html: &str) -> String {
    // SAFETY: `html.as_ptr()` is valid for `html.len()` bytes during the call;
    // the C++ side copies it into a `QByteArray` before returning.
    let gen = unsafe { mc_store_reader_doc(slot, html.as_ptr(), html.len()) };
    format!("mcview://doc/{slot}/{gen}")
}

/// Drop the stored document for `slot` from memory.
pub fn clear(slot: u32) {
    // SAFETY: Mutex-guarded map erase in C++.
    unsafe { mc_clear_reader_doc(slot) };
}
