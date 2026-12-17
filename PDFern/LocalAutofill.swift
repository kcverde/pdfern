import Foundation
import FoundationModels

@available(macOS 26.0, *)
@Generable
struct LocalMatch {
    @Guide(description: "The integer id of a supplied form field.")
    let field: Int
    @Guide(
        description:
            "The shortest complete answer copied verbatim from that source. Never rewrite, translate or reformat the value."
    )
    let value: String
}

@available(macOS 26.0, *)
@Generable
struct LocalMatches {
    @Guide(
        description:
            "Only matches with explicit evidence. Omit unknown fields. Include competing answers separately.")
    let matches: [LocalMatch]

    static func generate(instructions: String, prompt: String) async throws -> Self {
        let session = LanguageModelSession(instructions: instructions)
        #if compiler(>=6.4)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 1200)
        #else
            let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 1200)
        #endif
        return try await session.respond(to: prompt, generating: Self.self, options: options).content
    }
}
