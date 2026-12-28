package me.thefeshin.reminders.ui.components

import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import me.thefeshin.reminders.data.SwipeAction
import me.thefeshin.reminders.model.SwipeDemoSpec
import me.thefeshin.reminders.model.SwipeOutcome
import me.thefeshin.reminders.model.SwipePhysics
import me.thefeshin.reminders.ui.theme.WrExtendedColors
import me.thefeshin.reminders.ui.theme.WrTheme
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

enum class SwipeRowBehavior {
    DISMISS_OFF_SCREEN,
    SPRING_BACK
}

data class SwipeRowAction(
    val kind: SwipeAction,
    val label: String,
    val icon: ImageVector?,
    val color: Color,
    val behavior: SwipeRowBehavior,
    val perform: () -> Unit
) {
    companion object {
        val NONE = SwipeRowAction(
            kind = SwipeAction.NONE,
            label = "",
            icon = null,
            color = Color.Transparent,
            behavior = SwipeRowBehavior.SPRING_BACK,
            perform = {}
        )

        fun forReminder(
            action: SwipeAction,
            colors: WrExtendedColors,
            onMarkDone: () -> Unit,
            onDelete: () -> Unit,
            onEdit: () -> Unit
        ): SwipeRowAction = when (action) {
            SwipeAction.MARK_DONE -> SwipeRowAction(
                kind = SwipeAction.MARK_DONE,
                label = "Mark Done",
                icon = Icons.Rounded.Check,
                color = colors.success,
                behavior = SwipeRowBehavior.DISMISS_OFF_SCREEN,
                perform = onMarkDone
            )
            SwipeAction.DELETE -> SwipeRowAction(
                kind = SwipeAction.DELETE,
                label = "Delete",
                icon = Icons.Outlined.Delete,
                color = colors.overdue,
                behavior = SwipeRowBehavior.DISMISS_OFF_SCREEN,
                perform = onDelete
            )
            SwipeAction.EDIT -> SwipeRowAction(
                kind = SwipeAction.EDIT,
                label = "Edit",
                icon = Icons.Outlined.Edit,
                color = colors.accent,
                behavior = SwipeRowBehavior.SPRING_BACK,
                perform = onEdit
            )
            SwipeAction.NONE -> NONE
        }

        fun restore(colors: WrExtendedColors, perform: () -> Unit): SwipeRowAction = SwipeRowAction(
            kind = SwipeAction.MARK_DONE,
            label = "Restore",
            icon = Icons.AutoMirrored.Rounded.Undo,
            color = colors.accent,
            behavior = SwipeRowBehavior.DISMISS_OFF_SCREEN,
            perform = perform
        )

        fun deletePermanently(colors: WrExtendedColors, perform: () -> Unit): SwipeRowAction = SwipeRowAction(
            kind = SwipeAction.DELETE,
            label = "Delete",
            icon = Icons.Outlined.Delete,
            color = colors.overdue,
            behavior = SwipeRowBehavior.DISMISS_OFF_SCREEN,
            perform = perform
        )
    }
}

/**
 * Custom directional-locked swipe row matching `ios/WorkReminders/SwipeableRow.swift`.
 *
 * The horizontal swipe gesture is attached ONLY to the header container (not the expanded
 * markdown/code/table body) and yields immediately to vertical drags so it never fights
 * `LazyColumn` scrolling or horizontal code/table scrolling.
 */
