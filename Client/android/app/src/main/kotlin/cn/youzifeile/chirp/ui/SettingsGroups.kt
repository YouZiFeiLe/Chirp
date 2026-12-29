package cn.youzifeile.chirp.ui

import androidx.annotation.DrawableRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.data.ClientLog
import cn.youzifeile.chirp.data.LogEvent

internal val LocalSettingRowPadding = staticCompositionLocalOf { 12.dp }

@Composable
private fun SettingsHeading(title: String?) {
    if (title != null) Text(
        title,
        Modifier
            .padding(start = 5.dp, top = 6.dp)
            .semantics { heading() },
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.onSurface,
    )
}

@Composable
internal fun SettingsCard(
    modifier: Modifier = Modifier,
    title: String? = null,
    containerColor: Color = MaterialTheme.colorScheme.surfaceContainerLow,
    border: BorderStroke? = if (containerColor == MaterialTheme.colorScheme.surfaceContainerLow) {
        LocalChirpPalette.current.cardBorder
    } else null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val shape = MaterialTheme.shapes.large
    val elevated = containerColor == MaterialTheme.colorScheme.surfaceContainerLow
    SettingsHeading(title)
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .then(if (elevated) Modifier.chirpShadow(shape) else Modifier),
        shape = shape,
        color = containerColor,
        contentColor = contentColorFor(containerColor),
        border = border,
    ) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            ProvideTextStyle(MaterialTheme.typography.bodyMedium) { content() }
        }
    }
}

/** Unified borderless rounded card with indented hairline dividers, aligned with Windows & Apple Salt. */
@Composable
internal fun SettingsGroup(title: String? = null, content: @Composable ColumnScope.() -> Unit) {
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val shape = MaterialTheme.shapes.large
    SettingsHeading(title)
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .chirpShadow(shape),
        shape = shape,
        color = colors.surfaceContainerLow,
        contentColor = colors.onSurface,
        border = palette.cardBorder,
    ) {
        Column(Modifier.fillMaxWidth()) {
            ProvideTextStyle(MaterialTheme.typography.bodyMedium) { content() }
        }
    }
}

@Composable
internal fun SettingsDivider(inset: Dp = 70.dp) {
    HorizontalDivider(
        modifier = Modifier.padding(start = inset, end = 16.dp),
        thickness = 0.5.dp,
        color = LocalChirpPalette.current.hairline,
    )
}

@Composable
internal fun SettingsDescription(text: String) {
    Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
internal fun SettingsDisclosure(
    @DrawableRes icon: Int,
    title: String,
    summary: String?,
    tone: ChirpTone = ChirpTone.Blue,
    gull: GullPose? = null,
    onExpanded: (suspend () -> Unit)? = null,
    action: (@Composable () -> Unit)? = null,
    expandedState: MutableState<Boolean> = rememberSaveable { mutableStateOf(false) },
    content: @Composable ColumnScope.() -> Unit,
) {
    var expanded by expandedState
    val header = @Composable {
        SettingRow(
            icon,
            title,
            summary,
            onClick = {
                expanded = !expanded
                ClientLog.current?.screen(LogEvent.disclosure, expanded)
            },
            expanded = expanded,
            tone = tone,
            supportingColor = if (tone == ChirpTone.Rose) LocalChirpTones.current.rose.ink
                else MaterialTheme.colorScheme.onSurfaceVariant,
            gull = gull,
        )
    }
    if (action == null) header()
    else Row(Modifier.fillMaxWidth().padding(end = 12.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Box(Modifier.weight(1f)) { header() }
        action()
    }
    DisclosureContent(expanded, onExpanded = onExpanded) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 16.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
            ProvideTextStyle(MaterialTheme.typography.bodyMedium) { content() }
        }
    }
}
