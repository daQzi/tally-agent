package app.dingpin.remote

import app.dingpin.remote.core.diagnostics.ConnectionDebugLog
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ConnectionDebugLogTest {
    @Test
    fun hidesPairingDetailsButKeepsTheFailure() {
        val log = ConnectionDebugLog.redact(
            "connect failed: HTTP 429 https://example.test/v1/resolve/123456789?extra=private " +
                "code 123 456 789 PIN: 123456 from [2001:db8::abcd]:39481 or 192.168.1.2 token=relay_secret",
            target = "123456789",
            pin = "123456"
        )

        assertTrue(log.contains("HTTP 429"))
        for (secret in listOf("123 456 789", "123456", "private", "2001:db8", "192.168.1.2", "relay_secret")) {
            assertFalse(log.contains(secret))
        }
        assertEquals(
            "connected: host authentication passed",
            ConnectionDebugLog.redact("connected to host: Personal Computer", "", "")
        )
    }
}
