# Notification Vault

Saves every notification that arrives on your Android phone, so you can browse, search and filter
them later, even after they were dismissed or the sender deleted the message.

Everything stays on the phone: no internet permission, no analytics, no backup.

## Download

**[Download the latest APK](https://github.com/angadEdulab1/notification-vault/releases/latest/download/notification-vault.apk)**
(Android 8.0 or later, 64-bit ARM). Install a newer version over the old one; the saved data is kept.
Then follow [Set up the phone](#set-up-the-phone).

## Build

Needs Flutter (stable) and the Android SDK (API 36). Android 8.0 or later on the phone.

```
flutter pub get
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64
```

The APK is written to `build/app/outputs/flutter-apk/app-release.apk`.

### Signing

The release build is signed with `android/release.jks`, using the passwords in
`android/key.properties`. Both are git-ignored. **Back up both files somewhere safe**: an update
signed with another key cannot be installed over the app, and uninstalling deletes the vault.

To make a new key on another computer:

```
keytool -genkeypair -keystore android/release.jks -alias vault -keyalg RSA -keysize 4096 -validity 20000
```

and create `android/key.properties`:

```
storeFile=release.jks
storePassword=...
keyAlias=vault
keyPassword=...
```

## Install

```
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

## Set up the phone

1. Open the app and tap **Open settings** under *Notification access*, then turn it on for
   Notification Vault. Android never lets an app do this by itself.
   If the switch is greyed out ("Restricted setting"), which can happen on Android 13 and later when
   the APK was opened from a file manager: go to App info > three-dot menu > *Allow restricted
   settings*, then try again.
2. Tap **Exclude from optimisation** and allow it.
3. On Oppo, OnePlus and Realme: tap **Open app settings** > *Battery usage*, and allow auto-launch
   and background activity. Without this, ColorOS may stop the capture.

## Choose which apps are saved

Tap the switch icon on the home screen (or Settings > *Choose apps*) to see all installed apps. On
means the app's notifications are saved and shown. Off means new ones are not saved, and old ones are
hidden until you turn it on again. *Turn all off* in the menu lets you start from nothing and turn on
only the apps you want.

## Chats, stars and opening the app

- A chat is one row on the home screen; tap it to read all its saved messages. Tap a message to star,
  copy or delete it. Search results and the *Starred* filter show single messages.
- The search button inside a chat searches only that chat.
- On the home screen, swipe a row right to delete it (with a few seconds to undo) and left to star it.
  Deleting a chat row deletes all its saved messages.
- Starred notifications are never auto-deleted. *Delete all* does delete them.
- The open button goes to the exact chat or page while the notification is still showing. After that
  Android no longer knows the target, so it opens the app itself.

## How it works

- `CaptureService.kt` is a `NotificationListenerService`. Android runs it whether or not the app is
  open, and it writes directly to SQLite.
- `VaultDb.kt` holds the whole schema (versioned with `PRAGMA user_version`) and all SQL. SQLite is
  bundled with the app because Android's own copy does not guarantee FTS5.
- The Flutter UI (`lib/`) reaches the same `VaultDb` through a method channel (`lib/vault.dart`)
  and refreshes on an event channel. It does not open the file itself: two copies of SQLite in one
  process can corrupt a database.
- Each chat message is one row, identified by chat, sender, time and text, so an app repeating old
  messages in an update adds nothing. Other notifications are saved again only if their content
  changed, or if they come back after being dismissed.

## Limits

- It can only save what was in a notification. Muted chats, a chat you have open, and messages that
  arrived before access was granted are not captured. Media is saved as its description, not the file.
- Not saved by design: ongoing notifications (music, downloads, calls in progress), group summaries
  and the app's own.
- Nothing is captured after a restart until the phone is unlocked once.
- "Force stop" in App info stops the capture until you open the app again.
- From Android 15, the system may hide one-time codes from apps like this one.
- The database is protected by Android's app sandbox and the phone's own encryption, not by a
  separate password. Exported files are plain text: keep them safe.
