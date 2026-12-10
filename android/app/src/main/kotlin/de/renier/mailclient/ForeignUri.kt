package de.renier.mailclient

import android.content.Context
import android.net.Uri

/**
 * Whether a URI handed in by another app is safe for us to read on its
 * behalf: only content:// from another app. A file:// URI or one of our own
 * providers would let any app have us read our private files (the database,
 * the vault) — attached to a mail, or shown in the `.eml` viewer. Our own
 * providers always resolve; another app's may not (package visibility),
 * which is fine.
 */
object ForeignUri {
    fun isForeign(context: Context, uri: Uri): Boolean {
        if (uri.scheme != "content") return false
        val authority = uri.authority ?: return false
        val own = context.packageName
        if (authority == own || authority.startsWith("$own.")) return false
        val owner = runCatching { context.packageManager.resolveContentProvider(authority, 0)?.packageName }.getOrNull()
        return owner != own
    }
}
