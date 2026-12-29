package dev.linker.android.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.linker.android.AppLabels
import dev.linker.android.AppState
import dev.linker.android.R
import dev.linker.android.Request
import dev.linker.android.RequestApp
import dev.linker.android.RouteDuration
import dev.linker.android.SiteRoute
import dev.linker.android.TempRoute
import dev.linker.android.timeLeft
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.time.Duration
import java.time.OffsetDateTime

/** The translated reason of a failed connection (reason.conn.* on the desktop). */
fun reasonText(code: String?): Int? = when (code) {
    "conn.timeout" -> R.string.conn_timeout
    "conn.refused" -> R.string.conn_refused
    "conn.dns" -> R.string.conn_dns
    "conn.tls" -> R.string.conn_tls
    "conn.closed" -> R.string.conn_closed
    "conn.unreachable" -> R.string.conn_unreachable
    "conn.failed" -> R.string.conn_failed
    null -> null
    else -> R.string.conn_failed
}

/** A duration as people read it: 12s, 3m 5s, 2h 4m. */
fun shortDuration(d: Duration): String {
    val s = d.seconds.coerceAtLeast(0)
    return when {
        s < 60 -> "${s}s"
        s < 3600 -> "${s / 60}m ${s % 60}s"
        else -> "${s / 3600}h ${(s % 3600) / 60}m"
    }
}

/** Bytes as people read them. */
fun bytes(n: Long): String = when {
    n < 1000 -> "$n B"
    n < 1_000_000 -> "%.1f KB".format(n / 1000.0)
    n < 1_000_000_000 -> "%.1f MB".format(n / 1_000_000.0)
    else -> "%.2f GB".format(n / 1_000_000_000.0)
}

private fun durationOf(r: Request): Duration? = runCatching {
    val start = OffsetDateTime.parse(r.start)
    val end = r.end?.let { OffsetDateTime.parse(it) } ?: OffsetDateTime.now()
    Duration.between(start, end)
}.getOrNull()

