import AppKit
import MastheadCore
import SwiftUI

/// The clipboard history page: the last copies, newest first. A number, Return or a click puts one back on the
/// clipboard. Its height depends only on the model and the screen's state (fixed rows, no @State), because the notch
/// measures a throwaway copy of the page to size itself.
struct ClipboardPage: View {
    @ObservedObject var clipboard: ClipboardModel
    @ObservedObject var state: ScreenState
    let actions: NotchActions
    static let rowHeight: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if clipboard.watching == .off {
                Text("Clipboard history is off. When it's on, Masthead keeps the last \(ClipboardHistory.limit) things you copy, in memory only, so you can paste one again.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Turn on") { actions.turnOnClipboard() }
                    .buttonStyle(NotchButtonStyle(kind: .primary))
            } else {
                header
                if clipboard.access != .allowed {
                    Text("macOS asks before Masthead can read what you copy, so nothing is being kept. Allow it in System Settings › Privacy & Security › Paste from Other Apps › Masthead › Always Allow.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(NotchButtonStyle(kind: .secondary))
                }
                if clipboard.entries.isEmpty {
                    Text("Nothing copied yet. Kept in memory only. Passwords marked by a password manager and text that looks like a key or token are never kept.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 4)
                } else {
                    rows
                }
                if let skip = clipboard.lastSkip {
                    Text("Last copy not kept: \(skip.sentence).")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            // The page's name is over it, beside the focus chip.
            Text("\(clipboard.entries.count) kept · in memory only")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.58))
                .lineLimit(1)
            Spacer()
            if clipboard.watching == .paused {
                Text("Paused").font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
            }
            Button(clipboard.watching == .paused ? "Resume" : "Pause") { actions.setClipboardPaused(clipboard.watching != .paused) }
                .help(clipboard.watching == .paused ? "Start keeping copies again" : "Stop keeping new copies for now")
            Button("Clear") { clipboard.clear() }
                .help("Forget every copy kept here; the clipboard itself is left alone")
        }
        .buttonStyle(.plain)
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.65))
    }

    private var rows: some View {
        let entries = clipboard.entries
        let cursor = ClipboardKeys.clamp(state.clipboardCursor, count: entries.count)
        let end = min(cursor.top + ClipboardKeys.visibleRows, entries.count)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(entries[cursor.top..<end].enumerated()), id: \.element.id) { offset, entry in
                ClipboardRow(entry: entry, number: offset + 1, keyboard: state.hasFocus, highlighted: state.hasFocus && cursor.top + offset == cursor.row,
                             thumbnail: clipboard.thumbnail(for: entry.id),
                             copy: { actions.copyClipboardEntry(entry.id) }, remove: { clipboard.remove(entry.id) })
            }
            if end < entries.count {
                Button("\(entries.count - end) more · ↓") {
                    let top = min(cursor.top + ClipboardKeys.visibleRows, max(entries.count - ClipboardKeys.visibleRows, 0))
                    state.clipboardCursor = ClipboardCursor(row: top, top: top)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .frame(height: 16)
                .padding(.leading, 8)
            }
        }
    }
}

/// One copy: its number (with the keyboard), what kind it is, a one-line title, and where and when it was copied.
struct ClipboardRow: View {
    let entry: ClipboardEntry
    let number: Int
    /// The notch has the keyboard, so the numbers work and are shown.
    let keyboard: Bool
    let highlighted: Bool
    let thumbnail: NSImage?
    let copy: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(keyboard ? "\(number)" : "")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 14)
            icon
                .frame(width: 36, height: 24)
            Text(entry.title)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            if hovering {
                Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.62))
                    .help("Remove from the history")
            } else {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(([entry.detail, entry.sourceName ?? ""].filter { !$0.isEmpty } + [shortAge(since: entry.copiedAt, now: context.date)]).joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 200, alignment: .trailing)
                        // Only as wide as its text (up to 200), so a short detail leaves the room to the title.
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: ClipboardPage.rowHeight)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(highlighted ? 0.12 : hovering ? 0.08 : 0.04)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: copy)
        .contextMenu {
            Button("Copy", action: copy)
            Button("Remove", action: remove)
        }
        .help("Copy again")
    }

    @ViewBuilder
    private var icon: some View {
        if entry.kind == .picture, let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 36, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.65))
        }
    }

    private var symbol: String {
        switch entry.kind {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .files: return "doc"
        case .picture: return "photo"
        }
    }
}
