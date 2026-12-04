package dev.chauveau.sotto.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Book
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.FileUpload
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Memory
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.RadioButtonUnchecked
import androidx.compose.material.icons.rounded.Shield
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.VerifiedUser
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.chauveau.sotto.cleanup.LlamaNativeBridge
import dev.chauveau.sotto.storage.AppStyleRule
import dev.chauveau.sotto.storage.CapitalizationMode
import dev.chauveau.sotto.storage.CleanupMode
import dev.chauveau.sotto.storage.DictionaryEntry
import dev.chauveau.sotto.storage.OfficialModelCatalog
import dev.chauveau.sotto.storage.OfficialModelSpec
import dev.chauveau.sotto.storage.SottoPreferencesStore
import dev.chauveau.sotto.storage.SottoSettings
import dev.chauveau.sotto.storage.StyleTone
import dev.chauveau.sotto.storage.ThemePreference
import dev.chauveau.sotto.storage.VoiceSnippet
import dev.chauveau.sotto.ui.theme.SottoColors
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SottoSettingsApp(
    settings: SottoSettings,
    hasMicPermission: Boolean,
    isImeEnabled: Boolean,
    isImporting: Boolean,
    importStatus: String?,
    vocabBackupStatus: String?,
    onRequestMic: () -> Unit,
    onOpenImeSettings: () -> Unit,
    onShowImePicker: () -> Unit,
    onDownloadOfficialModel: (OfficialModelSpec) -> Unit,
    onPickModelFile: (OfficialModelSpec?) -> Unit,
    onExportVocabulary: () -> Unit,
    onImportVocabulary: () -> Unit,
    onDismissVocabStatus: () -> Unit,
    onDismissImportStatus: () -> Unit,
    preferences: SottoPreferencesStore,
) {
    var tab by rememberSaveable { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()

    Scaffold(
        containerColor = SottoColors.Background,
        topBar = {
            TopAppBar(
                title = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Sotto", fontWeight = FontWeight.Bold, fontSize = 22.sp, color = SottoColors.Foreground)
                        Text(".", fontWeight = FontWeight.Bold, fontSize = 22.sp, color = SottoColors.Accent)
                        Spacer(Modifier.width(10.dp))
                        Text(
                            text = "0 NETWORK",
                            color = SottoColors.Success,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(Color(0x1F3DDC84))
                                .padding(horizontal = 8.dp, vertical = 3.dp),
                        )
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = SottoColors.Background),
            )
        },
        bottomBar = {
            NavigationBar(containerColor = SottoColors.Surface) {
                val navItems = listOf(
                    Triple("Setup", Icons.Rounded.Mic, 0),
                    Triple("Models", Icons.Rounded.Memory, 1),
                    Triple("Vocab", Icons.Rounded.Book, 2),
                    Triple("Settings", Icons.Rounded.Tune, 3),
                )
                navItems.forEach { (label, icon, idx) ->
                    NavigationBarItem(
                        selected = tab == idx,
                        onClick = { tab = idx },
                        icon = { Icon(icon, contentDescription = label) },
                        label = { Text(label, fontSize = 11.sp) },
                        colors = NavigationBarItemDefaults.colors(
                            selectedIconColor = SottoColors.Accent,
                            selectedTextColor = SottoColors.Accent,
                            unselectedIconColor = SottoColors.Muted,
                            unselectedTextColor = SottoColors.Muted,
                            indicatorColor = SottoColors.AccentSoft,
                        ),
                    )
                }
            }
        },
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            when (tab) {
                0 -> SetupAndSandboxTab(
                    hasMicPermission = hasMicPermission,
                    isImeEnabled = isImeEnabled,
                    settings = settings,
                    onRequestMic = onRequestMic,
                    onOpenImeSettings = onOpenImeSettings,
                    onShowImePicker = onShowImePicker,
                )
                1 -> ModelsTab(
                    settings = settings,
                    isImporting = isImporting,
                    importStatus = importStatus,
                    onDownloadOfficialModel = onDownloadOfficialModel,
                    onPickModelFile = onPickModelFile,
                    onDismissImportStatus = onDismissImportStatus,
                    onSelectAsr = { id -> scope.launch { preferences.setActiveAsrModel(id) } },
                    onDeleteAsr = { id -> scope.launch { preferences.removeAsrModel(id) } },
                    onSelectLlm = { id ->
                        scope.launch {
                            preferences.setActiveLlmModel(id)
                            if (id != null) preferences.setCleanupMode(CleanupMode.SMART)
                        }
                    },
                    onDeleteLlm = { id -> scope.launch { preferences.removeLlmModel(id) } },
                    onSelectCleanupMode = { mode -> scope.launch { preferences.setCleanupMode(mode) } },
                )
                2 -> VocabularyTab(
                    settings = settings,
                    backupStatus = vocabBackupStatus,
                    onSaveDictionary = { list -> scope.launch { preferences.saveDictionary(list) } },
                    onSaveSnippets = { list -> scope.launch { preferences.saveSnippets(list) } },
                    onExportVocabulary = onExportVocabulary,
                    onImportVocabulary = onImportVocabulary,
                    onDismissBackupStatus = onDismissVocabStatus,
                )
                else -> PreferencesTab(
                    settings = settings,
                    onThemeChange = { theme -> scope.launch { preferences.setThemePreference(theme) } },
                    onCapitalizationChange = { mode -> scope.launch { preferences.setCapitalizationMode(mode) } },
                    onDefaultToneChange = { tone -> scope.launch { preferences.setDefaultTone(tone) } },
                    onPreferBluetoothMic = { v -> scope.launch { preferences.setPreferBluetoothMic(v) } },
                    onAutoReturn = { v -> scope.launch { preferences.setAutoReturnToPreviousIme(v) } },
                    onAutoStartListening = { v -> scope.launch { preferences.setAutoStartListening(v) } },
                    onHapticFeedback = { v -> scope.launch { preferences.setHapticFeedback(v) } },
                    onHandsFreeAutoStop = { v -> scope.launch { preferences.setHandsFreeAutoStop(v) } },
                    onVadSilenceMs = { ms -> scope.launch { preferences.setVadSilenceMs(ms) } },
                    onRemoveFillers = { v -> scope.launch { preferences.setRemoveFillers(v) } },
                    onSmartPunctuation = { v -> scope.launch { preferences.setSmartPunctuation(v) } },
                    onSaveAppStyles = { rules -> scope.launch { preferences.saveAppStyles(rules) } },
                )
            }
        }
    }
}

