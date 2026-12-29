package de.renier.mailclient.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import de.renier.mailclient.AppLock
import de.renier.mailclient.MailNative
import de.renier.mailclient.ui.lock.LockCover
import de.renier.mailclient.ui.shell.MailShell
import de.renier.mailclient.ui.state.MailState
import de.renier.mailclient.ui.state.ReaderPrefs
import de.renier.mailclient.ui.theme.MailTheme

// Root: theme around the shell, an optional overlay page (the standalone
// `.eml` viewer, given the theme's darkness) above it, and the app-lock cover
// over both. While something covers the shell it stays composed (drafts
// survive); under the lock it is hidden from accessibility services and gets
// no hardware-key input.
@Composable
fun MailApp(
    openPayload: String?,
    onConsumeOpen: () -> Unit,
    overlay: (@Composable (dark: Boolean, prefs: ReaderPrefs) -> Unit)? = null,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val state = remember { MailState(context.applicationContext, scope) }
    val systemDark = isSystemInDarkTheme()
    val dark = remember(state.themeMode, systemDark) {
        runCatching { MailNative.isDarkTheme(state.themeMode, systemDark) }.getOrDefault(systemDark)
    }
    MailTheme(dark = dark) {
        val covered = AppLock.locked != false
        Box(modifier = Modifier.fillMaxSize()) {
            Surface(
                modifier = Modifier
                    .fillMaxSize()
                    .then(
                        if (covered) {
                            Modifier
                                .clearAndSetSemantics {}
                                .onPreviewKeyEvent { it.key != Key.Back }
                        } else {
                            Modifier
                        },
                    ),
            ) {
                MailShell(state = state, openPayload = openPayload, onConsumeOpen = onConsumeOpen)
            }
            overlay?.invoke(dark, state.readerPrefs)
            LockCover()
        }
    }
}
