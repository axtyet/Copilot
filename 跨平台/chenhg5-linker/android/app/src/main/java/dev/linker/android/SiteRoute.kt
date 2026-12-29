package dev.linker.android

import org.json.JSONObject
import java.time.Duration
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit

// Where one site goes, chosen in a request's details (the desktop's
// web/src/pages/Requests.tsx and components/Duration.tsx).

/** How long the choice lasts: for good, or for a while (a temporary rule, which ends by itself). */
enum class RouteDuration {
    Always, Hour, FourHours, Tonight;

    /** What the API takes: "for", or "until", or nothing for good. */
    fun limit(now: ZonedDateTime = ZonedDateTime.now()): Pair<String, String>? = when (this) {
        Always -> null
        Hour -> "for" to "1h"
        FourHours -> "for" to "4h"
        Tonight -> "until" to tonight(now).toInstant().toString()
    }

    companion object {
        /** 23:59 today on this phone. */
        fun tonight(now: ZonedDateTime): ZonedDateTime = now.withHour(23).withMinute(59).truncatedTo(ChronoUnit.MINUTES)

        /** Without Tonight when too little of it is left (a temporary rule lasts a minute at least). */
        fun choices(now: ZonedDateTime = ZonedDateTime.now(ZoneId.systemDefault())): List<RouteDuration> =
            entries.filter { it != Tonight || Duration.between(now, tonight(now)) >= Duration.ofMinutes(2) }
    }
}

/** A temporary rule for a site: the policy it goes through, and until when. */
data class TempRoute(val id: String, val via: String, val expires: OffsetDateTime)

/** How a site goes now. */
data class SiteRoute(
    /** Its own rule: off (none), proxy, auto, direct, reject, a country code, node:<name> or custom. */
    val route: String,
    val temporary: TempRoute?,
)

/** From GET /v1/sites and GET /v1/temporary. */
fun siteRoute(site: String, sites: JSONObject, temporary: JSONObject): SiteRoute {
    val own = sites.optJSONArray("sites").objects().filter { it.optString("domain") == site }
    val rule = own.firstOrNull { !it.optBoolean("exact") } ?: own.firstOrNull()
    val temp = temporary.optJSONArray("rules").objects().firstOrNull { it.optString("subject") == "site:$site" }?.let {
        runCatching { TempRoute(it.optString("id"), it.optString("via"), OffsetDateTime.parse(it.optString("expires"))) }.getOrNull()
    }
    return SiteRoute(rule?.optString("route")?.ifEmpty { null } ?: "off", temp)
}

/** The time left: minutes under an hour, then hours and minutes, then days and hours. */
data class TimeLeft(val days: Int, val hours: Int, val minutes: Int)

fun timeLeft(until: OffsetDateTime, now: OffsetDateTime = OffsetDateTime.now()): TimeLeft {
    val m = ((Duration.between(now, until).seconds + 30) / 60).coerceAtLeast(0).toInt()
    val h = m / 60
    return if (h < 48) TimeLeft(0, h, m % 60) else TimeLeft(h / 24, h % 24, 0)
}
