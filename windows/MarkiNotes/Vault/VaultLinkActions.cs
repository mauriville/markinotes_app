using System.Diagnostics;
using Microsoft.UI.Xaml.Controls;

namespace MarkiNotes;

public sealed partial class MainWindow
{
    private async Task FollowLinkAsync(string target)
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
                ShowError(new IOException("Opening vault attachments is planned for a later update."));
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

    private async Task MoveNoteAsync()
    {
        if (vault is not { } current || note is not { } opened) return;
        var choices = new[] { new FolderChoice(null) }.Concat(vaultFolders.Select(path => new FolderChoice(path))).ToArray();
        var picker = new ComboBox { ItemsSource = choices, MinWidth = 240 };
        picker.SelectedItem = choices.FirstOrDefault(choice => SamePath(choice.Path, RelativeFolder(current, opened.Path))) ?? choices[0];
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(picker, "Destination folder");
        var dialog = new ContentDialog
        {
            XamlRoot = Workspace.XamlRoot,
            Title = "Move note",
            Content = picker,
            PrimaryButtonText = "Move",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || picker.SelectedItem is not FolderChoice choice) return;
        await RelocateNoteAsync(current, opened,
            current.NoteDestination(choice.Path, Path.GetFileName(opened.Path)));
    }

    private async Task RelocateNoteAsync(VaultFolder current, MarkdownFile opened, string destination)
    {
        var source = opened.Path;
        if (source == destination) return;
        if (!SamePath(source, destination) && (File.Exists(destination) || Directory.Exists(destination)))
            throw new IOException("A file or folder already exists at the destination.");
        current.VerifyNotePath(source);
        await editor.SetInteractionEnabledAsync(false);
        try
        {
            if (opened.Dirty && !Save()) return;
            await ApplyRelocationAsync(current, opened, source, destination);
        }
        finally { await editor.SetInteractionEnabledAsync(true); }
    }

    private async Task ApplyRelocationAsync(VaultFolder current, MarkdownFile opened, string source, string destination)
    {
        var plan = await Task.Run(() => PrepareRelocation(current, source, destination));
        var rewrite = plan.Updates.Count != 0;
        if (rewrite && !current.AlwaysUpdateLinks)
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Workspace.XamlRoot,
                Title = $"Update links in {plan.Updates.Count} note(s)?",
                Content = $"{plan.Updates.Sum(update => update.Count)} link(s) refer to the moved note or need a new relative path.",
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
        if (opened.Dirty || opened.HasChangedOnDisk())
            throw new IOException("The note changed while the move was being prepared. Try again.");

        // Recheck the destination after the prompt, before writing any files.
        var target = current.NoteDestination(RelativeFolder(current, destination), Path.GetFileName(destination));
        var updatedLinks = await Task.Run(() =>
        {
            current.VerifyNotePath(source);
            plan.Source.MoveTo(target);
            var count = 0;
            foreach (var update in plan.Updates)
            {
                if (!rewrite) break;
                try
                {
                    current.VerifyNotePath(update.File.Path);
                    update.File.Text = update.Text;
                    update.File.Save();
                    count += update.Count;
                }
                catch (IOException) { plan.Skipped.Add(update.File.Path); }
                catch (UnauthorizedAccessException) { plan.Skipped.Add(update.File.Path); }
            }
            return count;
        });

        var oldRelative = Relative(current, source);
        if (preferences.Pins.TryGetValue(current.Root, out var pins) &&
            pins.RemoveAll(path => SamePath(path, oldRelative)) != 0)
            pins.Add(Relative(current, target));

        links = plan.Index.Relocated(source, target);
        selectedFolder = null;
        SearchBox.Text = "";
        current.Invalidate();
        await LoadNoteAsync(MarkdownFile.Open(target));
        await editor.SetNoteNamesAsync(links.Completions);
        preferences.Save();
        if (plan.Skipped.Count != 0)
            ShowError(new IOException("The note moved, but these notes could not be checked or updated: " +
                string.Join(", ", plan.Skipped.Select(path => Relative(current, path)))));
        else if (updatedLinks != 0)
        {
            Notice.Severity = InfoBarSeverity.Success;
            Notice.Message = $"Updated {updatedLinks} {(updatedLinks == 1 ? "link" : "links")}.";
            Notice.IsOpen = true;
        }
    }

    private static RelocationPlan PrepareRelocation(VaultFolder vault, string source, string destination)
    {
        var snapshot = vault.Scan();
        var index = vault.Index(snapshot);
        var rewriter = new LinkRewriter(index, source, destination);
        var plan = new RelocationPlan(index, MarkdownFile.Open(source), [], []);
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
                var file = SamePath(entry.Path, source) ? plan.Source : MarkdownFile.Open(entry.Path);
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
    private sealed record RelocationPlan(VaultLinks Index, MarkdownFile Source, List<LinkUpdate> Updates, List<string> Skipped);
}
