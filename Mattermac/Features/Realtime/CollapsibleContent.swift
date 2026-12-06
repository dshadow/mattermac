import SwiftUI

/// Clips tall content to `limit` points behind a "Show more" toggle.
///
/// Keeping rows shorter than the viewport also keeps LazyVStack's height estimates stable;
/// a single very tall row makes them swing and snaps the timeline back toward the bottom.
/// The height is decided in one layout pass, so a row never renders tall and then shrinks.
struct CollapsibleContent<Content: View>: View {
  var limit: CGFloat = 400
  @Binding var expanded: Bool
  /// Draws the toggle below the content; off when the caller shows `CollapseToggle` itself.
  var showsToggle = true
  /// Reports whether the content exceeds `limit`, for callers that place the toggle.
  var collapsible: Binding<Bool> = .constant(false)
  @ViewBuilder let content: Content

  var body: some View {
    CollapsingLayout(limit: limit, expanded: expanded, showsToggle: showsToggle) {
      content
        // The layout places content at its natural height, so this sees the full size.
        .onGeometryChange(for: Bool.self) {
          $0.size.height > limit
        } action: {
          collapsible.wrappedValue = $0
        }
      LinearGradient(
        colors: [.clear, Color(nsColor: .windowBackgroundColor)], startPoint: .top,
        endPoint: .bottom
      )
      .allowsHitTesting(false)
      CollapseToggle(expanded: $expanded)
    }
    // Hides the parts placed past the bounds: the fade and toggle of short content.
    .clipped()
  }
}

struct CollapseToggle: View {
  @Binding var expanded: Bool
  var font: Font = .callout

  var body: some View {
    Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
      .buttonStyle(.link)
      .font(font)
  }
}

/// Lays out `[content, fade, toggle]`; short content leaves fade and toggle out of bounds.
private struct CollapsingLayout: Layout {
  let limit: CGFloat
  let expanded: Bool
  let showsToggle: Bool
  private let fadeHeight: CGFloat = 40
  private let spacing: CGFloat = 4

  private struct Metrics {
    var width: CGFloat
    var content: CGFloat
    var toggle: CGSize
    var collapsible: Bool
  }

  private func metrics(_ proposal: ProposedViewSize, _ subviews: Subviews) -> Metrics {
    let content = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    let toggle = showsToggle ? subviews[2].sizeThatFits(.unspecified) : .zero
    return Metrics(
      width: proposal.width ?? content.width, content: content.height, toggle: toggle,
      collapsible: content.height > limit)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let m = metrics(proposal, subviews)
    guard m.collapsible else { return CGSize(width: m.width, height: m.content) }
    let visible = expanded ? m.content : limit
    let toggle = showsToggle ? spacing + m.toggle.height : 0
    return CGSize(width: m.width, height: visible + toggle)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let m = metrics(ProposedViewSize(width: bounds.width, height: nil), subviews)
    subviews[0].place(
      at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: m.content))
    let visible = m.collapsible ? (expanded ? m.content : limit) : m.content
    // Out-of-bounds placement keeps hidden pieces clipped away and out of hit testing.
    let hidden = bounds.maxY + 1_000
    let showsFade = m.collapsible && !expanded
    subviews[1].place(
      at: CGPoint(x: bounds.minX, y: showsFade ? bounds.minY + visible - fadeHeight : hidden),
      proposal: ProposedViewSize(width: bounds.width, height: fadeHeight))
    let showsToggle = showsToggle && m.collapsible
    subviews[2].place(
      at: CGPoint(x: bounds.minX, y: showsToggle ? bounds.minY + visible + spacing : hidden),
      proposal: ProposedViewSize(m.toggle))
  }
}
