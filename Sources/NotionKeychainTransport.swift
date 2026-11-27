import Foundation
import Security
import CryptoKit

/// Only this signed child process accesses Keychain. Its bytes are reused between
/// app builds, avoiding build-specific Keychain partition approvals for the UI app.
enum NotionKeychainTransport {
    static func trustedHelper(_ url: URL) -> Bool {
        let none = SecCSFlags(rawValue:0)
        var own: SecCode?, ownStatic: SecStaticCode?, helper: SecStaticCode?
        guard SecCodeCopySelf(none,&own) == errSecSuccess, let own,
              SecCodeCopyStaticCode(own,none,&ownStatic) == errSecSuccess, let ownStatic,
              SecStaticCodeCreateWithPath(url as CFURL,none,&helper) == errSecSuccess, let helper else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(ownStatic,SecCSFlags(rawValue:kSecCSSigningInformation),&info) == errSecSuccess,
              let dictionary = info as? [String:Any],
              let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certificates.first else { return false }
        let fingerprint = Insecure.SHA1.hash(data:SecCertificateCopyData(leaf) as Data).map { String(format:"%02x",$0) }.joined()
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(("identifier \"com.devon.calendarstudio.notion-keychain\" and certificate leaf = H\""+fingerprint+"\"") as CFString,none,&requirement) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(helper,SecCSFlags(rawValue:kSecCSStrictValidate),requirement) == errSecSuccess
    }
    static func perform(_ operation: String, token: String? = nil) throws -> (OSStatus,String?) {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Sunshine Notion Connection")
        guard trustedHelper(helper) else { throw NotionPreviewError.keychain }
        let process = Process(); process.executableURL = helper
        let input = Pipe(), output = Pipe()
        process.standardInput = input; process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var request = ["operation":operation]; if let token { request["token"] = token }
        let data = try JSONSerialization.data(withJSONObject:request)
        try process.run()
        input.fileHandleForWriting.write(data); try? input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, result.count <= 8192,
              let response = try? JSONSerialization.jsonObject(with:result) as? [String:Any],
              let status = response["status"] as? Int else { throw NotionPreviewError.keychain }
        return (OSStatus(status),response["token"] as? String)
    }
}
