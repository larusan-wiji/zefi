<div align="center">

<img src="docs/icon.png" width="112" alt="Zefi app icon">

# Zefi

### Big files. Bad Wi-Fi. No problem.

Zefi downloads huge files and folders from Google Drive to your Mac.<br>
If the connection drops, it picks up right where it left off.

[![Download Zefi for Mac](https://img.shields.io/badge/Download_for_Mac-0A84FF?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/larusan-wiji/zefi/releases/latest/download/Zefi.dmg)

![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-black)
![Apple silicon and Intel](https://img.shields.io/badge/Mac-Apple_silicon_%7C_Intel-black)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138)
[![MIT license](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<img src="docs/browse.png" alt="Zefi showing folders, photos and videos from Google Drive">

</div>

## Problem

I use Google Drive all the time, and it's great for storing and sharing files. Zefi is for one moment: when you want a really big file or folder on your Mac.

A browser can't download a folder as it is, so Drive packs it into zips for you. That works well for most folders. With a very large one, you can end up with several zips of about 2 GB each to unpack and put back together. And if the Wi-Fi drops near the end, you may have to start that part again.

Google's own desktop app is a good choice if you want your Drive on your Mac every day. Sometimes you just need one file or folder somebody sent you.

## Solution

So I made Zefi, a small app that works alongside Drive for exactly that.

Pick files or folders, or paste a Drive link, and Zefi downloads the actual files in the same folders they were in, so there's nothing to unpack. If your connection drops, it waits and carries on from where it stopped. If you quit halfway, open it again and press Resume.

<img src="docs/downloads.png" alt="Three large videos downloading at once, with speed and time left">

When a file finishes, Zefi checks it against what Drive says it should be. Files you already have get a green tick, and Zefi asks before downloading them twice. It never replaces something that's already on your Mac. If the name is taken, the new file gets a number.

Google Docs, Sheets and Slides come down as Word, Excel and PowerPoint files, and Drawings as PDFs, so you can open them without Google.

You can also look before you download. Photos, PDFs, documents, video and audio all open inside the app. Photos show the camera, lens and exposure, and videos show their resolution, codec and frame rate.

<img src="docs/preview.png" alt="A photo preview with its size and details">

And if you need to send something the other way, you can upload files or whole folders, and pause them too. Drop them straight onto a folder and that's where they go.

You can tidy up while you're there. Drag files between folders, undo it if you change your mind, give a folder a colour and an icon, or share something with somebody.

## What Zefi can and can't see

Your Mac talks straight to Google. I don't run a server, there are no analytics, and there's no Zefi account to create.

When you sign in, Zefi asks for read-only access, and that's all it needs for downloading. It asks for one more permission the first time you upload something, and even then it can't change files it didn't add.

Moving, colouring or sharing something that was already in your Drive needs full access. Google has no smaller permission for that. Zefi asks only when you first try one of those, and you can say no and keep using the rest. It has no delete button. Your sign-in is stored in your Mac's Keychain.

## Setup

You'll need a Mac running macOS 14 or later. Zefi is built for both Apple silicon and Intel, though nobody has tried it on an Intel Mac yet.

I'll be honest, this is the fiddly part. Zefi doesn't come with a Google sign-in of its own yet, so you make one for yourself. It's free and you only do it once.

### The quick way: let Claude Code or Codex help

If you use [Claude Code](https://claude.com/claude-code) or [Codex](https://openai.com/codex/), paste this in. It does the building and walks you through the Google part one step at a time.

```text
Help me set up Zefi, an open-source Mac app for downloading big files from Google Drive.
Repository: https://github.com/larusan-wiji/zefi

1. Check that this Mac has macOS 14 or later and Apple's Command Line Tools.
   If the tools are missing, tell me how to install them and wait.
2. Clone the repository and read README.md and build.sh before you run anything.
3. Walk me through "Make your own Google sign-in" in the README, one step at a time.
   Wait for me after each step. I'll do everything in Google myself, in my own browser.
4. Ask me for the path of the JSON file I downloaded. Don't open it, print it, copy it into
   the repository or commit it.
5. Build Zefi with that file:
   ZEFI_OAUTH_CLIENT_JSON="/path/to/my-client.json" ./build.sh
6. Check the app with ./Tests/bundle.sh, then open Zefi.app.
7. Tell me to click "Sign in with Google" and finish in my browser.

Never ask me for a password, a code or a token. If something fails, show me the error and
explain it simply before you try a fix.
```

You still do the Google steps and the sign-in yourself, so your account stays in your hands.

Would you rather do it by hand? Carry on below.

### 1. Get the app

[Download Zefi.dmg](https://github.com/larusan-wiji/zefi/releases/latest/download/Zefi.dmg), open it and drag Zefi into Applications.

The first time you open Zefi, macOS will block it, because I don't have an Apple Developer signature yet. If you're happy to trust it:

1. Try to open Zefi once and close the warning.
2. Go to **System Settings > Privacy & Security** and scroll down to the message about Zefi.
3. Click **Open Anyway**.

Would you rather not trust a download? That's fair. Build it yourself, and you can read every line first:

```sh
git clone https://github.com/larusan-wiji/zefi.git
cd zefi
./build.sh
open Zefi.app
```

If your Mac says the developer tools are missing, run `xcode-select --install` and try again. You don't need the full Xcode.

### 2. Make your own Google sign-in

1. [Create a project](https://console.cloud.google.com/projectcreate) in Google Cloud. Call it anything.
2. Turn on the [Google Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com) for it.
3. Open [Google Auth platform](https://console.cloud.google.com/auth/overview) and click **Get started**. Fill in an app name and your email, and pick **External** when it asks about the audience.
4. Go to **Audience** and add your own Google address under **Test users**. If you skip this, Google won't let you in.
5. Go to **Data Access**, click **Add or remove scopes**, add these three and save. If you only want to download and upload, leave out the last one:
   ```text
   https://www.googleapis.com/auth/drive.readonly
   https://www.googleapis.com/auth/drive.file
   https://www.googleapis.com/auth/drive
   ```
6. Go to **Clients**, click **Create client**, choose **Desktop app**, and download the JSON file it gives you.

Keep that JSON file to yourself, and don't commit it anywhere.

### 3. Sign in

Open Zefi, click **Open Settings**, then **Import JSON…**, and choose the file. Now click **Sign in with Google** and finish in your browser.

Google will warn you that it hasn't verified the app. That's normal here, because the app it's talking about is the one you just made.

While your Google project is in testing, Google also signs you out every 7 days. Sign in again and your downloads can carry on.

<details>
<summary>Would you rather not import the file each time you set up a Mac?</summary>

You can build Zefi with your sign-in already inside. Don't share that copy publicly.

```sh
ZEFI_OAUTH_CLIENT_JSON="/path/to/your-client.json" ./build.sh
```

</details>

## What it doesn't do yet

- Google only exports Docs, Sheets and Slides up to 10 MB. Download bigger ones from Drive itself.
- It works with one Google account at a time.
- It speaks English and Spanish so far.
- Uploads stop if you quit the app. Downloads wait for you to press Resume.

Google's own download limits still apply. Zefi doesn't try to get around them.

## Want to help?

Please do. Anything on the list above would be a good place to start, and so would a bug report or a [translation](CONTRIBUTING.md#translate-zefi). [CONTRIBUTING.md](CONTRIBUTING.md) explains how to build it, test it and send me a change.

If Zefi saved you some time, a star helps other people find it.

## License

[MIT](LICENSE). Use it, change it, share it.

Zefi is an independent project. It isn't made or endorsed by Google. Google Drive is a trademark of Google LLC.