@Composable
private fun SetupAndSandboxTab(
    hasMicPermission: Boolean,
    isImeEnabled: Boolean,
    settings: SottoSettings,
    onRequestMic: () -> Unit,
    onOpenImeSettings: () -> Unit,
    onShowImePicker: () -> Unit,
) {
    var sandboxText by rememberSaveable { mutableStateOf("") }

    LazyColumn(
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        item {
            SottoCard {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Rounded.Shield, contentDescription = null, tint = SottoColors.Success)
                    Spacer(Modifier.width(10.dp))
                    Column {
                        Text("Zero-Network Privacy Boundary", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold)
                        Text(
                            "Sotto declares only Microphone permission. No Internet permission, no Accessibility service, no telemetry.",
                            color = SottoColors.Muted,
                            fontSize = 12.sp,
                        )
                    }
                }
            }
        }

        item {
            SottoCard {
                Text("GrapheneOS Setup", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Spacer(Modifier.height(12.dp))

                ChecklistRow(
                    step = "1. Grant Microphone",
                    subtitle = if (hasMicPermission) "Granted" else "Required for local audio capture",
                    done = hasMicPermission,
                    actionLabel = if (hasMicPermission) null else "Grant",
                    onAction = onRequestMic,
                )

                HorizontalDivider(color = SottoColors.Border, modifier = Modifier.padding(vertical = 10.dp))

                ChecklistRow(
                    step = "2. Enable Sotto Voice keyboard",
                    subtitle = if (isImeEnabled) "Enabled in System Keyboards" else "Turn on Sotto Voice in System -> Keyboard",
                    done = isImeEnabled,
                    actionLabel = "Open",
                    onAction = onOpenImeSettings,
                )

                Spacer(Modifier.height(12.dp))
                OutlinedButton(
                    onClick = onShowImePicker,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text("Switch active keyboard to Sotto Voice")
                }
            }
        }

        item {
            SottoCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Dictation Sandbox", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                    Text(
                        text = if (settings.cleanupMode == CleanupMode.SMART && settings.activeLlmModel() != null) "Smart" else "Fast",
                        color = SottoColors.Accent,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Spacer(Modifier.height(4.dp))
                Text(
                    "Tap inside the box below, switch to Sotto Voice (or tap your keyboard's mic button), and dictate.",
                    color = SottoColors.Muted,
                    fontSize = 12.sp,
                )
                Spacer(Modifier.height(10.dp))
                OutlinedTextField(
                    value = sandboxText,
                    onValueChange = { sandboxText = it },
                    placeholder = { Text("Try saying: \"um let's meet at 3 actually wait make it 4\"", color = SottoColors.Muted) },
                    minLines = 4,
                    modifier = Modifier.fillMaxWidth(),
                    colors = sottoTextFieldColors(),
                )
                if (sandboxText.isNotEmpty()) {
                    Spacer(Modifier.height(8.dp))
                    OutlinedButton(onClick = { sandboxText = "" }) {
                        Text("Clear")
                    }
                }
            }
        }
    }
}

