// ABOUTME: Tests of what the menu says about the speech models.
// ABOUTME: Nothing is downloaded.

import Testing
@testable import meetingsmenu

@MainActor
@Test func readsTheProgressOfTheModelCheck() {
    #expect(ModelCheck.progress(in: "[setup] downloaded 340 MB") == "Downloaded 340 MB")
    #expect(ModelCheck.progress(in: "error: the speech models are not ready") == nil)
    #expect(ModelCheck.problem(in: "error: the speech models are not ready: offline") == "the speech models are not ready: offline")
    #expect(!ModelCheck.problem(in: "").isEmpty)
}
