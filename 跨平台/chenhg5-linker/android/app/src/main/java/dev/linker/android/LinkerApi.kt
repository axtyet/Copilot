package dev.linker.android

import dev.linker.linkerkit.Manager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * The daemon's HTTP API (docs/api.md), called in process through
 * Manager.call: no port, nothing other apps can reach.
 */
class LinkerApi(private val manager: Manager) {
    /** The answer's bytes, or an ApiException. */
    private suspend fun sendBytes(method: String, path: String, body: JSONObject?): ByteArray =
        withContext(Dispatchers.IO) {
            val r = manager.call(method, path, body?.toString()?.toByteArray())
            if (r.status !in 200..299) throw apiError(r.status.toInt(), String(r.body))
            r.body
        }

    /** The answer's text ("" for none), or an ApiException. */
    private suspend fun send(method: String, path: String, body: JSONObject?): String = String(sendBytes(method, path, body))

    /** The problem report as a zip, with no secret in it. */
    suspend fun report(): ByteArray = sendBytes("GET", "/v1/diagnostics?format=zip", null)

    private suspend fun call(method: String, path: String, body: JSONObject? = null): JSONObject =
        send(method, path, body).let { if (it.isEmpty()) JSONObject() else JSONObject(it) }

    /** A call answered with a list: the subscriptions and how their updates went. */
    private suspend fun callArray(method: String, path: String, body: JSONObject? = null): JSONArray =
        send(method, path, body).let { if (it.isEmpty()) JSONArray() else JSONArray(it) }

    suspend fun status(): Status = Status.parse(call("GET", "/v1/status"))

    /** Any call, for screens that read the answer themselves (the AI assistant). */
    suspend fun raw(method: String, path: String, body: JSONObject? = null): JSONObject = call(method, path, body)

    suspend fun traffic(): Traffic = Traffic.parse(call("GET", "/v1/traffic"))

    suspend fun delays(): Map<String, Delay> = parseDelays(call("GET", "/v1/delays"))

    suspend fun start() = call("POST", "/v1/core/start", JSONObject())

    suspend fun stop() = call("POST", "/v1/core/stop")

    suspend fun setMode(mode: String) = call("POST", "/v1/mode", JSONObject().put("mode", mode))

    suspend fun select(group: String, member: String) =
        call("POST", "/v1/groups/select", JSONObject().put("group", group).put("member", member))

    /** Adds a group that picks the fastest line to the main group, without choosing it. */
    suspend fun addAutoGroup(name: String) = call("POST", "/v1/groups/add-auto", JSONObject().put("name", name))

    suspend fun regions(): Map<String, Exit> = parseRegions(call("GET", "/v1/regions"))

    /** GET /v1/nodes, for where nodes come from and their kinds (parseSources, parseNodeKinds). */
    suspend fun nodes(): JSONObject = call("GET", "/v1/nodes")

    private fun requestQuery(state: String?, q: String?) = buildList {
        state?.let { add("state=$it") }
        q?.takeIf { it.isNotBlank() }?.let { add("q=" + java.net.URLEncoder.encode(it, "UTF-8")) }
    }

    /**
     * The request history, newest first; state is active, closed or failed.
     * [app]: only that app's ([Request.appKey], "" for the unknown ones),
     * out of the whole history. The daemon's own filter matches parts of a
     * name, so it is applied here.
     */
    suspend fun requests(state: String? = null, q: String? = null, app: String? = null): List<Request> {
        val limit = if (app == null) 200 else 1000 // 1000: everything
        val all = parseRequests(call("GET", "/v1/requests?" + (requestQuery(state, q) + "limit=$limit").joinToString("&")))
        return if (app == null) all else all.filter { it.appKey == app }
    }

    /** The same requests summed by app; sort is speed or total. */
    suspend fun requestApps(state: String?, q: String?, sort: String): List<RequestApp> =
        parseRequestApps(call("GET", "/v1/requests/apps?" + (requestQuery(state, q) + "sort=$sort").joinToString("&")))

    /** Closes one connection, or every connection when id is null. */
    suspend fun closeConnection(id: String?) =
        call("POST", "/v1/connections/close", if (id != null) JSONObject().put("id", id) else JSONObject().put("all", true))