/**
 * Requests: open and recent connections, which app, which rule and line,
 * and why one failed; or By app, how much each app uses. Desktop counterpart: web/src/pages/Requests.tsx.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RequestsScreen(state: AppState, labels: AppLabels, onBack: (() -> Unit)? = null) {
    val scope = rememberCoroutineScope()
    var filter by rememberSaveable { mutableStateOf("all") } // all | active | failed
    var view by rememberSaveable { mutableStateOf("list") } // list | apps
    var sort by rememberSaveable { mutableStateOf("speed") } // By app: speed | total
    // One app's requests, opened from By app ("" is the unknown ones).
    var app by rememberSaveable { mutableStateOf<String?>(null) }
    var query by rememberSaveable { mutableStateOf("") }
    var searching by rememberSaveable { mutableStateOf(false) }
    var list by remember { mutableStateOf<List<Request>?>(null) }
    var apps by remember { mutableStateOf<List<RequestApp>?>(null) }
    // Why the list could not be read, until it can; "Try again" reads it now.
    var failed by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableStateOf(0) }
    var refreshing by remember { mutableStateOf(false) }
    var open by remember { mutableStateOf<Request?>(null) }
    // The request whose site is being sent another way.
    var routing by remember { mutableStateOf<Request?>(null) }
    val running = state.status?.running == true

    // Another app's rows, or the whole list's, are not this one's.
    LaunchedEffect(app) { list = null }
    LaunchedEffect(view, sort, app, filter, query, attempt) {
        while (true) {
            val only = filter.takeIf { it != "all" }
            if (view == "apps") {
                state.requestApps(only, query, sort).onSuccess { apps = it; failed = null }.onFailure { failed = state.explain(it).text }
            } else {
                state.requests(only, query, app).onSuccess { list = it; failed = null }.onFailure { failed = state.explain(it).text }
            }
            refreshing = false
            delay(2000)
        }
    }

    val c = linkerColors
    // Pull down to read the requests again now.
    Refreshable(refreshing, { refreshing = true; attempt++ }) {
        LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    PageHeader(stringResource(R.string.nav_requests), subtitle = stringResource(R.string.req_subtitle), onBack = onBack) {
                        SearchButton(stringResource(R.string.req_filter)) { searching = true }
                        if (list.orEmpty().any { it.active }) {
                            LinkButton(stringResource(R.string.req_close_all), { scope.launch { state.act { closeConnection(null) } } })
                        }
                    }
                    Segmented(
                        listOf("list" to stringResource(R.string.req_view_list), "apps" to stringResource(R.string.req_view_apps)),
                        view,
                        { view = it; app = null },
                        Modifier.padding(horizontal = PageGutter),
                    )
                    Segmented(
                        listOf(
                            "all" to stringResource(R.string.all),
                            "active" to stringResource(R.string.req_active),
                            "failed" to stringResource(R.string.req_failed),
                        ),
                        filter,
                        { filter = it },
                        Modifier.padding(horizontal = PageGutter),
                    )
                    if (searching || query.isNotEmpty()) {
                        SearchField(query, { query = it }, stringResource(R.string.req_filter), onClose = { query = ""; searching = false }, Modifier.padding(horizontal = PageGutter))
                    }
                    val one = app
                    if (view == "apps") {
                        AppsSort(sort) { sort = it }
                    } else if (one != null) {
                        // Showing all goes back to By app, where it came from.
                        OneApp(one, list?.firstOrNull()?.pkg, labels) { app = null; view = "apps" }
                    }
                    Spacer(Modifier.size(2.dp))
                }
            }
            val byApp = view == "apps"
            val rows: List<Any>? = if (byApp) apps else list
            // Loading: one muted line; failed: the reason and Try again (the desktop's PageLoad).
            if (rows == null) {
                item {
                    val why = failed
                    if (why == null) {
                        Text(stringResource(R.string.page_loading), style = MaterialTheme.typography.bodyMedium, color = c.muted, modifier = Modifier.padding(horizontal = PageGutter + 4.dp, vertical = 8.dp))
                    } else {
                        LinkerCard(Modifier.fillMaxWidth().padding(horizontal = PageGutter)) {
                            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text(stringResource(R.string.page_load_failed, why), style = MaterialTheme.typography.bodyMedium)
                                GhostButton(stringResource(R.string.page_retry), { attempt++ })
                            }
                        }
                    }
                }
            }
            if (rows != null && rows.isEmpty()) {
                item {
                    val filtered = query.isNotBlank() || filter != "all"
                    EmptyState(
                        if (filtered) R.drawable.lc_search else R.drawable.lc_radio,
                        stringResource(if (filtered) R.string.req_no_match else R.string.req_empty),
                        Modifier.padding(horizontal = PageGutter, vertical = 4.dp),
                        body = if (filtered) null else stringResource(if (running) R.string.req_empty_on else R.string.req_empty_off),
                    )
                }
            }
            if (byApp) {
                val shown = apps.orEmpty()
                itemsIndexed(shown, key = { _, a -> "app:" + a.key }) { i, a ->
                    Column(Modifier.padding(horizontal = PageGutter).cardItem(i == 0, i == shown.lastIndex, c.panel, c.line)) {
                        RequestAppRow(a, labels) { app = a.key; view = "list" }
                        if (i != shown.lastIndex) RowDivider(64.dp)
                    }
                }
                return@LazyColumn
            }
            val shown = list.orEmpty()
            itemsIndexed(shown, key = { _, r -> r.id }) { i, r ->
                Column(Modifier.padding(horizontal = PageGutter).cardItem(i == 0, i == shown.lastIndex, c.panel, c.line)) {
                    // Swipe an open connection left to close it, as the details' button does.
                    SwipeRow(
                        end = if (r.active) SwipeAction(stringResource(R.string.req_close), R.drawable.lc_x, c.bad) {
                            scope.launch { state.act { closeConnection(r.id) } }
                        } else null,
                    ) {
                        RequestRow(r, labels) { open = r }
                    }
                    if (i != shown.lastIndex) RowDivider(64.dp)
                }
            }
        }
    }

    open?.let { r ->
        ModalBottomSheet(onDismissRequest = { open = null }, containerColor = c.panel, tonalElevation = 0.dp) {
            RequestDetails(r, labels, onRoute = { routing = r; open = null }) {
                scope.launch { state.act { closeConnection(r.id) } }
                open = null
            }
        }
    }
    routing?.let { r -> SiteRouteSheet(state, r, scope) { routing = null } }
}

@Composable
private fun AppIcon(pkg: String?, label: String, labels: AppLabels) {
    val px = with(LocalDensity.current) { 36.dp.roundToPx() }
    val icon = remember(pkg) { pkg?.let { labels.icon(it, px) } }
    if (icon != null) {
        Image(icon, contentDescription = null, modifier = Modifier.size(36.dp).clip(RoundedCornerShape(8.dp)))
    } else {
        Box(Modifier.size(36.dp).clip(RoundedCornerShape(8.dp)).background(linkerColors.wash(0.06f)), contentAlignment = Alignment.Center) {
            Text(label.take(1).uppercase(), style = MaterialTheme.typography.titleSmall, color = linkerColors.muted)
        }
    }
}

@Composable
private fun appName(r: Request, labels: AppLabels): String =
    r.pkg?.let { labels.label(it) } ?: r.app ?: r.process ?: stringResource(R.string.req_unknown_app)

/** What the figures are, and the order: by speed now or by data, as on the desktop. */
@Composable
private fun AppsSort(sort: String, onSort: (String) -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = PageGutter),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(stringResource(R.string.req_apps_note), style = MaterialTheme.typography.bodySmall, color = linkerColors.muted, modifier = Modifier.weight(1f).padding(start = 4.dp))
        FilterPill(stringResource(R.string.req_sort_speed), sort == "speed", { onSort("speed") })
        FilterPill(stringResource(R.string.req_sort_total), sort == "total", { onSort("total") })
    }
}

