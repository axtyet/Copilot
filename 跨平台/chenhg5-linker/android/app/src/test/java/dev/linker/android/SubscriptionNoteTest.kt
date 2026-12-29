package dev.linker.android

import org.junit.Assert.assertEquals
import org.junit.Test

class SubscriptionNoteTest {
    @Test
    fun parses() {
        assertEquals(emptyList<SubscriptionNote>(), SubscriptionNote.parse("[]"))
        assertEquals(
            listOf(SubscriptionNote("air", "Subscription expires soon", "air: the plan expires on 2027-01-02.")),
            SubscriptionNote.parse("""[{"subject":"air","title":"Subscription expires soon","body":"air: the plan expires on 2027-01-02."}]"""),
        )
    }
}
