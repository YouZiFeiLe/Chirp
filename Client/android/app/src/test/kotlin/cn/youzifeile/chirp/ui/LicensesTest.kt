package cn.youzifeile.chirp.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LicensesTest {
    @Test fun readerReflowsHardWrappedTextButKeepsListsAndLinksSeparate() {
        val line = "These terms apply to the library whenever a copy is redistributed"
        val link = "https://example.org/a/long/reference/to/an/individual/dependency"
        val input = "$line\nin binary form.\n\n- $line\nin source form.\n- Third condition.\n$link\nexample 1.0"
        assertEquals(
            "$line in binary form.\n\n- $line in source form.\n- Third condition.\n$link\nexample 1.0",
            readableLicenseText(input),
        )
    }

    @Test fun readerPreservesSectionNumbersAndUnicodeContent() {
        val first = "A SAMPLE NOTICE WHOSE ORIGINAL LINES WRAP AFTER SIXTY CHARACTERS"
        val second = "WITHOUT A PARAGRAPH BREAK."
        val input = "                 Notice — 版权\r\n$first\r\n$second\r\n2. Other terms"
        assertEquals("Notice — 版权\n$first $second\n2. Other terms", readableLicenseText(input))
        assertEquals("", readableLicenseText(""))
    }

    @Test fun paginatesLongNoticesOnLineBoundariesWithoutDroppingText() {
        assertTrue(paginateLicenseText("").isEmpty())
        val short = "Apache License 2.0\nCopyright example"
        assertEquals(listOf(short), paginateLicenseText(short, maxChars = 512))

        val lines = (1..120).joinToString("\n") { "dependency-$it — MIT OR Apache-2.0" }
        val pages = paginateLicenseText(lines, maxChars = 300)
        assertTrue(pages.size > 5)
        assertEquals(lines, pages.joinToString(""))
        pages.dropLast(1).forEach { page ->
            assertTrue(page.length <= 300)
            assertTrue(page.endsWith("\n"))
        }
    }

    @Test fun neverSplitsASurrogatePairAcrossPageBoundary() {
        val emoji = "\uD83D\uDD12" // lock emoji (surrogate pair)
        val repeated = emoji.repeat(180)
        val pages = paginateLicenseText(repeated, maxChars = 257)
        assertEquals(repeated, pages.joinToString(""))
        pages.forEach { page ->
            assertTrue(!Character.isHighSurrogate(page.last()))
            assertTrue(!Character.isLowSurrogate(page.first()))
        }
    }
}
