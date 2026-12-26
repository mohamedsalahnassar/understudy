import Testing
import Foundation
import CryptoKit
@testable import GovernanceKit

@Test func signedPolicyVerifiesAndRejectsTampering() throws {
  let key = Curve25519.Signing.PrivateKey()
  var doc = try SignedDocument.sign(OrgPolicy(organisation: "Test Bank", issuedAt: Date(timeIntervalSince1970: 0)), with: key)
  #expect(doc.verify(trusted: [key.publicKey]))
  #expect(!doc.verify(trusted: [Curve25519.Signing.PrivateKey().publicKey]))
  doc.payload.modelPolicy = "frontier"
  #expect(!doc.verify(trusted: [key.publicKey]))
}
