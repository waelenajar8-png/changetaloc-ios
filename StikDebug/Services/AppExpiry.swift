import Foundation
import SwiftUI
import UserNotifications

/// Date à laquelle l'app cesse de s'ouvrir (signature gratuite Apple de 7 jours).
/// Lue dans le fichier embarqué dans l'app et dans l'iPhone, pour prévenir le client avant qu'il soit bloqué.
/// Comment renouveler (7 jours) ou mettre à jour l'app : sur l'iPhone avec siboot (iOS 27), ou avec l'assistant sur ordinateur.
/// L'app ne sait pas comment elle a été installée : on donne les deux, l'iPhone d'abord.
enum RenewHelp {
    /// siboot écrit ses boutons dans la langue de l'iPhone depuis sa version 2.6 (la première langue de l'iPhone qu'il connaît).
    /// On écrit donc les mots que le client a sous les yeux, les mêmes que dans le guide du site : « Mes apps », « Renouveler ».
    /// Avant la relecture du 30 déc. 2026 : toujours en anglais (« My apps › Refresh »), des boutons qu'un iPhone en français ne montre pas.
    static let sibootInFrench: Bool = {
        let known: Set<String> = ["en", "es", "it", "vi", "fr", "zh", "ja", "ko", "pt", "tr"]
        for tag in Locale.preferredLanguages {
            let base = tag.split(separator: "-").first.map { $0.lowercased() } ?? ""
            if known.contains(base) { return base == "fr" }
        }
        return false
    }()
    /// En français, on écrit aussi les mots anglais : un siboot installé avant le 27 déc. 2026 est resté en anglais (vu le 1er janv. 2027).
    /// Chemin dans siboot pour renouveler l'app (7 jours de plus).
    static let renewPath = sibootInFrench ? "« Mes apps » › « Renouveler » (ou « My apps » › « Refresh »)" : "« My apps » › « Refresh »"
    /// Chemin dans siboot pour installer la nouvelle version.
    static let installPath = sibootInFrench
        ? "« Installer » › « IPA personnalisé », colle changetaloc.com/telecharger/iphone, « Obtenir » puis « Installer » (en anglais : « Install », « Custom .ipa », « Get »)"
        : "« Install » › « Custom .ipa », colle changetaloc.com/telecharger/iphone, « Get » puis « Install »"
    static let iphone = "Sur l'iPhone : ferme ChangeTaLoc, vérifie que « ChangeTaLoc » est allumé dans WireGuard, ouvre a-Shell mini, tape siboot, puis \(renewPath)."
    static let computer = "Avec l'ordinateur : branche ton iPhone, ouvre l'assistant ChangeTaLoc et clique sur « Mettre à jour ou renouveler »."
    static let updateIphone = "Sur l'iPhone : ferme ChangeTaLoc, ouvre a-Shell mini, tape siboot, puis \(installPath)."
}

enum AppExpiry {
    /// Ce qu'Apple a signé pour cette app : son identifiant complet, ses certificats, sa date de coupure.
    struct Signature {
        let appID: String
        let certificates: Set<Data>
        let expiration: Date

        init?(plist: [String: Any]) {
            guard let entitlements = plist["Entitlements"] as? [String: Any],
                  let appID = entitlements["application-identifier"] as? String,
                  let expiration = plist["ExpirationDate"] as? Date else { return nil }
            self.appID = appID
            self.certificates = Set(plist["DeveloperCertificates"] as? [Data] ?? [])
            self.expiration = expiration
        }
    }

