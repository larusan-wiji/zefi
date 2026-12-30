# Zefi release test

Version 0.3.0 (build 4), tested 30 December 2026 on macOS 27.2, Apple silicon.

**59 backend checks, the language file check, 131 window checks in dark and again in light, and 7 package checks. All pass. K6 was not run this time, because no configured build was made.**

These use a simulated Google. They do not prove that Google itself, or a real Drive, behaves the same way. The sections near the end say what was and was not checked with a real account.

## Run it again
```sh
./Tests/run.sh      # Backend, about 1 minute
./Tests/window.sh   # Every screen in dark and light, about 5 minutes. A test window opens; leave it alone.
./build.sh && ./Tests/bundle.sh   # The finished app
LANGUAGE=es ./Tests/window.sh dark   # Pictures of every screen in Spanish. The checks look for English names, so expect them to fail.
```
Pictures of every screen are saved in `.build-cache/window`. Look through them after a design change: a test can press a button but cannot tell whether it looks right.

## Found and fixed
| Case | Problem | Now |
|---|---|---|
| D11 | Pause All or Resume All with 3,000 files froze the window. In the test build, which is slower than the app, it took over 70 seconds | 0.02 seconds in the same test |
| D9 | Long names with accents or Korean letters could not be saved | Shortened to a length macOS accepts |
| D10 | A file and a folder with the same name: the folder's files failed | Both arrive, one is numbered |
| D12 | Resume All while signed out left downloads waiting for ever | They stay paused until sign-in |
| D13 | Show in Finder did nothing if the file was moved or deleted | Says so |
| D15 | Folders show as a plain name, not a path | Pass |
| D16 | Google Docs, Sheets and Slides save as Office files, alone and in folders, beside existing files | Pass |
| D17 | A Google file too large to export says so and is not retried | Pass |
| D18 | An interrupted export starts again rather than joining parts | Pass |
| B1 | Links without `https://` were refused, and a dead link showed Google's raw error | Opens, or explains |
| A1 | Refusing on Google's page showed `access_denied` | Explained in words |
| M1 | Menu items that could not work did nothing. New Window opened a second window onto the same data | Greyed out. New Window removed |
| V1 | VoiceOver could not read the preview details, and read a dash for files without a size | Both read properly |
| T3 | Signing out did not mention that uploads stop | It does |
| X | A folder that was refreshing while files moved into it could show them twice | Moved files are held until Google's list catches up |
| G19 | The "…" menu for long paths had no name for VoiceOver | Named |
| G5 | In a short window the empty folder page grew past the window, so its dashed edge was cut off | The picture steps aside when there is no room |
| Z2 | In the smallest window the open panel pushed the Transfers button off the toolbar | The window widens before the panel opens, as far as the screen allows |
| Design | Download rows had no hover highlight, single files had a needless Pause All, one icon ignored the accent colour, Settings showed a scroll bar, button shapes and sizes differed | Matched across screens |

## Backend: release cases
| Case | What must happen | Result |
|---|---|---|
| A1 | First sign-in asks only to read, with PKCE, and refuses a forged reply | Pass |
| A2 | An imported client must be a Desktop client and drops the old sign-in | Pass |
| A3 | An expired access token refreshes and the download carries on | Pass |
| A4 | A revoked sign-in pauses the download and it finishes after signing in again | Pass |
| D1 | Folder downloads keep their structure, across pages, and skip what cannot be saved | Pass |
| D2 | Three files download at once, never more | Pass |
| D3 | Empty files and files that were already complete finish | Pass |
| D4 | A file changed in Drive is not joined to the old part | Pass |
| D5 | A folder that cannot be written fails clearly and the rest carry on | Pass |
| D6 | After a relaunch a paused download resumes to the same bytes | Pass |
| D7 | A second copy never replaces the first, and duplicates are skipped | Pass |
| D8 | Removing deletes only the unfinished part, clearing keeps files | Pass |
| D9 | Unsafe and very long names stay inside the chosen folder | Pass |
| D10 | A file and a folder with the same name both arrive | Pass |
| D11 | A folder of 3,000 files queues, pauses and resumes without freezing | Pass |
| D14 | 1,000 small files finish without slowing the window | Pass |
| D12 | Resume All while signed out does not strand downloads | Pass |
| D13 | Showing a file that was moved or deleted says so | Pass |
| B1 | Links open in every Google form, and others are refused | Pass |
| B2 | A slow folder never replaces the one opened after it | Pass |
| B3 | A folder that fails to load explains why and loads on retry | Pass |
| U1 | A folder of 3,000 files uploads, pauses and resumes without freezing | Pass |
| U2 | Signing out stops uploads and says why | Pass |
| S1 | Tokens stay out of the queue file and go only to Google | Pass |

