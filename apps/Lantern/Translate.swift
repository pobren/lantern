// Translate an email (1.8, community #61) with Apple's own Translation, on the device. When an email is in another
// language than the ones you read, a bar above it says so and offers Translate; Translate is also in the email's menu.

import SwiftUI
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

enum EmailLanguage {
    /// The language an email is written in, if it's clear, and only when it's one you don't read.
    static func foreign(_ text: String) -> Locale.Language? {
        let sample = String(PrivateAI.withoutQuotes(text).prefix(2000))
        guard sample.count > 40 else { return nil }
        let r = NLLanguageRecognizer()
        r.processString(sample)
        guard let (lang, confidence) = r.languageHypotheses(withMaximum: 1).first, confidence > 0.8,
              lang != .undetermined else { return nil }
        let mine = Set((Locale.preferredLanguages + [Bundle.main.preferredLocalizations.first ?? "en"])
            .map { Locale.Language(identifier: $0).languageCode?.identifier ?? $0 })
        let code = Locale.Language(identifier: lang.rawValue).languageCode?.identifier ?? lang.rawValue
        return mine.contains(code) ? nil : Locale.Language(identifier: lang.rawValue)
    }

    static func name(_ l: Locale.Language) -> String {
        Locale.current.localizedString(forLanguageCode: l.languageCode?.identifier ?? "") ?? l.minimalIdentifier
    }

    static var available: Bool {
        #if canImport(Translation)
        if #available(iOS 17.4, macOS 14.4, *) { return true }
        #endif
        return false
    }
}

/// "This email is in French" with a Translate button, which opens Apple's translation over the email.
struct TranslateBar: View {
    let text: String
    let language: Locale.Language
    @State private var showing = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "translate").foregroundStyle(Look.accent)
            Text("This email is in \(EmailLanguage.name(language)).").font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button { showing = true } label: { Label("Translate", systemImage: "character.bubble") }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .modifier(TranslateSheet(text: text, showing: $showing))
    }
}

/// Apple's translation card, on systems that have it.
struct TranslateSheet: ViewModifier {
    let text: String
    @Binding var showing: Bool

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 17.4, macOS 14.4, *) {
            content.translationPresentation(isPresented: $showing, text: String(PrivateAI.withoutQuotes(text).prefix(8000)))
        } else {
            content
        }
        #else
        content
        #endif
    }
}
