using System.Diagnostics;
using Microsoft.UI.Xaml.Controls;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private async Task FollowLinkAsync(string target, bool reveal)
    {
        if (Uri.TryCreate(target, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https" or "mailto")
        {
            Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
            return;
        }
        if (vault is not { } current || note is not { } opened || links is not { } index) return;

        var wiki = target.StartsWith("note:", StringComparison.Ordinal);
        var (path, fragment) = VaultLinks.ParseTarget(target, wiki);
        var folder = Path.GetDirectoryName(opened.Path)!;
        var destination = index.Resolve(path, wiki, folder);
        if (destination is null)
        {
            if (!wiki || index.IsAmbiguous(path))
                throw new IOException($"No unique note matches “{path}”. Use its vault-relative path.");
            if (!await ConfirmChangesAsync()) return;
            destination = current.CreateLinkedNote(path, RelativeFolder(current, opened.Path));
        }
        else
        {
            if (!index.IsNote(destination))
            {
                OpenAttachment(current, destination, reveal);
                return;
            }
            if (!SamePath(destination, opened.Path) && !await ConfirmChangesAsync()) return;
        }

        if (!SamePath(destination, opened.Path))
        {
            current.VerifyNotePath(destination);
            await LoadNoteAsync(await Task.Run(() => MarkdownFile.Open(destination)));
            selectedFolder = null;
            SearchBox.Text = "";
            current.Invalidate();
        }
        if (fragment.Length != 0) await editor.RevealAnchorAsync(fragment);
    }

    private async void LinkStatusRequested(string token, string id, string target)
    {
        if (note?.Token != token || links is not { } index || !target.StartsWith("note:", StringComparison.Ordinal)) return;
        try
        {
            var (path, _) = VaultLinks.ParseTarget(target, wiki: true);
            var missing = path.Length != 0 && index.Resolve(path, wiki: true, Path.GetDirectoryName(note.Path)!) is null;
            await editor.ResolveLinkStatusAsync(token, id, missing);
        }
        catch (Exception error)
        {
            if (!closing) ShowError(error);
        }
    }

    private async Task RenameNoteAsync()
    {
        if (vault is not { } current || note is not { } opened) return;
        var name = await PromptAsync("Rename note", Path.GetFileNameWithoutExtension(opened.Path), "Rename");
        if (name is null) return;
        var destination = current.NoteDestination(RelativeFolder(current, opened.Path), name, Path.GetExtension(opened.Path));
        await RelocateNoteAsync(current, opened, destination);
    }

    private async Task RelocateNoteAsync(VaultFolder current, MarkdownFile opened, string destination)
    {
        var source = opened.Path;
        if (source == destination) return;
        if (!SamePath(source, destination) && (File.Exists(destination) || Directory.Exists(destination)))
            throw new IOException("A file or folder already exists at the destination.");
        current.VerifyNotePath(source);
        if (opened.Dirty && !Save()) return;
        await RelocateAsync(current, source, destination, directory: false, () =>
        {
            var target = current.NoteDestination(RelativeFolder(current, destination), Path.GetFileName(destination));
            current.VerifyNotePath(source);
            opened.MoveTo(target);
        });
    }

    private async Task RelocateFolderAsync(VaultFolder current, string folder, string? parent, string name)
    {
        var source = current.VerifyFolder(folder);
        var destination = current.FolderDestination(folder, parent, name);
        if (source == destination || !await ConfirmChangesAsync()) return;
        await RelocateAsync(current, source, destination, directory: true,
            () => current.MoveFolder(folder, parent, name));
    }

    private async Task RelocateAsync(VaultFolder current, string source, string destination, bool directory, Action move)
    {
        var opened = note;
        var oldRelative = Relative(current, source);
        var newRelative = Relative(current, destination);
        var kind = directory ? "folder" : "note";
        string RemapRelative(string path) => (directory ? VaultFolder.InSubtree(path, oldRelative) : SamePath(path, oldRelative))
            ? newRelative + path[oldRelative.Length..] : path;
        string Remap(string path)
        {
            var relative = Relative(current, path);
            var mapped = RemapRelative(relative);
            return mapped == relative ? path : Path.GetFullPath(mapped, current.Root);
        }

        var openedPath = opened?.Path;
        var plan = await Task.Run(() => PrepareRelocation(current, Remap));
        var rewrite = plan.Updates.Count != 0;
        if (rewrite && !current.AlwaysUpdateLinks)
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Workspace.XamlRoot,
                Title = $"Update links in {plan.Updates.Count} note(s)?",
                Content = $"{plan.Updates.Sum(update => update.Count)} link(s) refer to the moved {kind} or need a new relative path.",
                PrimaryButtonText = "Update links",
                SecondaryButtonText = "Move without updating",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Primary
            };
            var choice = await dialog.ShowAsync();
            if (choice == ContentDialogResult.None) return;
            rewrite = choice == ContentDialogResult.Primary;
            if (!rewrite) plan.Skipped.Clear();
        }
        if (closing || !ReferenceEquals(vault, current)) return;
        if (opened is not null && (opened.Dirty || opened.HasChangedOnDisk(verifyBytes: true)))
            throw new IOException("The note changed while the move was being prepared. Try again.");

        var (updatedLinks, updatedNotes) = await Task.Run(() =>
        {
            move();
            var count = 0;
            var notes = 0;
            foreach (var update in plan.Updates)
            {
                if (!rewrite) break;
                var originalPath = update.File.Path;
                try
                {
                    update.File.Rebase(Remap(originalPath));
                    current.VerifyNotePath(update.File.Path);
                    update.File.Text = update.Text;
                    update.File.Save(verifyBytes: true);
                    count += update.Count;
                    notes++;
                }
                catch (IOException) { plan.Skipped.Add(originalPath); }
                catch (UnauthorizedAccessException) { plan.Skipped.Add(originalPath); }
            }
            return (count, notes);
        });

        current.Invalidate();
        if (preferences.Pins.TryGetValue(current.Root, out var pins))
            preferences.Pins[current.Root] = pins.Select(RemapRelative).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        if (directory)
        {
            if (selectedFolder is not null) selectedFolder = RemapRelative(selectedFolder);
            if (terminalFolder is not null) terminalFolder = Remap(terminalFolder);
        }
        else
        {
            selectedFolder = null;
            SearchBox.Text = "";
        }
        SavePreferences();
        if (opened is not null && openedPath is not null)
        {
            opened.Rebase(Remap(openedPath));
            var previous = opened.Text;
            opened.Reload();
            if (opened.Text != previous) await editor.UpdateAsync(opened.Token, opened.Text, previous);
        }
        await RefreshVaultAsync(current, workspaceAction: true);
        if (plan.Skipped.Count != 0)
            ShowError(new IOException($"The {kind} moved, but these notes could not be checked or updated: " +
                string.Join(", ", plan.Skipped.Select(path => RemapRelative(Relative(current, path))))));
        else if (updatedLinks != 0)
            ShowLinkSummary(updatedLinks, updatedNotes);
    }

    private static RelocationPlan PrepareRelocation(VaultFolder vault, Func<string, string> remap)
    {
        var snapshot = vault.Scan();
        var index = vault.Index(snapshot);
        var moved = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var path in snapshot.Notes.Select(entry => entry.Path).Concat(snapshot.Assets))
        {
            var destination = remap(path);
            if (path != destination) moved.Add(path, destination);
        }
        var rewriter = new LinkRewriter(index, moved);
        var plan = new RelocationPlan([], []);
        foreach (var entry in snapshot.Notes)
        {
            if (entry.Offline)
            {
                plan.Skipped.Add(entry.Path);
                continue;
            }
            try
            {
                vault.VerifyNotePath(entry.Path);
                var file = MarkdownFile.Open(entry.Path);
                var (text, count) = rewriter.Rewrite(file.Text, file.Path);
                if (count > 0) plan.Updates.Add(new(file, text, count));
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or
                System.Text.DecoderFallbackException or System.Text.RegularExpressions.RegexMatchTimeoutException)
            {
                plan.Skipped.Add(entry.Path);
            }
        }
        return plan;
    }

    private sealed record LinkUpdate(MarkdownFile File, string Text, int Count);
    private sealed record RelocationPlan(List<LinkUpdate> Updates, List<string> Skipped);
}
