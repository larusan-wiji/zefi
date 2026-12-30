# Contributing to Zefi

Thanks for wanting to help. Small changes are the easiest for me to review, so if in doubt, send less.

## Send a change

1. For anything bigger than a small fix, open an issue first so we can agree on the idea.
2. Fork the repository and create a branch.
3. Make your change and run the tests.
4. Open a pull request. Say what changed and why, and add a before and after picture if it changes the screen.

I read every pull request before it goes in.

## Build and test

You need a Mac with macOS 14 or later and Apple's Command Line Tools. There is no Xcode project and there are no packages to install. `build.sh` makes one app for both Apple silicon and Intel Macs.

```sh
./build.sh          # Builds Zefi.app
./Tests/run.sh      # Downloads, sign-in, uploads, safety and the language files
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
| `Localization` | Zefi's text in each language |

## Translate Zefi

Zefi's text lives in `Localization`, one folder per language. English is the default, and Spanish is there as an example. You don't need to write code to add a language.

1. Copy `Localization/en.lproj` to a folder named after your language's code, such as `fr.lproj` or `pt-BR.lproj`.
2. In `Localizable.strings`, change the text to the right of each `=` and leave the left side as it is. Keep every `%@` and `%lld`: Zefi puts a name or a number there. If your language needs them in another order, number them, like `%2$@ … %1$@`.
3. `Localizable.stringsdict` holds the sentences that change with a number, like "1 item" and "2 items". Fill in the forms your language uses (`one`, `few`, `many` and `other`). Spanish adds a few that English doesn't need, so it's a good example.
4. Run `./Tests/strings.sh`. It lists anything missing and any placeholder that doesn't match.
5. Build Zefi and open it in your language: `./build.sh`, then `open Zefi.app --args -AppleLanguages '(fr)'`. `LANGUAGE=fr ./Tests/window.sh` takes a picture of every screen in `.build-cache/window`.

If you'd rather not use Git, open an issue with your language and I'll set up the files for you.

### When you change text in the code

Write it in English inside `Text`, `Button`, `Label` or `String(localized:)`, never by joining words in code, so translators get whole sentences. Then run `./Tests/strings.sh --update` to add it to the English file. Other languages show the English until someone translates it, and the check lists what they're missing.

## Rules that protect people's files

- Never overwrite or delete a file that Zefi didn't create.
- Keep partial downloads so they can resume, and keep existing queues working.
- Sign-in stays read-only. Ask for `drive.file` only when someone first adds something, and for `drive` only when they first move, colour or share something Zefi didn't add.
- Only change what the person asked for. Moves can be undone, and sharing something private asks first.
- Send access tokens only to Google. Keep them out of logs and files.
- Never commit a Google client JSON, a token or anyone's real file names.

## Report a problem

Open an issue with your macOS version, what you did and what happened. Remove private file names, links and email addresses first. If you find a security problem, please report it privately from the repository's **Security** tab instead of opening an issue.