/** Whose requests the list shows, and the way back to all apps. */
@Composable
private fun OneApp(key: String, pkg: String?, labels: AppLabels, onAll: () -> Unit) {
    val name = labels.label(pkg ?: key) ?: key.ifEmpty { stringResource(R.string.req_unknown_app) }
    Row(Modifier.fillMaxWidth().padding(horizontal = PageGutter), verticalAlignment = Alignment.CenterVertically) {
        Text(name, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(start = 4.dp))
        LinkButton(stringResource(R.string.stats_show_all), onAll)
    }
}

/** One app: its open connections and requests, its speed now, and its data. */
@Composable
private fun RequestAppRow(a: RequestApp, labels: AppLabels, onClick: () -> Unit) {
    val name = a.pkg?.let { labels.label(it) } ?: a.key.ifEmpty { stringResource(R.string.req_unknown_app) }
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        AppIcon(a.pkg, name, labels)
        Column(Modifier.weight(1f)) {
            Text(name, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (a.active > 0) Box(Modifier.size(7.dp).clip(CircleShape).background(LocalTones.current.good))
                Text(
                    pluralStringResource(R.plurals.req_app_counts, a.requests, a.requests, a.active),
                    style = MaterialTheme.typography.bodySmall, color = linkerColors.muted, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Column(horizontalAlignment = Alignment.End) {
            Text(bytes(a.bytes), style = MaterialTheme.typography.bodySmall.merge(Numeric))
            if (a.upBps + a.downBps > 0) {
                Text("${bytes(a.upBps + a.downBps)}/s", style = MaterialTheme.typography.labelSmall.merge(Numeric), color = linkerColors.muted, maxLines = 1)
            }
        }
    }
}

@Composable
private fun RequestRow(r: Request, labels: AppLabels, onClick: () -> Unit) {
    val tones = LocalTones.current
    val app = appName(r, labels)
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        AppIcon(r.pkg, app, labels)
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (r.active) Box(Modifier.size(7.dp).clip(CircleShape).background(tones.good))
                Text(r.target, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text(
                "$app · ${r.line ?: stringResource(R.string.req_via_direct)}",
                style = MaterialTheme.typography.bodySmall, color = linkerColors.muted,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        val reason = reasonText(r.errorCode)
        if (reason != null) {
            Text(stringResource(reason), style = MaterialTheme.typography.bodySmall, color = tones.bad, maxLines = 2)
        } else {
            Text(bytes(r.upload + r.download), style = MaterialTheme.typography.bodySmall.merge(Numeric), color = linkerColors.muted)
        }
    }
}

@Composable
internal fun RequestDetails(r: Request, labels: AppLabels, onRoute: () -> Unit, onClose: () -> Unit) {
    val tones = LocalTones.current
    // The sheet can be taller than a small phone.
    Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 32.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(stringResource(R.string.req_details), style = MaterialTheme.typography.titleLarge)
        Detail(stringResource(R.string.req_target), listOfNotNull(r.target, r.destIp?.takeIf { it != r.host }).joinToString("\n"))
        Detail(stringResource(R.string.req_app), appName(r, labels))
        Detail(stringResource(R.string.req_rule), r.rule.ifEmpty { "—" })
        Detail(stringResource(R.string.home_line), if (r.line == null) stringResource(R.string.req_via_direct) else r.chain.joinToString(" → "))
        Detail(stringResource(R.string.req_traffic), "↑ ${bytes(r.upload)}  ↓ ${bytes(r.download)}")
        durationOf(r)?.let {
            Detail(stringResource(R.string.req_started), stringResource(if (r.active) R.string.req_open_for else R.string.req_closed_after, shortDuration(it)))
        }
        reasonText(r.errorCode)?.let { Detail(stringResource(R.string.req_error), stringResource(it), tones.bad) }
        // An address has no site to route.
        if (r.site != null) GhostButton(stringResource(R.string.req_route_site), onRoute, Modifier.fillMaxWidth(), icon = R.drawable.lc_globe)
        if (r.active) GhostButton(stringResource(R.string.req_close), onClose, Modifier.fillMaxWidth(), tone = tones.bad, icon = R.drawable.lc_x)
    }
}

/** Where a request's site goes from now on, for good or for a while; scope is the page's, which outlives the sheet. */
@Composable
private fun SiteRouteSheet(state: AppState, r: Request, scope: CoroutineScope, onDismiss: () -> Unit) {
    val site = r.site ?: return
    val context = LocalContext.current
    val haptic = rememberHaptic()
    val options = routeOptions(state)
    var now by remember(site) { mutableStateOf<SiteRoute?>(null) }
    var lasting by rememberSaveable(site) { mutableStateOf(RouteDuration.Always) }
    LaunchedEffect(site) {
        while (true) {
            state.siteRoute(site)?.let { now = it }
            delay(5000)
        }
    }
    val words = listOf("off", "proxy", "auto", "direct", "reject").associateWith { options.text(it) }
    RouteSheet(
        site,
        stringResource(R.string.route_goes),
        { SiteTile(site) },
        now?.route ?: "",
        options,
        onDismiss,
        site = true,
        top = {
            SiteRouteTop(
                now?.temporary, state.status?.mode, r.byApp, lasting, { lasting = it }, enabled = !state.busy,
                onExtend = { t -> scope.launch { state.act { extendTemporary(t) }; state.siteRoute(site)?.let { now = it } } },
                onEnd = { t -> scope.launch { state.act { endTemporary(t.id) }; state.siteRoute(site)?.let { now = it } } },
            )
        },
    ) { via, place ->
        // Default is the way back to the rules: there is no "for a while" to it.
        val time = if (via == "off") RouteDuration.Always else lasting
        haptic()
        onDismiss()
        scope.launch {
            if (state.run { routeSite(site, via, time) } != null) {
                Toasts.ok(context.getString(R.string.sites_set, site, place ?: words[via] ?: via))
            }
        }
    }
}

@Composable
internal fun SiteTile(site: String) {
    Box(Modifier.size(32.dp).clip(RoundedCornerShape(8.dp)).background(linkerColors.wash(0.06f)), contentAlignment = Alignment.Center) {
        Text(site.take(1).uppercase(), style = MaterialTheme.typography.titleSmall, color = linkerColors.muted)
    }
}

/** Above a site's choices: the temporary one in force, how long the next lasts, and what goes before it. */
@Composable
internal fun SiteRouteTop(
    temporary: TempRoute?,
    mode: String?,
    byApp: Boolean,
    lasting: RouteDuration,
    onLasting: (RouteDuration) -> Unit,
    enabled: Boolean,
    onExtend: (TempRoute) -> Unit,
    onEnd: (TempRoute) -> Unit,
) {
    val c = linkerColors
    Column(Modifier.padding(horizontal = 20.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        temporary?.let { t ->
            val via = when (t.via) {
                "DIRECT" -> stringResource(R.string.req_via_direct)
                "REJECT" -> stringResource(R.string.sites_r_reject)
                else -> t.via
            }
            val left = timeLeft(t.expires).let {
                when {
                    it.days > 0 -> stringResource(R.string.temp_days, it.days.toString(), it.hours.toString())
                    it.hours > 0 -> stringResource(R.string.temp_hours, it.hours.toString(), it.minutes.toString())
                    else -> stringResource(R.string.temp_minutes, it.minutes.toString())
                }
            }
            Column(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(c.wash(0.05f)).padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text("$via · ${stringResource(R.string.temp_left, left)}", style = MaterialTheme.typography.bodyMedium)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    GhostButton(stringResource(R.string.temp_extend), { onExtend(t) }, enabled = enabled)
                    GhostButton(stringResource(R.string.temp_remove), { onEnd(t) }, enabled = enabled)
                }
            }
        }
        Row(Modifier.horizontalScroll(rememberScrollState()).selectableGroup(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (d in RouteDuration.choices()) {
                val label = when (d) {
                    RouteDuration.Always -> R.string.dur_always
                    RouteDuration.Hour -> R.string.dur_1h
                    RouteDuration.FourHours -> R.string.dur_4h
                    RouteDuration.Tonight -> R.string.dur_tonight
                }
                FilterPill(stringResource(label), d == lasting, { onLasting(d) })
            }
        }
        val hint = when {
            mode == "global" -> R.string.sites_mode_global
            mode == "direct" -> R.string.sites_mode_direct
            byApp && lasting == RouteDuration.Always -> R.string.req_app_first
            lasting != RouteDuration.Always -> R.string.dur_temp_hint
            else -> null
        }
        hint?.let { Text(stringResource(it), style = MaterialTheme.typography.bodySmall, color = c.muted) }
    }
}

@Composable
private fun Detail(label: String, value: String, color: androidx.compose.ui.graphics.Color = MaterialTheme.colorScheme.onSurface) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        SectionLabel(label)
        Text(value, style = MaterialTheme.typography.bodyLarge, color = color)
    }
}
