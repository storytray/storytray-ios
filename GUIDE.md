# StoryTray for iPhone (Swift): full guide

A shorter start is in [README.md](README.md).

## Contents

- [Requirements](#requirements)
- [Install](#install)
- [Quick start](#quick-start)
- [Open one story by its ID](#open-one-story-by-its-id)
- [What is logged by itself](#what-is-logged-by-itself)
- [When the user changes](#when-the-user-changes)
- [Your app key](#your-app-key)
- [Make it your own](#make-it-your-own)
- [Options](#options)
- [Links into your app](#links-into-your-app)
- [Group tags and languages](#group-tags-and-languages)
- [Stories with several parts](#stories-with-several-parts)
- [What the player accepts](#what-the-player-accepts)
- [Engagement numbers](#engagement-numbers)
- [Status bar](#status-bar)
- [Privacy](#privacy)
- [Accessibility](#accessibility)
- [Troubleshooting](#troubleshooting)
- [Example app](#example-app)
- [Development](#development)

## Requirements

- iOS 15 or newer
- Xcode 15 or newer (declared minimum; tested with Xcode 26.2)
- An app key from the [StoryTray dashboard](https://dashboard.storytray.com): sign in, create an app, create an API key, and publish a story.

The service is hosted at `api.storytray.com`. Keys start with `afk_live_`.

## Install

In Xcode, choose **File > Add Package Dependencies**, enter `https://github.com/storytray/storytray-ios` in the search field, keep **Up to Next Major Version** from `0.1.1`, and add the `StoryTray` library to your app target.

If your app is itself a Swift package, add this to its `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/storytray/storytray-ios", from: "0.1.1"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "StoryTray", package: "storytray-ios"),
    ]),
]
```

## Quick start

`StoryTray.initialize` starts the SDK. Call it when your app starts, after sign-in or later, from the main thread. (The name is not `init`, because `StoryTray.init(...)` means "make a new object" in Swift.)

In the examples, `storiesApiKey` stands for your own app key from the dashboard, and `user.storiesId` for your own random id of the person who is signed in.

### Start with the app, add the user after sign-in

SwiftUI:

```swift
import StoryTray
import SwiftUI

@main
struct MyApp: App {
    init() {
        StoryTray.initialize(apiKey: storiesApiKey)
    }

    var body: some Scene {
        WindowGroup { HomeView() }
    }
}

// after sign-in, and on each later start while this person is signed in
@MainActor func onSignedIn(user: User) {
    StoryTray.setUser(user.storiesId)
}

// at sign-out
@MainActor func onSignedOut() {
    StoryTray.clearUser()
}
```

In a UIKit app, call `StoryTray.initialize` in `application(_:didFinishLaunchingWithOptions:)`.

### Or start only after sign-in

```swift
// after sign-in
StoryTray.initialize(apiKey: storiesApiKey, userId: user.storiesId)

// at sign-out
StoryTray.clearUser()
```

Until `initialize` is called, rows show nothing, send nothing and report no error. Rows that are already on screen load by themselves when it is called.

### The functions

| Function | What it does |
| --- | --- |
| `StoryTray.initialize(apiKey:...)` | Starts the SDK. Only `apiKey` is required, see [all options](#options) |
| `StoryTray.setUser(userId, label:, groupTags:)` | The user signed in, or their label or groups changed. `label` and `groupTags` are optional. It may be called before `initialize` |
| `StoryTray.clearUser()` | The user signed out. With nobody signed in it does nothing |
| `await StoryTray.showStory(storyId)` | [Opens one story](#open-one-story-by-its-id) |
| `StoryTray.closeStory()` | Closes the story that `showStory` opened |
| `try await StoryTray.getStories()` | The stories themselves, for [your own design](#make-it-your-own) |
| `await StoryTray.markViewed(storyId)` | Counts a story that your own design has shown |

Only `getStories` can throw.

- **The user:** without one, stories show and **no view is counted**. The package does not save the user on the phone: pass it on each start of your app. An empty id counts as no user.
- **`initialize` again:** it replaces all options, so pass them all each time. About the user there is one rule: leave `userId` out and the current user stays; pass it and it decides. With `nil` or an empty text there is no user, so `userId: account?.id` after a sign-out counts nothing for the old person. That also removes a user set with `setUser`. The same values again change nothing.
- **Label and groups:** `label` and `groupTags` given to `initialize` are for everybody. Those given to `setUser` replace them while that user is set, and `clearUser()` goes back to the ones from `initialize`. Each `setUser` call replaces both, so pass them every time.
- **No key:** `initialize` with an empty `apiKey` loads nothing and calls `onError`.

### If your app has no accounts

Make a random id once and keep it, then pass it as the user id:

```swift
let storiesUserId: String = {
    let key = "storiesViewerId"
    if let saved = UserDefaults.standard.string(forKey: key) { return saved }
    let new = UUID().uuidString
    UserDefaults.standard.set(new, forKey: key)
    return new
}()
```

This snippet uses `UserDefaults`, so list its reason (`CA92.1`) in your app's own privacy manifest. `UserDefaults` is part of the phone's backup, so the id can move to a new phone, and it stays until the app is deleted. When the user says no to counting, remove the `storiesViewerId` key and call `StoryTray.clearUser()`.

### Show the ready-made row

SwiftUI:

```swift
import StoryTray
import SwiftUI

struct HomeView: View {
    var body: some View {
        VStack {
            StoryRing()
            Spacer()
        }
    }
}
```

UIKit:

```swift
import StoryTray
import UIKit

final class HomeViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        var style = StoryRingStyle()
        style.textColor = .label   // readable on light and dark screens
        let ring = StoryRingView(style: style)
        ring.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(ring)
        // Set the top and both sides. The row knows its own height.
        NSLayoutConstraint.activate([
            ring.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            ring.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            ring.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }
}
```

The row needs no arguments. It shows nothing before `initialize`, while it loads, when no story is live, and when loading fails. Use `onError` to find out why.

## Open one story by its ID

No row is needed. Copy the story's ID from the StoryTray dashboard and call `showStory` from anywhere in your app: a button, a push message, after a purchase.

```swift
Task { @MainActor in
    let result = await StoryTray.showStory(storyId)
    if !result.shown { print(result) }
}

StoryTray.closeStory()   // if your app has to close it
```

It plays that story with all its parts, on top of whatever screen is in front, and then closes. Each call asks the server for a fresh list with the current settings and takes the story from it, so only a live story that your app and this user may see can open.

`result.shown` means the story is on screen. Otherwise `result.reason` is a `ShowStoryReason`:

| `reason` | What happened |
| --- | --- |
| `notFound` | No live story with this ID for your app and this user (also: not started yet, ended, or for another group) |
| `requestFailed` | No connection, no answer in time, or the server refused (a wrong key, too many requests). `onError` of `initialize` gets the details |
| `notInitialized` | `StoryTray.initialize` was not called with an `apiKey` within 15 seconds |
| `noWindow` | No window of your app was in front within 15 seconds of the call |
| `busy` | A story is already open or on its way, so this call opened nothing, see below |
| `cancelled` | Given up before it was shown: `closeStory()`, `clearUser()`, another user or settings, the app's window gone, or a newer call replaced a waiting one |
| `notShown` | The player could not be put on screen within 5 seconds in front |

- **`busy`:** `showStory` does not put a second story on top and does not keep your call for later. A story is already on screen (opened by a row, by your own player, or by `showStory` for another ID), an earlier `showStory` call for another story is still loading, or a row or your own player opened while this one was loading. Usually your app does nothing: the viewer already has a story. Do not show an error or retry in a loop. If you still want this story, call `showStory` again later. To replace a story that came from `showStory`, call `closeStory()` first. `StoryPlayer.closeCurrent()` closes whichever player is open.
- **Early calls:** called before `initialize` or before your app has a window, for example by a push message that starts your app, the last call is kept and runs when both are there, within 15 seconds. `clearUser()` gives up such a call if a user is set.
- **Background:** a story that finishes loading while your app is in the background opens if the user is back within 15 seconds of the `showStory` call. Later it does not open, and the answer is `noWindow`.
- **Twice:** two quick calls for the same story open it once.
- **Your own link handling:** if your `onLink` moves to a screen under the player, for example by pushing it, call `closeStory()` too, or the story stays on top of it. A screen that you present over the player is dismissed when the player closes.

## What is logged by itself

You call nothing for this.

- **A view** is sent when a story is shown, with the user id: once for each story and user while the app runs. A row then shows that story as seen.
- **Without a user** the story is shown and **no view is counted**.
- **[Engagement numbers](#engagement-numbers)** are sent only when you turn on `engagement`.

## When the user changes

Call `setUser` or `clearUser`. It works at once: when the user, the `apiKey`, the `apiBase`, the group tags or the language change, the old stories are removed, an open player closes, a loading `showStory` answers `cancelled`, and the list loads again. So call `showStory` after your app knows who is signed in. A row stays empty until the new list arrives. If it cannot be loaded, the row stays empty and `onError` tells you why.

After the change, no view and no engagement of the old stories is sent under the new user id. The engagement number for the story that was on screen goes out with the old settings, or not at all if `engagement` is now off.

One exception, for apps that learn who the user is a moment after they start: from no user to a first one is not a sign-out. The row keeps its stories while the list loads again. An open player stays open and the story on screen is counted once for that ID, and a `showStory` that is still loading starts again for that user. If the first user's groups leave out a group that was there before, the old stories are removed as for any other change.

## Your app key

The app key is built into your app, so anyone who unpacks the app can read it. With it they can read your live stories, record views under any user id, add to your engagement numbers, and check whether a user id they know has seen a story. Do not treat it as a secret login, and use user ids that cannot be guessed. Revoke the key in the dashboard if it is abused. Keep real keys out of public repositories.

## Make it your own

Three levels: style the ready row, draw your own row, or draw everything yourself. All three need `StoryTray.initialize` first.

### 1. Style the ready row

```swift
var style = StoryRingStyle()
style.size = 84
style.ringWidth = 2
style.cornerRadius = 20
style.gap = 24
style.ringColor = .systemPink
style.titleFont = .systemFont(ofSize: 13, weight: .semibold)
style.textColor = .label

StoryRing(style: style)          // SwiftUI
StoryRingView(style: style)      // UIKit
```

| `StoryRingStyle` | Default | What it does |
| --- | --- | --- |
| `size` | `68` | Circle size in points, limited to 48 to 120 |
| `ringColor` | `#6366F1` | Ring color of a new story |
| `seenColor` | `#CBD5E1` | Ring color of a seen story |
| `textColor` | `#0F172A` | Title color under the circle. The default is dark, so change it for dark screens |
| `ringWidth` | `3` | Width of the ring, limited to 0 to 8 |
| `cornerRadius` | `nil`, a full circle | Rounding of the ring and the picture: a smaller number gives rounded squares, `0` sharp ones |
| `gap` | `18` | The space you see between two circles, limited to 0 to 48. At `0` neighbouring rings touch. With `ringWidth: 0` there is no ring, and 4 points stay between two pictures |
| `showTitles` | `true` | Titles under the circles. When `false`, VoiceOver still says them |
| `titleFont` | `nil`, 12 points | Font of the titles. The default follows the phone's text size; scale a font of your own with `UIFontMetrics` |

In UIKit, when your app sets the row's height itself or puts the row in a table header, raise that height for a larger `size`.

### 2. Your own row, our player

A `StoryFeed` gives you the list and `storyPlayer` plays it. The player counts the views itself.

```swift
struct MyRow: View {
    @StateObject private var feed = StoryFeed()
    @State private var start = 0
    @State private var shows = false

    var body: some View {
        HStack {
            ForEach(Array(feed.stories.enumerated()), id: \.element.id) { index, story in
                Button(story.title) {
                    start = index
                    shows = true
                }
                .foregroundColor(feed.isSeen(story) ? .secondary : .primary)
            }
        }
        .storyPlayer(isPresented: $shows, stories: feed.stories, initialIndex: start,
                     onStoryShown: { story, _ in feed.markSeen(story.id) })
    }
}
```

`markSeen` only changes what `isSeen` answers. It **sends nothing**.

The ready-made row takes a feed too, `StoryRing(feed: feed)` or `StoryRingView(feed: feed)`, for example to load the list again with `feed.reload()` on pull to refresh.

### 3. Everything your own

`StoryTray.getStories()` gives you the live stories, and `StoryTray.markViewed(storyId)` counts a view. Call `markViewed` when a story is **really shown on screen**, not when the list arrives. Here that is when the picture is there.

```swift
// Give it `.id(userId)`, so the list is dropped and asked again when the user changes.
struct MyStories: View {
    @State private var stories: [StoryTray.Story] = []
    @State private var open: StoryTray.Story?

    var body: some View {
        VStack {
            if let story = open {
                AsyncImage(url: story.mediaURL) { image in
                    image.resizable().scaledToFit()
                        .onAppear { Task { await StoryTray.markViewed(story.id) } }
                } placeholder: {
                    ProgressView()
                }
                .accessibilityLabel("Close story: \(story.title)")
                .onTapGesture { open = nil }
            } else {
                ForEach(stories) { story in
                    Button(story.title) { open = story }
                }
            }
        }
        .task {
            do {
                stories = try await StoryTray.getStories().filter { $0.kind == .image }
            } catch {
                print(error.localizedDescription)
            }
        }
    }
}
```

- **`getStories`** asks the server each time, with the current key, user, group tags and language. It needs no view on screen. It throws a `StoriesError`, and does not call `onError`, when `initialize` was not called, the request fails, or the user, key, groups or language changed while it was loading, so you never get the list of the person before. From no user to a first one is not such a change. After a change, drop the list you hold and ask again.
- **Links run out.** Do not save the picture and video links, they can stop working after some hours: call `getStories` again when your app comes back to the front. If you keep your own copies of the files, use the address without the part after `?` as the key.
- **`markViewed`** counts for the user at the moment of the call, once for each story and user while the app runs, also together with our player. `true`: counted, now or before. `false`: no `initialize`, no user, a bad id, or the request failed, and then you may call it again. It also shows the story as seen in rows and in a `StoryFeed`.

What your app then does itself:

- **Video:** play the stories with `kind == .video`, and several pictures or videos in one story (`story.parts`).
- **Pause:** if stories move on by themselves, give the viewer a way to stop them.
- **Accessibility:** VoiceOver labels, large text and Reduce Motion.
- **Links:** `deepLink` and `ctaText` are chosen by whoever publishes your stories. Treat them as outside input.

[Engagement numbers](#engagement-numbers) are sent only by our player, so your own player sends none.

## Options

### `StoryTray.initialize`

Who the stories are for comes only from `initialize` and `setUser`: rows and players take no key, user, groups or language.

| Option | Default | What it does |
| --- | --- | --- |
| `apiKey` | required | Your app key |
| `userId` | the current user | A random id, or your own user id if that is random too (for example a UUID), up to 128 characters. No counting numbers. Without a user no views are sent. Leave it out to keep the current user; `nil` or an empty text: no user |
| `label` | none | Optional short label shown next to the user in your dashboard, up to 100 characters: no emails, phone numbers or full names |
| `groupTags` | `[]` | [Group tags](#group-tags-and-languages) of the person who uses your app, for example `["pro", "beta"]` |
| `language` | none | [Language](#group-tags-and-languages) of the titles and button texts, for example `"pt-BR"` |
| `engagement` | `false` | Send [engagement numbers](#engagement-numbers) |
| `linkSchemes` | `[]` | Your own [link types](#links-into-your-app) that get a button, for example `["myapp"]` |
| `apiBase` | `https://api.storytray.com` | Another server address, for testing. It must use `https`; plain `http` works only for `localhost`, `127.0.0.1` and `10.0.2.2`, and with any other address nothing is sent and `onError` tells you |
| `defaultCtaText` | `Open` | Button text when a story has a link but no text of its own |
| `onLink` | opens the story's link | Handle the link button yourself |
| `onError` | none | Called when loading stories fails, or `initialize` has no key |

`onError` gets the error of a failed load. A failed request is a `StoriesError`, which also has a `status`. It is 0 when there was no usable answer (no connection, or no answer within 15 seconds, after which the request is stopped). The message holds no key, user id or address.

Status 426 means that this version of the package was stopped: no stories are shown until you update the package, and your app carries on as usual.

### `StoryRing` (SwiftUI) and `StoryRingView` (UIKit)

All are optional. `defaultCtaText`, `engagement`, `onLink` and `onError` given here win over `initialize`. In SwiftUI they are arguments of `StoryRing`. In UIKit, `feed` and `style` go into `StoryRingView(feed:style:)` and the rest are properties; it also has `reload()`.

| Option | Default | What it does |
| --- | --- | --- |
| `feed` | the row's own | A `StoryFeed` that your app keeps |
| `style` | `StoryRingStyle()` | [Look of the row](#1-style-the-ready-row) |
| `defaultCtaText` | from `initialize` | Button text when a story has a link but no text of its own |
| `engagement` | from `initialize` | Send [engagement numbers](#engagement-numbers) |
| `onLink` | from `initialize` | Handle the link button yourself. For a story with [several parts](#stories-with-several-parts), `deepLink` and `ctaText` are those of the part on screen |
| `onError` | from `initialize` | Called once for each failed load |
| `onStoryShown` | none | Called once each time a story is opened, not once for each [part](#stories-with-several-parts) |

### `StoryFeed`

`StoryFeed()` takes no arguments. It has `stories`, `isLoading`, `error`, `reload()`, `isSeen(_:)` and `markSeen(_:)`. It follows `initialize`, `setUser` and `clearUser` by itself. Before `initialize`, `stories` is empty and `isLoading` is `false`; it loads by itself once `initialize` is called. At a [change of user or settings](#when-the-user-changes), `stories` is emptied at once and loads again.

### The player on its own

If you build your own entry point. The key, the user and your link types come from `initialize` and `setUser`. Before `initialize` it shows the stories you give it and sends nothing.

SwiftUI:

```swift
struct StoriesButton: View {
    @State private var stories: [Story] = []
    @State private var showsStories = false

    var body: some View {
        Button("Stories") {
            Task {
                stories = (try? await StoryTray.getStories()) ?? []
                showsStories = !stories.isEmpty
            }
        }
        .storyPlayer(isPresented: $showsStories, stories: stories)
    }
}
```

UIKit:

```swift
// Inside your view controller
Task {
    let stories = (try? await StoryTray.getStories()) ?? []
    guard !stories.isEmpty else { return }
    let player = StoryPlayerViewController(stories: stories)
    player.onClose = { print("closed") }
    present(player, animated: true)
}
```

Both also take `initialIndex`, `defaultCtaText`, `engagement`, `onLink` and `onStoryShown`: arguments of `storyPlayer`, properties of `StoryPlayerViewController`.

The player closes itself when the viewer closes it or the last story ends, then calls `onClose`. If you give it a new list while it is open (`update(stories:)`), it stays on the same story and part (by `id`), or shows the nearest one if that one is gone. An empty list closes a player that is showing stories. If one of your screens lies over the player when it closes, that screen is dismissed together with it. The screen you opened the player from stays open, also when it is a sheet. `close()` closes it at any time, and `StoryPlayer.closeCurrent()` closes the one that is open, also without its handle.

A list that you hold belongs to the user it was loaded for. After a [change of user](#when-the-user-changes), drop it. A player that you made but have not shown yet does not close: make a new one. `storyPlayer` with an empty list has no player yet: also set `isPresented` to `false`, or it opens when a list arrives later.

In UIKit you can open the player with an empty list. It shows a spinner until you hand it the stories:

```swift
// Inside your view controller
let player = StoryPlayerViewController(stories: [])
present(player, animated: true)

Task {
    let stories = (try? await StoryTray.getStories()) ?? []
    if stories.isEmpty {
        player.close()   // nothing to show: an empty list alone leaves the spinner on screen
    } else {
        player.update(stories: stories)
    }
}
```

A player is used once. If the viewer closed it, or your app dismissed it, before the stories arrived, `update(stories:)` does nothing: no story starts, nothing is downloaded or counted, and `onStoryShown` is not called. Presenting the same player again removes it at once, so make a new one each time. In SwiftUI, `storyPlayer` waits by itself: it opens when the list is no longer empty.

## Links into your app

List your own link types in `linkSchemes`, and a story link of one of these types gets a button too:

```swift
StoryTray.initialize(apiKey: storiesApiKey, linkSchemes: ["myapp"],
                     onLink: { story in openInMyApp(story.deepLink) })
```

- Read the link from `story.deepLink`. `story.linkURL` holds web links only.
- Without `onLink`, iOS opens the link. Register the type in your app under `CFBundleURLTypes` in `Info.plist` and handle it, for example with `onOpenURL`. If no installed app can open the link, nothing happens: the story stays paused.
- A link type you did not list gets no button.
- By default only `http` and `https` links with a website name get a button. Links with a user name in front of the website (`https://name@example.com`) get none.
- `javascript`, `data`, `file`, `blob`, `about`, `content` and `intent` links never get a button, even when listed.
- Any app on the phone can claim the same link type, so do not put anything secret in these links.

Pictures and videos from the story list are loaded over `https` only: a story whose file has another kind of address is left out. For local testing, plain `http` is also accepted from `localhost`, `127.0.0.1` and `10.0.2.2`. A picture or video follows a redirect only to an address that passes the same rule. `apiBase` follows the same rule, so your app key and user id are not sent unencrypted to another computer.

A video has to be a plain file (MP4 or MOV). Stream lists (HLS, DASH) are not played, whatever their address ends with, and AirPlay video output is off: the video plays on the phone, and screen mirroring shows it as usual. Videos start muted. The viewer can turn sound on.

## Group tags and languages

Both are optional. Without them nothing changes.

```swift
StoryTray.initialize(
    apiKey: storiesApiKey,
    groupTags: isPro ? ["pro"] : [],
    // The phone's language, or the one chosen inside your app
    language: Locale.preferredLanguages.first
)
```

Groups of the signed-in user can go with `setUser` instead.

### Group tags

Make a tag in your dashboard and tick it on a story. That story is then shown only when your app passes one of its tags. Stories without tags are shown to everyone.

> **Use tags for groups only.** Never for health, religion, politics, sexual life, origin or children, and never for one person.

- Up to 10 tags, each with 2 to 24 characters: a-z, 0-9 and hyphens, at most 3 digits in a row.
- With a bad tag no stories are shown and `onError` gets a `StoriesError` with `status` 400. A tag your dashboard does not know changes nothing.
- Tags are not a lock: anyone who has your app key can send any tag.
- If there is also a user, the view of a story made for one group can show that this user was in the group.

### Languages

Add a story's title and button text in more languages in your dashboard, and pass the viewer's language as a code such as `pl`, `pt-BR` or `zh-Hant`.

- The package never reads the phone's language by itself: pass it, as above, or the choice made inside your app.
- Use hyphens. A value that is not such a code counts as not set.
- A text that is missing in that language is shown in your main language.
- Arabic and Hebrew titles and button texts read from right to left. The package's own words, such as the screen reader labels, stay in English.

### When they change

A change of `groupTags` or `language` removes the circles at once, closes an open player and loads the list again. A list asked for with tags or a language is never taken from the phone's cache. If the new list cannot be loaded, for example without a connection, the row stays empty and `onError` is called.

## Stories with several parts

A story can hold several pictures or videos, its *parts*. There is nothing to switch on: when the list sends a story with `parts`, the player shows them one after another, with one progress bar for each. A story without `parts` has one, as before.

- A tap on the right goes to the next part and a tap on the left one third to the one before, with no animation. In an app laid out right to left the sides are swapped.
- After the last part the screen turns like a cube to the next story. A tap back on the first part turns to the story before, at the part where the viewer left it. After the last part of the last story the player closes. A tap back on the very first part does nothing.
- While the screen turns (0.35 s), taps on the sides and on the link button are ignored. Close and swipe down work at once.
- With Reduce Motion switched on, a short fade takes the place of the turn.
- A story that is left by a turn does not move during it: a picture stays as it is, a video stops on its picture.
- The title and the "seen" ring belong to the story. Each part can have its own link and button text.
- A view, and `onStoryShown`, count the story once each time it is opened, not once for each part.
- A part that cannot load shows a message and is passed over after 2.5 seconds.
- A story that your app builds itself can have parts too: pass a list of `StoryPart` as `parts`. Its own media fields should be those of its first part.

## What the player accepts

- The first 100 stories of the list, and a list reply of at most 2 MB.
- Story ids of 1 to 128 characters.
- Pictures up to 20 MB and 50 million pixels, downloaded within 30 seconds. A larger or slower one shows "This story could not load."
- A video that stops getting data, before it starts or in the middle, is asked for once more after about 8 seconds and goes on where it was. If that brings nothing either: "This story could not load." A slow video that keeps getting data is not skipped.
- Moving pictures (GIF, WebP) up to 4,194,304 pixels per frame, for example 2048 x 2048. The player plays a GIF and shows a moving WebP as its first frame. The story circles show only the first frame.
- Titles up to 200 characters and button texts up to 80. Longer ones are cut.
- Up to 30 [parts](#stories-with-several-parts) of a story. A part with no usable id, kind or address, or with an id another part has, is left out.
- A picture stays on screen for at most 600 seconds. Without a usable time it stays for 5.
- Pictures are unpacked one at a time, so a row with many large pictures fills up one circle after another instead of using a lot of memory at once.
- The two API calls follow no redirect, so set `apiBase` to the server's final address.

## Engagement numbers

Turn on `engagement` to see in the dashboard how often each story was watched to the end, how often its button was tapped, and in which quarter viewers left early. It is **off unless you switch it on**.

```swift
StoryTray.initialize(apiKey: storiesApiKey, engagement: countingAllowed)
```

You can switch it on and off while the app runs, for example after a consent question, also while a player is open: call `initialize` again with all your options. A row or a player can also set its own `engagement`. If your app switches `engagement` off in the same step that closes a story, one last number of that story can still go out. To avoid it, switch it off first.

Before you switch it on, say so in your own privacy policy and check your App Store and Google Play privacy forms. In some countries you may also need the consent of your users. You decide that and ask them; switch it on only when you may.

- **What is sent:** the story's id, the event (`finished`, `tapped` or `closed`, which means left early) and, when left early, the quarter from 1 to 4, with your app key. No user id, label or link.
- **No user, nothing sent.**
- **[Several parts](#stories-with-several-parts):** `finished` is sent when the last part has played to its end by itself; a tap past it counts as `closed`. The quarter is taken from the parts before the open one plus how far the open one got. Moving between the parts of a story sends nothing, and no part id is ever sent.
- **Once:** for each story, one ending (watched to the end or left early) and one tap while the app runs. This is remembered in memory only, and a failed call is not repeated.
- **Left early:** the viewer closed the player or went to another story before the end. It also counts when your app takes the player off the screen, or gives it a list without that story.
- **Background:** going to the background only pauses the story. It is not left early. If the viewer returns and finishes, it counts as finished. `closed` is only sent when your app is in front at the moment the story is left. While the app is in the background, nothing is sent when the player is taken away: by swiping the app away in the app switcher, by the system ending the app, or by your own code.
- **Not counted as left early:** a story that cannot load.
- A server without this function ignores the calls, and the player works as usual.

The service keeps daily totals, and shows a day of a story only when at least 10 different viewers are in it.

A sentence you can adapt for your privacy policy:

> Our app shows stories through StoryTray. When you finish a story, leave it before the end, or tap its button, the app sends this to the service without your user id. The service keeps only daily totals.

In the store forms this is "Product Interaction" (Apple) and "App interactions" (Google Play Data safety). If you already declare story views there, you add nothing new.

## Status bar

While the player is open, the clock and icons are light. If your app sets `UIViewControllerBasedStatusBarAppearance` to `NO` in `Info.plist`, they keep your app's style.

## Privacy

### What the package sends

| When | Request | Data |
| --- | --- | --- |
| Stories are loaded | `GET /api/v1/stories` | Your app key, the user id (as `viewerId`) if there is a user, and `groupTags` and `language` if you set them (in headers, never in the address). The server does not save tags or language |
| A story is shown and there is a user | `POST /api/v1/stories/{id}/view` | Your app key, the user id, and `label` if you set it |
| `engagement` is on, there is a user, and a story ends, is left early or its button is tapped | `POST /api/v1/engagement` | Your app key, the story id, the event and, when left early, the quarter. No user id |
| Stories are listed, shown or about to be shown | Images and videos download from the addresses in the story list | A normal file request |
| With each of the three API calls above | `x-storytray-sdk` header | The package name and version, for example `ios/0.1.1`, to find and stop broken versions. Pictures and videos download without it |
| With every request above | | What iOS adds by itself: your app's name and version, the system version and the language |
| The viewer presses the link button | The link opens | Whatever that site or app collects |

The player sends one view per story for each user while the app is running. If a view fails because of the network, no answer within 15 seconds, a `429` or a server error, it is sent again the next time that story is shown. If only the server's reply was lost, that view is counted twice. The package has no analytics or advertising code. As with any web request, the servers receive the device's IP address.

### What is stored

- **On the device:** the package saves no files of its own. "Seen" state, pictures and server replies are kept in memory and are gone when the app closes. The operating system may keep temporary video data while a video plays.
- **On the server:** for each user and story, the user id, label, view count and first and last view time, until the story or app is deleted. Individual view events, which include the user id, are logs: we start removing them after 90 days. Rejected requests are logs too: we start removing them after 30 days. The clean-up does not run every day, so some lines stay longer. Engagement numbers are kept as daily totals for each story, without user ids, for up to 24 months or until the story or app is deleted. Database backups can hold deleted data longer, until they are overwritten.

As the user id, use a random id, or your own user id if that is random too (for example a UUID). Never use counting numbers, emails, phone numbers or names. In `label`, send no emails, phone numbers or full names. You are responsible for telling your users about view counting in your privacy policy and your App Store privacy answers. See the [service privacy policy](https://storytray.com/privacy).

### Privacy manifest

The package ships a privacy manifest ([PrivacyInfo.xcprivacy](Sources/Player/PrivacyInfo.xcprivacy)). It declares a user id, product interaction (which story was viewed and, with `engagement` on, how far it was watched and whether its button was tapped) and other data (the label), linked to the viewer, used for app functionality and analytics, not used for tracking. All three apply only when there is a user.

## Accessibility

- Story circles, tap areas and player buttons have VoiceOver labels, and each new story is announced. In a story with several parts, the announcement and the tap areas also name the part.
- A Pause button is always available, because stories move on by themselves. The VoiceOver escape gesture closes the player.
- Images are described by the story title, so give every story a clear title.

## Troubleshooting

| Problem | What to check |
| --- | --- |
| Nothing appears | Check that `StoryTray.initialize` is called, and add `onError`. Check that the key is right and that the app has a published story inside its start and end dates |
| `Invalid or missing API key` | Copy the key again, or create a new one in the dashboard |
| `Stories request timed out` | The server did not answer within 15 seconds. Check the connection, and `apiBase` if you set it |
| `Too many requests` | The story list is limited to 120 requests a minute for each app key from one internet address (several phones can share one), and 3,000 a minute for each app key across all your users. Load it less often. Each `showStory` and `getStories` call is one request |
| A link button is missing | The link must start with `http://` or `https://`, name a website, and have no `name@` before it. For a link into your app, list its type in `linkSchemes` |
| Views do not show in the dashboard | Set a user with `setUser`, or `userId` in `initialize` |
| A local test server does not answer | Add `NSAllowsLocalNetworking` under `NSAppTransportSecurity` in the `Info.plist` of your test build only |

## Example app

Open `Example/Example.xcodeproj`, choose an iOS simulator, and put your key in **Product > Scheme > Edit Scheme > Run > Arguments** as the environment variable `STORIES_API_KEY`. Then run. It shows the row in SwiftUI and in UIKit, a field that opens one story by its ID, and a sign-out button. **Open the UIKit screen** opens a sheet with two buttons that open the player and close it in awkward moments: the sheet must stay open. To run on a phone, choose your own team under **Signing & Capabilities**.

`STORIES_VIEWER_ID` sets the user id (the default is an invented one), `STORIES_STORY_ID` fills the ID field, and `STORIES_API_BASE` points the app at your own test server. `STORIES_GROUP_TAGS` (separated by commas) and `STORIES_LANGUAGE` try group tags and languages. Do not commit a real key.

## Development

```sh
xcodebuild test -scheme StoryTray -destination 'platform=iOS Simulator,name=<simulator name>'
```

Replace `<simulator name>` with the name of any simulator you have. The tests use a small fake server on your computer. They need no key.

The tests that need real screens run inside the example app:

```sh
xcodebuild test -project Example/Example.xcodeproj -scheme Example -destination 'platform=iOS Simulator,name=<simulator name>'
```
