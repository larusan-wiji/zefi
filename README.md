<div align="center">

<img src="docs/icon.png" width="112" alt="Zefi app icon">

# Zefi

### Big files. Bad Wi-Fi. No problem.

Zefi downloads huge files and folders from Google Drive to your Mac.<br>
If the connection drops, it picks up right where it left off.

![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-black)
![Apple silicon](https://img.shields.io/badge/Apple-silicon-black)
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

When a file finishes, Zefi checks it against what Drive says it should be. It never replaces something that's already on your Mac. If the name is taken, the new file gets a number.

You can also look before you download. Photos, PDFs, documents, video and audio all open inside the app.

<img src="docs/preview.png" alt="A photo preview with its size and details">

And if you need to send something the other way, you can upload files or whole folders, and pause them too.

## What Zefi can and can't see

Your Mac talks straight to Google. I don't run a server, there are no analytics, and there's no Zefi account to create.

When you sign in, Zefi asks for read-only access. It asks for one more permission the first time you upload something, and even then it can't change or delete files it didn't add. Your sign-in is stored in your Mac's Keychain.

## Setup

You'll need a Mac with Apple silicon, running macOS 14 or later.

I'll be honest, this is the fiddly part. Zefi doesn't come with a Google sign-in of its own yet, so you make one for yourself. It's free and you only do it once.

### 1. Build the app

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
5. Go to **Data Access**, click **Add or remove scopes**, add these two and save:
   ```text
   https://www.googleapis.com/auth/drive.readonly
   https://www.googleapis.com/auth/drive.file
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

- Google Docs, Sheets and Slides open as previews, but you can't download them.
- It works with one Google account at a time.
- There's no Intel version.
- Uploads stop if you quit the app. Downloads wait for you to press Resume.

Google's own download limits still apply. Zefi doesn't try to get around them.

## Want to help?

Please do. Anything on the list above would be a good place to start, and so would a bug report or a translation. [CONTRIBUTING.md](CONTRIBUTING.md) explains how to build it, test it and send me a change.

If Zefi saved you some time, a star helps other people find it.

## License

[MIT](LICENSE). Use it, change it, share it.

Zefi is an independent project. It isn't made or endorsed by Google. Google Drive is a trademark of Google LLC.
