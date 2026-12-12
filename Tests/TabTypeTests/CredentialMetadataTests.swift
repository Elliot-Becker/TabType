import XCTest
@testable import TabType

final class CredentialMetadataTests: XCTestCase {
    func testRevealedCredentialsRemainExcludedWithoutASecureRole() {
        for label in ["Password", "Confirm PASSWORD", "New passphrase", "Current password"] {
            XCTAssertTrue(AccessibilityBridge.isCredentialMetadata(["text field", label]), label)
        }
    }

    func testExistingCredentialRulesAndOrdinaryWriting() {
        for label in ["Email address", "Username", "One-time code", "Card number", "PIN"] {
            XCTAssertTrue(AccessibilityBridge.isCredentialMetadata([label]), label)
        }
        for label in ["Message", "Reply", "Document body", "Write a comment", ""] {
            XCTAssertFalse(AccessibilityBridge.isCredentialMetadata([label]), label)
        }
        XCTAssertFalse(AccessibilityBridge.isCredentialMetadata([]))
    }

    func testLocalizedRevealedCredentialLabels() {
        for label in ["Contraseña", "Mot de passe", "Senha", "PASSWORT", "密碼", "密码"] {
            XCTAssertTrue(AccessibilityBridge.isCredentialMetadata([label]), label)
        }
    }
}
