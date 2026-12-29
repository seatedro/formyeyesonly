import Foundation
import Security
import CryptoKit
#if canImport(UIKit)
import AuthenticationServices
import UIKit
#endif

enum MailFailure: Error {
    case signIn, unavailable, storage, tooMany
}

enum MailToken {
    private static let query: [String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"ro.seated.starboard.gmail",
        kSecAttrAccount as String:"refresh"
    ]

    static func read() -> String? {
        var item = query
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary,&result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data:data,encoding:.utf8)
    }

    static func store(_ token: String) throws {
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw MailFailure.storage }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MailFailure.storage }
    }
}

private extension Data {
    var urlBase64: String {
        base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    init?(urlBase64: String) {
        let standard = urlBase64.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        self.init(base64Encoded:standard + String(repeating:"=",count:(4-standard.count%4)%4))
    }
}

private final class ProviderSession: NSObject, URLSessionTaskDelegate {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration:config,delegate:ProviderSession(),delegateQueue:nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct Gmail: MailProvider {
    private static let prefix = Bundle.main.object(forInfoDictionaryKey:"GmailClientPrefix") as? String ?? ""
    static var configured: Bool { !prefix.isEmpty && prefix != "unconfigured" }
    static let scope = "https://www.googleapis.com/auth/gmail.readonly"
    static let client = prefix + ".apps.googleusercontent.com"
    static let scheme = "com.googleusercontent.apps." + prefix
    static let redirect = scheme + ":/oauthredirect"
    let refresh: String

    struct Token: Decodable {
        let access_token: String
        let refresh_token: String?
        let scope: String?
    }

    private static func post(_ path: String, _ form: [String:String]) async throws -> Data {
        var request = URLRequest(url:URL(string:"https://oauth2.googleapis.com/" + path)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        request.httpBody = Data(form.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters:allowed) ?? "")
        }.joined(separator:"&").utf8)
        let (data,response) = try await ProviderSession.session.data(for:request)
        guard let http = response as? HTTPURLResponse else { throw MailFailure.unavailable }
        if http.statusCode == 400 { throw MailFailure.signIn }
        guard http.statusCode == 200 else { throw MailFailure.unavailable }
        return data
    }

    static func token(_ parameters: [String:String]) async throws -> Token {
        var form = parameters
        form["client_id"] = client
        return try JSONDecoder().decode(Token.self,from:await post("token",form))
    }

    func revoke() async throws {
        _ = try await Self.post("revoke",["token":refresh])
    }

    func messages(since: Date, excluding: Set<String>) async throws -> [MailCandidate] {
        let auth = try await Self.token(["grant_type":"refresh_token","refresh_token":refresh])
        let api = GmailAPI(access:auth.access_token)
        return try await api.fetch(since:since,excluding:excluding)
    }
}

#if canImport(UIKit)
@MainActor
final class GmailSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private let window: UIWindow

    init(window: UIWindow) { self.window = window }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func authorize() async throws -> String {
        func random() -> String {
            Data((0..<32).map { _ in UInt8.random(in:0...255) }).urlBase64
        }
        let verifier = random()
        let state = random()
        var url = URLComponents(string:"https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = [
            "client_id":Gmail.client, "redirect_uri":Gmail.redirect, "response_type":"code",
            "scope":Gmail.scope, "state":state, "prompt":"consent", "access_type":"offline",
            "code_challenge_method":"S256",
            "code_challenge":Data(SHA256.hash(data:Data(verifier.utf8))).urlBase64
        ].map { URLQueryItem(name:$0.key,value:$0.value) }
        defer { session = nil }
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let browser = ASWebAuthenticationSession(url:url.url!,callbackURLScheme:Gmail.scheme) { result,_ in
                if let result { continuation.resume(returning:result) }
                else { continuation.resume(throwing:CancellationError()) }
            }
            session = browser
            browser.presentationContextProvider = self
            browser.prefersEphemeralWebBrowserSession = true
            if !browser.start() { continuation.resume(throwing:MailFailure.signIn) }
        }
        guard callback.scheme == Gmail.scheme, callback.host == nil, callback.path == "/oauthredirect",
              let query = URLComponents(url:callback,resolvingAgainstBaseURL:false)?.queryItems,
              query.first(where:{ $0.name == "state" })?.value == state,
              let code = query.first(where:{ $0.name == "code" })?.value else { throw MailFailure.signIn }
        let token = try await Gmail.token(["grant_type":"authorization_code","code":code,
                                          "redirect_uri":Gmail.redirect,"code_verifier":verifier])
        guard let refresh = token.refresh_token, !refresh.isEmpty,
              token.scope?.split(separator:" ").contains(Substring(Gmail.scope)) == true else {
            throw MailFailure.signIn
        }
        return refresh
    }
}

