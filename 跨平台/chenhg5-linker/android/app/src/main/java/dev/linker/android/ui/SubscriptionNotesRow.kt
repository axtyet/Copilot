package dev.linker.android.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.compose.LifecycleResumeEffect
import dev.linker.android.AppState
import dev.linker.android.R
import dev.linker.android.SubscriptionJob
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * "Tell me about problems", under the subscriptions: Linker's subscription
 * notifications switch (GET /v1/notifications). It shows on only while
 * Android lets Linker show them too, and opens that page when it does not.
 */
@Composable
fun SubscriptionNotesRow(state: AppState) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var on by remember { mutableStateOf<Boolean?>(null) }
    var allowed by remember { mutableStateOf(SubscriptionJob.canNotify(context)) }
    var saving by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { on = state.subscriptionNotes() }
    // Allowed or not in the system's settings meanwhile.
    LifecycleResumeEffect(Unit) {
        allowed = SubscriptionJob.canNotify(context)
        onPauseOrDispose {}
    }
    SubscriptionNotesSwitch(on == true && allowed, denied = on == true && !allowed, enabled = on != null && !saving) { want ->
        if (want && !allowed) SubscriptionJob.openSettings(context)
        if (want == on) return@SubscriptionNotesSwitch
        saving = true
        scope.launch {
            withContext(NonCancellable) {
                state.run { setSubscriptionNotes(want) }
                on = state.subscriptionNotes()
                saving = false
            }
        }
    }
}

@Composable
internal fun SubscriptionNotesSwitch(checked: Boolean, denied: Boolean, enabled: Boolean, onChange: (Boolean) -> Unit) = SwitchRow(
    stringResource(R.string.sub_notes),
    stringResource(if (denied) R.string.sub_notes_denied else R.string.sub_notes_hint),
    checked, onChange, enabled,
)
