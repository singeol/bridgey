package dev.bridgey.android

import android.app.Activity
import android.app.LocaleManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.edit
import androidx.core.graphics.drawable.toBitmap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.Collator
import java.util.Locale

internal enum class SettingsPage(val title: Int) {
    MAIN(R.string.settings), APPS(R.string.notification_apps), DEVICES(R.string.paired),
}

// Keep endonyms stable when changing the interface language.
internal val bridgeyLanguages = linkedMapOf(
    "en" to "English", "ru" to "Русский", "de" to "Deutsch", "es" to "Español",
    "fr" to "Français", "pt-BR" to "Português (Brasil)", "hi" to "हिन्दी",
)

private const val LANGUAGE_KEY = "language"
private fun Context.languagePreferences() = getSharedPreferences("bridgey_language", Context.MODE_PRIVATE)

private fun Context.selectedLanguage(): String {
    val tag = if (Build.VERSION.SDK_INT >= 33) {
        getSystemService(LocaleManager::class.java).applicationLocales[0]?.toLanguageTag()
    } else languagePreferences().getString(LANGUAGE_KEY, "")
    return tag?.takeIf { it in bridgeyLanguages }.orEmpty()
}

internal fun Context.withBridgeyLanguage(): Context {
    if (Build.VERSION.SDK_INT >= 33) return this
    val tag = selectedLanguage().ifEmpty { return this }
    return createConfigurationContext(Configuration(resources.configuration).apply {
        setLocale(Locale.forLanguageTag(tag))
    })
}

private fun Activity.applyLanguage(tag: String) {
    if (tag == selectedLanguage()) return
    if (Build.VERSION.SDK_INT >= 33) {
        getSystemService(LocaleManager::class.java).applicationLocales = LocaleList.forLanguageTags(tag)
    } else {
        languagePreferences().edit { putString(LANGUAGE_KEY, tag) }
        recreate()
    }
}

