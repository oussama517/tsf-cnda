import SwiftUI

struct ScreenIntro: View {
    let eyebrow: String?
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let eyebrow {
                Text(eyebrow.uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(1.2)
                    .foregroundStyle(TSFTheme.gold)
            }
            Text(title)
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .foregroundStyle(TSFTheme.ink)
            Text(subtitle)
                .font(.body)
                .foregroundStyle(TSFTheme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FormField<Content: View>: View {
    let title: String
    let required: Bool
    let error: String?
    @ViewBuilder let content: Content

    init(_ title: String, required: Bool = true, error: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.required = required
        self.error = error
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TSFTheme.ink)
                if required {
                    Text("*")
                        .foregroundStyle(TSFTheme.danger)
                        .accessibilityLabel("obligatoire")
                }
            }

            content
                .font(.body)
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(error == nil ? TSFTheme.line : TSFTheme.danger, lineWidth: error == nil ? 1 : 1.5)
                }

            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(TSFTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: error)
    }
}

struct PasswordFormField<Field: Hashable>: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    let error: String?
    let field: Field
    let focus: FocusState<Field?>.Binding
    var submitLabel: SubmitLabel = .next
    var onSubmit: () -> Void = {}
    @State private var isVisible = false

    var body: some View {
        FormField(title, error: error) {
            HStack(spacing: 8) {
                Group {
                    if isVisible {
                        TextField(placeholder, text: $text)
                    } else {
                        SecureField(placeholder, text: $text)
                    }
                }
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused(focus, equals: field)
                .submitLabel(submitLabel)
                .onSubmit(onSubmit)

                Button {
                    isVisible.toggle()
                } label: {
                    Image(systemName: isVisible ? "eye.slash.fill" : "eye.fill")
                        .foregroundStyle(TSFTheme.secondaryInk)
                        .frame(width: 36, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isVisible ? "Masquer le mot de passe" : "Afficher le mot de passe")
            }
        }
    }
}

struct PrimaryButton: View {
    let title: String
    var state: AsyncActionState = .idle
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if state.isLoading {
                    ProgressView()
                        .tint(.white)
                } else if case .success = state {
                    Image(systemName: "checkmark.circle.fill")
                }
                Text(label)
                    .fontWeight(.bold)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 54)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(disabled ? TSFTheme.secondaryInk.opacity(0.35) : TSFTheme.forest,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: disabled ? .clear : TSFTheme.forest.opacity(0.18), radius: 12, y: 6)
        .disabled(disabled || state.isLoading)
        .accessibilityValue(state.isLoading ? "Chargement" : "")
    }

    private var label: String {
        if state.isLoading { "Veuillez patienter…" } else { title }
    }
}

struct SecondaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .font(.body.weight(.bold))
            .foregroundStyle(TSFTheme.forest)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(TSFTheme.forest.opacity(0.35), lineWidth: 1)
            }
    }
}

struct FeedbackBanner: View {
    enum Kind { case success, error, info }
    let message: String
    let kind: Kind

    var body: some View {
        Label(message, systemImage: icon)
            .font(.subheadline)
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch kind {
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }

    private var foreground: Color {
        switch kind {
        case .success, .info: TSFTheme.forestDark
        case .error: TSFTheme.danger
        }
    }

    private var background: Color {
        switch kind {
        case .success: TSFTheme.mint
        case .info: TSFTheme.gold.opacity(0.13)
        case .error: TSFTheme.danger.opacity(0.08)
        }
    }
}

struct KeyboardDoneToolbar: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Terminé") {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            .fontWeight(.semibold)
        }
    }
}

