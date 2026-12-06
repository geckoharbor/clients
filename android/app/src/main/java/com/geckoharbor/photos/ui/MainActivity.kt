package com.geckoharbor.photos.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.work.WorkInfo
import androidx.work.WorkManager
import com.geckoharbor.photos.data.BackupDb
import com.geckoharbor.photos.media.MediaScanner
import com.geckoharbor.photos.net.NasApi
import com.geckoharbor.photos.net.PairLink
import com.geckoharbor.photos.net.groupFingerprint
import com.geckoharbor.photos.store.Settings
import com.geckoharbor.photos.work.AlertWorker
import com.geckoharbor.photos.work.Scheduler
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.DateFormat
import java.util.Date

class MainActivity : ComponentActivity() {
    private var linkFromIntent by mutableStateOf<PairLink?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        linkFromIntent = PairLink.parse(intent?.dataString)
        setContent {
            val dark = isSystemInDarkTheme()
            MaterialTheme(colorScheme = if (dark) darkColorScheme(primary = Color(0xFF67E8F9)) else lightColorScheme(primary = Color(0xFF0E7490))) {
                Surface(Modifier.fillMaxSize()) {
                    Box { Root(linkFromIntent) { linkFromIntent = null } }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        PairLink.parse(intent.dataString)?.let { linkFromIntent = it }
    }
}

@Composable
private fun Box(content: @Composable () -> Unit) = Column(Modifier.fillMaxSize().safeDrawingPadding()) { content() }

@Composable
private fun Root(link: PairLink?, linkUsed: () -> Unit) {
    val ctx = LocalContext.current
    val settings = remember { Settings(ctx) }
    var paired by remember { mutableStateOf(settings.paired) }
    if (!paired || link != null) {
        PairScreen(settings, link) { paired = true; linkUsed() }
    } else {
        HomeScreen(settings) { paired = false }
    }
}

// ------------------------------------------------------------------ pairing

@Composable
private fun PairScreen(settings: Settings, fromLink: PairLink?, onPaired: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var url by remember { mutableStateOf(fromLink?.url ?: "") }
    var code by remember { mutableStateOf(fromLink?.code ?: "") }
    var expectedFp by remember { mutableStateOf(fromLink?.fingerprint) }
    var probe by remember { mutableStateOf<Pair<String, String>?>(null) }      // NAS name, fingerprint seen
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }

    fun look() {
        val u = PairLink.normalizeUrl(url) ?: run { error = "Enter the NAS's address, for example 192.168.1.20:8743"; return }
        busy = true; error = null; probe = null
        scope.launch {
            try {
                val p = withContext(Dispatchers.IO) { NasApi.probe(u) }
                url = u
                if (expectedFp != null && expectedFp != p.second) {
                    error = "The NAS's certificate doesn't match the QR code. Don't pair: someone may be in between. Check the address and scan again."
                } else probe = p
            } catch (e: Exception) {
                error = "Can't reach the NAS at $u: ${e.message}. Is the phone on the same network, and is Phone Connect set up on the NAS?"
            } finally { busy = false }
        }
    }

    val scan = rememberLauncherForActivityResult(ScanContract()) { r ->
        val l = PairLink.parse(r.contents)
        if (l == null) { if (r.contents != null) error = "That QR code isn't a GeckoHarbor pairing code" } else {
            url = l.url; code = l.code; expectedFp = l.fingerprint; look()
        }
    }
    LaunchedEffect(fromLink) { if (fromLink != null) look() }

    LazyColumn(Modifier.fillMaxSize().padding(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        item {
            Text("GeckoHarbor", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
            Text("Back up your photos and videos to your GeckoHarbor NAS, as originals, in folders by date.")
        }
        item {
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("Pair with my NAS", style = MaterialTheme.typography.titleMedium)
                    Text("On the NAS, open Phone Connect and click Pair a phone. Scan the QR code it shows:", style = MaterialTheme.typography.bodyMedium)
                    Button(onClick = {
                        scan.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setPrompt("Scan the QR code in Phone Connect").setBeepEnabled(false).setOrientationLocked(false))
                    }, enabled = !busy) { Text("Scan the QR code") }
                    HorizontalDivider()
                    Text("Or enter it by hand:", style = MaterialTheme.typography.bodyMedium)
                    OutlinedTextField(url, { url = it; probe = null; expectedFp = null }, label = { Text("NAS address") },
                        placeholder = { Text("192.168.1.20:8743") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(code, { code = it.uppercase().take(9) }, label = { Text("Pairing code") }, placeholder = { Text("K7QM-2X9D") },
                        singleLine = true, keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters), modifier = Modifier.fillMaxWidth())
                    if (probe == null) OutlinedButton(onClick = { look() }, enabled = !busy && url.isNotBlank()) { Text("Connect") }
                }
            }
        }
        probe?.let { (name, fp) ->
            item {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(name, style = MaterialTheme.typography.titleMedium)
                        Text(url, style = MaterialTheme.typography.bodySmall)
                        Text(if (expectedFp != null) "Its certificate matches the QR code: the connection is encrypted and goes to your NAS."
                             else "Check that the NAS shows this certificate fingerprint (Pair a phone):", style = MaterialTheme.typography.bodyMedium)
                        Text(groupFingerprint(fp), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall)
                        Button(enabled = !busy && code.replace("-", "").length == 8, onClick = {
                            busy = true; error = null
                            scope.launch {
                                try {
                                    val r = withContext(Dispatchers.IO) { NasApi(url, fp).pair(code, deviceName()) }
                                    settings.url = url; settings.fingerprint = fp; settings.token = r.getString("token")
                                    settings.deviceId = r.optString("device_id"); settings.nasName = r.optString("nas_name", name)
                                    settings.share = r.optString("share"); settings.folder = r.optString("folder").ifBlank { null }; settings.shares = (0 until (r.optJSONArray("shares")?.length() ?: 0)).map { r.getJSONArray("shares").getString(it) }
                                    settings.lastError = null
                                    AlertWorker.remember(ctx, r.optJSONObject("alerts"))
                                    Scheduler.apply(ctx)
                                    onPaired()
                                } catch (e: Exception) { error = e.message ?: "Pairing failed" } finally { busy = false }
                            }
                        }) { Text(if (expectedFp != null) "Pair" else "It matches: pair") }
                    }
                }
            }
        }
        if (busy) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
        error?.let { item { Text(it, color = MaterialTheme.colorScheme.error) } }
    }
}

