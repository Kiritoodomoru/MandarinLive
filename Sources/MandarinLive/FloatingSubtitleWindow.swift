import SwiftUI
import AppKit

/// Plain NSView container that never forces the NSPanel to auto-resize when SwiftUI content changes.
private final class FixedSubtitleContainerView: NSView {
    override var fittingSize: NSSize { bounds.size }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

/// Native AppKit bottom-right resize grip that bypasses `isMovableByWindowBackground`
/// so dragging it always resizes the floating panel smoothly while keeping the top-left anchored.
private final class ResizeCornerHandleView: NSView {
    private var startMouseScreen: NSPoint = .zero
    private var startWindowFrame: NSRect = .zero
    private let minPanelSize = NSSize(width: 260, height: 100)
    private let maxPanelSize = NSSize(width: 2400, height: 1200)

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.white.withAlphaComponent(0.45).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1.5
        path.lineCapStyle = .round

        // Draw three subtle diagonal grip lines in the bottom-right corner
        let offsets: [CGFloat] = [5, 9.5, 14]
        for offset in offsets {
            path.move(to: NSPoint(x: bounds.maxX - offset - 3, y: bounds.minY + 4))
            path.line(to: NSPoint(x: bounds.maxX - 4, y: bounds.minY + offset + 3))
        }
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        startMouseScreen = NSEvent.mouseLocation
        startWindowFrame = window.frame
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let currentMouse = NSEvent.mouseLocation
        let dx = currentMouse.x - startMouseScreen.x
        // AppKit screen Y grows upward: dragging downward decreases Y, which increases height.
        let dy = startMouseScreen.y - currentMouse.y

        let newWidth = min(max(startWindowFrame.width + dx, minPanelSize.width), maxPanelSize.width)
        let newHeight = min(max(startWindowFrame.height + dy, minPanelSize.height), maxPanelSize.height)
        let newY = startWindowFrame.maxY - newHeight

        window.setFrame(
            NSRect(x: startWindowFrame.origin.x, y: newY, width: newWidth, height: newHeight),
            display: true
        )
    }
}

/// Manages an always-on-top translucent floating subtitle HUD window so learners can watch
/// Mandarin videos (YouTube, Netflix, Bilibili, etc.) with live Pinyin + English subtitles on top.
@MainActor
final class FloatingSubtitleWindowController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private weak var viewModel: AppViewModel?
    private let savedFrameKey = "MandarinLive.FloatingSubtitleFrame"

    func show(viewModel: AppViewModel) {
        self.viewModel = viewModel
        if let panel {
            panel.orderFrontRegardless()
            return
        }

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let defaultWidth: CGFloat = min(820, screenFrame.width - 80)
        let defaultHeight: CGFloat = 180
        let defaultRect = NSRect(
            x: screenFrame.midX - defaultWidth / 2,
            y: screenFrame.minY + 48,
            width: defaultWidth,
            height: defaultHeight
        )
        let initialRect = loadSavedFrame(fallback: defaultRect, screenFrame: screenFrame)

        let newPanel = NSPanel(
            contentRect: initialRect,
            styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        newPanel.standardWindowButton(.zoomButton)?.isHidden = true
        newPanel.isMovableByWindowBackground = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.minSize = NSSize(width: 260, height: 100)
        newPanel.maxSize = NSSize(width: 2400, height: 1200)
        newPanel.contentMinSize = NSSize(width: 260, height: 100)
        newPanel.contentMaxSize = NSSize(width: 2400, height: 1200)
        newPanel.delegate = self

        let container = FixedSubtitleContainerView(frame: NSRect(origin: .zero, size: initialRect.size))
        container.autoresizingMask = [.width, .height]

        let hostingView = NSHostingView(rootView: FloatingSubtitleOverlayView(viewModel: viewModel))
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.frame = container.bounds
        hostingView.autoresizingMask = [.width, .height]
        container.addSubview(hostingView)

        let gripSize: CGFloat = 24
        let resizeHandle = ResizeCornerHandleView(
            frame: NSRect(
                x: container.bounds.width - gripSize,
                y: 0,
                width: gripSize,
                height: gripSize
            )
        )
        resizeHandle.autoresizingMask = [.minXMargin, .maxYMargin]
        resizeHandle.toolTip = "Drag to resize subtitle box"
        container.addSubview(resizeHandle)

        newPanel.contentView = container
        newPanel.setFrame(initialRect, display: true)
        newPanel.orderFrontRegardless()
        self.panel = newPanel
    }

    func hide() {
        panel?.orderOut(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        viewModel?.showFloatingOverlay = false
    }

    func windowDidResize(_ notification: Notification) {
        saveCurrentFrame()
    }

    func windowDidMove(_ notification: Notification) {
        saveCurrentFrame()
    }

    private func saveCurrentFrame() {
        guard let panel else { return }
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: savedFrameKey)
    }

    private func loadSavedFrame(fallback: NSRect, screenFrame: NSRect) -> NSRect {
        guard let raw = UserDefaults.standard.string(forKey: savedFrameKey) else {
            return fallback
        }
        let rect = NSRectFromString(raw)
        guard rect.width >= 260, rect.height >= 100,
              rect.width <= 2400, rect.height <= 1200,
              screenFrame.intersects(rect) else {
            return fallback
        }
        return rect
    }
}

