# TidyReview

TidyReview is a local Mac app for reviewing duplicate files and finding homes for items left on your Desktop, in Downloads or in another folder you choose.

## Download for Mac

[Download TidyReview for macOS](https://github.com/beaunaylor-hash/TidyReview/releases/latest/download/TidyReview.zip) · [Release notes](https://github.com/beaunaylor-hash/TidyReview/releases/latest)

Requires macOS 13 or later. The ZIP contains a universal app for Apple silicon and Intel Macs. Unzip it, drag TidyReview into Applications and open it.

Version 0.1.0 has an ad hoc signature and has not been notarized by Apple. macOS may ask you to approve the first launch. See [Apple’s guide to opening downloaded apps](https://support.apple.com/en-gb/102445).

## Use it

1. Open TidyReview, choose the folders to review and click **Scan folders**. Include a project folder if you want its folders and filenames to inform suggestions.
2. Open **Duplicates** to see files with matching contents, even if someone renamed a copy. Each group has a keeper. You can change it, select extras, then confirm **Move to Trash**. You can recover trashed files through Finder.
3. Open **Loose files** to see items directly inside each selected folder. Click a suggested folder to change it. Select the moves you want and click **Move selected**. **Undo last move** returns the last batch during the same session.

For example, if a project folder contains earlier Atlas mixes, TidyReview can suggest that folder for an Atlas mix left in Downloads. It looks at folder names, existing filenames and file types. If no project folder stands out, it can suggest a standard folder such as Pictures or Music. You can also choose a destination yourself.

## How comparison works

Scanning reads files locally. The app groups files by size before comparing their contents with streaming SHA-256. Hard links count as one file. Hidden entries, symbolic links, package contents and common system or dependency folders are skipped during enumeration. The scanner skips cloud files marked as undownloaded or dataless. Files with a nonempty Mac resource fork are excluded from duplicate comparison.

Copies can have different names, tags, permissions or other metadata. The extra-copy total measures file lengths. Actual disk space recovered depends on filesystem sharing and when you empty Trash. Before trashing an extra, TidyReview rechecks the contents and identity of both files. Filing uses same-volume moves and refuses filename collisions or files changed since scanning.

## Build locally

Requires macOS 13 or later and Apple Command Line Tools or Xcode with Swift 5.7 or later. The build uses Apple frameworks and targets the architecture of the build machine.

```sh
bash test.sh
bash build.sh "$HOME/Applications"
open "$HOME/Applications/TidyReview.app"
```

Set `TIDYREVIEW_UNIVERSAL=1` to build both architectures. The build also creates `.build/TidyReview.zip`. The default build is ad hoc signed for local use. The tests create a temporary folder and exercise duplicate detection, suggestion ranking, filing, undo, collision handling and recovery of a disposable file from Trash.

Released under the [MIT license](LICENSE).
