//
//  AccountGateView.swift
//  ChangeTaLoc
//
//  Écran affiché avant la carte : connexion, puis accès selon l'abonnement.
//

import SwiftUI
import SafariServices

private let brandYellow = Color(red: 1.0, green: 0.9, blue: 0.0)

struct AccountGateView: View {
    @ObservedObject private var account = AccountStore.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch account.state {
            case .loading:
                GateBackground {
                    ProgressView().tint(brandYellow).controlSize(.large)
                }
            case .signedOut:
                LoginView()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            case .blocked(let reason):
                BlockedView(reason: reason)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            case .allowed:
                MainTabView()
                    .transition(.opacity)
            }
        }
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.35), value: account.state)
        .onAppear { account.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { account.refreshAccess() }
        }
    }
}

private struct GateBackground<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .preferredColorScheme(.dark)
    }
}

private struct BrandHeader: View {
    var subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "location.fill")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 76, height: 76)
                .background(brandYellow, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            Text("ChangeTaLoc")
                .font(.system(size: 30, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
        }
    }
}

private struct PrimaryButtonLabel: View {
    var title: String
    var loading = false

    var body: some View {
        ZStack {
            if loading {
                ProgressView().tint(.black)
            } else {
                Text(title).font(.headline)
            }
        }
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(brandYellow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct LoginView: View {
    @ObservedObject private var account = AccountStore.shared
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    /// Par défaut : connexion par code reçu par e-mail (pas de mot de passe à créer). Le mot de passe reste possible.
    /// La valeur était restée à « mot de passe » depuis le 20 nov. 2026, alors que le guide du site, ses images et ses mails
    /// disent tous « écris ton e-mail, puis touche Recevoir mon code » : ce bouton n'apparaissait qu'après un petit lien.
    /// Le code marche pour tous les comptes (Google, mot de passe, achat direct).
    @State private var withPassword = false
    @State private var codeSent = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @FocusState private var focus: Field?
    /// Connexion par le navigateur (Google ou e-mail) : page du site ouverte dans l'app, puis l'app attend la confirmation.
    @State private var linkURL: URL?
    @State private var linkCode: String?
    @State private var linkStarting = false

    private enum Field { case email, password, code }

    private var canSubmit: Bool {
        guard email.contains("@"), !account.isWorking else { return false }
        if withPassword { return !password.isEmpty }
        return codeSent ? code.filter(\.isNumber).count >= 6 : true
    }

    private var buttonTitle: String {
        if withPassword { return "Se connecter" }
        return codeSent ? "Valider le code" : "Recevoir mon code"
    }

    var body: some View {
        GateBackground {
            ScrollView {
                VStack(spacing: 28) {
                    BrandHeader(subtitle: withPassword ? "Connecte-toi avec l'e-mail et le mot de passe de ton compte ChangeTaLoc." : "Entre l'e-mail utilisé au paiement : on t'envoie un code.")
                        .padding(.top, 56)

                    VStack(spacing: 10) {
                        Button(action: startGoogle) {
                            HStack(spacing: 10) {
                                if linkStarting {
                                    ProgressView().tint(.black)
                                } else {
                                    Text("G").font(.system(size: 20, weight: .heavy, design: .rounded)).foregroundStyle(Color(red: 0.26, green: 0.52, blue: 0.96))
                                    Text("Continuer avec Google").font(.headline)
                                }
                            }
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .disabled(linkStarting)
                        Text("Le plus simple si tu as créé ton compte avec Google. Marche aussi avec ton e-mail.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .multilineTextAlignment(.center)
                        HStack {
                            Rectangle().fill(Color.white.opacity(0.15)).frame(height: 1)
                            Text("ou").font(.footnote).foregroundStyle(.white.opacity(0.5))
                            Rectangle().fill(Color.white.opacity(0.15)).frame(height: 1)
                        }
                        .padding(.vertical, 6)
                    }

                    VStack(spacing: 12) {
                        TextField("", text: $email, prompt: Text("E-mail").foregroundStyle(.white.opacity(0.4)))
                            .textContentType(.username)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(withPassword ? .next : .go)
                            .focused($focus, equals: .email)
                            .disabled(codeSent && !withPassword)
                            .onSubmit { if withPassword { focus = .password } else { submit() } }
                            .gateField()

                        if withPassword {
                            SecureField("", text: $password, prompt: Text("Mot de passe").foregroundStyle(.white.opacity(0.4)))
                                .textContentType(.password)
                                .submitLabel(.go)
                                .focused($focus, equals: .password)
                                .onSubmit(submit)
                                .gateField()
                        } else if codeSent {
                            TextField("", text: $code, prompt: Text("Code reçu par e-mail").foregroundStyle(.white.opacity(0.4)))
                                .textContentType(.oneTimeCode)
                                .keyboardType(.numberPad)
                                .focused($focus, equals: .code)
                                .font(.title3.monospacedDigit())
                                .gateField()
                        }

                        if let infoMessage, errorMessage == nil {
                            Text(infoMessage)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Button(action: submit) {
                        PrimaryButtonLabel(title: buttonTitle, loading: account.isWorking)
                    }
                    .disabled(!canSubmit)
                    .opacity(canSubmit || account.isWorking ? 1 : 0.5)

                    VStack(spacing: 14) {
                        if !withPassword && codeSent {
                            Button("Changer d'e-mail ou renvoyer un code") {
                                codeSent = false
                                code = ""
                                infoMessage = nil
                                errorMessage = nil
                            }
                        }
                        Button(withPassword ? "Pas de mot de passe ? Recevoir un code par e-mail" : "Me connecter avec mon mot de passe") {
                            withPassword.toggle()
                            codeSent = false
                            code = ""
                            errorMessage = nil
                            infoMessage = nil
                        }
                        if withPassword {
                            Link("Mot de passe oublié", destination: URL(string: "https://changetaloc.com/connexion?mode=forgot")!)
                        }
                        Link("Pas encore abonné ? Voir les offres", destination: URL(string: "https://changetaloc.com/#tarifs")!)
                    }
                    .font(.footnote)
                    .tint(brandYellow)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(item: Binding(get: { linkURL.map(LinkPage.init) }, set: { if $0 == nil { linkURL = nil } })) { page in
            SafariSheet(url: page.url).ignoresSafeArea()
        }
        .task(id: linkCode) { await waitForLink() }
    }

    private func startGoogle() {
        errorMessage = nil
        focus = nil
        linkStarting = true
        Task {
            let link = await account.startBrowserLink()
            await MainActor.run {
                linkStarting = false
                guard let link else {
                    errorMessage = "Pas de connexion à Internet. Réessaie."
                    return
                }
                linkCode = link.code
                linkURL = link.url
            }
        }
    }

    /// Tant que la page est ouverte (et un peu après), on demande au site si le client a confirmé.
    private func waitForLink() async {
        guard let code = linkCode else { return }
        for _ in 0..<300 { // 10 minutes max
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            switch await account.pollBrowserLink(code: code) {
            case .waiting:
                continue
            case .done:
                await MainActor.run { linkURL = nil; linkCode = nil }
                return
            case .expired:
                await MainActor.run {
                    linkURL = nil
                    linkCode = nil
                    errorMessage = "La connexion a expiré. Touche à nouveau « Continuer avec Google »."
                }
                return
            case .failed(let message):
                await MainActor.run { linkURL = nil; linkCode = nil; errorMessage = message }
                return
            }
        }
        await MainActor.run { linkCode = nil }
    }

    private func submit() {
        guard canSubmit else { return }
        errorMessage = nil
        focus = nil
        let mail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if withPassword {
            let pass = password
            Task {
                let message = await account.signIn(email: mail, password: pass)
                await MainActor.run {
                    errorMessage = message
                    if message == nil { password = "" }
                }
            }
        } else if !codeSent {
            Task {
                let message = await account.requestCode(email: mail)
                await MainActor.run {
                    // Un code déjà envoyé (par exemple juste après le paiement) reste valable : on passe quand même à la saisie.
                    if message == nil || message?.contains("Attends une minute") == true {
                        codeSent = true
                        infoMessage = "Code envoyé à \(mail). Ouvre l'e-mail « Connexion à ChangeTaLoc » et tape le code ici. Pense aux spams."
                        focus = .code
                    } else {
                        errorMessage = message
                    }
                }
            }
        } else {
            let typed = code.filter(\.isNumber)
            Task {
                let message = await account.signIn(email: mail, code: typed)
                await MainActor.run {
                    errorMessage = message
                    if message == nil { code = "" }
                }
            }
        }
    }
}

private struct LinkPage: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// Page du site dans l'app (Safari intégré) : Google accepte ce navigateur pour se connecter.
private struct SafariSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.preferredControlTintColor = UIColor(red: 1.0, green: 0.9, blue: 0.0, alpha: 1)
        vc.preferredBarTintColor = .black
        vc.dismissButtonStyle = .close
        return vc
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

private extension View {
    func gateField() -> some View {
        self
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.12)))
    }
}

private struct BlockedView: View {
    @ObservedObject private var account = AccountStore.shared
    var reason: AccountStore.BlockReason

    // Adresse du support, la même que partout sur le site : chaque écran de refus la donne (audit du 24 déc. 2026).
    private static let supportEmail = "changetaloc.fr@gmail.com"

    // Formules actuelles (Mensuel, Annuel) et Illimité : 2 iPhone. Anciens Mensuel et Trimestriel : 1 seul.
    private var twoIphones: Bool { account.tier == "illimite" }

    private var title: String {
        switch reason {
        case .noSubscription: return "Aucun abonnement sur ce compte"
        case .trialEnded: return "Ton accès n'est pas encore activé"
        case .paymentPending: return "Paiement en attente"
        case .subscriptionEnded: return "Ton abonnement n'est plus actif"
        case .offline: return "Vérification impossible"
        case .tooManyIphones: return twoIphones ? "Déjà utilisé sur 2 iPhone" : "Déjà utilisé sur un autre iPhone"
        }
    }

    // Règles : jamais le mot « essai » (il n'y en a plus depuis le 13 déc. 2026), toujours « quoi faire »,
    // et « ne repaie pas » partout où un client qui a payé peut arriver par erreur.
    private var message: String {
        switch reason {
        case .noSubscription:
            return "Tu es connecté avec l'adresse affichée au-dessus. Tu as payé avec une autre adresse ? Déconnecte-toi et reconnecte-toi avec celle-là. Tu viens de payer ? Attends 1 minute, puis touche « Vérifier à nouveau ». Toujours bloqué ? Ne repaie pas : écris-nous. Pas encore abonné ? Mensuel ou Annuel : tout est inclus dans les deux."
        case .trialEnded:
            return "Tu as déjà payé ? Alors l'erreur vient de nous : ne repaie pas. Touche « Vérifier à nouveau ». Si rien ne change, écris-nous avec l'e-mail de ton compte : on te débloque. Pas encore abonné ? Choisis ta formule sur changetaloc.com."
        case .paymentPending:
            return "Ton dernier paiement n'est pas passé. Mets à jour ton moyen de paiement pour retrouver l'accès. Tu penses que c'est une erreur ? Écris-nous."
        case .subscriptionEnded:
            return "Reprends une formule sur changetaloc.com pour changer de nouveau ta position. Tu viens de payer ? Touche « Vérifier à nouveau ». Une erreur ? Ne repaie pas : écris-nous."
        case .offline:
            return "On n'arrive pas à vérifier ton abonnement. Vérifie ta connexion à Internet, puis touche « Réessayer ». Si Internet marche chez toi, le souci vient peut-être de notre site : réessaie dans quelques minutes."
        case .tooManyIphones:
            return twoIphones
                ? "Ton abonnement marche sur 2 iPhone, et ce compte en a déjà 2. Tu as changé de téléphone ou réinstallé l'app ? L'ancien est libéré tout seul après 7 jours sans utilisation. Pour ne pas attendre, écris-nous. Ne repaie pas."
                : "Ton ancienne formule marche sur 1 seul iPhone, et ce compte est déjà utilisé sur un autre. Tu as changé de téléphone ou réinstallé l'app ? L'ancien est libéré tout seul après 7 jours sans utilisation. Pour ne pas attendre, écris-nous. Tu veux 2 iPhone ? Passe au Mensuel ou à l'Annuel depuis ton compte."
        }
    }

    private var actionTitle: String? {
        switch reason {
        case .noSubscription: return "Voir les formules"
        case .trialEnded: return "Ouvrir mon compte"
        case .paymentPending: return "Mettre à jour le paiement"
        case .subscriptionEnded: return "Reprendre un abonnement"
        case .offline: return nil
        case .tooManyIphones: return twoIphones ? nil : "Voir les formules"
        }
    }

    // Où mène le bouton principal. Pour « accès pas encore activé », jamais vers un paiement : le site envoyait
    // un lien « activer » qui ouvrait un second paiement à des clients qui avaient déjà payé.
    private var actionURL: URL {
        if reason == .trialEnded, let compte = URL(string: "https://changetaloc.com/compte") { return compte }
        return account.buyURL
    }

    var body: some View {
        GateBackground {
            VStack(spacing: 24) {
                Spacer()
                BrandHeader(subtitle: account.email ?? "")
                VStack(spacing: 10) {
                    Text(title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Text(message)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
                Spacer()
                VStack(spacing: 12) {
                    if let actionTitle {
                        Link(destination: actionURL) {
                            PrimaryButtonLabel(title: actionTitle)
                        }
                    }
                    Button(action: account.refreshAccess) {
                        Text(reason == .offline ? "Réessayer" : "Vérifier à nouveau")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    if let support = URL(string: "mailto:\(Self.supportEmail)") {
                        Link("Besoin d'aide ? \(Self.supportEmail)", destination: support)
                            .font(.footnote)
                            .tint(.white.opacity(0.8))
                            .padding(.top, 4)
                    }
                    Button("Se déconnecter", action: account.signOut)
                        .font(.footnote)
                        .tint(.white.opacity(0.6))
                        .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: 460)
        }
    }
}

// Pastille d'essai affichée sous la barre de recherche de la carte, sans masquer les boutons.
struct TrialBadge: View {
    @ObservedObject private var account = AccountStore.shared

    var body: some View {
        if account.status == "trialing", let left = account.trialSecondsLeft {
            let minutes = max(Int((Double(left) / 60).rounded(.up)), 0)
            Link(destination: account.buyURL) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.fill")
                    Text("Essai : \(minutes) min restantes")
                        .contentTransition(.numericText())
                    Text("· Passer à l'abonnement")
                        .opacity(0.7)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(brandYellow, in: Capsule())
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
            }
            .frame(maxWidth: .infinity)
        }
    }
}
