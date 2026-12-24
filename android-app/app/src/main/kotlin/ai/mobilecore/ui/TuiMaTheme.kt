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
    val background: Int get() = if (dark) 0xFF0B1220.toInt() else TuiMaShareTheme.background
    val surface: Int get() = if (dark) 0xFF131E32.toInt() else TuiMaShareTheme.surface
    val deepInk: Int get() = if (dark) 0xFFF1F5F9.toInt() else TuiMaShareTheme.deepInk
    val ink: Int get() = if (dark) 0xFFCBD5E1.toInt() else TuiMaShareTheme.ink
    val muted: Int get() = if (dark) 0xFF94A3B8.toInt() else TuiMaShareTheme.muted
    val stroke: Int get() = if (dark) 0xFF24344D.toInt() else TuiMaShareTheme.stroke
    val mint: Int get() = if (dark) 0xFF5EEAD4.toInt() else TuiMaShareTheme.mint
    val mintDark: Int get() = if (dark) 0xFF34D399.toInt() else TuiMaShareTheme.mintDark
    val mintPale: Int get() = if (dark) 0xFF11302B.toInt() else TuiMaShareTheme.mintPale
    val sky: Int get() = if (dark) 0xFF38BDF8.toInt() else TuiMaShareTheme.sky
    val blue: Int get() = if (dark) 0xFF60A5FA.toInt() else TuiMaShareTheme.blue
    val lavender: Int get() = if (dark) 0xFFA78BFA.toInt() else TuiMaShareTheme.lavender
    val amber: Int get() = if (dark) 0xFFFBBF24.toInt() else TuiMaShareTheme.amber
    val danger: Int get() = if (dark) 0xFFF87171.toInt() else TuiMaShareTheme.danger
    val mintWash: Int get() = if (dark) 0xFF0F2624.toInt() else TuiMaShareTheme.mintWash
    val blueWash: Int get() = if (dark) 0xFF12233B.toInt() else TuiMaShareTheme.blueWash
    val lavenderWash: Int get() = if (dark) 0xFF1E1A38.toInt() else TuiMaShareTheme.lavenderWash
    val amberWash: Int get() = if (dark) 0xFF332812.toInt() else TuiMaShareTheme.amberWash
    val dangerWash: Int get() = if (dark) 0xFF351B25.toInt() else TuiMaShareTheme.dangerWash

    const val compactHeaderHeightDp = 62
    const val minimumTouchTargetDp = 48
    const val cardRadiusDp = 12f
}

/** Stable export palette so shared cards look identical in light and dark app themes. */
object TuiMaShareTheme {
    const val background = 0xFFF8FAFC.toInt()
    const val surface = 0xFFFFFFFF.toInt()
    const val deepInk = 0xFF0F172A.toInt()
    const val ink = 0xFF334155.toInt()
    const val muted = 0xFF64748B.toInt()
    const val stroke = 0xFFE2E8F0.toInt()
    const val mint = 0xFF5EEAD4.toInt()
    const val mintDark = 0xFF0F9D7A.toInt()
    const val mintPale = 0xFFECFDF5.toInt()
    const val sky = 0xFF0EA5E9.toInt()
    const val blue = 0xFF2563EB.toInt()
    const val lavender = 0xFF7C3AED.toInt()
    const val amber = 0xFFD97706.toInt()
    const val danger = 0xFFDC2626.toInt()
    const val mintWash = 0xFFF0FDF9.toInt()
    const val blueWash = 0xFFEFF6FF.toInt()
    const val lavenderWash = 0xFFF5F3FF.toInt()
    const val amberWash = 0xFFFFFBEB.toInt()
    const val dangerWash = 0xFFFEF2F2.toInt()
}
