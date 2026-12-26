// The Help window: topics in a sidebar, searchable. Opened from Help > VEdit Help (⌘?).

import SwiftUI

struct HelpView: View {
    static let windowID = "help"

    @State private var topic: HelpTopic? = .gettingStarted
    @State private var query = ""

    var body: some View {
        NavigationSplitView {
            List(HelpTopic.allCases.filter { $0.matches(query) }, selection: $topic) {
                Label($0.title, systemImage: $0.symbol).tag($0)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
            .overlay {
                if !HelpTopic.allCases.contains(where: { $0.matches(query) }) {
                    ContentUnavailableView.search(text: query)
                }
            }
        } detail: {
            if let topic {
                HelpPage(topic: topic)
            } else {
                ContentUnavailableView("Choose a topic", systemImage: "questionmark.circle")
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search Help")
        .onChange(of: query) {
            // Keep a matching topic selected while searching.
            if let topic, topic.matches(query) { return }
            topic = HelpTopic.allCases.first { $0.matches(query) }
        }
        .frame(minWidth: 720, minHeight: 480)
    }
}

struct HelpPage: View {
    let topic: HelpTopic

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(topic.title, systemImage: topic.symbol)
                    .font(.largeTitle.bold())
                ForEach(topic.sections, id: \.self) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        if let heading = section.heading {
                            Text(heading).font(.title2.bold()).padding(.top, 4)
                        }
                        ForEach(section.paragraphs, id: \.self) { paragraph in
                            Text(Self.markdown(paragraph))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if topic == .shortcuts { ShortcutTable() }
            }
            .textSelection(.enabled)
            .frame(maxWidth: 640, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(topic)  // start each page at the top
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

struct ShortcutTable: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(HelpContent.shortcuts, id: \.self) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title).font(.title2.bold())
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                        ForEach(group.entries, id: \.self) { shortcut in
                            GridRow {
                                Text(shortcut.keys)
                                    .fontWeight(.medium)
                                    .gridColumnAlignment(.trailing)
                                    .frame(minWidth: 120, alignment: .trailing)
                                Text(shortcut.action)
                            }
                        }
                    }
                }
            }
        }
    }
}
