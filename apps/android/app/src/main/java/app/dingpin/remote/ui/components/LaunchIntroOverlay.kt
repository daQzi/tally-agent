package app.dingpin.remote.ui.components

import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.dingpin.remote.ui.theme.BrushedReelBackdrop
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.LocalDingPinColors
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import ren.onekb.openuu.tr

@Composable
fun LaunchIntroOverlay(onFinished: () -> Unit) {
    val colors = LocalDingPinColors.current
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val reduceMotion = remember(context) {
        runCatching {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        }.getOrDefault(false)
    }
    val entrance = remember { Animatable(if (reduceMotion) 1f else 0f) }
    val overlayAlpha = remember { Animatable(1f) }
    var didComplete by remember { mutableStateOf(false) }

    fun completeOnce() {
        if (!didComplete) {
            didComplete = true
            onFinished()
        }
    }

    BackHandler { completeOnce() }
    LaunchedEffect(lifecycleOwner) {
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            if (didComplete) return@repeatOnLifecycle
            overlayAlpha.snapTo(1f)
            withFrameNanos { }
            if (!reduceMotion) {
                launch { entrance.animateTo(1f, tween(durationMillis = 1050, easing = LinearEasing)) }
            }
            delay(if (reduceMotion) 450L else (BrushedReelTokens.launchMs - 250).toLong())
            if (reduceMotion) {
                delay(250L)
            } else {
                overlayAlpha.animateTo(0f, tween(durationMillis = 250))
            }
            completeOnce()
        }
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .graphicsLayer { alpha = overlayAlpha.value }
            .background(colors.canvas)
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { completeOnce() }
    ) {
        BrushedReelBackdrop(Modifier.fillMaxSize(), colors.isDark)
        val compact = maxHeight < 388.dp
        val width = minOf(334.dp, maxWidth * 0.78f, (maxHeight - 68.dp).coerceAtLeast(0.dp) * 0.78f)
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 16.dp),
            modifier = Modifier.align(Alignment.Center).fillMaxWidth().padding(bottom = 68.dp)
        ) {
            LaunchCamera(Modifier.size(width, width * 0.64f)) { entrance.value }
            Text("Tally", color = colors.ink, fontSize = if (compact) 28.sp else 38.sp, fontWeight = FontWeight.Medium)
            if (!compact) {
                Text(tr("app.tagline"), color = colors.muted, textAlign = TextAlign.Center,
                    modifier = Modifier.widthIn(max = 460.dp).padding(horizontal = 22.dp))
            }
        }
        Text(
            text = tr("intro.skip_mobile"),
            color = colors.ink,
            fontSize = 13.sp,
            textAlign = TextAlign.Center,
            modifier = Modifier.align(Alignment.BottomCenter).navigationBarsPadding()
                .padding(horizontal = BrushedReelTokens.pageMargin.dp, vertical = 25.dp)
        )
    }
}
