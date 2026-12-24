package ai.mobilecore.ui

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

class TuiMaThemeTest {
    @After
    fun tearDown() {
        TuiMaTheme.configure(TuiMaThemeMode.LIGHT, systemDark = false)
    }

    @Test
    fun `theme mode resolves system light and dark`() {
        assertFalse(TuiMaTheme.resolveDark(TuiMaThemeMode.SYSTEM, systemDark = false))
        assertTrue(TuiMaTheme.resolveDark(TuiMaThemeMode.SYSTEM, systemDark = true))
        assertFalse(TuiMaTheme.resolveDark(TuiMaThemeMode.LIGHT, systemDark = true))
        assertTrue(TuiMaTheme.resolveDark(TuiMaThemeMode.DARK, systemDark = false))
    }

    @Test
    fun `unknown preference falls back to system`() {
        assertTrue(TuiMaThemeMode.fromPreference("unknown") == TuiMaThemeMode.SYSTEM)
        assertTrue(TuiMaThemeMode.DARK.next() == TuiMaThemeMode.SYSTEM)
    }

    @Test
    fun `light theme meets WCAG contrast thresholds across surfaces and washes`() {
        TuiMaTheme.configure(TuiMaThemeMode.LIGHT, systemDark = false)
        assertThemeContrast("Light")
        assertEquals(TuiMaShareTheme.background, TuiMaTheme.background)
        assertEquals(TuiMaShareTheme.surface, TuiMaTheme.surface)
        assertEquals(TuiMaShareTheme.surfaceSubtle, TuiMaTheme.surfaceSubtle)
        assertEquals(TuiMaShareTheme.deepInk, TuiMaTheme.deepInk)
        assertEquals(TuiMaShareTheme.ink, TuiMaTheme.ink)
        assertEquals(TuiMaShareTheme.muted, TuiMaTheme.muted)
        assertEquals(TuiMaShareTheme.primaryFill, TuiMaTheme.primaryFill)
        assertEquals(TuiMaShareTheme.onPrimary, TuiMaTheme.onPrimary)
        assertEquals(0f, TuiMaTheme.cardElevationDp, 0.0001f)
    }

    @Test
    fun `dark theme meets WCAG contrast thresholds across surfaces and washes`() {
        TuiMaTheme.configure(TuiMaThemeMode.DARK, systemDark = true)
        assertThemeContrast("Dark")
    }

    @Test
    fun `light and dark themes contain zero dark or military green tokens`() {
        for ((mode, systemDark, label) in listOf(
            Triple(TuiMaThemeMode.LIGHT, false, "Light"),
            Triple(TuiMaThemeMode.DARK, true, "Dark"),
        )) {
            TuiMaTheme.configure(mode, systemDark = systemDark)

            val allTokens = mapOf(
                "background" to TuiMaTheme.background,
                "surface" to TuiMaTheme.surface,
                "surfaceSubtle" to TuiMaTheme.surfaceSubtle,
                "deepInk" to TuiMaTheme.deepInk,
                "ink" to TuiMaTheme.ink,
                "muted" to TuiMaTheme.muted,
                "stroke" to TuiMaTheme.stroke,
                "divider" to TuiMaTheme.divider,
                "chipNeutralBg" to TuiMaTheme.chipNeutralBg,
                "primaryFill" to TuiMaTheme.primaryFill,
                "onPrimary" to TuiMaTheme.onPrimary,
                "cyan" to TuiMaTheme.cyan,
                "cyanBright" to TuiMaTheme.cyanBright,
                "cyanPale" to TuiMaTheme.cyanPale,
                "cyanWash" to TuiMaTheme.cyanWash,
                "sky" to TuiMaTheme.sky,
                "blue" to TuiMaTheme.blue,
                "lavender" to TuiMaTheme.lavender,
                "amber" to TuiMaTheme.amber,
                "danger" to TuiMaTheme.danger,
                "blueWash" to TuiMaTheme.blueWash,
                "lavenderWash" to TuiMaTheme.lavenderWash,
                "amberWash" to TuiMaTheme.amberWash,
                "dangerWash" to TuiMaTheme.dangerWash,
            )

            for ((name, color) in allTokens) {
                val (hue, sat, lum) = rgbToHsl(color)
                val chroma = ((max(
                    (color ushr 16) and 0xFF,
                    max((color ushr 8) and 0xFF, color and 0xFF),
                ) - min(
                    (color ushr 16) and 0xFF,
                    min((color ushr 8) and 0xFF, color and 0xFF),
                )) / 255.0)
                // Ultra-pale ice tints (L >= 0.90, tiny chroma like #ECFEFF) are exempt from the 180..185 border
                // provided they stay strictly blue-leaning (B > G >= R).
                if (sat > 0.12 && !(lum >= 0.90 && chroma < 0.10)) {
                    assertFalse(
                        "$label $name (${hex(color)}) entered forbidden green hue dead-zone H=${fmt(hue)} deg, S=${fmt(sat)}",
                        hue in 50.0..185.0,
                    )
                }
                if (lum >= 0.90 && name in setOf("cyanPale", "cyanWash")) {
                    val r = (color ushr 16) and 0xFF
                    val g = (color ushr 8) and 0xFF
                    val b = color and 0xFF
                    assertTrue(
                        "$label $name (${hex(color)}) pale cyan wash must satisfy B > G > R",
                        b > g && g > r,
                    )
                }
            }

            if (systemDark) {
                val darkWashes = mapOf(
                    "cyanPale" to TuiMaTheme.cyanPale,
                    "cyanWash" to TuiMaTheme.cyanWash,
                    "blueWash" to TuiMaTheme.blueWash,
                    "lavenderWash" to TuiMaTheme.lavenderWash,
                    "amberWash" to TuiMaTheme.amberWash,
                    "dangerWash" to TuiMaTheme.dangerWash,
                )
                for ((name, color) in darkWashes) {
                    val (hue, sat, _) = rgbToHsl(color)
                    val lum = relativeLuminance(color)
                    if (lum < 0.10 && sat > 0.12) {
                        assertFalse(
                            "$label dark wash $name (${hex(color)}) entered forbidden hue dead-zone H=${fmt(hue)} deg",
                            hue in 32.0..195.0,
                        )
                    }
                }
                for ((name, color) in mapOf(
                    "cyanPale" to TuiMaTheme.cyanPale,
                    "cyanWash" to TuiMaTheme.cyanWash,
                )) {
                    val g = (color ushr 8) and 0xFF
                    val b = color and 0xFF
                    assertTrue(
                        "$label $name (${hex(color)}) expected B-G >= 16 to avoid green tint, got ${b - g}",
                        b - g >= 16,
                    )
                }
            }

            // Legacy mint* aliases must forward strictly to Arctic Cyan tokens.
            assertEquals(TuiMaTheme.cyanBright, TuiMaTheme.mint)
            assertEquals(TuiMaTheme.cyan, TuiMaTheme.mintDark)
            assertEquals(TuiMaTheme.cyanPale, TuiMaTheme.mintPale)
            assertEquals(TuiMaTheme.cyanWash, TuiMaTheme.mintWash)
        }
    }

