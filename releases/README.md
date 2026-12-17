# MarkiNotes releases

## MarkiNotes 0.1.0 for macOS

[Download the ZIP](https://github.com/mauriville/markinotes_app/raw/refs/heads/main/releases/MarkiNotes-0.1.0-macOS.zip) for macOS 14 or later. The same app runs on Apple silicon and Intel Macs.

1. Unzip the download and move **MarkiNotes.app** to **Applications**.
2. Open MarkiNotes. This build is ad-hoc signed and isn't notarized. If macOS blocks it, open **System Settings → Privacy & Security**, find the MarkiNotes notice, and choose **Open Anyway**. On macOS 14, you can also try Control-clicking MarkiNotes in Finder and choosing **Open**.

Only approve the app if you recognize the download. To verify it, save the [checksum file](MarkiNotes-0.1.0-macOS.zip.sha256) alongside the ZIP and run this from their folder:

```sh
shasum -a 256 -c MarkiNotes-0.1.0-macOS.zip.sha256
```

## Package a new version

1. Install Git LFS and run `git lfs install --local`.
2. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in [`branding/Version.xcconfig`](../branding/Version.xcconfig).
3. Run `make release-mac` from the repository root. Verify the ZIP and test the extracted app.
4. Update the version and download links in this file, the [root README](../README.md), and [`docs/index.html`](../docs/index.html). Stage the ZIP and its checksum; `git lfs ls-files` should list the ZIP.
5. Commit and push. The Git LFS pre-push hook uploads the ZIP; the checksum stays in Git. The direct download link works once the commit and its LFS object are on GitHub.
