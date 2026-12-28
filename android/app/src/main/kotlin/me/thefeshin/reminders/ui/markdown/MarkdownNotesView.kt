package me.thefeshin.reminders.ui.markdown

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckBox
import androidx.compose.material.icons.outlined.CheckBoxOutlineBlank
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import me.thefeshin.reminders.core.MDAlignment
import me.thefeshin.reminders.core.MDBlock
import me.thefeshin.reminders.core.MDListItem
import me.thefeshin.reminders.core.MDListKind
import me.thefeshin.reminders.core.MDParser
import me.thefeshin.reminders.core.MDTable
import me.thefeshin.reminders.ui.theme.WrTheme

/**
 * Renders decoded markdown notes parsed by `:core`'s [MDParser] into native Compose views,
 * matching `ios/WorkReminders/SharedUI/MarkdownNotesView.swift`.
 */
@Composable
fun MarkdownNotesView(
    notes: String,
    onCopy: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val blocks = remember(notes) { MDParser.parse(notes) }
    val colors = WrTheme.colors

    SelectionContainer(modifier = modifier.fillMaxWidth()) {
        MdBlocksColumn(
            blocks = blocks,
            listDepth = 0,
            textColor = colors.ink.copy(alpha = 0.92f),
            headingColor = colors.ink,
            onCopy = onCopy
        )
    }
}

@Composable
private fun MdBlocksColumn(
    blocks: List<MDBlock>,
    listDepth: Int,
    textColor: Color,
    headingColor: Color,
    onCopy: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        blocks.forEach { block ->
            when (block) {
                is MDBlock.Heading -> MdHeading(
                    level = block.level,
                    text = block.text,
                    headingColor = headingColor
                )
                is MDBlock.Paragraph -> MdParagraph(
                    lines = block.lines,
                    textColor = textColor
                )
                is MDBlock.Command -> MdCommandBox(
                    command = block.command,
                    onCopy = onCopy
                )
                is MDBlock.CodeBlock -> MdCodeBox(
                    language = block.language,
                    code = block.code,
                    onCopy = onCopy
                )
                is MDBlock.ListBlock -> MdList(
                    kind = block.kind,
                    items = block.items,
                    depth = listDepth,
                    textColor = textColor,
                    headingColor = headingColor,
                    onCopy = onCopy
                )
                is MDBlock.Quote -> MdQuote(
                    blocks = block.blocks,
                    listDepth = listDepth,
                    onCopy = onCopy
                )
                MDBlock.Rule -> HorizontalDivider(
                    modifier = Modifier.padding(vertical = 3.dp),
                    thickness = 1.dp,
                    color = WrTheme.colors.hairline
                )
                is MDBlock.Table -> MdTableView(
                    table = block.table,
                    textColor = textColor,
                    headingColor = headingColor
                )
                is MDBlock.Image -> MdImageLink(
                    alt = block.alt,
                    url = block.url
                )
            }
        }
    }
}

@Composable
private fun inlineColors(textColor: Color): MarkdownInlineColors {
    val colors = WrTheme.colors
    return remember(textColor, colors) {
        MarkdownInlineColors(
            text = textColor,
            accent = colors.accent,
            codeText = colors.ink,
            codeBackground = colors.raised
        )
    }
}

@Composable
private fun MdHeading(
    level: Int,
    text: String,
    headingColor: Color
) {
    val colors = WrTheme.colors
    val effectiveColor = if (level <= 3) headingColor else colors.muted
    val style = when (level) {
        1 -> TextStyle(fontSize = 19.sp, lineHeight = 25.sp, fontWeight = FontWeight.Bold)
        2 -> TextStyle(fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.Bold)
        3 -> TextStyle(fontSize = 14.5.sp, lineHeight = 20.sp, fontWeight = FontWeight.Bold)
        else -> TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
    }
    val annotated = remember(text, effectiveColor, colors) {
        MarkdownInline.parse(text, MarkdownInlineColors(effectiveColor, colors.accent, colors.ink, colors.raised))
    }
    Text(
        text = annotated,
        style = style,
        color = effectiveColor,
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = if (level <= 2) 2.dp else 0.dp)
    )
}

