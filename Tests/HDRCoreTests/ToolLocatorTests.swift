import XCTest
@testable import HDRCore

final class ToolLocatorTests: XCTestCase {
    func testOverrideThenPATHThenStandardDirectoriesWithoutDuplicates() {
        let directories = ToolLocator.searchDirectories(environment: [
            "HDR_TOOL_DIR": "/custom/tools/",
            "PATH": "/opt/local/bin::relative/bin:/Users/me/.local/bin:/usr/bin:/custom/tools"
        ])
        XCTAssertEqual(directories, [
            "/custom/tools", "/opt/local/bin", "/Users/me/.local/bin", "/usr/bin",
            "/opt/homebrew/bin", "/usr/local/bin"
        ])
    }

    func testFinderLaunchWithoutPATHStillFindsHomebrew() {
        XCTAssertEqual(ToolLocator.searchDirectories(environment: [:]), ToolLocator.standardDirectories)
        let found = ToolLocator.path(of: "yt-dlp", environment: [:]) { $0 == "/opt/homebrew/bin/yt-dlp" }
        XCTAssertEqual(found, "/opt/homebrew/bin/yt-dlp")
    }

    func testToolsOnPATHWinOverStandardDirectories() {
        let executables: Set = ["/Users/me/.local/bin/yt-dlp", "/opt/homebrew/bin/yt-dlp"]
        let found = ToolLocator.path(of: "yt-dlp", environment: ["PATH": "/Users/me/.local/bin"]) { executables.contains($0) }
        XCTAssertEqual(found, "/Users/me/.local/bin/yt-dlp")
    }

    func testDirectoryMustHoldEveryTool() {
        let executables: Set = ["/opt/local/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/opt/homebrew/bin/ffprobe"]
        let directory = ToolLocator.directory(containing: ["ffmpeg", "ffprobe"], environment: ["PATH": "/opt/local/bin"]) {
            executables.contains($0)
        }
        XCTAssertEqual(directory, "/opt/homebrew/bin")
        XCTAssertNil(ToolLocator.directory(containing: ["ffmpeg", "missing"], environment: [:]) { executables.contains($0) })
    }

    func testChildPATHPutsTheFoundDirectoryFirstAndEndsWithBin() {
        XCTAssertEqual(
            ToolLocator.childPATH(first: ["/opt/local/bin"], environment: ["PATH": "/opt/local/bin:/usr/bin"]),
            "/opt/local/bin:/usr/bin:/opt/homebrew/bin:/usr/local/bin:/bin"
        )
    }

    func testNotFoundMessageNamesTheOverride() {
        XCTAssertTrue(ToolLocator.notFoundMessage(["yt-dlp", "ffmpeg"]).contains("HDR_TOOL_DIR"))
        XCTAssertTrue(ToolLocator.notFoundMessage(["yt-dlp", "ffmpeg"], korean: true).contains("찾을 수 없습니다"))
    }
}
