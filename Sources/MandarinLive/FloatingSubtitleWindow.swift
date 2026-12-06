import SwiftUI
import AppKit

/// Manages an always-on-top translucent floating subtitle HUD window so learners can watch
/// Mandarin videos (YouTube, Netflix, Bilibili, etc.) with live Pinyin + English subtitles on top.
@MainActor
final class FloatingSubtitleWindowController {
    private var panel: NSPanel?

    func show(viewModel: AppViewModel) {
        if let panel {
            panel.orderFrontRegardless()
            return
        }

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let width: CGFloat = min(820, screenFrame.width - 80)
        let height: CGFloat = 170
        let x = screenFrame.midX - width / 2
        let y = screenFrame.minY + 48

        let newPanel = NSPanel(
            contentRect: NSRect(x: x, y: y, width: width, height: height),
            styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.isMovableByWindowBackground = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.minSize = NSSize(width: 260, height: 90)
        newPanel.maxSize = NSSize(width: 2400, height: 1200)

        let contentView = FloatingSubtitleOverlayView(viewModel: viewModel, panel: newPanel)
        let hostingView = NSHostingView(rootView: contentView)
        hostingView.sizingOptions = []
        hostingView.autoresizingMask = [.width, .height]
        newPanel.contentView = hostingView

        // Keep ViewModel toggle synced when user clicks the panel's close button
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: newPanel,
            queue: .main
        ) { [weak viewModel] _ in
            Task { @MainActor in
                viewModel?.showFloatingOverlay = false
            }
        }

        newPanel.orderFrontRegardless()
        self.panel = newPanel
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

struct FloatingSubtitleOverlayView: View {
    @ObservedObject var viewModel: AppViewModel
    weak var panel: NSPanel?
    @State private var dragStartFrame: NSRect?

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

    /// Computes how many tokens fit inside the current resized box and returns only
    /// the latest page so old words clear automatically when the box fills up.
    private func visibleTokens(for size: CGSize) -> [AnnotatedToken] {
        let all = activeTokens
        guard !all.isEmpty else { return [] }

        let fontSize = max(20, viewModel.subtitleFontSize)
        let usableWidth = max(160, size.width - 48)
        let headerAndPadding: CGFloat = 56
        let translationReserve: CGFloat = (viewModel.showTranslation && !activeTranslation.isEmpty)
            ? max(36, fontSize * 1.45)
            : 0
        let usableHeight = max(40, size.height - headerAndPadding - translationReserve)

        let approxTokenWidth = fontSize * (viewModel.showPinyin ? 1.55 : 1.15) + 6
        let approxRowHeight = fontSize * (viewModel.showPinyin ? 2.15 : 1.35) + 10

        let tokensPerRow = max(3, Int(floor(usableWidth / approxTokenWidth)))
        let maxRows = max(1, Int(floor(usableHeight / approxRowHeight)))
        let capacity = max(4, tokensPerRow * maxRows)

        guard all.count > capacity else { return all }
        let pageIndex = (all.count - 1) / capacity
        let startIndex = pageIndex * capacity
        return Array(all[startIndex...])
    }

    var body: some View {
        GeometryReader { geo in
            let displayedTokens = visibleTokens(for: geo.size)

            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black.opacity(0.78))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(viewModel.isListening ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(viewModel.isListening ? "MandarinLive · Listening" : "MandarinLive · Paused")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.white.opacity(0.65))
                        Spacer()

                        Button {
                            viewModel.toggleListening()
                        } label: {
                            Image(systemName: viewModel.isListening ? "pause.fill" : "play.fill")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                        .help(viewModel.isListening ? "Pause listening" : "Start listening")
                    }

                    if displayedTokens.isEmpty {
                        Text("Waiting for Mandarin system audio…")
                            .font(.system(size: 16, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        RubyMandarinView(
                            tokens: displayedTokens,
                            fontSize: max(20, viewModel.subtitleFontSize),
                            showPinyin: viewModel.showPinyin,
                            colorCodeTones: viewModel.colorCodeTones,
                            alignment: .leading,
                            darkBackground: true
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .clipped()

                        if viewModel.showTranslation && !activeTranslation.isEmpty {
                            Text(activeTranslation)
                                .font(.system(size: max(14, viewModel.subtitleFontSize * 0.58), weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(2)
                                .truncationMode(.head)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 12)

                // Interactive bottom-right corner resize handle
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                guard let panel else { return }
                                if dragStartFrame == nil {
                                    dragStartFrame = panel.frame
                                }
                                guard let start = dragStartFrame else { return }
                                let newWidth = min(max(start.width + value.translation.width, 260), 2400)
                                let newHeight = min(max(start.height + value.translation.height, 90), 1200)
                                // Keep top-left corner anchored in AppKit screen coordinates (origin at bottom-left)
                                let newY = start.maxY - newHeight
                                panel.setFrame(
                                    NSRect(x: start.origin.x, y: newY, width: newWidth, height: newHeight),
                                    display: true
                                )
                            }
                            .onEnded { _ in
                                dragStartFrame = nil
                            }
                    )
                    .help("Drag to resize subtitle box")
            }
        }
    }
}
