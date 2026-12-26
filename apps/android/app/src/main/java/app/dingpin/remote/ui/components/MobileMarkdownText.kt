package app.dingpin.remote.ui.components

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.theme.DingPinColors
import ren.onekb.openuu.tr

private val FENCED_CODE_REGEX = Regex("```[a-zA-Z0-9_-]*\\s*([\\s\\S]*?)```")
private val TABLE_SEPARATOR_REGEX = Regex("^\\s*\\|?(?:\\s*:?-{2,}:?\\s*\\|)+\\s*:?-{2,}:?\\s*\\|?\\s*$")
private val ORDERED_ITEM_REGEX = Regex("^\\s*(\\d+)[.)]\\s+(.*)$")
private val HEADING_REGEX = Regex("^\\s*(#{1,6})\\s+(.*)$")
private val HR_REGEX = Regex("^\\s*([-*_])\\1{2,}\\s*$")

/**
 * Strips Markdown syntax down to compact single-line plain text for notification banners and row previews.
 */
fun stripMarkdownForPreview(source: String): String {
    var text = source.replace("\r\n", "\n").replace("\r", "\n")
    if (text.isBlank()) return ""

    text = FENCED_CODE_REGEX.replace(text) { match ->
        " ${match.groupValues[1]} "
    }

    val cleanedLines = text.split('\n').mapNotNull { rawLine ->
        var line = rawLine.trim()
        if (line.isEmpty() || TABLE_SEPARATOR_REGEX.matches(line) || HR_REGEX.matches(line)) {
            return@mapNotNull null
        }
        line = line
            .replace(Regex("^#{1,6}\\s+"), "")
            .replace(Regex("^>\\s?"), "")
            .replace(Regex("^[-*+]\\s+"), "")
            .replace(Regex("^\\d+[.)]\\s+"), "")
            .replace("|", " ")
        line.trim().takeIf { it.isNotEmpty() }
    }.joinToString(" ")

    val unwrapped = cleanedLines
        .replace(Regex("\\[([^\\]]+)]\\(([^)]+)\\)"), "$1")
        .replace(Regex("`([^`]*)`"), "$1")
        .replace(Regex("\\*\\*([^*]+)\\*\\*"), "$1")
        .replace(Regex("__([^_]+)__"), "$1")
        .replace(Regex("~~([^~]+)~~"), "$1")
        .replace(Regex("(?<![A-Za-z0-9])\\*([^*]+)\\*(?![A-Za-z0-9])"), "$1")
        .replace(Regex("(?<![A-Za-z0-9])_([^_]+)_(?![A-Za-z0-9])"), "$1")
        .replace("```", " ")

    return unwrapped.replace(Regex("\\s+"), " ").trim()
}

private sealed interface MdBlock {
    data class Heading(val level: Int, val text: String) : MdBlock
    data class Paragraph(val text: String) : MdBlock
    data class Quote(val text: String) : MdBlock
    data class BulletList(val items: List<String>) : MdBlock
    data class NumberedList(val items: List<Pair<String, String>>) : MdBlock
    data class CodeBlock(val language: String, val code: String) : MdBlock
    data class Table(val headers: List<String>, val rows: List<List<String>>) : MdBlock
    data object Divider : MdBlock
}

