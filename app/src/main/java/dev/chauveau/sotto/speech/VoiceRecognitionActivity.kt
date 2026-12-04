package dev.chauveau.sotto.speech

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognizerIntent
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import dev.chauveau.sotto.MainActivity
import dev.chauveau.sotto.SottoApplication
import dev.chauveau.sotto.cleanup.DictationContext
import dev.chauveau.sotto.storage.SottoSettings
import dev.chauveau.sotto.ui.theme.SottoColors
import dev.chauveau.sotto.ui.theme.SottoTheme
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Translucent bottom-sheet voice capture overlay serving:
 * 1. System RecognizerIntent.ACTION_RECOGNIZE_SPEECH requests (HeliBoard, FlorisBoard, Vanadium, OsmAnd)
 * 2. Quick Settings Tile "Dictate to Clipboard" mode (EXTRA_CLIPBOARD_MODE = true)
 */
class VoiceRecognitionActivity : ComponentActivity() {
    private val app: SottoApplication
        get() = application as SottoApplication

    private val isListening = mutableStateOf(false)
    private val isProcessing = mutableStateOf(false)
    private val statusText = mutableStateOf("Starting microphone...")
    private val resultText = mutableStateOf<String?>(null)
    private val elapsedSec = mutableIntStateOf(0)
    private var timerJob: Job? = null
    private var clipboardMode = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        clipboardMode = intent?.getBooleanExtra(EXTRA_CLIPBOARD_MODE, false) == true
        val prompt = intent?.getStringExtra(RecognizerIntent.EXTRA_PROMPT)

        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            Toast.makeText(this, "Grant Microphone permission in Sotto first", Toast.LENGTH_LONG).show()
            startActivity(Intent(this, MainActivity::class.java))
            setResult(RESULT_CANCELED)
            finish()
            return
        }

        setContent {
            val settings by app.preferences.settingsFlow.collectAsState(initial = SottoSettings())
            val amp by app.engineManager.amplitude.collectAsState()
            val micSilent by app.engineManager.micSilentWarning.collectAsState()
            val inputLabel by app.engineManager.activeInputLabel.collectAsState()

            SottoTheme(themePreference = settings.themePreference) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .clickable { cancelAndFinish() },
                    contentAlignment = Alignment.BottomCenter,
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                            .background(SottoColors.Background)
                            .border(1.dp, SottoColors.Border, RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                            .clickable(enabled = false) {}
                            .navigationBarsPadding()
                            .padding(20.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = prompt ?: if (clipboardMode) "Dictate to Clipboard" else "Sotto Voice Input",
                                    color = SottoColors.Foreground,
                                    fontWeight = FontWeight.SemiBold,
                                    fontSize = 16.sp,
                                )
                                Text(
                                    text = if (micSilent && isListening.value) {
                                        "Mic silent · check OS mic toggle"
                                    } else {
                                        buildString {
                                            append(statusText.value)
                                            if (!inputLabel.isNullOrBlank() && isListening.value) {
                                                append(" · $inputLabel")
                                            }
                                        }
                                    },
                                    color = if (micSilent && isListening.value) SottoColors.Danger else SottoColors.Muted,
                                    fontSize = 12.sp,
                                )
                            }
                            if (isListening.value) {
                                Text(
                                    text = "${elapsedSec.intValue / 60}:${(elapsedSec.intValue % 60).toString().padStart(2, '0')}",
                                    color = SottoColors.Accent,
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.SemiBold,
                                    fontSize = 13.sp,
                                )
                                Spacer(Modifier.width(8.dp))
                            }
                            IconButton(onClick = { cancelAndFinish() }) {
                                Icon(Icons.Rounded.Close, contentDescription = "Close", tint = SottoColors.Muted)
                            }
                        }

                        Spacer(Modifier.height(18.dp))

                        val finalResult = resultText.value
                        if (finalResult != null && clipboardMode) {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(SottoColors.Surface)
                                    .border(1.dp, SottoColors.Border, RoundedCornerShape(12.dp))
                                    .padding(14.dp),
                            ) {
                                Text(finalResult, color = SottoColors.Foreground, fontSize = 14.sp)
                            }
                            Spacer(Modifier.height(14.dp))
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                OutlinedButton(
                                    onClick = { startCapture() },
                                    modifier = Modifier.weight(1f),
                                ) {
                                    Text("Dictate again")
                                }
                                Button(
                                    onClick = {
                                        copyToClipboard(finalResult)
                                        finish()
                                    },
                                    modifier = Modifier.weight(1f),
                                    colors = ButtonDefaults.buttonColors(
                                        containerColor = SottoColors.Accent,
                                        contentColor = Color(0xFF111111),
                                    ),
                                ) {
                                    Icon(Icons.Rounded.ContentCopy, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(6.dp))
                                    Text("Copied · Done", fontWeight = FontWeight.SemiBold)
                                }
                            }
                        } else {
                            // Live amplitude bar strip
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(30.dp),
                                horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                val bars = 15
                                val mid = bars / 2f
                                for (i in 0 until bars) {
                                    val w = 1f - (kotlin.math.abs(i - mid) / mid) * 0.55f
                                    val h = if (isListening.value) (6f + amp * w * 24f).dp else 6.dp
                                    Box(
                                        modifier = Modifier
                                            .width(3.dp)
                                            .height(h)
                                            .clip(RoundedCornerShape(99.dp))
                                            .background(if (isListening.value) SottoColors.Accent else SottoColors.Border),
                                    )
                                }
                            }

                            Spacer(Modifier.height(16.dp))

                            Box(
                                modifier = Modifier
                                    .size(72.dp)
                                    .clip(CircleShape)
                                    .background(
                                        when {
                                            isListening.value -> SottoColors.Accent
                                            isProcessing.value -> SottoColors.SurfaceElevated
                                            else -> SottoColors.Foreground
                                        },
                                    )
                                    .clickable(enabled = !isProcessing.value) {
                                        if (isListening.value) finishCapture() else startCapture()
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                when {
                                    isProcessing.value -> CircularProgressIndicator(
                                        color = SottoColors.Accent,
                                        strokeWidth = 3.dp,
                                        modifier = Modifier.size(28.dp),
                                    )
                                    isListening.value -> Icon(
                                        Icons.Rounded.Stop,
                                        contentDescription = "Stop",
                                        tint = Color(0xFF111111),
                                        modifier = Modifier.size(30.dp),
                                    )
                                    else -> Icon(
                                        Icons.Rounded.Mic,
                                        contentDescription = "Listen",
                                        tint = SottoColors.OnForeground,
                                        modifier = Modifier.size(30.dp),
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        startCapture()
    }

    private fun startCapture() {
        resultText.value = null
        isProcessing.value = false
        lifecycleScope.launch {
            val started = app.engineManager.startListening(
                scope = lifecycleScope,
                handsFree = true,
                onAutoStop = {
                    lifecycleScope.launch { finishCapture() }
                },
            )
            if (!started) {
                statusText.value = "Microphone unavailable"
                return@launch
            }
            isListening.value = true
            statusText.value = "Listening... tap stop when done"
            val t0 = System.currentTimeMillis()
            timerJob?.cancel()
            timerJob = lifecycleScope.launch {
                while (isListening.value) {
                    elapsedSec.intValue = ((System.currentTimeMillis() - t0) / 1000L).toInt()
                    delay(250L)
                }
            }
        }
    }

    private fun finishCapture() {
        if (!isListening.value || isProcessing.value) return
        isListening.value = false
        isProcessing.value = true
        timerJob?.cancel()
        statusText.value = "Transcribing..."

        lifecycleScope.launch {
            val settings = app.preferences.currentSettings()
            val callingPkg = callingPackage ?: intent?.getStringExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE)
            val outcome = runCatching {
                app.engineManager.stopAndTranscribe(
                    context = DictationContext(
                        packageName = callingPkg,
                        tone = settings.toneForPackage(callingPkg),
                    ),
                ) { stage ->
                    statusText.value = stage
                }
            }.getOrElse { err ->
                isProcessing.value = false
                statusText.value = err.message ?: "Transcription failed"
                return@launch
            }

            isProcessing.value = false
            if (outcome.text.isBlank()) {
                statusText.value = "No speech detected · tap mic to retry"
                return@launch
            }

            if (clipboardMode) {
                copyToClipboard(outcome.text)
                resultText.value = outcome.text
                statusText.value = "Copied to clipboard (${outcome.asrMs} ms)"
            } else {
                val out = Intent().apply {
                    putStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS, arrayListOf(outcome.text))
                    putExtra(RecognizerIntent.EXTRA_CONFIDENCE_SCORES, floatArrayOf(1.0f))
                }
                setResult(RESULT_OK, out)
                finish()
            }
        }
    }

    private fun copyToClipboard(text: String) {
        val cm = getSystemService(ClipboardManager::class.java)
        cm?.setPrimaryClip(ClipData.newPlainText("Sotto dictation", text))
    }

    private fun cancelAndFinish() {
        timerJob?.cancel()
        app.engineManager.cancelListening()
        setResult(RESULT_CANCELED)
        finish()
    }

    override fun onDestroy() {
        timerJob?.cancel()
        if (isListening.value) app.engineManager.cancelListening()
        super.onDestroy()
    }

    companion object {
        const val EXTRA_CLIPBOARD_MODE = "dev.chauveau.sotto.EXTRA_CLIPBOARD_MODE"
    }
}