private fun deviceName(): String = listOf(Build.MANUFACTURER.replaceFirstChar { it.uppercase() }, Build.MODEL)
    .distinct().joinToString(" ").take(60)

// ------------------------------------------------------------------ home: status, albums, settings

@Composable
private fun HomeScreen(settings: Settings, onUnpaired: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val db = remember { BackupDb(ctx) }
    val scanner = remember { MediaScanner(ctx) }
    var tick by remember { mutableIntStateOf(0) }
    var counts by remember { mutableStateOf(db.counts()) }
    var failed by remember { mutableStateOf(listOf<BackupDb.Item>()) }
    var albums by remember { mutableStateOf(listOf<MediaScanner.Album>()) }
    var granted by remember { mutableStateOf(hasMedia(ctx)) }
    var locOk by remember { mutableStateOf(scanner.hasLocationAccess()) }
    var withoutLoc by remember { mutableStateOf(settings.allowWithoutLocation) }
    var noLocCount by remember { mutableIntStateOf(0) }
    var askWithout by remember { mutableStateOf(false) }
    var nasInfo by remember { mutableStateOf<String?>(null) }
    var shares by remember { mutableStateOf(settings.shares) }
    var confirmUnpair by remember { mutableStateOf(false) }
    val works by WorkManager.getInstance(ctx).getWorkInfosForUniqueWorkFlow("backup-now").collectAsStateWithLifecycle(emptyList())
    val periodic by WorkManager.getInstance(ctx).getWorkInfosForUniqueWorkFlow("backup-periodic").collectAsStateWithLifecycle(emptyList())
    val running = (works + periodic).firstOrNull { it.state == WorkInfo.State.RUNNING }

    val perms = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        granted = hasMedia(ctx)
        val had = locOk
        locOk = scanner.hasLocationAccess()
        if (locOk && !had) { settings.lastError = null; Scheduler.backupNow(ctx) }       // the paused backup continues
        if (granted) albums = scanner.albums(settings.includeVideos)
    }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        scope.launch(Dispatchers.IO) {
            var n = 0
            uris.forEach { if (scanner.addPicked(db, it) != null) n++ }
            if (n > 0) Scheduler.backupNow(ctx)
            tick++
        }
    }

    LaunchedEffect(Unit) {
        if (!granted) perms.launch(MediaScanner.permissions() + if (Build.VERSION.SDK_INT >= 33) arrayOf(Manifest.permission.POST_NOTIFICATIONS) else emptyArray())
        else albums = scanner.albums(settings.includeVideos)
        // the NAS's own view: reachable, its folders and free space
        nasInfo = withContext(Dispatchers.IO) {
            try {
                val st = NasApi(settings.url!!, settings.fingerprint!!, settings.token).status()
                settings.nasName = st.optString("nas_name"); settings.share = st.optString("share")
                AlertWorker.remember(ctx, st.optJSONObject("alerts"))
                st.optJSONObject("device")?.optString("folder")?.takeIf { it.isNotBlank() }?.let { settings.folder = it }
                val arr = st.getJSONArray("shares")
                settings.shares = (0 until arr.length()).map { arr.getJSONObject(it).getString("name") }
                val cur = (0 until arr.length()).map { arr.getJSONObject(it) }.firstOrNull { it.getString("name") == settings.share }
                "Connected" + (cur?.let { " · ${fmtBytes(it.getLong("free"))} free" } ?: "")
            } catch (e: com.geckoharbor.photos.net.NasError) {
                if (e.status == 401) { settings.token = null; withContext(Dispatchers.Main) { onUnpaired() } }
                e.message
            } catch (e: javax.net.ssl.SSLException) {
                "The NAS's certificate isn't the one this phone paired with"
            } catch (e: Exception) {
                "Not reachable now (${e.message ?: "no connection"})"
            }
        }
        shares = settings.shares
    }
    LaunchedEffect(tick, running?.progress) {
        while (true) {
            counts = withContext(Dispatchers.IO) { db.counts() }
            noLocCount = withContext(Dispatchers.IO) { db.withoutLocationCount() }
            locOk = scanner.hasLocationAccess()             // also after it was changed in Android's settings
            failed = withContext(Dispatchers.IO) { db.failed() }
            delay(2000)
        }
    }

    LazyColumn(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item { Text("GeckoHarbor", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold) }
        item {
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(settings.nasName ?: "Your NAS", style = MaterialTheme.typography.titleMedium)
                    Text("${settings.url} · ${nasInfo ?: "checking…"}", style = MaterialTheme.typography.bodySmall)
                    Text("Backs up to ${settings.share ?: "–"}/${settings.folder ?: "this phone's folder"}, in folders by date (…/2026/11/16/…)", style = MaterialTheme.typography.bodyMedium)
                    if (shares.size > 1) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        shares.forEach { name ->
                            OutlinedButton(enabled = name != settings.share, onClick = {
                                scope.launch {
                                    try {
                                        withContext(Dispatchers.IO) { NasApi(settings.url!!, settings.fingerprint!!, settings.token).setShare(name) }
                                        settings.share = name; tick++
                                    } catch (e: Exception) { settings.lastError = e.message; tick++ }
                                }
                            }) { Text(name) }
                        }
                    }
                    HorizontalDivider(Modifier.padding(vertical = 6.dp))
                    Stat("Waiting", "${counts.pending}" + if (counts.pendingBytes > 0 && counts.pending > 0) " (${fmtBytes(counts.pendingBytes)})" else "")
                    Stat("Backed up", "${counts.done}")
                    Stat("Failed", "${counts.failed}")
                    Stat("Location data", if (locOk) "kept in every photo" else if (withoutLoc) "not kept (your choice)" else "waiting for access")
                    if (noLocCount > 0) Stat("Backed up without location", "$noLocCount")
                    Stat("Last successful backup", settings.lastSuccess.takeIf { it > 0 }?.let { DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(it)) } ?: "never")
                    running?.progress?.let { p ->
                        val size = p.getLong("size", 0); val sent = p.getLong("sent", 0)
                        if (size > 0) {
                            Text("Uploading ${p.getString("name") ?: ""}", style = MaterialTheme.typography.bodySmall)
                            LinearProgressIndicator(progress = { sent.toFloat() / size }, modifier = Modifier.fillMaxWidth())
                        } else if (running.state == WorkInfo.State.RUNNING) LinearProgressIndicator(Modifier.fillMaxWidth())
                    }
                    settings.lastError?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = { Scheduler.backupNow(ctx); tick++ }) { Text("Back up now") }
                        OutlinedButton(onClick = { pick.launch(arrayOf("image/*", "video/*")) }) { Text("Upload photos…") }
                    }
                    if (!settings.useCellular) Text("Uploads wait for Wi-Fi (Settings below).", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        if (!locOk) item {
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(if (withoutLoc) "Backing up without location" else "Allow access to photo locations",
                        style = MaterialTheme.typography.titleMedium, color = if (withoutLoc) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.error)
                    Text(if (withoutLoc) "You chose to back up photos without where they were taken: their GPS location (latitude, longitude, altitude, direction and GPS time) is missing on the NAS, so Immich can't show them on the map. Allow access to keep it from now on."
                         else "Android hides where your photos were taken (GPS latitude, longitude, altitude, direction and GPS time) from GeckoHarbor. So that the copies on your NAS keep it, for Immich's map too, allow access. Until then nothing is backed up, so no photo arrives on the NAS without its location.",
                        style = MaterialTheme.typography.bodyMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = {
                            val act = ctx as? android.app.Activity
                            if (act != null && !androidx.core.app.ActivityCompat.shouldShowRequestPermissionRationale(act, Manifest.permission.ACCESS_MEDIA_LOCATION)
                                && settings.askedLocation) {
                                // Android doesn't ask again after "Don't allow" twice: its settings page for the app
                                ctx.startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    android.net.Uri.fromParts("package", ctx.packageName, null)))
                            } else {
                                settings.askedLocation = true
                                perms.launch(arrayOf(Manifest.permission.ACCESS_MEDIA_LOCATION))
                            }
                        }) { Text("Allow access") }
                        if (withoutLoc) OutlinedButton(onClick = { settings.allowWithoutLocation = false; withoutLoc = false }) { Text("Wait for access instead") }
                        else OutlinedButton(onClick = { askWithout = true }) { Text("Back up without location…") }
                    }
                }
            }
        }
        if (counts.failed > 0) item {
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Couldn't be backed up", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                        TextButton(onClick = { scope.launch(Dispatchers.IO) { db.retryFailed(); Scheduler.backupNow(ctx); tick++ } }) { Text("Retry") }
                    }
                    failed.take(20).forEach { Text("${it.name}: ${it.error ?: "failed"}", style = MaterialTheme.typography.bodySmall) }
                }
            }
        }
        item { Text("Albums to back up", style = MaterialTheme.typography.titleMedium) }
        if (!granted) item {
            Column {
                Text("GeckoHarbor needs access to your photos and videos (with their location) to back them up.")
                Button(onClick = { perms.launch(MediaScanner.permissions()) }) { Text("Allow access") }
            }
        }
        items(albums, key = { it.id }) { a ->
            var on by remember(a.id) { mutableStateOf(a.id in settings.albums || (!settings.albumsChosen && a.camera)) }
            LaunchedEffect(a.id) { if (!settings.albumsChosen && a.camera) settings.albums = settings.albums + a.id }
            Row(Modifier.fillMaxWidth().clickable {
                on = !on; settings.albumsChosen = true
                settings.albums = if (on) settings.albums + a.id else settings.albums - a.id
            }, verticalAlignment = Alignment.CenterVertically) {
                Checkbox(on, null)
                Spacer(Modifier.width(8.dp))
                Column { Text(a.name + if (a.camera) " (camera)" else ""); Text("${a.count} items", style = MaterialTheme.typography.bodySmall) }
            }
        }
        item { Text("Settings", style = MaterialTheme.typography.titleMedium) }
        item { Toggle("Back up automatically", "New photos in the chosen albums, in the background", settings.autoBackup) { settings.autoBackup = it; Scheduler.apply(ctx) } }
        item { Toggle("Use mobile data too", "Off: only on Wi-Fi", settings.useCellular) { settings.useCellular = it; Scheduler.apply(ctx) } }
        item { Toggle("Only while charging", "Automatic backups wait for the charger", settings.chargingOnly) { settings.chargingOnly = it; Scheduler.apply(ctx) } }
        item { Toggle("Notifications from the NAS", "A failing disk, a problem with a pool or a backup, and when it's fixed: also away from home, encrypted, checked about every 15 minutes", settings.alertsOn) { settings.alertsOn = it; AlertWorker.apply(ctx); if (it) AlertWorker.checkNow(ctx) } }
        item { Toggle("Include videos", "Videos in the chosen albums too", settings.includeVideos) { settings.includeVideos = it; albums = scanner.albums(it) } }
        item {
            Text("Backups are copies: deleting a photo on this phone never deletes it on the NAS. Files are uploaded unchanged (location, camera details and all) and checked on the NAS before they count as backed up.",
                style = MaterialTheme.typography.bodySmall)
        }
        item { TextButton(onClick = { confirmUnpair = true }) { Text("Unpair from ${settings.nasName ?: "the NAS"}") } }
    }

    if (askWithout) AlertDialog(onDismissRequest = { askWithout = false },
        title = { Text("Back up without location?") },
        text = { Text("The copies on your NAS won't say where the photos were taken: no GPS latitude, longitude, altitude, direction or GPS time, and Immich can't show them on the map. Everything else stays as it is. Photos backed up this way are counted on this screen; allowing access later keeps the location for new backups only.") },
        confirmButton = { TextButton(onClick = {
            settings.allowWithoutLocation = true; withoutLoc = true; askWithout = false; settings.lastError = null
            Scheduler.backupNow(ctx)
        }) { Text("Back up without location") } },
        dismissButton = { TextButton(onClick = { askWithout = false }) { Text("Cancel") } })

    if (confirmUnpair) AlertDialog(onDismissRequest = { confirmUnpair = false },
        title = { Text("Unpair from the NAS?") },
        text = { Text("This phone stops backing up. Photos already on the NAS stay there. To remove this phone on the NAS too, use Phone Connect → Phones.") },
        confirmButton = { TextButton(onClick = {
            settings.forget(); Scheduler.apply(ctx); AlertWorker.apply(ctx); confirmUnpair = false; onUnpaired()
        }) { Text("Unpair") } },
        dismissButton = { TextButton(onClick = { confirmUnpair = false }) { Text("Cancel") } })
}

