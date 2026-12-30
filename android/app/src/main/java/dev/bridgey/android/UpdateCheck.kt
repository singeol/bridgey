package dev.bridgey.android

import android.content.Context
import android.content.Intent
import androidx.core.net.toUri
import android.os.Build
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.install.model.UpdateAvailability
import kotlinx.coroutines.*
import org.json.JSONObject
import java.net.URL
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume

private const val PLAY = "com.android.vending"
private const val RELEASES = "https://github.com/singeol/bridgey/releases/latest"
private enum class Check { Idle, Checking, Current, Available, Error }

internal object ReleaseVersion {
    private val stable = Regex("""(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})""")
    fun newer(tag: String, installed: String): Boolean {
        require(tag.startsWith("v") && stable.matches(tag.drop(1)))
        val base = installed.substringBefore('-')
        require(stable.matches(base))
        val current = base.split('.').map(String::toInt)
        val latest = tag.drop(1).split('.').map(String::toInt)
        for (i in current.indices) if (latest[i] != current[i]) return latest[i] > current[i]
        return '-' in installed
    }

    fun fromPlay(installer: String?, initiator: String?) = installer == PLAY || initiator == PLAY
}

@Suppress("DEPRECATION")
private fun Context.installedByPlay(): Boolean = if (Build.VERSION.SDK_INT >= 30) {
    val source = packageManager.getInstallSourceInfo(packageName)
    ReleaseVersion.fromPlay(source.installingPackageName, source.initiatingPackageName)
} else ReleaseVersion.fromPlay(packageManager.getInstallerPackageName(packageName), null)

private suspend fun checkPlay(context: Context): Check = suspendCancellableCoroutine { continuation ->
    AppUpdateManagerFactory.create(context.applicationContext).appUpdateInfo.addOnCompleteListener { task ->
        continuation.resume(when (if (task.isSuccessful) task.result.updateAvailability() else null) {
            UpdateAvailability.UPDATE_AVAILABLE, UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS -> Check.Available
            UpdateAvailability.UPDATE_NOT_AVAILABLE -> Check.Current
            else -> Check.Error
        })
    }
}

private fun checkDirect(version: String): Check {
    val conn = URL("https://api.github.com/repos/singeol/bridgey/releases/latest").openConnection() as HttpsURLConnection
    try {
        conn.instanceFollowRedirects = false
        conn.useCaches = false
        conn.connectTimeout = 6000
        conn.readTimeout = 6000
        conn.setRequestProperty("User-Agent", "Bridgey")
        require(conn.responseCode == 200)
        val response = conn.inputStream.bufferedReader().use { reader ->
            val buffer = CharArray(4096)
            val text = StringBuilder()
            while (true) {
                val count = reader.read(buffer)
                if (count < 0) break
                require(text.length + count <= 262144)
                text.append(buffer, 0, count)
            }
            JSONObject(text.toString())
        }
        require(!response.getBoolean("draft") && !response.getBoolean("prerelease"))
        return if (ReleaseVersion.newer(response.getString("tag_name"), version)) Check.Available else Check.Current
    } finally { conn.disconnect() }
}

@Composable
internal fun UpdateCheck() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val play = remember { runCatching { context.installedByPlay() }.getOrDefault(true) }
    val version = remember { context.packageManager.getPackageInfo(context.packageName, 0).versionName.orEmpty() }
    var state by remember { mutableStateOf(Check.Idle) }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("Bridgey $version", style = MaterialTheme.typography.titleMedium)
        Text(stringResource(if (play) R.string.update_play_hint else R.string.update_github_hint),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        TextButton(enabled = state != Check.Checking, onClick = {
            state = Check.Checking
            scope.launch {
                state = try {
                    withTimeoutOrNull(15_000) {
                        if (play) checkPlay(context) else withContext(Dispatchers.IO) { checkDirect(version) }
                    } ?: Check.Error
                } catch (cancel: CancellationException) { throw cancel }
                catch (_: Exception) { Check.Error }
            }
        }) { Text(stringResource(if (state == Check.Checking) R.string.update_checking else R.string.update_check)) }
        val result = when (state) {
            Check.Current -> R.string.update_current
            Check.Available -> R.string.update_available
            Check.Error -> R.string.update_failed
            else -> null
        }
        if (result != null) Text(stringResource(result), style = MaterialTheme.typography.bodyMedium)
        if (state == Check.Available || state == Check.Error) {
            TextButton(onClick = {
                val url = if (play) "https://play.google.com/store/apps/details?id=" + context.packageName else RELEASES
                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, url.toUri())) }
                    .onFailure { state = Check.Error }
            }) { Text(if (play) "Google Play ↗" else "GitHub ↗") }
        }
    }
}
