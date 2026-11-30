import SwiftUI
import Combine

// Manual outings are independent of photo assets. Zero and unknown are distinct.
struct BassOuting: Identifiable, Codable {
    var id = UUID()
    var date: Date
    var water: String
    var minutes: Int
    var catchCount: Int?
    var note: String
}

@MainActor
final class BassOutingStore: ObservableObject {
    @Published private(set) var outings: [BassOuting] = []
    @Published private(set) var storageError: String?
    private let key = "bassmap.outings.v1"

    init() {
        guard let data = UserDefaults.standard.data(forKey: key) else { return }
        do { outings = try JSONDecoder().decode([BassOuting].self, from: data) }
        catch { storageError = "저장된 조행을 읽을 수 없습니다. 원본은 유지됩니다." }
    }

    func save(_ outing: BassOuting) -> Bool {
        persist(([outing] + outings.filter { $0.id != outing.id }).sorted { $0.date > $1.date })
    }

    func remove(_ id: UUID) -> Bool { persist(outings.filter { $0.id != id }) }

    private func persist(_ next: [BassOuting]) -> Bool {
        guard storageError == nil else { return false }
        do {
            let data = try JSONEncoder().encode(next)
            UserDefaults.standard.set(data, forKey: key)
            outings = next
            return true
        } catch { return false }
    }
}

struct BassJournalView: View {
    @ObservedObject var library: PhotoLibraryService
    @ObservedObject var store: BassOutingStore
    @State private var segment = 0
    @State private var editor: BassEditorRoute?
    @State private var selected: FishingPhoto?
    @State private var search = ""

    private var photos: [FishingPhoto] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return library.photos }
        return library.photos.filter {
            ($0.creationDate?.formatted(date: .numeric, time: .omitted) ?? "").localizedCaseInsensitiveContains(query)
        }
    }
    private var outings: [BassOuting] {
        guard !search.isEmpty else { return store.outings }
        return store.outings.filter { $0.water.localizedCaseInsensitiveContains(search) || $0.note.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("기록 유형", selection: $segment) {
                    Text("사진").tag(0)
                    Text("출조").tag(1)
                }.pickerStyle(.segmented)
                if segment == 0 {
                    Section("GPS 사진 · \(photos.count)장") {
                        if photos.isEmpty { Text("표시할 GPS 사진이 없습니다.").foregroundStyle(.secondary) }
                        ForEach(photos) { photo in
                            Button { selected = photo } label: {
                                HStack(spacing: 12) {
                                    PhotoPinView(asset: photo.asset)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(photo.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "날짜 미확인")
                                            .foregroundStyle(.primary)
                                        Text(String(format: "%.4f, %.4f", photo.coordinate.latitude, photo.coordinate.longitude))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }.frame(minHeight: 44)
                            }.buttonStyle(.plain)
                        }
                    }
                } else {
                    Section("출조 · \(outings.count)회") {
                        if outings.isEmpty { Text("조과가 없는 날도 출조를 기록하세요.").foregroundStyle(.secondary) }
                        ForEach(outings) { outing in
                            Button { editor = BassEditorRoute(outing: outing) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(outing.water).font(.headline)
                                Text(outing.date.formatted(date: .abbreviated, time: .omitted))
                                    .font(.caption).foregroundStyle(.secondary)
                                HStack {
                                    Text("\(outing.minutes)분")
                                    Text(outing.catchCount.map { "\($0)마리" } ?? "조과 미확인")
                                }.font(.subheadline)
                                if !outing.note.isEmpty { Text(outing.note).font(.subheadline) }
                            }.padding(.vertical, 4).foregroundStyle(.primary)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if let error = store.storageError { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("조행")
            .searchable(text: $search, prompt: segment == 0 ? "촬영 날짜 검색" : "수역·메모 검색")
            .onChange(of: segment) { _, _ in search = "" }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editor = BassEditorRoute(outing: nil) } label: {
                        Image(systemName: "plus").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("출조 기록 추가")
                }
            }
            .sheet(item: $selected) { PhotoDetailView(photo: $0).presentationDetents([.medium, .large]) }
            .sheet(item: $editor) { route in BassOutingEditor(store: store, existing: route.outing) { segment = 1 } }
        }
    }
}

private struct BassEditorRoute: Identifiable {
    let id = UUID()
    let outing: BassOuting?
}

struct BassOutingEditor: View {
    @ObservedObject var store: BassOutingStore
    let existing: BassOuting?
    var onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var water = ""
    @State private var date = Date()
    @State private var minutes = 60
    @State private var known = true
    @State private var count = 0
    @State private var note = ""
    @State private var failed = false
    @State private var confirmingDelete = false

    init(store: BassOutingStore, existing: BassOuting?, onSaved: @escaping () -> Void) {
        self.store = store
        self.existing = existing
        self.onSaved = onSaved
        _water = State(initialValue: existing?.water ?? "")
        _date = State(initialValue: existing?.date ?? Date())
        _minutes = State(initialValue: existing?.minutes ?? 60)
        _known = State(initialValue: existing == nil || existing?.catchCount != nil)
        _count = State(initialValue: existing?.catchCount ?? 0)
        _note = State(initialValue: existing?.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("출조 정보") {
                    TextField("수역 이름", text: $water)
                    DatePicker("날짜", selection: $date, in: ...Date(), displayedComponents: .date)
                    Stepper("낚시 시간 \(minutes)분", value: $minutes, in: 15...1440, step: 15)
                }
                Section("조과") {
                    Toggle("조과 수를 알고 있음", isOn: $known)
                    if known { Stepper("\(count)마리", value: $count, in: 0...999) }
                    Text("0마리와 미확인은 서로 다르게 저장됩니다.").font(.caption)
                }
                Section("메모") { TextField("채비, 조건, 경험", text: $note, axis: .vertical).lineLimit(3...8) }
                if existing != nil { Section { Button("이 출조 삭제", role: .destructive) { confirmingDelete = true } } }
            }
            .navigationTitle(existing == nil ? "출조 추가" : "출조 수정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        let outing = BassOuting(id: existing?.id ?? UUID(), date: date, water: water.trimmingCharacters(in: .whitespacesAndNewlines), minutes: minutes, catchCount: known ? count : nil, note: note)
                        if store.save(outing) { onSaved(); dismiss() } else { failed = true }
                    }.disabled(water.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("변경 내용을 저장하지 못했습니다", isPresented: $failed) { Button("확인", role: .cancel) {} }
            .confirmationDialog("이 출조를 삭제할까요?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("삭제", role: .destructive) {
                    guard let existing else { return }
                    if store.remove(existing.id) { onSaved(); dismiss() } else { failed = true }
                }
                Button("취소", role: .cancel) {}
            }
        }
    }
}