@Composable
private fun ModelsTab(
    settings: SottoSettings,
    isImporting: Boolean,
    importStatus: String?,
    onDownloadOfficialModel: (OfficialModelSpec) -> Unit,
    onPickModelFile: (OfficialModelSpec?) -> Unit,
    onDismissImportStatus: () -> Unit,
    onSelectAsr: (String) -> Unit,
    onDeleteAsr: (String) -> Unit,
    onSelectLlm: (String?) -> Unit,
    onDeleteLlm: (String) -> Unit,
    onSelectCleanupMode: (CleanupMode) -> Unit,
) {
    val llamaReady = remember { LlamaNativeBridge.isAvailable() }
    val activeAsrId = settings.activeAsrModel().id
    val catalogAsrIds = remember { OfficialModelCatalog.asrUpgrades.map { it.id }.toSet() }
    val catalogLlmIds = remember { OfficialModelCatalog.llmUpgrades.map { it.id }.toSet() }
    val customAsrModels = settings.installedAsrModels.filter {
        !it.isBundled && it.catalogId !in catalogAsrIds && it.id !in catalogAsrIds
    }
    val customLlmModels = settings.installedLlmModels.filter {
        it.catalogId !in catalogLlmIds && it.id !in catalogLlmIds
    }

    LazyColumn(
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item {
            SottoCard {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Rounded.VerifiedUser, contentDescription = null, tint = SottoColors.Success)
                    Spacer(Modifier.width(10.dp))
                    Column {
                        Text(
                            "Verified Official Model Upgrades",
                            color = SottoColors.Foreground,
                            fontWeight = FontWeight.SemiBold,
                            fontSize = 15.sp,
                        )
                        Text(
                            "Sotto keeps zero network permission. Download opens the official GitHub / Hugging Face release in your browser; Import verifies its pinned SHA-256 checksum locally.",
                            color = SottoColors.Muted,
                            fontSize = 12.sp,
                        )
                    }
                }
                if (isImporting || importStatus != null) {
                    Spacer(Modifier.height(10.dp))
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .background(SottoColors.SurfaceElevated)
                            .clickable(enabled = !isImporting, onClick = onDismissImportStatus)
                            .padding(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (isImporting) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = SottoColors.Accent,
                            )
                            Spacer(Modifier.width(10.dp))
                        }
                        Text(
                            importStatus ?: "Importing...",
                            color = SottoColors.Foreground,
                            fontSize = 12.sp,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }

        item {
            Text(
                "STAGE 1 · SPEECH RECOGNITION (ASR)",
                color = SottoColors.Muted,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
            )
        }

        // Bundled default model
        item {
            val bundled = settings.installedAsrModels.firstOrNull { it.isBundled }
                ?: SottoSettings.BUNDLED_MOONSHINE_MODEL
            val selected = bundled.id == activeAsrId
            SottoCard(
                modifier = Modifier.clickable { onSelectAsr(bundled.id) },
                highlighted = selected,
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        if (selected) Icons.Rounded.CheckCircle else Icons.Rounded.RadioButtonUnchecked,
                        contentDescription = null,
                        tint = if (selected) SottoColors.Accent else SottoColors.Muted,
                    )
                    Spacer(Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(bundled.displayName, color = SottoColors.Foreground, fontWeight = FontWeight.Medium)
                        Text(
                            "Built-in · Fastest · ${formatSize(bundled.sizeBytes)}",
                            color = SottoColors.Muted,
                            fontSize = 12.sp,
                        )
                    }
                    if (selected) {
                        StatusBadge("Active", SottoColors.Accent, SottoColors.AccentSoft)
                    } else {
                        OutlinedButton(onClick = { onSelectAsr(bundled.id) }) {
                            Text("Use", fontSize = 12.sp)
                        }
                    }
                }
            }
        }

        // Official optional ASR upgrades
        items(OfficialModelCatalog.asrUpgrades, key = { it.id }) { spec ->
            val installed = settings.installedAsrModels.firstOrNull {
                it.catalogId == spec.id || it.id == spec.id || it.sha256.equals(spec.sha256, ignoreCase = true)
            }
            val selected = installed != null && installed.id == activeAsrId
            OfficialModelCard(
                spec = spec,
                isInstalled = installed != null,
                isSelected = selected,
                isImporting = isImporting,
                verifiedSha256 = installed?.verifiedSha256 == true,
                onDownload = { onDownloadOfficialModel(spec) },
                onImport = { onPickModelFile(spec) },
                onUse = { installed?.let { onSelectAsr(it.id) } },
                onDelete = { installed?.let { onDeleteAsr(it.id) } },
            )
        }

        // Custom sideloaded ASR models (if any)
        items(customAsrModels, key = { it.id }) { model ->
            val selected = model.id == activeAsrId
            SottoCard(
                modifier = Modifier.clickable { onSelectAsr(model.id) },
                highlighted = selected,
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        if (selected) Icons.Rounded.CheckCircle else Icons.Rounded.RadioButtonUnchecked,
                        contentDescription = null,
                        tint = if (selected) SottoColors.Accent else SottoColors.Muted,
                    )
                    Spacer(Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(model.displayName, color = SottoColors.Foreground, fontWeight = FontWeight.Medium)
                        Text(
                            "Custom · ${model.kind.name.replace('_', ' ')} · ${formatSize(model.sizeBytes)}",
                            color = SottoColors.Muted,
                            fontSize = 12.sp,
                        )
                    }
                    IconButton(onClick = { onDeleteAsr(model.id) }) {
                        Icon(Icons.Rounded.DeleteOutline, contentDescription = "Delete model", tint = SottoColors.Muted)
                    }
                }
            }
        }

        item {
            Spacer(Modifier.height(4.dp))
            Text(
                "STAGE 2 · SMART CLEANUP ENGINE (OPTIONAL)",
                color = SottoColors.Muted,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
            )
        }

        item {
            SottoCard {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ModeSelectCard(
                        title = "Fast Cleanup",
                        subtitle = "0 ms · Rules + dictionary",
                        selected = settings.cleanupMode == CleanupMode.FAST,
                        enabled = true,
                        modifier = Modifier.weight(1f),
                        onClick = { onSelectCleanupMode(CleanupMode.FAST) },
                    )
                    ModeSelectCard(
                        title = "Smart LLM",
                        subtitle = if (settings.activeLlmModel() != null) "Local GGUF rewrite" else "Install an LLM below",
                        selected = settings.cleanupMode == CleanupMode.SMART && settings.activeLlmModel() != null,
                        enabled = settings.activeLlmModel() != null && llamaReady,
                        modifier = Modifier.weight(1f),
                        onClick = { onSelectCleanupMode(CleanupMode.SMART) },
                    )
                }
                Spacer(Modifier.height(8.dp))
                Text(
                    text = if (llamaReady) {
                        "Native llama.cpp engine active (arm64 NEON/dotprod). Download & import any official GGUF below to enable Smart LLM cleanup."
                    } else {
                        "Native llama.cpp library unavailable on this ABI."
                    },
                    color = SottoColors.Muted,
                    fontSize = 11.sp,
                )
            }
        }

        // Official optional LLM upgrades
        items(OfficialModelCatalog.llmUpgrades, key = { it.id }) { spec ->
            val installed = settings.installedLlmModels.firstOrNull {
                it.catalogId == spec.id || it.id == spec.id || it.sha256.equals(spec.sha256, ignoreCase = true)
            }
            val selected = installed != null && installed.id == settings.activeLlmModelId
            OfficialModelCard(
                spec = spec,
                isInstalled = installed != null,
                isSelected = selected,
                isImporting = isImporting,
                verifiedSha256 = installed?.verifiedSha256 == true,
                onDownload = { onDownloadOfficialModel(spec) },
                onImport = { onPickModelFile(spec) },
                onUse = { installed?.let { onSelectLlm(it.id) } },
                onDelete = { installed?.let { onDeleteLlm(it.id) } },
            )
        }

        // Custom sideloaded LLM models (if any)
        items(customLlmModels, key = { it.id }) { llm ->
            val selected = llm.id == settings.activeLlmModelId
            SottoCard(
                modifier = Modifier.clickable { onSelectLlm(llm.id) },
                highlighted = selected,
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        Icons.Rounded.AutoAwesome,
                        contentDescription = null,
                        tint = if (selected) SottoColors.Accent else SottoColors.Muted,
                    )
                    Spacer(Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(llm.displayName, color = SottoColors.Foreground, fontWeight = FontWeight.Medium)
                        Text("Custom GGUF · ${formatSize(llm.sizeBytes)}", color = SottoColors.Muted, fontSize = 12.sp)
                    }
                    IconButton(onClick = { onDeleteLlm(llm.id) }) {
                        Icon(Icons.Rounded.DeleteOutline, contentDescription = "Delete LLM", tint = SottoColors.Muted)
                    }
                }
            }
        }

        item {
            OutlinedButton(
                onClick = { onPickModelFile(null) },
                enabled = !isImporting,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Icon(Icons.Rounded.FileUpload, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text("Import custom .tar.bz2 or .gguf file")
            }
        }
    }
}