    suspend fun subscriptions(): List<Subscription> = parseSubscriptions(callArray("GET", "/v1/subscriptions"))

    /**
     * Adds and fetches a subscription. Its lines join [group] (the main
     * one), and it updates every 12 hours, as on the desktop and iOS; the
     * daemon picks one of its lines when the group had none.
     */
    suspend fun addSubscription(name: String, url: String, group: String) =
        call(
            "POST", "/v1/subscriptions/add",
            JSONObject().put("name", name).put("url", url).put("group", group).put("interval", "12h").put("update", true),
        )

    /** Updates the named subscriptions, or all of them; how each went. */
    suspend fun updateSubscriptions(names: List<String>? = null): List<SubscriptionUpdate> =
        parseUpdates(callArray("POST", "/v1/subscriptions/update", JSONObject().apply { names?.let { put("names", JSONArray(it)) } }))

    suspend fun removeSubscription(name: String) =
        call("POST", "/v1/subscriptions/remove", JSONObject().put("names", JSONArray(listOf(name))))

    /**
     * Restores a recovery point, for an Undo: only while the profile is still
     * at [revision] (else a conflict). False when it cannot be applied now.
     */
    suspend fun restore(backupId: String, revision: String?): Boolean {
        val preview = call("POST", "/v1/profile/restore/preview", JSONObject().put("backup_id", backupId).apply { revision?.let { put("expect_revision", it) } })
        if (!preview.optBoolean("can_apply")) return false
        call("POST", "/v1/profile/restore", JSONObject().put("preview_id", preview.optString("preview_id")))
        return true
    }

    /** Imports share links, base64 or Clash YAML lines; returns how many were added. */
    suspend fun importNodes(text: String): Int =
        call("POST", "/v1/nodes/import", JSONObject().put("text", text)).optJSONArray("imported")?.length() ?: 0

    suspend fun perApp(): PerApp = PerApp.fromSettings(call("GET", "/v1/settings"))

    /** Replaces the per-app VPN (PATCH /v1/settings changes only it). */
    suspend fun setPerApp(p: PerApp) =
        call("PATCH", "/v1/settings", JSONObject().put("android", JSONObject().put("per_app", p.mode).put("apps", JSONArray(p.apps))))

    /** Apps seen online, by package (GET /v1/apps), with their route choice. */
    suspend fun apps(): List<SeenApp> = parseApps(call("GET", "/v1/apps"))

    /**
     * How one app's traffic goes (POST /v1/apps/route): follow, auto,
     * direct, a country code or node:<name>. The app is its package; one
     * not seen yet is routed by it all the same.
     */
    suspend fun routeApp(pkg: String, via: String) =
        call("POST", "/v1/apps/route", JSONObject().put("name", pkg).put("matches", JSONArray(listOf(pkg))).put("via", via))

    /** How a site goes now: its own rule and a temporary one. */
    suspend fun siteRoute(site: String): SiteRoute = siteRoute(site, call("GET", "/v1/sites"), call("GET", "/v1/temporary"))

    /**
     * How a site goes from now on (POST /v1/sites/route): off, proxy, auto,
     * direct, reject, a country code or node:<name>; for good or for a
     * while. A choice for good also ends a temporary one, which would go
     * before it.
     */
    suspend fun routeSite(site: String, via: String, lasting: RouteDuration) {
        val body = JSONObject().put("domain", site).put("via", via)
        lasting.limit()?.let { (key, value) -> body.put(key, value) }
        call("POST", "/v1/sites/route", body)
        if (lasting == RouteDuration.Always) siteRoute(site).temporary?.let { endTemporary(it.id) }
    }

    suspend fun endTemporary(id: String) = call("POST", "/v1/temporary/remove", JSONObject().put("id", id))

    /** Lets a temporary rule last an hour longer. */
    suspend fun extendTemporary(rule: TempRoute) =
        call("POST", "/v1/temporary/extend", JSONObject().put("id", rule.id).put("until", rule.expires.plusHours(1).toInstant().toString()))

    /** Data used per day and month (GET /v1/stats). */
    suspend fun usage(days: Int = 31): Usage = Usage.parse(call("GET", "/v1/stats?days=$days"))

