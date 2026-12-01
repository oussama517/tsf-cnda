import SwiftUI

enum TSFTheme {
    static let forest = Color(red: 0.035, green: 0.306, blue: 0.235)
    static let forestDark = Color(red: 0.018, green: 0.20, blue: 0.16)
    static let mint = Color(red: 0.89, green: 0.96, blue: 0.93)
    static let cream = Color(red: 0.985, green: 0.975, blue: 0.94)
    static let gold = Color(red: 0.74, green: 0.60, blue: 0.30)
    static let ink = Color(red: 0.10, green: 0.16, blue: 0.14)
    static let secondaryInk = Color(red: 0.36, green: 0.42, blue: 0.39)
    static let line = Color(red: 0.88, green: 0.90, blue: 0.88)
    static let danger = Color(red: 0.72, green: 0.16, blue: 0.18)
    static let warning = Color(red: 0.72, green: 0.43, blue: 0.08)

    static let pageGradient = LinearGradient(
        colors: [cream, .white, mint.opacity(0.7)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct PageBackground: View {
    var body: some View {
        TSFTheme.pageGradient
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                Circle()
                    .fill(TSFTheme.gold.opacity(0.07))
                    .frame(width: 260, height: 260)
                    .blur(radius: 2)
                    .offset(x: 90, y: -90)
            }
    }
}

struct TSFLogoView: View {
    var size: CGFloat = 84
    var showsWordmark = false
    var light = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                    .fill(light ? Color.white.opacity(0.14) : TSFTheme.forest)
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                            .stroke(light ? Color.white.opacity(0.3) : TSFTheme.gold.opacity(0.55), lineWidth: 1)
                    }

                Text("TSF")
                    .font(.system(size: size * 0.31, weight: .black, design: .serif))
                    .foregroundStyle(light ? .white : TSFTheme.cream)
                    .tracking(-1)

                Image(systemName: "cross.fill")
                    .font(.system(size: size * 0.15, weight: .bold))
                    .foregroundStyle(TSFTheme.gold)
                    .offset(x: size * 0.26, y: size * 0.26)
            }
            .frame(width: size, height: size)

            if showsWordmark {
                VStack(alignment: .leading, spacing: 1) {
                    Text("TSF")
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .foregroundStyle(light ? .white : TSFTheme.ink)
                    Text("Mobilité santé")
                        .font(.caption)
                        .foregroundStyle(light ? Color.white.opacity(0.72) : TSFTheme.secondaryInk)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("TSF, Mobilité santé")
    }
}

extension View {
    func tsfCard(padding: CGFloat = 20) -> some View {
        self
            .padding(padding)
            .background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(TSFTheme.line.opacity(0.75), lineWidth: 1)
            }
            .shadow(color: TSFTheme.forestDark.opacity(0.06), radius: 18, y: 8)
    }

    func dismissKeyboardOnTap() -> some View {
        onTapGesture {
            #if canImport(UIKit)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            #endif
        }
    }
}

