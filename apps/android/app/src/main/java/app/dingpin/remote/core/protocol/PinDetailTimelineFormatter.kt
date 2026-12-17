package app.dingpin.remote.core.protocol

import ren.onekb.openuu.BotLive
import ren.onekb.openuu.DingPinWatchTimelineItem

enum class TimelineStatusTone {
    SUCCESS,
    WARNING,
    ERROR,
    NEUTRAL
}

data class FormattedTimelineEntry(
    val item: DingPinWatchTimelineItem,
    val cleanedHeadline: String,
    val cleanedMarkdown: String,
    val previewText: String,
    val statusTag: String? = null,
    val statusTone: TimelineStatusTone = TimelineStatusTone.NEUTRAL,
    val repeatCount: Int = 1,
    val isUnread: Boolean = false
)

data class FormattedPinDetailResult(
    val summaryNote: String? = null,
    val entries: List<FormattedTimelineEntry> = emptyList()
)

object PinDetailTimelineFormatter {
    private val TIMESTAMP_LINE_REGEX = Regex("""^(\d{1,2}:\d{2}(?::\d{2})?)\s*[·•]\s*(.+)$""")
    private val LEADING_BRACKET_TAG_REGEX = Regex("""^\[([^\]]{1,48})]\s*(.*)$""")
    private val STATUS_RULES: List<Triple<String, String, TimelineStatusTone>> = listOf(
        Triple("已完成本轮任务", "已完成", TimelineStatusTone.SUCCESS),
        Triple("任务完成", "已完成", TimelineStatusTone.SUCCESS),
        Triple("Completed", "Completed", TimelineStatusTone.SUCCESS),
        Triple("正在等待你确认", "等待确认", TimelineStatusTone.WARNING),
        Triple("等待你回答问题", "等待回复", TimelineStatusTone.WARNING),
        Triple("等待确认", "等待确认", TimelineStatusTone.WARNING),
        Triple("需要确认", "等待确认", TimelineStatusTone.WARNING),
        Triple("Waiting", "Waiting", TimelineStatusTone.WARNING),
        Triple("执行异常", "异常", TimelineStatusTone.ERROR),
        Triple("执行出错", "异常", TimelineStatusTone.ERROR),
        Triple("任务已中断", "已中断", TimelineStatusTone.ERROR),
        Triple("Failed", "Failed", TimelineStatusTone.ERROR)
    )

    fun build(
        pinAppName: String,
        pinTitle: String,
        timelineItems: List<DingPinWatchTimelineItem>,
        bot: BotLive?
    ): FormattedPinDetailResult {
        val merged = mergeStructuredItems(
            timelineItems = timelineItems,
            recentEvents = bot?.recentEvents.orEmpty(),
            pending = bot?.pending.orEmpty()
        )
        val rawNotes = bot?.notes?.trim()?.takeIf { it.isNotEmpty() }

        val effectiveItems: List<DingPinWatchTimelineItem>
        val parsedLeadingNote: String?
        if (merged.isNotEmpty()) {
            effectiveItems = merged
            parsedLeadingNote = null
        } else {
            val legacy = parseLegacyResult(bot?.result.orEmpty(), fallbackHeadline = bot?.name?.ifBlank { pinAppName } ?: pinAppName)
            effectiveItems = legacy.second
            parsedLeadingNote = legacy.first
        }

        val fallbackHeadline = bot?.name?.trim()?.takeIf { it.isNotEmpty() } ?: pinAppName.trim().ifEmpty { "Tally AI" }
        val formatted = effectiveItems.map { item ->
            formatItem(
                item = item,
                pinAppName = pinAppName,
                pinTitle = pinTitle,
                fallbackHeadline = fallbackHeadline
            )
        }
        val collapsed = collapseConsecutiveDuplicates(formatted)
        val summary = (rawNotes ?: parsedLeadingNote)?.takeIf { note ->
            note.isNotBlank() && !(collapsed.size == 1 && normalizeFingerprint(note) == normalizeFingerprint(collapsed[0].cleanedMarkdown))
        }
        return FormattedPinDetailResult(
            summaryNote = summary,
            entries = collapsed
        )
    }

