package dev.linker.android

import org.json.JSONArray
import org.json.JSONObject

// The parts of the daemon's API (internal/api, docs/api.md) the app shows.
// Parsed by hand with org.json: a few fields, no extra library.

data class Group(
    val name: String,
    val type: String, // select, url-test, fallback, load-balance, smart
    val members: List<String>,
    val selected: String,
    val now: String?,
    /** A load-balance group's strategy: round-robin or consistent-hashing. */
    val strategy: String? = null,
    /** Fallback members that are down, with the core's reason (English). */
    val unhealthy: Map<String, String> = emptyMap(),
    /** A smart group's member scores; null for other kinds. */
    val scores: Map<String, MemberScore>? = null,
    /** A smart group's latest move to another member. */
    val lastSwitch: GroupSwitch? = null,
) {
    companion object {
        fun parse(o: JSONObject) = Group(
            name = o.optString("name"),
            type = o.optString("type"),
            members = o.optJSONArray("members").strings(),
            selected = o.optString("selected"),
            now = o.optString("now").ifEmpty { null },
            strategy = o.optString("strategy").ifEmpty { null },
            unhealthy = o.optJSONObject("unhealthy")?.let { u -> u.keys().asSequence().associateWith { u.optString(it) } } ?: emptyMap(),
            scores = o.optJSONObject("scores")?.let { sc ->
                sc.keys().asSequence().associateWith { MemberScore.parse(sc.getJSONObject(it)) }
            },
            lastSwitch = o.optJSONObject("last_switch")?.let { GroupSwitch.parse(it) },
        )
    }
}

/** How a smart group rates a member (GET /v1/status, groups[].scores). */
data class MemberScore(
    val score: Int,
    /** The share of recent results that worked, as it is (not smoothed). */
    val successRate: Double,
    /** The average time of the results that worked; null when none did. */
    val latencyMs: Int?,
    val samples: Int,
    /** Too few recent results for successRate to mean much. */
    val few: Boolean,
    val down: Boolean,
    /** Why it is down: "failures" or "check". */
    val downReason: String?,
    /** Real connection failures in a row. */
    val failures: Int,
) {
    companion object {
        fun parse(o: JSONObject) = MemberScore(
            score = o.optInt("score"),
            successRate = o.optDouble("success_rate", 0.0),
            latencyMs = o.optInt("latency_ms").takeIf { it > 0 },
            samples = o.optInt("samples"),
            few = o.optBoolean("few"),
            down = o.optBoolean("down"),
            downReason = o.optString("down_reason").ifEmpty { null },
            failures = o.optInt("failures"),
        )
    }
}

/** A smart group's move from one member to another, and why (English). */
data class GroupSwitch(val from: String, val to: String, val reason: String, val failover: Boolean, val at: String) {
    companion object {
        fun parse(o: JSONObject) = GroupSwitch(
            o.optString("from"), o.optString("to"), o.optString("reason"), o.optBoolean("failover"), o.optString("at"),
        )
    }
}

