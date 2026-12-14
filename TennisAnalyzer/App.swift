import SwiftUI
import PhotosUI

@main
struct TennisApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var store: Store
    @AppStorage("leftHanded") private var leftHanded = false
    @State private var showCamera = false
    @State private var pick: PhotosPickerItem?
    @State private var progress: Double?
    @State private var error: String?
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Button { showCamera = true } label: {
                        Label("فیلم‌برداری و تحلیل زنده", systemImage: "video.fill").font(.headline)
                    }
                    PhotosPicker(selection: $pick, matching: .videos) {
                        Label("تحلیل ویدیو از گالری", systemImage: "photo.on.rectangle")
                    }
                    Toggle("چپ‌دست هستم", isOn: $leftHanded)
                } footer: {
                    Text("بهترین نتیجه: گوشی را ثابت و از پهلو (کنار دستِ راکت) بگذار تا کل بدن در کادر باشد.")
                }

                if let progress {
                    Section {
                        ProgressView("در حال تحلیل روی گوشی…", value: progress)
                    }
                }

                Section("جلسه‌ها") {
                    if store.sessions.isEmpty {
                        Text("هنوز ویدیویی تحلیل نشده.").foregroundStyle(.secondary)
                    }
                    ForEach(store.sessions) { s in
                        NavigationLink(value: s.id) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(s.date.formatted(date: .abbreviated, time: .shortened))
                                Text(summary(s)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { store.delete(at: $0) }
                }
            }
            .navigationTitle("تحلیل‌گر تنیس")
            .navigationDestination(for: UUID.self) { id in
                if let i = store.sessions.firstIndex(where: { $0.id == id }) {
                    SessionView(session: $store.sessions[i])
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                RecordView(leftHanded: leftHanded) { s in
                    showCamera = false
                    if let s {
                        store.add(s)
                        path = [s.id]
                    }
                }
            }
            .onChange(of: pick) { _, item in
                guard let item else { return }
                pick = nil
                importVideo(item)
            }
            .alert("خطا", isPresented: .constant(error != nil)) {
                Button("باشه") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    func summary(_ s: Session) -> String {
        let c = Dictionary(grouping: s.strokes, by: \.type).mapValues(\.count)
        return StrokeType.allCases.map { "\($0.title): \(c[$0] ?? 0)" }.joined(separator: " · ")
    }

    func importVideo(_ item: PhotosPickerItem) {
        progress = 0
        let left = leftHanded
        Task {
            do {
                guard let m = try await item.loadTransferable(type: Movie.self) else {
                    throw NSError(domain: "tennis", code: 3)
                }
                let s = try await Task.detached(priority: .userInitiated) {
                    try await VideoImporter.analyse(url: m.url, leftHanded: left) { p in
                        Task { @MainActor in progress = p }
                    }
                }.value
                await MainActor.run {
                    progress = nil
                    store.add(s)
                    path = [s.id]
                }
            } catch {
                await MainActor.run {
                    progress = nil
                    self.error = "ویدیو باز یا تحلیل نشد."
                }
            }
        }
    }
}
