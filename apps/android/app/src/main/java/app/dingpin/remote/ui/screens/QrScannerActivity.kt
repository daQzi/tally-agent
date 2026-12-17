package app.dingpin.remote.ui.screens

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.FlashlightOff
import androidx.compose.material.icons.rounded.FlashlightOn
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.QrCodeScanner
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.ResultPoint
import com.google.zxing.common.HybridBinarizer
import com.journeyapps.barcodescanner.BarcodeCallback
import com.journeyapps.barcodescanner.BarcodeResult
import com.journeyapps.barcodescanner.BarcodeView
import com.journeyapps.barcodescanner.DefaultDecoderFactory
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import ren.onekb.openuu.L10n
import ren.onekb.openuu.tr

class QrScannerActivity : ComponentActivity() {

    private val delivered = AtomicBoolean(false)

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        )
        super.onCreate(savedInstanceState)

        setContent {
            QrScannerScreen(
                onCancel = {
                    setResult(RESULT_CANCELED)
                    finish()
                },
                onDecoded = { text ->
                    if (delivered.compareAndSet(false, true)) {
                        setResult(RESULT_OK, Intent().putExtra(EXTRA_QR_RESULT, text))
                        finish()
                    }
                }
            )
        }
    }

    companion object {
        const val EXTRA_QR_RESULT = "qr_result"
    }
}

