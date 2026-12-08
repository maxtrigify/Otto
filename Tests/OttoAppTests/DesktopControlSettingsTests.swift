import Foundation
import Testing

@testable import OttoApp

@Suite("Desktop control install helper")
struct DesktopControlSettingsTests {
  @Test("Retries Homebrew install with auto-update when formula index is stale")
  func retriesOnMissingFormulaError() {
    #expect(
      DesktopControlSetupModel.shouldRetryAfterBrewUpdate(
        #"Error: No available formula with the name "agent-desktop"."#
      )
    )
    #expect(
      DesktopControlSetupModel.shouldRetryAfterBrewUpdate(
        "Warning: No formulae found in taps."
      )
    )
    #expect(
      !DesktopControlSetupModel.shouldRetryAfterBrewUpdate(
        "Error: Permission denied @ rb_sysopen"
      )
    )
  }

  @Test("Falls back to stdout and exit status when stderr is empty")
  func combinedErrorOutputPrefersStderrThenStdoutThenExitCode() {
    let fromStderr = DesktopControlSetupModel.combinedErrorOutput(
      stderr: Data("fatal: brew error\n".utf8),
      stdout: Data("stdout detail".utf8),
      exitCode: 1
    )
    #expect(fromStderr == "fatal: brew error")

    let fromStdout = DesktopControlSetupModel.combinedErrorOutput(
      stderr: Data("  \n".utf8),
      stdout: Data("stdout detail\n".utf8),
      exitCode: 1
    )
    #expect(fromStdout == "stdout detail")

    let fromCode = DesktopControlSetupModel.combinedErrorOutput(
      stderr: Data(),
      stdout: Data(),
      exitCode: 127
    )
    #expect(fromCode == "exit status 127")
  }
}