@Composable
private fun MdParagraph(
    lines: List<String>,
    textColor: Color
) {
    val ic = inlineColors(textColor)
    val annotated = remember(lines, ic) { MarkdownInline.parseParagraph(lines, ic) }
    Text(
        text = annotated,
        fontSize = 14.sp,
        lineHeight = 21.sp,
        color = textColor,
        modifier = Modifier.fillMaxWidth()
    )
}

@Composable
private fun MdCopyButton(
    textToCopy: String,
    onCopy: (String) -> Unit
) {
    val colors = WrTheme.colors
    val haptic = LocalHapticFeedback.current
    var copied by remember { mutableStateOf(false) }

    LaunchedEffect(copied) {
        if (copied) {
            delay(1500)
            copied = false
        }
    }

    Row(
        modifier = Modifier
            .clip(CircleShape)
            .background(if (copied) colors.accent.copy(alpha = 0.14f) else colors.card)
            .clickable {
                onCopy(textToCopy)
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                copied = true
            }
            .padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Icon(
            imageVector = if (copied) Icons.Rounded.Check else Icons.Outlined.ContentCopy,
            contentDescription = if (copied) "Copied" else "Copy",
            tint = if (copied) colors.accent else colors.muted,
            modifier = Modifier.size(13.dp)
        )
        Text(
            text = if (copied) "Copied" else "Copy",
            fontSize = 12.sp,
            fontWeight = if (copied) FontWeight.SemiBold else FontWeight.Medium,
            color = if (copied) colors.accent else colors.muted
        )
    }
}

@Composable
private fun MdCommandBox(
    command: String,
    onCopy: (String) -> Unit
) {
    val colors = WrTheme.colors
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.raised)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Text(
            text = command,
            fontFamily = FontFamily.Monospace,
            fontSize = 13.sp,
            lineHeight = 18.sp,
            color = colors.ink,
            modifier = Modifier.weight(1f)
        )
        MdCopyButton(textToCopy = command, onCopy = onCopy)
    }
}

@Composable
private fun MdCodeBox(
    language: String?,
    code: String,
    onCopy: (String) -> Unit
) {
    val colors = WrTheme.colors
    val shape = RoundedCornerShape(12.dp)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.raised)
            .border(0.5.dp, colors.hairline.copy(alpha = 0.7f), shape)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (!language.isNullOrEmpty()) {
                Text(
                    text = language,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = colors.muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Spacer(modifier = Modifier.weight(1f))
            MdCopyButton(textToCopy = code, onCopy = onCopy)
        }

        HorizontalDivider(thickness = 1.dp, color = colors.hairline.copy(alpha = 0.75f))

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 12.dp, vertical = 10.dp)
        ) {
            Text(
                text = code,
                fontFamily = FontFamily.Monospace,
                fontSize = 13.sp,
                lineHeight = 19.sp,
                color = colors.ink,
                softWrap = false
            )
        }
    }
}

