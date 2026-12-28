package me.thefeshin.reminders.model

import me.thefeshin.reminders.data.SwipeAction
import kotlin.math.abs

enum class SwipeOutcome {
    COMMIT,
    CANCEL
}

object SwipePhysics {
    const val COMMIT_THRESHOLD_FRACTION: Double = 0.40
    const val COMMIT_FLING_VELOCITY_DP: Double = 800.0
    const val RUBBER_BAND_START_FRACTION: Double = 0.60
    const val NONE_MAX_OFFSET_DP: Double = 12.0
    const val HORIZONTAL_LOCK_RATIO: Double = 1.5

    /**
     * Pure decision function matching `ios/WorkReminders/Shared/SwipeAction.swift`.
     * All quantities are in density-independent pixels (dp) / dp per second.
     */
    fun swipeOutcome(
        translationDp: Double,
        velocityDpPerSec: Double,
        widthDp: Double,
        action: SwipeAction
    ): SwipeOutcome {
        if (action == SwipeAction.NONE ||
            !widthDp.isFinite() || widthDp <= 0.0 ||
            !translationDp.isFinite() || !velocityDpPerSec.isFinite() ||
            translationDp == 0.0
        ) {
            return SwipeOutcome.CANCEL
        }

        val isRight = translationDp > 0.0
        val isOpposingFling = if (isRight) {
            velocityDpPerSec < -COMMIT_FLING_VELOCITY_DP
        } else {
            velocityDpPerSec > COMMIT_FLING_VELOCITY_DP
        }
        if (isOpposingFling) return SwipeOutcome.CANCEL

        val isCommitFling = if (isRight) {
            velocityDpPerSec > COMMIT_FLING_VELOCITY_DP
        } else {
            velocityDpPerSec < -COMMIT_FLING_VELOCITY_DP
        }
        if (isCommitFling) return SwipeOutcome.COMMIT

        if (abs(translationDp) >= widthDp * COMMIT_THRESHOLD_FRACTION) {
            return SwipeOutcome.COMMIT
        }
        return SwipeOutcome.CANCEL
    }

    fun shouldBeginHorizontalSwipe(dx: Double, dy: Double): Boolean {
        if (!dx.isFinite() || !dy.isFinite()) return false
        return abs(dx) > HORIZONTAL_LOCK_RATIO * abs(dy)
    }

    /**
     * Maps raw horizontal drag translation (in dp) to rendered card offset (in dp).
     */
    fun swipeVisualOffset(
        rawTranslationDp: Double,
        widthDp: Double,
        action: SwipeAction
    ): Double {
        if (!rawTranslationDp.isFinite() || !widthDp.isFinite() || widthDp <= 0.0 || rawTranslationDp == 0.0) {
            return 0.0
        }
        val sign = if (rawTranslationDp >= 0.0) 1.0 else -1.0
        val distance = abs(rawTranslationDp)

        if (action == SwipeAction.NONE) {
            val cap = NONE_MAX_OFFSET_DP
            val resisted = cap * distance / (distance + cap * 4.0)
            return sign * resisted
        }

        val limit = widthDp * RUBBER_BAND_START_FRACTION
        if (distance <= limit) {
            return rawTranslationDp
        }

        val excess = distance - limit
        val maxExtra = widthDp * 0.25
        val damped = (0.35 * excess * maxExtra) / (maxExtra + 0.35 * excess)
        return sign * (limit + damped)
    }
}

data class SwipeDemoSpec(
    val reminderId: String,
    val direction: Direction,
    val fraction: Double
) {
    enum class Direction {
        LEFT,
        RIGHT
    }

    companion object {
        /**
         * Parses `<reminder id>:<left|right>:<fraction 0-1>`.
         */
        fun parse(raw: String?): SwipeDemoSpec? {
            if (raw.isNullOrEmpty()) return null
            val lastColon = raw.lastIndexOf(':')
            if (lastColon <= 0) return null
            val fractionStr = raw.substring(lastColon + 1)
            val beforeFraction = raw.substring(0, lastColon)
            val prevColon = beforeFraction.lastIndexOf(':')
            if (prevColon <= 0) return null
            val dirStr = beforeFraction.substring(prevColon + 1).lowercase()
            val id = beforeFraction.substring(0, prevColon)

            val direction = when (dirStr) {
                "left" -> Direction.LEFT
                "right" -> Direction.RIGHT
                else -> return null
            }
            val fraction = fractionStr.toDoubleOrNull()?.takeIf { it.isFinite() } ?: return null
            if (id.isEmpty()) return null
            return SwipeDemoSpec(
                reminderId = id,
                direction = direction,
                fraction = fraction.coerceIn(0.0, 1.0)
            )
        }
    }
}