#endif

struct GmailAPI {
    let access: String
    var session = ProviderSession.session

    private struct Page: Decodable {
        struct Reference: Decodable { let id: String }
        let messages: [Reference]?
        let nextPageToken: String?
    }

    private struct Message: Decodable {
        let internalDate: String
        let payload: Part
    }

    private struct Part: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        struct Body: Decodable { let data: String?; let attachmentId: String?; let size: Int }
        let mimeType: String
        let headers: [Header]?
        let parts: [Part]?
        let body: Body

        func header(_ name: String) -> String {
            headers?.first { $0.name.lowercased() == name }?.value ?? ""
        }
        var leaves: [Part] { parts?.flatMap(\.leaves) ?? [self] }
    }

    private func get<T:Decodable>(_ path: [String], _ parameters: [String:String]) async throws -> T {
        var url = URL(string:"https://gmail.googleapis.com/gmail/v1/users/me/messages")!
        for component in path { url.append(path:component) }
        url.append(queryItems:parameters.map { URLQueryItem(name:$0.key,value:$0.value) })
        var request = URLRequest(url:url)
        request.setValue("Bearer " + access,forHTTPHeaderField:"Authorization")
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse else { throw MailFailure.unavailable }
        if http.statusCode == 401 { throw MailFailure.signIn }
        guard http.statusCode == 200 else { throw MailFailure.unavailable }
        return try JSONDecoder().decode(T.self,from:data)
    }

    func fetch(since: Date, excluding: Set<String>) async throws -> [MailCandidate] {
        var parameters = ["q":"after:\(Int(since.timeIntervalSince1970)) -in:sent -in:drafts {subject:flight subject:flights subject:itinerary subject:booking subject:reservation subject:e-ticket subject:airline subject:boarding subject:rebooked subject:rescheduled subject:\"trip cancellation\" subject:\"trip confirmation\"}",
                          "maxResults":"100"]
        var results = [MailCandidate]()
        repeat {
            let page: Page = try await get([],parameters)
            for reference in page.messages ?? [] where !excluding.contains(reference.id) {
                try Task.checkCancellation()
                guard results.count < 500 else { throw MailFailure.tooMany }
                let mail: Message = try await get([reference.id],["format":"full","fields":"internalDate,payload"])
                let body = mail.payload
                var text = ""
                var attachments = [Booking]()
                for part in body.leaves {
                    guard part.body.size <= Receipt.limit else { continue }
                    if part.mimeType == "application/pdf", attachments.isEmpty {
                        var raw = part.body.data
                        if let id = part.body.attachmentId {
                            let attachment: Part.Body = try await get([reference.id,"attachments",id],[:])
                            raw = attachment.data
                        }
                        if let raw, let data = Data(urlBase64:raw) { attachments = Receipt.read(data) }
                    } else if ["text/plain","text/html"].contains(part.mimeType),
                              let raw = part.body.data, let bytes = Data(urlBase64:raw),
                              bytes.count < 500_000 {
                        let decoded = String(decoding:bytes,as:UTF8.self)
                        let candidate = part.mimeType == "text/html" ? Receipt.html(decoded) : decoded
                        if text.isEmpty || Booking.parse(text).isEmpty { text = candidate }
                    }
                }
                let auth = body.header("authentication-results").lowercased()
                results.append(MailCandidate(id:reference.id,
                                             received:Date(timeIntervalSince1970:(Double(mail.internalDate) ?? 0)/1000),
                                             subject:body.header("subject"),text:text,
                                             authenticated:auth.hasPrefix("mx.google.com;") && auth.contains("dmarc=pass"),
                                             attachments:attachments))
            }
            parameters["pageToken"] = page.nextPageToken
        } while parameters["pageToken"] != nil
        return results
    }
}
