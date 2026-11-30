import Foundation
import Testing
import HelmrCore
@testable import HelmrUI

@MainActor @Test func theAccountLineSaysWhyTheLoginIsUnknown() {
    let account = AccountInfo()
    account.noCredential()
    #expect(account.line == "Not connected")

    account.source = .githubCLI
    account.lookupSucceeded("octocat")
    #expect(account.line == "octocat")

    // GitHub answered: the credential is rejected, or there is none to send.
    account.lookupFailed(GitHubError.unauthorized)
    #expect(account.line == "Not signed in (GitHub rejected the sign-in)")

    // GitHub did not answer: the credential is still the one in use.
    for error in [GitHubError.transport("offline"), .rateLimited, .http(502)] {
        account.lookupFailed(error)
        #expect(account.line == "Connected (GitHub could not be reached)")
    }

    account.lookupFailed(GitHubError.badResponse) // neither
    #expect(account.line == "Not connected")

    account.lookupSucceeded("octocat")
    #expect(account.line == "octocat")
}
