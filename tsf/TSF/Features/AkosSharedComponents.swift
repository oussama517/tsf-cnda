import SwiftUI

struct TSFListActionBar: View {
    @Binding var query: String
    var placeholder = "Rechercher…"
    var createTitle: String? = nil
    var showsScan = false
    var onCreate: (() -> Void)? = nil
    var onScan: (() -> Void)? = nil
    var onOptions: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            if let onCreate {
                Button(action: onCreate) {
                    if let createTitle {
                        Label(createTitle, systemImage: "plus")
                            .font(.caption.bold())
                            .padding(.horizontal, 5)
                    } else {
                        Image(systemName: "plus").font(.headline.bold())
                    }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(createTitle == nil ? .circle : .roundedRectangle(radius: 12))
                .tint(TSFTheme.forest)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel(createTitle ?? "Ajouter")
            }

            if showsScan, let onScan {
                Button("Scan", systemImage: "viewfinder", action: onScan)
                    .buttonStyle(.borderedProminent)
                    .tint(TSFTheme.mint)
                    .foregroundStyle(TSFTheme.forestDark)
                    .frame(minHeight: 44)
            }

            GuideSearchField(placeholder: placeholder, query: $query)

            Button(action: { onOptions?() }) {
                Image(systemName: "ellipsis.vertical")
                    .frame(width: 42, height: 42)
            }
            .buttonStyle(.bordered)
            .tint(TSFTheme.forest)
            .accessibilityLabel("Options de la liste")
        }
    }
}

struct TSFOutlinedField<Content: View>: View {
    let label: String
    var required = false
    @ViewBuilder let content: Content

    init(_ label: String, required: Bool = false, @ViewBuilder content: () -> Content) {
        self.label = label
        self.required = required
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label + (required ? " *" : ""))
                .font(.caption.weight(.semibold))
                .foregroundStyle(required ? TSFTheme.danger : TSFTheme.secondaryInk)
            content
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(.white, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 13).stroke(TSFTheme.line) }
    }
}

struct TSFModuleEmptyState: View {
    let title: String
    let message: String
    var icon = "tray"
    var retryTitle: String? = nil
    var onRetry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 13) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundStyle(TSFTheme.forest)
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(TSFTheme.secondaryInk)
                .multilineTextAlignment(.center)
            if let retryTitle, let onRetry {
                Button(retryTitle, action: onRetry)
                    .buttonStyle(.bordered)
                    .tint(TSFTheme.forest)
            }
        }
        .frame(maxWidth: .infinity)
        .tsfCard()
    }
}

struct TSFStickyActionBar: View {
    let primaryTitle: String
    var primaryEnabled = true
    var secondaryTitle: String? = nil
    let onPrimary: () -> Void
    var onSecondary: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            if let secondaryTitle, let onSecondary {
                Button(secondaryTitle, action: onSecondary)
                    .buttonStyle(.bordered)
                    .tint(TSFTheme.forest)
            }
            Button(primaryTitle, action: onPrimary)
                .buttonStyle(.borderedProminent)
                .tint(TSFTheme.forest)
                .disabled(!primaryEnabled)
                .frame(maxWidth: .infinity)
        }
        .padding(14)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }
}

extension Int {
    var tsfCurrency: String {
        (Double(self) / 100).formatted(.currency(code: "EUR").locale(Locale(identifier: "fr_FR")))
    }
}
