package de.renier.mailclient.ui.reader

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import de.renier.mailclient.MailNative
import de.renier.mailclient.R
import de.renier.mailclient.ui.common.copyToClipboard
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/** A standalone `.eml` file, rendered by `mailcore`; no mailbox account. */
@Composable
fun EmlViewerScreen(uri: Uri, onClose: () -> Unit) {
    val context = LocalContext.current
    var message by remember(uri) { mutableStateOf<JSONObject?>(null) }
    var error by remember(uri) { mutableStateOf<String?>(null) }
    var notice by remember(uri) { mutableStateOf<String?>(null) }
    var allowRemote by remember(uri) { mutableStateOf(false) }
    var fitBelow by remember(uri) { mutableIntStateOf(0) }
    var linkDialogUrl by remember(uri) { mutableStateOf<String?>(null) }

    LaunchedEffect(uri, allowRemote) {
        message = null
        error = null
        try {
            val result = withContext(Dispatchers.IO) {
                val bytes = readEmlBytes(context, uri)
                JSONObject(MailNative.renderEml(bytes, allowRemote))
            }
            if (result.optBoolean("ok")) {
                val doc = result.getJSONObject("document")
                message = doc
                fitBelow = if (doc.optBoolean("is_html")) {
                    runCatching { MailNative.readerFitBelow(doc.optString("body_html")).toInt() }.getOrDefault(0)
                } else {
                    0
                }
            } else {
                error = result.optString("error", "Could not render this EML file")
            }
        } catch (e: Exception) {
            error = e.message ?: "Could not read this EML file"
        }
    }

    val m = message
    val title = m?.optString("subject")?.ifEmpty { "(no subject)" } ?: "EML viewer"
    Scaffold(
        contentWindowInsets = androidx.compose.foundation.layout.WindowInsets(0),
        topBar = {
            Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    IconButton(onClick = onClose) {
                        Icon(painterResource(R.drawable.ic_close), "Close")
                    }
                    Text(
                        title,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f).padding(horizontal = 4.dp),
                    )
                    if (m?.optBoolean("has_remote_images") == true && !allowRemote) {
                        IconButton(onClick = { allowRemote = true }) {
                            Icon(painterResource(R.drawable.ic_image), "Show remote images")
                        }
                    }
                }
            }
        },
    ) { padding ->
        Box(modifier = Modifier.fillMaxSize().padding(padding)) {
            when {
                error != null -> EmlMessage("Could not open EML", error ?: "", onClose)
                m == null -> CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
                m.optBoolean("is_html") -> {
                    val scheme = MaterialTheme.colorScheme
                    val dark = isSystemInDarkTheme()
                    val page = remember(m, dark, scheme, allowRemote) {
                        pagePaint(
                            colored = m.optBoolean("html_colored"),
                            dark = dark,
                            keepOriginal = false,
                            theme = listOf(
                                scheme.surface.toArgb() and 0xFFFFFF,
                                scheme.onSurface.toArgb() and 0xFFFFFF,
                                scheme.primary.toArgb() and 0xFFFFFF,
                                scheme.onSurfaceVariant.toArgb() and 0xFFFFFF,
                                scheme.outlineVariant.toArgb() and 0xFFFFFF,
                            ),
                        )
                    }
                    MailWebView(
                        html = m.optString("body_html"),
                        page = page,
                        allowRemote = allowRemote,
                        textZoom = 100,
                        fitWidths = true,
                        fitBelow = fitBelow,
                        onTapUrl = { url -> if (linkSafe(url)) linkDialogUrl = url },
                        onLongPressUrl = { url -> linkDialogUrl = url },
                        header = { EmlHeader(m) },
                    )
                }
                else -> {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        EmlHeader(m)
                        SelectionContainer {
                            Text(
                                m.optString("body_text"),
                                style = MaterialTheme.typography.bodyMedium,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                }
            }
            val currentNotice = notice
            if (currentNotice != null) {
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    modifier = Modifier.align(Alignment.BottomCenter).padding(12.dp),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(currentNotice, modifier = Modifier.padding(12.dp))
                        TextButton(onClick = { notice = null }) { Text("Close") }
                    }
                }
            }
        }
    }

    val linkUrl = linkDialogUrl
    if (linkUrl != null) {
        EmlLinkDialog(
            url = linkUrl,
            onDismiss = { linkDialogUrl = null },
            onOpenError = { notice = it },
        )
    }
}

