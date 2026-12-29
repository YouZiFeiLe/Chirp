package cn.youzifeile.chirp.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Transition
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.updateTransition
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.withFrameNanos
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import kotlin.math.roundToInt

private val pageEasing = CubicBezierEasing(.24f, .08f, .16f, 1f)
private val pageSlide = tween<Float>(260, easing = pageEasing)
private val tabSlide = tween<Float>(220, easing = pageEasing)

private class PageLayers<T>(initial: T) {
    var visible = listOf(initial)
}

/** An interrupted transition can still be showing part of the first page beneath the second. */
@Composable
private fun <T> Transition<T>.visiblePages(depth: ((T) -> Int)? = null): List<T> {
    val history = remember(this) { PageLayers(currentState) }
    val visible = history.visible
    val target = targetState
    val pages = when {
        currentState == target && visible.size > 1 -> listOf(target)
        target in visible -> visible
        depth == null -> visible + target
        else -> (visible + target).sortedBy(depth)
    }
    if (pages !== visible) SideEffect { history.visible = pages }
    return pages
}

/** Slide only the selected tabs, without starting loads for tabs skipped along the way. */
@Composable
internal fun <T : Comparable<T>> TabContent(
    targetState: T, modifier: Modifier, label: String, content: @Composable (T) -> Unit,
) {
    val transition = updateTransition(targetState, label)
    val tabs = transition.visiblePages()
    val slides = (1 until tabs.size).map { index ->
        transition.animateFloat({ tabSlide }) { if (tabs.indexOf(it) >= index) 1f else 0f }
    }
    Layout(
        modifier = modifier.clipToBounds(),
        content = {
            for (tab in tabs) key(tab) {
                Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface)) { content(tab) }
            }
        },
    ) { children, bounds ->
        val pages = children.map { it.measure(bounds) }
        val width = bounds.maxWidth
        layout(width, bounds.maxHeight) {
            // Each arriving tab pushes the previous group as a unit. Round the shared
            // edge once so even a reversal on an odd-width screen can't open a seam.
            var x = 0
            for (i in tabs.lastIndex downTo 1) {
                val direction = if (tabs[i] > tabs[i - 1]) 1 else -1
                val progress = slides[i - 1].value.coerceIn(0f, 1f)
                x -= direction * (width * progress).roundToInt()
                pages[i].placeRelativeWithLayer(x + direction * width, 0, zIndex = i.toFloat())
            }
            pages.first().placeRelativeWithLayer(x, 0)
        }
    }
}

/** Slide a detail over its stationary parent. The same surface moves back on pop. */
@Composable
internal fun <T> DetailContent(
    targetState: T, label: String, depth: (T) -> Int,
    modifier: Modifier = Modifier, vertical: (T) -> Boolean = { false },
    content: @Composable (T) -> Unit,
) {
    val transition = updateTransition(targetState, label)
    val pages = transition.visiblePages(depth)
    val direction = if (LocalLayoutDirection.current == LayoutDirection.Ltr) 1f else -1f
    Box(modifier.fillMaxSize().clipToBounds()) {
        pages.forEachIndexed { index, page ->
            key(page) {
                val layer = if (index == 0) Modifier else {
                    val offset by transition.animateFloat({ pageSlide }) {
                        if (pages.indexOf(it) >= index) 0f else 1f
                    }
                    val fromBottom = vertical(page)
                    Modifier.graphicsLayer {
                        val distance = offset.coerceIn(0f, 1f)
                        if (fromBottom) translationY = size.height * distance
                        else translationX = direction * size.width * distance
                    }
                }
                Box(Modifier.fillMaxSize().then(layer)) { content(page) }
            }
        }
    }
}

/** Equal-width tabs own the layout. Only the highlight moves, including on a mid-flight reversal. */
@Composable
internal fun SlidingTabRow(
    selectedIndex: Int,
    tabCount: Int,
    modifier: Modifier = Modifier,
    indicator: Modifier,
    content: @Composable RowScope.() -> Unit,
) {
    val position by animateFloatAsState(selectedIndex.toFloat(), tabSlide, label = "Tab indicator")
    val direction = if (LocalLayoutDirection.current == LayoutDirection.Ltr) 1f else -1f
    Box(modifier.fillMaxWidth()) {
        Spacer(
            Modifier.matchParentSize()
                .wrapContentWidth(Alignment.Start)
                .fillMaxWidth(1f / tabCount)
                .graphicsLayer { translationX = direction * size.width * position }
                .then(indicator),
        )
        Row(Modifier.fillMaxWidth().selectableGroup(), verticalAlignment = Alignment.CenterVertically, content = content)
    }
}

@Composable
internal fun DisclosureArrow(expanded: Boolean, tint: Color = LocalContentColor.current) {
    val rotation by animateFloatAsState(if (expanded) 180f else 0f, tween(200), label = "Disclosure arrow")
    Glyph(R.drawable.ic_expand_more, Modifier.size(18.dp).graphicsLayer { rotationZ = rotation }, tint = tint)
}

@Composable
internal fun DisclosureContent(
    expanded: Boolean, onExpanded: (suspend () -> Unit)? = null, content: @Composable () -> Unit,
) {
    AnimatedVisibility(
        visible = expanded,
        enter = expandVertically(tween(220), expandFrom = Alignment.Top) + fadeIn(tween(160)),
        exit = shrinkVertically(tween(180), shrinkTowards = Alignment.Top) + fadeOut(tween(130)),
    ) {
        content()
        if (onExpanded != null && expanded && transition.currentState == EnterExitState.Visible) {
            // Scroll only after the disclosure reaches its measured height, including reduced motion.
            LaunchedEffect(Unit) {
                withFrameNanos { }
                onExpanded()
            }
        }
    }
}
