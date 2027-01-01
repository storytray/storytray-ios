# Changelog

## 0.1.1

- A video whose connection goes silent is asked for once more, also when the new list has the same link, and goes on at the same place. Only when that brings nothing either, the player says that the story could not load

## 0.1.0

First public version.

- `import StoryTray`, for SwiftUI and UIKit, with nothing to put around your app
- One start, callable any time: `StoryTray.initialize(apiKey:)`, with `setUser` and `clearUser` for sign-in and sign-out
- A row of story circles: `StoryRing` (SwiftUI) and `StoryRingView` (UIKit)
- A full-screen player for image and video stories, also with several pictures or videos in one story (`StoryPart`), with progress bars and a cube turn from one story to the next. A short fade instead with Reduce Motion, mirrored in apps laid out right to left
- Link button, view counting and "seen" state
- `StoryTray.showStory(id)` opens one story by its ID and says why when it cannot
- Your own design: `StoryRingStyle` (size, colors, ring width, corner radius, gap, titles on or off, title font), `StoryFeed` with our player, or `StoryTray.getStories` and `StoryTray.markViewed`
- `StoryPlayer.closeCurrent()` closes the open player, also when the row that opened it is gone
- Engagement numbers (`engagement`): watched to the end, button taps and left early. Off unless you switch it on
- Group tags (`groupTags`): stories made for a group are shown when you pass its tag
- Languages (`language`): story titles and button texts in the viewer's language
- App links (`linkSchemes`): your own link types get the story button. Empty unless you set it
- The user is kept in memory only, and a view is counted once for each story and user while the app runs
- Sign-out: a changed or removed user, another app key or another server closes the open player and empties the row at once
- Limits for safety: `apiBase` must use `https` (plain `http` only for `localhost`, `127.0.0.1` and `10.0.2.2`), no redirects on API calls, errors without keys or viewer ids, size limits for pictures and the story list
- Videos are plain files only: stream lists are refused, and a video redirect follows the same address rule as a picture
- Picture and video links that have run out are replaced by themselves
- Each API call names the package and its version (`x-storytray-sdk: ios/0.1.0`), so that broken versions can be found and stopped. A stopped version (status 426) shows no stories, and the app carries on
- A privacy manifest, an example app and automated tests
- iOS 15 or newer, no third-party packages
