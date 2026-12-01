import SwiftUI

/// Chapter list opened from inside the reader. Picking a row swaps the
/// reader to that chapter without closing it.
struct ReaderChapterList: View {
    let mangaID: String
    let currentID: String
    let onPick: (String) -> Void
    @State private var chapters: [ChapterRecord]
    @Environment(\.dismiss) private var dismiss

    init(mangaID: String, currentID: String, chapters: [ChapterRecord], onPick: @escaping (String) -> Void) {
        self.mangaID = mangaID
        self.currentID = currentID
        self.onPick = onPick
        _chapters = State(initialValue: chapters)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(chapters) { chapter in
                    row(chapter)
                        .id(chapter.id)
                        .listRowBackground(chapter.id == currentID ? Color.accentColor.opacity(0.15) : nil)
                }
                .listStyle(.plain)
                .onAppear { proxy.scrollTo(currentID, anchor: .center) }
            }
            .navigationTitle(String(localized: "Chapters"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        // The reader's copy of the list is a snapshot from when it opened;
        // read flags written since then live in the database.
        .task {
            if let fresh = try? await AppDependencies.shared.chapterRepository.chapters(mangaID: mangaID),
               !fresh.isEmpty {
                chapters = fresh
            }
        }
    }

    private func row(_ chapter: ChapterRecord) -> some View {
        let isCurrent = chapter.id == currentID
        return Button {
            guard !isCurrent else { return dismiss() }
            onPick(chapter.id)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chapter.displayTitle)
                        .font(isCurrent ? .body.weight(.semibold) : .body)
                        .foregroundStyle(chapter.read && !isCurrent ? .secondary : .primary)
                    if let translator = chapter.translator {
                        Text(translator).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isCurrent {
                    Image(systemName: "book.fill").foregroundStyle(Color.accentColor)
                } else if chapter.isPaid {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary)
                } else if chapter.read {
                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chapter.isPaid)
    }
}
