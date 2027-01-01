//
//  AccountStore.swift
//  ChangeTaLoc
//
//  Connexion au compte ChangeTaLoc et vérification du droit d'utiliser l'app.
//  L'app ne parle qu'à changetaloc.com : connexion, renouvellement de session,
//  et « ce compte a-t-il un abonnement ou un essai en cours ? ».
//

import Foundation
import Security
import Combine

final class AccountStore: ObservableObject {
    static let shared = AccountStore()

    enum BlockReason: Equatable {
        case noSubscription
        case trialEnded
        case paymentPending
        case subscriptionEnded
        case offline
        case tooManyIphones
    }

    enum State: Equatable {
        case loading
        case signedOut
        case allowed
        case blocked(BlockReason)
    }

    @Published private(set) var state: State = .loading
    @Published private(set) var email: String?
    @Published private(set) var status: String?
    @Published private(set) var trialSecondsLeft: Int?
    /// Offre du compte (mensuel, trimestriel, illimite…) et fonctions débloquées, envoyées par le site depuis le 5 déc. 2026.
    @Published private(set) var tier: String?
    @Published private(set) var allowed: Set<String>?
    /// L'essai est un compte à rebours qui démarre à la première téléportation, puis continue même position réelle.
    @Published private(set) var trialStarted = false
    @Published private(set) var buyURL: URL = AccountStore.defaultBuyURL
    @Published private(set) var isWorking = false

    static let siteURL = URL(string: "https://changetaloc.com")!
    static let defaultBuyURL = URL(string: "https://changetaloc.com/tarifs")!
    static let signUpURL = URL(string: "https://changetaloc.com/connexion")!

    private struct Session: Codable {
        var accessToken: String
        var refreshToken: String
        var expiresAt: Double
        var email: String?
    }

    private struct Decision: Codable {
        var access: Bool
        var status: String?
        var trialSecondsLeft: Int?
        var date: Date
        var tier: String?
        var allowed: [String]?
    }

    private enum RequestError: Error {
        case unauthorized
        case server(String?)
        case network
    }

    private let sessionKey = "com.changetaloc.session"
    private let decisionKey = "com.changetaloc.lastDecision"
    private let tickInterval: TimeInterval = 60
    private let maxSecondsPerCall = 90
    // Un abonné reste débloqué deux jours sans réseau ; l'essai, lui, se décompte sur l'iPhone en attendant.
    private let offlineGrace: TimeInterval = 48 * 3600

    private var session: Session?
    private var pendingSeconds = 0
    private var timer: Timer?
    private var checkInFlight = false
    private var checkAgain = false

    private init() {
        // L'ancien mode invité des tests internes n'existe plus : on efface sa trace.
        UserDefaults.standard.removeObject(forKey: "com.changetaloc.guest")
        session = loadSession()
        email = session?.email
        if session == nil {
            state = .signedOut
        } else if let decision = loadDecision(), decision.access, isFresh(decision) {
            // On rouvre l'app sans attendre le réseau ; la vérification suit juste après.
            status = decision.status
            trialSecondsLeft = decision.trialSecondsLeft
            tier = decision.tier
            allowed = decision.allowed.map(Set.init)
            state = (decision.trialSecondsLeft ?? 1) > 0 ? .allowed : .blocked(.trialEnded)
        }
    }

    /// Fonction débloquée pour ce compte ? Sans liste du site (ancienne réponse) : tout pour un abonné, rien de plus pendant l'essai.
    func can(_ feature: String) -> Bool {
        if let allowed { return allowed.contains(feature) }
        return status != "trialing"
    }

    /// Formule à proposer pour une fonction que l'ancienne formule du client n'inclut pas. Depuis le 13 déc. 2026, les
    /// formules en vente (Mensuel, Annuel) incluent tout : on propose l'Annuel, mis en avant sur le site.
    static func tierName(for feature: String) -> String {
        "Annuel"
    }