data class Status(
    val version: String = "",
    val running: Boolean,
    val mode: String, // rule | global | direct
    val nodes: Int,
    val groups: List<Group>,
    val nicknames: Map<String, String>,
    val lastError: String?,
    /** The UI's accent colour Linker keeps (mist, sage, mint, clay, mono); null from an older Linker. */
    val accent: String? = null,
    /** Which known problem lastError is, for the person's language ([problemOf]). */
    val lastErrorCode: String = "",
    val lastErrorArgs: Map<String, String> = emptyMap(),
) {
    /**
     * The group a beginner's "line" choice controls: the first select group
     * that is not an app's own (simple.ts mainGroup).
     */
    val mainGroup: Group? get() = groups.firstOrNull { it.type == "select" && !it.name.startsWith(APP_GROUP) }

    /**
     * There are groups, but none to choose a line in: the main group was made
     * automatic. Adding an automatic group repairs it (simple.ts lostMainGroup).
     */
    val lostMainGroup: Boolean
        get() = mainGroup == null && groups.any { g -> !g.name.startsWith(APP_GROUP) && g.members.any { it != "DIRECT" && it != "REJECT" } }

    /** The main group's automatic member ("pick the fastest"), if any. */
    val autoMember: String?
        get() = mainGroup?.members?.firstOrNull { m -> groups.any { it.name == m && (it.type == "url-test" || it.type == "smart") } }

    /**
     * The Lines page offers to add an automatic group: the main group has
     * none, and has at least two lines to pick from (as on the desktop).
     */
    val canAddAuto: Boolean
        get() {
            val main = mainGroup ?: return false
            return autoMember == null && main.members.count { m -> m != "DIRECT" && m != "REJECT" && groups.none { it.name == m } } >= 2
        }

    private fun group(name: String) = groups.firstOrNull { it.name == name }

    /** The node traffic leaves from, following nested groups. */
    val exitNode: String?
        get() {
            val g = mainGroup ?: return null
            g.now?.takeIf { it.isNotEmpty() }?.let { return it }
            var cur = g.selected
            repeat(8) {
                val x = group(cur) ?: return cur.ifEmpty { null }
                cur = x.now?.takeIf { it.isNotEmpty() } ?: x.selected
            }
            return cur.ifEmpty { null }
        }

    /** What people see for a node: its nickname, else its name. */
    fun label(node: String) = nicknames[node] ?: node

    companion object {
        /** How Linker names the group it makes for one app. */
        private const val APP_GROUP = "App: "

        fun parse(o: JSONObject) = Status(
            version = o.optString("version"),
            running = o.optBoolean("running"),
            mode = o.optString("mode", "rule"),
            nodes = o.optInt("nodes"),
            groups = o.optJSONArray("groups").objects().map { Group.parse(it) },
            nicknames = o.optJSONObject("nicknames")?.let { n -> n.keys().asSequence().associateWith { n.optString(it) } } ?: emptyMap(),
            lastError = o.optString("last_error").ifEmpty { null },
            accent = o.optString("accent").ifEmpty { null },
            lastErrorCode = o.optString("last_error_code"),
            lastErrorArgs = parseArgs(o.optJSONObject("last_error_args")),
        )
    }
}

/** How updating one subscription went: its lines now, or why it failed. */
data class SubscriptionUpdate(
    val name: String,
    val nodes: Int,
    val error: String?,
    val errorCode: String = "",
    val errorArgs: Map<String, String> = emptyMap(),
)

fun parseUpdates(a: JSONArray?): List<SubscriptionUpdate> = a.objects().map {
    SubscriptionUpdate(
        name = it.optString("name"),
        nodes = it.optInt("nodes"),
        error = it.optString("error").ifEmpty { null },
        errorCode = it.optString("error_code"),
        errorArgs = parseArgs(it.optJSONObject("error_args")),
    )
}

/** The host of a subscription address, without www.: its default name; null without one. */
fun subscriptionName(url: String): String? =
    runCatching { java.net.URI(url.trim()).host }.getOrNull()?.ifEmpty { null }?.removePrefix("www.")

/** The named values of a reason or summary code. */
internal fun parseArgs(o: JSONObject?): Map<String, String> =
    o?.let { a -> a.keys().asSequence().associateWith { a.optString(it) } } ?: emptyMap()

data class Traffic(
    val upBps: Long,
    val downBps: Long,
    /** Bytes up and down since Linker started. */
    val upTotal: Long = 0,
    val downTotal: Long = 0,
    /** The last minute, a point a second, oldest first: up and down bytes. */
    val history: List<Pair<Long, Long>> = emptyList(),
) {
    companion object {
        fun parse(o: JSONObject) = Traffic(
            o.optLong("up_bps"), o.optLong("down_bps"), o.optLong("up_total"), o.optLong("down_total"),
            o.optJSONArray("history").objects().map { it.optLong("up") to it.optLong("down") },
        )
    }
}