## Backend: earlier checks, run again
- Complete download and checksum
- Byte-range resume
- Server ignoring Range safely restarts
- Wrong byte range rejected, partial file retained
- Checksum mismatch rejected
- Interrupted transfer resumes with original bytes
- Account name and photo load safely and clear on sign-out
- Sign-in cancels, retries and ignores cancelled attempts
- Expired session signs out, temporary failure does not
- Saved tokens never cross OAuth clients
- Dropped connections recover, server retries are limited, progress resets them
- Temporary limits are retried, permanent denials are not
- Name clashes and long names are handled without overwriting
- Unreadable queue is kept, existing queue still loads
- Adding files needs its own permission, requested only when used
- Paused uploads stop and resume from the same point
- Uploads continue after dropped connections and match the original
- Folder uploads keep their structure and create each folder once
- Damaged, refused and cancelled uploads stop safely, folders are created once
- The upload panel sums up progress, time left, order and results
- The upload panel opens, pauses, resumes, cancels, closes and reopens correctly
- Images, PDFs, video, documents and Google Docs preview, and copies are removed
- Thumbnails refresh expired links, load once and stay with Google
- Browsing sorts, filters, selects and goes back
- An active download can be removed directly
- Rejected OAuth client files leave the existing app unchanged
- Moving takes files to the folder, survives Google's limits, and Undo puts them back
- Moves are refused where they cannot work, and ask before sharing or using full access
- Sharing invites, changes roles, opens and closes the link, and folder colours and icons are set
- Files already on this Mac are marked, and downloading them again asks and never overwrites
- Photo and video details read the camera, lens, exposure, size and codec

## Window: every screen, in dark and light
### Sign-in and menus
| Case | What must happen | Result |
|---|---|---|
| W1 | Signed out, the window offers only sign-in | Pass |
| M1 | Menu items that cannot work are greyed out, and there is no New Window | Pass |
| W2 | Downloads works signed out and leads back to sign-in | Pass |
| W3 | Signing in explains what to do next | Pass |
| W4 | Sign-in can be cancelled | Pass |
| W5 | Refusing on Google's page is explained in words | Pass |
| W6 | Signing in shows the account and My Drive | Pass |

### Browsing
| Case | What must happen | Result |
|---|---|---|
| G1 | Folders and files are listed for a screen reader too | Pass |
| G2 | Inside folders there is a path and a Back button | Pass |
| G3 | Back goes up one folder | Pass |
| G4 | The path jumps to any parent | Pass |
| G5 | An empty folder says so | Pass |
| G6 | Search narrows the list and the count | Pass |
| G7 | A search without results says so | Pass |
| G8 | Filtering by kind works | Pass |
| G9 | Sorting by size keeps folders first | Pass |
| G10 | Selecting shows how many, how big, and where it goes | Pass |
| G11 | Escape clears the selection | Pass |
| G12 | Command-A selects everything | Pass |
| G13 | A Google Doc can be downloaded, as a Word file | Pass |
| G14 | The list shows name, kind, date and size | Pass |
| G15 | Shared has no plus button | Pass |
| G16 | The plus button returns in My Drive | Pass |
| G17 | A slow folder shows that it is loading | Pass |
| G18 | The path ends with the folder on screen | Pass |
| G19 | A long path stays on one line | Pass |

### Adding folders and files
| Case | What must happen | Result |
|---|---|---|
| P1 | The plus menu offers all three choices | Pass |
| P2 | The first time asks before Google does | Pass |
| P3 | Continue asks Google for the extra permission | Pass |
| P4 | After approval it goes straight to naming, and a name is required | Pass |
| P5 | The new folder is made and appears | Pass |
| P6 | File Upload in the File menu opens the picker and names the folder | Pass |
| P7 | Folder Upload in the File menu opens the picker and names the folder | Pass |
| P8 | View-only folders have no plus button | Pass |
| P9 | An empty view-only folder does not offer to add files | Pass |
| P10 | A new folder can have a colour and an icon | Pass |
| P11 | The folder is made with them | Pass |

### Opening links
| Case | What must happen | Result |
|---|---|---|
| L0 | Open Link is on the Shared page, not among the places | Pass |
| L1 | Open Link waits for a link | Pass |
| L2 | Other websites are refused | Pass |
| L3 | A dead link is explained | Pass |
| L4 | A folder link opens under its own name and stays in the sidebar as Linked | Pass |
| L5 | A file link opens its preview | Pass |
| L6 | Every sidebar name is one or two words | Pass |

