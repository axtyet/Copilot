package dev.linker.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import dev.linker.android.AppState
import dev.linker.android.R
import dev.linker.android.Rule
import dev.linker.android.RuleCheck
import dev.linker.android.RuleForm
import dev.linker.android.RuleTypes
import dev.linker.android.formTypes
import dev.linker.android.ruleForm
import kotlinx.coroutines.delay

/** What can be done with a rule: edit it, move it by one (as far as [range] goes), remove it. The final rule can only be edited. */
@Composable
internal fun RuleActions(index: Int, r: Rule, range: IntRange, busy: Boolean, onEdit: () -> Unit, onMove: (Int) -> Unit, onRemove: () -> Unit) {
    Text("#${index + 1} · ${r.policy}", style = MaterialTheme.typography.bodyMedium, color = linkerColors.muted)
    val wide = Modifier.fillMaxWidth()
    GhostButton(stringResource(R.string.rules_edit_btn), onEdit, wide, enabled = !busy, large = true)
    if (r.type == "MATCH") return
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        GhostButton(stringResource(R.string.rules_up), { onMove(index - 1) }, Modifier.weight(1f), enabled = !busy && index > range.first, icon = R.drawable.lc_arrow_up, large = true)
        GhostButton(stringResource(R.string.rules_down), { onMove(index + 1) }, Modifier.weight(1f), enabled = !busy && index < range.last, icon = R.drawable.lc_arrow_down, large = true)
    }
    GhostButton(stringResource(R.string.rules_remove), onRemove, wide, enabled = !busy, icon = R.drawable.lc_trash_2, large = true, tone = linkerColors.bad)
}

/** Edits a rule, or writes a new one ([rule] null). Linker checks it as it is written; only a valid one can be saved. */
@Composable
internal fun RuleEditor(state: AppState, rule: Rule?, index: Int, busy: Boolean, onBack: () -> Unit, onSave: (line: String, top: Boolean) -> Unit) {
    var types by remember { mutableStateOf<RuleTypes?>(null) }
    LaunchedEffect(Unit) { types = state.ruleTypes() ?: RuleTypes(emptyList(), emptyList(), emptyList()) }
    BackHandler(onBack = onBack)
    val title = if (rule == null) stringResource(R.string.rules_new) else stringResource(R.string.rules_edit, (index + 1).toString())
    RuleEditorPage(title, rule, types, busy, onBack, { state.checkRule(it, rule?.let { index }) }, onSave)
}

