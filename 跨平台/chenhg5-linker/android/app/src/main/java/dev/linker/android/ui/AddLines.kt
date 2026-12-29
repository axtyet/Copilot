package dev.linker.android.ui

import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import dev.linker.android.AppState
import dev.linker.android.Problem
import dev.linker.android.R
import dev.linker.android.Scanned
import dev.linker.android.classifyScan
import dev.linker.android.looksLikeSubscription
import dev.linker.android.problemOf
import dev.linker.android.subscriptionName
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

// Adding lines, from Settings and from the first-run guide: a subscription
// address, pasted share links and configs (the desktop's import dialog),
// what was copied, or a scanned QR code.

/** Which way of adding lines is open. */
sealed interface AddLines {
    data class Sub(val url: String = "") : AddLines
    data object Paste : AddLines
    data object Scan : AddLines
}

/** The open dialog, if any; adding a subscription or lines says how it went. */
@Composable
fun AddLinesDialogs(state: AppState, open: AddLines?, onOpen: (AddLines?) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val current by rememberUpdatedState(open)
    when (open) {
        is AddLines.Sub -> AddSubscriptionDialog(
            state,
            scope,
            open.url,
            onDismiss = { onOpen(null) },
            // Added: this sheet closes, unless the person closed it meanwhile
            // and opened another one.
            onAdded = { if (current === open) onOpen(null) },
            // A share link scanned from the dialog is lines, not a subscription.
            onLines = { text -> onOpen(null); importLines(context, scope, state, text) },
        )
        AddLines.Paste -> PasteDialog(
            onDismiss = { onOpen(null) },
            onAsSubscription = { url -> onOpen(AddLines.Sub(url)) },
        ) { text ->
            onOpen(null)
            importLines(context, scope, state, text)
        }
        AddLines.Scan -> QrScannerDialog(onDismiss = { onOpen(null) }) { text ->
            when (val s = classifyScan(text)) {
                // Like a pasted address: a look at it first, and a name if they like.
                is Scanned.Subscription -> onOpen(AddLines.Sub(s.url))
                is Scanned.Lines -> { onOpen(null); importLines(context, scope, state, s.text) }
                Scanned.Unknown -> {
                    onOpen(null)
                    Toasts.fail(context.getString(R.string.scan_not_linker))
                }
            }
        }
        null -> {}
    }
}

/** Updates these subscriptions (all of them without names) and says how each went, as on iOS. */
fun updateSubscriptions(context: Context, scope: CoroutineScope, state: AppState, names: List<String>? = null) =
    scope.launch {
        val results = state.run { updateSubscriptions(names) } ?: return@launch
        val failed = results.filter { it.error != null }
        val lines = results.map { r ->
            val problem = r.error?.let { problemOf(context, it, r.errorCode, r.errorArgs) }
            if (problem != null) "${r.name}: ${problem.text}"
            else context.resources.getQuantityString(R.plurals.sub_nodes_result, r.nodes, r.nodes, r.name)
        }.joinToString("\n")
        if (failed.isEmpty()) {
            Toasts.ok(lines)
        } else {
            // What to do next, when it is the same for all that failed.
            Toasts.fail(lines, failed.map { problemOf(context, it.error.orEmpty(), it.errorCode, it.errorArgs).hint }.distinct().singleOrNull())
        }
    }

private fun importLines(context: Context, scope: CoroutineScope, state: AppState, text: String) {
    scope.launch {
        state.run { importNodes(text) }?.let { n ->
            Toasts.ok(context.resources.getQuantityString(R.plurals.imp_done, n, n))
        }
    }
}

/** The clipboard's text, or "" (Android shows that Linker read it). */
fun clipboardText(context: Context): String {
    val clip = context.getSystemService(ClipboardManager::class.java)?.primaryClip
    return clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty().trim()
}

/**
 * "Add what you copied": a subscription address opens the subscription
 * dialog with it; anything else is imported as lines.
 */
fun addFromClipboard(context: Context, scope: CoroutineScope, state: AppState, onOpen: (AddLines?) -> Unit) {
    val text = clipboardText(context)
    when {
        text.isEmpty() -> Toasts.fail(context.getString(R.string.onb_clip_empty))
        looksLikeSubscription(text) -> onOpen(AddLines.Sub(text))
        else -> importLines(context, scope, state, text)
    }
}

/**
 * A subscription's address and, if they like, a name (else its address's
 * host, as on iOS and the desktop). The sheet stays open while Linker reads
 * the subscription, and when that fails: the reason is in it, and what was
 * typed is still there. [scope] outlives the sheet, so closing it does not
 * stop the work; how it went is then a toast.
 */