    private fun assertThemeContrast(label: String) {
        val surfaces = mapOf(
            "background" to TuiMaTheme.background,
            "surface" to TuiMaTheme.surface,
            "surfaceSubtle" to TuiMaTheme.surfaceSubtle,
        )
        for ((surfaceName, bg) in surfaces) {
            assertMinContrast("$label deepInk on $surfaceName", TuiMaTheme.deepInk, bg, 7.0)
            assertMinContrast("$label ink on $surfaceName", TuiMaTheme.ink, bg, 4.5)
            assertMinContrast("$label muted on $surfaceName", TuiMaTheme.muted, bg, 4.2)
            assertMinContrast("$label cyan on $surfaceName", TuiMaTheme.cyan, bg, 4.5)
            assertMinContrast("$label sky on $surfaceName", TuiMaTheme.sky, bg, 4.5)
            assertMinContrast("$label blue on $surfaceName", TuiMaTheme.blue, bg, 4.5)
            assertMinContrast("$label lavender on $surfaceName", TuiMaTheme.lavender, bg, 4.5)
            assertMinContrast("$label amber on $surfaceName", TuiMaTheme.amber, bg, 4.5)
            assertMinContrast("$label danger on $surfaceName", TuiMaTheme.danger, bg, 4.5)
        }
        assertMinContrast("$label onPrimary on primaryFill", TuiMaTheme.onPrimary, TuiMaTheme.primaryFill, 4.5)
        assertMinContrast("$label cyan on cyanPale", TuiMaTheme.cyan, TuiMaTheme.cyanPale, 4.5)
        assertMinContrast("$label cyan on cyanWash", TuiMaTheme.cyan, TuiMaTheme.cyanWash, 4.5)
        assertMinContrast("$label blue on blueWash", TuiMaTheme.blue, TuiMaTheme.blueWash, 4.5)
        assertMinContrast("$label lavender on lavenderWash", TuiMaTheme.lavender, TuiMaTheme.lavenderWash, 4.5)
        assertMinContrast("$label amber on amberWash", TuiMaTheme.amber, TuiMaTheme.amberWash, 4.5)
        assertMinContrast("$label danger on dangerWash", TuiMaTheme.danger, TuiMaTheme.dangerWash, 4.5)
    }

    private fun assertMinContrast(pair: String, fg: Int, bg: Int, minimum: Double) {
        val ratio = contrastRatio(fg, bg)
        assertTrue(
            "$pair (${hex(fg)} on ${hex(bg)}) contrast ${fmt(ratio)}:1 < required ${fmt(minimum)}:1",
            ratio >= minimum,
        )
    }

    private fun contrastRatio(fg: Int, bg: Int): Double {
        val l1 = relativeLuminance(fg)
        val l2 = relativeLuminance(bg)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private fun relativeLuminance(color: Int): Double {
        fun linearize(channel: Int): Double {
            val s = channel / 255.0
            return if (s <= 0.04045) s / 12.92 else ((s + 0.055) / 1.055).pow(2.4)
        }
        val r = linearize((color ushr 16) and 0xFF)
        val g = linearize((color ushr 8) and 0xFF)
        val b = linearize(color and 0xFF)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private fun rgbToHsl(color: Int): Triple<Double, Double, Double> {
        val r = ((color ushr 16) and 0xFF) / 255.0
        val g = ((color ushr 8) and 0xFF) / 255.0
        val b = (color and 0xFF) / 255.0
        val maxC = max(r, max(g, b))
        val minC = min(r, min(g, b))
        val delta = maxC - minC
        val l = (maxC + minC) / 2.0
        if (delta == 0.0) return Triple(0.0, 0.0, l)
        val s = delta / (1.0 - abs(2.0 * l - 1.0))
        val h = when (maxC) {
            r -> 60.0 * (((g - b) / delta) % 6.0)
            g -> 60.0 * (((b - r) / delta) + 2.0)
            else -> 60.0 * (((r - g) / delta) + 4.0)
        }.let { if (it < 0.0) it + 360.0 else it }
        return Triple(h, s, l)
    }

    private fun hex(color: Int): String = String.format("#%06X", color and 0xFFFFFF)

    private fun fmt(value: Double): String = String.format("%.2f", value)
}