    /// Lue dans le fichier embarqué : la date du jour où l'app a été installée.
    private static let embedded: Signature? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return signature(from: data)
    }()

    private static let installedKey = "ctl-expiry-installed"
    private static let launchedAt = Date()
    private static let lock = NSLock()
    private static var lastRead: Date?

    /// « Renouveler » dans siboot ne réinstalle pas l'app : il pose une nouvelle autorisation dans l'iPhone, et le fichier
    /// embarqué garde l'ancienne date (lu dans son code, `refresh_profile`, 1er janv. 2027). On garde donc la plus lointaine des
    /// deux. Date déjà passée au lancement alors que l'app s'ouvre : elle est fausse, on ne dit rien.
    static var expirationDate: Date? {
        best(embedded: embedded?.expiration, installed: UserDefaults.standard.object(forKey: installedKey) as? Date, launchedAt: launchedAt)
    }

    static func best(embedded: Date?, installed: Date?, launchedAt: Date) -> Date? {
        guard let date = [embedded, installed].compactMap({ $0 }).max(), date > launchedAt else { return nil }
        return date
    }

    static func signature(from data: Data) -> Signature? {
        guard let plistData = try? CMSDecoderHelper.decodeCMSData(data),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else { return nil }
        return Signature(plist: plist)
    }

    /// La date la plus lointaine parmi les autorisations posées pour cette app, avec le même certificat.
    static func latest(for app: Signature, in profiles: [Signature]) -> Date? {
        profiles
            .filter { $0.appID == app.appID && (app.certificates.isEmpty || !app.certificates.isDisjoint(with: $0.certificates)) }
            .map(\.expiration)
            .max()
    }

    /// Lit la vraie date dans l'iPhone, une fois la connexion établie. Au plus une fois par heure, jamais pendant une
    /// téléportation, sur sa propre connexion : un échec ne change rien pour le client.
    static func readFromDevice() {
        guard let app = embedded, !LocationSimulationSession.shared.isActive else { return }
        lock.lock()
        let recent = lastRead.map { Date().timeIntervalSince($0) < 3600 } ?? false
        if !recent { lastRead = Date() }
        lock.unlock()
        guard !recent else { return }

        DispatchQueue.global(qos: .utility).async {
            guard let profiles = try? JITEnableContext.shared.fetchProfilesOnFreshTunnel(),
                  let date = latest(for: app, in: profiles.compactMap(signature(from:))) else {
                lock.lock()
                lastRead = nil // on réessaie à la prochaine connexion
                lock.unlock()
                return
            }
            DispatchQueue.main.async {
                let before = expirationDate
                UserDefaults.standard.set(date, forKey: installedKey)
                guard expirationDate != before else { return }
                AppExpiryUpdates.shared.objectWillChange.send()
                rescheduleReminders()
                AccountStore.shared.refreshAccess() // le site apprend la nouvelle date tout de suite
            }
        }
    }

    /// Jours entiers restants (0 = expire aujourd'hui).
    static func daysLeft(now: Date = Date()) -> Int? {
        guard let expirationDate else { return nil }
        return max(0, Int(expirationDate.timeIntervalSince(now) / 86_400))
    }

    static var expirationText: String? {
        guard let expirationDate else { return nil }
        let day = expirationDate.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "fr_FR")))
        let time = expirationDate.formatted(date: .omitted, time: .shortened)
        return "\(day) à \(time)"
    }

    /// Rappels la veille et 2 h avant : renouveler (siboot sur l'iPhone, ou l'assistant).
    static func scheduleReminders() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { rescheduleReminders() }
        }
    }

    /// Sans demander l'autorisation : sert aussi quand la date change après un renouvellement (l'ancien rappel serait faux).
    private static func rescheduleReminders() {
        let center = UNUserNotificationCenter.current()
        let ids = ["ctl-expiry-24h", "ctl-expiry-2h"]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        guard let expirationDate else { return }
        center.getNotificationSettings { settings in
            guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
            let reminders: [(String, TimeInterval, String)] = [
                (ids[0], 24 * 3600, "Ton app se coupe demain"),
                (ids[1], 2 * 3600, "Ton app se coupe dans 2 h"),
            ]
            for (id, before, title) in reminders {
                let fireDate = expirationDate.addingTimeInterval(-before)
                guard fireDate > Date() else { continue }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = "Relance-la en 1 minute, changetaloc.com/renouveler te montre quoi toucher. Ferme ChangeTaLoc, ouvre a-Shell mini, tape siboot, puis \(RenewHelp.renewPath). Installée avec l'ordinateur ? Assistant › « Mettre à jour ou renouveler »."
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: fireDate.timeIntervalSinceNow, repeats: false)
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}

/// Prévient les écrans ouverts quand la date de coupure change.
final class AppExpiryUpdates: ObservableObject {
    static let shared = AppExpiryUpdates()
    private init() {}
}

/// Pastille affichée en haut de la carte quand il reste 2 jours ou moins.
/// Ton rassurant : c'est un geste d'une minute, pas un problème.
struct ExpiryBadge: View {
    @State private var expanded = false
    @ObservedObject private var updates = AppExpiryUpdates.shared

    private var title: String {
        switch AppExpiry.daysLeft() ?? 0 {
        case 0: return "App à relancer aujourd'hui"
        case 1: return "App à relancer d'ici demain"
        default: return "App à relancer d'ici 2 jours"
        }
    }

    var body: some View {
        if let days = AppExpiry.daysLeft(), days <= 2 {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                        Text("1 min")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.12), in: Capsule())
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.bold))
                    }
                    if expanded {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("ChangeTaLoc n'est pas sur l'App Store : Apple l'autorise sur ton iPhone avec une signature valable 7 jours. Pour la renouveler :")
                                .font(.caption)
                                .opacity(0.8)
                                .fixedSize(horizontal: false, vertical: true)
                            step("📱", RenewHelp.iphone)
                            step("💻", RenewHelp.computer)
                            Text("C'est tout. Tes réglages et tes favoris sont gardés, et c'est reparti pour 7 jours. Ton abonnement n'est pas concerné.")
                                .font(.caption)
                                .opacity(0.8)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .foregroundStyle(.black)
                .padding(12)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func step(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number)
                .font(.caption.weight(.bold))
                .frame(width: 20, height: 20)
                .background(Color.black.opacity(0.12), in: Circle())
            Text(text)
                .font(.footnote.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