struct FloatingSubtitleOverlayView: View {
    @ObservedObject var viewModel: AppViewModel

    private var activeTokens: [AnnotatedToken] {
        if !viewModel.liveTokens.isEmpty {
            return viewModel.liveTokens
        }
        return viewModel.entries.first?.tokens ?? []
    }

    private var activeTranslation: String {
        if !viewModel.liveChinese.isEmpty {
            return viewModel.liveTranslation
        }
        return viewModel.entries.first?.translation ?? ""
    }

    /// Measures exact rendered token width matching `RubyMandarinView` so line-wrapping
    /// and full-box clearing are accurate even for multi-character Mandarin words.
    private func measureTokenWidth(_ token: AnnotatedToken, fontSize: CGFloat, showPinyin: Bool) -> CGFloat {
        let hanziFont = NSFont.systemFont(ofSize: token.isChinese ? fontSize : fontSize * 0.9, weight: token.isChinese ? .semibold : .regular)
        let hanziWidth = (token.surface as NSString).size(withAttributes: [.font: hanziFont]).width

        guard token.isChinese else {
            return ceil(hanziWidth) + 2
        }

        var contentWidth = hanziWidth
        if showPinyin && !token.syllables.isEmpty {
            let pinyinFont = NSFont.systemFont(ofSize: max(11, fontSize * 0.44), weight: .medium)
            let syllablesWidth = token.syllables.reduce(CGFloat(0)) { partial, syl in
                partial + (syl.text as NSString).size(withAttributes: [.font: pinyinFont]).width
            }
            let syllableSpacing = CGFloat(max(0, token.syllables.count - 1)) * 3
            contentWidth = max(contentWidth, syllablesWidth + syllableSpacing)
        }
        // Account for `.padding(.horizontal, 3)` (6pt) plus rounded-font metrics safety buffer
        return ceil(contentWidth) + 10
    }

    /// Simulates `WrappingFlowLayout` row packing and clears the full page whenever
    /// incoming words exceed the available rows, so text always starts at top-left and never scrolls.
    private func currentPageTokens(
        usableWidth: CGFloat,
        usableHeight: CGFloat,
        fontSize: CGFloat,
        showPinyin: Bool
    ) -> [AnnotatedToken] {
        let all = activeTokens
        guard !all.isEmpty else { return [] }

        let hSpacing = max(4, fontSize * 0.24)
        let vSpacing = max(6, fontSize * 0.35)

        let hanziFont = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let hanziLineHeight = ceil(hanziFont.ascender - hanziFont.descender + hanziFont.leading)
        let pinyinFont = NSFont.systemFont(ofSize: max(11, fontSize * 0.44), weight: .medium)
        let pinyinLineHeight = showPinyin ? ceil(pinyinFont.ascender - pinyinFont.descender + pinyinFont.leading) + 2 : 0
        // +4 for `.padding(.vertical, 1)` + small line-height safety buffer
        let rowHeight = hanziLineHeight + pinyinLineHeight + 4

        let maxRows = max(1, Int(floor((usableHeight + vSpacing) / (rowHeight + vSpacing))))
        let safeWidth = max(120, usableWidth)

        var currentPage: [AnnotatedToken] = []
        var currentRow = 1
        var currentRowWidth: CGFloat = 0

        for token in all {
            let tokenWidth = measureTokenWidth(token, fontSize: fontSize, showPinyin: showPinyin)
            let neededWidth = currentRowWidth == 0 ? tokenWidth : currentRowWidth + hSpacing + tokenWidth

            if currentRowWidth > 0 && neededWidth > safeWidth {
                // Move to next row
                if currentRow >= maxRows {
                    // Box is full — clear previous words and start fresh at top-left with this new word
                    currentPage = [token]
                    currentRow = 1
                    currentRowWidth = tokenWidth
                } else {
                    currentRow += 1
                    currentRowWidth = tokenWidth
                    currentPage.append(token)
                }
            } else {
                currentRowWidth = neededWidth
                currentPage.append(token)
            }
        }

        return currentPage
    }

