import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var engine = BeatEngine()
    @State private var pickingDeck: Int? = nil
    @State private var signIn: SignInPage? = nil

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.08, green: 0.02, blue: 0.2), .black],
                startPoint: .top, endPoint: .bottom
            ).ignoresSafeArea()

            ScrollView {
                VStack(spacing: 18) {
                    Text("BeatVibe")
                        .font(.largeTitle.bold())
                        .foregroundColor(.white)

                    ZStack {
                        Circle()
                            .fill(Color.purple.opacity(0.35))
                            .frame(width: 120, height: 120)
                            .scaleEffect(1 + CGFloat(engine.pulse) * 0.4)
                            .animation(.easeOut(duration: 0.08), value: engine.pulse)
                        Circle().fill(Color.purple).frame(width: 72, height: 72)
                        Image(systemName: (engine.deck1.isPlaying || engine.deck2.isPlaying) ? "waveform" : "music.note")
                            .font(.system(size: 28)).foregroundColor(.white)
                    }
                    .padding(.bottom, 4)

                    DeckCard(
                        deck: engine.deck1,
                        analyse: engine.ytAnalyse,
                        onPickFile: { pickingDeck = 1 },
                        onSignIn: { signIn = SignInPage(url: $0) }
                    )
                    DeckCard(
                        deck: engine.deck2,
                        analyse: engine.ytAnalyse,
                        onPickFile: { pickingDeck = 2 },
                        onSignIn: { signIn = SignInPage(url: $0) }
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Вибрация")
                            .font(.headline).foregroundColor(.white)
                        Toggle("Вибрация в такт", isOn: $engine.vibrateOn)
                        HStack {
                            Text("Чувствительность")
                                .lineLimit(1)
                                .fixedSize()
                            Slider(value: $engine.sensitivity, in: 0...1)
                        }
                        Button {
                            engine.testVibration()
                        } label: {
                            Label("Тест вибрации", systemImage: "iphone.radiowaves.left.and.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        if let st = engine.hapticStatus {
                            Text(st).font(.caption2).foregroundColor(.white.opacity(0.7))
                        }

                        Divider().background(Color.white.opacity(0.3))
                        Toggle("YouTube: вибрация по звуку", isOn: $engine.ytAnalyse)
                        Text("Если звук YouTube пропадает или не играет в фоне — выключи: тогда вибрация пойдёт по темпу (BPM).")
                            .font(.caption2).foregroundColor(.white.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Text("Темп \(Int(engine.bpm)) BPM")
                                .lineLimit(1)
                                .fixedSize()
                            Stepper("", value: $engine.bpm, in: 40...240, step: 1)
                                .labelsHidden()
                            Button("Тап") { engine.tapTempo() }
                                .buttonStyle(.borderedProminent)
                                .tint(.purple)
                        }
                        Text("Темп нужен, когда звук YouTube нельзя проанализировать. Тапай «Тап» в такт 4+ раза — подстроится темп и долю.")
                            .font(.caption2).foregroundColor(.white.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundColor(.white)
                    .padding()
                    .background(Color.white.opacity(0.1))
                    .cornerRadius(16)

                    Spacer(minLength: 24)
                }
                .padding(16)
            }
        }
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: Binding(
                get: { pickingDeck != nil },
                set: { if !$0 { pickingDeck = nil } }
            ),
            allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .movie]
        ) { result in
            let deckId = pickingDeck
            pickingDeck = nil
            guard case .success(let url) = result, let deckId else { return }
            if deckId == 1 { engine.deck1.loadLocal(url: url) }
            else { engine.deck2.loadLocal(url: url) }
        }
        .sheet(item: $signIn) { page in
            YouTubeSignInSheet(url: page.url) {
                signIn = nil
                engine.deck1.reloadYouTubePlayer()
                engine.deck2.reloadYouTubePlayer()
            }
        }
    }
}

