# Arrow Cloud

ArrowCloud is an alternative score tracking service providing score submissions, QR login, & leaderboards

## Installation

Copy this entire folder to `Modules/ArrowCloud/` in Simply Love, then reload
the theme. Requires ITGmania with `NETWORK` support and the folder-module loader.
Remove the standalone `Modules/ArrowCloud.lua` first to avoid duplicate submissions.
Do not run this module alongside the Arrow Cloud theme's built-in integration.

Allow `api.arrowcloud.dance` in Network Permissions. Result images may use
additional hosts returned by Arrow Cloud; those hosts also need permission.

## Login and scores

Join with a persistent profile. In the song-selection sort menu, choose
**ArrowCloud → Login / Re-link**, scan the QR code, and follow the login flow.
API keys can also be configured in each profile's `ArrowCloud.ini`.

Eligible scores are submitted on evaluation. Offline scores are saved and retried
later. Press F5 to retry a failed submission.

Event results and pack leaderboard images appear after submission.
Left/Right changes pages; Start, Select, or Back closes the dialogs.
**ArrowCloud → Toggle Result Dialogs** turns these popups on or off.

## Leaderboards

Choose **ArrowCloud → Leaderboards** in the sort menu to view leaderboards.
Left/Right changes boards; Start, Select, Back, or Escape closes the view.

**ArrowCloud → Toggle GrooveStats** shows or hides GrooveStats boards.
ITL/SRPG boards remain available for their event packs.

## Attribution

Arrow Cloud module and ArrowCloudTheme, Inspired and adapted from
[Kuro's SimplyLove-DiscordLeaderboard](https://github.com/pogof/SimplyLove-DiscordLeaderboard).
