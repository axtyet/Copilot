package dev.linker.android.ui

import android.content.Context
import dev.linker.android.ApiException
import dev.linker.android.AppState
import dev.linker.android.R
import dev.linker.android.Status
import dev.linker.android.linkerLang
import dev.linker.android.placeOf
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

// Changes that say what they did, with Undo, as on iOS (AppModel.choose and
// offerUndo) and the desktop.

/**
 * Chooses a member of a group: "Now using Japan", with Undo back to the one
 * before. Undo leaves the group alone when it has moved on since (another
 * choice, the tile, a widget).
 */
fun chooseLine(context: Context, scope: CoroutineScope, state: AppState, group: String, member: String) {
    val status = state.status ?: return
    val g = status.groups.firstOrNull { it.name == group } ?: return
    val before = g.selected
    if (before == member) return
    scope.launch {
        state.run { select(group, member) } ?: return@launch
        val text = context.getString(R.string.loc_switched, spokenName(context, state, status, member))
        if (before.isEmpty() || before !in g.members) {
            Toasts.ok(text)
            return@launch
        }
        Toasts.ok(text, context.getString(R.string.undo) to {
            scope.launch {
                state.refresh()
                if (state.status?.groups?.firstOrNull { it.name == group }?.selected != member) {
                    Toasts.ok(context.getString(R.string.loc_undo_stale))
                } else if (state.run { select(group, before) } != null) {
                    Toasts.ok(context.getString(R.string.loc_undone, spokenName(context, state, status, before)))
                }
            }
        })
    }
}

/** A member as people know it: Automatic, where the line is, else its name. */
private fun spokenName(context: Context, state: AppState, status: Status, member: String): String {
    if (member == status.autoMember) return context.getString(R.string.home_auto)
    if (member == "DIRECT" || member == "REJECT" || status.groups.any { it.name == member }) return member
    val r = state.regions[member]
    val p = placeOf(member, linkerLang(), r?.country, r?.city)
    return if (p.code.isEmpty()) status.label(member) else p.place
}

/** Removes a subscription (asked first), with Undo from the recovery point Linker saved just before. */
fun removeSubscription(context: Context, scope: CoroutineScope, state: AppState, name: String) {
    scope.launch {
        val ch = state.run { removeSubscription(name) } ?: return@launch
        val text = context.getString(R.string.chg_sub_removed, name)
        val point = ch.optString("backup_id")
        if (point.isEmpty()) {
            Toasts.ok(text)
            return@launch
        }
        val revision = ch.optString("revision").ifEmpty { null }
        Toasts.ok(text, context.getString(R.string.undo) to {
            scope.launch {
                val back = state.run {
                    val undone = try {
                        restore(point, revision)
                    } catch (e: ApiException) {
                        // The profile changed after this: undoing would take that back too.
                        if (e.code != "conflict") throw e
                        throw ApiException(context.getString(R.string.phone_undo_changed), e.code)
                    }
                    if (!undone) throw ApiException(context.getString(R.string.phone_sub_undo_failed), "invalid")
                    true
                }
                if (back != null) Toasts.ok(context.getString(R.string.phone_sub_back, name))
            }
        })
    }
}