struct DeckCard: View {
    @ObservedObject var deck: Deck
    var analyse: Bool
    var onPickFile: () -> Void
    var onSignIn: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(deck.title).font(.title3.bold())
                Spacer()
                Text(sourceLabel)
                    .font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.white.opacity(0.15)).cornerRadius(8)
            }

            Text(deck.fileName)
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(2)

            if let err = deck.errorMessage {
                Text(err).font(.caption).foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                TextField("Ссылка YouTube", text: $deck.youtubeURLText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(10)
                    .background(Color.black.opacity(0.35))
                    .cornerRadius(10)
                Button("Открыть") { deck.loadYouTube() }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }

            if let id = deck.youtubeId, deck.source == .youtube {
                YouTubePlayerView(
                    deck: deck,
                    analyse: analyse && !deck.ytAnalyseBroken,
                    videoId: id,
                    start: deck.youtubeStartInt,
                    end: deck.youtubeEndInt,
                    loop: deck.appliedLoop,
                    volume: deck.volume,
                    applyToken: deck.youtubeApplyToken,
                    isPlaying: $deck.isPlaying,
                    onReady: {
                        if deck.errorMessage == YouTubeWeb.signInMessage
                            || deck.errorMessage == YouTubeWeb.noVideoMessage
                            || deck.errorMessage == YouTubeWeb.loadFailedMessage {
                            deck.errorMessage = nil
                        }
                    },
                    onProblem: { message in
                        deck.errorMessage = message
                    },
                    onAuth: { signedIn in
                        deck.youtubeSignedIn = signedIn
                    },
                    onVolumeSupport: { supported in
                        deck.youtubeVolumeSupported = supported
                    },
                    onOpenURL: { onSignIn($0) }
                )
                .frame(height: 240)
                .cornerRadius(12)
                .id("yt-\(id)-\(deck.youtubeReloadToken)")

                Text(vibeModeText)
                    .font(.caption2).foregroundColor(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)

                if deck.youtubeSignedIn != true {
                    Button {
                        onSignIn(YouTubeWeb.signInURL)
                    } label: {
                        Label("Войти в YouTube", systemImage: "person.crop.circle")
                            .font(.footnote)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
            }

            HStack(spacing: 10) {
                Button(action: onPickFile) {
                    Label("Файл", systemImage: "folder")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(action: { deck.toggle() }) {
                    Label(deck.isPlaying ? "Пауза" : "Играть",
                          systemImage: deck.isPlaying ? "pause.fill" : "play.fill")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
            }

            Toggle("Повтор отрывка", isOn: $deck.loop)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Начало (сек или м:сс)").font(.caption2).foregroundColor(.white.opacity(0.6))
                    TextField("0 или 0:15", text: $deck.startText)
                        .keyboardType(.numbersAndPunctuation)
                        .padding(8)
                        .background(Color.black.opacity(0.35))
                        .cornerRadius(8)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Конец (пусто = до конца)").font(.caption2).foregroundColor(.white.opacity(0.6))
                    TextField("1:30", text: $deck.endText)
                        .keyboardType(.numbersAndPunctuation)
                        .padding(8)
                        .background(Color.black.opacity(0.35))
                        .cornerRadius(8)
                }
            }

            Button("Применить отрывок") { deck.applyLoopAndRange() }
                .font(.footnote)
                .frame(maxWidth: .infinity)

            HStack(alignment: .center, spacing: 10) {
                Text("Громкость")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Slider(value: $deck.volume, in: 0...1)
                    .disabled(deck.source == .youtube && !deck.youtubeVolumeSupported)
            }
            if deck.source == .youtube && !deck.youtubeVolumeSupported {
                Text("На iPhone громкость YouTube меняется только кнопками громкости телефона.")
                    .font(.caption2).foregroundColor(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundColor(.white)
        .padding(14)
        .background(Color.white.opacity(0.1))
        .cornerRadius(16)
    }

    private var vibeModeText: String {
        if !analyse { return "Вибрация: по темпу (BPM)" }
        if deck.ytAnalyseBroken { return "Вибрация: iOS не дал услышать звук страницы — по темпу (BPM)" }
        switch deck.ytAnalyserOK {
        case .some(true): return "Вибрация: по звуку видео"
        case .some(false): return "Вибрация: звук недоступен — по темпу (BPM)"
        case .none: return "Вибрация: подключаюсь к звуку… (пока по темпу)"
        }
    }

    private var sourceLabel: String {
        switch deck.source {
        case .none: return "пусто"
        case .local: return "файл"
        case .youtube: return "YouTube"
        }
    }
}
