import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var player = Player()
    @State private var picking = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.08, green: 0.02, blue: 0.2), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 24) {
                Text("BeatVibe").font(.largeTitle.bold()).foregroundColor(.white)

                ZStack {
                    Circle()
                        .fill(Color.purple.opacity(0.35))
                        .frame(width: 220, height: 220)
                        .scaleEffect(1 + CGFloat(player.level) * 0.35)
                        .animation(.easeOut(duration: 0.08), value: player.level)
                    Circle().fill(Color.purple).frame(width: 150, height: 150)
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 48)).foregroundColor(.white)
                }
                .frame(height: 280)
                .onTapGesture { player.toggle() }

                Text(player.fileName)
                    .foregroundColor(.white.opacity(0.8))
                    .lineLimit(2).multilineTextAlignment(.center)

                Button { picking = true } label: {
                    Label("Выбрать свой звук", systemImage: "music.note.list")
                        .frame(maxWidth: .infinity).padding()
                        .background(Color.white).foregroundColor(.black).cornerRadius(14)
                }

                VStack(spacing: 10) {
                    Toggle("Вибрация в такт", isOn: $player.vibrateOn)
                    Toggle("Повтор", isOn: Binding(get: { player.loop }, set: { player.setLoop($0) }))
                    HStack { Text("Чувствительность").frame(width: 130, alignment: .leading); Slider(value: $player.sensitivity, in: 0...1) }
                    HStack { Text("Громкость").frame(width: 130, alignment: .leading); Slider(value: $player.volume, in: 0...1) }
                }
                .foregroundColor(.white)
                .padding().background(Color.white.opacity(0.1)).cornerRadius(16)

                Spacer()
            }
            .padding(20)
        }
        .preferredColorScheme(.dark)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .movie]) { result in
            if case .success(let url) = result { player.load(url: url) }
        }
    }
}