@Composable
fun MobileMarkdownContent(
    markdown: String,
    colors: DingPinColors,
    modifier: Modifier = Modifier,
    collapsible: Boolean = false,
    onCopyCode: ((String) -> Unit)? = null
) {
    val context = LocalContext.current
    val normalized = remember(markdown) { markdown.replace("\r\n", "\n").replace("\r", "\n").trim() }
    val blocks = remember(normalized) { parseMarkdownBlocks(normalized) }
    val shouldCollapse = remember(normalized, blocks, collapsible) {
        collapsible && (normalized.length > 420 || blocks.size > 6 || normalized.count { it == '\n' } >= 8)
    }
    var expanded by remember(normalized, collapsible) { mutableStateOf(false) }

    val visibleBlocks = remember(blocks, shouldCollapse, expanded) {
        if (shouldCollapse && !expanded) {
            blocks.take(3)
        } else {
            blocks
        }
    }

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        visibleBlocks.forEach { block ->
            when (block) {
                is MdBlock.Heading -> {
                    val fontSize = when (block.level) {
                        1 -> 17.sp
                        2 -> 15.5.sp
                        else -> 14.5.sp
                    }
                    SelectionContainer {
                        Text(
                            text = buildMarkdownAnnotatedString(block.text, colors),
                            color = colors.ink,
                            fontSize = fontSize,
                            fontWeight = FontWeight.Bold,
                            lineHeight = (fontSize.value + 6f).sp
                        )
                    }
                }

                is MdBlock.Paragraph -> {
                    val capLines = if (shouldCollapse && !expanded && visibleBlocks.size == 1) 6 else Int.MAX_VALUE
                    SelectionContainer {
                        Text(
                            text = buildMarkdownAnnotatedString(block.text, colors),
                            color = colors.ink,
                            fontSize = 14.sp,
                            lineHeight = 20.5.sp,
                            maxLines = capLines,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }

                is MdBlock.Quote -> {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(IntrinsicSize.Min)
                            .clip(RoundedCornerShape(8.dp))
                            .background(colors.recessed)
                            .padding(end = 10.dp, top = 8.dp, bottom = 8.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .width(3.dp)
                                .fillMaxHeight()
                                .background(colors.azure.copy(alpha = 0.7f))
                        )
                        SelectionContainer {
                            Text(
                                text = buildMarkdownAnnotatedString(block.text, colors),
                                color = colors.muted,
                                fontSize = 13.5.sp,
                                lineHeight = 19.5.sp
                            )
                        }
                    }
                }

                is MdBlock.BulletList -> {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        block.items.forEach { item ->
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(7.dp),
                                verticalAlignment = Alignment.Top
                            ) {
                                Text(
                                    text = "•",
                                    color = colors.azure,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.Bold
                                )
                                SelectionContainer(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = buildMarkdownAnnotatedString(item, colors),
                                        color = colors.ink,
                                        fontSize = 14.sp,
                                        lineHeight = 20.sp
                                    )
                                }
                            }
                        }
                    }
                }

                is MdBlock.NumberedList -> {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        block.items.forEach { (num, item) ->
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.Top
                            ) {
                                Text(
                                    text = "$num.",
                                    color = colors.muted,
                                    fontSize = 13.5.sp,
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.SemiBold
                                )
                                SelectionContainer(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = buildMarkdownAnnotatedString(item, colors),
                                        color = colors.ink,
                                        fontSize = 14.sp,
                                        lineHeight = 20.sp
                                    )
                                }
                            }
                        }
                    }
                }

                is MdBlock.CodeBlock -> {
                    MarkdownCodeBlock(
                        language = block.language,
                        code = block.code,
                        colors = colors,
                        onCopy = {
                            if (onCopyCode != null) {
                                onCopyCode(block.code)
                            } else {
                                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                cm?.setPrimaryClip(ClipData.newPlainText("Tally Code", block.code))
                            }
                        }
                    )
                }

                is MdBlock.Table -> {
                    MarkdownTableBlock(
                        headers = block.headers,
                        rows = block.rows,
                        colors = colors
                    )
                }

                MdBlock.Divider -> {
                    HorizontalDivider(thickness = 0.8.dp, color = colors.border)
                }
            }
        }

        if (shouldCollapse) {
            Text(
                text = if (expanded) tr("detail.collapse") else tr("detail.expand"),
                color = colors.azure,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .clickable { expanded = !expanded }
                    .padding(vertical = 2.dp, horizontal = 2.dp)
            )
        }
    }
}