/** A latency test result: ms, or an error (with its delay.* code). */
data class Delay(val ms: Int?, val error: String?, val code: String? = null)

fun parseDelays(o: JSONObject): Map<String, Delay> {
    val d = o.optJSONObject("delays") ?: return emptyMap()
    return d.keys().asSequence().associateWith { k ->
        val x = d.getJSONObject(k)
        Delay(if (x.has("ms")) x.optInt("ms") else null, x.optString("error").ifEmpty { null }, x.optString("error_code").ifEmpty { null })
    }
}

/**
 * A failed latency test for people, as the desktop words it
 * (web/src/errors.ts delayFailure): "Timed out", or "Not reachable" with the
 * cause. A failure Linker has no words for keeps the core's message in raw,
 * which the desktop shows in a tooltip.
 */
data class DelayFailure(val label: Int, val cause: Int? = null, val raw: String? = null)

fun delayFailure(d: Delay?): DelayFailure? {
    val error = d?.error ?: return null
    return when (d.code) {
        "delay.timeout" -> DelayFailure(R.string.quality_timeout)
        "delay.refused" -> DelayFailure(R.string.quality_down, R.string.delay_refused)
        "delay.dns" -> DelayFailure(R.string.quality_down, R.string.delay_dns)
        "delay.tls" -> DelayFailure(R.string.quality_down, R.string.delay_tls)
        "delay.closed" -> DelayFailure(R.string.quality_down, R.string.delay_closed)
        // Without the request it was: Head "https://…/generate_204": EOF.
        else -> DelayFailure(R.string.quality_down, raw = error.replace(Regex("^[A-Z][a-z]+ \"[^\"]*\": "), ""))
    }
}

/** Latency quality, with the desktop's thresholds (web/src/region.ts). */
enum class Quality { Great, Ok, Slow, Down, Unknown }

fun qualityOf(d: Delay?): Quality = when {
    d == null -> Quality.Unknown
    d.error != null -> Quality.Down
    d.ms == null -> Quality.Unknown
    d.ms < 200 -> Quality.Great
    d.ms < 500 -> Quality.Ok
    else -> Quality.Slow
}

internal fun JSONArray?.strings(): List<String> =
    if (this == null) emptyList() else List(length()) { optString(it) }

internal fun JSONArray?.objects(): List<JSONObject> =
    if (this == null) emptyList() else List(length()) { optJSONObject(it) }.filterNotNull()

/** A node's measured exit (GET /v1/regions). */
data class Exit(val country: String?, val city: String?)

fun parseRegions(o: JSONObject): Map<String, Exit> =
    o.keys().asSequence().associateWith { k ->
        val x = o.getJSONObject(k)
        Exit(x.optString("country").ifEmpty { null }, x.optString("city").ifEmpty { null })
    }

/** Where each node comes from (GET /v1/nodes): "profile" or "subscription:<name>". */
fun parseSources(o: JSONObject): Map<String, String> =
    o.optJSONArray("nodes").objects().associate { it.optString("name") to it.optString("source", "profile") }

/**
 * Each node's kind (GET /v1/nodes), as the desktop's member subtitle:
 * "vless · grpc · reality".
 */
fun parseNodeKinds(o: JSONObject): Map<String, String> =
    o.optJSONArray("nodes").objects().associate { n ->
        val parts = mutableListOf(n.optString("type"))
        n.optJSONObject("transport")?.optString("type")?.takeIf { it.isNotEmpty() }?.let { parts += it }
        if (n.optJSONObject("tls")?.has("reality") == true) parts += "reality"
        n.optString("name") to parts.filter { it.isNotEmpty() }.joinToString(" · ")
    }

