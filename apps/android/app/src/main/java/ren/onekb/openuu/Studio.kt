package ren.onekb.openuu

import app.dingpin.remote.core.protocol.CompanionPinSummary
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import kotlinx.serialization.Serializable
import org.json.JSONObject

@Serializable data class StudioRecipe(val id: String, val name: String, val preset: String, val text: String, val model: String, val skill: String)
@Serializable data class StudioWindow(val id: String, val name: String, val run: String, val model: String, val skill: String, val active: Boolean)
@Serializable data class StudioNote(val id: String, val name: String, val text: String)
@Serializable data class StudioTurn(val pin: String, val run: String, val question: String, val answer: String)
@Serializable data class StudioPlan(val id: String, val source: String, val target: String, val text: String, val action: String, val approval: String, val evidence: String)
@Serializable data class StudioState(
    val nonce: String, val status: String, val fingerprint: String, val serial: Long, val result: String, val busy: Boolean, val customModel: Boolean,
    val models: List<String>, val skills: Map<String, String>, val presets: List<StudioRecipe>, val recipes: List<StudioRecipe>,
    val windows: List<StudioWindow>, val notes: List<StudioNote>, val turns: List<StudioTurn>, val plans: List<StudioPlan>
)

// One draft per application; an operation always has one exact live window.
internal data class StudioTarget(val bundle: String, val name: String, val window: Int, val pid: Long = 0) {
    val key get() = bundle.lowercase()
    val reminder get() = when {
        listOf("codex", "cursor", "claude", "workbuddy", "vscode", "code.exe", "windsurf").any(key::contains) -> "desk.done"
        listOf("wechat", "weixin", "wework", "wxwork", "wecom", "feishu", "dingtalk", "lark", "slack").any(key::contains) -> "desk.mention"
        else -> "desk.watch"
    }
    val valid get() = key.isNotBlank() && key != OpenUUConstants.FULL_DESKTOP_BUNDLE_ID && window != 0 && window != OpenUUConstants.FULL_DESKTOP_WINDOW_ID
    fun matches(pin: CompanionPinSummary) = valid && !pin.isFullDesktop && pin.bundleID.equals(bundle, true) && pin.windowId?.toInt() == window
    fun resolve(apps: List<RemoteAppSummary>) = apps.firstOrNull { app ->
        valid && app.bundleId.equals(bundle, true) && !app.isInstalledOnly &&
            app.windows.any { it.windowId == window && (pid == 0L || it.ownerPid == pid) }
    }
}

internal class StudioMessage(input: String) {
    val text = input.trim()
    private val lower = text.lowercase()
    val keyword = listOf("关注：", "关注:", "watch:").firstOrNull(lower::startsWith)?.let { text.drop(it.length).trim() }.orEmpty()
    private val question = listOf("?", "？", "吗", "不要", "不用", "取消", "停止", "别提醒", "不提醒", "拟回复", "怎么", "如何", "don't", "do not", "stop ").any(lower::contains)
    val watch = keyword.isNotEmpty() || (!question && listOf("提醒我", "叫我", "通知我", "帮我盯", "帮我关注", "持续关注", "只提醒", "remind me", "notify me", "alert me").any(lower::contains))
}

// A prompt receipt, not a permission. The computer still verifies the
// device signature on every connection and decides whether it is trusted.
internal class StudioEnrollment(private val read: (String) -> String?, private val save: (String, String?) -> Unit) {
    private fun key(id: String) = "tally.studio.offered.$id"

    fun shouldRequest(state: StudioState, computer: String, canControl: Boolean): Boolean {
        if (!canControl || computer.isEmpty() || state.fingerprint.isEmpty() ||
            (state.status != "trusted" && state.status != "untrusted") || read(key(computer)) == state.fingerprint) return false
        save(key(computer), state.fingerprint)
        return state.status == "untrusted"
    }

    fun forget(id: String) = save(key(id), null)
}

// Memory only: returning from remote view keeps the draft; a different host or
// a new connection can never inherit it or a previously selected task.
internal class StudioDraft {
    var text by mutableStateOf("")
    var model by mutableStateOf("")
    var skill by mutableStateOf("")
    var pending by mutableStateOf("")
    var serial = 0L

    var failed by mutableStateOf(false)
    fun update(state: StudioState) {
        if (pending.isEmpty() || state.serial < serial || state.busy) return
        failed = state.result == "failed"
        if (failed && text.isEmpty()) text = pending
        pending = ""
    }
}

internal class StudioSigner {
    private val entry by lazy {
        val alias = "tally.studio.v1"
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!store.containsAlias(alias)) {
            KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").apply {
                initialize(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256).build())
            }.generateKeyPair()
        }
        store.getEntry(alias, null) as KeyStore.PrivateKeyEntry
    }
    // P-256 SubjectPublicKeyInfo ends with the uncompressed X9.63 point.
    private val point by lazy { entry.certificate.publicKey.encoded.takeLast(65).toByteArray().also { require(it.first() == 4.toByte()) } }
    val fingerprint by lazy { MessageDigest.getInstance("SHA-256").digest(point).take(6).joinToString("") { "%02x".format(it) } }
    fun sign(nonce: String, body: String): String {
        val signature = Signature.getInstance("SHA256withECDSA").run {
            initSign(entry.privateKey)
            update("Tally/Studio/1\n$nonce\n$body".toByteArray())
            sign()
        }
        return JSONObject().put("key", Base64.encodeToString(point, Base64.NO_WRAP)).put("body", body)
            .put("signature", Base64.encodeToString(signature, Base64.NO_WRAP)).toString()
    }
}
