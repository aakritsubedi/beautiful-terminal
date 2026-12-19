import Testing
import Sparkle
@testable import BeautifulTerm

@MainActor
@Suite struct UpdateTests {
    @Test func restartRequiresChoice() throws {
        let driver = Updates()
        var choice: SPUUserUpdateChoice?
        driver.showReady { choice = $0 }
        #expect(choice == nil)
        let later = try #require(driver.notice?.secondary)
        driver.respond(later)
        #expect(choice == .dismiss)
        #expect(driver.notice == nil)

        driver.showReady { choice = $0 }
        let restart = try #require(driver.notice?.primary)
        driver.respond(restart)
        #expect(choice == .install)
    }

    @Test func progressAndCancellation() throws {
        let driver = Updates()
        var cancelled = false
        driver.showDownloadInitiated { cancelled = true }
        driver.showDownloadDidReceiveExpectedContentLength(400)
        driver.showDownloadDidReceiveData(ofLength: 100)
        driver.showDownloadDidReceiveData(ofLength: 200)
        #expect(driver.notice?.fraction == 0.75)
        let cancel = try #require(driver.notice?.secondary)
        driver.respond(cancel)
        #expect(cancelled)
        #expect(driver.notice == nil)
    }

    @Test func newDownloadsResetProgress() {
        let driver = Updates()
        driver.showDownloadInitiated {}
        driver.showDownloadDidReceiveExpectedContentLength(40)
        driver.showDownloadDidReceiveData(ofLength: 60)
        #expect(driver.notice?.fraction == 1)
        driver.showDownloadDidStartExtractingUpdate()
        #expect(driver.notice?.secondary == nil)
        driver.showDownloadInitiated {}
        #expect(driver.notice?.fraction == nil)
    }
}