@Composable
private fun MarkdownCodeBlock(
    language: String,
    code: String,
    colors: DingPinColors,
    onCopy: () -> Unit
) {
    Surface(
        color = colors.recessed,
        shape = RoundedCornerShape(10.dp),
        border = BorderStroke(0.8.dp, colors.border),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.subtle)
                    .padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = language.ifBlank { "CODE" }.uppercase(),
                    color = colors.muted,
                    fontSize = 10.5.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = tr("mobile.agent.copy_code"),
                    color = colors.azure,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { onCopy() }
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                )
            }
            HorizontalDivider(thickness = 0.6.dp, color = colors.border)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(10.dp)
            ) {
                SelectionContainer {
                    Text(
                        text = code,
                        color = colors.ink,
                        fontSize = 12.5.sp,
                        fontFamily = FontFamily.Monospace,
                        lineHeight = 18.sp
                    )
                }
            }
        }
    }
}

@Composable
private fun MarkdownTableBlock(
    headers: List<String>,
    rows: List<List<String>>,
    colors: DingPinColors
) {
    val columnCount = maxOf(headers.size, rows.maxOfOrNull { it.size } ?: 0).coerceAtLeast(1)
    val colWidths: List<Dp> = remember(headers, rows, columnCount) {
        (0 until columnCount).map { col ->
            val maxLen = maxOf(
                headers.getOrNull(col)?.length ?: 0,
                rows.maxOfOrNull { it.getOrNull(col)?.length ?: 0 } ?: 0
            )
            (maxLen.coerceIn(5, 22) * 9 + 24).coerceIn(78, 220).dp
        }
    }
    val totalWidth = remember(colWidths) { colWidths.fold(0.dp) { acc, w -> acc + w } }

    Surface(
        color = colors.recessed,
        shape = RoundedCornerShape(10.dp),
        border = BorderStroke(0.8.dp, colors.border),
        modifier = Modifier.fillMaxWidth()
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState())
        ) {
            Column {
                Row(modifier = Modifier.background(colors.subtle)) {
                    for (col in 0 until columnCount) {
                        Text(
                            text = buildMarkdownAnnotatedString(headers.getOrNull(col).orEmpty(), colors),
                            color = colors.ink,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            lineHeight = 17.sp,
                            modifier = Modifier
                                .width(colWidths[col])
                                .padding(horizontal = 10.dp, vertical = 7.dp)
                        )
                    }
                }
                HorizontalDivider(modifier = Modifier.width(totalWidth), thickness = 0.8.dp, color = colors.borderStrong)

                rows.forEachIndexed { rowIndex, rowCells ->
                    Row(
                        modifier = Modifier.background(
                            if (rowIndex % 2 == 1) colors.subtle.copy(alpha = 0.45f) else colors.recessed
                        )
                    ) {
                        for (col in 0 until columnCount) {
                            SelectionContainer {
                                Text(
                                    text = buildMarkdownAnnotatedString(rowCells.getOrNull(col).orEmpty(), colors),
                                    color = colors.ink,
                                    fontSize = 12.5.sp,
                                    lineHeight = 18.sp,
                                    modifier = Modifier
                                        .width(colWidths[col])
                                        .padding(horizontal = 10.dp, vertical = 7.dp)
                                )
                            }
                        }
                    }
                    if (rowIndex < rows.lastIndex) {
                        HorizontalDivider(modifier = Modifier.width(totalWidth), thickness = 0.5.dp, color = colors.border)
                    }
                }
            }
        }
    }
}

