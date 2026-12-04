import Testing
@testable import PacemarkCore

struct RedactionTests {
    // P15
    @Test func redactionHidesTokens() {
        let leaked = "Authorization: Bearer sk-ant-sid01-abcDEF1234567890abcDEF1234567890xyz"
        let out = Redaction.redact(leaked)
        #expect(!out.contains("sk-ant-sid01-abcDEF1234567890abcDEF1234567890xyz"))
        #expect(out.contains("‹redacted›"))
    }
}
