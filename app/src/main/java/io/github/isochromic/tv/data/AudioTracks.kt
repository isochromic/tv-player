package io.github.isochromic.tv.data

import java.util.Locale

/**
 * Language codes and the "which audio track plays first" rule (Settings > Playback > Audio language,
 * English unless changed; Alex, Dec 2026). Port of iOS `OrkaCore/AudioTracks.swift`: change both.
 */
object AudioLanguage {
    /** Prefs key. "en" by default; "" = whatever the file marks as its default. */
    const val SETTING_KEY = "audio_language"
    const val DEFAULT_CODE = "en"

    /** The choices in Settings, in this order (two-letter codes). */
    val choices = listOf(
        "en", "es", "fr", "de", "it", "pt", "nl", "sv", "no", "da", "fi", "pl",
        "ru", "uk", "tr", "el", "ar", "he", "hi", "ja", "ko", "zh", "th", "vi",
    )

    /** two-letter → (English name, ISO 639-2 codes, B and T). */
    private val table: Map<String, Pair<String, List<String>>> = mapOf(
        "en" to ("English" to listOf("eng")), "es" to ("Spanish" to listOf("spa")), "fr" to ("French" to listOf("fre", "fra")),
        "de" to ("German" to listOf("ger", "deu")), "it" to ("Italian" to listOf("ita")), "pt" to ("Portuguese" to listOf("por")),
        "nl" to ("Dutch" to listOf("dut", "nld")), "sv" to ("Swedish" to listOf("swe")),
        "no" to ("Norwegian" to listOf("nor", "nob", "nno", "nb", "nn")),
        "da" to ("Danish" to listOf("dan")), "fi" to ("Finnish" to listOf("fin")), "pl" to ("Polish" to listOf("pol")),
        "ru" to ("Russian" to listOf("rus")), "uk" to ("Ukrainian" to listOf("ukr")), "tr" to ("Turkish" to listOf("tur")),
        "el" to ("Greek" to listOf("gre", "ell")), "ar" to ("Arabic" to listOf("ara")), "he" to ("Hebrew" to listOf("heb", "iw")),
        "hi" to ("Hindi" to listOf("hin")), "ja" to ("Japanese" to listOf("jpn")), "ko" to ("Korean" to listOf("kor")),
        "zh" to ("Chinese" to listOf("chi", "zho", "cmn", "yue")), "th" to ("Thai" to listOf("tha")),
        "vi" to ("Vietnamese" to listOf("vie")), "cs" to ("Czech" to listOf("cze", "ces")), "hu" to ("Hungarian" to listOf("hun")),
        "ro" to ("Romanian" to listOf("rum", "ron")), "id" to ("Indonesian" to listOf("ind", "in")), "ms" to ("Malay" to listOf("may", "msa")),
        "fa" to ("Persian" to listOf("per", "fas")), "ta" to ("Tamil" to listOf("tam")), "te" to ("Telugu" to listOf("tel")),
        "bg" to ("Bulgarian" to listOf("bul")), "hr" to ("Croatian" to listOf("hrv")), "sr" to ("Serbian" to listOf("srp")),
        "sk" to ("Slovak" to listOf("slo", "slk")), "sl" to ("Slovenian" to listOf("slv")), "ca" to ("Catalan" to listOf("cat")),
        "tl" to ("Filipino" to listOf("tgl", "fil")), "bn" to ("Bengali" to listOf("ben")), "ur" to ("Urdu" to listOf("urd")),
        "pa" to ("Punjabi" to listOf("pan")), "is" to ("Icelandic" to listOf("ice", "isl")), "et" to ("Estonian" to listOf("est")),
        "lv" to ("Latvian" to listOf("lav")), "lt" to ("Lithuanian" to listOf("lit")),
    )

    private val lookup: Map<String, String> = buildMap {
        for ((code, entry) in table) {
            put(code, code)
            put(entry.first.lowercase(), code)
            for (a in entry.second) put(a, code)
        }
        // Names files often use instead.
        put("castilian", "es"); put("latino", "es"); put("español", "es"); put("espanol", "es")
        put("français", "fr"); put("deutsch", "de"); put("mandarin", "zh"); put("cantonese", "zh")
        put("brazilian", "pt"); put("portuguese (brazil)", "pt")
    }

    /** "eng", "en-US", "English", "ENG" → "en". Null for empty, "und", "unknown" and codes it doesn't know
     *  (an unknown two-letter code is passed through as it is). */
    fun code(raw: String?): String? {
        var s = raw?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        if (s in setOf("und", "unknown", "mis", "mul", "zxx", "qaa")) return null
        lookup[s]?.let { return it }
        val cut = s.indexOfFirst { it == '-' || it == '_' }
        if (cut > 0) {
            s = s.substring(0, cut)
            lookup[s]?.let { return it }
        }
        return s.takeIf { it.length == 2 && it.all(Char::isLetter) }
    }

    /** English name for a code or name ("spa" → "Spanish"); null when unknown. */
    fun name(raw: String?): String? {
        val c = code(raw) ?: return null
        return table[c]?.first ?: Locale.forLanguageTag(c).getDisplayLanguage(Locale.ENGLISH).takeIf { it.isNotBlank() && it != c }
    }

    /** The setting's label in Settings. */
    fun settingLabel(code: String): String = if (code.isEmpty()) "File's default" else name(code) ?: code
}
