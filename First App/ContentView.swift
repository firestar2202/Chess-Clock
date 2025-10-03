import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import Combine

// MARK: - Player model
struct Player: Identifiable, Equatable {
    enum Side: String, CaseIterable, Identifiable {
        case white, black
        var id: String { rawValue }   // ✅ makes Side Identifiable
    }
    let id = UUID()
    let side: Side
    var songURL: URL?
    var songTitle: String = "No song"
    var songDuration: TimeInterval = 0 // seconds
    var remaining: TimeInterval = 0    // seconds (synced with duration)

    mutating func load(from asset: AVURLAsset) {
        songDuration = CMTimeGetSeconds(asset.duration)
        remaining = songDuration
        songTitle = asset.url.lastPathComponent
    }
}

// MARK: - Audio manager (one player active at a time)
final class AudioManager: ObservableObject {
    private var players: [UUID: AVAudioPlayer] = [:]
    func setSong(for playerID: UUID, url: URL) throws {
        let data = try Data(contentsOf: url)
        let av = try AVAudioPlayer(data: data)
        av.prepareToPlay()
        players[playerID] = av
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func play(for playerID: UUID, startingAt currentTimeFromSongStart: TimeInterval) {
        guard let p = players[playerID] else { return }
        p.currentTime = max(0, min(currentTimeFromSongStart, p.duration))
        p.play()
    }

    func pause(for playerID: UUID) {
        players[playerID]?.pause()
    }

    func stop(for playerID: UUID) {
        players[playerID]?.stop()
        players[playerID]?.currentTime = 0
    }

    func duration(for playerID: UUID) -> TimeInterval? {
        players[playerID]?.duration
    }
}

// MARK: - Clock engine
final class ClockEngine: ObservableObject {
    @Published var white = Player(side: .white)
    @Published var black = Player(side: .black)
    @Published var activeSide: Player.Side? = nil
    @Published var isPaused = true

    private var timer: AnyCancellable?
    private let tickInterval: TimeInterval = 0.1
    private var lastTick: Date?
    let audio = AudioManager()

    init() {
        // Keep screen on while app is open (helps during play)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    deinit {
        UIApplication.shared.isIdleTimerDisabled = false
        timer?.cancel()
    }

    var activePlayerID: UUID? {
        switch activeSide {
        case .white: return white.id
        case .black: return black.id
        case .none:  return nil
        }
    }

    func pickSong(for side: Player.Side, url: URL) {
        let asset = AVURLAsset(url: url)
        switch side {
        case .white:
            white.songURL = url
            white.load(from: asset)
            try? audio.setSong(for: white.id, url: url)
        case .black:
            black.songURL = url
            black.load(from: asset)
            try? audio.setSong(for: black.id, url: url)
        }
        // If the other player has no song, mirror this one
        if side == .white, black.songURL == nil {
            pickSong(for: .black, url: url)
        } else if side == .black, white.songURL == nil {
            pickSong(for: .white, url: url)
        }
    }

    func startOrResume() {
        guard (white.songURL != nil) && (black.songURL != nil) else { return }
        if activeSide == nil { activeSide = .white } // default
        isPaused = false
        lastTick = Date()

        // Align audio with remaining time
        syncAudioToClock()

        timer?.cancel()
        timer = Timer.publish(every: tickInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.tick() }
    }

    func pause() {
        isPaused = true
        timer?.cancel()
        if let id = activePlayerID { audio.pause(for: id) }
    }

    func reset() {
        pause()
        if let dur = white.songDuration as TimeInterval? { white.remaining = dur }
        if let dur = black.songDuration as TimeInterval? { black.remaining = dur }
        activeSide = nil
        if let id = white.id as UUID? { audio.stop(for: id) }
        if let id = black.id as UUID? { audio.stop(for: id) }
    }

