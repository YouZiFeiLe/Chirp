package cn.youzifeile.chirp.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R

@Composable
internal fun SearchField(value: String, hint: String, autoFocus: Boolean = false, change: (String) -> Unit) {
    val clear = Color.Transparent
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val focus = LocalFocusManager.current
    val requester = remember { FocusRequester() }
    val focused = remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(24.dp)
    Surface(
        Modifier.fillMaxWidth().chirpShadow(shape, elevation = if (palette.dark) 0.dp else 1.dp),
        shape = shape,
        color = colors.surfaceContainerLow,
        border = if (focused.value) BorderStroke(1.5.dp, colors.primary) else palette.cardBorder,
    ) {
        TextField(
            value = value,
            onValueChange = { if (it.length <= 256) change(it) },
            modifier = Modifier.fillMaxWidth().focusRequester(requester).onFocusChanged { focused.value = it.isFocused },
            singleLine = true,
            keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { focus.clearFocus() }),
            shape = shape,
            placeholder = { Text(hint, color = colors.onSurfaceVariant) },
            colors = TextFieldDefaults.colors(
                unfocusedContainerColor = clear,
                focusedContainerColor = clear,
                unfocusedIndicatorColor = clear,
                focusedIndicatorColor = clear,
                disabledIndicatorColor = clear,
            ),
            leadingIcon = { Glyph(R.drawable.ic_search, tint = if (focused.value) colors.primary else colors.onSurfaceVariant) },
            trailingIcon = {
                if (value.isNotEmpty()) IconButton({
                    if (!autoFocus) focus.clearFocus()
                    change("")
                }) {
                    Glyph(R.drawable.ic_close, label = stringResource(R.string.clear_search), tint = colors.onSurfaceVariant)
                }
            },
        )
    }
    LaunchedEffect(autoFocus) { if (autoFocus) requester.requestFocus() }
}
