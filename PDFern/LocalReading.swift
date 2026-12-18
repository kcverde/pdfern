import FoundationModels

@available(macOS 26.0, *)
@Generable
struct LocalCitation {
    @Guide(description: "The integer page number from a supplied [Page N] section.")
    let page: Int
    @Guide(
        description:
            "A short verbatim quote copied character-for-character from that page in its original language, never translated and without ellipses."
    )
    let text: String
}

@available(macOS 26.0, *)
@Generable
struct LocalReading {
    @Guide(
        description:
            "Exact verbatim quotes in the document's original language copied from the supplied pages supporting the answer. Empty if unsupported."
    )
    let citations: [LocalCitation]
    @Guide(
        description:
            "Clear plain-text answer fulfilling the user's request from the source facts, applying any requested conversion, calculation, list formatting, explanation, or translation. Empty if unsupported."
    )
    let answer: String

    static func generate(instructions: String, prompt: String) async throws -> Self {
        let session = LanguageModelSession(instructions: instructions)
        #if compiler(>=6.4)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 1200)
        #else
            let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: 1200)
        #endif
        return try await session.respond(to: prompt, generating: LocalReading.self, options: options).content
    }
}
