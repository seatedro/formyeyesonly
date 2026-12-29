import Foundation
import Security

enum BookingInbox {
    private static let query: [String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"ro.seated.starboard.booking",
        kSecAttrAccount as String:"pending"
    ]

    static func send(_ bookings: [Booking]) -> OSStatus {
        guard let data = try? JSONEncoder().encode(bookings) else { return errSecParam }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary,nil)
    }

    static func receive() -> [Booking]? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary,&result) == errSecSuccess,
              let data = result as? Data else { return nil }
        SecItemDelete(query as CFDictionary)
        return try? JSONDecoder().decode([Booking].self,from:data)
    }
}
