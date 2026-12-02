// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// A general answer written after a web search. Only the typed question is sent; nothing
/// from the records goes with it. The pages it cites stay visible and clickable, as the
/// provider requires for information taken from the web.
struct AssistantWebAnswer: Sendable {
    let text: String
    let citations: [OpenAIWebCitation]
    let model: String
    let promptVersion: String

    init(_ result: OpenAITextResult, promptVersion: String) {
        text = result.text
        citations = result.citations
        model = result.model
        self.promptVersion = promptVersion
    }

    /// The text as shown: links kept only to the cited pages.
    var paragraphs: [AttributedString] {
        AssistantAnswerPresentation.paragraphs(text, keepingLinksTo: citations.map(\.url))
    }
}
