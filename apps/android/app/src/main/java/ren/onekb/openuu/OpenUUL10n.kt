package ren.onekb.openuu

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.Locale
import org.json.JSONObject

enum class AppLanguage(val code: String) {
    SYSTEM("system"),
    ZH_HANS("zh-Hans"),
    EN("en"),
    ZH_HANT("zh-Hant"),
    JA("ja"),
    KO("ko"),
    DE("de"),
    ES("es"),
    FR("fr"),
    PT_BR("pt-BR"),
    RU("ru");

    companion object {
        fun fromPref(raw: String?): AppLanguage =
            entries.firstOrNull { it.code.equals(raw?.trim(), ignoreCase = true) } ?: SYSTEM
    }
}

/**
 * Unified 10-language localization engine backed by `assets/i18n/` JSON catalogs
 * (generated from shared/i18n JSON catalogs), defaulting to System Language with live Compose updates.
 */
object L10n {
    private val supportedCodes = listOf("en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "es", "fr", "pt-BR", "ru")
    private val catalogs = LinkedHashMap<String, Map<String, String>>()

    @Volatile
    private var initialized = false

    var currentLanguage by mutableStateOf(AppLanguage.SYSTEM)
        private set

    var resolvedLocaleCode by mutableStateOf(resolveSystemLocaleCode(Locale.getDefault()))
        private set

    fun init(context: Context) {
        if (!initialized) {
            synchronized(this) {
                if (!initialized) {
                    for (code in supportedCodes) {
                        val map = LinkedHashMap<String, String>()
                        runCatching {
                            context.assets.open("i18n/$code.json").bufferedReader(Charsets.UTF_8).use { reader ->
                                val obj = JSONObject(reader.readText())
                                val keys = obj.keys()
                                while (keys.hasNext()) {
                                    val k = keys.next()
                                    map[k] = obj.optString(k, "")
                                }
                            }
                        }
                        if (map.isNotEmpty()) {
                            catalogs[code] = map
                        }
                    }
                    initialized = true
                }
            }
        }
        resolvedLocaleCode = resolveEffectiveLocaleCode(currentLanguage)
    }

    fun setLanguage(lang: AppLanguage) {
        currentLanguage = lang
        resolvedLocaleCode = resolveEffectiveLocaleCode(lang)
    }

    fun resolveSystemLocaleCode(locale: Locale): String {
        val lang = locale.language.lowercase(Locale.US)
        val script = locale.script.lowercase(Locale.US)
        val country = locale.country.uppercase(Locale.US)
        return when (lang) {
            "zh" -> {
                if (script == "hant" || country == "TW" || country == "HK" || country == "MO") {
                    "zh-Hant"
                } else {
                    "zh-Hans"
                }
            }
            "ja" -> "ja"
            "ko" -> "ko"
            "de" -> "de"
            "es" -> "es"
            "fr" -> "fr"
            "pt" -> "pt-BR"
            "ru" -> "ru"
            else -> "en"
        }
    }

    private fun resolveEffectiveLocaleCode(lang: AppLanguage): String = when (lang) {
        AppLanguage.SYSTEM -> resolveSystemLocaleCode(Locale.getDefault())
        else -> lang.code
    }

    fun displayLabel(lang: AppLanguage): String = when (lang) {
        AppLanguage.SYSTEM -> t("lang.system")
        AppLanguage.ZH_HANS -> "简体中文"
        AppLanguage.EN -> "English"
        AppLanguage.ZH_HANT -> "繁體中文"
        AppLanguage.JA -> "日本語"
        AppLanguage.KO -> "한국어"
        AppLanguage.DE -> "Deutsch"
        AppLanguage.ES -> "Español"
        AppLanguage.FR -> "Français"
        AppLanguage.PT_BR -> "Português (Brasil)"
        AppLanguage.RU -> "Русский"
    }

    fun t(key: String): String {
        val code = resolvedLocaleCode
        val primary = catalogs[code]?.get(key)
        if (!primary.isNullOrEmpty()) return primary
        val fallback = catalogs["en"]?.get(key)
        if (!fallback.isNullOrEmpty()) return fallback
        return minimalFallback[key] ?: key
    }

    fun f(key: String, vararg args: Any?): String {
        val raw = t(key)
        return try {
            String.format(Locale.getDefault(), raw, *args)
        } catch (_: Throwable) {
            var out = raw
            for (arg in args) {
                val idx = out.indexOf("%s")
                if (idx >= 0) {
                    out = out.replaceFirst("%s", arg?.toString() ?: "")
                }
            }
            out
        }
    }

    fun t(key: String, vararg args: Any?): String =
        if (args.isEmpty()) t(key) else f(key, *args)

    fun translateCoreMessage(raw: String): String = raw

    private val minimalFallback: Map<String, String> = mapOf(
        "app.name" to "Tally",
        "lang.system" to "Follow System",
        "mode.direct_touch" to "Direct Touch",
        "mode.trackpad" to "Trackpad",
        "fit.short" to "Fit",
        "fill.short" to "Fill",
        "quality.auto" to "Auto",
        "vm.connecting_generic" to "Connecting..."
    )
}

@Composable
fun tr(key: String, vararg args: Any?): String {
    // Reading snapshot state registers Compose recomposition whenever language switches.
    @Suppress("UNUSED_VARIABLE")
    val activeLocale = L10n.resolvedLocaleCode
    return L10n.t(key, *args)
}