    // MARK: - Cycle de vie

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: tickInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshAccess()
    }

    func refreshAccess() {
        guard session != nil else { return }
        Task { await check() }
    }

    private func tick() {
        guard session != nil else { return }
        let simulating = LocationSimulationSession.shared.isActive
        if simulating {
            pendingSeconds += Int(tickInterval)
        }
        if simulating || trialStarted {
            if status == "trialing", let left = trialSecondsLeft {
                trialSecondsLeft = max(left - Int(tickInterval), 0)
                // On mémorise le décompte : couper le réseau ou relancer l'app ne remet pas l'essai à zéro.
                if var decision = loadDecision() {
                    decision.trialSecondsLeft = trialSecondsLeft
                    saveDecision(decision)
                }
                if trialSecondsLeft == 0 { block(.trialEnded) }
            }
        }
        Task { await check() }
    }

    // MARK: - Connexion

    @discardableResult
    func signIn(email: String, password: String) async -> String? {
        await MainActor.run { isWorking = true }
        defer { Task { @MainActor in self.isWorking = false } }
        do {
            let json = try await post(path: "/api/app/login", body: ["email": email, "password": password], token: nil)
            guard let newSession = Self.session(from: json) else { return "Réponse inattendue du serveur." }
            await MainActor.run {
                self.session = newSession
                self.saveSession(newSession)
                self.email = newSession.email
                self.state = .loading
            }
            await check()
            return nil
        } catch RequestError.unauthorized {
            return "E-mail ou mot de passe incorrect."
        } catch RequestError.server(let message) {
            return message ?? "Service indisponible. Réessaie dans un instant."
        } catch {
            return "Pas de connexion à Internet."
        }
    }

    /// Connexion sans mot de passe : envoie un code à l'e-mail du compte. Renvoie un message d'erreur, ou nil si c'est parti.
    func requestCode(email: String) async -> String? {
        await MainActor.run { isWorking = true }
        defer { Task { @MainActor in self.isWorking = false } }
        do {
            _ = try await post(path: "/api/app/code", body: ["email": email], token: nil)
            return nil
        } catch RequestError.server(let message) {
            return message ?? "Service indisponible. Réessaie dans un instant."
        } catch {
            return "Pas de connexion à Internet."
        }
    }

    /// Valide le code reçu par e-mail et ouvre la session.
    func signIn(email: String, code: String) async -> String? {
        await MainActor.run { isWorking = true }
        defer { Task { @MainActor in self.isWorking = false } }
        do {
            let json = try await post(path: "/api/app/code", body: ["email": email, "code": code], token: nil)
            guard let newSession = Self.session(from: json) else { return "Réponse inattendue du serveur." }
            await MainActor.run {
                self.session = newSession
                self.saveSession(newSession)
                self.email = newSession.email
                self.state = .loading
            }
            await check()
            return nil
        } catch RequestError.unauthorized {
            return "Code incorrect ou expiré."
        } catch RequestError.server(let message) {
            return message ?? "Service indisponible. Réessaie dans un instant."
        } catch {
            return "Pas de connexion à Internet."
        }
    }

    // MARK: - Connexion par le navigateur (Google ou e-mail)

    enum LinkPoll { case waiting, done, expired, failed(String) }

    /// Demande un code de liaison au site. Renvoie l'adresse de la page à ouvrir (connexion Google ou e-mail, puis « Oui, connecter l'app »).
    func startBrowserLink() async -> (code: String, url: URL)? {
        guard let json = try? await post(path: "/api/app/link/start", body: ["device": "iphone"], token: nil),
              let code = json["code"] as? String,
              let text = json["url"] as? String,
              let url = URL(string: text), url.host == Self.siteURL.host else { return nil }
        return (code, url)
    }

    /// Vérifie si le client a confirmé dans la page. La session n'est remise qu'une fois, puis l'app est connectée.
    func pollBrowserLink(code: String) async -> LinkPoll {
        do {
            let json = try await post(path: "/api/app/link/poll", body: ["code": code], token: nil)
            guard (json["status"] as? String) == "ok" else { return .waiting }
            guard let newSession = Self.session(from: json) else { return .failed("Réponse inattendue du serveur.") }
            await MainActor.run {
                self.session = newSession
                self.saveSession(newSession)
                self.email = newSession.email
                self.state = .loading
            }
            await check()
            return .done
        } catch RequestError.server {
            return .expired
        } catch {
            return .waiting // réseau capricieux : on réessaie au tour suivant
        }
    }

    func signOut() {
        stopSimulation()
        session = nil
        deleteSession()
        UserDefaults.standard.removeObject(forKey: decisionKey)
        pendingSeconds = 0
        DispatchQueue.main.async {
            self.email = nil
            self.status = nil
            self.trialSecondsLeft = nil
            self.state = .signedOut
        }
    }

    // MARK: - Vérification de l'accès

    private func check() async {
        let alreadyRunning: Bool = await MainActor.run {
            if checkInFlight {
                checkAgain = true // une info nouvelle (la date de coupure) est arrivée pendant l'envoi : on renvoie juste après
                return true
            }
            checkInFlight = true
            return false
        }
        if alreadyRunning { return }
        defer {
            Task { @MainActor in
                self.checkInFlight = false
                guard self.checkAgain else { return }
                self.checkAgain = false
                self.refreshAccess()
            }
        }

        guard let token = await validAccessToken() else { return }
        let sending = min(pendingSeconds, maxSecondsPerCall)
        do {
            var body: [String: Any] = ["seconds": sending, "iphone": Self.iphoneID()]
            // La vraie date de coupure (7 jours) : le site prévient au bon moment au lieu de la calculer.
            if let expires = AppExpiry.expirationDate { body["expires"] = ISO8601DateFormatter().string(from: expires) }
            let json = try await post(path: "/api/app/access", body: body, token: token)
            await MainActor.run {
                self.pendingSeconds = max(self.pendingSeconds - sending, 0)
                self.apply(json)
            }
        } catch RequestError.unauthorized {
            // Jeton refusé : on tente un renouvellement, sinon retour à l'écran de connexion.
            if await refreshSession() == .refused {
                signOut()
            } else {
                await MainActor.run { self.handleUnreachable() }
            }
        } catch {
            await MainActor.run { self.handleUnreachable() }
        }
    }

    private func apply(_ json: [String: Any]) {
        let access = json["access"] as? Bool ?? false
        let newStatus = json["status"] as? String
        let left = json["trial_seconds_left"] as? Int
        trialStarted = json["trial_started"] as? Bool ?? false
        status = newStatus
        trialSecondsLeft = left
        let newAllowed = json["allowed"] as? [String]
        tier = json["tier"] as? String
        allowed = newAllowed.map(Set.init)
        if let text = json["buy_url"] as? String, let url = URL(string: text), url.host == Self.siteURL.host {
            buyURL = url
        } else {
            buyURL = Self.defaultBuyURL
        }
        saveDecision(Decision(access: access, status: newStatus, trialSecondsLeft: left, date: Date(), tier: tier, allowed: newAllowed))

        if access {
            state = .allowed
            return
        }
        switch json["reason"] as? String {
        case "essai_termine": block(.trialEnded)
        case "paiement_en_attente": block(.paymentPending)
        case "abonnement_termine": block(.subscriptionEnded)
        case "iphones_max": block(.tooManyIphones)
        default: block(.noSubscription)
        }
    }

    private func handleUnreachable() {
        if case .blocked(let reason) = state, reason != .offline { return }
        if let decision = loadDecision(), decision.access, isFresh(decision) {
            if status == "trialing", (trialSecondsLeft ?? 0) <= 0 {
                block(.trialEnded)
            } else {
                state = .allowed
            }
        } else {
            block(.offline)
        }
    }

    /// La réponse gardée vaut-elle encore ? Moins de 48 h, et pas datée « dans le futur ».
    /// Avant la relecture du 30 déc. 2026, seul « moins de 48 h » était testé : en reculant la date de l'iPhone, un ancien
    /// abonné coupé du site gardait l'app ouverte sans limite. 5 minutes de marge pour une horloge remise à l'heure.
    private func isFresh(_ decision: Decision) -> Bool {
        let age = Date().timeIntervalSince(decision.date)
        return age > -300 && age < offlineGrace
    }

    private func block(_ reason: BlockReason) {
        if LocationSimulationSession.shared.isActive { stopSimulation() }
        state = .blocked(reason)
    }

    private func stopSimulation() {
        LocationSimulationCommandQueue.shared.async {
            _ = clear_simulated_location()
            DispatchQueue.main.async {
                LocationSimulationSession.shared.stop()
            }
        }
    }

    // MARK: - Session

    private enum RefreshResult { case ok, refused, unreachable }

    private func validAccessToken() async -> String? {
        guard let current = session else { return nil }
        if current.expiresAt - 120 > Date().timeIntervalSince1970 { return current.accessToken }
        switch await refreshSession() {
        case .ok:
            return session?.accessToken
        case .refused:
            signOut()
            return nil
        case .unreachable:
            await MainActor.run { self.handleUnreachable() }
            return nil
        }
    }

    private func refreshSession() async -> RefreshResult {
        guard let current = session else { return .refused }
        do {
            let json = try await post(path: "/api/app/refresh", body: ["refresh_token": current.refreshToken], token: nil)
            guard let newSession = Self.session(from: json) else { return .unreachable }
            await MainActor.run {
                self.session = newSession
                self.saveSession(newSession)
                self.email = newSession.email ?? self.email
            }
            return .ok
        } catch RequestError.unauthorized {
            return .refused
        } catch {
            return .unreachable
        }
    }

    private static func session(from json: [String: Any]) -> Session? {
        guard let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String else { return nil }
        let expires = (json["expires_at"] as? Double) ?? Date().timeIntervalSince1970 + 3600
        return Session(accessToken: access, refreshToken: refresh, expiresAt: expires, email: json["email"] as? String)
    }

    // MARK: - Mode duo

    /// Appelle /api/app/duo avec le jeton du compte (créer, rejoindre, partager ou suivre une position).
    func duo(_ body: [String: Any]) async throws -> [String: Any] {
        guard let token = await validAccessToken() else { throw DuoError(message: "Connecte-toi d'abord à ton compte.", ended: false) }
        do {
            return try await post(path: "/api/app/duo", body: body, token: token)
        } catch RequestError.server(let message) {
            throw DuoError(message: message ?? "Réessaie dans un instant.", ended: true)
        } catch RequestError.unauthorized {
            throw DuoError(message: "Connexion expirée : reconnecte-toi.", ended: false)
        } catch {
            throw DuoError(message: "Pas de connexion internet.", ended: false)
        }
    }

    struct DuoError: Error {
        let message: String
        /// Le serveur a répondu non (code expiré, duo arrêté…), ce n'est pas un simple souci de réseau.
        let ended: Bool
    }

    // MARK: - Réseau

    private func post(path: String, body: [String: Any], token: String?) async throws -> [String: Any] {
        guard let url = URL(string: path, relativeTo: Self.siteURL) else { throw RequestError.network }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw RequestError.network
        }
        guard let http = response as? HTTPURLResponse else { throw RequestError.network }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        switch http.statusCode {
        case 200..<300: return json
        case 401: throw RequestError.unauthorized
        default: throw RequestError.server(json["error"] as? String)
        }
    }

    /// Identifiant de cet iPhone pour ChangeTaLoc (aléatoire, gardé dans le trousseau : il survit au renouvellement de l'app).
    /// Sert seulement à compter les iPhone d'un compte (Illimité : 2). Haché côté serveur.
    static func iphoneID() -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "com.changetaloc.iphone",
                                    kSecAttrAccount as String: "id"]
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data, let id = String(data: data, encoding: .utf8), !id.isEmpty {
            return id
        }
        if let saved = UserDefaults.standard.string(forKey: "com.changetaloc.iphone"), !saved.isEmpty { return saved }
        let id = UUID().uuidString
        var add = query
        add[kSecValueData as String] = Data(id.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(add as CFDictionary, nil) != errSecSuccess {
            UserDefaults.standard.set(id, forKey: "com.changetaloc.iphone")
        }
        return id
    }

    // MARK: - Stockage (trousseau de l'iPhone, avec repli sur les préférences)

    private func keychainQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: sessionKey,
         kSecAttrAccount as String: "session"]
    }

    private func saveSession(_ session: Session) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        SecItemDelete(keychainQuery() as CFDictionary)
        var query = keychainQuery()
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(query as CFDictionary, nil) == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: sessionKey)
        } else {
            UserDefaults.standard.set(data, forKey: sessionKey)
        }
    }

    private func loadSession() -> Session? {
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        var data: Data?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess {
            data = item as? Data
        }
        if data == nil { data = UserDefaults.standard.data(forKey: sessionKey) }
        guard let data else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    private func deleteSession() {
        SecItemDelete(keychainQuery() as CFDictionary)
        UserDefaults.standard.removeObject(forKey: sessionKey)
    }

    private func saveDecision(_ decision: Decision) {
        if let data = try? JSONEncoder().encode(decision) {
            UserDefaults.standard.set(data, forKey: decisionKey)
        }
    }

    private func loadDecision() -> Decision? {
        guard let data = UserDefaults.standard.data(forKey: decisionKey) else { return nil }
        return try? JSONDecoder().decode(Decision.self, from: data)
    }
}