    /** Data used over time by app or line (GET /v1/stats/series); range is today, 7d or 30d. */
    suspend fun usageSeries(by: String, range: String): UsageSeries =
        UsageSeries.parse(call("GET", "/v1/stats/series?by=$by&range=$range"))

    /** Sets the UI's accent colour, which Linker keeps (docs/appearance.md). */
    suspend fun setAccent(accent: String) =
        call("PATCH", "/v1/settings", JSONObject().put("accent", accent))

    /** Whether a newer version of the app is out (GET /v1/update); [check] asks GitHub now. */
    suspend fun update(check: Boolean = false): Update = Update.parse(call("GET", "/v1/update" + if (check) "?force=1" else ""))

    /** Whether Linker looks for new versions by itself. */
    suspend fun setUpdateReminders(on: Boolean) =
        call("PATCH", "/v1/settings", JSONObject().put("update_reminders", on))

    /** Whether Linker tells about subscriptions with a problem. */
    suspend fun subscriptionNotes(): Boolean =
        call("GET", "/v1/notifications").optJSONObject("settings")?.optBoolean("subscription") == true

    suspend fun setSubscriptionNotes(on: Boolean) =
        call("PATCH", "/v1/notifications", JSONObject().put("settings", JSONObject().put("subscription", on)))

    /** Tests latency of the named nodes (or a group's members). */
    suspend fun test(names: List<String>) =
        call("POST", "/v1/test", JSONObject().put("names", JSONArray(names)))

    /** The rules in match order. */
    suspend fun rules(): RuleList = parseRuleList(call("GET", "/v1/rules"))

    /** What a rule can be made of. */
    suspend fun ruleTypes(): RuleTypes = RuleTypes.parse(call("GET", "/v1/rules/types"))

    /** Whether a rule is valid, saving nothing; [index]: in place of that rule. */
    suspend fun checkRule(line: String, index: Int?): RuleCheck =
        RuleCheck.parse(call("POST", "/v1/rules/check", JSONObject().put("rule", line).also { o -> index?.let { o.put("index", it) } }))

    /** Adds a rule at the top (after the device rules) or before the final rule. */
    suspend fun addRule(line: String, top: Boolean) =
        call("POST", "/v1/rules/add", JSONObject().put("rule", line).put("position", if (top) 0 else -1))

    suspend fun updateRule(index: Int, line: String) =
        call("POST", "/v1/rules/update", JSONObject().put("index", index).put("rule", line))

    suspend fun moveRule(from: Int, to: Int) =
        call("POST", "/v1/rules/move", JSONObject().put("from", from).put("to", to))

    suspend fun removeRule(index: Int) = call("POST", "/v1/rules/remove", JSONObject().put("index", index))

    /** The subscription overrides in the order they apply (read only; never with secrets). */
    suspend fun overrides(): List<Override> = parseOverrides(call("GET", "/v1/overrides"))

    /** The modules in the order they apply (addresses masked). */
    suspend fun modules(): List<Module> = parseModules(call("GET", "/v1/modules"))

    /** Turns a module on or off. */
    suspend fun setModule(name: String, on: Boolean) =
        call("POST", if (on) "/v1/modules/enable" else "/v1/modules/disable", JSONObject().put("name", name))

    /** Tests latency of every member of a group. */
    suspend fun testGroup(group: String) =
        call("POST", "/v1/test", JSONObject().put("group", group))
}

/**
 * A failed call: {"code", "message", "suggestion", "retryable"} and, for a
 * known problem, "reason_code" and "reason_args".
 */
internal fun apiError(status: Int, text: String): ApiException {
    val json = runCatching { JSONObject(text) }.getOrDefault(JSONObject())
    return ApiException(
        json.optString("message", "HTTP $status"),
        json.optString("code"),
        json.optString("reason_code"),
        parseArgs(json.optJSONObject("reason_args")),
        json.optString("suggestion").ifEmpty { null },
    )
}

class ApiException(
    message: String,
    val code: String,
    val reasonCode: String = "",
    val reasonArgs: Map<String, String> = emptyMap(),
    /** What to do, in Linker's (English) words. */
    val suggestion: String? = null,
) : Exception(message)
