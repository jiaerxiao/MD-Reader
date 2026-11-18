import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MarkdownUI

// Text stays transparent so the document canvas owns its background in both appearances.
extension Theme {
    @MainActor static let reader = Theme.gitHub
        .text {
            ForegroundColor(Color(nsColor: .textColor))
            BackgroundColor(nil)
            FontSize(16)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.85))
            BackgroundColor(Color.secondary.opacity(0.08))
        }
        .table { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownTableBorderStyle(.init(color: Color(nsColor: .separatorColor)))
                .markdownTableBackgroundStyle(
                    .alternatingRows(Color.clear, Color.secondary.opacity(0.08))
                )
                .markdownMargin(top: 0, bottom: 16)
        }
}

struct OutlineSidebar: View {
    let headings: [OutlineHeading]
    let navigate: (String) -> Void
    @State private var selected: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if headings.isEmpty {
                Text("此文档暂无标题")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(16)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(headings) { heading in
                            Button {
                                selected = heading.id
                                navigate(heading.title)
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(heading.title)
                                        .font(.system(size: 13, weight: heading.level == 1 ? .semibold : .regular))
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(.leading, CGFloat(max(0, heading.level - 1)) * 12 + 10)
                                .padding(.trailing, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected == heading.id ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(heading.title)
                            .accessibilityAddTraits(selected == heading.id ? .isSelected : [])
                        }
                    }.padding(.horizontal, 8).padding(.vertical, 12)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .onChange(of: headings.map { $0.title }) { selected = nil }
    }
}