private fun parseMarkdownBlocks(source: String): List<MdBlock> {
    if (source.isBlank()) return emptyList()
    val lines = source.split('\n')
    val result = mutableListOf<MdBlock>()
    var i = 0

    while (i < lines.size) {
        val raw = lines[i]
        val trimmed = raw.trim()

        if (trimmed.isEmpty()) {
            i++
            continue
        }

        // Fenced code block (auto-closes unclosed trailing fence cleanly)
        if (trimmed.startsWith("```")) {
            val lang = trimmed.removePrefix("```").trim()
            val codeLines = mutableListOf<String>()
            i++
            while (i < lines.size) {
                if (lines[i].trim().startsWith("```")) {
                    i++
                    break
                }
                codeLines.add(lines[i])
                i++
            }
            result.add(MdBlock.CodeBlock(lang, codeLines.joinToString("\n").trimEnd()))
            continue
        }

        // Horizontal rule
        if (HR_REGEX.matches(trimmed)) {
            result.add(MdBlock.Divider)
            i++
            continue
        }

        // Heading
        val headingMatch = HEADING_REGEX.matchEntire(trimmed)
        if (headingMatch != null) {
            result.add(MdBlock.Heading(headingMatch.groupValues[1].length, headingMatch.groupValues[2].trim()))
            i++
            continue
        }

        // GFM table (header line with '|' + separator row on next line)
        if (raw.contains('|') && i + 1 < lines.size && TABLE_SEPARATOR_REGEX.matches(lines[i + 1])) {
            val headers = splitTableRow(raw)
            i += 2
            val tableRows = mutableListOf<List<String>>()
            while (i < lines.size && lines[i].contains('|') && lines[i].isNotBlank()) {
                if (!TABLE_SEPARATOR_REGEX.matches(lines[i])) {
                    tableRows.add(splitTableRow(lines[i]))
                }
                i++
            }
            if (headers.isNotEmpty()) {
                result.add(MdBlock.Table(headers, tableRows))
                continue
            }
        }

        // Blockquote
        if (trimmed.startsWith(">")) {
            val quoteLines = mutableListOf<String>()
            while (i < lines.size && lines[i].trim().startsWith(">")) {
                quoteLines.add(lines[i].trim().removePrefix(">").trimStart())
                i++
            }
            result.add(MdBlock.Quote(quoteLines.joinToString("\n")))
            continue
        }

        // Bullet list
        if (trimmed.startsWith("- ") || trimmed.startsWith("* ") || trimmed.startsWith("+ ")) {
            val items = mutableListOf<String>()
            while (i < lines.size) {
                val t = lines[i].trim()
                if (t.startsWith("- ") || t.startsWith("* ") || t.startsWith("+ ")) {
                    items.add(t.substring(2).trim())
                    i++
                } else {
                    break
                }
            }
            result.add(MdBlock.BulletList(items))
            continue
        }

        // Ordered list
        val firstOrderedMatch = ORDERED_ITEM_REGEX.matchEntire(trimmed)
        if (firstOrderedMatch != null) {
            val items = mutableListOf(firstOrderedMatch.groupValues[1] to firstOrderedMatch.groupValues[2].trim())
            i++
            while (i < lines.size) {
                val nextMatch = ORDERED_ITEM_REGEX.matchEntire(lines[i].trim()) ?: break
                items.add(nextMatch.groupValues[1] to nextMatch.groupValues[2].trim())
                i++
            }
            result.add(MdBlock.NumberedList(items))
            continue
        }

        // Paragraph: coalesce consecutive plain lines until next block syntax
        val paraLines = mutableListOf<String>()
        while (i < lines.size) {
            val cur = lines[i]
            val curTrim = cur.trim()
            if (curTrim.isEmpty() ||
                curTrim.startsWith("```") ||
                HR_REGEX.matches(curTrim) ||
                HEADING_REGEX.matches(curTrim) ||
                curTrim.startsWith(">") ||
                curTrim.startsWith("- ") ||
                curTrim.startsWith("* ") ||
                curTrim.startsWith("+ ") ||
                ORDERED_ITEM_REGEX.matches(curTrim) ||
                (cur.contains('|') && i + 1 < lines.size && TABLE_SEPARATOR_REGEX.matches(lines[i + 1]))
            ) {
                break
            }
            paraLines.add(curTrim)
            i++
        }
        if (paraLines.isNotEmpty()) {
            result.add(MdBlock.Paragraph(paraLines.joinToString("\n")))
        } else {
            result.add(MdBlock.Paragraph(trimmed))
            i++
        }
    }
    return result
}

