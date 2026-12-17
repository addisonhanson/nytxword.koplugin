# NYT Crossword for KOReader

A [KOReader](https://koreader.rocks/) plugin for downloading and solving the daily
New York Times crossword on an e-reader. Built for a 10th generation Kindle (600x800).

- Home screen with today's puzzle, your progress on saved ones and your streak
- Calendar for picking a puzzle from the archive, back to 1993
- Large keyboard, rebus entry, check and reveal
- Redraws only the squares that change, so typing doesn't flash the screen
- Solves offline once a puzzle is downloaded; also opens `.puz` files

## Install

You need KOReader on the device. On a Kindle that means jailbreaking it
first; see [KindleModding](https://kindlemodding.org/).

1. Copy the inner `nytxword.koplugin` folder to `koreader/plugins/` on the Kindle.
2. Downloads need your own NYT account with crossword access. Log in at
   nytimes.com in a browser, copy the value of the `NYT-S` cookie and save it as
   `koreader/settings/nyt_token.txt`. Treat it like a password. If downloads
   start failing, the cookie may have expired; replace it.
3. Restart KOReader. The crossword home opens by itself; it is also in the main
   menu as **NYT Crossword**. To stop it opening at start-up, use the gear icon.

To open your own `.puz` files, put them in `koreader/nytxword/`.

For a Crossword tile in the Kindle library, copy `kindle/Crossword.sh` to
`documents/`. It starts KOReader on the crossword home, and needs KOReader
installed with the Kindle package manager (`kpm`).

## Development

`tools/emulator.sh` runs the plugin in KOReader's desktop build at Kindle size.
Setup is described at the top of the script. Run the tests with:

```sh
luajit nytxword.koplugin/tests/run.lua
```

## Disclaimer

This is an unofficial project, not affiliated with The New York Times. No
puzzles are included.

## License

[MIT](LICENSE)
