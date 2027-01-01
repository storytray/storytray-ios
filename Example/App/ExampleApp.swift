import StoryTray
import SwiftUI
import UIKit

// Put your own values here, or pass them as environment variables when you run from Xcode
// (Product > Scheme > Edit Scheme > Run > Arguments). Do not commit a real key.
private let environment = ProcessInfo.processInfo.environment
private let apiKey = environment["STORIES_API_KEY"] ?? "YOUR_API_KEY"
/// An invented id. In your app use a random id that you create once per user. Nil counts nothing.
private let userId: String? = environment["STORIES_VIEWER_ID"] ?? "u_7Kq2mX9vTb4R"
/// The story that the "Open by ID" field starts with.
private let firstStoryID = environment["STORIES_STORY_ID"] ?? ""
/// Only for a local test server. Leave nil for the normal server.
private let apiBase: String? = environment["STORIES_API_BASE"]
/// Group tags, separated by commas, and a language code. Empty means none.
private let groupTags = (environment["STORIES_GROUP_TAGS"] ?? "").split(separator: ",").map(String.init)
private let language = environment["STORIES_LANGUAGE"]

@main
struct ExampleApp: App {
    init() {
        // Once, when the app starts. With sign-in later, leave `userId` out here and call `StoryTray.setUser`.
        StoryTray.initialize(apiKey: apiKey, userId: userId, label: "Guest 12", groupTags: groupTags,
                             language: language, apiBase: apiBase)
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @State private var message = ""
    @State private var showsUIKit = false
    @State private var storyID = firstStoryID
    @State private var signedIn = userId != nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("SwiftUI").font(.headline).padding(.horizontal, 16)
            StoryRing(onError: { error in
                let text = error.localizedDescription
                // Not during the view update itself.
                DispatchQueue.main.async { message = text }
            })
            if apiKey == "YOUR_API_KEY" {
                Text("Add your API key in ExampleApp.swift to see stories.").padding(.horizontal, 16)
            }
            Text(message).foregroundColor(.secondary).padding(.horizontal, 16)
            HStack {
                TextField("Story ID", text: $storyID)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Open by ID") {
                    Task {
                        let result = await StoryTray.showStory(storyID)
                        message = result.reason.map { "Not opened: \($0.rawValue)" } ?? ""
                    }
                }
            }
            .padding(.horizontal, 16)
            Button(signedIn ? "Sign out" : "Sign in") {
                if signedIn {
                    StoryTray.clearUser()
                } else {
                    StoryTray.setUser(userId, label: "Guest 12")
                }
                signedIn.toggle()
            }
            .disabled(userId == nil)
            .padding(.horizontal, 16)
            Button("Open the UIKit screen") { showsUIKit = true }.padding(.horizontal, 16)
            Spacer()
        }
        .padding(.top, 24)
        .sheet(isPresented: $showsUIKit) { UIKitScreen() }
    }
}

/// The same row in a plain UIKit screen. It is shown as a sheet, so it also shows that closing the player
/// leaves the app's own screen open. These two buttons need no API key.
final class RingViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let heading = UILabel()
        heading.text = "UIKit"
        heading.font = .preferredFont(forTextStyle: .headline)

        var style = StoryRingStyle()
        style.textColor = .label
        let ring = StoryRingView(style: style)

        let note = UILabel()
        note.text = "After either button this sheet must still be open."
        note.numberOfLines = 0
        note.textColor = .secondaryLabel

        let opening = UIButton(type: .system, primaryAction: UIAction(title: "Close the player while it opens") {
            [weak self] _ in self?.closeWhileOpening()
        })
        let leaving = UIButton(type: .system, primaryAction: UIAction(title: "Close it as your screen over it leaves") {
            [weak self] _ in self?.closeAsOwnScreenLeaves()
        })

        for item in [note, opening, leaving] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        for item in [heading, ring] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            heading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            ring.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            ring.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            ring.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            note.topAnchor.constraint(equalTo: ring.bottomAnchor, constant: 24),
            note.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            opening.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 12),
            opening.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            leaving.topAnchor.constraint(equalTo: opening.bottomAnchor, constant: 12),
            leaving.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
        ])
    }

    /// The stories turn out to be empty just after the player was opened.
    private func closeWhileOpening() {
        let player = StoryPlayerViewController(stories: [])
        present(player, animated: true)
        Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            player.close()
        }
    }

    /// A screen of yours lies over the player, and the player is closed while that screen goes away.
    private func closeAsOwnScreenLeaves() {
        let player = StoryPlayerViewController(stories: [])
        present(player, animated: true)
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let own = UIViewController()
            own.view.backgroundColor = .systemBlue
            own.modalPresentationStyle = .fullScreen
            player.present(own, animated: true)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            own.dismiss(animated: true)
            player.close()
        }
    }
}

struct UIKitScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> RingViewController { RingViewController() }
    func updateUIViewController(_ controller: RingViewController, context: Context) {}
}
