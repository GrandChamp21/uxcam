import SwiftUI
import AVFoundation

@main
struct UXCamApp: App {
    var body: some Scene { WindowGroup { ContentView().preferredColorScheme(.dark) } }
}

// Palette from the calculator
extension Color {
    static let navy = Color(red: 0.07, green: 0.075, blue: 0.29)
    static let panel = Color(red: 0.10, green: 0.11, blue: 0.36)
    static let edge = Color(red: 0.18, green: 0.19, blue: 0.50)
    static let gold = Color(red: 1.0, green: 0.85, blue: 0.29)
    static func suit(_ s: Int) -> [Color] {
        switch s {
        case 1: return [Color(red: 0.89, green: 0.22, blue: 0.24), Color(red: 0.60, green: 0.06, blue: 0.09)]
        case 2: return [Color(red: 0.24, green: 0.40, blue: 0.86), Color(red: 0.11, green: 0.23, blue: 0.61)]
        case 3: return [Color(red: 0.13, green: 0.63, blue: 0.31), Color(red: 0.04, green: 0.42, blue: 0.17)]
        default: return [Color(white: 0.23), Color(white: 0.06)]
        }
    }
}

struct ContentView: View {
    @StateObject private var cam = CameraModel()
    @AppStorage("total") private var total = 3
    @AppStorage("bet") private var bet = 0.25
    @AppStorage("autoMult") private var autoMult = true
    @State private var editing: Int?

    private var ranked: [Engine.Hold] { Engine.ranked(cam.holds, total: total) }

    var body: some View {
        ZStack {
            CameraPreview(session: cam.session).ignoresSafeArea()
            VStack(spacing: 10) {
                resultPanel
                Spacer()
                controls
            }
            .padding(12)
            if cam.cameraDenied {
                Text("Camera access is off. Turn it on in Settings → UX Deuces Cam.")
                    .padding().background(Color.panel).clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .onAppear { cam.start(); UIApplication.shared.isIdleTimerDisabled = true }
        .onChange(of: cam.detectedTotal) { t in
            if autoMult, let t, Engine.totals.contains(t) { total = t }
        }
        .sheet(item: Binding(get: { editing.map { EditSlot(id: $0) } }, set: { editing = $0?.id })) { slot in
            CardPicker(current: cam.cards[slot.id], taken: Set(cam.cards.compactMap { $0 })) { code in
                cam.setCard(slot.id, to: code); editing = nil
            }
            .presentationDetents([.medium])
        }
    }

    // MARK: top: the hand and the hold
    private var resultPanel: some View {
        let best = ranked.first
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(0..<5, id: \.self) { i in
                    CardChip(code: cam.cards[i], held: best.map { $0.mask >> i & 1 == 1 } ?? false, dim: best != nil && (best!.mask != 0) && (best!.mask >> i & 1 == 0))
                        .onTapGesture { editing = i }
                }
            }
            if let best {
                Text(holdName(best.mask)).font(.system(size: 22, weight: .heavy)).textCase(.uppercase).minimumScaleFactor(0.6).lineLimit(2)
                HStack(spacing: 18) {
                    stat(money(best.value(total: total) * bet), "Expected value", gold: true)
                    stat(money(Double(total) * best.pay * bet), "Win this deal")
                    stat(money(3 * best.worth * bet), "Next multipliers")
                }
                if ranked.count > 1 {
                    let nb = ranked[1]
                    Text("Next best: \(holdName(nb.mask).replacingOccurrences(of: "Hold ", with: "")) · −\(money((best.value(total: total) - nb.value(total: total)) * bet))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
            } else if cam.analyzing {
                HStack { ProgressView(); Text("Working out the hold…") }
            } else {
                Text(cam.cards.contains(where: { $0 != nil }) ? "Tap a card to fix it" : cam.status).font(.headline)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel.opacity(0.92))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.edge))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: bottom: multiplier total, bet, freeze
    private var controls: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Multiplier total").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Toggle("Auto-read", isOn: $autoMult).toggleStyle(.button).font(.caption).tint(.gold)
                if let d = cam.detectedTotal { Text("saw \(d)×").font(.caption).foregroundStyle(.secondary) }
            }
            HStack(spacing: 14) {
                stepButton("minus") { step(-1) }
                Text("\(total)×").font(.system(size: 34, weight: .heavy)).monospacedDigit().frame(minWidth: 90)
                stepButton("plus") { step(1) }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Bet per hand").font(.caption).foregroundStyle(.secondary)
                    TextField("0.25", value: $bet, format: .number.precision(.fractionLength(2)))
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80)
                        .padding(6).background(Color.navy).clipShape(RoundedRectangle(cornerRadius: 6))
                    Text("Wager \(money(bet * 6))").font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                Button(cam.frozen ? "Resume reading" : "Freeze") { cam.frozen.toggle() }
                    .buttonStyle(.bordered).tint(cam.frozen ? .gold : .white)
                Button("New hand") { cam.newHand() }.buttonStyle(.borderedProminent).tint(.gold).foregroundStyle(.black)
                Spacer()
                Button("Reset 3×") { total = 3 }.buttonStyle(.bordered).tint(.white)
            }
        }
        .padding(12)
        .background(Color.panel.opacity(0.92))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.edge))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func step(_ d: Int) {
        guard let i = Engine.totals.firstIndex(of: total) else { total = 3; return }
        let j = min(max(i + d, 0), Engine.totals.count - 1)
        total = Engine.totals[j]; autoMult = false
    }

    private func stepButton(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.title2.bold()).frame(width: 52, height: 44) }
            .buttonStyle(.bordered).tint(.white)
    }

    private func stat(_ v: String, _ label: String, gold: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(v).font(.system(size: 20, weight: .bold)).monospacedDigit().foregroundStyle(gold ? Color.gold : .white)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func holdName(_ mask: Int) -> String {
        let held = (0..<5).filter { mask >> $0 & 1 == 1 }.compactMap { cam.cards[$0] }.map(Engine.label)
        if held.isEmpty { return "Hold nothing, draw five" }
        return (held.count == 5 ? "Hold all: " : "Hold ") + held.joined(separator: " ")
    }

    private func money(_ v: Double) -> String { String(format: "$%.2f", v) }
}