/** The editor's page, apart from Linker: [check] says whether a line is valid. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun RuleEditorPage(
    title: String,
    rule: Rule?,
    types: RuleTypes?,
    busy: Boolean,
    onBack: () -> Unit,
    check: suspend (String) -> RuleCheck,
    onSave: (line: String, top: Boolean) -> Unit,
) {
    val start = remember { rule?.let { ruleForm(it) } }
    val final = rule?.type == "MATCH"
    var text by rememberSaveable { mutableStateOf(rule != null && start == null) }
    var written by rememberSaveable { mutableStateOf(rule?.line.orEmpty()) }
    var type by rememberSaveable { mutableStateOf(start?.type ?: "DOMAIN-SUFFIX") }
    var value by rememberSaveable { mutableStateOf(start?.value.orEmpty()) }
    var policy by rememberSaveable { mutableStateOf(start?.policy.orEmpty()) }
    var noResolve by rememberSaveable { mutableStateOf(start?.noResolve ?: false) }
    var top by rememberSaveable { mutableStateOf(true) }
    var picking by remember { mutableStateOf<String?>(null) }

    val offered = remember(types) { types?.let { formTypes(it, start?.type) }.orEmpty() }
    val info = offered.firstOrNull { it.type == type }
    val form = RuleForm(type, value, policy, noResolve && info?.noResolve == true)
    val line = if (text) written.trim() else form.line
    val complete = if (text) line.isNotEmpty() else policy.isNotEmpty() && (final || value.isNotBlank())

    // What Linker says about exactly this line.
    var checked by remember { mutableStateOf<Pair<String, RuleCheck>?>(null) }
    LaunchedEffect(line, complete) {
        if (!complete) return@LaunchedEffect
        delay(300)
        checked = line to check(line)
    }
    val result = checked?.takeIf { complete && it.first == line }?.second

    Column(Modifier.imePadding().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
        PageTitle(title, onBack)
        if (types == null) {
            Loading()
            return@Column
        }
        Column(Modifier.padding(horizontal = PageGutter, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            // A rule the form cannot write stays text.
            if (rule == null || start != null) {
                Segmented(
                    listOf(false to stringResource(R.string.rules_mode_form), true to stringResource(R.string.rules_mode_text)),
                    text,
                    { on ->
                        if (on && !text && complete) written = form.line
                        text = on
                    },
                    Modifier.fillMaxWidth(),
                )
            }
            if (text) {
                LinkerTextField(
                    written, { written = it.replace("\n", "") }, Modifier.fillMaxWidth(),
                    label = stringResource(R.string.rules_line), placeholder = "DOMAIN-SUFFIX,example.com,Proxy", singleLine = false,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                    textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                )
            } else {
                if (!final) {
                    SectionLabel(stringResource(R.string.rules_type))
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        offered.forEach { t -> FilterPill(t.type, t.type == type, { if (t.type != type) { type = t.type; value = "" } }) }
                    }
                    if (info?.kind == "ruleset") {
                        PickField(stringResource(R.string.rules_value), value) { picking = "value" }
                    } else {
                        LinkerTextField(
                            value, { value = it }, Modifier.fillMaxWidth(),
                            label = stringResource(R.string.rules_value), placeholder = info?.example,
                            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                        )
                    }
                }
                PickField(stringResource(if (final) R.string.rules_final_goes else R.string.rules_goes), policy) { picking = "policy" }
                if (info?.noResolve == true) {
                    LinkerCard(Modifier.fillMaxWidth()) {
                        SwitchRow("no-resolve", stringResource(R.string.rules_no_resolve_hint), noResolve, { noResolve = it })
                    }
                }
            }
            if (rule == null) {
                SectionLabel(stringResource(R.string.rules_where))
                LinkerCard(Modifier.fillMaxWidth()) {
                    ChoiceRow(stringResource(R.string.rules_where_top), top) { top = true }
                    RowDivider()
                    ChoiceRow(stringResource(R.string.rules_where_bottom), !top) { top = false }
                }
            }
            if (complete) {
                when {
                    result == null -> Text(stringResource(R.string.rules_checking), style = MaterialTheme.typography.bodySmall, color = linkerColors.muted)
                    result.ok -> Text(stringResource(R.string.rules_valid), style = MaterialTheme.typography.bodySmall, color = linkerColors.good)
                    else -> ErrorNote(result.error.orEmpty())
                }
            }
            PrimaryButton(
                stringResource(if (rule == null) R.string.rules_add_btn else R.string.rules_save),
                { onSave(line, top) }, Modifier.fillMaxWidth(), enabled = result?.ok == true && line != rule?.line, busy = busy, large = true,
            )
        }
    }
    when (picking) {
        "policy" -> PickSheet(stringResource(R.string.rules_goes), types?.policies.orEmpty(), policy, { picking = null }) { policy = it; picking = null }
        "value" -> PickSheet(stringResource(R.string.rules_value), types?.ruleSets.orEmpty(), value, { picking = null }) { value = it; picking = null }
    }
}

/** A field whose value is picked from a list. */
@Composable
private fun PickField(label: String, value: String, onClick: () -> Unit) {
    SectionLabel(label)
    LinkerCard(Modifier.fillMaxWidth()) { NavRow(value.ifEmpty { "—" }, onClick = onClick) }
}

@Composable
private fun ChoiceRow(text: String, chosen: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
        if (chosen) ChosenCheck()
    }
}

/** Picks one of [options], which can be every line a subscription has: a search when there are many. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PickSheet(title: String, options: List<String>, chosen: String, onDismiss: () -> Unit, onPick: (String) -> Unit) {
    var query by remember { mutableStateOf("") }
    val shown = remember(options, query) { options.filter { it.contains(query.trim(), ignoreCase = true) } }
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = linkerColors.panel,
        tonalElevation = 0.dp,
    ) {
        Text(title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
        if (options.size > 12) {
            LinkerTextField(query, { query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), placeholder = stringResource(R.string.pick_search))
        }
        LazyColumn(Modifier.imePadding().navigationBarsPadding(), contentPadding = PaddingValues(bottom = 24.dp)) {
            items(shown) { o -> ChoiceRow(o, o == chosen) { onPick(o) } }
        }
    }
}
