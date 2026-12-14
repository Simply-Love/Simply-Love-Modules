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

Eligible ITG scores are submitted on evaluation. Failed submissions are stored
in the profile's `ArrowCloudPending.jsonl` and retried on evaluation, with the
limit of 50 pending scores per player. Both single-song and course results
are supported.

Result images appear after submission. Start, Select, or Back closes the
dialogs; Left/Right pages through each player's images. Themes can provide
evaluation input-priority hooks to prevent panes from moving behind an open
image dialog.

## Leaderboards

- Seven-row scoreboxes on song selection and in the gameplay Step Statistics
  pane rotate through the ITG, EX, and HardEX boards returned by Arrow Cloud.
  They respect the player's **Display Scorebox** option.
- **Arrow Cloud → Arrow Cloud Leaderboards** in the sort menu opens the full
  fifteen-row view. Left/Right changes boards independently for each player.
  Start, Select, Back, or Escape closes it.
- **Arrow Cloud → Toggle GrooveStats** includes or excludes the theme's
  gameplay scorebox from the rotation. This does not disable GrooveStats score
  submission or hide unrelated profile information. The setting is stored in
  `Save/ArrowCloudModule.ini`.

GrooveStats/ITL/SRPG widgets remain controlled by the theme.

Result images are cached under `Save/ArrowCloud/Results/`, reusing per-player
filenames.

## Attribution

Arrow Cloud module and ArrowCloudTheme, Inspired and adapted from
[Kuro's SimplyLove-DiscordLeaderboard](https://github.com/pogof/SimplyLove-DiscordLeaderboard).
work.
