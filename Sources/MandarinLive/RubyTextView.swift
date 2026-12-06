import SwiftUI

/// A wrapping horizontal flow layout for Ruby-annotated Mandarin word tokens.
struct WrappingFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 10
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)

        var totalHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        for (index, row) in rows.enumerated() {
            widestRow = max(widestRow, row.width)
            totalHeight += row.height
            if index < rows.count - 1 {
                totalHeight += verticalSpacing
            }
        }

        return CGSize(width: min(maxWidth, widestRow), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY

        for row in rows {
            let xOffset: CGFloat
            switch alignment {
            case .center:
                xOffset = bounds.minX + max(0, (bounds.width - row.width) / 2)
            case .trailing:
                xOffset = bounds.maxX - row.width
            default:
                xOffset = bounds.minX
            }

            var x = xOffset
            for item in row.items {
                let itemY = y + (row.height - item.size.height)
                item.subview.place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct RowItem {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let neededWidth = current.items.isEmpty ? size.width : current.width + horizontalSpacing + size.width

            if !current.items.isEmpty && neededWidth > maxWidth {
                rows.append(current)
                current = Row(items: [RowItem(subview: subview, size: size)], width: size.width, height: size.height)
            } else {
                current.items.append(RowItem(subview: subview, size: size))
                current.width = neededWidth
                current.height = max(current.height, size.height)
            }
        }

        if !current.items.isEmpty {
            rows.append(current)
        }

        return rows
    }
}

/// Renders Mandarin tokens with tone-colored Pinyin neatly aligned above each word.
struct RubyMandarinView: View {
    let tokens: [AnnotatedToken]
    let fontSize: Double
    let showPinyin: Bool
    let colorCodeTones: Bool
    var alignment: HorizontalAlignment = .leading
    var darkBackground: Bool = false

    @State private var copiedWord: String?

    var body: some View {
        WrappingFlowLayout(
            horizontalSpacing: max(4, fontSize * 0.24),
            verticalSpacing: max(6, fontSize * 0.35),
            alignment: alignment
        ) {
            ForEach(tokens) { token in
                if token.isChinese {
                    VStack(spacing: 2) {
                        if showPinyin {
                            HStack(spacing: 3) {
                                ForEach(token.syllables) { syl in
                                    Text(syl.text)
                                        .font(.system(size: max(11, fontSize * 0.44), weight: .medium, design: .rounded))
                                        .foregroundStyle(
                                            colorCodeTones
                                                ? syl.toneColor
                                                : (darkBackground ? Color.white.opacity(0.78) : Color.secondary)
                                        )
                                }
                            }
                            .fixedSize()
                        }

                        Text(token.surface)
                            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                            .foregroundStyle(darkBackground ? Color.white : Color.primary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(copiedWord == token.surface ? Color.accentColor.opacity(0.22) : Color.clear)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        let copyStr = "\(token.surface) (\(token.pinyin))"
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copyStr, forType: .string)
                        copiedWord = token.surface
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            if copiedWord == token.surface {
                                copiedWord = nil
                            }
                        }
                    }
                    .help("Click to copy: \(token.surface) (\(token.pinyin))")
                } else {
                    VStack(spacing: 2) {
                        if showPinyin {
                            Text(" ")
                                .font(.system(size: max(11, fontSize * 0.44)))
                        }
                        Text(token.surface)
                            .font(.system(size: fontSize * 0.9, weight: .regular))
                            .foregroundStyle(darkBackground ? Color.white.opacity(0.7) : Color.secondary)
                            .fixedSize()
                    }
                }
            }
        }
    }
}

/// Compact tone color legend to help learners memorize Mandarin's 4 tones + neutral tone.
struct ToneLegendView: View {
    var body: some View {
        HStack(spacing: 10) {
            tonePill("1st ā", tone: 1)
            tonePill("2nd á", tone: 2)
            tonePill("3rd ǎ", tone: 3)
            tonePill("4th à", tone: 4)
            tonePill("Neutral", tone: 5)
        }
        .font(.caption2.weight(.medium))
    }

    private func tonePill(_ label: String, tone: Int) -> some View {
        let color = PinyinSyllable(text: "", tone: tone).toneColor
        return HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .foregroundStyle(.secondary)
        }
    }
}
