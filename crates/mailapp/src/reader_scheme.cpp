// In-memory URL scheme handler (`mcview://doc/<slot>/<gen>`) for QtWebEngine.
//
// `WebEngineView.loadHtml()` encodes the whole HTML document into a `data:`
// URL, which hits Chromium's 2 MiB URL cap as soon as an inline image is
// ~1.5 MiB (base64 expands by 4/3) — causing navigation to silently fail and
// leaving the previous message's body on screen. Streaming the UTF-8 document
// through a `QWebEngineUrlSchemeHandler` + `QBuffer` removes that limit
// completely, keeps everything in memory (zero temp files on disk), and keeps
// the exact same local-scheme security rules (`LocalScheme` without
// `LocalAccessAllowed` or `ContentSecurityPolicyIgnored`).

#include <QtCore/QBuffer>
#include <QtCore/QByteArray>
#include <QtCore/QStringList>
#include <QtCore/QUrl>
#include <QtWebEngineCore/QWebEngineUrlRequestJob>
#include <QtWebEngineCore/QWebEngineUrlScheme>
#include <QtWebEngineCore/QWebEngineUrlSchemeHandler>
#include <QtWebEngineQuick/QQuickWebEngineProfile>

#include <cstddef>
#include <cstdint>
#include <mutex>
#include <unordered_map>

namespace {

struct SlotDoc {
    uint64_t gen;
    QByteArray html;
};

std::mutex g_docs_mutex;
std::unordered_map<uint32_t, SlotDoc> g_docs;
uint64_t g_next_gen = 0;

class ReaderSchemeHandler final : public QWebEngineUrlSchemeHandler {
public:
    explicit ReaderSchemeHandler(QObject *parent = nullptr)
        : QWebEngineUrlSchemeHandler(parent) {}

    void requestStarted(QWebEngineUrlRequestJob *job) override {
        const QUrl url = job->requestUrl();
        if (url.host() != QStringLiteral("doc")) {
            job->fail(QWebEngineUrlRequestJob::UrlNotFound);
            return;
        }
        const QStringList parts = url.path().split(QLatin1Char('/'), Qt::SkipEmptyParts);
        if (parts.size() != 2) {
            job->fail(QWebEngineUrlRequestJob::UrlNotFound);
            return;
        }
        bool ok_slot = false;
        bool ok_gen = false;
        const uint32_t slot = parts[0].toUInt(&ok_slot);
        const uint64_t gen = parts[1].toULongLong(&ok_gen);
        if (!ok_slot || !ok_gen) {
            job->fail(QWebEngineUrlRequestJob::UrlNotFound);
            return;
        }

        QByteArray html;
        {
            std::lock_guard<std::mutex> lock(g_docs_mutex);
            const auto it = g_docs.find(slot);
            if (it == g_docs.end()) {
                job->fail(QWebEngineUrlRequestJob::UrlNotFound);
                return;
            }
            if (it->second.gen != gen) {
                job->fail(QWebEngineUrlRequestJob::RequestAborted);
                return;
            }
            html = it->second.html;
        }

        auto *buffer = new QBuffer(job);
        buffer->setData(html);
        buffer->open(QIODevice::ReadOnly);
        job->reply(QByteArrayLiteral("text/html;charset=utf-8"), buffer);
    }
};

} // namespace

extern "C" {

void mc_register_reader_scheme() {
    QWebEngineUrlScheme scheme(QByteArrayLiteral("mcview"));
    scheme.setSyntax(QWebEngineUrlScheme::Syntax::Host);
    // Treat as a local scheme so WebEngine's `localContentCanAccessRemoteUrls`
    // continues to gate remote images alongside our sanitizer and CSP, while
    // `file://` stays blocked (no `LocalAccessAllowed`) and CSP stays enforced.
    scheme.setFlags(QWebEngineUrlScheme::LocalScheme);
    QWebEngineUrlScheme::registerScheme(scheme);
}

void mc_install_reader_scheme() {
    QQuickWebEngineProfile *profile = QQuickWebEngineProfile::defaultProfile();
    if (profile == nullptr) {
        return;
    }
    const QByteArray name = QByteArrayLiteral("mcview");
    if (profile->urlSchemeHandler(name) != nullptr) {
        return;
    }
    auto *handler = new ReaderSchemeHandler(profile);
    profile->installUrlSchemeHandler(name, handler);
}

uint64_t mc_store_reader_doc(uint32_t slot, const char *utf8, size_t len) {
    mc_install_reader_scheme();
    QByteArray html(utf8, static_cast<qsizetype>(len));
    std::lock_guard<std::mutex> lock(g_docs_mutex);
    const uint64_t gen = ++g_next_gen;
    g_docs[slot] = SlotDoc{gen, std::move(html)};
    return gen;
}

void mc_clear_reader_doc(uint32_t slot) {
    std::lock_guard<std::mutex> lock(g_docs_mutex);
    g_docs.erase(slot);
}

} // extern "C"
