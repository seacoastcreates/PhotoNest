import SwiftUI
import Photos

/// One nest: its photos, its name, and the actions that apply to it.
struct NestDetailView: View {
    let nestID: Nest.ID

    @EnvironmentObject private var engine: NestEngine
    @Environment(\.dismiss) private var dismiss

    @State private var renaming = false
    @State private var draftTitle = ""
    @State private var choosingMergeTarget = false
    @State private var viewerSelection: PhotoSelection?
    @State private var isSaving = false
    @State private var isSaved = false
    @State private var saveError: String?

    private let columns = [GridItem(.adaptive(minimum: 100, maximum: 160), spacing: 3)]

    var body: some View {
        Group {
            if let nest = engine.nest(withID: nestID) {
                content(for: nest)
            } else {
                // The nest was merged away or emptied while this screen was open.
                Color.clear.onAppear { dismiss() }
            }
        }
        .nestBackground()
        .foregroundStyle(.white)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
    }

    private func content(for nest: Nest) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(for: nest)
                    .padding(.horizontal, 20)

                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(nest.assetIDs, id: \.self) { id in
                        Button {
                            viewerSelection = PhotoSelection(assetID: id)
                        } label: {
                            ThumbnailView(assetID: id, side: 140)
                                .aspectRatio(1, contentMode: .fit)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Photo")
                        .contextMenu {
                            Button("Use as Cover", systemImage: "rectangle.portrait.on.rectangle.portrait") {
                                engine.setCover(id, for: nestID)
                            }
                            Button("Remove from Nest", systemImage: "minus.circle", role: .destructive) {
                                engine.remove([id], from: nestID)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 32)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") { beginRename(nest) }
                    Button("Merge into Another Nest…", systemImage: "arrow.triangle.merge") { choosingMergeTarget = true }
                        .disabled(engine.visibleNests.count < 2)
                    Button("Hide Nest", systemImage: "eye.slash") {
                        engine.setHidden(true, for: nestID)
                        dismiss()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(AppTheme.primaryAccent)
                }
                .accessibilityLabel("Nest actions")
                .disabled(!engine.canEdit)
            }
        }
        .alert("Rename Nest", isPresented: $renaming) {
            TextField("Name", text: $draftTitle)
            Button("Save") { engine.rename(nestID, to: draftTitle) ; isSaved = false }
            Button("Cancel", role: .cancel) { }
        }
        .alert("Couldn't save to Photos", isPresented: saveErrorBinding) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(saveError ?? "")
        }
        .sheet(isPresented: $choosingMergeTarget) {
            MergeTargetPicker(source: nest) { target in
                engine.merge(nestID, into: target)
            }
        }
        .fullScreenCover(item: $viewerSelection) { selection in
            PhotoViewer(assetIDs: nest.assetIDs, startingAt: selection.assetID)
        }
        .task(id: nest) { isSaved = engine.isSavedAndCurrent(nest) }
    }

    private func header(for nest: Nest) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { beginRename(nest) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(nest.title)
                        .font(AppTheme.largeTitle)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "pencil")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
            .buttonStyle(.plain)
            .disabled(!engine.canEdit)
            .accessibilityLabel("\(nest.title). Rename")

            Text([NestFormat.photos(nest.photoCount), NestFormat.dateRange(nest.startDate, nest.endDate)]
                .compactMap { $0 }.joined(separator: " · "))
                .font(AppTheme.caption)
                .foregroundStyle(AppTheme.secondaryText)

            // Other names that fit, one tap away, until the user has chosen their own.
            let alternatives = nest.suggestions.filter { $0 != nest.title }
            if !nest.hasCustomTitle && !alternatives.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text("Or call it")
                            .font(AppTheme.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                        ForEach(alternatives.prefix(4), id: \.self) { name in
                            Button(name) {
                                engine.rename(nestID, to: name)
                                isSaved = false
                            }
                            .font(AppTheme.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(AppTheme.surfaceBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(AppTheme.hairline))
                            .buttonStyle(.plain)
                        }
                    }
                }
                .disabled(!engine.canEdit)
            }

            Button {
                save()
            } label: {
                HStack(spacing: 8) {
                    if isSaving {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: isSaved ? "checkmark" : "square.and.arrow.down")
                    }
                    Text(saveLabel(for: nest))
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isSaving || isSaved)

            Text(isSaved
                 ? "This nest is an album in the Photos app."
                 : "Adds an album named “\(nest.title)” to the Photos app. Your photos stay where they are.")
                .font(AppTheme.caption)
                .foregroundStyle(AppTheme.secondaryText)
        }
    }

    private func saveLabel(for nest: Nest) -> String {
        if isSaved { return "Saved to Photos" }
        return nest.albumIdentifier == nil ? "Save to Photos" : "Update Album in Photos"
    }

    private var saveErrorBinding: Binding<Bool> {
        Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
    }

    private func beginRename(_ nest: Nest) {
        draftTitle = nest.title
        renaming = true
    }

    private func save() {
        isSaving = true
        Task {
            do {
                try await engine.saveToPhotos(nestID)
                isSaved = true
            } catch {
                saveError = error.localizedDescription
            }
            isSaving = false
        }
    }
}

private struct PhotoSelection: Identifiable {
    let assetID: String
    var id: String { assetID }
}

/// Pick the nest that should absorb this one.
private struct MergeTargetPicker: View {
    let source: Nest
    let onPick: (Nest.ID) -> Void

    @EnvironmentObject private var engine: NestEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(engine.visibleNests.filter { $0.id != source.id }) { nest in
                Button {
                    onPick(nest.id)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        ThumbnailView(assetID: nest.coverAssetID ?? nest.assetIDs.first, side: 56)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(nest.title).font(AppTheme.headline)
                            Text(NestFormat.photos(nest.photoCount))
                                .font(AppTheme.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .foregroundStyle(.primary)
            }
            .navigationTitle("Merge “\(source.title)” into")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Full-screen, swipeable look at a nest's photos.
struct PhotoViewer: View {
    let assetIDs: [String]
    @State private var current: String
    @Environment(\.dismiss) private var dismiss

    init(assetIDs: [String], startingAt assetID: String) {
        self.assetIDs = assetIDs
        _current = State(initialValue: assetID)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(assetIDs, id: \.self) { id in
                    FullPhoto(assetID: id).tag(id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .padding(12)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .foregroundStyle(.white)
            .padding()
            .accessibilityLabel("Close")
        }
        .preferredColorScheme(.dark)
    }
}

private struct FullPhoto: View {
    let assetID: String
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .task(id: assetID) {
                let size = CGSize(width: proxy.size.width * displayScale, height: proxy.size.height * displayScale)
                PhotoLibrary.requestImage(for: assetID, pixelSize: size, contentMode: .aspectFit) { image = $0 }
            }
        }
    }
}
