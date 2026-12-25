<div align="center">

# ✦ Lodestar

**Tell it what you've watched. It finds what to watch next, including the gems nobody recommends.**

[**Open the web app →**](https://neolabs-media.github.io/lodestar/) · macOS · iOS · Web

<sub>Anime, movies and series.</sub>

</div>

---

## Why you'll like it

| | |
|---|---|
| **It asks *why*** | Rate a title, then tap what worked: *slow-burn romance*, *bittersweet ending*, *found family*… Tap twice to **dislike** a tag instead (even on a show you loved) and it vanishes from your feed. |
| **Hidden gems on a dial** | One switch takes you from popular picks to deep cuts. Every card explains itself: "like *Your Lie in April*, which you rated 9.5". |
| **Private by design** | No account, no tracking, no server of ours. Your ratings live on your device (or in your browser). |
| **Optional assistant** | Off by default. Add your own OpenRouter key and ask in plain language ("something like *Monster* but lighter"). It searches this catalog with tools, never invents titles, hides spoilers unless you flip the switch, obeys your filters, and only reads your library if you allow it. Changes to your list always wait for your tap. |

## How it works

1. **Add what you've seen**: search, paste a list, import a file, or pull your whole Crunchyroll history with one bookmark click (no password, no extension).
2. **Rate and say why**: a few seconds per title.
3. **Get a feed of unwatched picks**: filter by media type, category and mood, plus options that fit what you're browsing (anime: format, episodes, studio · movies: runtime, decade, director, country · TV: seasons, status, network). Each type remembers its own filters.
4. **Check your taste profile**: a plain-language summary that updates as you rate.

## More like this

Every title has a **Find similar** view (the hub icon, or the list at the bottom of its page). It compares the story text, weighted tags, 45 tone scores, the catalog's list of related works and, for anime, what fans of the title also liked. Each match says what it shares and where it differs, sequels are listed apart, and you can switch between anime, movies and series. It ignores your own taste on purpose: the question is what is close to *this* title.

## Rewatch mode

Switch the feed from **Discover** to **Rewatch** to get titles you rated 7 or higher. They are ordered by your
rating, how well each one fits your taste today and how long ago you last logged it; filters, categories and the
Diverse / Best match switch work as usual. "Rewatched" opens the rating sheet, so you can update your score.

## Jellyfin sync

Settings → Jellyfin. Your browser (or the app) talks straight to your own server (Jellyfin 10.9+), signed in with Quick Connect or your password. The password is not stored.

| Lodestar | Jellyfin |
|---|---|
| Watched | Played |
| Rating | Your rating (stored by Jellyfin, not shown in its web player) |
| Planned | Favourite that is not played yet (can be switched off) |

- The first sync shows a preview and only adds, in both directions. After that, the side that changed wins; if both did, Lodestar wins.
- It syncs when the app opens, a few seconds after you change something, and every 10 minutes.
- Episode history is never erased, and partly watched series are never marked fully played. Ratings, reasons and notes you typed are not removed by an unmark on the server, and a cleared rating is not synced (Jellyfin cannot clear one).
- Automatic sync pauses for review if it would remove or unmark more than 10 titles.
- Titles match by AniList, MyAnimeList, TMDB or IMDb id, then by exact title and year. Anything ambiguous is listed as unmatched.
- "Not for me" and "Ignore" stay in Lodestar.

**Web app and `http://` servers:** the hosted page is `https`, so a plain `http` server is reachable only from Chrome or Edge, by private IP or `.local` name, after you allow local network access. Other browsers need an `https` server address.

## Seerr requests

Settings → Seerr. A title page then gets a request button.

- **Address only:** it opens that movie or series in your Seerr, where you press Request. Works in any browser.
- **Address and API key:** it requests from inside Lodestar (all seasons or the first one), after a confirmation. This works in the macOS and iOS apps. Seerr sends no CORS headers, so the web app can only do it behind a proxy that adds them. The key has full control of Seerr and is stored on the device only.

Movies and series open by TMDB id. Anime has none in the catalog, so it goes through Seerr's search, and you pick the result if there is no single exact match.

## The catalog

Every title carries a hand-built *deep profile*, not just tags:

- **45 scored dimensions** (slow-burn, tragedy, moral ambiguity, pacing…) plus ~900 themes, moods and archetypes
- **Characters, relationships, spoiler-free pitch, ending type** and a 384-d text embedding
- **31,000+ titles shipped today**: ~15.8k anime, ~12.6k movies and ~3k TV series, every one with its own full profile

> **The flex:** profiling the catalog took ~**900 million tokens**. At premium API rates that's a small-car invoice, call it **$15k and then some**. We ran it on our own hardware instead.

## Run it

```bash
flutter pub get
flutter run -d macos        # or: -d chrome · ios
flutter test                # engine tests: personas, leave-one-out, search, categories
```

Web build (what the GitHub Pages workflow runs):

```bash
flutter build web --release --no-web-resources-cdn --pwa-strategy=none --base-href /lodestar/
python3 tools/prepare_web_catalog.py build/web/assets
```

The web preparation step extracts full title descriptions into versioned, on-demand files and compresses the startup catalog. Deploy the entire `build/web` directory. The browser caches the startup catalog until its version changes; local development and native builds can still open the original database.

<sub>Metadata courtesy of AniList, Kitsu and Wikipedia; covers load from their original hosts.</sub>
