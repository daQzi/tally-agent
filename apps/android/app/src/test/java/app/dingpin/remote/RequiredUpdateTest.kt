package app.dingpin.remote

import app.dingpin.remote.core.update.AppUpdater
import app.dingpin.remote.core.update.UpdateReleaseInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class RequiredUpdateTest {
    @Test
    fun confirmedRequirementSurvivesReloadUntilTheInstalledVersionMeetsIt() {
        val current = AppUpdater.currentVersion()
        val nextMajor = (current.substringBefore('.').toInt() + 1).toString() + ".0.0"
        val release = UpdateReleaseInfo(
            tagName = "v$nextMajor",
            version = nextMajor,
            releaseTitle = "Tally",
            htmlUrl = "https://github.com/daQzi/tally-agent/releases/",
            assetName = "Tally-Android-arm64.apk",
            downloadUrl = "https://example.com/tally.apk",
            sizeBytes = 1,
            expectedSha256 = "a".repeat(64),
            isPrerelease = false,
            minimumVersion = nextMajor
        )

        assertEquals(release, AppUpdater.decodeRequiredRelease(AppUpdater.encodeRequiredRelease(release)))
        assertNull(AppUpdater.decodeRequiredRelease(AppUpdater.encodeRequiredRelease(release.copy(minimumVersion = current))))
        assertNull(AppUpdater.decodeRequiredRelease(AppUpdater.encodeRequiredRelease(release.copy(minimumVersion = null))))
    }
}
