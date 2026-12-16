import SwiftUI

enum ColorTheme: String, CaseIterable, Identifiable {
    case blue, purple, green, orange, rose, graphite

    var id: Self { self }
    var title: String { rawValue.capitalized }

    func accent(dark: Bool) -> NSColor {
        let pair: (light: UInt32, dark: UInt32) = switch self {
        case .blue: (0x255ca8, 0x8abaff)
        case .purple: (0x60518c, 0xb9a9e5)
        case .green: (0x276447, 0x91cfaa)
        case .orange: (0x984820, 0xffae78)
        case .rose: (0x993c62, 0xf2a4c4)
        case .graphite: (0x505050, 0xc5c5c5)
        }
        let rgb = dark ? pair.dark : pair.light
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    var color: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            accent(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        })
    }
}

struct AppearanceSettings: View {
    @Binding var theme: ColorTheme

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Color theme", selection: $theme) {
                    ForEach(ColorTheme.allCases) { option in
                        Label {
                            Text(option.title)
                        } icon: {
                            Circle().fill(option.color).frame(width: 12, height: 12)
                        }
                        .tag(option)
                    }
                }
                .pickerStyle(.radioGroup)
            }
        }
        .formStyle(.grouped)
        .tint(theme.color)
        .frame(width: 340, height: 275)
    }
}
