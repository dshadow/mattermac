import Testing

@testable import MattermacCore

@Test func skinToneAppendsSuffixToModifiableEmoji() {
  #expect(EmojiSkinTone.light.apply(to: "+1") == "+1_light_skin_tone")
  #expect(EmojiSkinTone.mediumDark.apply(to: "raised_hand") == "raised_hand_medium_dark_skin_tone")
  #expect(MessageInline.glyph(named: EmojiSkinTone.dark.apply(to: "wave")) == "👋🏿")
}

@Test func skinToneLeavesUnmodifiableOrTonedNamesUnchanged() {
  #expect(EmojiSkinTone.standard.apply(to: "+1") == "+1")
  #expect(EmojiSkinTone.light.apply(to: "smile") == "smile")
  #expect(EmojiSkinTone.light.apply(to: "people_holding_hands") == "people_holding_hands")
  #expect(EmojiSkinTone.dark.apply(to: "wave_light_skin_tone") == "wave_light_skin_tone")
  #expect(EmojiSkinTone.light.apply(to: "custom_party_parrot") == "custom_party_parrot")
}

@Test func everyToneResolvesToGlyph() {
  for tone in EmojiSkinTone.allCases {
    #expect(MessageInline.glyph(named: tone.apply(to: "clap")) != nil)
  }
}