@Composable
private fun OfficialModelCard(
    spec: OfficialModelSpec,
    isInstalled: Boolean,
    isSelected: Boolean,
    isImporting: Boolean,
    verifiedSha256: Boolean,
    onDownload: () -> Unit,
    onImport: () -> Unit,
    onUse: () -> Unit,
    onDelete: () -> Unit,
) {
    SottoCard(highlighted = isSelected) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        spec.displayName,
                        color = SottoColors.Foreground,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 14.sp,
                    )
                    StatusBadge(spec.badge, SottoColors.Accent, SottoColors.AccentSoft)
                }
                Spacer(Modifier.height(3.dp))
                Text(
                    "${spec.sizeLabel} · ${spec.publisher}",
                    color = SottoColors.Muted,
                    fontSize = 11.sp,
                )
            }
            if (isInstalled) {
                IconButton(onClick = onDelete, modifier = Modifier.size(32.dp)) {
                    Icon(
                        Icons.Rounded.DeleteOutline,
                        contentDescription = "Delete model",
                        tint = SottoColors.Muted,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }

        Spacer(Modifier.height(6.dp))
        Text(spec.summary, color = SottoColors.Muted, fontSize = 12.sp)
        Spacer(Modifier.height(10.dp))

        if (isInstalled) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        Icons.Rounded.VerifiedUser,
                        contentDescription = null,
                        tint = SottoColors.Success,
                        modifier = Modifier.size(15.dp),
                    )
                    Spacer(Modifier.width(5.dp))
                    Text(
                        if (verifiedSha256) "SHA-256 verified" else "Installed",
                        color = SottoColors.Success,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                    )
                }
                if (isSelected) {
                    StatusBadge("Active", SottoColors.Accent, SottoColors.AccentSoft)
                } else {
                    Button(
                        onClick = onUse,
                        colors = ButtonDefaults.buttonColors(
                            containerColor = SottoColors.Accent,
                            contentColor = Color(0xFF111111),
                        ),
                    ) {
                        Text("Use", fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
                    }
                }
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Button(
                    onClick = onDownload,
                    enabled = !isImporting,
                    modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = SottoColors.Foreground,
                        contentColor = SottoColors.OnForeground,
                    ),
                ) {
                    Icon(Icons.Rounded.Download, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Download", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }
                OutlinedButton(
                    onClick = onImport,
                    enabled = !isImporting,
                    modifier = Modifier.weight(1f),
                ) {
                    Icon(Icons.Rounded.FileUpload, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Import & Use", fontSize = 12.sp)
                }
            }
        }
    }
}

