import XCTest
@testable import Type4Me

final class UpdateInfoTests: XCTestCase {

    func testDownloadURLUsesLocalAssetForLocalInstallations() throws {
        let update = try decodeUpdate("""
        {
          "version": "1.9.5",
          "date": "2026-06-01",
          "notes": "Fix updater",
          "cloud_dmg_url": "https://example.com/Type4Me-cloud.dmg",
          "cloud_dmg_size": 1234,
          "cloud_dmg_sha256": "cloudhash",
          "local_dmg_url": "https://example.com/Type4Me-local.dmg",
          "local_dmg_size": 5678,
          "local_dmg_sha256": "localhash"
        }
        """)

        XCTAssertEqual(
            update.downloadURL(isLocalInstallation: false).absoluteString,
            "https://example.com/Type4Me-cloud.dmg"
        )
        XCTAssertEqual(
            update.downloadURL(isLocalInstallation: true).absoluteString,
            "https://example.com/Type4Me-local.dmg"
        )
        XCTAssertEqual(update.dmgSHA256(isLocalInstallation: false), "cloudhash")
        XCTAssertEqual(update.dmgSHA256(isLocalInstallation: true), "localhash")
        XCTAssertEqual(update.dmgSize(isLocalInstallation: false), 1234)
        XCTAssertEqual(update.dmgSize(isLocalInstallation: true), 5678)
        XCTAssertNotNil(update.formattedSize(isLocalInstallation: false))
        XCTAssertNotNil(update.formattedSize(isLocalInstallation: true))
    }

    func testDownloadURLFallsBackToVariantSpecificReleaseAssetNames() throws {
        let update = try decodeUpdate("""
        {
          "version": "1.9.5",
          "date": "2026-06-01",
          "notes": "Fix updater"
        }
        """)

        XCTAssertEqual(
            update.downloadURL(isLocalInstallation: false).absoluteString,
            "https://github.com/BryceWG/type4me-bibi/releases/download/v1.9.5-bibi/Type4Me-BiBi-v1.9.5-bibi-cloud.dmg"
        )
        XCTAssertEqual(
            update.downloadURL(isLocalInstallation: true).absoluteString,
            "https://github.com/BryceWG/type4me-bibi/releases/download/v1.9.5-bibi/Type4Me-BiBi-v1.9.5-bibi-local-apple-silicon.dmg"
        )
    }

    func testDecodeGitHubReleasesParsesBiBiTagsAndSkipsDraftsAndOfficialTags() throws {
        let json = """
        [
          {
            "tag_name": "v3.4.3-bibi",
            "draft": false,
            "prerelease": false,
            "published_at": "2027-01-02T09:00:00Z",
            "body": "BiBi 3.4.3 release notes",
            "assets": [
              {
                "name": "SHA256SUMS.txt",
                "size": 128,
                "browser_download_url": "https://github.com/BryceWG/type4me-bibi/releases/download/v3.4.3-bibi/SHA256SUMS.txt"
              },
              {
                "name": "Type4Me-BiBi-v3.4.3-bibi-pure-universal.dmg",
                "size": 25000000,
                "browser_download_url": "https://github.com/BryceWG/type4me-bibi/releases/download/v3.4.3-bibi/Type4Me-BiBi-v3.4.3-bibi-pure-universal.dmg"
              }
            ]
          },
          {
            "tag_name": "v3.4.3-bibi.12",
            "draft": false,
            "prerelease": false,
            "published_at": "2027-01-03T01:00:00Z",
            "body": "Hotfix",
            "assets": []
          },
          {
            "tag_name": "v3.5.0-bibi",
            "draft": true,
            "prerelease": false,
            "published_at": "2027-01-04T00:00:00Z",
            "body": "Draft",
            "assets": []
          },
          {
            "tag_name": "v3.6.0",
            "draft": false,
            "prerelease": false,
            "published_at": "2027-01-05T00:00:00Z",
            "body": "Upstream only",
            "assets": []
          }
        ]
        """

        let releases = try UpdateChecker.decodeReleases(from: Data(json.utf8))
        XCTAssertEqual(releases.map(\.version), ["3.4.3", "3.4.3.12"])
        XCTAssertEqual(releases.first?.date, "2027-01-02")
        XCTAssertEqual(releases.first?.notes, "BiBi 3.4.3 release notes")
        XCTAssertEqual(
            releases.first?.resolvedDmgURL.absoluteString,
            "https://github.com/BryceWG/type4me-bibi/releases/download/v3.4.3-bibi/Type4Me-BiBi-v3.4.3-bibi-pure-universal.dmg"
        )
        XCTAssertEqual(releases.first?.cloudDmgSize, 25_000_000)
    }

    func testDownloadFailureMessageExplainsTooManyOpenFiles() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: 24)
        let urlError = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCannotOpenFile,
            userInfo: [NSUnderlyingErrorKey: posix]
        )

        let message = AppUpdater.downloadFailureMessage(
            for: urlError,
            fallback: "Too many open files"
        )

        XCTAssertTrue(
            message.contains("打开文件过多") || message.contains("Too many files"),
            message
        )
    }

    private func decodeUpdate(_ json: String) throws -> UpdateInfo {
        try JSONDecoder().decode(UpdateInfo.self, from: Data(json.utf8))
    }
}
