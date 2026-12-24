import SwiftUI
import Photos
import PhotosUI

/// The nests, plus whatever the engine is doing right now.
struct HomeView: View {
    @EnvironmentObject private var engine: NestEngine
    @State private var showingAbout = false
    @State private var confirmingRebuild = false
    @State private var showingScope = false

    private let columns = Device.cardColumns

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if engine.snapshot.nests.isEmpty {
                        LogoHeader(tagline: "Organize memories into smart nests with a single tap.")
                            .glassCardStyle()
                    }

                    StatusCard()

                    if engine.authorization == .limited {
                        LimitedAccessNote()
                    }

                    if !engine.visibleNests.isEmpty {
                        Text(summary)
                            .font(AppTheme.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .padding(.horizontal, 4)

                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(engine.visibleNests) { nest in
                                NavigationLink(value: nest.id) {
                                    NestCard(nest: nest)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !engine.snapshot.looseAssetIDs.isEmpty && !engine.snapshot.nests.isEmpty {
                        NavigationLink {
                            LoosePhotosView()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Loose photos").font(AppTheme.headline)
                                    Text("\(NestFormat.photos(engine.snapshot.looseAssetIDs.count)) that didn't fit a nest yet")
                                        .font(AppTheme.caption)
                                        .foregroundStyle(AppTheme.secondaryText)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            .glassCardStyle()
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .nestBackground()
            .foregroundStyle(.white)
            .navigationTitle(engine.snapshot.nests.isEmpty ? "" : "Nests")
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationDestination(for: Nest.ID.self) { id in
                NestDetailView(nestID: id)
            }
            .toolbar {
                if !engine.snapshot.nests.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Image("Logo")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 32)
                            .accessibilityHidden(true)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Check for New Photos", systemImage: "arrow.clockwise") { engine.start() }
                            .disabled(engine.isBusy)
                        Button("Rebuild All Nests…", systemImage: "arrow.triangle.2.circlepath") { confirmingRebuild = true }
                            .disabled(engine.isBusy || engine.snapshot.nests.isEmpty)
                        Button("Photos to Include…", systemImage: "calendar") { showingScope = true }
                            .disabled(engine.isBusy)
                        Divider()
                        Button("About & Privacy", systemImage: "info.circle") { showingAbout = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More")
                }
            }
            .refreshable {
                engine.start()
            }
            .sheet(isPresented: $showingAbout) { AboutView() }
            .sheet(isPresented: $showingScope) { ScopeSheet() }
            .confirmationDialog("Rebuild all nests?", isPresented: $confirmingRebuild, titleVisibility: .visible) {
                Button("Rebuild") { engine.rebuild() }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("PhotoNester will regroup every photo from scratch. Names you typed and albums you saved are kept where a nest still matches. Merges and removed photos may not be.")
            }
            .alert("Something went wrong", isPresented: errorBinding) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(engine.errorMessage ?? "")
            }
        }
    }

    private var summary: String {
        let nests = engine.visibleNests.count
        let base = "\(nests) \(nests == 1 ? "nest" : "nests") · \(NestFormat.photos(engine.nestedPhotoCount))"
        return engine.scope.usesDateRange ? "\(base) · \(engine.scope.summary)" : base
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { engine.errorMessage != nil }, set: { if !$0 { engine.errorMessage = nil } })
    }
}

/// Shows the one thing the user most needs to know or do right now.
private struct StatusCard: View {
    @EnvironmentObject private var engine: NestEngine

