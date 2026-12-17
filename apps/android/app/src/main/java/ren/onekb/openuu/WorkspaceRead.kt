package ren.onekb.openuu

internal data class WorkspaceRead(val host: String, val pin: String, val window: Int, val bot: String?, val event: String) {
    fun matches(host: String, pin: String?, window: Int, control: Boolean, unread: Boolean, bot: String?): Boolean =
        control && unread && host.isNotBlank() && this.host == host && this.pin == pin && this.window == window &&
            window != 0 && event.isNotBlank() && this.bot == bot

    companion object {
        fun batches(ids: List<String>) = ids.filter { it.isNotBlank() }.distinct().chunked(120)
    }
}
