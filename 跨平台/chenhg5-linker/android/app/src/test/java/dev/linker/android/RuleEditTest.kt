package dev.linker.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class RuleEditTest {
    private fun rule(json: String) = Rule.parse(JSONObject(json))
    private val rules = parseRules(
        JSONObject(
            """{"rules":[
              {"type":"SRC-IP-CIDR","value":"192.168.1.5/32","policy":"DIRECT","line":"SRC-IP-CIDR,192.168.1.5/32,DIRECT","source":"device"},
              {"type":"SRC-IP-CIDR","value":"192.168.1.6/32","policy":"DIRECT","line":"SRC-IP-CIDR,192.168.1.6/32,DIRECT","source":"device"},
              {"type":"DOMAIN","value":"a.com","policy":"Proxy","line":"DOMAIN,a.com,Proxy"},
              {"type":"DOMAIN","value":"b.com","policy":"Proxy","line":"DOMAIN,b.com,Proxy"},
              {"type":"MATCH","policy":"Proxy","line":"MATCH,Proxy","source":"final"}]}""",
        ),
    )

    @Test
    fun formWritesTheRuleBack() {
        for (line in listOf(
            """{"type":"DOMAIN-SUFFIX","value":"google.com","policy":"Proxy","line":"DOMAIN-SUFFIX,google.com,Proxy"}""",
            """{"type":"IP-CIDR","value":"10.0.0.0/8","policy":"DIRECT","no_resolve":true,"line":"IP-CIDR,10.0.0.0/8,DIRECT,no-resolve"}""",
            """{"type":"MATCH","policy":"Proxy","line":"MATCH,Proxy"}""",
        )) {
            val r = rule(line)
            assertEquals(r.line, ruleForm(r)?.line)
        }
        // Spaces in the profile are not a reason to fall back to text.
        assertEquals("DOMAIN,a.com,My Group", ruleForm(rule("""{"type":"DOMAIN","value":"a.com","policy":"My Group","line":"DOMAIN, a.com, My Group"}"""))?.line)
        assertEquals("DOMAIN,a.com,Proxy", RuleForm("DOMAIN", " a.com ", "Proxy").line)
    }

    @Test
    fun whatTheFormCannotWriteStaysText() {
        assertNull(ruleForm(rule("""{"type":"AND","policy":"REJECT","line":"AND,((DOMAIN,a.com),(DST-PORT,443)),REJECT","conditions":[{},{}]}""")))
        assertNull(ruleForm(rule("""{"type":"BOGUS","line":"BOGUS,x","error":"unknown rule type"}""")))
        assertNull(ruleForm(rule("""{"type":"DOMAIN","value":"a.com","policy":"Proxy","line":"DOMAIN,a.com,Proxy,something-new"}""")))
    }

    @Test
    fun whereARuleMayMove() {
        assertEquals(0..1, ruleRange(rules, 0))
        assertEquals(0..1, ruleRange(rules, 1))
        assertEquals(2..3, ruleRange(rules, 2))
        assertEquals(4..4, ruleRange(rules, 4))
    }

    @Test
    fun typesOffered() {
        val all = RuleTypes.parse(
            JSONObject("""{"types":[{"type":"DOMAIN","kind":"domain"},{"type":"DOMAIN-SUFFIX","kind":"domain"},{"type":"RULE-SET","kind":"ruleset"},{"type":"PROCESS-NAME","kind":"process"}],"policies":["DIRECT"],"rule_sets":[]}"""),
        )
        assertEquals(listOf("DOMAIN-SUFFIX", "DOMAIN"), formTypes(all, null).map { it.type })
        assertEquals(listOf("DOMAIN-SUFFIX", "DOMAIN", "PROCESS-NAME"), formTypes(all, "PROCESS-NAME").map { it.type })
        assertEquals(listOf("DOMAIN-SUFFIX", "DOMAIN", "RULE-SET"), formTypes(all.copy(ruleSets = listOf("ads")), null).map { it.type })
    }

    @Test
    fun checks() {
        assertNull(RuleCheck.parse(JSONObject("""{"ok":true}""")).error)
        assertEquals("unknown policy\nadd it first", RuleCheck.parse(JSONObject("""{"ok":false,"error":"unknown policy","suggestion":"add it first"}""")).error)
    }
}
