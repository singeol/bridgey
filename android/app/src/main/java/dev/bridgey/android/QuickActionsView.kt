package dev.bridgey.android

import android.content.ClipboardManager
import android.content.Context
import android.os.SystemClock
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.text.NumberFormat
import kotlinx.coroutines.delay
import kotlin.math.roundToInt

@Composable
internal fun QuickActionsCard(actions: QuickActions, linksEnabled: Boolean, mediaEnabled: Boolean) {
    val link by actions.receivedLink.collectAsState()
    val status by actions.status.collectAsState()
    val media by actions.media.collectAsState()
    val feedback by actions.mediaFeedback.collectAsState()
    val panelHidden by actions.panelHidden.collectAsState()
    val context = LocalContext.current
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (linksEnabled) {
                Text(stringResource(R.string.links), style = MaterialTheme.typography.titleMedium)
                Button(onClick = {
                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    val text = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty()
                    actions.sendLink(text)
                }) { Text(stringResource(R.string.send_link)) }
                link?.let { url ->
                    Text(url, maxLines = 4)
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = actions::openLink) { Text(stringResource(R.string.open_link)) }
                        ActionIcon(Icons.Rounded.Close, stringResource(R.string.dismiss), actions::dismissLink)
                    }
                }
                status?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
            }
            if (mediaEnabled) {
                val playerName = if (media.buttonsOnly) stringResource(R.string.yandex_music) else media.player
                val artwork = remember(media.artwork) { decodeMediaCover(media.artwork)?.asImageBitmap() }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    artwork?.let {
                        Image(it, contentDescription = null, modifier = Modifier.size(72.dp).clip(RoundedCornerShape(12.dp)))
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(if (playerName.isEmpty()) "Mac" else "Mac · $playerName",
                            style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
                        if (media.detail.isNotEmpty()) {
                            Text(mediaDetail(media.detail))
                        }
                        if (media.title.isNotEmpty()) Text(media.title, style = MaterialTheme.typography.titleMedium, maxLines = 2)
                        if (media.artist.isNotEmpty()) Text(media.artist, style = MaterialTheme.typography.bodyMedium, maxLines = 2)
                    }
                }
                if (media.hasTransport) {
                    PlaybackButtons(media) { action -> actions.requestMedia(media, action) }
                }
                key(media.player, media.title, media.artist, media.duration) {
                    if (media.duration > 0) {
                        var now by remember(media.sampleMs, media.playing) { mutableLongStateOf(SystemClock.elapsedRealtime()) }
                        LaunchedEffect(media.sampleMs, media.playing, media.position) {
                            while (media.playing && media.positionMs(now) < media.duration * 1000L) {
                                delay(50)
                                now = SystemClock.elapsedRealtime()
                            }
                        }
                        var dragged by remember { mutableStateOf<Float?>(null) }
                        val position = dragged ?: (media.positionMs(now) / 1000f)
                        Text("${formatMediaTime(position.toInt())} / ${formatMediaTime(media.duration)}")
                        Slider(value = position, enabled = "seek" in media.controls,
                            onValueChange = { dragged = it }, valueRange = 0f..media.duration.toFloat(),
                            onValueChangeFinished = {
                                dragged?.let { actions.requestMedia(media, "seek", it.roundToInt().toString()) }
                                dragged = null
                            })
                    }
                    if ("volume" in media.controls) {
                        var dragged by remember { mutableStateOf<Float?>(null) }
                        val volume = dragged ?: media.volume.toFloat()
                        val description = stringResource(R.string.media_volume, volume.roundToInt())
                        val locale = LocalConfiguration.current.locales[0]
                        val percent = remember(locale) { NumberFormat.getPercentInstance(locale) }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Icon(painterResource(R.drawable.ic_volume), contentDescription = null,
                                tint = MaterialTheme.colorScheme.primary)
                            Slider(value = volume, onValueChange = { dragged = it }, valueRange = 0f..100f,
                                modifier = Modifier.weight(1f).semantics { contentDescription = description },
                                onValueChangeFinished = {
                                    dragged?.let { actions.requestMedia(media, "volume", it.roundToInt().toString()) }
                                    dragged = null
                                })
                            // Reserve space for 100% so the slider track stays still during a drag.
                            Text(
                                percent.format(volume.roundToInt() / 100.0),
                                modifier = Modifier.widthIn(min = with(LocalDensity.current) { 46.sp.toDp() })
                                    .clearAndSetSemantics {},
                                textAlign = TextAlign.End,
                                style = MaterialTheme.typography.labelLarge,
                            )
                        }
                    }
                }
                if (media.hasTransport) {
                    if (media.hasPanelContent) {
                        TextButton(onClick = { actions.setPanelHidden(media.player, !panelHidden) }) {
                            Text(stringResource(if (panelHidden) R.string.media_show_panel else R.string.media_hide_panel))
                        }
                    }
                    feedback?.let { Text(stringResource(it.message), style = MaterialTheme.typography.bodySmall) }
                    if (media.buttonsOnly) {
                        Text(stringResource(R.string.yandex_foreground_hint), style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

@Composable
private fun PlaybackButtons(media: MacMediaState, onControl: (String) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconButton(enabled = "previous" in media.controls, onClick = { onControl("previous") }) {
            Icon(painterResource(R.drawable.ic_media_previous), stringResource(R.string.media_previous), Modifier.size(28.dp))
        }
        FilledIconButton(
            modifier = Modifier.size(56.dp),
            enabled = "toggle" in media.controls,
            onClick = { onControl(media.playbackAction) },
        ) {
            val (icon, label) = when {
                media.buttonsOnly -> R.drawable.ic_media_toggle to R.string.media_toggle
                media.playing -> R.drawable.ic_media_pause to R.string.media_pause
                else -> R.drawable.ic_media_play to R.string.media_play
            }
            Icon(
                painter = painterResource(icon),
                contentDescription = stringResource(label),
                modifier = Modifier.size(32.dp),
            )
        }
        IconButton(enabled = "next" in media.controls, onClick = { onControl("next") }) {
            Icon(painterResource(R.drawable.ic_media_next), stringResource(R.string.media_next), Modifier.size(28.dp))
        }
    }
}

private fun formatMediaTime(seconds: Int) = "${seconds / 60}:${(seconds % 60).toString().padStart(2, '0')}"

// Translate known status messages at the UI boundary. Older peers still send English.
@Composable
private fun mediaDetail(detail: String): String = when (detail) {
    DEFAULT_MEDIA_HINT, "Select a player in Mac Settings → Media" -> stringResource(R.string.choose_player)
    "Open Music on your Mac" -> stringResource(R.string.open_music)
    "Open Spotify on your Mac" -> stringResource(R.string.open_spotify)
    "Open Yandex Music on your Mac" -> stringResource(R.string.open_yandex)
    "Refresh the selected player on your Mac" -> stringResource(R.string.refresh_player)
    "Allow Bridgey in System Settings → Privacy & Security → Automation" -> stringResource(R.string.allow_automation)
    "Open the Yandex Music desktop player on your Mac and select a track" -> stringResource(R.string.choose_yandex_track)
    else -> detail
}