private fun splitTableRow(line: String): List<String> {
    var s = line.trim()
    if (s.startsWith("|")) s = s.substring(1)
    if (s.endsWith("|")) s = s.substring(0, s.length - 1)
    val cells = mutableListOf<String>()
    val current = StringBuilder()
    var inBacktick = false
    var i = 0
    while (i < s.length) {
        val ch = s[i]
        if (ch == '\\' && i + 1 < s.length) {
            current.append(s[i + 1])
            i += 2
            continue
        }
        if (ch == '`') {
            inBacktick = !inBacktick
            current.append(ch)
        } else if (ch == '|' && !inBacktick) {
            cells.add(current.toString().trim())
            current.clear()
        } else {
            current.append(ch)
        }
        i++
    }
    cells.add(current.toString().trim())
    return cells
}

private fun buildMarkdownAnnotatedString(text: String, colors: DingPinColors): AnnotatedString {
    return buildAnnotatedString {
        var i = 0
        val n = text.length
        while (i < n) {
            // Backslash escape
            if (text[i] == '\\' && i + 1 < n) {
                append(text[i + 1])
                i += 2
                continue
            }

            // Inline code `...`
            if (text[i] == '`') {
                val close = text.indexOf('`', i + 1)
                if (close > i + 1) {
                    pushStyle(
                        SpanStyle(
                            fontFamily = FontFamily.Monospace,
                            background = colors.recessed,
                            color = colors.azure,
                            fontSize = 13.sp
                        )
                    )
                    append(text.substring(i + 1, close))
                    pop()
                    i = close + 1
                    continue
                }
            }

            // Markdown link [label](url)
            if (text[i] == '[') {
                val closeBracket = text.indexOf(']', i + 1)
                if (closeBracket > i + 1 && closeBracket + 1 < n && text[closeBracket + 1] == '(') {
                    val closeParen = text.indexOf(')', closeBracket + 2)
                    if (closeParen > closeBracket + 2) {
                        val label = text.substring(i + 1, closeBracket)
                        pushStyle(
                            SpanStyle(
                                color = colors.azure,
                                fontWeight = FontWeight.Medium,
                                textDecoration = TextDecoration.Underline
                            )
                        )
                        append(buildMarkdownAnnotatedString(label, colors))
                        pop()
                        i = closeParen + 1
                        continue
                    }
                }
            }

            // Bold **...** or __...__
            if (i + 1 < n && ((text[i] == '*' && text[i + 1] == '*') || (text[i] == '_' && text[i + 1] == '_'))) {
                val delim = text.substring(i, i + 2)
                val close = text.indexOf(delim, i + 2)
                if (close > i + 2) {
                    pushStyle(SpanStyle(fontWeight = FontWeight.Bold))
                    append(buildMarkdownAnnotatedString(text.substring(i + 2, close), colors))
                    pop()
                    i = close + 2
                    continue
                }
            }

            // Strikethrough ~~...~~
            if (i + 1 < n && text[i] == '~' && text[i + 1] == '~') {
                val close = text.indexOf("~~", i + 2)
                if (close > i + 2) {
                    pushStyle(SpanStyle(textDecoration = TextDecoration.LineThrough, color = colors.muted))
                    append(buildMarkdownAnnotatedString(text.substring(i + 2, close), colors))
                    pop()
                    i = close + 2
                    continue
                }
            }

            // Italic *...* or _..._
            if (text[i] == '*' || text[i] == '_') {
                val marker = text[i]
                val prevAlnum = i > 0 && text[i - 1].isLetterOrDigit()
                if (!(marker == '_' && prevAlnum)) {
                    val close = text.indexOf(marker, i + 1)
                    val validClose = close > i + 1 &&
                        !(marker == '_' && close + 1 < n && text[close + 1].isLetterOrDigit())
                    if (validClose) {
                        pushStyle(SpanStyle(fontStyle = FontStyle.Italic))
                        append(buildMarkdownAnnotatedString(text.substring(i + 1, close), colors))
                        pop()
                        i = close + 1
                        continue
                    }
                }
            }

            append(text[i])
            i++
        }
    }
}