    /// Pages English translation text to fit cleanly inside its fixed bottom slot without scrolling.
    private func currentPageTranslation(
        text: String,
        usableWidth: CGFloat,
        usableHeight: CGFloat,
        fontSize: CGFloat
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let lineHeight = ceil(font.ascender - font.descender + font.leading) + 2
        let maxLines = max(1, Int(floor(usableHeight / lineHeight)))
        let safeWidth = max(120, usableWidth)
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width

        let words = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return "" }

        var pageWords: [String] = []
        var currentLine = 1
        var currentLineWidth: CGFloat = 0

        for word in words {
            let w = ceil((word as NSString).size(withAttributes: [.font: font]).width)
            let needed = currentLineWidth == 0 ? w : currentLineWidth + spaceWidth + w
            if currentLineWidth > 0 && needed > safeWidth {
                if currentLine >= maxLines {
                    pageWords = [word]
                    currentLine = 1
                    currentLineWidth = w
                } else {
                    currentLine += 1
                    currentLineWidth = w
                    pageWords.append(word)
                }
            } else {
                currentLineWidth = needed
                pageWords.append(word)
            }
        }

        return pageWords.joined(separator: " ")
    }

    var body: some View {
        GeometryReader { geo in
            let fontSize = CGFloat(max(18, viewModel.subtitleFontSize))
            let translationFontSize = max(13, fontSize * 0.56)

            let horizontalPadding: CGFloat = 16
            let innerWidth = max(140, geo.size.width - horizontalPadding * 2)

            let headerHeight: CGFloat = 26
            let topPadding: CGFloat = 6
            let bottomPadding: CGFloat = 10
            let sectionGap: CGFloat = 6

            let showTrans = viewModel.showTranslation
            // Always reserve a fixed slot for translation when enabled so Mandarin text NEVER jumps or scrolls
            let maxAllowedTransHeight = max(24, floor((geo.size.height - headerHeight - topPadding - bottomPadding) * 0.34))
            let idealTransHeight = ceil(translationFontSize * 2.9)
            let translationHeight: CGFloat = showTrans ? min(idealTransHeight, maxAllowedTransHeight) : 0
            let dividerBlockHeight: CGFloat = showTrans ? 9 : 0

            let mandarinHeight = max(
                36,
                geo.size.height - topPadding - headerHeight - sectionGap - dividerBlockHeight - translationHeight - bottomPadding
            )

            let displayedTokens = currentPageTokens(
                usableWidth: innerWidth,
                usableHeight: mandarinHeight,
                fontSize: fontSize,
                showPinyin: viewModel.showPinyin
            )

            let displayedTranslation = showTrans
                ? currentPageTranslation(
                    text: activeTranslation,
                    usableWidth: innerWidth - 18,
                    usableHeight: translationHeight,
                    fontSize: translationFontSize
                )
                : ""

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(0.80))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 0) {
                    // Compact header row (offset left to clear macOS close button)
                    HStack(spacing: 7) {
                        Circle()
                            .fill(viewModel.isListening ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(viewModel.isListening ? "MandarinLive · Listening" : "MandarinLive · Paused")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.white.opacity(0.65))
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Button {
                            viewModel.toggleListening()
                        } label: {
                            Image(systemName: viewModel.isListening ? "pause.fill" : "play.fill")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(viewModel.isListening ? "Pause listening" : "Start listening")
                    }
                    .padding(.leading, 26)
                    .padding(.trailing, 12)
                    .frame(height: headerHeight)

                    // Top-aligned Mandarin + Pinyin box (fixed height, auto-clears when full)
                    Group {
                        if displayedTokens.isEmpty {
                            Text("Waiting for Mandarin system audio…")
                                .font(.system(size: 15, weight: .medium, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.55))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        } else {
                            RubyMandarinView(
                                tokens: displayedTokens,
                                fontSize: Double(fontSize),
                                showPinyin: viewModel.showPinyin,
                                colorCodeTones: viewModel.colorCodeTones,
                                alignment: .leading,
                                darkBackground: true
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                    .frame(width: innerWidth, height: mandarinHeight, alignment: .topLeading)
                    .clipped()
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, sectionGap)

                    // Fixed-height English translation strip at bottom (never shifts Mandarin above)
                    if showTrans {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                            .frame(height: 1)
                            .padding(.horizontal, horizontalPadding)
                            .padding(.vertical, 4)

                        Text(displayedTranslation.isEmpty ? " " : displayedTranslation)
                            .font(.system(size: translationFontSize, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .multilineTextAlignment(.leading)
                            .frame(width: innerWidth - 18, height: translationHeight, alignment: .topLeading)
                            .clipped()
                            .padding(.leading, horizontalPadding)
                    }
                }
                .padding(.top, topPadding)
                .padding(.bottom, bottomPadding)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .clipped()
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }
}
