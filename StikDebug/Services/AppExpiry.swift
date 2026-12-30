import Foundation
import SwiftUI
import UserNotifications

/// Date à laquelle l'app cesse de s'ouvrir (signature gratuite Apple de 7 jours).
/// Lue dans le fichier d'installation embarqué dans l'app, pour prévenir le client avant qu'il soit bloqué.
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
    /// Chemin dans siboot pour renouveler l'app (7 jours de plus).
    static let renewPath = sibootInFrench ? "« Mes apps » › « Renouveler »" : "« My apps » › « Refresh »"
    /// Chemin dans siboot pour installer la nouvelle version.
    static let installPath = sibootInFrench
        ? "« Installer » › « IPA personnalisé », colle changetaloc.com/telecharger/iphone, « Obtenir » puis « Installer »"
        : "« Install » › « Custom .ipa », colle changetaloc.com/telecharger/iphone, « Get » puis « Install »"
    static let iphone = "Sur l'iPhone : ferme ChangeTaLoc, vérifie que « ChangeTaLoc » est allumé dans WireGuard, ouvre a-Shell mini, tape siboot, puis \(renewPath)."
    static let computer = "Avec l'ordinateur : branche ton iPhone, ouvre l'assistant ChangeTaLoc et clique sur « Mettre à jour ou renouveler »."
    static let updateIphone = "Sur l'iPhone : ferme ChangeTaLoc, ouvre a-Shell mini, tape siboot, puis \(installPath)."
}

enum AppExpiry {
    static let expirationDate: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        // Le fichier est signé : la liste de propriétés lisible se trouve entre <?xml et </plist>.
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }()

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
        guard let expirationDate else { return }
        let center = UNUserNotificationCenter.current()
        let ids = ["ctl-expiry-24h", "ctl-expiry-2h"]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let reminders: [(String, TimeInterval, String)] = [
                (ids[0], 24 * 3600, "Ta signature Apple expire demain"),
                (ids[1], 2 * 3600, "Ta signature Apple expire dans 2 h"),
            ]
            for (id, before, title) in reminders {
                let fireDate = expirationDate.addingTimeInterval(-before)
                guard fireDate > Date() else { continue }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = "1 minute, tes réglages sont gardés. Ferme ChangeTaLoc, ouvre a-Shell mini, tape siboot, puis \(RenewHelp.renewPath). Installée avec l'ordinateur ? Assistant › « Mettre à jour ou renouveler »."
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: fireDate.timeIntervalSinceNow, repeats: false)
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}

/// Pastille affichée en haut de la carte quand il reste 2 jours ou moins.
/// Ton rassurant : c'est un geste d'une minute, pas un problème.
struct ExpiryBadge: View {
    @State private var expanded = false

    private var title: String {
        switch AppExpiry.daysLeft() ?? 0 {
        case 0: return "Signature Apple à renouveler aujourd'hui"
        case 1: return "Signature Apple à renouveler d'ici demain"
        default: return "Signature Apple à renouveler d'ici 2 jours"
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
