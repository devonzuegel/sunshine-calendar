import Foundation
import Security
import CryptoKit
import Darwin

// Stable executable identity keeps Keychain's partition approval across app builds.
// This is a private child of Sunshine, not a general-purpose credential command.
func authenticatedParent() -> Bool {
    var own: SecCode?, ownStatic: SecStaticCode?, parent: SecCode?
    let none = SecCSFlags(rawValue:0)
    guard SecCodeCopySelf(none,&own) == errSecSuccess, let own,
          SecCodeCopyStaticCode(own,none,&ownStatic) == errSecSuccess, let ownStatic else { return false }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(ownStatic,SecCSFlags(rawValue:kSecCSSigningInformation),&info) == errSecSuccess,
          let dictionary = info as? [String:Any],
          let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certificates.first else { return false }
    let fingerprint = Insecure.SHA1.hash(data:SecCertificateCopyData(leaf) as Data).map { String(format:"%02x",$0) }.joined()
    var requirement: SecRequirement?
    guard SecRequirementCreateWithString(("identifier \"com.devon.calendarstudio\" and certificate leaf = H\""+fingerprint+"\"") as CFString,none,&requirement) == errSecSuccess,
          SecCodeCopyGuestWithAttributes(nil,[kSecGuestAttributePid:getppid()] as CFDictionary,none,&parent) == errSecSuccess, let parent else { return false }
    return SecCodeCheckValidity(parent,none,requirement) == errSecSuccess
}

@main struct NotionKeychainHelper {
    static func main() {
        // Check caller before reading stdin or touching Keychain. Never print secrets
        // to logs, command arguments, environment variables, or error messages.
        guard authenticatedParent() else { exit(77) }
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard input.count <= 8192, let request = try? JSONSerialization.jsonObject(with:input) as? [String:String], let operation = request["operation"] else { exit(64) }
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.devon.calendarstudio.notion",kSecAttrAccount as String:"access-token"]
        var status: OSStatus = errSecParam
        var response: [String:Any] = [:]
        switch operation {
        case "read":
            var lookup = query; lookup[kSecReturnData as String] = true; lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            status = SecItemCopyMatching(lookup as CFDictionary,&result)
            if status == errSecSuccess, let data = result as? Data, let token = String(data:data,encoding:.utf8) { response["token"] = token }
        case "save":
            guard let token = request["token"], (16...512).contains(token.count), token.rangeOfCharacter(from:.whitespacesAndNewlines) == nil else { exit(64) }
            let values: [String:Any] = [kSecValueData as String:Data(token.utf8)]
            status = SecItemUpdate(query as CFDictionary,values as CFDictionary)
            if status == errSecItemNotFound {
                var item = query; item.merge(values) { _,new in new }
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(item as CFDictionary,nil)
            }
        case "remove":
            status = SecItemDelete(query as CFDictionary)
        default: exit(64)
        }
        response["status"] = Int(status)
        guard let data = try? JSONSerialization.data(withJSONObject:response) else { exit(70) }
        FileHandle.standardOutput.write(data)
    }
}
