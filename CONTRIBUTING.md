# Contributing to Zefi

Thanks for wanting to help. Small changes are the easiest for me to review, so if in doubt, send less.

## Send a change

1. For anything bigger than a small fix, open an issue first so we can agree on the idea.
2. Fork the repository and create a branch.
3. Make your change and run the tests.
4. Open a pull request. Say what changed and why, and add a before and after picture if it changes the screen.

I read every pull request before it goes in.

## Build and test

You need Apple silicon, macOS 14 or later and Apple's Command Line Tools. There is no Xcode project and there are no packages to install.

```sh
./build.sh          # Builds Zefi.app
./Tests/run.sh      # Downloads, sign-in, uploads and safety
./Tests/window.sh   # Presses the buttons on every screen. A test window opens for a few minutes.
./Tests/bundle.sh   # Checks the finished app
```

The tests use a simulated Google, so you don't need an account to run them. They can't prove that real Google behaves the same way, so try download and sign-in changes with your own account too. [Tests/RELEASE-TEST.md](Tests/RELEASE-TEST.md) lists every case.

## Where things are

| File | What it does |
|---|---|
| `Sources/Drive.swift` | Google sign-in, Drive requests, Keychain |
| `Sources/Downloads.swift` | Download queue, folders, resuming, checks |
| `Sources/Upload.swift` | Uploads and new folders |
| `Sources/Browser.swift` | Places, sorting, filters, selection |
| `Sources/Preview.swift` | Thumbnails, previews, video and audio streaming |
| `Sources/AppScenes.swift` | Window, menus, quitting |
| Other files in `Sources` | The screens |

## Rules that protect people's files

- Never overwrite or delete a file that Zefi didn't create.
- Keep partial downloads so they can resume, and keep existing queues working.
- Sign-in stays read-only. Ask for `drive.file` only when someone first adds something, and for `drive` only when they first move, colour or share something Zefi didn't add.
- Only change what the person asked for. Moves can be undone, and sharing something private asks first.
- Send access tokens only to Google. Keep them out of logs and files.
- Never commit a Google client JSON, a token or anyone's real file names.

## Report a problem

Open an issue with your macOS version, what you did and what happened. Remove private file names, links and email addresses first. If you find a security problem, please report it privately from the repository's **Security** tab instead of opening an issue.
