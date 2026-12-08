//
//  HistoryView.swift
//  foodcourt
//
//  Created by Shafa Tiara on 03/08/26.
//

import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct HistoryView: View {
    let store: HistoryStore
    let canStartAnalysis: Bool
    @Environment(\.uiScale) private var scale
    @Environment(AppRouter.self) private var router
    @Environment(\.modelContext) private var modelContext
    @Environment(Sidecar.self) private var sidecar
    @Query(sort: \AnalysisRecord.date, order: .reverse) private var records: [AnalysisRecord]

    // Session TERPISAH untuk melihat riwayat — tidak mengganggu analisis yang sedang berjalan.
    @State private var viewerSession = AnalysisSession()
    @State private var selectedFolder: String?
    @State private var isPreparing = false
    @State private var preparationMessage = "Preparing visualizations…"
    @State private var preparationError: String?

    var body: some View {
        Group {
            if selectedFolder != nil {
                HistoryDetailView(
                    jobId: viewerSession.jobId,
                    viewerSession: viewerSession,
                    http: sidecar.http,
                    onClose: { self.selectedFolder = nil }
                )
                .environment(router)
            } else {
                historyList
                    .disabled(isPreparing)
                    .overlay { if isPreparing { ProgressView(preparationMessage).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            }
        }
        .alert("Unable to open analysis", isPresented: Binding(get: { preparationError != nil }, set: { if !$0 { preparationError = nil } })) {
            Button("OK") { preparationError = nil }
        } message: { Text(preparationError ?? "") }
    }

    private var historyList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l * scale) {
                HistoryHeader(subtitle: "\(records.count) saved analyses.", canStartAnalysis: canStartAnalysis)

                if records.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: Space.m) {
                        ForEach(records) { rec in
                            HistoryRow(record: rec, store: store, onDelete: { remove(rec) })
                                .contentShape(Rectangle())
                                .onTapGesture { open(rec) }
                        }
                    }
                }
            }
            .spad(Space.xl, [.horizontal, .top])
            .padding(.bottom, Space.xl)
        }
    }

    private func open(_ rec: AnalysisRecord) {
        guard !isPreparing else { return }
        isPreparing = true
        preparationMessage = "Preparing visualizations…"
        Task { @MainActor in
            defer { isPreparing = false }
            await Task.yield()
            guard load(into: viewerSession, folder: rec.folder), var result = viewerSession.result else {
                preparationError = "The saved analysis files could not be read from this folder."
                return
            }
            do {
                let visuals = try await PreparedResultVisuals.prepare(
                    result, floorplanURL: viewerSession.usesScaledCanvas ? nil : viewerSession.floorPlanURL,
                    widthM: viewerSession.venueWidthM, heightM: viewerSession.venueHeightM)
                try? store.writePreparedVisuals(visuals, folder: rec.folder, onlyIfMissing: true)
                result.preparedVisuals = visuals
                viewerSession.result = result
                selectedFolder = rec.folder
            } catch { preparationError = error.localizedDescription }
        }
    }

    @discardableResult
    private func load(into s: AnalysisSession, folder: String) -> Bool {
        guard let loaded = store.load(folder: folder) else { return false }
        s.reset()
        s.venueName = loaded.venueName
        if let vt = VenueType(rawValue: loaded.venueType) { s.venueType = vt }
        s.widthM = loaded.widthM
        s.heightM = loaded.heightM
        s.usesScaledCanvas = loaded.usesScaledCanvas
        s.jobId = loaded.jobId
        s.floorPlanURL = loaded.floorPlanURL
        s.customZones = loaded.customZones
        s.floorBounds = loaded.floorBounds
        s.tableAnnotations = loaded.tables
        s.result = loaded.result
        s.trimStartSec = 0
        s.trimEndSec = loaded.durationSec
        s.overrideCameraCount = loaded.cameraCount
        s.historyFolder = folder      // edit zona di viewer ikut tersimpan
        s.historyStore = store
        return true
    }

    private func remove(_ rec: AnalysisRecord) {
        do {
            try store.delete(folder: rec.folder)
            modelContext.delete(rec)
            try modelContext.save()
        } catch { preparationError = error.localizedDescription }
    }

    private var emptyState: some View {
        VStack(spacing: Space.m) {
            Image(systemName: "clock.badge.questionmark")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No analyses yet").font(.headline)
            Text("Start from New Analysis. Results are saved here automatically.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .card()
    }
}

struct HistoryHeader: View {
    @Environment(AppRouter.self) private var router
    let subtitle: String?
    let canStartAnalysis: Bool

    var body: some View {
        HStack(alignment: .top, spacing: Space.s) {
            SectionHeader(title: "Analysis History", subtitle: subtitle)
            HistoryFolderSettingsButton()
            PrimaryButton(title: "New Analysis", systemImage: "plus", enabled: canStartAnalysis) {
                router.startNew()
            }
        }
    }
}

private struct HistoryFolderSettingsButton: View {
    @Environment(HistoryLibrary.self) private var history
    @Environment(AnalysisSession.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var showsSettings = false
    @State private var choosesFolder = false

    var body: some View {
        Button {
            showsSettings = true
        } label: {
            Image(systemName: "gearshape")
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.s + 2)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.s))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("History Settings")
        .disabled(session.isProcessing)
        .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Space.m) {
                Text("History folder").font(.headline)
                Text(history.selection?.store.directory.path ?? "No folder selected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("Choose Folder…", systemImage: "folder") {
                    showsSettings = false
                    choosesFolder = true
                }
            }
            .padding(Space.l)
            .frame(width: 340, alignment: .leading)
        }
        .fileImporter(isPresented: $choosesFolder, allowedContentTypes: [.folder]) { result in
            guard !session.isProcessing else { return }
            switch result {
            case .success(let url):
                router.open(.history)
                history.choose(url)
            case .failure(let error):
                history.errorMessage = error.localizedDescription
            }
        }
    }
}

