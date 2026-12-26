package app.dingpin.remote.core.notify

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PushDeliveryDiagnosticsTest {
    @Test
    fun detectOemBrandCoversMajorVendors() {
        assertEquals(OemBrand.XIAOMI, PushDeliveryDiagnostics.detectOemBrand("Xiaomi", "Redmi"))
        assertEquals(OemBrand.HUAWEI_HONOR, PushDeliveryDiagnostics.detectOemBrand("HONOR", "HONOR"))
        assertEquals(OemBrand.OPPO_ONEPLUS, PushDeliveryDiagnostics.detectOemBrand("OnePlus", "OnePlus"))
        assertEquals(OemBrand.VIVO_IQOO, PushDeliveryDiagnostics.detectOemBrand("vivo", "iQOO"))
        assertEquals(OemBrand.SAMSUNG, PushDeliveryDiagnostics.detectOemBrand("samsung", "samsung"))
        assertEquals(OemBrand.GENERIC, PushDeliveryDiagnostics.detectOemBrand("Google", "Pixel"))
    }

    @Test
    fun guideForProvidesThreeStepsForEveryBrand() {
        for (brand in OemBrand.entries) {
            val guide = PushDeliveryDiagnostics.guideFor(brand)
            assertTrue(guide.brandName.isNotBlank())
            assertEquals(3, guide.steps.size)
        }
    }

    @Test
    fun formatAlertTextMasksDetailsWhenHideDetailsEnabled() {
        val hidden = PushDeliveryDiagnostics.formatAlertText(
            title = "Codex · SecretProject",
            subtitle = "等待确认 rm -rf /tmp/foo",
            body = "命令详情：secret_token=123",
            hideDetails = true
        )
        assertEquals("Tally Agent", hidden.title)
        assertFalse(hidden.subtitle.contains("SecretProject"))
        assertFalse(hidden.body.contains("secret_token"))

        val visible = PushDeliveryDiagnostics.formatAlertText(
            title = "Codex · Tally-V2",
            subtitle = "已完成回复",
            body = "所有测试通过",
            hideDetails = false
        )
        assertEquals("Codex · Tally-V2", visible.title)
        assertEquals("已完成回复", visible.subtitle)
        assertEquals("所有测试通过", visible.body)
    }
}