@Composable
private fun AddSubscriptionDialog(
    state: AppState,
    scope: CoroutineScope,
    url0: String,
    onDismiss: () -> Unit,
    onAdded: () -> Unit,
    onLines: (String) -> Unit,
) {
    val context = LocalContext.current
    var adding by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf<Problem?>(null) }
    var name by remember { mutableStateOf("") }
    var url by remember { mutableStateOf(url0) }
    var scanning by remember { mutableStateOf(false) }
    LinkerSheet(
        onDismiss = onDismiss,
        title = stringResource(R.string.sub_add_title),
        action = stringResource(R.string.sub_add_update),
        onAction = {
            adding = true
            failed = null
            scope.launch {
                val address = url.trim()
                val named = name.trim().ifEmpty { subscriptionName(address) ?: context.getString(R.string.sub_default_name) }
                // Its lines join the main group (a new profile's "Proxy").
                val group = state.status?.mainGroup?.name ?: "Proxy"
                if (state.run { addSubscription(named, address, group) } != null) {
                    Toasts.ok(context.getString(R.string.sub_added, named))
                    onAdded()
                } else {
                    failed = state.error
                }
                adding = false
            }
        },
        actionEnabled = !adding && looksLikeSubscription(url),
        actionBusy = adding,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            LinkerTextField(name, { name = it }, label = stringResource(R.string.sub_name), placeholder = stringResource(R.string.sub_name_placeholder), modifier = Modifier.fillMaxWidth())
            Text(stringResource(R.string.sub_name_optional), style = MaterialTheme.typography.bodySmall, color = linkerColors.muted)
            // The address is a secret: never logged, masked by the daemon afterwards.
            LinkerTextField(
                url, { url = it },
                label = stringResource(R.string.sub_url),
                modifier = Modifier.fillMaxWidth(),
                trailingIcon = {
                    IconAction(stringResource(R.string.scan_qr), R.drawable.lc_scan_line, onClick = { scanning = true })
                },
            )
            failed?.let { ErrorNote(listOfNotNull(it.text, it.hint).joinToString("\n")) }
        }
    }
    if (scanning) {
        QrScannerDialog(onDismiss = { scanning = false }) { text ->
            scanning = false
            when (val s = classifyScan(text)) {
                is Scanned.Subscription -> url = s.url
                is Scanned.Lines -> onLines(s.text)
                Scanned.Unknown -> Toasts.fail(context.getString(R.string.scan_not_linker))
            }
        }
    }
}

@Composable
private fun PasteDialog(onDismiss: () -> Unit, onAsSubscription: (String) -> Unit, onImport: (String) -> Unit) {
    val context = LocalContext.current
    // Start from the clipboard when it holds text, as people usually copy first.
    var text by remember { mutableStateOf(clipboardText(context)) }
    val isSub = looksLikeSubscription(text)
    LinkerSheet(
        onDismiss = onDismiss,
        title = stringResource(R.string.imp_title),
        action = stringResource(if (isSub) R.string.imp_add_as_sub else R.string.imp_import),
        onAction = { if (isSub) onAsSubscription(text.trim()) else onImport(text) },
        actionEnabled = text.isNotBlank(),
    ) {
        val c = linkerColors
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(stringResource(R.string.imp_body), style = MaterialTheme.typography.bodySmall, color = c.muted)
            LinkerTextField(
                text, { text = it },
                singleLine = false,
                textStyle = MaterialTheme.typography.bodySmall.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace),
                modifier = Modifier.fillMaxWidth().heightIn(min = 120.dp, max = 260.dp),
            )
            if (isSub) {
                Text(stringResource(R.string.imp_looks_like_sub), style = MaterialTheme.typography.titleSmall)
                Text(stringResource(R.string.imp_looks_like_sub_hint), style = MaterialTheme.typography.bodySmall, color = c.muted)
            }
        }
    }
}

/** The ways to add lines, behind the Lines page's + (as on iOS). */
@Composable
fun AddLinesMenu(enabled: Boolean, onOpen: (AddLines) -> Unit) {
    AddMenu(
        stringResource(R.string.sub_add),
        listOf(
            MenuChoice(stringResource(R.string.add_subscription), icon = R.drawable.lc_rss) { onOpen(AddLines.Sub()) },
            MenuChoice(stringResource(R.string.paste_links), icon = R.drawable.lc_clipboard_paste) { onOpen(AddLines.Paste) },
            MenuChoice(stringResource(R.string.scan_qr), icon = R.drawable.lc_scan_line) { onOpen(AddLines.Scan) },
        ),
        enabled = enabled,
    )
}

/** The ways to add lines, as a row of buttons under the subscriptions. */
@Composable
fun AddLinesButtons(enabled: Boolean, onOpen: (AddLines) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        PrimaryButton(stringResource(R.string.add_subscription), { onOpen(AddLines.Sub()) }, Modifier.fillMaxWidth(), enabled = enabled, icon = R.drawable.lc_rss)
        androidx.compose.foundation.layout.Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            GhostButton(stringResource(R.string.paste_links), { onOpen(AddLines.Paste) }, Modifier.weight(1f), enabled = enabled, icon = R.drawable.lc_clipboard_paste)
            GhostButton(stringResource(R.string.scan_qr), { onOpen(AddLines.Scan) }, Modifier.weight(1f), enabled = enabled, icon = R.drawable.lc_scan_line)
        }
    }
}