/** One entry of the request history (GET /v1/requests). */
data class Request(
    val id: String,
    val host: String,
    val destIp: String?,
    val destPort: String?,
    val network: String,
    val process: String?,
    val app: String?,
    val rule: String,
    val chain: List<String>,
    val via: String?, // direct | proxy | reject
    val upload: Long,
    val download: Long,
    val start: String,
    val end: String?,
    val active: Boolean,
    val error: String?,
    val errorCode: String?,
    /** The site host belongs to (example.com of www.example.com); null for an address. */
    val site: String? = null,
    /** What put the rule in force, when it is not one of the person's own: a temporary rule, a module, an override. */
    val layer: String? = null,
) {
    /** host:port, as people read an address. */
    val target: String get() = if (destPort.isNullOrEmpty()) host else "$host:$destPort"

    /** The line it went out on: the end of the chain, or null when direct. */
    val line: String? get() = chain.lastOrNull()?.takeIf { it != "DIRECT" && via != "direct" }

    /** The Android package it came from, when Linker knows it. */
    val pkg: String? get() = packageOf(process, app)

    /** Whether the person's own choice for its app decided, which goes before a site's own rule. */
    val byApp: Boolean get() = layer == null && rule.startsWith("PROCESS-")

    /** The app By app counts it under ([RequestApp.key]). */
    val appKey: String get() = app ?: process ?: ""
}

/** One app's share of the requests (GET /v1/requests/apps); [key] is "" when the app is unknown. */
data class RequestApp(
    val app: String?,
    val process: String?,
    val active: Int,
    val requests: Int,
    val upBps: Long,
    val downBps: Long,
    val bytes: Long,
) {
    /** What the daemon sums by: see [Request.appKey]. */
    val key: String get() = app ?: process ?: ""

    val pkg: String? get() = packageOf(process, app)
}

fun parseRequestApps(o: JSONObject): List<RequestApp> = o.optJSONArray("apps").objects().map {
    RequestApp(
        app = it.optString("app").ifEmpty { null },
        process = it.optString("process").ifEmpty { null },
        active = it.optInt("active"),
        requests = it.optInt("requests"),
        upBps = it.optLong("up_bps"),
        downBps = it.optLong("down_bps"),
        bytes = it.optLong("upload") + it.optLong("download"),
    )
}

private fun packageOf(process: String?, app: String?): String? =
    listOfNotNull(process, app).firstOrNull { it.contains('.') && !it.contains('/') }

fun parseRequests(o: JSONObject): List<Request> = o.optJSONArray("requests").objects().map {
    Request(
        id = it.optString("id"),
        host = it.optString("host").ifEmpty { it.optString("dest_ip") },
        destIp = it.optString("dest_ip").ifEmpty { null },
        destPort = it.optString("dest_port").ifEmpty { null },
        network = it.optString("network"),
        process = it.optString("process").ifEmpty { null },
        app = it.optString("app").ifEmpty { null },
        rule = it.optString("rule"),
        chain = it.optJSONArray("chain").strings(),
        via = it.optString("via").ifEmpty { null },
        upload = it.optLong("upload"),
        download = it.optLong("download"),
        start = it.optString("start"),
        end = it.optString("end").ifEmpty { null },
        active = it.optBoolean("active"),
        error = it.optString("error").ifEmpty { null },
        errorCode = it.optString("error_code").ifEmpty { null },
        site = it.optString("site").ifEmpty { null },
        layer = it.optString("layer").ifEmpty { null },
    )
}

/** A subscription (GET /v1/subscriptions); the URL comes masked. */
data class Subscription(
    val name: String,
    val nodes: Int,
    val updatedAt: String?,
    val lastError: String?,
    val failures: Int,
    /** Which known problem lastError is, for the person's language ([problemOf]). */
    val lastErrorCode: String = "",
    val lastErrorArgs: Map<String, String> = emptyMap(),
    val plan: Plan? = null,
)