private struct HistoryDetailView: View {
    let jobId: String?
    let viewerSession: AnalysisSession
    let http: HTTPClient
    let onClose: () -> Void

    @SceneStorage("history.showsTanyaDataPanel") private var showsChat = true
    @State private var localJobId: String?

    var body: some View {
        ResultsChatContainer(
            jobId: localJobId,
            http: http,
            isHistory: true,
            onClose: onClose,
            showsChat: Binding(get: { localJobId != nil && showsChat }, set: { showsChat = $0 })
        )
        .environment(viewerSession)
        .task(id: jobId) {
            localJobId = nil
            guard let jobId, !jobId.isEmpty else { return }
            let api = TanyaDataAPI(http: http)
            do {
                _ = try await api.updateContext(jobId: jobId, zones: viewerSession.customZones)
                guard !Task.isCancelled else { return }
                localJobId = jobId
            } catch {
                // A copied history folder has its results even when this Mac has no local chat job.
            }
        }
    }
}

struct LegacyChatUnavailable: View {
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Ask Data").font(.headline)
                    Text("Not available for this record")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.s))
                }
                .buttonStyle(.plain)
                .help("Close Ask Data")
            }
            .padding(Space.m)
            Divider()
            ContentUnavailableView(
                "Ask Data is unavailable",
                systemImage: "bubble.left.and.exclamationmark.bubble.right",
                description: Text("This old history entry has no jobId that can be safely mapped to the backend.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.regularMaterial)
    }
}

private struct HistoryRow: View {
    let record: AnalysisRecord
    let store: HistoryStore
    var onDelete: () -> Void
    @State private var thumb: NSImage? = nil

    var body: some View {
        HStack(spacing: Space.l) {
            Group {
                if let thumb {
                    Image(nsImage: thumb).resizable().scaledToFill()
                } else {
                    Theme.accentSoft.overlay(
                        Image(systemName: "chart.bar.doc.horizontal")
                            .font(.title2).foregroundStyle(Theme.accent)
                    )
                }
            }
            .frame(width: 104, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).strokeBorder(Theme.hairline))

            VStack(alignment: .leading, spacing: 4) {
                Text(record.venueName).font(.headline).lineLimit(1)
                Text("\(record.venueType) · \(record.dateText)")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: Space.l) {
                    stat("person.2", "\(record.totalVisitors) visitors")
                    stat("clock", record.avgDwellText)
                    stat("chart.line.uptrend.xyaxis", "peak \(record.peakOccupancy)")
                    stat("camera", "\(record.cameraCount) cameras")
                    stat("timer", timecode(record.durationSec))
                }
                .padding(.top, 2)
            }

            Spacer()

            Image(systemName: "chevron.right").font(.callout).foregroundStyle(.tertiary)
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash").foregroundStyle(.secondary).padding(6).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Remove from history")
        }
        .card(padding: Space.m)
        .task(id: record.folder) { thumb = await store.thumbnail(folder: record.folder) }
    }

    private func stat(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.caption2).foregroundStyle(.secondary)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}
