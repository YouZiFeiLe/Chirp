package cn.youzifeile.chirp.ui

import android.content.ActivityNotFoundException
import android.content.Intent
import android.icu.text.MeasureFormat
import android.icu.text.NumberFormat
import android.icu.util.Measure
import android.icu.util.MeasureUnit
import android.provider.Settings
import android.widget.Toast
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.unit.dp
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.ClockReading
import cn.youzifeile.chirp.data.ClockStatus
import kotlin.math.abs

@Composable
private fun clockDifference(offsetMillis: Long): String {
    val locale = LocalConfiguration.current.locales[0]
    return remember(locale, offsetMillis) {
        val seconds = abs(offsetMillis / 1000.0)
        val difference = when {
            seconds >= 86_400 -> Measure(seconds / 86_400, MeasureUnit.DAY)
            seconds >= 3_600 -> Measure(seconds / 3_600, MeasureUnit.HOUR)
            seconds >= 60 -> Measure(seconds / 60, MeasureUnit.MINUTE)
            else -> Measure(seconds, MeasureUnit.SECOND)
        }
        val number = NumberFormat.getNumberInstance(locale).apply { maximumFractionDigits = 1 }
        MeasureFormat.getInstance(locale, MeasureFormat.FormatWidth.SHORT, number).format(difference)
    }
}

@Composable
private fun retryHint(reading: ClockReading): String {
    val seconds = reading.retryAtElapsed?.let { secondsUntil(it) } ?: 0
    return if (seconds > 0) stringResource(R.string.clock_retry_seconds, seconds)
    else stringResource(R.string.clock_retry_later)
}

@Composable
internal fun ClockNotice(reading: ClockReading, onRetry: () -> Unit) {
    val message = when (reading.status) {
        ClockStatus.Ready -> return
        ClockStatus.Checking -> stringResource(R.string.clock_checking)
        ClockStatus.Unavailable -> stringResource(R.string.clock_unavailable)
        ClockStatus.OutOfSync -> stringResource(
            if (reading.offsetMillis > 0) R.string.clock_ahead else R.string.clock_behind,
            clockDifference(reading.offsetMillis))
    }
    val context = LocalContext.current
    val colors = MaterialTheme.colorScheme
    val live = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
    if (reading.status == ClockStatus.Checking) {
        Surface(live.fillMaxWidth(), shape = MaterialTheme.shapes.medium, color = colors.primaryContainer) {
            Row(Modifier.padding(14.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp,
                    trackColor = colors.primary.copy(alpha = .18f))
                Text(message, style = MaterialTheme.typography.bodyMedium, color = colors.onPrimaryContainer)
            }
        }
        return
    }
    val settings = reading.status == ClockStatus.OutOfSync
    val tone = LocalChirpTones.current.amber
    Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.large, color = tone.container) {
        Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Note(R.drawable.ic_clock, message, live, color = tone.ink)
            FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                itemVerticalAlignment = Alignment.CenterVertically) {
                if (settings) Button(onClick = {
                    try {
                        context.startActivity(Intent(Settings.ACTION_DATE_SETTINGS))
                    } catch (_: ActivityNotFoundException) {
                        Toast.makeText(context, R.string.clock_settings_help, Toast.LENGTH_LONG).show()
                    } catch (_: SecurityException) {
                        Toast.makeText(context, R.string.clock_settings_help, Toast.LENGTH_LONG).show()
                    }
                }) { Text(stringResource(R.string.clock_settings)) }
                when {
                    !reading.canRetry -> Text(retryHint(reading),
                        style = MaterialTheme.typography.bodySmall, color = tone.ink)
                    settings -> TextButton(onRetry) { Text(stringResource(R.string.clock_retry)) }
                    else -> Button(onRetry, shape = MaterialTheme.shapes.medium) {
                        Glyph(R.drawable.ic_refresh, Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(stringResource(R.string.clock_retry))
                    }
                }
            }
        }
    }
}

@Composable
internal fun ClockFeedback(reading: ClockReading, retry: () -> Unit, dismiss: () -> Unit) {
    val title = when (reading.status) {
        ClockStatus.Ready -> R.string.clock_ready_title
        ClockStatus.Unavailable -> R.string.clock_unavailable_title
        ClockStatus.OutOfSync -> R.string.clock_incorrect_title
        ClockStatus.Checking -> R.string.clock_checking
    }
    val canRetry = reading.status == ClockStatus.Unavailable && reading.canRetry
    ChirpDialog(
        onDismissRequest = dismiss,
        title = { Text(stringResource(title)) },
        icon = if (reading.ready) R.drawable.ic_check else R.drawable.ic_clock,
        compactHeader = true,
        text = {
            when (reading.status) {
                ClockStatus.Ready, ClockStatus.Unavailable -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(if (reading.ready) R.string.clock_recovered else R.string.clock_retry_help),
                        Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                    if (!reading.ready && !canRetry) Detail(retryHint(reading))
                }
                ClockStatus.Checking -> Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    ActivityTrack()
                    Detail(stringResource(R.string.clock_check_continues))
                }
                ClockStatus.OutOfSync -> ClockNotice(reading, retry)
            }
        },
        dismissButton = if (canRetry) ({ TextButton(dismiss) { Text(stringResource(R.string.close)) } }) else null,
        confirmButton = {
            if (canRetry) Button(retry) { Text(stringResource(R.string.clock_retry)) }
            else TextButton(dismiss) { Text(stringResource(R.string.close)) }
        },
    )
}