@Composable
fun SwipeableRow(
    isEnabled: Boolean,
    isExpanded: Boolean,
    leftAction: SwipeRowAction,
    rightAction: SwipeRowAction,
    resetKey: Any?,
    modifier: Modifier = Modifier,
    demoSpec: SwipeDemoSpec? = null,
    header: @Composable () -> Unit,
    expandedContent: @Composable () -> Unit
) {
    val colors = WrTheme.colors
    val density = LocalDensity.current
    val view = LocalView.current
    val scope = rememberCoroutineScope()

    val offsetPx = remember { Animatable(0f) }
    var rowWidthPx by remember { mutableFloatStateOf(0f) }
    var hasCrossedThreshold by remember { mutableStateOf(false) }
    var isCommitting by remember { mutableStateOf(false) }

    val latestEnabled by rememberUpdatedState(isEnabled)
    val latestLeft by rememberUpdatedState(leftAction)
    val latestRight by rememberUpdatedState(rightAction)
    val latestDemo by rememberUpdatedState(demoSpec)

    LaunchedEffect(resetKey) {
        isCommitting = false
        hasCrossedThreshold = false
        offsetPx.snapTo(0f)
    }

    LaunchedEffect(isEnabled) {
        if (!isEnabled && !isCommitting && offsetPx.value != 0f) {
            hasCrossedThreshold = false
            offsetPx.animateTo(0f, spring(stiffness = Spring.StiffnessMediumLow))
        }
    }

    val effectiveOffsetPx = if (demoSpec != null && rowWidthPx > 0f) {
        val sign = if (demoSpec.direction == SwipeDemoSpec.Direction.LEFT) -1f else 1f
        sign * rowWidthPx * demoSpec.fraction.toFloat()
    } else {
        offsetPx.value
    }

    val absOffsetPx = abs(effectiveOffsetPx)
    val isSwiping = absOffsetPx > 0.5f
    val effectiveCommitted = if (demoSpec != null) {
        val act = if (demoSpec.direction == SwipeDemoSpec.Direction.LEFT) leftAction else rightAction
        act.kind != SwipeAction.NONE && demoSpec.fraction >= SwipePhysics.COMMIT_THRESHOLD_FRACTION
    } else {
        hasCrossedThreshold
    }

    val shape = RoundedCornerShape(22.dp)
    val cardFillProgress = if (isExpanded) {
        1f
    } else {
        (absOffsetPx / with(density) { 16.dp.toPx() }).coerceIn(0f, 1f)
    }

    Box(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 10.dp)
            .onSizeChanged { rowWidthPx = it.width.toFloat() }
    ) {
        if (isSwiping) {
            SwipeActionBackground(
                offsetPx = effectiveOffsetPx,
                rowWidthPx = rowWidthPx,
                leftAction = leftAction,
                rightAction = rightAction,
                committed = effectiveCommitted,
                shape = shape,
                modifier = Modifier.matchParentSize()
            )
        }

        val cardColor = if (isExpanded) {
            colors.card
        } else if (isSwiping) {
            // Solid opaque card during swipe so the action color doesn't bleed through
            colors.card
        } else {
            Color.Transparent
        }

        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .offset { IntOffset(effectiveOffsetPx.roundToInt(), 0) },
            shape = shape,
            color = cardColor,
            tonalElevation = 0.dp,
            shadowElevation = if (!colors.isDark && cardFillProgress > 0f) {
                (if (isExpanded) 3.dp else 2.dp) * cardFillProgress
            } else {
                0.dp
            },
            border = if (colors.isDark && cardFillProgress > 0f) {
                BorderStroke(0.5.dp, colors.hairline.copy(alpha = cardFillProgress))
            } else {
                null
            }
        ) {
            Column(modifier = Modifier.fillMaxWidth()) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .pointerInput(Unit) {
                            awaitEachGesture {
                                val down = awaitFirstDown(requireUnconsumed = false)
                                if (!latestEnabled || isCommitting || latestDemo != null) return@awaitEachGesture
                                val touchSlop = viewConfiguration.touchSlop
                                var totalDx = 0f
                                var totalDy = 0f
                                var lockedHorizontal = false
                                val velocityTracker = VelocityTracker()
                                velocityTracker.addPosition(down.uptimeMillis, down.position)

                                while (true) {
                                    val event = awaitPointerEvent()
                                    val change = event.changes.firstOrNull { it.id == down.id } ?: break
                                    if (!change.pressed) {
                                        if (lockedHorizontal) {
                                            val widthDp = rowWidthPx / density.density
                                            val transDp = totalDx / density.density
                                            val velDp = velocityTracker.calculateVelocity().x / density.density
                                            val act = if (totalDx >= 0f) latestRight else latestLeft
                                            val outcome = SwipePhysics.swipeOutcome(
                                                translationDp = transDp.toDouble(),
                                                velocityDpPerSec = velDp.toDouble(),
                                                widthDp = widthDp.toDouble(),
                                                action = act.kind
                                            )
                                            if (outcome == SwipeOutcome.COMMIT) {
                                                if (!hasCrossedThreshold) {
                                                    hasCrossedThreshold = true
                                                    view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                                                }
                                                when (act.behavior) {
                                                    SwipeRowBehavior.SPRING_BACK -> {
                                                        hasCrossedThreshold = false
                                                        scope.launch {
                                                            offsetPx.animateTo(
                                                                0f,
                                                                spring(dampingRatio = 0.82f, stiffness = Spring.StiffnessMediumLow)
                                                            )
                                                        }
                                                        act.perform()
                                                    }
                                                    SwipeRowBehavior.DISMISS_OFF_SCREEN -> {
                                                        isCommitting = true
                                                        val sign = if (totalDx >= 0f) 1f else -1f
                                                        val target = sign * (maxOf(rowWidthPx, 900f) + 120f)
                                                        scope.launch {
                                                            offsetPx.animateTo(target, tween(durationMillis = 190))
                                                            act.perform()
                                                            delay(90)
                                                            isCommitting = false
                                                            hasCrossedThreshold = false
                                                            offsetPx.snapTo(0f)
                                                        }
                                                    }
                                                }
                                            } else {
                                                hasCrossedThreshold = false
                                                scope.launch {
                                                    offsetPx.animateTo(
                                                        0f,
                                                        spring(dampingRatio = 0.82f, stiffness = Spring.StiffnessMediumLow)
                                                    )
                                                }
                                            }
                                        }
                                        break
                                    }

                                    val delta = change.positionChange()
                                    totalDx += delta.x
                                    totalDy += delta.y
                                    velocityTracker.addPosition(change.uptimeMillis, change.position)

                                    if (!lockedHorizontal) {
                                        if (hypot(totalDx.toDouble(), totalDy.toDouble()) > touchSlop) {
                                            if (SwipePhysics.shouldBeginHorizontalSwipe(totalDx.toDouble(), totalDy.toDouble())) {
                                                lockedHorizontal = true
                                            } else {
                                                // Vertical scroll wins; yield immediately without consuming.
                                                break
                                            }
                                        }
                                    }

                                    if (lockedHorizontal) {
                                        change.consume()
                                        val widthDp = maxOf(1f, rowWidthPx / density.density)
                                        val act = if (totalDx >= 0f) latestRight else latestLeft
                                        val visualDp = SwipePhysics.swipeVisualOffset(
                                            rawTranslationDp = (totalDx / density.density).toDouble(),
                                            widthDp = widthDp.toDouble(),
                                            action = act.kind
                                        )
                                        scope.launch { offsetPx.snapTo((visualDp * density.density).toFloat()) }

                                        if (act.kind == SwipeAction.NONE) {
                                            hasCrossedThreshold = false
                                        } else {
                                            val crossed = abs(totalDx) >= rowWidthPx * SwipePhysics.COMMIT_THRESHOLD_FRACTION
                                            if (crossed && !hasCrossedThreshold) {
                                                hasCrossedThreshold = true
                                                view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                                            } else if (!crossed && hasCrossedThreshold) {
                                                hasCrossedThreshold = false
                                                view.performHapticFeedback(HapticFeedbackConstants.TEXT_HANDLE_MOVE)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(
                            start = 14.dp,
                            end = 14.dp,
                            top = 13.dp,
                            bottom = if (isExpanded) 0.dp else 13.dp
                        )
                ) {
                    header()
                }

                if (isExpanded) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(start = 14.dp, end = 14.dp, bottom = 13.dp)
                    ) {
                        expandedContent()
                    }
                }
            }
        }
    }
}

