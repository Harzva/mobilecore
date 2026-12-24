package ai.mobilecore.ui

enum class TuiMaThemeMode(val preferenceValue: String, val displayName: String) {
    SYSTEM("system", "跟随系统"),
    LIGHT("light", "浅色"),
    DARK("dark", "深色");

    fun next(): TuiMaThemeMode = entries[(ordinal + 1) % entries.size]

    companion object {
        fun fromPreference(value: String?): TuiMaThemeMode = entries.firstOrNull {
            it.preferenceValue == value
        } ?: SYSTEM
    }
}

/** Shared visual tokens for the native TuiMa UI. */
object TuiMaTheme {
    private var dark = false

    fun configure(mode: TuiMaThemeMode, systemDark: Boolean) {
        dark = resolveDark(mode, systemDark)
    }

    fun resolveDark(mode: TuiMaThemeMode, systemDark: Boolean): Boolean = when (mode) {
        TuiMaThemeMode.SYSTEM -> systemDark
        TuiMaThemeMode.LIGHT -> false
        TuiMaThemeMode.DARK -> true
    }

    val isDark: Boolean get() = dark
    // Tier 0-3 surfaces & borders (zero dark/military green, WCAG AA/AAA across Light & Dark)
    val background: Int get() = if (dark) 0xFF0B1220.toInt() else TuiMaShareTheme.background
    val surface: Int get() = if (dark) 0xFF131E32.toInt() else TuiMaShareTheme.surface
    val surfaceSubtle: Int get() = if (dark) 0xFF1B2942.toInt() else TuiMaShareTheme.surfaceSubtle
    val deepInk: Int get() = if (dark) 0xFFF1F5F9.toInt() else TuiMaShareTheme.deepInk
    val ink: Int get() = if (dark) 0xFFCBD5E1.toInt() else TuiMaShareTheme.ink
    val muted: Int get() = if (dark) 0xFF94A3B8.toInt() else TuiMaShareTheme.muted
    val stroke: Int get() = if (dark) 0xFF24344D.toInt() else TuiMaShareTheme.stroke
    val divider: Int get() = if (dark) 0xFF1E2D45.toInt() else TuiMaShareTheme.divider
    val chipNeutralBg: Int get() = surfaceSubtle

    // Primary CTA fill/foreground (flat solid, zero gradient; Dark #60A5FA + #0B1220 = 7.36:1 AAA)
    val primaryFill: Int get() = if (dark) 0xFF60A5FA.toInt() else TuiMaShareTheme.primaryFill
    val onPrimary: Int get() = if (dark) 0xFF0B1220.toInt() else TuiMaShareTheme.onPrimary

    // Arctic Cyan semantic accent (B > G >= R, zero green)
    val cyan: Int get() = if (dark) 0xFF22D3EE.toInt() else TuiMaShareTheme.cyan
    val cyanBright: Int get() = if (dark) 0xFF67E8F9.toInt() else TuiMaShareTheme.cyanBright
    val cyanPale: Int get() = if (dark) 0xFF12283A.toInt() else TuiMaShareTheme.cyanPale
    val cyanWash: Int get() = if (dark) 0xFF0F2032.toInt() else TuiMaShareTheme.cyanWash

    // Backward-compatible aliases forwarding to Arctic Cyan tokens
    val mint: Int get() = cyanBright
    val mintDark: Int get() = cyan
    val mintPale: Int get() = cyanPale
    val mintWash: Int get() = cyanWash

    val sky: Int get() = if (dark) 0xFF38BDF8.toInt() else TuiMaShareTheme.sky
    val blue: Int get() = if (dark) 0xFF60A5FA.toInt() else TuiMaShareTheme.blue
    val lavender: Int get() = if (dark) 0xFFA78BFA.toInt() else TuiMaShareTheme.lavender
    val amber: Int get() = if (dark) 0xFFFBBF24.toInt() else TuiMaShareTheme.amber
    val danger: Int get() = if (dark) 0xFFF87171.toInt() else TuiMaShareTheme.danger
    val blueWash: Int get() = if (dark) 0xFF132540.toInt() else TuiMaShareTheme.blueWash
    val lavenderWash: Int get() = if (dark) 0xFF1E1A38.toInt() else TuiMaShareTheme.lavenderWash
    val amberWash: Int get() = if (dark) 0xFF2C1E14.toInt() else TuiMaShareTheme.amberWash
    val dangerWash: Int get() = if (dark) 0xFF351B25.toInt() else TuiMaShareTheme.dangerWash

    const val compactHeaderHeightDp = 62
    const val minimumTouchTargetDp = 48
    const val cardRadiusDp = 12f
    const val cardElevationDp = 0f
}

/** Stable export palette so shared cards look identical in light and dark app themes. */
object TuiMaShareTheme {
    const val background = 0xFFF8FAFC.toInt()
    const val surface = 0xFFFFFFFF.toInt()
    const val surfaceSubtle = 0xFFF1F5F9.toInt()
    const val deepInk = 0xFF0F172A.toInt()
    const val ink = 0xFF334155.toInt()
    const val muted = 0xFF526075.toInt()
    const val stroke = 0xFFE2E8F0.toInt()
    const val divider = 0xFFEDF2F7.toInt()
    const val chipNeutralBg = surfaceSubtle
    const val primaryFill = 0xFF2563EB.toInt()
    const val onPrimary = 0xFFFFFFFF.toInt()
    const val cyan = 0xFF0E7490.toInt()
    const val cyanBright = 0xFF0891B2.toInt()
    const val cyanPale = 0xFFECFEFF.toInt()
    const val cyanWash = 0xFFF0F9FF.toInt()
    const val mint = cyanBright
    const val mintDark = cyan
    const val mintPale = cyanPale
    const val sky = 0xFF0369A1.toInt()
    const val blue = 0xFF1D4ED8.toInt()
    const val lavender = 0xFF6D28D9.toInt()
    const val amber = 0xFFB45309.toInt()
    const val danger = 0xFFB91C1C.toInt()
    const val mintWash = cyanWash
    const val blueWash = 0xFFEFF6FF.toInt()
    const val lavenderWash = 0xFFF5F3FF.toInt()
    const val amberWash = 0xFFFFFBEB.toInt()
    const val dangerWash = 0xFFFEF2F2.toInt()
}