@Composable
private fun StatusBadge(label: String, textColor: Color, bgColor: Color) {
    Text(
        text = label,
        color = textColor,
        fontSize = 10.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .background(bgColor)
            .padding(horizontal = 8.dp, vertical = 3.dp),
    )
}

@Composable
private fun VocabularyTab(
    settings: SottoSettings,
    backupStatus: String?,
    onSaveDictionary: (List<DictionaryEntry>) -> Unit,
    onSaveSnippets: (List<VoiceSnippet>) -> Unit,
    onExportVocabulary: () -> Unit,
    onImportVocabulary: () -> Unit,
    onDismissBackupStatus: () -> Unit,
) {
    var spoken by remember { mutableStateOf("") }
    var replacement by remember { mutableStateOf("") }
    var trigger by remember { mutableStateOf("") }
    var expansion by remember { mutableStateOf("") }

    LazyColumn(
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        item {
            SottoCard {
                Text("Local Backup (JSON)", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Text(
                    "Export or restore your dictionary, voice snippets, and per-app tone rules via Android's file picker.",
                    color = SottoColors.Muted,
                    fontSize = 12.sp,
                )
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = onExportVocabulary,
                        modifier = Modifier.weight(1f),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = SottoColors.Foreground,
                            contentColor = SottoColors.OnForeground,
                        ),
                    ) {
                        Icon(Icons.Rounded.Download, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Export JSON", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    }
                    OutlinedButton(
                        onClick = onImportVocabulary,
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(Icons.Rounded.FileUpload, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Import JSON", fontSize = 12.sp)
                    }
                }
                if (backupStatus != null) {
                    Spacer(Modifier.height(8.dp))
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .background(SottoColors.SurfaceElevated)
                            .clickable(onClick = onDismissBackupStatus)
                            .padding(10.dp),
                    ) {
                        Text(backupStatus, color = SottoColors.Foreground, fontSize = 12.sp)
                    }
                }
            }
        }
        item {
            SottoCard {
                Text("Personal Dictionary", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Text("Auto-fix names, projects, and technical terms.", color = SottoColors.Muted, fontSize = 12.sp)
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = spoken,
                        onValueChange = { spoken = it },
                        label = { Text("Spoken") },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                        colors = sottoTextFieldColors(),
                    )
                    OutlinedTextField(
                        value = replacement,
                        onValueChange = { replacement = it },
                        label = { Text("Replace with") },
                        singleLine = true,
                        modifier = Modifier.weight(1f),
                        colors = sottoTextFieldColors(),
                    )
                }
                Spacer(Modifier.height(8.dp))
                Button(
                    onClick = {
                        if (spoken.isNotBlank() && replacement.isNotBlank()) {
                            onSaveDictionary(settings.dictionary + DictionaryEntry(spoken, replacement))
                            spoken = ""
                            replacement = ""
                        }
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = SottoColors.Accent, contentColor = Color(0xFF111111)),
                ) {
                    Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("Add term")
                }
                Spacer(Modifier.height(10.dp))
                settings.dictionary.forEach { entry ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "${entry.spoken}  ->  ${entry.replacement}",
                            color = SottoColors.Foreground,
                            fontSize = 13.sp,
                            modifier = Modifier.weight(1f),
                        )
                        IconButton(
                            onClick = { onSaveDictionary(settings.dictionary.filterNot { it == entry }) },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(Icons.Rounded.DeleteOutline, contentDescription = "Remove", tint = SottoColors.Muted, modifier = Modifier.size(18.dp))
                        }
                    }
                }
            }
        }

        item {
            SottoCard {
                Text("Voice Snippets", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Text("Say the trigger phrase alone (or \"insert <trigger>\") to expand it.", color = SottoColors.Muted, fontSize = 12.sp)
                Spacer(Modifier.height(10.dp))
                OutlinedTextField(
                    value = trigger,
                    onValueChange = { trigger = it },
                    label = { Text("Trigger (e.g. my email)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    colors = sottoTextFieldColors(),
                )
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = expansion,
                    onValueChange = { expansion = it },
                    label = { Text("Expansion (e.g. lucas@chauveau.dev)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    colors = sottoTextFieldColors(),
                )
                Spacer(Modifier.height(8.dp))
                Button(
                    onClick = {
                        if (trigger.isNotBlank() && expansion.isNotBlank()) {
                            onSaveSnippets(settings.snippets + VoiceSnippet(trigger, expansion))
                            trigger = ""
                            expansion = ""
                        }
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = SottoColors.Accent, contentColor = Color(0xFF111111)),
                ) {
                    Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("Add snippet")
                }
                Spacer(Modifier.height(10.dp))
                settings.snippets.forEach { snippet ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(snippet.trigger, color = SottoColors.Accent, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                            Text(snippet.expansion, color = SottoColors.Foreground, fontSize = 13.sp)
                        }
                        IconButton(
                            onClick = { onSaveSnippets(settings.snippets.filterNot { it == snippet }) },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(Icons.Rounded.DeleteOutline, contentDescription = "Remove", tint = SottoColors.Muted, modifier = Modifier.size(18.dp))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PreferencesTab(
    settings: SottoSettings,
    onThemeChange: (ThemePreference) -> Unit,
    onCapitalizationChange: (CapitalizationMode) -> Unit,
    onDefaultToneChange: (StyleTone) -> Unit,
    onPreferBluetoothMic: (Boolean) -> Unit,
    onAutoReturn: (Boolean) -> Unit,
    onAutoStartListening: (Boolean) -> Unit,
    onHapticFeedback: (Boolean) -> Unit,
    onHandsFreeAutoStop: (Boolean) -> Unit,
    onVadSilenceMs: (Int) -> Unit,
    onRemoveFillers: (Boolean) -> Unit,
    onSmartPunctuation: (Boolean) -> Unit,
    onSaveAppStyles: (List<AppStyleRule>) -> Unit,
) {
    var customAppLabel by remember { mutableStateOf("") }
    var customAppPkg by remember { mutableStateOf("") }

    LazyColumn(
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        item {
            SottoCard {
                Text("Appearance", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Spacer(Modifier.height(10.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    listOf(
                        ThemePreference.SYSTEM to "System",
                        ThemePreference.DARK to "Dark",
                        ThemePreference.LIGHT to "Light",
                    ).forEach { (pref, label) ->
                        val selected = settings.themePreference == pref
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(10.dp))
                                .background(if (selected) SottoColors.AccentSoft else SottoColors.SurfaceElevated)
                                .border(
                                    1.dp,
                                    if (selected) SottoColors.Accent else SottoColors.Border,
                                    RoundedCornerShape(10.dp),
                                )
                                .clickable { onThemeChange(pref) }
                                .padding(vertical = 10.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = label,
                                color = if (selected) SottoColors.Accent else SottoColors.Foreground,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                }
            }
        }

        item {
            SottoCard {
                Text("Writing Style & Capitalization", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Spacer(Modifier.height(6.dp))
                Text("Default tone (Casual drops trailing periods)", color = SottoColors.Muted, fontSize = 12.sp)
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    listOf(
                        StyleTone.CASUAL to "Casual",
                        StyleTone.NATURAL to "Natural",
                        StyleTone.FORMAL to "Formal",
                    ).forEach { (tone, label) ->
                        val selected = settings.defaultTone == tone
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(10.dp))
                                .background(if (selected) SottoColors.AccentSoft else SottoColors.SurfaceElevated)
                                .border(
                                    1.dp,
                                    if (selected) SottoColors.Accent else SottoColors.Border,
                                    RoundedCornerShape(10.dp),
                                )
                                .clickable { onDefaultToneChange(tone) }
                                .padding(vertical = 9.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = label,
                                color = if (selected) SottoColors.Accent else SottoColors.Foreground,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))
                Text("Capitalization", color = SottoColors.Muted, fontSize = 12.sp)
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    listOf(
                        CapitalizationMode.AUTO to "Auto",
                        CapitalizationMode.LOWERCASE to "lowercase",
                        CapitalizationMode.PRESERVE to "Preserve",
                    ).forEach { (mode, label) ->
                        val selected = settings.capitalizationMode == mode
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(10.dp))
                                .background(if (selected) SottoColors.AccentSoft else SottoColors.SurfaceElevated)
                                .border(
                                    1.dp,
                                    if (selected) SottoColors.Accent else SottoColors.Border,
                                    RoundedCornerShape(10.dp),
                                )
                                .clickable { onCapitalizationChange(mode) }
                                .padding(vertical = 9.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = label,
                                color = if (selected) SottoColors.Accent else SottoColors.Foreground,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                }
            }
        }

        item {
            SottoCard {
                Text("Dictation Behavior", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Spacer(Modifier.height(8.dp))
                ToggleRow(
                    title = "Prefer Bluetooth / headset mic",
                    subtitle = "Automatically route to connected BT earbuds or USB/wired headset",
                    checked = settings.preferBluetoothMic,
                    onCheckedChange = onPreferBluetoothMic,
                )
                ToggleRow(
                    title = "Remove filler words",
                    subtitle = "Strip \"um\", \"uh\", repeated words, and starter fillers",
                    checked = settings.removeFillers,
                    onCheckedChange = onRemoveFillers,
                )
                ToggleRow(
                    title = "Smart punctuation & tone",
                    subtitle = "Spoken commands (\"new line\", \"question mark\") + per-app tone",
                    checked = settings.smartPunctuation,
                    onCheckedChange = onSmartPunctuation,
                )
                ToggleRow(
                    title = "Auto-stop on silence (Silero VAD)",
                    subtitle = "Automatically transcribe after a pause in hands-free mode",
                    checked = settings.handsFreeAutoStop,
                    onCheckedChange = onHandsFreeAutoStop,
                )
                if (settings.handsFreeAutoStop) {
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "Silence pause: ${(settings.vadSilenceMs / 100f).roundToInt() / 10f} s",
                        color = SottoColors.Muted,
                        fontSize = 12.sp,
                    )
                    Slider(
                        value = settings.vadSilenceMs.toFloat(),
                        onValueChange = { onVadSilenceMs(it.roundToInt()) },
                        valueRange = 500f..2500f,
                        steps = 19,
                        colors = SliderDefaults.colors(
                            thumbColor = SottoColors.Accent,
                            activeTrackColor = SottoColors.Accent,
                        ),
                    )
                }
                ToggleRow(
                    title = "Auto-listen on keyboard open",
                    subtitle = "Start recording immediately when switching to Sotto Voice",
                    checked = settings.autoStartListening,
                    onCheckedChange = onAutoStartListening,
                )
                ToggleRow(
                    title = "Haptic feedback",
                    subtitle = "Subtle vibration on start, commit, cancel, and keys",
                    checked = settings.hapticFeedback,
                    onCheckedChange = onHapticFeedback,
                )
                ToggleRow(
                    title = "Auto-return to previous keyboard",
                    subtitle = "Switch back to HeliBoard/FlorisBoard right after committing text",
                    checked = settings.autoReturnToPreviousIme,
                    onCheckedChange = onAutoReturn,
                )
            }
        }

        item {
            SottoCard {
                Text("Per-App Tone Rules", color = SottoColors.Foreground, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Text("Tap a rule to cycle Casual / Natural / Formal, or add any app by package name.", color = SottoColors.Muted, fontSize = 12.sp)
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = customAppLabel,
                        onValueChange = { customAppLabel = it },
                        label = { Text("App name") },
                        singleLine = true,
                        modifier = Modifier.weight(0.9f),
                        colors = sottoTextFieldColors(),
                    )
                    OutlinedTextField(
                        value = customAppPkg,
                        onValueChange = { customAppPkg = it },
                        label = { Text("Package (e.g. com.slack)") },
                        singleLine = true,
                        modifier = Modifier.weight(1.3f),
                        colors = sottoTextFieldColors(),
                    )
                }
                Spacer(Modifier.height(8.dp))
                Button(
                    onClick = {
                        val pkg = customAppPkg.trim()
                        val label = customAppLabel.trim().ifEmpty { pkg }
                        if (pkg.contains(".")) {
                            val updated = settings.appStyles.filterNot { it.packageName == pkg } +
                                AppStyleRule(pkg, label, StyleTone.NATURAL)
                            onSaveAppStyles(updated)
                            customAppLabel = ""
                            customAppPkg = ""
                        }
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = SottoColors.Accent, contentColor = Color(0xFF111111)),
                ) {
                    Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("Add app rule")
                }
                Spacer(Modifier.height(10.dp))
                settings.appStyles.forEach { rule ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .clickable {
                                val nextTone = when (rule.tone) {
                                    StyleTone.CASUAL -> StyleTone.NATURAL
                                    StyleTone.NATURAL -> StyleTone.FORMAL
                                    StyleTone.FORMAL -> StyleTone.CASUAL
                                }
                                onSaveAppStyles(settings.appStyles.map { if (it.packageName == rule.packageName) it.copy(tone = nextTone) else it })
                            }
                            .padding(vertical = 8.dp, horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(rule.label, color = SottoColors.Foreground, fontWeight = FontWeight.Medium)
                            Text(rule.packageName, color = SottoColors.Muted, fontSize = 11.sp)
                        }
                        Text(
                            rule.tone.name,
                            color = SottoColors.Accent,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(SottoColors.AccentSoft)
                                .padding(horizontal = 10.dp, vertical = 4.dp),
                        )
                        IconButton(
                            onClick = { onSaveAppStyles(settings.appStyles.filterNot { it.packageName == rule.packageName }) },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(
                                Icons.Rounded.DeleteOutline,
                                contentDescription = "Remove rule",
                                tint = SottoColors.Muted,
                                modifier = Modifier.size(17.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SottoCard(
    modifier: Modifier = Modifier,
    highlighted: Boolean = false,
    content: @Composable () -> Unit,
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(SottoColors.Surface)
            .border(
                width = 1.dp,
                color = if (highlighted) SottoColors.Accent else SottoColors.Border,
                shape = RoundedCornerShape(16.dp),
            )
            .padding(16.dp),
    ) {
        content()
    }
}

@Composable
private fun ChecklistRow(
    step: String,
    subtitle: String,
    done: Boolean,
    actionLabel: String?,
    onAction: () -> Unit,
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(
            modifier = Modifier
                .size(28.dp)
                .clip(CircleShape)
                .background(if (done) Color(0x1F3DDC84) else SottoColors.SurfaceElevated),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                if (done) Icons.Rounded.CheckCircle else Icons.Rounded.GraphicEq,
                contentDescription = null,
                tint = if (done) SottoColors.Success else SottoColors.Accent,
                modifier = Modifier.size(16.dp),
            )
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(step, color = SottoColors.Foreground, fontWeight = FontWeight.Medium, fontSize = 14.sp)
            Text(subtitle, color = SottoColors.Muted, fontSize = 12.sp)
        }
        if (actionLabel != null) {
            Spacer(Modifier.width(8.dp))
            Button(
                onClick = onAction,
                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp),
                colors = ButtonDefaults.buttonColors(containerColor = SottoColors.Accent, contentColor = Color(0xFF111111)),
            ) {
                Text(actionLabel, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@Composable
private fun ToggleRow(
    title: String,
    subtitle: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(title, color = SottoColors.Foreground, fontWeight = FontWeight.Medium, fontSize = 14.sp)
            Text(subtitle, color = SottoColors.Muted, fontSize = 12.sp)
        }
        Spacer(Modifier.width(12.dp))
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(checkedThumbColor = Color(0xFF111111), checkedTrackColor = SottoColors.Accent),
        )
    }
}

@Composable
private fun ModeSelectCard(
    title: String,
    subtitle: String,
    selected: Boolean,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .background(if (selected) SottoColors.AccentSoft else SottoColors.SurfaceElevated)
            .border(
                1.dp,
                if (selected) SottoColors.Accent else SottoColors.Border,
                RoundedCornerShape(12.dp),
            )
            .clickable(enabled = enabled, onClick = onClick)
            .padding(12.dp),
    ) {
        Text(
            title,
            color = if (enabled) SottoColors.Foreground else SottoColors.Muted,
            fontWeight = FontWeight.SemiBold,
            fontSize = 14.sp,
        )
        Spacer(Modifier.height(2.dp))
        Text(subtitle, color = SottoColors.Muted, fontSize = 11.sp)
    }
}

@Composable
private fun sottoTextFieldColors() = OutlinedTextFieldDefaults.colors(
    focusedBorderColor = SottoColors.Accent,
    unfocusedBorderColor = SottoColors.Border,
    focusedTextColor = SottoColors.Foreground,
    unfocusedTextColor = SottoColors.Foreground,
    cursorColor = SottoColors.Accent,
)

private fun formatSize(bytes: Long): String {
    val mb = bytes / (1024.0 * 1024.0)
    return if (mb >= 1024.0) String.format("%.2f GB", mb / 1024.0) else String.format("%.0f MB", mb)
}