### Previews
| Case | What must happen | Result |
|---|---|---|
| V1 | A photo opens with its camera, lens, exposure and Download | Pass |
| V2 | Details can be hidden | Pass |
| V3 | The right arrow key moves on | Pass |
| V4 | Space closes the preview | Pass |
| V5 | Video plays in the window | Pass |
| V6 | A PDF opens | Pass |
| V7 | A Google Doc opens, and offers a Word download | Pass |
| V8 | Text and Office files open | Pass |
| V9 | A very large preview asks first | Pass |
| V10 | A protected file says why it cannot open | Pass |
| V11 | Other files say so and can be downloaded | Pass |
| V12 | The back arrow closes the preview | Pass |
| V13 | A video shows its codec, frame rate and resolution | Pass |

### Downloads page
| Case | What must happen | Result |
|---|---|---|
| D20 | Download queues the selection and opens the panel beside the files | Pass |
| D21 | Pause All in the menu pauses, and the page offers Resume All | Pass |
| D22 | Resume All starts them, with speed and time left | Pass |
| D23 | Downloads are grouped by what they need | Pass |
| D24 | One download can pause alone | Pass |
| D25 | Removing an unfinished download asks first | Pass |
| D26 | Removing deletes only that part | Pass |
| D28 | With one download left, only its own buttons show | Pass |
| D27 | Clear List keeps the files | Pass |
| D30 | A download can pause in the panel | Pass |
| D31 | Closing keeps downloads going, with the Transfers button last in the toolbar | Pass |
| D32 | And the button brings the panel back | Pass |

### Already on this Mac
| Case | What must happen | Result |
|---|---|---|
| H1 | Files already on this Mac are marked, even after clearing the list | Pass |
| H2 | Selecting one says so | Pass |
| H3 | Downloading it again asks first | Pass |
| H4 | Skipping downloads nothing | Pass |
| H5 | Download Again adds a second copy and keeps the first | Pass |

### Transfers panel
| Case | What must happen | Result |
|---|---|---|
| U10 | The upload panel stays away until it is needed | Pass |
| U11 | Adding files opens the panel, beside a paused download | Pass |
| U12 | Pause All stops every upload | Pass |
| U13 | Resume All starts them again | Pass |
| U14 | One file can pause alone | Pass |
| U15 | One file can be cancelled | Pass |
| U16 | The panel steps aside for a preview | Pass |
| U17 | And comes back after it | Pass |
| U18 | Closing keeps uploads going, with a button to bring it back | Pass |
| U19 | Show Transfers brings the panel back | Pass |
| U20 | The end result is clear | Pass |
| U21 | Closing afterwards leaves nothing behind | Pass |

### Drag and drop, and moving
| Case | What must happen | Result |
|---|---|---|
| X1 | Over the page, files from the Mac say where they will go | Pass |
| X2 | Over a folder, they will go into that folder | Pass |
| X3 | Dropping uploads into that folder | Pass |
| X4 | A dragged file says where it will move | Pass |
| X5 | A file cannot be dropped where it already is | Pass |
| X6 | The first move explains full access before Google does | Pass |
| X7 | Continue asks Google for full access | Pass |
| X8 | After approval the move finishes and can be undone | Pass |
| X9 | Undo brings it back | Pass |
| X10 | Several files move together | Pass |
| X11 | Moving into a shared folder asks first | Pass |
| X12 | Cancelling moves nothing | Pass |
| X13 | Waiting over a folder opens it | Pass |
| X14 | The empty folder says what will arrive | Pass |
| X15 | And it arrives there | Pass |
| X16 | The path above the files takes drops too | Pass |
| X17 | And moves files up | Pass |
| X18 | My Drive in the sidebar takes drops | Pass |
| X19 | And moves files there | Pass |
| X20 | A folder cannot go into itself | Pass |
| X21 | A refused file comes back with a reason | Pass |
| X22 | A view-only folder says it cannot take files | Pass |
| X23 | In the list, dropping on a folder's row moves there | Pass |
| X24 | Command-Z undoes a move | Pass |

These drops are made by the test, not a real mouse. A real drag starts and shows its name card; a real drop has not been tried.

