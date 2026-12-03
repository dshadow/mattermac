import Testing

@testable import MattermacCore

@Test func shortMessageShowsInFull() {
  #expect(ThreadTitle.summary(of: "Deploy at noon?\nOK.") == "Deploy at noon? OK.")
}

@Test func emptyMessageHasNoTitle() {
  #expect(ThreadTitle.summary(of: "  \n ") == nil)
}

@Test func longMessageUsesFirstSentence() {
  let message =
    "Release is blocked. The signing step failed on the build agent and needs a new "
    + "certificate before anyone can ship the next version."
  #expect(ThreadTitle.summary(of: message) == "Release is blocked.")
}

@Test func longMessageUsesFirstLineSentence() {
  let message =
    "Status update\n" + String(repeating: "More details follow here. ", count: 5)
  #expect(ThreadTitle.summary(of: message) == "Status update")
}

@Test func longSentenceIsTruncated() {
  let message = String(repeating: "word ", count: 60)
  let title = ThreadTitle.summary(of: message)
  #expect(title?.count == ThreadTitle.sentenceLimit)
  #expect(title?.hasSuffix("…") == true)
}
