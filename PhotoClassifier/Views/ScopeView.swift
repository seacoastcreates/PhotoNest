import SwiftUI

/// The choice between nesting every photo and nesting a date range.
struct ScopeControls: View {
    @Binding var scope: PhotoScope

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Photos to include", selection: $scope.usesDateRange) {
                Text("All Photos").tag(false)
                Text("Date Range").tag(true)
            }
            .pickerStyle(.segmented)

            if scope.usesDateRange {
                DatePicker("From", selection: $scope.start, in: ...scope.end, displayedComponents: .date)
                DatePicker("To", selection: $scope.end, in: scope.start...Date(), displayedComponents: .date)
            }
        }
        .font(AppTheme.body)
        .tint(AppTheme.primaryAccent)
        .environment(\.colorScheme, .dark)
    }
}

/// Changes which photos are nested after nests already exist.
struct ScopeSheet: View {
    @EnvironmentObject private var engine: NestEngine
    @Environment(\.dismiss) private var dismiss
    @State private var draft = PhotoScope.everything

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                ScopeControls(scope: $draft)
                    .glassCardStyle()
                Text("\(NestFormat.photos(engine.photoCount(in: draft))) to nest. Changing this regroups your nests. Names you typed and albums you saved are kept where a nest still matches.")
                    .font(AppTheme.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer()
            }
            .padding(20)
            .nestBackground()
            .foregroundStyle(.white)
            .navigationTitle("Photos to Include")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        engine.setScope(draft)
                        dismiss()
                    }
                    .disabled(draft == engine.scope)
                }
            }
            .onAppear { draft = engine.scope }
        }
        .presentationDetents([.medium])
    }
}
