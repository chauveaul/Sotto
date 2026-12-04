package dev.chauveau.sotto.speech

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.lifecycleScope
import dev.chauveau.sotto.SottoApplication
import dev.chauveau.sotto.storage.SottoSettings
import dev.chauveau.sotto.ui.theme.SottoColors
import dev.chauveau.sotto.ui.theme.SottoTheme
import kotlinx.coroutines.launch

/**
 * Offline voice-note transcriber invoked when sharing any audio file (.ogg, .m4a, .mp3, .wav)
 * from Signal, WhatsApp, Telegram, Element, or Recorder to Sotto.
 */
class TranscribeAudioActivity : ComponentActivity() {
    private val app: SottoApplication
        get() = application as SottoApplication

    private val isBusy = mutableStateOf(true)
    private val stageText = mutableStateOf("Preparing audio...")
    private val fileName = mutableStateOf("Voice note")
    private val transcript = mutableStateOf<String?>(null)
    private val timingBadge = mutableStateOf<String?>(null)
    private val errorText = mutableStateOf<String?>(null)

    @OptIn(ExperimentalMaterial3Api::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val audioUri = extractAudioUri(intent)
        if (audioUri == null) {
            Toast.makeText(this, "No audio file received.", Toast.LENGTH_SHORT).show()
            finish()
            return
        }

        fileName.value = resolveName(audioUri) ?: "Shared voice note"

        setContent {
            val settings by app.preferences.settingsFlow.collectAsState(initial = SottoSettings())
            SottoTheme(themePreference = settings.themePreference) {
                Scaffold(
                    containerColor = SottoColors.Background,
                    topBar = {
                        TopAppBar(
                            title = {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Rounded.GraphicEq, contentDescription = null, tint = SottoColors.Accent)
                                    Spacer(Modifier.width(8.dp))
                                    Text("Transcribe Voice Note", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
                                }
                            },
                            actions = {
                                IconButton(onClick = { finish() }) {
                                    Icon(Icons.Rounded.Close, contentDescription = "Close", tint = SottoColors.Muted)
                                }
                            },
                            colors = TopAppBarDefaults.topAppBarColors(containerColor = SottoColors.Background),
                        )
                    },
                ) { inner ->
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(inner)
                            .padding(16.dp),
                    ) {
                        Text(
                            text = "${fileName.value} · ${settings.activeAsrModel().displayName}",
                            color = SottoColors.Muted,
                            fontSize = 12.sp,
                        )
                        timingBadge.value?.let { badge ->
                            Text(badge, color = SottoColors.Success, fontSize = 11.sp, fontWeight = FontWeight.Medium)
                        }
                        Spacer(Modifier.height(14.dp))

                        when {
                            isBusy.value -> {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(16.dp))
                                        .background(SottoColors.Surface)
                                        .border(1.dp, SottoColors.Border, RoundedCornerShape(16.dp))
                                        .padding(24.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                ) {
                                    CircularProgressIndicator(color = SottoColors.Accent, strokeWidth = 3.dp)
                                    Spacer(Modifier.height(14.dp))
                                    Text(stageText.value, color = SottoColors.Foreground, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                    Spacer(Modifier.height(4.dp))
                                    Text("100% offline on-device transcription", color = SottoColors.Muted, fontSize = 12.sp)
                                }
                            }
                            errorText.value != null -> {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(16.dp))
                                        .background(SottoColors.Surface)
                                        .border(1.dp, SottoColors.Danger, RoundedCornerShape(16.dp))
                                        .padding(16.dp),
                                ) {
                                    Text("Could not transcribe audio", color = SottoColors.Danger, fontWeight = FontWeight.SemiBold)
                                    Spacer(Modifier.height(6.dp))
                                    Text(errorText.value.orEmpty(), color = SottoColors.Muted, fontSize = 13.sp)
                                }
                            }
                            else -> {
                                val text = transcript.value.orEmpty()
                                SelectionContainer(
                                    modifier = Modifier
                                        .weight(1f)
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(16.dp))
                                        .background(SottoColors.Surface)
                                        .border(1.dp, SottoColors.Border, RoundedCornerShape(16.dp))
                                        .verticalScroll(rememberScrollState())
                                        .padding(16.dp),
                                ) {
                                    Text(text, color = SottoColors.Foreground, fontSize = 15.sp, lineHeight = 22.sp)
                                }
                                Spacer(Modifier.height(14.dp))
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Button(
                                        onClick = {
                                            val cm = getSystemService(ClipboardManager::class.java)
                                            cm?.setPrimaryClip(ClipData.newPlainText("Sotto transcript", text))
                                            Toast.makeText(this@TranscribeAudioActivity, "Copied transcript", Toast.LENGTH_SHORT).show()
                                        },
                                        modifier = Modifier.weight(1f),
                                        colors = ButtonDefaults.buttonColors(
                                            containerColor = SottoColors.Accent,
                                            contentColor = Color(0xFF111111),
                                        ),
                                    ) {
                                        Icon(Icons.Rounded.ContentCopy, contentDescription = null, modifier = Modifier.size(16.dp))
                                        Spacer(Modifier.width(6.dp))
                                        Text("Copy", fontWeight = FontWeight.SemiBold)
                                    }
                                    OutlinedButton(
                                        onClick = {
                                            val share = Intent(Intent.ACTION_SEND).apply {
                                                type = "text/plain"
                                                putExtra(Intent.EXTRA_TEXT, text)
                                            }
                                            startActivity(Intent.createChooser(share, "Share transcript"))
                                        },
                                        modifier = Modifier.weight(1f),
                                    ) {
                                        Icon(Icons.Rounded.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                                        Spacer(Modifier.width(6.dp))
                                        Text("Share")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        lifecycleScope.launch {
            val result = runCatching {
                app.engineManager.transcribeAudioUri(audioUri) { stage ->
                    runOnUiThread { stageText.value = stage }
                }
            }
            isBusy.value = false
            result.fold(
                onSuccess = { outcome ->
                    if (outcome.text.isBlank()) {
                        errorText.value = "No speech detected in this audio file."
                    } else {
                        transcript.value = outcome.text
                        timingBadge.value = buildString {
                            append("Transcribed in ${outcome.asrMs} ms")
                            if (outcome.usedSmartLlm) append(" + ${outcome.cleanupMs} ms LLM")
                        }
                    }
                },
                onFailure = { err ->
                    errorText.value = err.message ?: "Unsupported audio format."
                },
            )
        }
    }

    @Suppress("DEPRECATION")
    private fun extractAudioUri(intent: Intent?): Uri? {
        if (intent == null) return null
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        } ?: intent.data
    }

    private fun resolveName(uri: Uri): String? {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) return c.getString(idx)
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/')
    }
}
