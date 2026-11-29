<p align="center"><img src=".github/assets/logo.png" width="112" alt="applevision app icon"></p>

<h1 align="center">AppleVision OCR</h1>

<p align="center"><strong>Turn scanned Arabic pages and PDFs into text you can copy and search.</strong></p>

<p align="center">Free for Mac · Reads your pages on your own computer</p>

![AppleVision OCR showing a scanned Arabic page on the left and the text it read on the right](docs/images/full-page.jpg)

## Drop in your pages

Drag in photos, scans, PDFs or a whole folder. Pages are read in the right order (1, 2, 3 … 10, 11), and everything runs on your Mac using Apple's built-in text reading.

## Check the tricky lines

Before saving, the app shows you any line it wasn't sure about, with the scan right next to the text it read. Fix it yourself, or ask Apple Intelligence for a suggestion. Then read through the whole page next to its text and edit anything you like.

<p align="center"><img src="docs/images/review.jpg" width="650" alt="Checking a line of Arabic the app wasn't sure about"></p>

## Save it your way

Get text with the vowel marks (harakat), without them, or both. You can also save a searchable PDF that looks exactly like the original, and translate the result into English with Apple Translation or OpenAI.

## Get started

There's no download yet, so you build it with Xcode (Apple's free app for making Mac apps): open `AppleVisionApp.xcodeproj` and press **Run** (⌘R).

There's also a command-line version:

```bash
swift run applevision ~/Desktop/scans --output ~/Desktop/scans.txt
```

Run `swift run applevision --help` to see every option.
