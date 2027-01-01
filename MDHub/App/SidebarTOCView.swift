import SwiftUI

struct SidebarTOCView: View {
    let headings: [TOCHeading]
    let activeHeadingID: String?
    var showsHeader: Bool = true
    var isLockedEncrypted: Bool = false
    let onSelectHeading: (TOCHeading) -> Void

    @State private var hoveredHeadingID: String?

    private var minHeadingLevel: Int {
        headings.map(\.level).min() ?? 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.indent")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Table of Contents")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                Divider()
            }

            if isLockedEncrypted {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "lock.fill")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("Note is Locked")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("Unlock this note to view its headings.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if headings.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "text.alignleft")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("No Headings")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("Add # headings to build a table of contents.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(headings) { heading in
                                SidebarTOCRow(
                                    heading: heading,
                                    relativeDepth: max(0, heading.level - minHeadingLevel),
                                    isActive: heading.id == activeHeadingID,
                                    isHovered: heading.id == hoveredHeadingID
                                ) {
                                    onSelectHeading(heading)
                                }
                                .id(heading.id)
                                .onHover { hovering in
                                    hoveredHeadingID = hovering ? heading.id : nil
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: activeHeadingID) { _, newID in
                        guard let newID else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .background {
            if showsHeader {
                Rectangle().fill(.ultraThinMaterial)
            }
        }
    }
}

private struct SidebarTOCRow: View {
    let heading: TOCHeading
    let relativeDepth: Int
    let isActive: Bool
    let isHovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(heading.title)
                    .font(.system(size: 12.5, weight: heading.level == 1 ? .semibold : .regular))
                    .foregroundStyle(isActive ? Color.accentColor : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(8 + relativeDepth * 12))
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundColor)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var backgroundColor: Color {
        if isActive {
            return Color.accentColor.opacity(0.14)
        }
        if isHovered {
            return Color.primary.opacity(0.06)
        }
        return .clear
    }
}
