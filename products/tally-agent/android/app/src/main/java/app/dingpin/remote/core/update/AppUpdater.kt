package app.dingpin.remote.core.update

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import app.dingpin.remote.BuildConfig
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.json.JSONObject
import ren.onekb.openuu.L10n
import ren.onekb.openuu.OpenUUNativeBridge

@Serializable
data class UpdateReleaseInfo(
    @SerialName("tag_name") val tagName: String,
    val version: String,
    @SerialName("title") val releaseTitle: String,
    @SerialName("html_url") val htmlUrl: String,
    @SerialName("asset_name") val assetName: String,
    @SerialName("download_url") val downloadUrl: String,
    @SerialName("asset_size") val sizeBytes: Long,
    @SerialName("sha256") val expectedSha256: String,
    @SerialName("prerelease") val isPrerelease: Boolean,
    @SerialName("minimum_version") val minimumVersion: String? = null
)

sealed interface UpdateUiState {
    data object Idle : UpdateUiState
    data object Checking : UpdateUiState
    data class UpToDate(val currentVersion: String) : UpdateUiState
    data class Available(val release: UpdateReleaseInfo) : UpdateUiState
    data class Downloading(val progressPercent: Int) : UpdateUiState
    data object Verifying : UpdateUiState
    data class ReadyToInstall(val apkFile: File, val release: UpdateReleaseInfo) : UpdateUiState
    data class Failed(val message: String) : UpdateUiState
}

object AppUpdater {
    private val sha256Pattern = Regex("[0-9a-fA-F]{64}")
    val RELEASES_PAGE_URL: String
        get() = ren.onekb.openuu.ManagedNetworkEndpoints.current.releasesPageUrl

    fun normalizeChannel(raw: String?): String =
        if (raw?.trim()?.equals("beta", ignoreCase = true) == true) "beta" else "stable"

    fun currentVersion(): String = BuildConfig.VERSION_NAME.ifBlank { "1.0.0" }

    @Serializable
    private data class CheckResult(val release: UpdateReleaseInfo?, val error: String?)

    private val updateJson = Json { ignoreUnknownKeys = true }

    fun encodeRequiredRelease(release: UpdateReleaseInfo): String = updateJson.encodeToString(release)

    fun decodeRequiredRelease(json: String?): UpdateReleaseInfo? = json?.let {
        runCatching { updateJson.decodeFromString<UpdateReleaseInfo>(it) }.getOrNull()
    }?.takeIf { release ->
        release.minimumVersion?.let { compareSemVer(currentVersion(), it) < 0 } == true
    }

    suspend fun checkForUpdates(context: Context, channel: String, forceRefresh: Boolean = false):
        Result<UpdateReleaseInfo?> = withContext(Dispatchers.IO) {
        runCatching {
            val signer = signerDigests(installedPackage(context)).singleOrNull().orEmpty()
            val request = JSONObject().apply {
                put("platform", "android")
                put("arch", if ("arm64-v8a" in Build.SUPPORTED_ABIS) "arm64" else "")
                put("channel", normalizeChannel(channel))
                put("version", currentVersion())
                put("build", BuildConfig.VERSION_CODE)
                put("android_signer", signer)
                put("debug", BuildConfig.DEBUG)
                put("manual", forceRefresh)
            }
            val result = updateJson.decodeFromString<CheckResult>(
                OpenUUNativeBridge.nativeCheckAppUpdateJson(request.toString())
            )
            check(result.error == null) { L10n.t("update.check_unavailable") }
            result.release
        }
    }

    @Suppress("DEPRECATION")
    private fun installedPackage(context: Context): PackageInfo {
        return context.packageManager.getPackageInfo(context.packageName, signingFlags())
    }