### Sharing, colours and icons
| Case | What must happen | Result |
|---|---|---|
| Y1 | Share shows who can open a file | Pass |
| Y2 | Copy Link copies it | Pass |
| Y3 | An unfinished address cannot be sent | Pass |
| Y4 | An invited person appears as a viewer | Pass |
| Y5 | The file then counts as shared | Pass |
| Y6 | Folder colours come from Google, with icons beside them | Pass |
| Y7 | The folder takes the new colour and icon | Pass |

### Settings
| Case | What must happen | Result |
|---|---|---|
| T1 | Settings shows the account, storage, access and save folder | Pass |
| T2 | The client import is hidden in a configured build | Pass |
| T5 | The save folder is a simple name, not a path | Pass |
| T3 | Signing out asks first and says what stops | Pass |
| T4 | Cancelling keeps the sign-in | Pass |

### Smallest window
| Case | What must happen | Result |
|---|---|---|
| Z1 | The window cannot get too small to use | Pass |
| Z2 | The plus button, Transfers button and panel still fit at the smallest size | Pass |

### Problems, quitting and privacy
| Case | What must happen | Result |
|---|---|---|
| E1 | Offline, a folder explains the problem | Pass |
| E2 | Try Again works once the connection is back | Pass |
| E3 | Problems stay until dismissed | Pass |
| Q1 | Quitting during an upload asks first | Pass |
| Q2 | Signing out clears the account, files and uploads | Pass |
| Q3 | Downloaded files stay on the Mac | Pass |
| S2 | The window never sent a token outside Google | Pass |

## Finished app package
| Case | What must happen | Result |
|---|---|---|
| K1 | Name, version and minimum macOS are set | Pass |
| K2 | The app icon is included | Pass |
| K3 | The signature is valid (a local signature, not Apple's) | Pass |
| K4 | Built for macOS 14 and later on Apple silicon and Intel | Pass |
| K5 | Only the app, icon, language files and Google client are inside | Pass |
| K6 | The Google client holds only its ID and secret, never a user token | Not run (no configured build) |
| K7 | The source folder holds no credentials | Pass |
| K8 | English and every language in Localization are inside | Pass |

## Language files
`Tests/strings.sh`, run by `Tests/run.sh`, compiles Zefi and lists every string the screens use. English must have all of them, and every translation must keep the same `%@` and `%lld` placeholders. The backend tests read the English files, so plural forms such as "1 item" are checked too.
| Language | Result |
|---|---|
| English | All strings, the default |
| Spanish | All strings, with its own plural forms. Seen on every screen the window test reaches in Spanish |

## Checked with a real account in this build
| Case | Result |
|---|---|
| The saved sign-in survives a new build, after macOS asks for the Mac password | Pass |
| My Drive lists its files, with thumbnails, account photo and downloaded marks | Pass |

## Still to check by hand with a real account
Tick these before giving Zefi to anyone.
- [ ] Sign out, then sign in again. Cancel once on the way.
- [ ] Download a large file, turn Wi-Fi off for a minute, turn it on, and open the finished file.
- [ ] Quit during a download, reopen, press Resume, and open the finished file.
- [ ] Download a shared folder with folders inside it.
- [ ] Upload a large file: pause, resume, then turn Wi-Fi off and on.
- [ ] Upload a folder, and drag a file into a shared folder you can edit.
- [ ] Right-click a file and use each item.
- [ ] Run Zefi on a Mac with macOS 14 or 15. It was only run on macOS 27.2. The toolbar, sidebar and panel are drawn differently there.
- [ ] Sign in and download a file on an Intel Mac. The app is built for Intel, but has never run on one.
- [ ] Download a real Google Doc, Sheet and Slides file, and open each in Word, Excel and PowerPoint or Pages, Numbers and Keynote.
- [ ] Switch the Mac to Spanish, open Zefi, and look for English or cut-off text.
- [ ] Drag a file onto a folder with the real mouse, then press Undo.
- [ ] Move a file Zefi didn't add, and read Google's full access page before agreeing.
- [ ] Give a folder a colour and an icon. Check the colour at drive.google.com, and the icon after quitting and reopening Zefi.
- [ ] Open Share on a file and copy its link. Don't invite anyone while testing.
- [ ] Open a phone photo and a phone video, and check the camera, lens and codec.
- [ ] Download a file you already have, and check that Zefi asks and keeps the first copy.

## Known limits, not faults
- The local signature makes macOS ask for the Mac password after every new build, and warn on other Macs. An Apple Developer ID signature and notarization remove both.
- Google's testing mode allows only listed test users. A public release needs Google's verification.
- Uploads stop when Zefi quits. Downloads wait, paused, until you press Resume.