/**
 * A subscription's plan as its provider reports it: data and expiry. Total
 * 0 means no limit was given. The alert (expired, exhausted, expiring, low)
 * is Linker's, so every app warns at the same point.
 */
data class Plan(
    val used: Long,
    val total: Long,
    val remaining: Long,
    /** The day it ends, "2026-12-31". */
    val expire: String?,
    val daysLeft: Int?,
    val alert: String,
) {
    /** 0 to 1. */
    val share: Float get() = if (total > 0) (used.toDouble() / total).coerceIn(0.0, 1.0).toFloat() else 0f
    val ended get() = alert == "expired" || alert == "exhausted"
}

/** Null when the provider gave neither a limit nor an expiry. */
fun parsePlan(o: JSONObject?): Plan? = o?.let {
    Plan(
        used = it.optLong("used"),
        total = it.optLong("total"),
        remaining = it.optLong("remaining"),
        expire = it.optString("expire").take(10).ifEmpty { null },
        daysLeft = if (it.isNull("days_left")) null else it.optInt("days_left"),
        alert = it.optString("alert"),
    )
}?.takeIf { it.total > 0 || it.expire != null }

/** Data as plans are sold and the desktop shows it, in powers of 1024: "100 GB". */
fun planBytes(n: Long): String {
    var v = n.toDouble()
    var i = 0
    val units = listOf("B", "KB", "MB", "GB", "TB", "PB")
    while (v >= 1024 && i < units.lastIndex) {
        v /= 1024
        i++
    }
    return "${java.text.DecimalFormat("0.#").format(v)} ${units[i]}"
}

fun parseSubscriptions(a: JSONArray): List<Subscription> = a.objects().map {
    Subscription(
        name = it.optString("name"),
        nodes = it.optInt("nodes"),
        updatedAt = it.optString("updated_at").ifEmpty { null },
        lastError = it.optString("last_error").ifEmpty { null },
        lastErrorCode = it.optString("last_error_code"),
        lastErrorArgs = parseArgs(it.optJSONObject("last_error_args")),
        failures = it.optInt("failures"),
        plan = parsePlan(it.optJSONObject("usage")),
    )
}

/** What "Paste links" holds: a subscription address rather than lines. */
fun looksLikeSubscription(text: String): Boolean {
    val t = text.trim()
    return !t.contains('\n') && (t.startsWith("https://") || t.startsWith("http://"))
}

/** The per-app VPN (the profile's android section): off, include or exclude, and the apps. */
data class PerApp(val mode: String, val apps: List<String>) {
    companion object {
        val Off = PerApp("off", emptyList())

        /** From GET /v1/settings, whose "android" is absent when not set. */
        fun fromSettings(o: JSONObject): PerApp {
            val a = o.optJSONObject("android") ?: return Off
            return PerApp(a.optString("per_app").ifEmpty { "off" }, a.optJSONArray("apps").strings())
        }
    }
}

/**
 * Whether a newer version of the app is out (GET /v1/update). [off]: this
 * build does not look (a store updates it, or it is a development build).
 */
data class Update(
    val off: Boolean,
    val latest: String,
    val newer: Boolean,
    val url: String,
    val checked: Boolean,
    val failed: Boolean,
    val errorKind: String,
    val reminders: Boolean,
) {
    /** The version to offer, or null. */
    val offer: String? get() = latest.takeIf { !off && newer && it.isNotEmpty() && url.startsWith("https://github.com/") }

    companion object {
        fun parse(o: JSONObject) = Update(
            off = o.optString("disabled").isNotEmpty(),
            latest = o.optString("latest"),
            newer = o.optBoolean("newer"),
            url = o.optString("url"),
            checked = o.optString("checked_at").let { it.isNotEmpty() && !it.startsWith("0001-") },
            failed = o.optString("error").isNotEmpty(),
            errorKind = o.optString("error_kind"),
            reminders = o.optBoolean("reminders"),
        )
    }
}