    var body: some View {
        switch engine.phase {
        case let .scanning(done, total):
            VStack(alignment: .leading, spacing: 14) {
                Text("Looking through your photos")
                    .font(AppTheme.headline)
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .tint(AppTheme.primaryAccent)
                HStack {
                    Text("\(done.formatted()) of \(total.formatted())")
                    Spacer()
                    if let remaining = engine.secondsRemaining {
                        Text(NestFormat.duration(remaining))
                    }
                }
                .font(AppTheme.caption)
                .foregroundStyle(AppTheme.secondaryText)
                .monospacedDigit()

                Text("Keep PhotoNester open while it works. You can stop any time: progress is saved.")
                    .font(AppTheme.caption)
                    .foregroundStyle(AppTheme.secondaryText)

                HStack(spacing: 12) {
                    Button("Pause") { engine.pause() }
                        .buttonStyle(SecondaryButtonStyle())
                    if engine.snapshot.nests.isEmpty && done >= 200 {
                        Button("Nest These Now") { engine.nestWhatIsScanned() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
            .glassCardStyle()

        case .nesting:
            HStack(spacing: 14) {
                ProgressView().tint(.white)
                Text("Finding your nests…").font(AppTheme.headline)
            }
            .glassCardStyle()

        case .checking, .idle:
            if engine.snapshot.nests.isEmpty && engine.phase == .idle {
                VStack(alignment: .leading, spacing: 14) {
                    if engine.sawEmptyLibrary {
                        Text("No photos to look at")
                            .font(AppTheme.title)
                        Text(engine.authorization == .limited
                             ? "PhotoNester is only allowed to see photos you select, and none are selected. Allow full access to nest your whole library."
                             : engine.scope.usesDateRange
                                ? "There are no photos between those dates. Pick different dates or include all photos."
                                : "Your photo library is empty. Take or import some photos and check again.")
                            .font(AppTheme.body)
                            .foregroundStyle(AppTheme.secondaryText)
                        if engine.authorization == .limited {
                            Button("Allow Full Access in Settings") { PhotoAccess.openSettings() }
                                .buttonStyle(PrimaryButtonStyle())
                            Button("Select Photos") { PhotoAccess.selectPhotos() }
                                .buttonStyle(SecondaryButtonStyle())
                        } else {
                            if engine.scope.usesDateRange {
                                ScopeControls(scope: Binding(get: { engine.scope }, set: { engine.setScope($0) }))
                            }
                            Button("Check Again") { engine.start() }
                                .buttonStyle(PrimaryButtonStyle())
                        }
                    } else if engine.hasUnfinishedScan {
                        Text("Scan paused")
                            .font(AppTheme.title)
                        Text("\(engine.scannedCount.formatted()) of \(engine.libraryCount.formatted()) photos looked at so far.")
                            .font(AppTheme.body)
                            .foregroundStyle(AppTheme.secondaryText)
                        Button("Continue") { engine.start() }
                            .buttonStyle(PrimaryButtonStyle())
                        if engine.scannedCount >= 50 {
                            Button("Nest What's Been Scanned") {
                                engine.start()
                                engine.nestWhatIsScanned()
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        }
                    } else if engine.scannedCount > 0 && !engine.snapshot.looseAssetIDs.isEmpty {
                        Text("No nests yet")
                            .font(AppTheme.title)
                        Text("These photos don't have enough in common to group. Add more photos and check again.")
                            .font(AppTheme.body)
                            .foregroundStyle(AppTheme.secondaryText)
                        Button("Check Again") { engine.start() }
                            .buttonStyle(PrimaryButtonStyle())
                    } else {
                        Text("Build your nests")
                            .font(AppTheme.title)
                        Text("PhotoNester looks through your library, groups photos that belong together and names each group. It decides how many nests there are. Nothing in your library changes.")
                            .font(AppTheme.body)
                            .foregroundStyle(AppTheme.secondaryText)
                        ScopeControls(scope: Binding(get: { engine.scope }, set: { engine.setScope($0) }))
                        Text("\(NestFormat.photos(engine.photoCount(in: engine.scope))) to look through")
                            .font(AppTheme.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                        Button("Build My Nests") { engine.start() }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                }
                .glassCardStyle()
            }
        }
    }
}

/// The two ways out of limited photo access.
enum PhotoAccess {
    @MainActor static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    @MainActor static func selectPhotos() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.keyWindow?.rootViewController else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: root)
    }
}

private struct LimitedAccessNote: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "photo.badge.checkmark")
                .foregroundStyle(AppTheme.primaryAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("PhotoNester can only see the photos you selected.")
                    .font(AppTheme.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                HStack(spacing: 20) {
                    Button("Allow Full Access") { PhotoAccess.openSettings() }
                    Button("Select More Photos") { PhotoAccess.selectPhotos() }
                }
                .font(AppTheme.caption.weight(.semibold))
            }
        }
        .glassCardStyle()
    }
}

/// One nest in the grid: cover photo, name, size.
struct NestCard: View {
    let nest: Nest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ThumbnailView(assetID: nest.coverAssetID ?? nest.assetIDs.first, side: Device.isPad ? 320 : 240)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if nest.albumIdentifier != nil {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, AppTheme.primaryAccent)
                            .padding(8)
                            .accessibilityLabel("Saved to Photos")
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(nest.title)
                    .font(AppTheme.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(NestFormat.photos(nest.photoCount))
                    .font(AppTheme.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            .padding(.horizontal, 2)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Photos that were scanned but did not join a nest.
struct LoosePhotosView: View {
    @EnvironmentObject private var engine: NestEngine
    private let columns = Device.photoColumns

    var body: some View {
        ScrollView {
            Text("These didn't have enough company to form a nest. As your library grows, PhotoNester checks them again.")
                .font(AppTheme.caption)
                .foregroundStyle(AppTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(engine.snapshot.looseAssetIDs, id: \.self) { id in
                    ThumbnailView(assetID: id, side: Device.isPad ? 230 : 140)
                        .aspectRatio(1, contentMode: .fit)
                }
            }
        }
        .nestBackground()
        .foregroundStyle(.white)
        .navigationTitle("Loose Photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}
