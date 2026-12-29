// Auto sort's question to Apple's on-device model (1.10). Kept apart from AutoSort.swift so the words the model
// reads stay out of the translations (i18n/extract.py skips this file): the model is asked in English whatever
// language the app is in, and the folder names and briefs are passed through exactly as the person wrote them.
//
// The model may only answer with one of the person's folders or "Inbox" (Apple's guided generation), so it can
// never invent a folder. It writes its one line reason first, then picks, which helps a small model think before
// it answers. Nothing here leaves the device.

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What the app knows about one new email, gathered in one request to the mail server.
struct SortFacts {
    var fromName: String
    var fromAddress: String
    var subject: String
    var text: String
    var mailingList: Bool
    var wroteBefore: Bool
}

/// One folder the person described.
struct SortChoice {
    var name: String
    var brief: String
}

/// A correction the person made earlier, shown to the model as an example.
struct SortExample {
    var sender: String
    var subject: String
    var folder: String
}

enum SortBrain {
    static let inbox = "Inbox"

    enum Answer {
        case folder(String, reason: String)
        case leave(reason: String)
        /// The model refused or couldn't run just now (too busy, the app in the background): try again later.
        case later
    }

    static let instructions = """
    You sort one new email for the person who received it, into one of their folders. Each folder has the person's \
    own description of what belongs there. Choose a folder only when the email clearly fits its description. \
    If it fits none, or you aren't sure, choose Inbox.
    Judge by what the email is for, not by who sent it or by single words in it. The same company can send a \
    booking one day and an advert the next. A sale that mentions an invoice is still a sale. A newsletter is not \
    a person asking something. An email that asks you to pay, sign in or check an account through a link, \
    from a sender you don't know, may be a scam: choose Inbox.
    Write a short reason first, in plain words, then choose.
    """

    static func prompt(_ facts: SortFacts, folders: [SortChoice], examples: [SortExample]) -> String {
        var p = "The folders:\n"
        for f in folders { p += "- \(f.name): \(f.brief)\n" }
        p += "- \(inbox): anything else, or when unsure\n"
        if !examples.isEmpty {
            p += "\nEarlier, the person put these emails here themselves:\n"
            for e in examples.prefix(6) { p += "- From \(e.sender), \"\(e.subject)\": \(e.folder)\n" }
        }
        p += "\nThe email:\n"
        p += "Sender: \(facts.fromName.isEmpty ? facts.fromAddress : "\(facts.fromName) <\(facts.fromAddress)>")\n"
        p += "Subject: \(facts.subject)\n"
        p += "Sent to a mailing list: \(facts.mailingList ? "yes" : "no")\n"
        p += "The person has emailed this sender before: \(facts.wroteBefore ? "yes" : "no")\n"
        p += "\n" + String(facts.text.prefix(1500))
        return p
    }

    static func choose(_ facts: SortFacts, folders: [SortChoice], examples: [SortExample]) async -> Answer {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard SystemLanguageModel.default.isAvailable, !folders.isEmpty else { return .later }
            let names = folders.map(\.name) + [inbox]
            let question = prompt(facts, folders: folders, examples: examples)
            do {
                let root = DynamicGenerationSchema(name: "Sorting", description: "Where this email belongs", properties: [
                    DynamicGenerationSchema.Property(name: "reason", description: "One short sentence on what the email is for",
                                                     schema: DynamicGenerationSchema(type: String.self)),
                    DynamicGenerationSchema.Property(name: "folder", description: "The folder it belongs in",
                                                     schema: DynamicGenerationSchema(name: "Folder", anyOf: names)),
                ])
                let schema = try GenerationSchema(root: root, dependencies: [])
                let session = LanguageModelSession(instructions: instructions)
                let r = try await session.respond(to: question, schema: schema, options: GenerationOptions(sampling: .greedy))
                let folder = try r.content.value(String.self, forProperty: "folder")
                let reason = ((try? r.content.value(String.self, forProperty: "reason")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return answer(folder, reason: reason, names: names)
            } catch let e as LanguageModelSession.GenerationError {
                switch e {
                case .rateLimited, .concurrentRequests, .assetsUnavailable: return .later
                case .exceededContextWindowSize: return await plain(question, names: names)
                default: return .leave(reason: "")   // a refusal or the safety guard: leave it in the Inbox
                }
            } catch {
                return await plain(question, names: names)
            }
        }
        #endif
        return .later
    }

    /// Without the guided answer (should it ever fail): ask for the folder name alone and match it.
    private static func plain(_ question: String, names: [String]) async -> Answer {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            do {
                let session = LanguageModelSession(instructions: instructions)
                let short = String(question.prefix(2500)) + "\n\nAnswer with the folder name only, exactly as written above."
                let r = try await session.respond(to: short, options: GenerationOptions(sampling: .greedy))
                let said = r.content.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                let match = names.first { $0.caseInsensitiveCompare(said) == .orderedSame }
                    ?? names.first { said.localizedCaseInsensitiveContains($0) }
                return answer(match ?? inbox, reason: "", names: names)
            } catch {
                return .later
            }
        }
        #endif
        return .later
    }

    private static func answer(_ folder: String, reason: String, names: [String]) -> Answer {
        guard folder != inbox, names.contains(folder) else { return .leave(reason: reason) }
        return .folder(folder, reason: reason)
    }
}
