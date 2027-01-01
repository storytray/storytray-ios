# StoryTray for iPhone (Swift)

Show tap-through stories in your app: a row of story circles and a full-screen player.
You upload images and videos in the StoryTray dashboard, and your app shows the ones that are live.

- Image and video stories with progress bars, also several pictures or videos in one story, with a cube turn from one story to the next
- Tap to go back or forward, hold to pause, swipe down to close
- Optional link button, view counting, "seen" rings and engagement numbers (watched to the end, button taps, left early; off unless you switch it on)
- Open one story by its ID from anywhere, or make your own design: style our row, draw your own, or draw everything
- Works from SwiftUI and from UIKit, with nothing to put around your app
- No third-party packages

**Status:** early version (0.1.1). It has automated tests. VoiceOver and large text are not tested yet.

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

If your app has a type of its own called `Story`, write `StoryTray.Story` where you mean ours.

## Quick start

In the examples, `storiesApiKey` stands for your own app key, and `user.storiesId` for your own random id of the person who is signed in.

Start the SDK and say who the user is, from the main thread. In a UIKit app, call `StoryTray.initialize` in `application(_:didFinishLaunchingWithOptions:)`.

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

Then add the ready-made row. It needs no arguments:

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

In UIKit the row is `StoryRingView`: set its top and both sides, and it knows its own height.

## Open one story by its ID

Copy the story's ID from the dashboard and call `showStory` from anywhere in your app:

```swift
Task { @MainActor in
    let result = await StoryTray.showStory(storyId)
    if !result.shown { print(result) }
}
```

When a story did not open, `result.reason` says why.

## Make it your own

Style the ready row:

```swift
var style = StoryRingStyle()
style.size = 84
style.cornerRadius = 20
style.gap = 24
style.ringColor = .systemPink

StoryRing(style: style)          // SwiftUI
StoryRingView(style: style)      // UIKit
```

- **Your own row, our player:** `StoryFeed` and `storyPlayer`, see [the guide](GUIDE.md#2-your-own-row-our-player).
- **Everything your own:** `StoryTray.getStories` and `StoryTray.markViewed`, see [the guide](GUIDE.md#3-everything-your-own).

## Video

Video stories need no setup. Use plain MP4 or MOV files; stream lists (HLS, DASH) are not played.

## Good to know

- The app key can be read from your app, so it is not a secret login.
- Use random user ids, never emails, phone numbers, names or counting numbers.
- Without a user, no view is counted. The package does not save the user: pass it on each start of your app.
- Tell your users about view counting in your privacy policy and your App Store privacy answers. See the [service privacy policy](https://storytray.com/privacy).
- Engagement numbers are off until you pass `engagement: true` to `StoryTray.initialize`. Before you do, tell your users in your privacy policy.
- A stopped version of the package (status 426) shows no stories until you update the package.

## Troubleshooting

| Problem | What to check |
| --- | --- |
| Nothing appears | Check that `StoryTray.initialize` is called. Pass `onError` to `StoryTray.initialize` to see the reason. Check that the key is right and that the app has a published story inside its start and end dates |
| `Invalid or missing API key` | Copy the key again, or create a new one in the dashboard |
| `Stories request timed out` | The server did not answer within 15 seconds. Check the connection, and `apiBase` if you set it |
| A link button is missing | The link must start with `http://` or `https://`, name a website, and have no `name@` before it. For a link into your app, list its type in `linkSchemes` |
| Views do not show in the dashboard | Set a user with `setUser`, or `userId` in `initialize` |

## Full guide and license

All options, limits and more are in the [full guide](GUIDE.md).

MIT license. See LICENSE.