@Composable
private fun SwipeActionBackground(
    offsetPx: Float,
    rowWidthPx: Float,
    leftAction: SwipeRowAction,
    rightAction: SwipeRowAction,
    committed: Boolean,
    shape: RoundedCornerShape,
    modifier: Modifier = Modifier
) {
    val isRight = offsetPx > 0f
    val action = if (isRight) rightAction else leftAction
    if (action.kind == SwipeAction.NONE || action.icon == null) return

    val colors = WrTheme.colors
    val density = LocalDensity.current
    val revealedPx = abs(offsetPx).coerceAtMost(maxOf(rowWidthPx, abs(offsetPx)))
    val thresholdPx = maxOf(1f, rowWidthPx * SwipePhysics.COMMIT_THRESHOLD_FRACTION.toFloat())
    val progress = (revealedPx / thresholdPx).coerceIn(0f, 1f)
    val revealedDp = with(density) { revealedPx.toDp() }
    val badgeAlpha = ((revealedDp.value - 12f) / 34f).coerceIn(0f, 1f)

    val iconScale by animateFloatAsState(
        targetValue = if (committed) 1.24f else (0.85f + 0.15f * progress),
        animationSpec = spring(dampingRatio = 0.65f, stiffness = Spring.StiffnessMedium),
        label = "swipeIconScale"
    )

    Box(
        modifier = modifier
            .clip(shape)
            .background(action.color),
        contentAlignment = if (isRight) Alignment.CenterStart else Alignment.CenterEnd
    ) {
        Column(
            modifier = Modifier
                .width(revealedDp)
                .alpha(badgeAlpha)
                .padding(vertical = 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Icon(
                imageVector = action.icon,
                contentDescription = action.label,
                tint = colors.onAccent,
                modifier = Modifier
                    .size(20.dp)
                    .scale(iconScale)
            )
            Text(
                text = action.label,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                color = colors.onAccent,
                maxLines = 1,
                overflow = TextOverflow.Clip
            )
        }
    }
}
