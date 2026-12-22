import SwiftUI
import WidgetKit

struct Entry: TimelineEntry { let date: Date; let status: Status? }

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, status: nil) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now, status: .load())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        // The app reports changes at once. This only keeps the ages current.
        completion(Timeline(entries: [Entry(date: .now, status: .load())], policy: .after(.now + 1_800)))
    }
}

struct EntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry
    var body: some View {
        StatusView(status: entry.status, size: family == .systemSmall ? .small : family == .systemMedium ? .medium : .large)
            .containerBackground(.background, for: .widget)
            .widgetURL(URL(string: "worktreewidget://open"))
    }
}

@main struct WorktreeStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "worktrees", provider: Provider()) { EntryView(entry: $0) }
            .configurationDisplayName(L("Worktrees"))
            .description(L("Number, disk space and unsaved work of your Git worktrees."))
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