    private fun mergeStructuredItems(
        timelineItems: List<DingPinWatchTimelineItem>,
        recentEvents: List<DingPinWatchTimelineItem>,
        pending: List<DingPinWatchTimelineItem>
    ): List<DingPinWatchTimelineItem> {
        if (timelineItems.isEmpty() && recentEvents.isEmpty() && pending.isEmpty()) return emptyList()

        // Interpolate missing timestamps (e.g. userQuestion items) from neighbors so newest-first order stays intact.
        fun effectiveTimestamps(list: List<DingPinWatchTimelineItem>): List<Long> {
            val result = LongArray(list.size)
            var nextKnown = Long.MAX_VALUE / 2
            for (i in list.indices.reversed()) {
                val ts = list[i].timestampMs
                if (ts != null && ts > 0L) {
                    nextKnown = ts
                    result[i] = ts
                } else {
                    result[i] = nextKnown - 1L
                }
            }
            var prevKnown = 0L
            for (i in list.indices) {
                val ts = list[i].timestampMs
                if (ts != null && ts > 0L) {
                    prevKnown = ts
                } else if (result[i] >= Long.MAX_VALUE / 4 && prevKnown > 0L) {
                    result[i] = prevKnown + 1L
                    prevKnown = result[i]
                }
            }
            return result.toList()
        }

        val combined = LinkedHashMap<String, Pair<DingPinWatchTimelineItem, Long>>()
        fun ingest(list: List<DingPinWatchTimelineItem>, forceUnread: Boolean) {
            val tsList = effectiveTimestamps(list)
            list.forEachIndexed { idx, rawItem ->
                val item = if (forceUnread && rawItem.unread != true) rawItem.copy(unread = true) else rawItem
                val ts = tsList[idx]
                val existing = combined[item.id]
                if (existing == null) {
                    combined[item.id] = item to ts
                } else {
                    val prev = existing.first
                    val mergedUnread = (prev.unread == true) || (item.unread == true)
                    val richerMd = item.markdown?.takeIf { it.isNotBlank() } ?: prev.markdown
                    val richerImg = item.imageBase64?.takeIf { it.isNotBlank() } ?: prev.imageBase64
                    val richerSummary = item.summary.takeIf { it.isNotBlank() } ?: prev.summary
                    val bestTs = maxOf(existing.second, ts)
                    combined[item.id] = item.copy(
                        unread = mergedUnread,
                        timestampMs = item.timestampMs ?: prev.timestampMs,
                        summary = richerSummary,
                        markdown = richerMd,
                        imageBase64 = richerImg
                    ) to bestTs
                }
            }
        }

        ingest(timelineItems, forceUnread = false)
        ingest(recentEvents, forceUnread = false)
        ingest(pending, forceUnread = true)

        val entries = combined.values.toList()
        val hasRealTimestamps = entries.any { (it.first.timestampMs ?: 0L) > 0L }
        return if (hasRealTimestamps) {
            entries.withIndex()
                .sortedWith(compareByDescending<IndexedValue<Pair<DingPinWatchTimelineItem, Long>>> { it.value.second }
                    .thenByDescending { it.index })
                .map { it.value.first }
        } else {
            entries.map { it.first }.asReversed()
        }
    }

    private fun parseLegacyResult(rawResult: String, fallbackHeadline: String): Pair<String?, List<DingPinWatchTimelineItem>> {
        val normalized = rawResult.replace("\r\n", "\n").replace("\r", "\n").trim()
        if (normalized.isEmpty()) return null to emptyList()

        val lines = normalized.split('\n')
        val leadingLines = mutableListOf<String>()
        val items = mutableListOf<DingPinWatchTimelineItem>()

        var currentTime: String? = null
        var currentRest = StringBuilder()

        fun flushCurrent() {
            val timeStr = currentTime ?: return
            val fullText = currentRest.toString().trim()
            if (fullText.isEmpty()) return
            val sepIdx = fullText.indexOf('\u3000')
            val newlineIdx = fullText.indexOf('\n')
            val splitIdx = when {
                sepIdx > 0 -> sepIdx
                newlineIdx > 0 -> newlineIdx
                else -> -1
            }
            val headline: String
            val body: String
            if (splitIdx > 0) {
                headline = fullText.substring(0, splitIdx).trim()
                body = fullText.substring(splitIdx + 1).trim()
            } else {
                headline = fallbackHeadline
                body = fullText
            }
            val bodyFinal = body.ifEmpty { headline }
            val lower = bodyFinal.lowercase()
            val severity = when {
                listOf("失败", "报错", "异常", "中断", "error", "fail").any { it in lower } -> "critical"
                listOf("等待", "确认", "waiting", "approval").any { it in lower } -> "warning"
                else -> "info"
            }
            items.add(
                DingPinWatchTimelineItem(
                    id = "legacy-${items.size}-$timeStr",
                    kind = "rule",
                    timeText = timeStr,
                    headline = headline.ifEmpty { fallbackHeadline },
                    summary = bodyFinal,
                    markdown = bodyFinal,
                    severity = severity,
                    unread = false
                )
            )
            currentTime = null
            currentRest = StringBuilder()
        }

        for (rawLine in lines) {
            val trimmed = rawLine.trim()
            val match = TIMESTAMP_LINE_REGEX.matchEntire(trimmed)
            if (match != null) {
                flushCurrent()
                currentTime = match.groupValues[1]
                currentRest.append(match.groupValues[2].trim())
            } else if (currentTime != null) {
                if (trimmed.isNotEmpty()) {
                    currentRest.append('\n').append(trimmed)
                }
            } else if (trimmed.isNotEmpty()) {
                leadingLines.add(trimmed)
            }
        }
        flushCurrent()

        val leading = leadingLines.joinToString("\n").trim().takeIf { it.isNotEmpty() }
        return leading to items.asReversed()
    }

