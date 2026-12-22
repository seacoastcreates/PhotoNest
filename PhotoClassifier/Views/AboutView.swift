import SwiftUI

/// How PhotoNester works, what it does with photos, and the hidden nests.
struct AboutView: View {
    @EnvironmentObject private var engine: NestEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Privacy") {
                    row("lock.shield", "On-device only",
                        "Photos are analyzed on this \(Device.name). PhotoNester has no servers and sends nothing anywhere.")
                    row("hand.raised", "Your library is safe",
                        "PhotoNester never deletes, moves or edits photos. Saving a nest only adds an album.")
                }

                Section("How nesting works") {
                    row("sparkles", "Groups form on their own",
                        "Photos that look alike in subject or setting are drawn together. The number of nests comes from your library, not a setting.")
                    row("tag", "Names are a starting point",
                        "Each nest is named from what its photos show. Tap a name to change it. Your names are kept.")
                    row("arrow.clockwise", "Nests grow with your library",
                        "New photos join the nests they fit when you open the app. Enough new photos of something else start a new nest.")
                }

                if !engine.hiddenNests.isEmpty {
                    Section("Hidden nests") {
                        ForEach(engine.hiddenNests) { nest in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(nest.title)
                                    Text(NestFormat.photos(nest.photoCount))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Show") { engine.setHidden(false, for: nest.id) }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }

                Section {
                    LabeledContent("Photos analyzed", value: engine.scannedCount.formatted())
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .navigationTitle("About PhotoNester")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(AppTheme.primaryAccent)
        }
        .padding(.vertical, 2)
    }
}