struct BassAnalysisView: View {
    @ObservedObject var library: PhotoLibraryService
    @ObservedObject var store: BassOutingStore
    private var known: [BassOuting] { store.outings.filter { $0.catchCount != nil } }
    private var effort: Int { known.reduce(0) { $0 + $1.minutes } }
    private var catches: Int { known.reduce(0) { $0 + ($1.catchCount ?? 0) } }
    var body: some View {
        NavigationStack {
            List {
                Section("개인 기록") {
                    LabeledContent("GPS 사진", value: "\(library.photos.count)장")
                    LabeledContent("기록한 출조", value: "\(store.outings.count)회")
                    LabeledContent("조과 확인 출조", value: "\(known.count)회")
                    LabeledContent("확인된 조과", value: known.isEmpty ? "자료 없음" : "\(catches)마리")
                    LabeledContent("시간당 조과", value: effort > 0 ? String(format: "%.2f마리/시간", Double(catches) * 60 / Double(effort)) : "자료 부족")
                    Text("조과를 확인한 출조의 낚시 시간만 분모에 포함합니다. GPS 사진 수는 조과 수가 아닙니다.").font(.caption).foregroundStyle(.secondary)
                }
                Section("환경 데이터") {
                    LabeledContent("기상 관측", value: "미연동")
                    LabeledContent("수위", value: "미연동")
                    LabeledContent("활성도 추정", value: "검증 전")
                }
            }.navigationTitle("분석")
        }
    }
}

struct BassSettingsView: View {
    @ObservedObject var library: PhotoLibraryService
    @Binding var satelliteMode: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section("사진") {
                    LabeledContent("연동 앨범", value: "Bass")
                    LabeledContent("GPS 사진", value: "\(library.photos.count)장")
                    Button("앨범 새로고침") { Task { await library.loadBassAlbum() } }
                    Text("제한된 사진 접근에서는 앨범을 찾지 못할 수 있습니다. iOS 설정에서 접근 범위를 확인하세요.").font(.caption)
                }
                Section("지도") { Toggle("위성지도", isOn: $satelliteMode) }
                Section("데이터 및 개인정보") {
                    Text("개인 조행은 기기에 저장됩니다. 사진 원본은 사진 앱에서 관리합니다.")
                    Text("지도 서비스 및 iCloud 사진 로드에는 네트워크가 사용될 수 있습니다.")
                    Text("테스트 버전 0.2 · 자동 백업 미지원").foregroundStyle(.secondary)
                }
            }.navigationTitle("설정")
        }
    }
}