    private fun formatItem(
        item: DingPinWatchTimelineItem,
        pinAppName: String,
        pinTitle: String,
        fallbackHeadline: String
    ): FormattedTimelineEntry {
        if (item.kind == "user") {
            val body = item.renderMarkdown
            return FormattedTimelineEntry(
                item = item,
                cleanedHeadline = item.headline.ifBlank { fallbackHeadline },
                cleanedMarkdown = body,
                previewText = compactPreview(body),
                isUnread = item.unread == true
            )
        }

        var headline = cleanHeadline(item.headline, item.summary, fallbackHeadline)
        var body = item.renderMarkdown.replace("\r\n", "\n").replace("\r", "\n").trim()

        // 1. Strip redundant leading `[AppName ...]` bracket tag
        val bracketMatch = LEADING_BRACKET_TAG_REGEX.matchEntire(body)
        if (bracketMatch != null) {
            val tagInner = bracketMatch.groupValues[1].trim()
            val remainder = bracketMatch.groupValues[2].trim()
            val appLower = pinAppName.trim().lowercase()
            val matchesApp = appLower.isNotEmpty() && tagInner.lowercase().contains(appLower)
            val looksLikeBilingualTag = tagInner.contains('(') && tagInner.contains(')')
            if ((matchesApp || looksLikeBilingualTag) && remainder.isNotEmpty()) {
                body = remainder
            }
        }

        // 2. Strip repeated app name or truncated window title prefixes at start of body
        body = stripLeadingRedundantPrefix(body, pinAppName)
        body = stripLeadingRedundantPrefix(body, pinTitle)
        if (headline.isNotBlank()) {
            body = stripLeadingRedundantPrefix(body, headline)
        }

        // 3. Extract status badge & optional short project prefix right before the status phrase
        var statusTag: String? = null
        var statusTone = severityToTone(item.severity)
        val firstNewline = body.indexOf('\n')
        val firstLine = if (firstNewline >= 0) body.substring(0, firstNewline) else body
        val tailLines = if (firstNewline >= 0) body.substring(firstNewline + 1).trim() else ""

        for ((phrase, tag, tone) in STATUS_RULES) {
            val idx = firstLine.indexOf(phrase, ignoreCase = true)
            if (idx in 0..40) {
                val beforePhrase = firstLine.substring(0, idx).trim().trimEnd('·', '•', '-', ':', ' ')
                val afterPhrase = firstLine.substring(idx + phrase.length).trim().trimStart('·', '•', '-', ':', ' ')
                val rest = listOf(afterPhrase, tailLines).filter { it.isNotEmpty() }.joinToString("\n").trim()
                if (beforePhrase.length <= 28 && !beforePhrase.contains(' ') && rest.isNotEmpty()) {
                    statusTag = tag
                    if (statusTone == TimelineStatusTone.NEUTRAL) {
                        statusTone = tone
                    }
                    if (beforePhrase.isNotEmpty() && isTitleRedundant(headline, pinAppName, pinTitle)) {
                        headline = beforePhrase
                    }
                    body = rest
                } else if (beforePhrase.isEmpty() && rest.isNotEmpty()) {
                    statusTag = tag
                    if (statusTone == TimelineStatusTone.NEUTRAL) {
                        statusTone = tone
                    }
                    body = rest
                }
                break
            }
        }

        // If headline itself is just the redundant window title, prefer concise fallback app/bot name
        if (isTitleRedundant(headline, pinAppName, pinTitle) && fallbackHeadline.isNotBlank() && !isTitleRedundant(fallbackHeadline, pinAppName, pinTitle)) {
            headline = fallbackHeadline
        }

        val finalBody = body.ifBlank { item.renderMarkdown }
        return FormattedTimelineEntry(
            item = item,
            cleanedHeadline = headline.ifBlank { fallbackHeadline },
            cleanedMarkdown = finalBody,
            previewText = compactPreview(finalBody),
            statusTag = statusTag,
            statusTone = statusTone,
            repeatCount = 1,
            isUnread = item.unread == true
        )
    }