@Composable
private fun Stat(k: String, v: String) = Row(Modifier.fillMaxWidth()) {
    Text(k, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
    Text(v, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
}

@Composable
private fun Toggle(title: String, sub: String, initial: Boolean, onChange: (Boolean) -> Unit) {
    var on by remember { mutableStateOf(initial) }
    Row(Modifier.fillMaxWidth().clickable { on = !on; onChange(on) }, verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) { Text(title); Text(sub, style = MaterialTheme.typography.bodySmall) }
        Switch(on, { on = it; onChange(it) })
    }
}

private fun hasMedia(ctx: android.content.Context): Boolean {
    val need = if (Build.VERSION.SDK_INT >= 33) listOf(Manifest.permission.READ_MEDIA_IMAGES) else listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    val partial = Build.VERSION.SDK_INT >= 34 &&
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) == PackageManager.PERMISSION_GRANTED
    return need.all { ContextCompat.checkSelfPermission(ctx, it) == PackageManager.PERMISSION_GRANTED } || partial
}

private fun fmtBytes(n: Long): String {
    var v = n.toDouble(); var i = 0
    val u = listOf("B", "KB", "MB", "GB", "TB")
    while (v >= 1000 && i < u.size - 1) { v /= 1000; i++ }
    return if (v >= 100 || i == 0) "${v.toLong()} ${u[i]}" else "%.1f %s".format(v, u[i])
}