@Composable
private fun QrScannerScreen(
    onCancel: () -> Unit,
    onDecoded: (String) -> Unit
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()

    var hasCameraPermission by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
                PackageManager.PERMISSION_GRANTED
        )
    }
    var torchOn by remember { mutableStateOf(false) }
    var barcodeViewRef by remember { mutableStateOf<BarcodeView?>(null) }

    val permLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasCameraPermission = granted
    }

    val albumLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.GetContent()
    ) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val decoded = withContext(Dispatchers.IO) {
                decodeQrFromUri(context, uri)
            }
            if (!decoded.isNullOrBlank()) {
                onDecoded(decoded.trim())
            } else {
                Toast.makeText(context, L10n.t("pair.scan_no_qr"), Toast.LENGTH_SHORT).show()
            }
        }
    }

    LaunchedEffect(Unit) {
        if (!hasCameraPermission) {
            permLauncher.launch(Manifest.permission.CAMERA)
        }
    }

    LaunchedEffect(torchOn, barcodeViewRef, hasCameraPermission) {
        if (hasCameraPermission) {
            runCatching { barcodeViewRef?.setTorch(torchOn) }
        }
    }

    DisposableEffect(lifecycleOwner, hasCameraPermission, barcodeViewRef) {
        val view = barcodeViewRef
        if (hasCameraPermission && view != null) {
            view.resume()
        }
        val observer = LifecycleEventObserver { _, event ->
            val currentView = barcodeViewRef ?: return@LifecycleEventObserver
            when (event) {
                Lifecycle.Event.ON_RESUME -> if (hasCameraPermission) currentView.resume()
                Lifecycle.Event.ON_PAUSE -> currentView.pause()
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            runCatching {
                barcodeViewRef?.setTorch(false)
                barcodeViewRef?.pause()
            }
        }
    }

    val sweepTransition = rememberInfiniteTransition(label = "qr_sweep")
    val sweepFraction by sweepTransition.animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(
            animation = tween(durationMillis = 2200, easing = LinearEasing),
            repeatMode = RepeatMode.Restart
        ),
        label = "qr_sweep_fraction"
    )

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF0A0C10))
    ) {
        if (hasCameraPermission) {
            AndroidView(
                factory = { ctx ->
                    BarcodeView(ctx).apply {
                        decoderFactory = DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE))
                        decodeContinuous(object : BarcodeCallback {
                            override fun barcodeResult(result: BarcodeResult?) {
                                val txt = result?.text?.trim().orEmpty()
                                if (txt.isNotEmpty()) {
                                    onDecoded(txt)
                                }
                            }

                            override fun possibleResultPoints(resultPoints: MutableList<ResultPoint>?) = Unit
                        })
                        barcodeViewRef = this
                        resume()
                    }
                },
                modifier = Modifier.fillMaxSize()
            )
        }

        // Translucent obsidian scrim with clear rounded viewfinder cutout & soft reticle sweep
        Canvas(
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen)
        ) {
            val boxSize = minOf(size.width * 0.68f, 260.dp.toPx())
            val left = (size.width - boxSize) / 2f
            val top = (size.height - boxSize) * 0.44f
            val cornerRadius = 22.dp.toPx()

            drawRect(color = Color(0x9E07080D))

            drawRoundRect(
                color = Color.Transparent,
                topLeft = Offset(left, top),
                size = Size(boxSize, boxSize),
                cornerRadius = CornerRadius(cornerRadius, cornerRadius),
                blendMode = BlendMode.Clear
            )

            // Crisp hairline border inside cutout
            drawRoundRect(
                color = Color(0x42F4F7FA),
                topLeft = Offset(left, top),
                size = Size(boxSize, boxSize),
                cornerRadius = CornerRadius(cornerRadius, cornerRadius),
                style = Stroke(width = 1.dp.toPx())
            )

            // Luminous Mist / Frost sweep band inside viewfinder (no red laser line)
            if (hasCameraPermission) {
                val bandHeight = 46.dp.toPx()
                val travel = (boxSize - 32.dp.toPx()).coerceAtLeast(1f)
                val bandY = top + 16.dp.toPx() + travel * sweepFraction
                drawRect(
                    brush = Brush.verticalGradient(
                        colors = listOf(
                            Color.Transparent,
                            Color(0x55E2E8F0),
                            Color(0x99F8FAFC),
                            Color.Transparent
                        ),
                        startY = bandY - bandHeight / 2f,
                        endY = bandY + bandHeight / 2f
                    ),
                    topLeft = Offset(left + 12.dp.toPx(), (bandY - bandHeight / 2f).coerceAtLeast(top)),
                    size = Size(
                        (boxSize - 24.dp.toPx()).coerceAtLeast(1f),
                        bandHeight.coerceAtMost(top + boxSize - bandY + bandHeight / 2f)
                    )
                )
            }

            // 4-corner rounded L-brackets
            val seg = 24.dp.toPx()
            val strokePx = 3.dp.toPx()
            val bracketColor = Color(0xFFF4F7FA)
            val r = cornerRadius
            val right = left + boxSize
            val bottom = top + boxSize

            val corners = Path().apply {
                // Top-left
                moveTo(left, top + seg)
                lineTo(left, top + r)
                quadraticTo(left, top, left + r, top)
                lineTo(left + seg, top)

                // Top-right
                moveTo(right - seg, top)
                lineTo(right - r, top)
                quadraticTo(right, top, right, top + r)
                lineTo(right, top + seg)

                // Bottom-left
                moveTo(left, bottom - seg)
                lineTo(left, bottom - r)
                quadraticTo(left, bottom, left + r, bottom)
                lineTo(left + seg, bottom)

                // Bottom-right
                moveTo(right - seg, bottom)
                lineTo(right - r, bottom)
                quadraticTo(right, bottom, right, bottom - r)
                lineTo(right, bottom - seg)
            }
            drawPath(
                path = corners,
                color = bracketColor,
                style = Stroke(width = strokePx, cap = StrokeCap.Round)
            )
        }

        // Top Fluid Obsidian header bar
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .statusBarsPadding()
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Surface(
                onClick = onCancel,
                shape = CircleShape,
                color = Color(0xCC161820),
                border = BorderStroke(0.75.dp, Color(0x2EFFFFFF)),
                modifier = Modifier.size(40.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                        contentDescription = tr("btn.back"),
                        tint = Color(0xFFF4F7FA),
                        modifier = Modifier.size(20.dp)
                    )
                }
            }

            Surface(
                color = Color(0xCC161820),
                shape = RoundedCornerShape(999.dp),
                border = BorderStroke(0.75.dp, Color(0x2EFFFFFF))
            ) {
                Text(
                    text = tr("pair.scan_title"),
                    color = Color(0xFFF4F7FA),
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
                )
            }

            Surface(
                onClick = { if (hasCameraPermission) torchOn = !torchOn },
                shape = CircleShape,
                color = if (torchOn) Color(0xFFF4F7FA) else Color(0xCC161820),
                border = BorderStroke(0.75.dp, Color(0x2EFFFFFF)),
                modifier = Modifier.size(40.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = if (torchOn) Icons.Rounded.FlashlightOn else Icons.Rounded.FlashlightOff,
                        contentDescription = tr("pair.scan_torch"),
                        tint = if (torchOn) Color(0xFF0A0C10) else Color(0xFFF4F7FA),
                        modifier = Modifier.size(19.dp)
                    )
                }
            }
        }

        // Camera permission missing center prompt
        if (!hasCameraPermission) {
            Surface(
                color = Color(0xEB151720),
                shape = RoundedCornerShape(18.dp),
                border = BorderStroke(0.75.dp, Color(0x2EFFFFFF)),
                modifier = Modifier
                    .align(Alignment.Center)
                    .padding(horizontal = 36.dp)
            ) {
                Column(
                    modifier = Modifier.padding(20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.QrCodeScanner,
                        contentDescription = null,
                        tint = Color(0xFFF4F7FA),
                        modifier = Modifier.size(32.dp)
                    )
                    Text(
                        text = tr("pair.scan_cam_perm_hint"),
                        color = Color(0xFFD0D5DD),
                        fontSize = 13.sp,
                        textAlign = TextAlign.Center
                    )
                    Button(
                        onClick = { permLauncher.launch(Manifest.permission.CAMERA) },
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = Color(0xFFF4F7FA),
                            contentColor = Color(0xFF0A0C10)
                        )
                    ) {
                        Text(tr("pair.scan_grant_cam"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }

        // Bottom guidance & Photos QR picker pill
        Column(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 24.dp, vertical = 28.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Text(
                text = tr("pair.scan_prompt"),
                color = Color(0xFFCBD5E1),
                fontSize = 13.sp,
                textAlign = TextAlign.Center,
                lineHeight = 19.sp
            )

            Surface(
                onClick = { albumLauncher.launch("image/*") },
                color = Color(0xD9161820),
                shape = RoundedCornerShape(999.dp),
                border = BorderStroke(0.85.dp, Color(0x38FFFFFF))
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 18.dp, vertical = 11.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.PhotoLibrary,
                        contentDescription = null,
                        tint = Color(0xFFF4F7FA),
                        modifier = Modifier.size(18.dp)
                    )
                    Text(
                        text = tr("pair.scan_album"),
                        color = Color(0xFFF4F7FA),
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }
    }
}

private fun decodeQrFromUri(context: android.content.Context, uri: Uri): String? {
    var bmp: Bitmap? = null
    return try {
        val optsBounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        context.contentResolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, optsBounds)
        }
        val maxEdge = maxOf(optsBounds.outWidth, optsBounds.outHeight)
        var sample = 1
        while (maxEdge > 0 && maxEdge / sample > 1600) {
            sample *= 2
        }
        val optsDecode = BitmapFactory.Options().apply { inSampleSize = sample }
        bmp = context.contentResolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, optsDecode)
        } ?: return null

        val width = bmp.width
        val height = bmp.height
        val pixels = IntArray(width * height)
        bmp.getPixels(pixels, 0, width, 0, 0, width, height)
        val source = RGBLuminanceSource(width, height, pixels)
        val binary = BinaryBitmap(HybridBinarizer(source))
        val hints = mapOf(
            DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
            DecodeHintType.TRY_HARDER to true
        )
        MultiFormatReader().decode(binary, hints)?.text
    } catch (_: Throwable) {
        null
    } finally {
        runCatching { bmp?.recycle() }
    }
}