    private fun signingFlags(): Int = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        PackageManager.GET_SIGNING_CERTIFICATES
    } else {
        @Suppress("DEPRECATION")
        PackageManager.GET_SIGNATURES
    }

    @Suppress("DEPRECATION")
    private fun signerDigests(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners
        } else {
            info.signatures
        }
        return signatures.orEmpty().map { signature ->
            MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
                .joinToString("") { "%02x".format(it) }
        }.toSet()
    }

    @Suppress("DEPRECATION")
    private fun verifyApkCompatibility(context: Context, file: File) {
        val archive = context.packageManager.getPackageArchiveInfo(file.path, signingFlags())
        check(archive != null && archive.packageName == context.packageName) {
            L10n.t("update.package_incompatible")
        }
        val build = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            archive.longVersionCode
        } else {
            archive.versionCode.toLong()
        }
        val installedSigners = signerDigests(installedPackage(context))
        check(build > BuildConfig.VERSION_CODE && installedSigners.isNotEmpty() &&
            signerDigests(archive) == installedSigners) {
            L10n.t("update.package_incompatible")
        }
    }

    suspend fun downloadAndVerifyApk(
        context: Context,
        release: UpdateReleaseInfo,
        onProgress: (Int) -> Unit,
        onVerifying: () -> Unit
    ): Result<File> = withContext(Dispatchers.IO) {
        runCatching {
            check(sha256Pattern.matches(release.expectedSha256)) {
                L10n.t("update.checksum_missing")
            }
            val updatesDir = File(context.cacheDir, "updates").apply { mkdirs() }
            val safeName = File(release.assetName.ifBlank { "Tally-${release.tagName}-Android-arm64.apk" }).name
            val destFile = File(updatesDir, safeName)
            val partFile = File(updatesDir, "$safeName.part.apk")

            try {
                val conn = (URL(release.downloadUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    instanceFollowRedirects = true
                    connectTimeout = 20_000
                    readTimeout = 30_000
                    setRequestProperty("User-Agent", "Tally-Android/${currentVersion()}")
                }
                try {
                    val status = conn.responseCode
                    if (status !in 200..299) {
                        error("HTTP $status")
                    }
                    val totalBytes = conn.contentLengthLong.takeIf { it > 0L } ?: release.sizeBytes
                    val digest = MessageDigest.getInstance("SHA-256")
                    val buffer = ByteArray(32_768)
                    var received = 0L
                    var lastPct = -1

                    conn.inputStream.use { input ->
                        FileOutputStream(partFile).use { output ->
                            while (true) {
                                coroutineContext.ensureActive()
                                val read = input.read(buffer)
                                if (read <= 0) break
                                output.write(buffer, 0, read)
                                digest.update(buffer, 0, read)
                                received += read
                                if (totalBytes > 0L) {
                                    val pct = ((received * 100L) / totalBytes).toInt().coerceIn(0, 100)
                                    if (pct != lastPct) {
                                        lastPct = pct
                                        onProgress(pct)
                                    }
                                }
                            }
                        }
                    }

                    onVerifying()
                    val actualHex = digest.digest().joinToString("") { "%02x".format(it) }
                    if (!actualHex.equals(release.expectedSha256, ignoreCase = true)) {
                        error("SHA-256 checksum mismatch")
                    }

                    verifyApkCompatibility(context, partFile)
                    if (destFile.exists()) destFile.delete()
                    if (!partFile.renameTo(destFile)) {
                        partFile.copyTo(destFile, overwrite = true)
                        partFile.delete()
                    }
                    destFile
                } finally {
                    conn.disconnect()
                }
            } catch (t: Throwable) {
                partFile.delete()
                throw t
            }
        }
    }

    fun installApk(context: Context, apkFile: File): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !context.packageManager.canRequestPackageInstalls()) {
            val settingsIntent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${context.packageName}")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(settingsIntent)
            return false
        }

        val apkUri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", apkFile)
        val installIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(apkUri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(installIntent)
        return true
    }

    fun normalizeVersionTag(raw: String): String {
        var s = raw.trim()
        if (s.startsWith("v", ignoreCase = true)) s = s.substring(1)
        val plus = s.indexOf('+')
        if (plus >= 0) s = s.substring(0, plus)
        return s
    }

    fun compareSemVer(lhsRaw: String, rhsRaw: String): Int {
        val lhs = parseSemVer(lhsRaw)
        val rhs = parseSemVer(rhsRaw)

        if (lhs.major != rhs.major) return lhs.major.compareTo(rhs.major)
        if (lhs.minor != rhs.minor) return lhs.minor.compareTo(rhs.minor)
        if (lhs.patch != rhs.patch) return lhs.patch.compareTo(rhs.patch)

        val lhsStable = lhs.pre.isEmpty()
        val rhsStable = rhs.pre.isEmpty()
        if (lhsStable && rhsStable) return 0
        if (lhsStable) return 1
        if (rhsStable) return -1

        val count = minOf(lhs.pre.size, rhs.pre.size)
        for (i in 0 until count) {
            val a = lhs.pre[i]
            val b = rhs.pre[i]
            if (a == b) continue
            val aNum = a.toLongOrNull()
            val bNum = b.toLongOrNull()
            if (aNum != null && bNum != null) return aNum.compareTo(bNum)
            if (aNum != null) return -1
            if (bNum != null) return 1
            return a.compareTo(b)
        }
        return lhs.pre.size.compareTo(rhs.pre.size)
    }

    private data class SemVer(val major: Int, val minor: Int, val patch: Int, val pre: List<String>)

    private fun parseSemVer(raw: String): SemVer {
        var clean = normalizeVersionTag(raw)
        var pre: List<String> = emptyList()
        val hyphen = clean.indexOf('-')
        if (hyphen >= 0) {
            pre = clean.substring(hyphen + 1).split('.').filter { it.isNotEmpty() }
            clean = clean.substring(0, hyphen)
        }
        val parts = clean.split('.')
        return SemVer(
            major = parts.getOrNull(0)?.toIntOrNull() ?: 0,
            minor = parts.getOrNull(1)?.toIntOrNull() ?: 0,
            patch = parts.getOrNull(2)?.toIntOrNull() ?: 0,
            pre = pre
        )
    }
}