@Composable
private fun EmlHeader(m: JSONObject) {
    Column(
        modifier = Modifier.fillMaxWidth().padding(bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Text(
            m.optString("subject").ifEmpty { "(no subject)" },
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.fillMaxWidth(),
        )
        EmlField("From", m.optString("from_display").ifEmpty { m.optString("from") })
        EmlField("To", m.optString("to"))
        EmlField("Cc", m.optString("cc"))
        EmlField("Reply-To", m.optString("reply_to"))
        EmlField("Date", m.optString("date"))
        EmlField("Message-ID", m.optString("message_id"))

        val attachments = m.optJSONArray("attachments") ?: JSONArray()
        if (attachments.length() > 0) {
            Spacer(Modifier.height(4.dp))
            Text(
                if (attachments.length() == 1) "1 attachment inside" else "${attachments.length()} attachments inside",
                style = MaterialTheme.typography.titleSmall,
            )
            for (i in 0 until attachments.length()) {
                val a = attachments.optJSONObject(i) ?: continue
                val name = a.optString("display_name").ifEmpty { a.optString("file_name").ifEmpty { "attachment" } }
                val size = a.optString("size_text")
                Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Icon(painterResource(R.drawable.ic_attach), null, modifier = Modifier.size(16.dp))
                    Text(
                        if (size.isEmpty()) name else "$name · $size",
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.padding(start = 6.dp),
                    )
                }
            }
        }
        HorizontalDivider()
    }
}

@Composable
private fun EmlField(label: String, value: String) {
    if (value.isBlank()) return
    Column(modifier = Modifier.fillMaxWidth()) {
        Text(label, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value, style = MaterialTheme.typography.bodySmall, modifier = Modifier.fillMaxWidth())
    }
}

@Composable
private fun EmlMessage(title: String, detail: String, onClose: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Text(title, style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(8.dp))
        Text(detail, style = MaterialTheme.typography.bodyMedium)
        Spacer(Modifier.height(12.dp))
        TextButton(onClick = onClose) { Text("Close") }
    }
}

@Composable
private fun EmlLinkDialog(url: String, onDismiss: () -> Unit, onOpenError: (String) -> Unit) {
    val context = LocalContext.current
    val info = remember(url) { runCatching { JSONObject(MailNative.linkInfo(url)) }.getOrDefault(JSONObject()) }
    val safe = info.optBoolean("safe")
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Examine link") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                EmlPlainField("Address", url)
                EmlPlainField("Scheme", info.optString("scheme"))
                EmlPlainField("Domain", info.optString("host"))
                EmlPlainField("Path", info.optString("path"))
                if (!safe) Text("Link blocked", style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = {
            if (safe) {
                TextButton(onClick = {
                    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url.trim()))) }
                        .onFailure { onOpenError("Cannot open link") }
                    onDismiss()
                }) { Text("Open in browser") }
            }
        },
        dismissButton = {
            Row {
                TextButton(onClick = { copyToClipboard(context, "link", url); onDismiss() }) { Text("Copy") }
                TextButton(onClick = onDismiss) { Text("Close") }
            }
        },
    )
}

@Composable
private fun EmlPlainField(label: String, value: String) {
    Column {
        Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(
            value.ifEmpty { "—" },
            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

private fun linkSafe(url: String): Boolean =
    runCatching { JSONObject(MailNative.linkInfo(url)).optBoolean("safe") }.getOrDefault(false)

private fun readEmlBytes(context: Context, uri: Uri): ByteArray {
    val max = 25 * 1024 * 1024
    val out = ByteArrayOutputStream()
    val buffer = ByteArray(64 * 1024)
    val input = context.contentResolver.openInputStream(uri) ?: throw IllegalStateException("Cannot read this file")
    input.use {
        while (true) {
            val n = it.read(buffer)
            if (n < 0) break
            out.write(buffer, 0, n)
            if (out.size() > max) throw IllegalStateException("EML file is larger than 25 MB")
        }
    }
    return out.toByteArray()
}
// Links inside HTML are routed through MailWebView's own handler.
