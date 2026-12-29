package dev.linker.android

import org.json.JSONObject

// Changing rules, as the desktop's editor does (web/src/components/
// RuleEditor.tsx): simple rules in a form, the rest (AND, OR, NOT,
// sub-rules) as text.

/** A rule type the form offers: what its value is, an example, and whether it takes no-resolve. */
data class RuleType(val type: String, val kind: String, val example: String, val noResolve: Boolean)

/** GET /v1/rules/types: what a rule can be made of. */
data class RuleTypes(val types: List<RuleType>, val policies: List<String>, val ruleSets: List<String>) {
    companion object {
        fun parse(o: JSONObject) = RuleTypes(
            types = o.optJSONArray("types").objects().map {
                RuleType(it.optString("type"), it.optString("kind"), it.optString("example"), it.optBoolean("no_resolve"))
            },
            policies = o.optJSONArray("policies").strings(),
            ruleSets = o.optJSONArray("rule_sets").strings(),
        )
    }
}

/** POST /v1/rules/check: whether a rule is valid, else why not. */
data class RuleCheck(val ok: Boolean, val error: String?) {
    companion object {
        fun parse(o: JSONObject) = RuleCheck(
            o.optBoolean("ok"),
            listOf(o.optString("error"), o.optString("suggestion")).filter { it.isNotEmpty() }.joinToString("\n").ifEmpty { null },
        )
    }
}

/** What the form edits: "DOMAIN-SUFFIX,example.com,Proxy", or "MATCH,Proxy" for the final rule. */
data class RuleForm(val type: String, val value: String, val policy: String, val noResolve: Boolean = false) {
    val line: String
        get() = listOfNotNull(type, value.trim().ifEmpty { null }, policy, "no-resolve".takeIf { noResolve }).joinToString(",")
}

/** The form for a rule, or null for one it would not write back as it is (edited as text). */
fun ruleForm(r: Rule): RuleForm? {
    if (r.error != null || r.logical) return null
    val form = RuleForm(r.type, r.value.orEmpty(), r.policy, r.noResolve)
    fun plain(s: String) = s.replace(" ", "")
    return form.takeIf { plain(it.line).equals(plain(r.line), ignoreCase = true) }
}

// What a phone's rules are usually about, most used first. Any other type
// can be written as text.
private val FORM_TYPES = listOf(
    "DOMAIN-SUFFIX", "DOMAIN", "DOMAIN-KEYWORD", "IP-CIDR", "GEOSITE", "GEOIP", "RULE-SET", "DST-PORT", "IP-ASN", "NETWORK", "PROTOCOL",
)

/** The types the form offers, and the edited rule's own when it is another. Rule lists only when there are some. */
fun formTypes(all: RuleTypes, current: String?): List<RuleType> =
    (FORM_TYPES.filter { it != "RULE-SET" || all.ruleSets.isNotEmpty() } + listOfNotNull(current)).distinct()
        .mapNotNull { t -> all.types.firstOrNull { it.type == t } }

/**
 * Where a rule may move: device rules among themselves at the top, the
 * others below them, the final rule nowhere.
 */
fun ruleRange(rules: List<Rule>, index: Int): IntRange {
    if (rules.getOrNull(index)?.type == "MATCH") return index..index
    val devices = rules.takeWhile { it.source == "device" }.size
    val movable = rules.count { it.type != "MATCH" }
    return if (index < devices) 0 until devices else devices until movable
}