@Composable
internal fun SettingsLinks(deviceCount: Int, navigate: (SettingsPage) -> Unit) {
    val activity = LocalActivity.current ?: return
    val system = stringResource(R.string.language_system)
    val selected = activity.selectedLanguage()
    var showLanguages by rememberSaveable { mutableStateOf(false) }
    Card(modifier = Modifier.fillMaxWidth()) {
        SettingsLink(R.drawable.ic_language, stringResource(R.string.language_title),
            bridgeyLanguages[selected] ?: system) { showLanguages = true }
        HorizontalDivider(Modifier.padding(start = 56.dp))
        SettingsLink(R.drawable.ic_notification_apps, stringResource(R.string.notification_apps)) {
            navigate(SettingsPage.APPS)
        }
        HorizontalDivider(Modifier.padding(start = 56.dp))
        SettingsLink(R.drawable.ic_devices, stringResource(R.string.paired), deviceCount.toString()) {
            navigate(SettingsPage.DEVICES)
        }
    }
    if (showLanguages) {
        AlertDialog(
            onDismissRequest = { showLanguages = false },
            title = { Text(stringResource(R.string.language_title)) },
            text = {
                LazyColumn(Modifier.selectableGroup()) {
                    items((mapOf("" to system) + bridgeyLanguages).toList(), key = { it.first }) { (tag, name) ->
                        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
                            .selectable(selected == tag, role = Role.RadioButton) {
                                showLanguages = false
                                activity.applyLanguage(tag)
                            }, verticalAlignment = Alignment.CenterVertically) {
                            RadioButton(selected == tag, onClick = null)
                            Spacer(Modifier.width(14.dp))
                            Text(name)
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { showLanguages = false }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

@Composable
private fun SettingsLink(icon: Int, title: String, detail: String? = null, onOpen: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onOpen)
        .heightIn(min = 58.dp).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(painterResource(icon), null, tint = MaterialTheme.colorScheme.primary)
        Text(title, modifier = Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
        if (detail != null) Text(detail, style = MaterialTheme.typography.bodyMedium,
            modifier = Modifier.widthIn(max = 112.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
        Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null)
    }
}

internal data class NotificationApp(val id: String, val label: String)

internal fun notificationApps(launcher: Map<String, String>, observed: Map<String, String>, disabled: Set<String>,
    own: String, locale: Locale): List<NotificationApp> {
    val names = disabled.associateWith { it } + observed + launcher
    val collator = Collator.getInstance(locale)
    return names.filterKeys { it.isNotBlank() && it != own }.map { (id, name) ->
        NotificationApp(id, name.trim().ifEmpty { id })
    }.sortedWith(compareBy<NotificationApp, String>(collator) { it.label }.thenBy { it.id })
}

internal fun List<NotificationApp>.matching(query: String): List<NotificationApp> {
    val term = query.trim()
    return if (term.isEmpty()) this else filter {
        it.label.contains(term, ignoreCase = true) || it.id.contains(term, ignoreCase = true)
    }
}

@Suppress("DEPRECATION")
private fun Context.launcherApps(): Map<String, String> {
    val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
    return packageManager.queryIntentActivities(intent, 0).associate { entry ->
        val id = entry.activityInfo.packageName
        id to runCatching { entry.activityInfo.applicationInfo.loadLabel(packageManager).toString() }.getOrDefault(id)
    }
}

@Composable
internal fun NotificationAppsScreen(state: BridgeySettingsState, onChanged: (String, Boolean) -> Unit, modifier: Modifier) {
    val context = LocalContext.current
    var query by rememberSaveable { mutableStateOf("") }
    val launcher by produceState<Map<String, String>?>(null, context) {
        value = withContext(Dispatchers.IO) { runCatching { context.launcherApps() }.getOrDefault(emptyMap()) }
    }
    val locale = LocalConfiguration.current.locales[0]
    val apps = remember(launcher, state.notificationApplications, state.disabledNotificationPackages, locale) {
        notificationApps(launcher.orEmpty(), state.notificationApplications, state.disabledNotificationPackages,
            context.packageName, locale)
    }
    val filtered = remember(query, apps) { apps.matching(query) }
    Column(modifier.fillMaxSize().imePadding().padding(horizontal = 18.dp)) {
        OutlinedTextField(
            value = query, onValueChange = { query = it }, singleLine = true,
            modifier = Modifier.fillMaxWidth(), placeholder = { Text(stringResource(R.string.search_apps)) },
            leadingIcon = { Icon(Icons.Rounded.Search, null) },
            trailingIcon = {
                if (query.isNotEmpty()) IconButton(onClick = { query = "" }) {
                    Icon(Icons.Rounded.Close, stringResource(R.string.clear))
                }
            },
        )
        Text(stringResource(R.string.apps_hint), modifier = Modifier.padding(vertical = 12.dp),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (launcher == null) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (filtered.isEmpty() && launcher != null) {
            Text(stringResource(if (query.isBlank()) R.string.apps_empty else R.string.search_empty))
        }
        key(query) {
            LazyColumn(Modifier.fillMaxWidth(), contentPadding = PaddingValues(bottom = 16.dp)) {
                items(filtered, key = { it.id }) { app ->
                    val enabled = app.id !in state.disabledNotificationPackages
                    Row(Modifier.fillMaxWidth().toggleable(enabled, role = Role.Switch) { onChanged(app.id, it) }
                        .heightIn(min = 72.dp).padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        ApplicationIcon(app.id)
                        Column(Modifier.weight(1f)) {
                            Text(app.label, style = MaterialTheme.typography.titleMedium, maxLines = 2,
                                overflow = TextOverflow.Ellipsis)
                            Text(app.id, style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        Switch(checked = enabled, onCheckedChange = null)
                    }
                    HorizontalDivider(Modifier.padding(start = 54.dp))
                }
            }
        }
    }
}

@Composable
private fun ApplicationIcon(id: String) {
    val context = LocalContext.current
    val side = with(LocalDensity.current) { 40.dp.roundToPx() }
    val icon by produceState<ImageBitmap?>(null, id, context, side) {
        value = withContext(Dispatchers.IO) {
            runCatching { context.packageManager.getApplicationIcon(id).toBitmap(side, side).asImageBitmap() }.getOrNull()
        }
    }
    val current = icon
    if (current != null) Image(current, null, Modifier.size(40.dp))
    else Surface(shape = CircleShape, color = MaterialTheme.colorScheme.primaryContainer) {
        Icon(Icons.Rounded.Notifications, null, Modifier.size(40.dp).padding(9.dp))
    }
}
