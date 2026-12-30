import AppKit
import Observation
import SwiftUI
import TermCompleteKitCore

@Observable
@MainActor
final class CompletionPopupModel {
    var items: [CompletionItem] = []
    var selectedIndex: Int = 0
    var activeQuery: String = ""

    var selectedItem: CompletionItem? {
        guard selectedIndex >= 0, selectedIndex < items.count else { return nil }
        return items[selectedIndex]
    }
}

enum CompletionPopupMetrics {
    static let panelWidth: CGFloat = 420
    static let rowHeight: CGFloat = 28
    static let rowSpacing: CGFloat = 2
    static let listPadding: CGFloat = 4
    static let maxVisibleRows: Int = 8
    static let dividerHeight: CGFloat = 1
    static let footerHeight: CGFloat = 26
    static let gap: CGFloat = 5
    static let screenMargin: CGFloat = 8

    static func listHeight(forItemCount count: Int) -> CGFloat {
        let visible = max(1, min(count, maxVisibleRows))
        return CGFloat(visible) * rowHeight
            + CGFloat(max(0, visible - 1)) * rowSpacing
            + listPadding * 2
    }

    static func panelHeight(forItemCount count: Int) -> CGFloat {
        listHeight(forItemCount: count) + dividerHeight + footerHeight
    }

    static var maxPanelHeight: CGFloat {
        panelHeight(forItemCount: maxVisibleRows)
    }
}

struct CompletionPopupView: View {
    let model: CompletionPopupModel
    let onSelect: (Int) -> Void
    let onCommit: (CompletionItem) -> Void

    private var listHeight: CGFloat {
        CompletionPopupMetrics.listHeight(forItemCount: model.items.count)
    }

    private var totalHeight: CGFloat {
        CompletionPopupMetrics.panelHeight(forItemCount: model.items.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: CompletionPopupMetrics.rowSpacing) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                            CompletionRowView(
                                item: item,
                                isSelected: index == model.selectedIndex
                            )
                            .id(item.id)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onSelect(index)
                                onCommit(item)
                            }
                        }
                    }
                    .padding(CompletionPopupMetrics.listPadding)
                }
                .frame(height: listHeight)
                .onChange(of: model.selectedIndex) { _, newIndex in
                    guard newIndex >= 0, newIndex < model.items.count else { return }
                    withAnimation(.easeOut(duration: 0.08)) {
                        proxy.scrollTo(model.items[newIndex].id, anchor: .center)
                    }
                }
            }

            Divider()
                .frame(height: CompletionPopupMetrics.dividerHeight)
                .opacity(0.35)

            HStack(spacing: 10) {
                if let selected = model.selectedItem, !selected.description.isEmpty {
                    Text(selected.description)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("\(model.items.count) suggestions")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    KeyCapLabel("↑↓")
                    KeyCapLabel("Tab")
                    KeyCapLabel("Esc")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: CompletionPopupMetrics.footerHeight)
        }
        .frame(width: CompletionPopupMetrics.panelWidth, height: totalHeight)
        .modifier(PopupSurfaceModifier())
    }
}

private struct CompletionRowView: View {
    let item: CompletionItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: item.kind.sfSymbolName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(iconTint)
                .frame(width: 16, alignment: .center)

            Text(item.title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 8)

            if !item.description.isEmpty {
                Text(item.description)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(height: 28)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor)
            }
        }
    }

    private var iconTint: Color {
        if isSelected { return .white }
        switch item.kind {
        case .command: return .blue
        case .subcommand: return .indigo
        case .option: return .orange
        case .folder: return .cyan
        case .file: return .secondary
        case .branch, .remote: return .purple
        case .container: return .teal
        case .script: return .green
        case .host: return .mint
        case .snippet: return .yellow
        case .history: return .secondary
        case .argument: return .pink
        }
    }
}

private struct KeyCapLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
    }
}

private struct PopupSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
        }
    }
}