    func tap(side pressedSide: Player.Side) {
        // Only accept taps while running and from the side whose clock is currently ticking
        guard !isPaused, activeSide == pressedSide else { return }

        // Pause current side's audio
        if let id = activePlayerID { audio.pause(for: id) }

        // Hand the turn to the opponent
        let next: Player.Side = (pressedSide == .white) ? .black : .white
        activeSide = next
        lastTick = Date()

        // Start opponent's audio synced to their remaining time
        syncAudioToClock()
    }

    private func tick() {
        guard !isPaused, let last = lastTick, let side = activeSide else { return }
        let now = Date()
        let delta = now.timeIntervalSince(last)
        lastTick = now

        switch side {
        case .white:
            white.remaining = max(0, white.remaining - delta)
            if white.remaining == 0 { timeExpired(for: .white) }
        case .black:
            black.remaining = max(0, black.remaining - delta)
            if black.remaining == 0 { timeExpired(for: .black) }
        }
    }

    private func timeExpired(for side: Player.Side) {
        pause()
        // Optionally: haptic / alert could go here
    }

    private func syncAudioToClock() {
        guard let side = activeSide else { return }
        switch side {
        case .white:
            let elapsed = max(0, white.songDuration - white.remaining)
            audio.play(for: white.id, startingAt: elapsed)
        case .black:
            let elapsed = max(0, black.songDuration - black.remaining)
            audio.play(for: black.id, startingAt: elapsed)
        }
    }
}

// MARK: - UI
struct ContentView: View {
    @StateObject private var engine = ClockEngine()
    @State private var showPickerFor: Player.Side?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Spacer()

                // BLACK SIDE (top)
                playerPanel(player: engine.black, backColor: Color(white: 0.15))
                    .rotationEffect(.degrees(180)) // classic chess clock feel
                    .onTapGesture { engine.tap(side: .black) }

                // Controls
                HStack(spacing: 12) {
                    Button(engine.isPaused ? "Start" : "Pause") {
                        engine.isPaused ? engine.startOrResume() : engine.pause()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Reset") { engine.reset() }
                        .buttonStyle(.bordered)

                    Menu("Songs") {
                        Button("Pick White Song…") { showPickerFor = .white }
                        Button("Pick Black Song…") { showPickerFor = .black }
                        Divider()
                        Button("Load Bundled Samples") { loadBundledSamples() }   // ✅ calls helper
                    }
                }
                .padding(.vertical, 6)

                // WHITE SIDE (bottom)
                playerPanel(player: engine.white, backColor: Color(white: 0.95))
                    .onTapGesture { engine.tap(side: .white) }

                Spacer(minLength: 8)
            }
            .padding()
            .navigationTitle("Song Chess Clock")
            .sheet(item: $showPickerFor) { side in
                AudioPicker { url in
                    if let url { engine.pickSong(for: side, url: url) }
                }
            }
        }
    }
    
    private func loadBundledSamples() {
        func url(_ name: String) -> URL? { Bundle.main.url(forResource: name, withExtension: "mp3") }
        if let u = url("The Long Count") { engine.pickSong(for: .white, url: u) }
        if let u = url("The Weeknd - The Hills") { engine.pickSong(for: .black, url: u) }
    }

    @ViewBuilder
    private func playerPanel(player: Player, backColor: Color) -> some View {
        VStack(spacing: 6) {
            Text(player.side == .white ? "WHITE" : "BLACK")
                .font(.headline)
            Text(player.songTitle)
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
            Text(format(time: player.remaining))
                .font(.system(size: 52, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, minHeight: 160)
        .padding()
        .background(backColor)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16).stroke(
                highlightColor(for: player.side), lineWidth: 4
            )
        )
        .shadow(radius: 2)
    }

    private func highlightColor(for side: Player.Side) -> Color {
        if let active = engine.activeSide, active == side, !engine.isPaused {
            return .blue
        }
        return .clear
    }

    private func format(time: TimeInterval) -> String {
        let t = max(0, Int(time))
        let m = t / 60
        let s = t % 60
        return String(format: "%d:%02d", m, s)
    }
    

}
