package de.renier.mailclient.ui.common

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import de.renier.mailclient.MailNative
import de.renier.mailclient.R
import de.renier.mailclient.ui.state.MailState
import de.renier.mailclient.ui.state.isAlreadyRunning
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** CREATE_DOCUMENT with the type chosen per launch: (suggested name, MIME). */
class CreateTypedDocument : ActivityResultContract<Pair<String, String>, Uri?>() {
    override fun createIntent(context: Context, input: Pair<String, String>): Intent =
        Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = input.second
            putExtra(Intent.EXTRA_TITLE, input.first)
        }

    override fun parseResult(resultCode: Int, intent: Intent?): Uri? =
        if (resultCode == Activity.RESULT_OK) intent?.data else null
}

/** Write bytes to a SAF Uri; throws when the stream cannot be opened. */
fun writeBytes(context: Context, uri: Uri, bytes: ByteArray) {
    context.contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
        ?: throw IllegalStateException("cannot write")
}

private const val EXPORT_WAIT_MS = 120_000L

/** The three `.eml` export variants, matching `mailcore::export::ExportMode`. */
enum class EmlExportMode(val wire: String, val label: String, val icon: Int) {
    All("all", "Everything (all attachments)", R.drawable.ic_attach),
    InlineOnly("inline_only", "Inline images only", R.drawable.ic_image),
    None("none", "Without any attachments", R.drawable.ic_mail),
}

/**
 * Save one RFC822 message through the SAF picker, offering the three export
 * modes (everything, inline images only, without any attachments) in a compact
 * chooser dialog. Missing parts for the chosen mode download in the core's
 * queued "Export" job; `EmlExportMode.None` runs completely locally. `onSaved`
 * and `onFailed` run on the main thread.
 */
@Composable
fun rememberEmlSaver(
    state: MailState,
    onSaved: () -> Unit,
    onFailed: (String) -> Unit,
): (folderId: Long, uid: Int) -> Unit {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var pending by remember { mutableStateOf<ByteArray?>(null) }
    var choosingFor by remember { mutableStateOf<Pair<Long, Int>?>(null) }

    val picker = rememberLauncherForActivityResult(CreateTypedDocument()) { uri ->
        val bytes = pending
        pending = null
        if (uri != null && bytes != null) {
            scope.launch(Dispatchers.IO) {
                val res = runCatching { writeBytes(context, uri, bytes) }
                withContext(Dispatchers.Main) {
                    res.onSuccess { onSaved() }
                        .onFailure { onFailed(it.message ?: "Could not save the message") }
                }
            }
        }
    }

    fun runExport(folderId: Long, uid: Int, mode: EmlExportMode) {
        scope.launch {
            if (mode != EmlExportMode.None) {
                val key = "export:$folderId:$uid"
                val queue = {
                    MailNative.ensureInit(context)
                    MailNative.exportFetch(folderId, uid, mode.wire)
                }
                val done = try {
                    state.awaitFinished(key, EXPORT_WAIT_MS, queue)
                } catch (e: Exception) {
                    if (!e.isAlreadyRunning()) {
                        onFailed(e.message ?: "Could not export the message")
                        return@launch
                    }
                    // A tap while ours runs: wait for that job's finish instead.
                    state.awaitFinished(key, EXPORT_WAIT_MS) {}
                }
                if (done != null && !done.first) {
                    onFailed(done.second.ifEmpty { "Could not export the message" })
                    return@launch
                }
            }
            // A timed-out wait still tries: the assembly refuses while
            // required parts are missing.
            val exported = withContext(Dispatchers.IO) {
                runCatching {
                    MailNative.ensureInit(context)
                    MailNative.assembleEml(folderId, uid, mode.wire) to
                        MailNative.suggestedEmlName(folderId, uid)
                }
            }
            val (bytes, name) = exported.getOrElse {
                onFailed(it.message ?: "Could not export the message")
                return@launch
            }
            pending = bytes
            picker.launch(name to "message/rfc822")
        }
    }

    choosingFor?.let { (folderId, uid) ->
        AlertDialog(
            onDismissRequest = { choosingFor = null },
            title = { Text("Save as .eml") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    for (mode in EmlExportMode.entries) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    choosingFor = null
                                    runExport(folderId, uid, mode)
                                }
                                .padding(vertical = 12.dp, horizontal = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(
                                painterResource(mode.icon),
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(20.dp),
                            )
                            Text(mode.label, style = MaterialTheme.typography.bodyLarge)
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { choosingFor = null }) { Text("Cancel") }
            },
        )
    }

    return { folderId, uid ->
        choosingFor = folderId to uid
    }
}
