package dev.linker.android

import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.Instant

class ReportTest {
    @Test
    fun named() = assertEquals("linker-diagnostics-20261229-083000.zip", Report.fileName(Instant.parse("2026-12-29T08:30:00Z")))
}