    private fun collapseConsecutiveDuplicates(entries: List<FormattedTimelineEntry>): List<FormattedTimelineEntry> {
        if (entries.size <= 1) return entries
        val out = ArrayList<FormattedTimelineEntry>(entries.size)
        for (entry in entries) {
            val prev = out.lastOrNull()
            if (prev != null &&
                entry.item.kind != "user" &&
                prev.item.kind != "user" &&
                entry.item.imageBase64.isNullOrBlank() &&
                prev.item.imageBase64.isNullOrBlank()
            ) {
                val prevFp = normalizeFingerprint(prev.cleanedMarkdown)
                val curFp = normalizeFingerprint(entry.cleanedMarkdown)
                if (prevFp.isNotEmpty() && prevFp == curFp) {
                    out[out.lastIndex] = prev.copy(
                        repeatCount = prev.repeatCount + entry.repeatCount,
                        isUnread = prev.isUnread || entry.isUnread
                    )
                    continue
                }
            }
            out.add(entry)
        }
        return out
    }

    private fun stripLeadingRedundantPrefix(text: String, prefix: String): String {
        val p = prefix.trim()
        if (p.length < 2) return text
        val trimmed = text.trimStart()
        val lowerText = trimmed.lowercase()
        val lowerPrefix = p.lowercase()
        val matchedLen = when {
            lowerText.startsWith(lowerPrefix) -> p.length
            p.endsWith("...") && lowerText.startsWith(lowerPrefix.removeSuffix("...")) -> p.length - 3
            p.endsWith("…") && lowerText.startsWith(lowerPrefix.removeSuffix("…")) -> p.length - 1
            p.length >= 12 && lowerText.startsWith(lowerPrefix.take(12)) -> {
                val dots = trimmed.indexOf("...")
                val ellip = trimmed.indexOf('…')
                when {
                    dots in 12..p.length -> dots + 3
                    ellip in 12..p.length -> ellip + 1
                    else -> 0
                }
            }
            else -> 0
        }
        if (matchedLen <= 0 || matchedLen >= trimmed.length) return text
        val after = trimmed.substring(matchedLen)
        val sepMatch = Regex("""^\s*[·•:\-]+\s*(.+)$""", RegexOption.DOT_MATCHES_ALL).matchEntire(after)
        return sepMatch?.groupValues?.get(1)?.trim() ?: text
    }

    private fun isTitleRedundant(candidate: String, pinAppName: String, pinTitle: String): Boolean {
        val c = candidate.trim().lowercase()
        if (c.isEmpty()) return true
        val app = pinAppName.trim().lowercase()
        val title = pinTitle.trim().lowercase()
        if (c == app || c == title) return true
        if (title.length >= 10) {
            val cNoDots = c.removeSuffix("...").removeSuffix("…").trim()
            val tNoDots = title.removeSuffix("...").removeSuffix("…").trim()
            if (cNoDots.length >= 10 && (tNoDots.startsWith(cNoDots) || cNoDots.startsWith(tNoDots))) {
                return true
            }
        }
        return false
    }

    private fun cleanHeadline(headline: String, summary: String, fallback: String): String {
        val raw = headline.trim()
        val sum = summary.trim()
        val fb = fallback.trim()
        if (raw.isEmpty()) return fb.ifEmpty { "Tally AI" }
        if (sum.isEmpty()) return raw
        if (raw == sum) return fb.ifEmpty { raw }
        for (sep in listOf(" · ", " - ", " ")) {
            val suffix = sep + sum
            if (raw.endsWith(suffix)) {
                val prefix = raw.dropLast(suffix.length).trim()
                if (prefix.isNotEmpty()) return prefix
            }
        }
        return raw
    }

    private fun severityToTone(severity: String): TimelineStatusTone = when (severity.lowercase()) {
        "critical", "error" -> TimelineStatusTone.ERROR
        "warning" -> TimelineStatusTone.WARNING
        "success" -> TimelineStatusTone.SUCCESS
        else -> TimelineStatusTone.NEUTRAL
    }

    private fun compactPreview(markdown: String): String {
        return markdown
            .replace("\r\n", "\n")
            .replace("\r", "\n")
            .replace(Regex("""```[a-zA-Z0-9_-]*\s*"""), " ")
            .replace("```", " ")
            .replace(Regex("""^#{1,6}\s+""", RegexOption.MULTILINE), "")
            .replace(Regex("""\[([^\]]+)]\(([^)]+)\)"""), "$1")
            .replace("**", "")
            .replace("`", "")
            .replace(Regex("""\s+"""), " ")
            .trim()
    }

    private fun normalizeFingerprint(text: String): String =
        compactPreview(text).lowercase()
}
