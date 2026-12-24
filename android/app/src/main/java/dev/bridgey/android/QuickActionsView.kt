package dev.bridgey.android

import android.content.ClipboardManager
import android.content.Context
import android.graphics.BitmapFactory
import android.os.SystemClock
import android.util.Base64
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlin.math.roundToInt

@Composable
internal fun QuickActionsCard(actions: QuickActions, linksEnabled: Boolean, mediaEnabled: Boolean) {
    val link by actions.receivedLink.collectAsState()
    val status by actions.status.collectAsState()
    val media by actions.media.collectAsState()
    val context = LocalContext.current
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (linksEnabled) {
                Text("Web links", style = MaterialTheme.typography.titleMedium)
                Button(onClick = {
                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    val text = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty()
                    actions.sendLink(text)
                }) { Text("Send copied link to Mac") }
                link?.let { url ->
                    Text(url, maxLines = 4)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = actions::openLink) { Text("Open link") }
                        TextButton(onClick = actions::dismissLink) { Text("Dismiss") }
                    }
                }
            }
            if (mediaEnabled) {
                val playerName = if (media.buttonsOnly) stringResource(R.string.yandex_music) else media.player
                Text("Mac media · $playerName", style = MaterialTheme.typography.titleMedium)
                if (media.detail.isNotEmpty()) Text(media.detail)
                if (media.title.isNotEmpty()) Text(media.title, maxLines = 2)
                if (media.artist.isNotEmpty()) Text(media.artist, maxLines = 2)
                val artwork = remember(media.artwork) {
                    runCatching {
                        val bytes = Base64.decode(media.artwork ?: return@runCatching null, Base64.DEFAULT)
                        if (bytes.size > 16384) return@runCatching null
                        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                        if (bounds.outWidth !in 1..128 || bounds.outHeight !in 1..128) return@runCatching null
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
                    }.getOrNull()
                }
                artwork?.let { Image(it, contentDescription = "Album artwork", modifier = Modifier.size(96.dp)) }
                if (!media.buttonsOnly || media.hasTransport) {
                    PlaybackButtons(media) { action -> actions.request(BridgeyFeature.MEDIA, action) }
                }
                key(media.player, media.title, media.artist, media.duration) {
                    if (media.duration > 0) {
                        val live by produceState(media.positionMs(SystemClock.elapsedRealtime()), media.sampleMs, media.playing) {
                            do {
                                value = media.positionMs(SystemClock.elapsedRealtime())
                                if (!media.playing || value >= media.duration * 1000L) break
                                delay(250)
                            } while (true)
                        }
                        var dragged by remember { mutableStateOf<Float?>(null) }
                        val position = dragged ?: (live / 1000f)
                        Text("${formatMediaTime(position.toInt())} / ${formatMediaTime(media.duration)}")
                        Slider(value = position, enabled = "seek" in media.controls,
                            onValueChange = { dragged = it }, valueRange = 0f..media.duration.toFloat(),
                            onValueChangeFinished = {
                                dragged?.let { actions.request(BridgeyFeature.MEDIA, "seek", it.roundToInt().toString()) }
                                dragged = null
                            })
                    }
                    if ("volume" in media.controls) {
                        var dragged by remember { mutableStateOf<Float?>(null) }
                        val volume = dragged ?: media.volume.toFloat()
                        Text("Player volume · ${volume.roundToInt()}%")
                        Slider(value = volume, onValueChange = { dragged = it }, valueRange = 0f..100f,
                            onValueChangeFinished = {
                                dragged?.let { actions.request(BridgeyFeature.MEDIA, "volume", it.roundToInt().toString()) }
                                dragged = null
                            })
                    }
                }
            }
            status?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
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
            onClick = { onControl("toggle") },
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