@Composable
private fun MdList(
    kind: MDListKind,
    items: List<MDListItem>,
    depth: Int,
    textColor: Color,
    headingColor: Color,
    onCopy: (String) -> Unit
) {
    val colors = WrTheme.colors
    val bullet = when (depth) {
        0 -> "•"
        1 -> "◦"
        else -> "▪"
    }
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        items.forEachIndexed { index, item ->
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (item.isTask) {
                        Icon(
                            imageVector = if (item.isChecked) {
                                Icons.Outlined.CheckBox
                            } else {
                                Icons.Outlined.CheckBoxOutlineBlank
                            },
                            contentDescription = if (item.isChecked) "Completed task" else "Incomplete task",
                            tint = if (item.isChecked) colors.accent else colors.muted,
                            modifier = Modifier
                                .padding(top = 2.dp)
                                .size(17.dp)
                        )
                    } else {
                        when (kind) {
                            MDListKind.Unordered -> {
                                Text(
                                    text = bullet,
                                    fontSize = 14.sp,
                                    lineHeight = 20.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = colors.muted,
                                    textAlign = TextAlign.Center,
                                    modifier = Modifier.widthIn(min = 12.dp)
                                )
                            }
                            is MDListKind.Ordered -> {
                                Text(
                                    text = "${kind.start + index}.",
                                    fontSize = 14.sp,
                                    lineHeight = 20.sp,
                                    style = TextStyle(fontFeatureSettings = "tnum"),
                                    color = colors.muted,
                                    textAlign = TextAlign.End,
                                    modifier = Modifier.widthIn(min = 20.dp)
                                )
                            }
                        }
                    }

                    val itemColor = if (item.isTask && item.isChecked) colors.muted else textColor
                    val ic = inlineColors(itemColor)
                    val annotated = remember(item.text, ic) { MarkdownInline.parse(item.text, ic) }
                    Text(
                        text = annotated,
                        fontSize = 14.sp,
                        lineHeight = 20.sp,
                        color = itemColor,
                        textDecoration = if (item.isTask && item.isChecked) TextDecoration.LineThrough else null,
                        modifier = Modifier.weight(1f)
                    )
                }

                if (item.children.isNotEmpty()) {
                    MdBlocksColumn(
                        blocks = item.children,
                        listDepth = depth + 1,
                        textColor = textColor,
                        headingColor = headingColor,
                        onCopy = onCopy,
                        modifier = Modifier.padding(start = 18.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun MdQuote(
    blocks: List<MDBlock>,
    listDepth: Int,
    onCopy: (String) -> Unit
) {
    val colors = WrTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(IntrinsicSize.Min)
    ) {
        Box(
            modifier = Modifier
                .width(3.dp)
                .fillMaxHeight()
                .clip(RoundedCornerShape(1.5.dp))
                .background(colors.muted.copy(alpha = 0.45f))
        )
        Spacer(modifier = Modifier.width(10.dp))
        MdBlocksColumn(
            blocks = blocks,
            listDepth = listDepth,
            textColor = colors.muted,
            headingColor = colors.muted,
            onCopy = onCopy,
            modifier = Modifier.padding(vertical = 2.dp)
        )
    }
}

@Composable
private fun MdTableView(
    table: MDTable,
    textColor: Color,
    headingColor: Color
) {
    val colors = WrTheme.colors
    val shape = RoundedCornerShape(10.dp)
    val colCount = table.headers.size
    if (colCount == 0) return

    val allRows = remember(table) { listOf(table.headers) + table.rows }
    val rowCount = allRows.size

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
    ) {
        Box(
            modifier = Modifier
                .clip(shape)
                .border(1.dp, colors.hairline, shape)
        ) {
            Layout(
                content = {
                    // Header background band (index 0)
                    Box(modifier = Modifier.background(colors.raised.copy(alpha = 0.7f)))
                    // Horizontal divider lines between rows (indices 1..rowCount-1)
                    repeat(rowCount - 1) {
                        Box(modifier = Modifier.background(colors.hairline))
                    }
                    // Cells in row-major order
                    allRows.forEachIndexed { rowIdx, row ->
                        val isHeader = rowIdx == 0
                        val cellColor = if (isHeader) headingColor else textColor
                        val ic = inlineColors(cellColor)
                        row.forEachIndexed { colIdx, cell ->
                            val align = table.alignments.getOrElse(colIdx) { MDAlignment.LEADING }
                            val textAlign = when (align) {
                                MDAlignment.LEADING -> TextAlign.Start
                                MDAlignment.CENTER -> TextAlign.Center
                                MDAlignment.TRAILING -> TextAlign.End
                            }
                            val boxAlign = when (align) {
                                MDAlignment.LEADING -> Alignment.CenterStart
                                MDAlignment.CENTER -> Alignment.Center
                                MDAlignment.TRAILING -> Alignment.CenterEnd
                            }
                            val annotated = remember(cell, ic) { MarkdownInline.parse(cell, ic) }
                            Box(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = if (isHeader) 8.dp else 7.dp),
                                contentAlignment = boxAlign
                            ) {
                                Text(
                                    text = annotated,
                                    fontSize = 13.5.sp,
                                    lineHeight = 19.sp,
                                    fontWeight = if (isHeader) FontWeight.SemiBold else FontWeight.Normal,
                                    color = cellColor,
                                    textAlign = textAlign
                                )
                            }
                        }
                    }
                }
            ) { measurables, constraints ->
                val dividerCount = rowCount - 1
                val cellStartIndex = 1 + dividerCount
                val cellMeasurables = measurables.subList(cellStartIndex, measurables.size)

                val unconstrained = Constraints(
                    minWidth = 0,
                    maxWidth = Constraints.Infinity,
                    minHeight = 0,
                    maxHeight = Constraints.Infinity
                )
                // Measure every cell exactly once and compute column widths + row heights.
                val placedCells = cellMeasurables.map { it.measure(unconstrained) }
                val colWidths = IntArray(colCount)
                val rowHeights = IntArray(rowCount)
                for (r in 0 until rowCount) {
                    for (c in 0 until colCount) {
                        val p = placedCells[r * colCount + c]
                        if (p.width > colWidths[c]) colWidths[c] = p.width
                        if (p.height > rowHeights[r]) rowHeights[r] = p.height
                    }
                }

                val totalWidth = colWidths.sum()
                val dividerHeight = 1.dp.roundToPx().coerceAtLeast(1)
                val totalHeight = rowHeights.sum() + dividerCount * dividerHeight

                val headerBgPlaceable = measurables[0].measure(
                    Constraints.fixed(totalWidth, rowHeights[0])
                )
                val dividerPlaceables = (0 until dividerCount).map { idx ->
                    measurables[1 + idx].measure(Constraints.fixed(totalWidth, dividerHeight))
                }

                layout(totalWidth, totalHeight) {
                    headerBgPlaceable.placeRelative(0, 0)
                    var y = 0
                    for (r in 0 until rowCount) {
                        if (r > 0) {
                            dividerPlaceables[r - 1].placeRelative(0, y)
                            y += dividerHeight
                        }
                        var x = 0
                        for (c in 0 until colCount) {
                            val cell = placedCells[r * colCount + c]
                            val align = table.alignments.getOrElse(c) { MDAlignment.LEADING }
                            val cx = when (align) {
                                MDAlignment.LEADING -> x
                                MDAlignment.CENTER -> x + (colWidths[c] - cell.width) / 2
                                MDAlignment.TRAILING -> x + (colWidths[c] - cell.width)
                            }
                            val cy = y + (rowHeights[r] - cell.height) / 2
                            cell.placeRelative(cx, cy)
                            x += colWidths[c]
                        }
                        y += rowHeights[r]
                    }
                }
            }
        }
    }
}

@Composable
private fun MdImageLink(
    alt: String,
    url: String
) {
    val colors = WrTheme.colors
    val uriHandler = LocalUriHandler.current
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable {
                try {
                    uriHandler.openUri(url)
                } catch (_: Throwable) {
                    // Ignore malformed or unhandled URI.
                }
            }
            .padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Icon(
            imageVector = Icons.Outlined.Image,
            contentDescription = null,
            tint = colors.accent,
            modifier = Modifier.size(16.dp)
        )
        Text(
            text = alt.ifEmpty { url },
            fontSize = 14.sp,
            color = colors.accent,
            textDecoration = TextDecoration.Underline,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )
    }
}
