import Testing
@testable import I18NCore

struct AddressTests {
    @Test(arguments: ["http://-test.ru", "my-.ru", "https://user@host.ru", "dev@@test.ru", "a..b@test.ru",
                      "a@test.ru/x", "192.168.1.1", "v1.2.3", "-n", "/tmp/file.pdf", "abc.ru/;rm", "foo..ru"])
    func rejectsNonAddresses(_ token: String) {
        #expect(!Detector.isAddress(Array(token.unicodeScalars)[...]))
    }
}
