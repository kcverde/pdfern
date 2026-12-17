import FoundationModels

@available(macOS 26.0, *)
@Generable
struct LocalCitation {
    @Guide(description: "The page number from a supplied source.")
    let page: Int
    @Guide(description: "A short verbatim quote copied exactly from the source in its original language.")
    let text: String
}

@available(macOS 26.0, *)
@Generable
struct LocalReading {
    @Guide(description: "Answer based only on quoted evidence. Empty if there is no evidence.")
    let answer: String
    @Guide(description: "Evidence supporting the answer, one quote per claim. Empty when unsupported.")
    let citations: [LocalCitation]

    static func generate(instructions: String, prompt: String) async throws -> Self {
        let session = LanguageModelSession(instructions: instructions)
        return try await session.respond(to: prompt, generating: LocalReading.self).content
    }
}
