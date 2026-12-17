package app.dingpin.remote.core.search

/**
 * Matches remote app names across Chinese characters, Pinyin full/initials, English names, and Bundle IDs.
 * Uses Android's ICU Transliterator on device and falls back to an offline lexicon table on local JVM unit tests.
 */
object PinyinMatcher {
    private val commonHanziPinyin: Map<Char, String> = mapOf(
        '微' to "wei", '信' to "xin", '飞' to "fei", '书' to "shu", '钉' to "ding",
        '屏' to "ping", '终' to "zhong", '端' to "duan", '浏' to "liu", '览' to "lan",
        '器' to "qi", '设' to "she", '置' to "zhi", '备' to "bei", '忘' to "wang",
        '录' to "lu", '音' to "yin", '乐' to "yue", '视' to "shi", '频' to "pin",
        '会' to "hui", '议' to "yi", '腾' to "teng", '讯' to "xun", '阿' to "a",
        '里' to "li", '百' to "bai", '度' to "du", '网' to "wang", '盘' to "pan",
        '云' to "yun", '文' to "wen", '件' to "jian", '访' to "fang", '达' to "da",
        '桌' to "zhuo", '面' to "mian", '电' to "dian", '脑' to "nao", '邮' to "you",
        '箱' to "xiang", '日' to "ri", '历' to "li", '照' to "zhao", '片' to "pian",
        '截' to "jie", '图' to "tu", '翻' to "fan", '译' to "yi", '代' to "dai",
        '码' to "ma", '工' to "gong", '具' to "ju", '助' to "zhu", '手' to "shou",
        '客' to "ke", '户' to "hu", '豆' to "dou", '包' to "bao", '元' to "yuan",
        '宝' to "bao", '支' to "zhi", '付' to "fu", '京' to "jing", '东' to "dong",
        '淘' to "tao", '拼' to "pin", '多' to "duo", '抖' to "dou", '快' to "kuai",
        '剪' to "jian", '映' to "ying", '小' to "xiao", '红' to "hong", '美' to "mei",
        '团' to "tuan", '高' to "gao", '德' to "de", '地' to "di", '网' to "wang",
        '易' to "yi", '有' to "you", '道' to "dao", '搜' to "sou",
        '狗' to "gou", '输' to "shu", '入' to "ru", '法' to "fa", '字' to "zi",
        '节' to "jie", '跳' to "tiao", '动' to "dong", '夸' to "kua", '克' to "ke",
        '哔' to "bi", '哩' to "li", '爱' to "ai", '奇' to "qi", '艺' to "yi",
        '优' to "you", '酷' to "ku", '虎' to "hu", '牙' to "ya", '斗' to "dou",
        '鱼' to "yu", '知' to "zhi", '乎' to "hu", '微' to "wei", '博' to "bo",
        '闲' to "xian", '携' to "xie", '程' to "cheng", '顺' to "shun", '丰' to "feng",
        '顺' to "shun", '系' to "xi", '统' to "tong", '监' to "jian", '视' to "shi",
        '控' to "kong", '制' to "zhi", '台' to "tai", '预' to "yu", '览' to "lan",
        '记' to "ji", '事' to "shi", '本' to "ben", '画' to "hua", '算' to "suan"
    )

    private val icuTransliterator: Any? by lazy {
        runCatching {
            val clazz = Class.forName("android.icu.text.Transliterator")
            val getInstance = clazz.getMethod("getInstance", String::class.java)
            getInstance.invoke(null, "Han-Latin; NFD; [:Nonspacing Mark:] Remove; NFC")
        }.getOrNull()
    }

    private fun transliterate(text: String): String {
        val inst = icuTransliterator
        if (inst != null) {
            val res = runCatching {
                inst.javaClass.getMethod("transliterate", String::class.java).invoke(inst, text) as? String
            }.getOrNull()
            if (!res.isNullOrBlank()) return res
        }
        val sb = StringBuilder(text.length * 4)
        for (ch in text) {
            val mapped = commonHanziPinyin[ch]
            if (mapped != null) {
                sb.append(' ').append(mapped).append(' ')
            } else {
                sb.append(ch)
            }
        }
        return sb.toString()
    }

    fun pinyinForms(text: String): Pair<String, String> {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return "" to ""
        val spaced = buildString(trimmed.length * 2) {
            var prevCjk = false
            var prevAscii = false
            for (ch in trimmed) {
                val cjk = ch.code in 0x4E00..0x9FFF || ch.code in 0x3400..0x4DBF || ch.code in 0xF900..0xFAFF
                val ascii = ch.code < 128 && ch.isLetterOrDigit()
                if ((cjk && (prevCjk || prevAscii)) || (ascii && prevCjk)) append(' ')
                append(ch)
                prevCjk = cjk
                prevAscii = ascii
            }
        }
        val latin = transliterate(spaced).lowercase()
        val tokens = latin.split(Regex("[^a-z0-9]+")).filter { it.isNotEmpty() }
        val full = tokens.joinToString("")
        val initials = tokens.mapNotNull { it.firstOrNull() }.joinToString("")
        return full to initials
    }

    fun matches(
        query: String,
        name: String,
        englishName: String = "",
        bundleId: String = "",
        extraTitle: String = ""
    ): Boolean {
        val cleaned = query.trim().lowercase()
        if (cleaned.isEmpty()) return true
        val tokens = cleaned.split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return true

        val nameLow = name.lowercase()
        val enLow = englishName.lowercase()
        val bidLow = bundleId.lowercase()
        val extraLow = extraTitle.lowercase()
        val (nameFull, nameInit) = pinyinForms(name)
        val (extraFull, extraInit) = pinyinForms(extraTitle)

        return tokens.all { tok ->
            tok in nameLow ||
                tok in enLow ||
                tok in bidLow ||
                tok in extraLow ||
                tok in nameInit ||
                tok in nameFull ||
                tok in extraInit ||
                tok in extraFull
        }
    }
}