struct EditSlot: Identifiable { let id: Int }

struct CardChip: View {
    let code: Int?
    let held: Bool
    let dim: Bool
    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .topLeading) {
                if let code {
                    LinearGradient(colors: Color.suit(code & 3), startPoint: .top, endPoint: .bottom)
                    Text(Engine.label(code)).font(.system(size: 13, weight: .bold)).padding(4)
                    Text(Engine.ranks[code >> 2]).font(.system(size: 30, weight: .heavy))
                        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, 10)
                } else {
                    RoundedRectangle(cornerRadius: 7).stroke(Color.edge, lineWidth: 2)
                    Text("?").font(.title2).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .aspectRatio(5 / 6.4, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(held ? Color.gold : .clear, lineWidth: 3))
            .opacity(dim ? 0.35 : 1)
            Text(held ? "HELD" : " ").font(.system(size: 10, weight: .heavy)).foregroundStyle(.black)
                .padding(.horizontal, 6).background(held ? Color.gold : .clear).clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .frame(maxWidth: .infinity)
    }
}

/// Grid to correct a misread card: 2 on the left up to A, one row per suit.
struct CardPicker: View {
    let current: Int?
    let taken: Set<Int>
    let pick: (Int?) -> Void
    var body: some View {
        VStack(spacing: 6) {
            Text("Choose the right card").font(.headline).padding(.top)
            ForEach(0..<4, id: \.self) { s in
                HStack(spacing: 3) {
                    ForEach(0..<13, id: \.self) { r in
                        let c = r * 4 + s
                        Button { pick(c) } label: {
                            VStack(spacing: 0) { Text(Engine.ranks[r]).font(.system(size: 13, weight: .bold)); Text(Engine.suits[s]).font(.system(size: 11)) }
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(LinearGradient(colors: Color.suit(s), startPoint: .top, endPoint: .bottom))
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(c == current ? Color.gold : .clear, lineWidth: 2))
                                .opacity(taken.contains(c) && c != current ? 0.35 : 1)
                        }
                    }
                }
            }
            Button("Clear this card") { pick(nil) }.padding(.top, 4)
        }
        .padding(.horizontal, 8)
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.videoGravity = .resizeAspectFill
        v.previewLayer.session = session
        return v
    }
    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
