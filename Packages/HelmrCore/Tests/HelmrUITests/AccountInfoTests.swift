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

    // GitHub answered: it rejected the credential.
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

/// A credential GitHub never saw is not one it rejected.
@MainActor @Test func aMissingCredentialIsNotCalledRejected() async {
    let account = AccountInfo()
    var asked = 0
    // The transport answers a call without a credential as if GitHub had rejected one.
    await account.refresh(source: .githubCLI, token: { nil },
                          login: { asked += 1; throw GitHubError.unauthorized })
    #expect(account.line == "Not signed in")
    #expect(asked == 0) // GitHub is not asked without a credential

    await account.refresh(source: .pastedToken, token: { "github_pat_example" },
                          login: { throw GitHubError.unauthorized })
    #expect(account.line == "Not signed in (GitHub rejected the sign-in)")

    await account.refresh(source: .githubCLI, token: { "gho_example" }, login: { "octocat" })
    #expect(account.line == "octocat")
    #expect(account.source == .githubCLI)

    await account.refresh(source: .githubCLI, token: { "gho_example" },
                          login: { throw GitHubError.transport("offline") })
    #expect(account.line == "Connected (GitHub could not be reached)")

    await account.refresh(source: nil, token: { "gho_example" }, login: { "octocat" })
    #expect(account.line == "Not connected") // no credential chosen at all
    #expect(account.source == nil)
}
