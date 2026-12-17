# MarkiNotes releases

## MarkiNotes 0.1.0 for macOS

[Download the ZIP](https://github.com/mauriville/markinotes_app/raw/refs/heads/main/releases/MarkiNotes-0.1.0-macOS.zip) for macOS 14 or later. The same app runs on Apple silicon and Intel Macs.

1. Unzip the download and move **MarkiNotes.app** to **Applications**.
2. Open MarkiNotes. This build is ad-hoc signed and isn't notarized. If macOS blocks it, open **System Settings → Privacy & Security**, find the MarkiNotes notice, and choose **Open Anyway**. On macOS 14, you can also try Control-clicking MarkiNotes in Finder and choosing **Open**.

Only approve the app if you recognize the download. To verify it, save the [checksum file](MarkiNotes-0.1.0-macOS.zip.sha256) alongside the ZIP and run this from their folder:

```sh
shasum -a 256 -c MarkiNotes-0.1.0-macOS.zip.sha256
```

## MarkiNotes 0.1.0 for Windows

Requires Windows 11 22H2 (build 22621) or newer on x64 and the WebView2 Evergreen Runtime. No separate .NET or Windows App SDK install is needed.

- **[Download the installer](https://github.com/mauriville/markinotes_app/raw/refs/heads/main/releases/MarkiNotes-0.1.0-Windows-x64-Setup.exe)** (26 MiB, [SHA-256](MarkiNotes-0.1.0-Windows-x64-Setup.exe.sha256)). Setup installs for the current user in `%LOCALAPPDATA%\Programs\MarkiNotes` by default, without administrator privileges. Launch from Start and uninstall from **Settings → Apps → Installed apps**.
- **[Download the portable ZIP](https://github.com/mauriville/markinotes_app/raw/refs/heads/main/releases/MarkiNotes-0.1.0-Windows-x64.zip)** (36 MiB, [SHA-256](MarkiNotes-0.1.0-Windows-x64.zip.sha256)). Extract the entire ZIP and run `MarkiNotes.exe` inside the extracted folder. Keep its adjacent files and folders together. Delete the extracted folder to remove the app.

The Windows build is unsigned. If SmartScreen warns you, verify the download first. If you trust it and Windows offers the option, choose **More info → Run anyway**. For the ZIP, you can also check **Unblock** in the ZIP's Properties before extracting, if Windows shows that option.

Both builds store preferences in `%LOCALAPPDATA%\MarkiNotes`. Uninstalling or deleting the portable folder leaves preferences and vaults in place.

To verify either download, save its `.sha256` file next to it and compare the published hash with PowerShell's output:

```powershell
Get-FileHash .\MarkiNotes-0.1.0-Windows-x64-Setup.exe -Algorithm SHA256
Get-FileHash .\MarkiNotes-0.1.0-Windows-x64.zip -Algorithm SHA256
```

## Package a new version

1. Install Git LFS and run `git lfs install --local`.
2. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in [`branding/Version.xcconfig`](../branding/Version.xcconfig).
3. On macOS, run `make release-mac`. On Windows, install Inno Setup 6 and run `make release-win`. Verify the checksums, then test the extracted apps and the Windows installer.
4. Update the version and download links in this file, the [root README](../README.md), and [`docs/index.html`](../docs/index.html). Stage the binaries and checksums; `git lfs ls-files` should list the ZIPs and installer.
5. Commit and push. The Git LFS pre-push hook uploads the binaries; the checksums stay in Git. The direct download links work once the commit and its LFS objects are on GitHub.
