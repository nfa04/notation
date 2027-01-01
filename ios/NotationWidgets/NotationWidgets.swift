import SwiftUI
import WidgetKit

// The home-screen widgets: "New note", "Quick capture" and today's to-dos. The Flutter side (lib/home_widgets/widget_data.dart) writes the
// to-dos as JSON into the App Group's defaults; every tap is a notation:// link the app handles (lib/navigation/navigation_requests.dart).
// The App Group is group.io.github.nfa04.notation: it must be the same in the Runner and in this extension.

private let appGroup = "group.io.github.nfa04.notation"
private let tasksKey = "widget_tasks"

struct TodoItem: Identifiable {
    let id: String
    let title: String
}

struct TodoEntry: TimelineEntry {
    let date: Date
    let tasks: [TodoItem]
}

private func readTasks(on day: Date) -> [TodoItem] {
    guard let text = UserDefaults(suiteName: appGroup)?.string(forKey: tasksKey),
          let data = text.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let list = json["tasks"] as? [[String: Any]] else { return [] }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let today = formatter.string(from: day) // (the dates are yyyy-MM-dd: text order is date order)
    return list.compactMap { item in
        guard let id = item["id"] as? String, let title = item["title"] as? String else { return nil }
        let due = item["due"] as? String ?? ""
        return due <= today ? TodoItem(id: id, title: title) : nil
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> TodoEntry { TodoEntry(date: Date(), tasks: []) }

    func getSnapshot(in context: Context, completion: @escaping (TodoEntry) -> Void) {
        completion(TodoEntry(date: Date(), tasks: readTasks(on: Date())))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodoEntry>) -> Void) {
        // one entry now and one after midnight, so that tomorrow's to-dos show without the app running
        let now = Date()
        let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 1), matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
        let entries = [TodoEntry(date: now, tasks: readTasks(on: now)), TodoEntry(date: midnight, tasks: readTasks(on: midnight))]
        completion(Timeline(entries: entries, policy: .after(midnight.addingTimeInterval(6 * 3600))))
    }
}

private func ink(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.925, green: 0.914, blue: 0.886) : Color(red: 0.11, green: 0.106, blue: 0.098) }
private func paper(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.106, green: 0.102, blue: 0.094) : Color(red: 0.984, green: 0.98, blue: 0.969) }
private func line(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.204, green: 0.196, blue: 0.18) : Color(red: 0.89, green: 0.878, blue: 0.847) }

struct ActionButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let link: String
    @Environment(\.colorScheme) var scheme

    var body: some View {
        Link(destination: URL(string: link)!) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .light))
                Text(title).font(.system(size: 13, weight: .light)).lineLimit(1)
            }
            .foregroundColor(ink(scheme))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(line(scheme), lineWidth: 1))
        }
    }
}

struct NotationWidgetView: View {
    @Environment(\.widgetFamily) var family
    @Environment(\.colorScheme) var scheme
    let entry: TodoEntry

    var body: some View {
        Group {
            switch family {
            case .systemMedium:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ActionButton(title: "New note", symbol: "plus", link: "notation://widget/new")
                        ActionButton(title: "Quick capture", symbol: "pencil", link: "notation://capture")
                    }
                    .frame(height: 38)
                    Text("Today's tasks").font(.system(size: 11, weight: .light)).foregroundColor(ink(scheme).opacity(0.6))
                    if entry.tasks.isEmpty {
                        Text("Nothing due today").font(.system(size: 13, weight: .light)).foregroundColor(ink(scheme).opacity(0.6))
                    } else {
                        ForEach(entry.tasks.prefix(3)) { task in
                            Link(destination: URL(string: "notation://widget/task?id=\(task.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")!) {
                                Text(task.title).font(.system(size: 14, weight: .light)).lineLimit(1).foregroundColor(ink(scheme))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            default: // small: the two buttons, one above the other
                VStack(spacing: 8) {
                    ActionButton(title: "New note", symbol: "plus", link: "notation://widget/new")
                    ActionButton(title: "Quick capture", symbol: "pencil", link: "notation://capture")
                }
            }
        }
        .padding(2)
        .modifier(PaperBackground(color: paper(scheme)))
    }
}

struct PaperBackground: ViewModifier {
    let color: Color
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(color, for: .widget)
        } else {
            content.padding(8).background(color)
        }
    }
}

@main
struct NotationWidgets: Widget {
    let kind = "NotationWidgets"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            NotationWidgetView(entry: entry)
        }
        .configurationDisplayName("Notation")
        .description("New note, quick capture and today's tasks")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
