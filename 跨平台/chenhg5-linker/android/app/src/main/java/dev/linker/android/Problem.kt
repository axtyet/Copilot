package dev.linker.android

import android.annotation.SuppressLint
import android.content.Context

/** What went wrong, in the person's language, and what to do about it. */
data class Problem(val text: String, val hint: String? = null)

/**
 * The resource name of a reason code's text (reason.* in the desktop's
 * dictionaries, copied by android/scripts/strings-from-i18n.mjs):
 * "core.not_running" is reason_core_not_running. A refused subscription
 * address has its own text for the statuses that say why (Words.reason on
 * iOS and errors.ts on the desktop do the same).
 */
internal fun reasonRes(code: String, args: Map<String, String> = emptyMap()): String {
    val variant = if (code != "sub.http") "" else when (args["status"]) {
        "404" -> "_404"
        "401", "403" -> "_denied"
        else -> ""
    }
    return "reason_" + code.replace('.', '_') + variant
}

/**
 * The problem in the person's language when this app knows its reason code;
 * else Linker's own words and its suggestion, as they came.
 */
fun problemOf(context: Context, message: String, code: String, args: Map<String, String> = emptyMap(), suggestion: String? = null): Problem {
    if (code.isNotEmpty()) {
        namedText(context, reasonRes(code, args), args)?.let { text ->
            return Problem(text, namedText(context, reasonRes(code) + "_hint", args))
        }
    }
    return Problem(message, suggestion?.ifEmpty { null })
}

/** The same for a failed call to Linker. */
fun problemOf(context: Context, e: Throwable): Problem = when (e) {
    is ApiException -> problemOf(context, e.message.orEmpty(), e.reasonCode, e.reasonArgs, e.suggestion)
    else -> Problem(e.message ?: e.toString())
}

/**
 * A shared text by its resource name with its named values filled in (their
 * order goes with it, as name__args), or null when this app has no such
 * text or one of its values is missing.
 */
@SuppressLint("DiscouragedApi")
private fun namedText(context: Context, name: String, args: Map<String, String>): String? {
    val res = context.resources
    val id = res.getIdentifier(name, "string", context.packageName)
    if (id == 0) return null
    val order = res.getIdentifier(name + "__args", "string", context.packageName)
    if (order == 0) return context.getString(id)
    val values = context.getString(order).split(',').map { args[it] ?: return null }
    return context.getString(id, *values.toTypedArray())
}
