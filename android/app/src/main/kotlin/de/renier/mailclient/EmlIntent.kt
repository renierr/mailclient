package de.renier.mailclient

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns

/** Recognise an `.eml` mail file from Android's share/view metadata. */
object EmlIntent {
    private val emlMimeTypes = setOf(
        "message/rfc822",
        "message/global",
        "application/eml",
        "application/rfc822",
        "application/x-eml",
        "text/eml",
        "text/rfc822",
    )

    fun isEml(context: Context, intent: Intent, uri: Uri): Boolean {
        val mime = intent.type?.substringBefore(';')?.trim()?.lowercase()
            ?: runCatching { context.contentResolver.getType(uri) }.getOrNull()?.substringBefore(';')?.trim()?.lowercase()
        if (mime in emlMimeTypes) return true
        return displayName(context, uri).endsWith(".eml", ignoreCase = true)
    }

    fun displayName(context: Context, uri: Uri): String {
        val queried = runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
        }.getOrNull()
        return (queried ?: uri.lastPathSegment ?: "").substringAfterLast('/').trim()
    }
}
